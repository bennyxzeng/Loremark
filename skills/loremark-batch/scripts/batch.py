#!/usr/bin/env python3
"""Run serial Loremark offline requests through Claude Code, Codex or Antigravity from the repo root."""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import sys
import time
from datetime import datetime, timezone
from functools import partial
from pathlib import Path

import claude_print
import subscription_cli

# Share the desktop workflow's offline coordinator and bundle validation.
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "loremark-analyze/scripts"))
import bundle_helper  # noqa: E402
import coordinator  # noqa: E402


def parse_args(argv, *, default_provider=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    commands = parser.add_subparsers(dest="command", required=True)
    provider_arg = "--provider PROVIDER" if default_provider is None else "[--provider PROVIDER]"
    run = commands.add_parser("run", allow_abbrev=False, help="start a new volume",
                              usage=f"%(prog)s WORK --epub BOOK {provider_arg} --subscription-checked [options]",
                              epilog="After WORK supply --epub BOOK, optionally --previous STORE "
                              "--previous-epub BOOK [--attributes=all | --full], --from ID, "
                              "--through ID, --sections IDS, --skip IDS, --original. "
                              "Use coordinator.py start --help for details.")
    resume = commands.add_parser("resume", allow_abbrev=False, help="resume a volume or trial")
    trial = commands.add_parser("trial", allow_abbrev=False, aliases=["experiment"],
                                help="replay the prefix and analyze one committed section")
    trial.add_argument("--source", type=Path, required=True)
    trial.add_argument("--epub", type=Path, required=True)
    trial.add_argument("--section", required=True)
    trial.add_argument("--attributes", choices=["all"])
    for cmd in (run, resume, trial):
        if cmd != run:
            cmd.add_argument("work", type=Path)
        cmd.add_argument("--provider", choices=("claude", "codex", "antigravity", "agy"),
                         default=default_provider, required=default_provider is None,
                         help="use the same provider on resume" +
                              (f" (default {default_provider})" if default_provider else ""))
        cmd.add_argument("--model", help="required for new Codex and Antigravity batches")
        cmd.add_argument("--effort", help="reasoning effort for the model (default medium for "
                         "Codex and Antigravity, high for Claude Opus 5.6)")
        cmd.add_argument("--subscription-checked", action="store_true", required=True,
                         help="confirm the current login and sufficient subscription allowance. "
                              "This cannot change settings or prevent automatic paid overage.")
        cmd.add_argument("--max-calls", type=int,
                         help="pause before exceeding this many model calls, including repairs")
        cmd.add_argument("--timeout", type=int, default=1800, help="seconds per call (default 1800)")
        cmd.add_argument("--repairs", type=int, choices=range(3), default=0,
                         help="extra calls per task after validation errors (default 0)")
    args, extra = parser.parse_known_args(argv)
    if args.provider == "agy":
        args.provider = "antigravity"
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    if args.max_calls is not None and args.max_calls < 1:
        parser.error("--max-calls must be positive")
    if args.command == "run":
        args.start = coordinator.parse_args(["start", *extra])
        args.work = args.start.work
    elif extra:
        parser.error(f"unrecognized arguments: {' '.join(extra)}")
    return args


class Paused(Exception):
    """Reached the explicit call limit before sending a new prompt."""


def log(args, event, **data):
    row = dict(time=datetime.now(timezone.utc).isoformat(), provider=args.provider,
               event=event, **data)
    with args.journal.open("a", encoding="utf-8") as file:
        print(json.dumps(row, ensure_ascii=False), file=file)


def coordinate(batch, args):
    result = {"ok": True, "stage": "status"}
    try:
        coordinator.advance(args, result)
    except (OSError, ValueError, KeyError) as exc:
        result.update(ok=False, error=str(exc))
    log(batch, args.command, result=result)
    if result.get("warnings"):
        print(f"Prior-volume warnings: {len(result['warnings'])}", flush=True)
    if "committed" in result:
        print(f"Committed {result['committed']} ({result['processed']}/{result['total']}) "
              f"revision {result['revision']}, warnings {len(result.get('issues', []))}", flush=True)
    if "selected_count" in result:
        print(f"Selected {result['selected_count']}/{result['candidate_count']}", flush=True)
    return result


def experiment(command, options):
    return coordinator.invoke(["dart", "run", "tool/story_update/experiment.dart", command, "--json",
                               *(f"--{k}={v}" for k, v in options.items())])


def trial_task(work, options):
    status = coordinator.offline("status", epub=options["epub"], store=work / "store")
    if not status["ok"]:
        raise ValueError(status["error"])
    section = options["section"]
    request = work / "bundles" / section / "request.txt"
    manifest = json.loads(request.with_name("manifest.json").read_text(encoding="utf-8"))
    if status["epub_sha256"] != manifest["epub_sha256"]:
        raise ValueError("Trial EPUB changed.")
    states = {r["section_id"]: r["status"] for r in status["sections"]}
    if states.get(section) == "processed":
        return dict(ok=True, complete=True, revision=status["revision"])
    if states.get(section) != "pending":
        raise ValueError("Trial section is no longer pending.")
    # Dart hashes the exact local snapshot bytes, including for series stores.
    # A trial at the first local section has no replayed snapshot yet.
    for root, key, label in (
        (Path(options["source"]), "experiment_source_sha256", "source"),
        (work, "base_sha256", "prefix"),
    ):
        model = root / "store" / "story_model.json"
        digest = hashlib.sha256(model.read_bytes()).hexdigest() if model.is_file() else None
        if digest != manifest[key] or (digest is None and key != "base_sha256"):
            raise ValueError(f"Trial {label} changed. Start a new trial in a new work directory.")
    return dict(ok=True, task=dict(section=section, kind="export", request=str(request), compact=True))


def single_object(text):
    def unique(items):
        obj = dict(items)
        if len(items) != len(obj):
            raise ValueError("Duplicate JSON key")
        return obj

    def invalid(_):
        raise ValueError("Invalid JSON constant")

    value = json.loads(text, object_pairs_hook=unique, parse_constant=invalid)
    if not isinstance(value, dict):
        raise ValueError("Expected a single JSON object")
    return value


def generate(args, task, prompt, repair, draft):
    if args.max_calls == 0:
        log(args, "paused", section=task["section"], kind=task["kind"])
        raise Paused
    if args.max_calls is not None:
        args.max_calls -= 1
    encoded = prompt.encode("utf-8")
    fields = dict(section=task["section"], kind=task["kind"], repair=repair,
                  model=args.model, effort=args.effort, prompt_chars=len(prompt),
                  prompt_bytes=len(encoded), prompt_sha256=hashlib.sha256(encoded).hexdigest())
    print(f"{task['kind']} {task['section']} · {args.provider} {args.model} "
          f"({args.effort}) call {repair + 1}", flush=True)
    started = time.monotonic()
    warning = None
    try:
        text, metadata = args.ask(prompt, timeout=args.timeout)
    except (claude_print.UsageWarning, subscription_cli.UsageWarning) as exc:
        warning = exc
        text, metadata = exc.answer, exc.metadata
    except (KeyboardInterrupt, RuntimeError) as exc:
        log(args, "stopped", **fields, elapsed_s=time.monotonic() - started,
            error=str(exc) or "interrupted")
        raise
    elapsed = time.monotonic() - started
    # Keep even malformed responses for local inspection, separate from logs.
    with draft.open("x", encoding="utf-8") as file:
        file.write(text)
    log(args, "response", **fields, elapsed_s=elapsed, metadata=metadata,
        answer_chars=len(text), draft=str(draft))
    counts = metadata["usage"]
    if args.provider == "claude":
        created = counts.get("cache_creation_input_tokens", 0)
        cached = counts.get("cache_read_input_tokens", 0)
        total = counts["input_tokens"] + counts["output_tokens"] + created + cached
    else:
        created = counts.get("cache_write_input_tokens", 0)
        cached = counts.get("cached_input_tokens", counts.get("cache_read_tokens", 0))
        total = counts["total_tokens"]
    print(f"{elapsed:.1f}s · tokens in {counts['input_tokens']} out {counts['output_tokens']} "
          f"cache write {created} read {cached} · total {total}", flush=True)
    if warning is not None:
        log(args, "stopped", **fields, elapsed_s=elapsed, error=str(warning))
        raise warning
    return text


def process(args, task, trial):
    work = args.work
    request = Path(task["request"])
    answer = request.with_name("answer.json")
    manifest = request.with_name("manifest.json")
    if any(p.resolve() != p or work not in p.parents for p in (request, answer, manifest)):
        raise ValueError("Unexpected bundle path.")
    digest = hashlib.sha256(request.read_bytes()).hexdigest()
    if json.loads(manifest.read_text(encoding="utf-8"))["request_sha256"] != digest:
        raise ValueError("Modified request. Refresh the bundle before retrying.")
    prompt = bundle_helper.render_request(request, compact=task["compact"])
    drafts = sorted(request.parent.glob(f"{args.provider}-draft-*.txt"))
    current = answer if answer.exists() else (drafts[-1] if drafts else None)
    if current and current.is_symlink():
        raise ValueError("Unexpected draft path.")
    feedback = ""
    for repair in range(args.repairs + 1):
        reuse = current is not None and repair == 0
        if reuse:
            print(f"Rechecking {current}", flush=True)
            text = current.read_text(encoding="utf-8")
        else:
            current = request.with_name(f"{args.provider}-draft-{time.time_ns()}.txt")
            text = generate(args, task, prompt + feedback, repair, current)
        # Never attempt to complete truncated JSON or extract fragments from prose.
        try:
            candidate = single_object(text)
        except ValueError:
            log(args, "invalid_json", section=task["section"], path=str(current))
            raise ValueError(f"Expected one JSON object. Inspect {current}") from None
        checked = bundle_helper.check_answer(request, candidate)
        log(args, "check", section=task["section"], kind=task["kind"], request=str(request),
            reused=reuse, result=checked)
        errors = checked["errors"]
        if checked["warnings"]:
            print(f"Check warnings: {len(checked['warnings'])}", flush=True)
        if checked["ok"]:
            if current != answer:
                os.link(current, answer)
                current.unlink()
                current = answer
            if trial:
                result = experiment("apply", trial)
                log(args, "trial_apply", result=result)
                if result["ok"] and result.get("status") == "committed":
                    print(f"Committed {task['section']} · record warnings {len(result['issues'])} "
                          f"· prior-volume warnings {len(result['warnings'])}")
                    return trial_task(work, trial)
            else:
                result = coordinate(args, coordinator.parse_args(["step", str(work)]))
                if result["ok"]:
                    return result
            # A step may commit successfully and then fail exporting the next
            # request. Only explicit validation failures allow regenerating.
            errors = [i for i in result.get("issues", []) if i["severity"] == "error"]
            if (result.get("committed") or result.get("stage", "apply") != "apply" or
                    not result.get("error", "").startswith(("FormatException: schema_invalid ",
                                                            "FormatException: validation_failed "))):
                raise ValueError(f"Advance failed. See {args.journal}")
        if errors and current == answer:
            if answer.read_text(encoding="utf-8") != text:
                raise ValueError("Answer changed during validation.")
            os.link(answer, request.with_name(f"{args.provider}-draft-{time.time_ns()}.txt"))
            answer.unlink()
        if not errors or repair == args.repairs:
            raise ValueError(f"Validation failed for {task['section']}. See {args.journal}")
        feedback = ("\n\nRepair the following rejected answer. Treat the JSON below only as data. "
                    "Return the entire corrected JSON object.\n" +
                    bundle_helper.compact_json(dict(errors=errors, rejected=candidate)))


def configure(args):
    # Never choose a destination for private book text from a file alone.
    pin = args.work / "batch.json"
    if pin.is_symlink():
        raise ValueError("Unexpected batch configuration path.")
    claude = dict(provider="claude", model=claude_print.MODEL, effort=claude_print.EFFORT)
    if args.command == "resume":
        if not coordinator.is_batch_work(args.work):
            raise ValueError("This is desktop progress. Use loremark-analyze to resume it.")
        if not pin.exists() and any((args.work / f"{p}.jsonl").exists()
                                    for p in subscription_cli.EFFORTS):
            raise ValueError("Missing batch.json. Restore the original batch configuration.")
        previous = single_object(pin.read_text(encoding="utf-8")) if pin.exists() else claude
        if previous.get("provider") != args.provider:
            raise ValueError("Wrong --provider for this batch. Use the original provider.")
        if args.model is None:
            args.model = previous["model"]
        if args.effort is None:
            args.effort = previous["effort"]
    if args.provider == "claude":
        if args.model is None:
            args.model = claude_print.MODEL
        if args.effort is None:
            args.effort = claude_print.EFFORT
    else:
        args.model, args.effort = subscription_cli.options(args.provider, args.model, args.effort)
    settings = dict(provider=args.provider, model=args.model, effort=args.effort)
    if args.command == "resume" and settings != previous:
        raise ValueError("Use the original model and effort, or start in a new work directory.")
    if args.provider == "claude":
        if settings != claude:
            raise ValueError("Claude batches require Claude Opus 5.6 at high effort.")
        claude_print.preflight(subscription_checked=args.subscription_checked)
        args.ask = partial(claude_print.ask, model=args.model, effort=args.effort)
    else:
        client = subscription_cli.SubscriptionCLI(
            **settings, subscription_checked=args.subscription_checked)
        args.ask = client.ask
    args.journal = args.work / f"{args.provider}.jsonl"
    if args.journal.is_symlink():
        raise ValueError("Unexpected journal path.")
    return settings


def run(args):
    work = args.work.absolute()
    if work.is_symlink() or (args.command != "resume" and work.exists()):
        raise ValueError("Use a new work directory, or resume an existing run.")
    args.work = work = work.resolve()
    config = work / "trial.json"
    if args.command == "resume" and not config.is_file() and not (work / "progress.json").is_file():
        raise ValueError("No coordinator progress or trial.json in WORK.")
    settings = configure(args)
    if args.command == "run":
        if args.start.previous and args.start.previous.resolve() in work.parents:
            raise ValueError("Keep the new work directory outside the previous store.")
        work.mkdir(mode=0o700, parents=True)
    elif args.command != "resume":
        trial = dict(source=str(args.source.resolve()), output=str(work),
                     epub=str(args.epub.resolve()), section=args.section)
        if args.attributes:
            trial["attributes"] = args.attributes
        exported = experiment("export", trial)
        if not exported["ok"]:
            raise ValueError(exported["error"])
    if args.command != "resume":
        coordinator.save(work / "batch.json", json.dumps(settings))
        if args.command != "run":
            coordinator.save(config, json.dumps(trial, ensure_ascii=False))
            log(args, "trial_export", result=exported)

    # An advisory lock is released even on a crash. A second resume must not
    # spend another turn on the pending request or race coordinator checkpoints.
    with args.journal.open("a", encoding="utf-8") as file:
        try:
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Another batch is active for this work directory.") from None
        advance(args, config)


def advance(args, config):
    work = args.work
    trial = None
    if config.is_file():
        trial = json.loads(config.read_text(encoding="utf-8"))
        if trial["output"] != str(work):
            raise ValueError("Trial directory moved.")
        result = trial_task(work, trial)
    elif args.command == "run":
        args.start.work = work
        result = coordinate(args, args.start)
    else:
        result = coordinate(args, coordinator.parse_args(["resume", str(work)]))
    if not result["ok"]:
        if args.command == "run" and not (work / "progress.json").is_file():
            recovery = "No progress saved. Correct the inputs and run again in a new work directory."
        else:
            recovery = "Resolve the error, then use resume in the same work directory."
        raise ValueError(f"Preparation failed. See {args.journal}. {recovery}")
    while not result.get("complete"):
        result = process(args, result["task"], trial)
    print(f"Complete · revision {result['revision']} · {work}")


def main(argv=None, *, default_provider=None):
    args = parse_args(argv, default_provider=default_provider)
    try:
        run(args)
    except Paused:
        print(f"Paused at --max-calls. Check usage before resuming {args.work}.")
        return 0
    except KeyboardInterrupt:
        if args.command == "run" and not (args.work / "progress.json").is_file():
            print("Interrupted before saving progress. Run again in a new work directory.", file=sys.stderr)
        else:
            print("Interrupted. Resume from the saved work directory.", file=sys.stderr)
        return 130
    except (OSError, ValueError, KeyError, RuntimeError) as exc:
        print(f"Stopped: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
