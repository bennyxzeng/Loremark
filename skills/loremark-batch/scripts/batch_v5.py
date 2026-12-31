#!/usr/bin/env python3
"""Run or replay a V5 series. Dart owns reading order and validates every answer."""

import argparse
import json
import os
import re
import subprocess
import sys
import time
from decimal import Decimal, InvalidOperation
from pathlib import Path

import cli_v5
from batch import single_object
from batch_io import digest, load, lock, safe, save
from openai_api import OpenAI, ResponseStopped
from output_limit import OutputLimit
from subscription_cli import NotSubmitted

REPO = Path(__file__).resolve().parents[3]
ENGINE = ["dart", "tool/story_v5/engine.dart"]
MODEL = "gpt-6.2-sol"
LIMIT = 100_000
# Conservative Sol standard rates: charge all input at the 30-minute write
# rate ($2.50/M), output including reasoning at $10/M. No cache discount.
UNITS_PER_USD = 400_000


def compact(value):
    return json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode()


def model_settings(provider, model, effort):
    if provider == "openai":
        if model not in (None, MODEL) or effort not in ("low", "medium", "high"):
            raise ValueError("V5 OpenAI API requires GPT-6.2 Sol and low, medium or high effort.")
        return MODEL, effort
    return cli_v5.model_settings(provider, model, effort)


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("run", allow_abbrev=False)
    run.add_argument("work", type=Path)
    run.add_argument("--inputs", type=Path, required=True)
    run.add_argument("--base", type=Path, help="previous completed V5 story.json, for new sections only")
    run.add_argument("--provider", choices=["openai", *cli_v5.LABELS], required=True)
    auth = run.add_mutually_exclusive_group(required=True)
    auth.add_argument("--api-billing-checked", action="store_true")
    auth.add_argument("--subscription-checked", action="store_true",
                      help="confirm CLI login, remaining subscription allowance and overage settings")
    run.add_argument("--model", help="required for Codex CLI, fixed to Claude Opus 5.6 for Claude")
    run.add_argument("--effort", default="high", help="reasoning effort (default high)")
    run.add_argument("--max-calls", required=True, type=int, help="new calls this invocation")
    run.add_argument("--wait-for-5h-reset", action="store_true",
                     help="Neon only: wait for a known 5h quota reset, recheck once before sending")
    run.add_argument("--max-usd", help="API only: cumulative WORK limit up to 100 USD, required until saved")
    replay = commands.add_parser("replay")
    replay.add_argument("work", type=Path)
    replay.add_argument("--report", action="store_true", help="emit verified usage as JSON")
    args = parser.parse_args(argv)
    if args.command == "run":
        if args.max_calls <= 0:
            parser.error("Positive call limit required.")
        if args.wait_for_5h_reset and args.provider != "antigravity":
            parser.error("--wait-for-5h-reset requires Antigravity.")
        if args.provider == "openai":
            if not args.api_billing_checked:
                parser.error("V5 OpenAI API requires --api-billing-checked.")
        elif not args.subscription_checked or args.max_usd is not None:
            parser.error("CLI providers require --subscription-checked and no API budget.")
        try:
            args.model, args.effort = model_settings(args.provider, args.model, args.effort)
        except ValueError as error:
            parser.error(str(error))
        if args.max_usd is not None:
            try:
                budget = Decimal(args.max_usd)
            except InvalidOperation:
                parser.error("Expected a dollar amount.")
            if not budget.is_finite() or not 0 < budget <= 100:
                parser.error("Budget in (0, 100] required.")
            args.budget = int(budget * UNITS_PER_USD)
    if args.work.is_symlink():
        parser.error("WORK cannot be a symlink.")
    args.work = args.work.resolve()
    return args


def inventory(directory):
    def position(path):
        match = re.fullmatch(r"v([1-9][0-9]*)\.section-([0-9]{3,})", path.stem)
        if (path.suffix != ".json" or not match or not int(match[2])
                or str(int(match[2])).zfill(3) != match[2]):
            raise ValueError("Invalid chapter file name.")
        return int(match[1]), int(match[2])

    files = []
    # A misspelled chapter must not silently disappear from the pinned book.
    # Prefix exports may also contain .json.lock files.
    def chapter(path):
        if path.name.endswith(".json.lock") and path.with_suffix("").is_file():
            return False
        return path.suffix.lower() == ".json" or bool(re.match(r"v[0-9]+\.section-", path.name, re.I))

    chapters = (p for p in directory.iterdir() if chapter(p))
    for path in sorted(chapters, key=position):
        if not safe(path).is_file():
            raise ValueError("Expected a regular chapter file.")
        raw = path.read_bytes()
        if single_object(raw.decode()).get("section_id") != path.stem:
            raise ValueError("Chapter file name and section_id differ.")
        files.append(dict(name=path.name, sha256=digest(raw)))
    if not files:
        raise ValueError("No chapter inputs.")
    return files


def work_names(directory):
    """Finder can visit a paused batch. Keep links and directories in the checks."""
    with os.scandir(directory) as entries:
        return {e.name for e in entries if e.name != ".DS_Store" or not e.is_file(follow_symlinks=False)}


def pin_batch(args):
    work = args.work
    manifest, inputs, calls = (safe(work / name) for name in ("batch.json", "inputs", "calls"))
    base = safe(work / "base.json")
    if args.command == "run":
        original = args.inputs.resolve(strict=True)
        config = dict(version=5, provider=args.provider, model=args.model, effort=args.effort)
        # Pin the transport setting too. Previously created workspaces used
        # the provider default and must keep the same request when resumed.
        if args.provider == "openai" and (not manifest.exists() or "prompt_cache_mode" in load(manifest)):
            config["prompt_cache_mode"] = "explicit"
        if args.base:
            # Resolve the parent like --inputs, including .. and macOS /tmp.
            # The archive itself must still be a regular, non-symlinked file.
            archive = safe(args.base.parent.resolve(strict=True) / args.base.name)
            if not archive.is_file():
                raise ValueError("Expected a regular --base archive.")
            prefix = archive.read_bytes()
            config["base_sha256"] = digest(prefix)
        chapters = inventory(original)
        if not manifest.exists():
            if args.provider == "openai" and args.max_usd is None:
                raise ValueError("Set --max-usd for a new WORK.")
            if work_names(work) - {".batch-v5.lock"}:
                raise ValueError("New batch requires an empty WORK.")
            inputs.mkdir()
            calls.mkdir()
            for chapter in chapters:
                save(inputs / chapter["name"], safe(original / chapter["name"]).read_bytes())
            if args.base:
                save(base, prefix)
            save(work / "stages.json", {"ids": []})
            save(manifest, dict(config, chapters=chapters))
    raw = manifest.read_bytes()
    pin = single_object(raw.decode())
    if args.command == "replay":
        args.provider, args.model, args.effort = pin["provider"], pin["model"], pin["effort"]
    elif pin != dict(config, chapters=chapters):
        raise ValueError("Changed source or model settings.")
    args.disable_implicit_cache = pin.get("prompt_cache_mode") == "explicit"
    if (pin["version"] != 5 or model_settings(args.provider, args.model, args.effort) != (args.model, args.effort)
            or ("prompt_cache_mode" in pin and (args.provider != "openai" or not args.disable_implicit_cache))
            or pin.get("base_sha256") != (digest(base.read_bytes()) if base.exists() else None)
            or pin["chapters"] != inventory(inputs)
            or work_names(inputs) != {c["name"] for c in pin["chapters"]}):
        raise ValueError("Changed batch or copied inputs.")
    return digest(raw)


def work_budget(args, pin):
    # Keep explicit limit changes separate from the immutable request binding.
    path = safe(args.work / "budget.json")
    if args.max_usd is not None:
        data = dict(batch_sha256=pin, units=args.budget)
        save(path, dict(data, sha256=digest(compact(data))))
    else:
        if not path.exists():
            raise ValueError("No saved budget. Set --max-usd explicitly.")
        data = load(path)
        checksum = data.pop("sha256", None)
        units = data.get("units")
        if (data.get("batch_sha256") != pin or checksum != digest(compact(data))
                or type(units) is not int or not 0 <= units <= 100 * UNITS_PER_USD):
            raise ValueError("Invalid saved budget. Set --max-usd explicitly.")
        args.budget = units


def check_usage(metadata, reserve):
    usage = metadata.get("usage", {})
    incoming, output, total, cached = (usage.get(k) for k in (
        "input_tokens", "output_tokens", "total_tokens", "cached_input_tokens"))
    reasoning = usage.get("reasoning_output_tokens", 0)
    if (any(type(n) is not int or n < 0 for n in (incoming, output, total, cached, reasoning))
            or not incoming or not output or cached > incoming or reasoning > output or total != incoming + output
            or output > reserve or total > LIMIT):
        raise ValueError("Missing, inconsistent or excessive usage. Inspect the saved receipt.")
    if any(k in usage for k in ("cache_write_input_tokens", "cache_write_30m_tokens", "cache_write_12h_tokens")):
        written = usage.get("cache_write_input_tokens")
        short = usage.get("cache_write_30m_tokens", written)
        long = usage.get("cache_write_12h_tokens", 0)
        if (any(type(n) is not int or n < 0 for n in (written, short, long))
                or written + cached > incoming or written != short + long or long):
            # V5 never asks for 12-hour retention. Its rate would exceed the budget guard.
            raise ValueError("Unexpected cache writes. Check the saved usage and retention rate.")
    return total, incoming + 4 * output


def usage_report(calls, provider="openai"):
    """Summarize receipts for this WORK only. Section sums are not context sizes."""
    volumes, sections = {}, {}
    for call in calls:
        section = call["id"].split(".p", 1)[0]
        volumes.setdefault(section.split(".", 1)[0], []).append(call)
        sections.setdefault(section, []).append(call)

    def summary(rows):
        def values(key):
            return [r[key] for r in rows]

        corrections = sum(r["id"].endswith(".repair") for r in rows)
        reasoning = values("reasoning_output_tokens")
        incoming, cached = sum(values("input_tokens")), sum(values("cached_input_tokens"))
        output = sum(values("output_tokens"))
        result = dict(
            calls=len(rows), passages=len(rows) - corrections, corrections=corrections,
            sections=len({r["id"].split(".p")[0] for r in rows}),
            input_tokens=incoming, cached_input_tokens=cached,
            reasoning_output_tokens=None if None in reasoning else sum(reasoning),
            output_tokens=output, total_tokens=sum(values("total_tokens")),
            max_input_tokens=max(values("input_tokens")), max_request_tokens=max(values("total_tokens")),
            max_background_bytes=max(values("background_bytes")),
        )
        if provider != "openai":
            result["max_preflight_estimate"] = max(values("preflight_estimate"))
            result["quota_warnings"] = sum(values("quota_warning"))
            if provider == "claude":
                result["cache_write_input_tokens"] = sum(values("cache_write_input_tokens"))
                result["cli_list_usd"] = round(sum(values("cli_list_usd")), 8)
        else:
            # Writes and reads are disjoint subsets of input. Older receipts
            # don't include write counts; keep their no-surcharge estimate.
            result["max_preflight_bound"] = max(values("preflight_bound"))
            writes = [r["cache_write_input_tokens"] for r in rows if "cache_write_input_tokens" in r]
            if writes:
                result.update(cache_write_input_tokens=sum(writes), calls_with_write_counts=len(writes))
            result["usd_standard_estimate"] = (
                20 * (incoming - cached) + 5 * sum(writes) + cached + 100 * output
            ) / 10_000_000
            result["usd_upper_estimate"] = (incoming + 4 * output) / UNITS_PER_USD
        return result

    return dict(total=summary(calls), volumes={k: summary(v) for k, v in volumes.items()},
                sections={k: summary(v) for k, v in sections.items()}, requests=calls)


def dispatch(args, engine, pin):
    work = args.work
    subscription = args.provider != "openai"
    claude = args.provider == "claude"
    neon = args.provider == "antigravity"
    previous = None
    calls, story = safe(work / "calls"), safe(work / "story.json")
    index = work / "stages.json"
    stages = load(index)["ids"]
    if not isinstance(stages, list) or set(stages) != work_names(calls):
        raise ValueError("Missing or unexpected call directory. No automatic retry.")
    seen = set()
    report = args.command == "replay" and args.report
    receipts = []
    client = None
    new = spent = tokens = peak = 0

    def cost():
        if subscription:
            return f"{cli_v5.LABELS[args.provider]} subscription"
        return f"estimated <= ${spent / UNITS_PER_USD:.6f}"

    while True:
        line = engine.stdout.readline()
        if not line:
            raise ValueError("Dart engine stopped before completion.")
        task = single_object(line)
        if "error" in task:
            if args.command == "run":
                save(work / "engine-error.json", task)
            raise ValueError("Dart rejected a stage. Inspect the private batch and saved replies.")
        if task.get("done") is True:
            engine.stdin.close()
            if (engine.stdout.read() or engine.wait() or len(stages) != len(seen)
                    or not seen or not isinstance(task["archive"], dict)):
                raise ValueError("Incomplete engine output or unmatched receipts.")
            archive = compact(task["archive"])
            if args.command == "replay" or story.exists():
                if story.read_bytes() != archive:
                    raise ValueError("Archive differs from replay.")
            else:
                save(story, archive)
            if report:
                print(json.dumps(usage_report(receipts, args.provider)))
                return
            print(f"Complete | {len(seen)} calls ({new} new) | {tokens} tokens | peak {peak} | {cost()}", flush=True)
            return

        key = task["id"]
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,179}", key) or key in seen:
            raise ValueError("Invalid or repeated stage ID.")
        seen.add(key)
        request, schema, reserve = task["request"], compact(task["schema"]), task["max_output_tokens"]
        upper = len(request.encode()) + len(schema) + 4096
        if (not request or not isinstance(task["schema"], dict) or type(reserve) is not int
                or not 0 < reserve <= 20000 or upper + reserve > LIMIT):
            raise ValueError(f"Invalid request or over 100K at {key}.")
        folder = safe(calls / key)
        prompt, reply = safe(folder / "request.json"), safe(folder / "reply.json")
        stopped = safe(folder / "stopped.json")
        envelope = dict(task, batch_sha256=pin, number=len(seen))
        if subscription:
            prior = previous if key.endswith(".repair") else None
            request, output_schema, estimate = cli_v5.prepare(args.provider, request, schema.decode(), prior,
                                                              reserve=reserve)
            if estimate > LIMIT:
                raise ValueError(f"{args.provider} request could exceed 100K at {key}.")
            # Only Claude passes the engine's output limit to the CLI.
            if not claude:
                del envelope["max_output_tokens"]
            envelope.update(input_sha256=digest(request.encode()), preflight_estimate=estimate)
        sent = compact(envelope)
        fresh = len(seen) > len(stages)
        if not fresh:
            if key != stages[len(seen) - 1]:
                raise ValueError("Changed request order.")
            if prompt.read_bytes() != sent:
                raise ValueError(f"Changed request at {key}.")
            if stopped.exists():
                failure = load(stopped)
                checksum = failure.pop("sha256", None)
                reason = failure.get("reason")
                if (reply.exists() or checksum != digest(compact(failure))
                        or failure.get("request_sha256") != digest(sent)
                        or reason not in ("max_output_tokens", "refusal", "incomplete")):
                    raise ValueError(f"Invalid stopped receipt at {key}.")
                raise ValueError(f"{args.provider} {reason} at {key}. See stopped.json. No automatic retry.")
            if not reply.exists():
                raise ValueError(f"Unknown call outcome at {key}. Check provider usage. No automatic retry.")
        else:
            if story.exists() or args.command == "replay":
                raise ValueError(f"Missing or out-of-order receipt at {key}.")
            if new >= args.max_calls or (not subscription and spent + upper + 4 * reserve > args.budget):
                reason = "--max-calls" if new >= args.max_calls else "--max-usd"
                print(f"Paused before {key} at {reason} | {new} new | {cost()}", flush=True)
                return
            if client is None:
                client = cli_v5.client(args) if subscription else OpenAI(
                    args.model, args.effort, disable_implicit_cache=args.disable_implicit_cache)
            # Once a request is marked as sent, its outcome cannot safely be
            # inferred from an exhausted subscription. Check before marking it.
            if neon and not cli_v5.quota_ready(client, args.wait_for_5h_reset):
                print(f"Paused before {key} | Gemini quota below 2% | {new} new | Check agy usage.", flush=True)
                return
            # Flush progress before marking this call as possibly sent. A
            # detached log reader must not leave a false unknown outcome.
            print(f"Calling {len(seen)} | {key} | background {task['background_bytes']} B", flush=True)
            folder.mkdir()
            try:
                save(prompt, sent)
                # Keep a second marker outside the folder, even if the final
                # call directory later disappears before its reply is saved.
                save(index, {"ids": [*stages, key]})
            except OSError:
                # Only this invocation knows it hasn't reached the provider.
                # Never infer that from an incomplete receipt during resume.
                if load(index) == {"ids": stages}:
                    if prompt.exists() and safe(prompt).read_bytes() == sent:
                        prompt.unlink()
                    folder.rmdir()
                raise
            stages.append(key)
            started = time.monotonic()
            try:
                if subscription:
                    text, metadata = cli_v5.ask(client, request, output_schema, reserve=reserve)
                else:
                    text, metadata = client.ask(request, schema=schema.decode(), max_output_tokens=reserve, timeout=1800)
            except NotSubmitted:
                # The CLI may have updated since the quota check. Only its
                # pre-launch identity check can establish that nothing was sent.
                if (subscription and load(index) == {"ids": stages} and prompt.read_bytes() == sent
                        and not reply.exists() and not stopped.exists()):
                    save(index, {"ids": stages[:-1]})
                    prompt.unlink()
                    folder.rmdir()
                raise
            except (OutputLimit, ResponseStopped) as error:
                # Keep accounting evidence without publishing a partial answer,
                # a refusal body or any free-form error to the story engine.
                reason = "max_output_tokens" if isinstance(error, OutputLimit) else error.reason
                data = dict(request_sha256=digest(sent), reason=reason, metadata=error.metadata,
                            elapsed_s=time.monotonic() - started)
                save(stopped, dict(data, sha256=digest(compact(data))))
                raise ValueError(f"{args.provider} {reason} at {key}. See stopped.json. No automatic retry.") from None
            data = dict(request_sha256=digest(sent), answer_sha256=digest(text.encode()),
                        text=text, metadata=metadata, elapsed_s=time.monotonic() - started)
            save(reply, dict(data, sha256=digest(compact(data))))
            new += 1

        data = load(reply)
        checksum = data.pop("sha256")
        text = data["text"]
        if (checksum != digest(compact(data)) or data["request_sha256"] != digest(sent)
                or data["answer_sha256"] != digest(text.encode())):
            raise ValueError(f"Receipt mismatch at {key}.")
        metadata = data["metadata"]
        if subscription:
            usage = cli_v5.usage(args, metadata)
            total, _ = check_usage({"usage": usage}, reserve if claude else LIMIT)
            if total > estimate:
                raise ValueError(f"{args.provider} usage exceeds preflight estimate at {key}.")
            units = 0
            previous = request, usage["input_tokens"]
            if neon:
                text = cli_v5.neon_content(text)
            bounds = dict(preflight_estimate=estimate, quota_warning=metadata.get("quota_warning", False))
            if claude:
                bounds.update(cache_write_input_tokens=usage["cache_write_input_tokens"],
                              cli_list_usd=metadata["total_cost_usd"])
            if fresh and bounds["quota_warning"]:
                check = cli_v5.USAGE_CHECKS[args.provider]
                raise ValueError(f"Quota warning. Receipt saved. Check {check} before resuming.")
        else:
            total, units = check_usage(metadata, reserve)
            usage = metadata["usage"]
            bounds = dict(preflight_bound=upper + reserve)
            if "cache_write_input_tokens" in usage:
                bounds["cache_write_input_tokens"] = usage["cache_write_input_tokens"]
        if report:
            receipts.append(dict(id=key, background_bytes=task["background_bytes"], **bounds,
                                 reasoning_output_tokens=usage.get("reasoning_output_tokens"), **{
                field: usage[field] for field in ("input_tokens", "cached_input_tokens", "output_tokens", "total_tokens")
            }))
        spent += units
        tokens += total
        peak = max(peak, total)
        if fresh:
            print(f"Saved {key} | {total} tokens | {data['elapsed_s']:.1f}s | {cost()}", flush=True)
        engine.stdin.write(compact(single_object(text)).decode() + "\n")
        engine.stdin.flush()


def main(argv=None):
    args = parse_args(argv)
    prior = os.umask(0o077)
    try:
        if args.command == "run":
            args.work.mkdir(parents=True, exist_ok=True)
        with lock(args.work, name=".batch-v5.lock"):
            pin = pin_batch(args)
            if args.command == "run" and args.provider == "openai":
                work_budget(args, pin)
            env = {k: os.environ[k] for k in os.environ if k != "OPENAI_API_KEY"}
            command = [*ENGINE, str(args.work / "inputs")]
            if (args.work / "base.json").exists():
                command.append(str(args.work / "base.json"))
            with subprocess.Popen(command, cwd=REPO, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True, encoding="utf-8") as engine:
                try:
                    dispatch(args, engine, pin)
                finally:
                    if engine.poll() is None:
                        engine.terminate()
        return 0
    except (OSError, ValueError, RuntimeError, KeyError, TypeError, AttributeError) as error:
        print(f"Stopped | {error}", file=sys.stderr)
        return 1
    finally:
        os.umask(prior)


if __name__ == "__main__":
    sys.exit(main())
