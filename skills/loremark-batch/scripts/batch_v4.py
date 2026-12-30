#!/usr/bin/env python3
"""Run a pinned sequence of V4 chapter JSON inputs. Dart owns audit and commit."""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

import claude_print
import openai_api
import subscription_cli
from batch import single_object
from batch_io import client, digest, load, lock, provider_options, safe, save
from output_limit import OutputLimit, check_length

REPO = Path(__file__).resolve().parents[3]
WINDOW_KEYS = ("window-tokens", "draft-reserve", "review-reserve", "briefing-reserve", "buffer-percent", "tokens-per-byte")


def token_counts(provider, usage):
    """Claude reports cache traffic separately. The other providers include it in input."""
    incoming, output = usage["input_tokens"], usage["output_tokens"]
    if provider == "openai" and not {"cached_input_tokens", "total_tokens"} <= usage.keys():
        raise ValueError("Missing OpenAI token counts. Inspect the saved response.")
    if provider == "claude":
        written = usage.get("cache_creation_input_tokens", 0)
        read = usage.get("cache_read_input_tokens", 0)
    else:
        written = usage.get("cache_write_input_tokens", 0)
        read = usage.get("cached_input_tokens", usage.get("cache_read_tokens", 0))
        incoming -= written + read
    result = dict(uncached_input_tokens=incoming, cache_write_tokens=written,
                  cache_read_tokens=read, output_tokens=output)
    total = sum(result.values())
    if (any(type(n) is not int or n < 0 for n in result.values())
            or usage.get("total_tokens", total) != total):
        raise ValueError("Inconsistent token counts. Inspect the saved response.")
    return dict(result, total_tokens=total)


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("command", choices=("run", "resume", "briefing"),
                        help="briefing sends one separate volume handoff after all pinned chapters are committed")
    parser.add_argument("work", type=Path)
    parser.add_argument("--chapter", action="append", type=Path, help="one per chapter in reading order")
    parser.add_argument("--archive", type=Path, help="prior checked V4 timeline")
    parser.add_argument("--memory", type=Path, help="prior checked V4 handoffs")
    parser.add_argument("--soft-bytes", type=int)
    parser.add_argument("--max-request-bytes", type=int)
    parser.add_argument("--window-profiles", type=Path)
    for key in WINDOW_KEYS:
        parser.add_argument("--" + key, type=float if key == "tokens-per-byte" else int)
    parser.add_argument("--pause-on-large-gap", action="store_true", default=None)
    parser.add_argument("--accept-large-gap", metavar="SECTION", help="resume a paused section after inspection")
    parser.add_argument("--accept-long-section", metavar="SECTION")
    parser.add_argument("--accept-oversized-review", metavar="SECTION")
    parser.add_argument("--provider", choices=("claude", "codex", "antigravity", "agy", "openai"), required=True)
    parser.add_argument("--model")
    parser.add_argument("--effort")
    billing = parser.add_mutually_exclusive_group(required=True)
    billing.add_argument("--subscription-checked", action="store_true",
                         help="confirm account, remaining subscription allowance and overage settings")
    billing.add_argument("--api-billing-checked", action="store_true",
                         help="confirm authorization and budget for paid OpenAI API calls")
    parser.add_argument("--max-calls", required=True, type=int, help="new turns this invocation, including A+")
    parser.add_argument("--timeout", type=int, default=1800)
    args = parser.parse_args(argv)
    if (args.provider == "openai") != args.api_billing_checked:
        parser.error("OpenAI API requires --api-billing-checked. CLI providers require --subscription-checked.")
    if any(n is not None and n <= 0 for n in (args.max_calls, args.timeout, args.soft_bytes, args.max_request_bytes)):
        parser.error("Call, time and size limits must be positive.")
    if args.command == "run" and (not args.chapter or args.accept_large_gap or args.accept_long_section
                                  or args.accept_oversized_review):
        parser.error("run requires --chapter. Inspect warnings before accepting on resume.")
    if args.provider == "agy":
        args.provider = "antigravity"
    if args.work.is_symlink():
        parser.error("WORK cannot be a symlink.")
    args.work = args.work.resolve()
    return args


def fingerprint(path):
    if not path:
        return None
    resolved = Path(path).resolve(strict=True)
    return {"path": str(resolved), "sha256": digest(safe(resolved).read_bytes())}


def settings(args, previous):
    if args.provider == "openai":
        model, effort = openai_api.options(args.model or previous.get("model"), args.effort or previous.get("effort"))
    else:
        model, effort = provider_options(args, previous)
    chapters = []
    volume, number = None, 0
    for path in args.chapter or [item["path"] for item in previous["chapters"]]:
        source = fingerprint(path)
        section = load(Path(source["path"])).get("section_id", "")
        match = re.fullmatch(r"v([1-9]\d*)\.section-(\d{3,})", section)
        if not match or int(match[2]) <= 0 or str(int(match[2])).zfill(3) != match[2]:
            raise ValueError("Invalid chapter ID.")
        if chapters and (match[1] != volume or int(match[2]) <= number):
            raise ValueError("Supply chapters of one volume in ascending order. Handoffs are separate.")
        volume, number = match[1], int(match[2])
        chapters.append(dict(source, section_id=section))
    window = {**previous.get("window", {})}
    for key in WINDOW_KEYS:
        value = getattr(args, key.replace("-", "_"))
        if value is not None:
            window[key] = value
    pin = dict(version=4, work=str(args.work), provider=args.provider, model=model, effort=effort, chapters=chapters,
               window=window,
               profiles=fingerprint(args.window_profiles or (previous.get("profiles") or {}).get("path")),
               archive=fingerprint(args.archive or (previous.get("archive") or {}).get("path")),
               memory=fingerprint(args.memory or (previous.get("memory") or {}).get("path")),
               soft_bytes=args.soft_bytes or previous.get("soft_bytes"),
               max_request_bytes=args.max_request_bytes or previous.get("max_request_bytes"),
               pause_on_large_gap=args.pause_on_large_gap or previous.get("pause_on_large_gap", True))
    if args.command != "run" and pin != previous:
        raise ValueError("Changed inputs, baseline or provider settings. Restore the pinned batch.")
    return pin


def dart(options, pause=False, *, action="advance"):
    command = ["dart", "tool/story_v4/series_bundle.dart", action]
    command.extend(f"--{k}={v}" for k, v in options.items() if v is not None)
    if pause:
        command.append("--pause-on-large-gap")
    run = subprocess.run(command, cwd=REPO, capture_output=True)
    if run.returncode:
        # Surface numeric diagnostics only. Other Dart exceptions may quote
        # private input or a malformed reply.
        if b"Request exceeds input window" in run.stderr:
            raise ValueError(single_object(run.stderr.decode())["error"])
        if b"Suspected max_tokens" in run.stderr:
            raise ValueError(f"Suspected max_tokens truncation. Check output limit at {options['out']}.")
        raise ValueError(f"Dart stopped during {action}. Inspect {options.get('out') or options['work']} "
                         "and verify the original inputs.")
    return single_object(run.stdout.decode())


class Batch:
    def __init__(self, args, pin):
        self.args, self.pin, self.work = args, pin, args.work
        self.ask = None
        self.remaining = args.max_calls

    def log(self, event, **fields):
        row = dict(time=datetime.now(timezone.utc).isoformat(), event=event,
                   provider=self.pin["provider"], model=self.pin["model"], effort=self.pin["effort"], **fields)
        with safe(self.work / "journal.jsonl").open("a", encoding="utf-8") as journal:
            print(json.dumps(row, ensure_ascii=False), file=journal)
            journal.flush()
            os.fsync(journal.fileno())

    def turn(self, folder, status):
        stage = status["next"]
        section = status["section_id"]
        request = safe(folder / "request.txt").read_bytes()
        schema = safe(folder / "schema.json").read_bytes()
        if digest(request) != status["request_sha256"] or digest(schema) != status["schema_sha256"]:
            raise ValueError("Modified request or schema.")
        fields = {key: status[key] for key in ("section_id", "stage_sha256", "request_sha256", "request_bytes",
                                              "section_bytes", "background_bytes")}
        fields["review_request_bytes"] = status.get("review_bytes", 0)
        fields["stage"] = stage
        # Keep call markers independent of Dart's regenerable bundle.
        call = safe(self.work / "calls" / section / stage)
        call.mkdir(parents=True, exist_ok=True)
        marker, reply, answer = (safe(call / name) for name in ("calling.json", "reply.json", "answer.raw"))
        if safe(call / "stopped.json").exists():
            raise ValueError(f"Stopped after max_tokens truncation at {call}. No automatic retry.")
        if reply.exists():
            receipt = load(reply)
            if (load(marker) != fields or any(receipt[k] != v for k, v in fields.items())
                    or receipt["tokens"] != token_counts(self.pin["provider"], receipt["metadata"]["usage"])
                    or digest(receipt["text"].encode()) != receipt["answer_sha256"]):
                raise ValueError("Reply checksum or stage mismatch.")
            self.log("reuse", **fields)
            text = receipt["text"]
        elif marker.exists() or answer.exists():
            raise ValueError(f"Unknown call outcome at {call}. Check provider usage. No automatic retry.")
        else:
            window = status[stage + "_window"]
            for reason in window["warnings"]:
                self.log("warning", reason=reason, window=window, **fields)
                print(f"Warning · {section} · {reason} · body {status['section_bytes']} B · "
                      f"{stage} {len(request)} B · {status.get('issues', 0)} questions · "
                      f"input estimate {window['estimated_input_tokens']}/{window['safe_input_tokens']}")
                if reason == "long_section_yellow":
                    continue
                flag = "accept_long_section" if stage == "draft" else "accept_oversized_review"
                if getattr(self.args, flag) != section:
                    self.log("paused", reason=reason, **fields)
                    print(f"Paused before sending. Inspect first, then resume --{flag.replace('_', '-')}={section}.")
                    return None
                self.log("accepted_warning", reason=reason, **fields)
            if not self.remaining:
                self.log("paused", reason="max_calls", **fields)
                print("Paused at --max-calls.")
                return None
            if self.ask is None:
                if self.pin["provider"] == "openai":
                    self.ask = openai_api.OpenAI(self.pin["model"], self.pin["effort"]).ask
                else:
                    self.ask = client(self.args, self.pin)
            self.remaining -= 1
            save(marker, fields)
            self.log("calling", **fields)
            started = time.monotonic()
            warning = None
            try:
                limits = {"max_output_tokens": window["reserve"]} if self.pin["provider"] == "openai" else {}
                text, metadata = self.ask(request.decode(), timeout=self.args.timeout, schema=schema.decode(), **limits)
                check_length(metadata, text)
            except OutputLimit as error:
                save(call / "truncated.raw", error.answer.encode())
                save(call / "stopped.json", dict(error=str(error), automatic_retries=0))
                self.log("stopped", reason="max_tokens", **fields)
                raise
            except (claude_print.UsageWarning, subscription_cli.UsageWarning) as error:
                warning = error
                text, metadata = error.answer, error.metadata
            except (RuntimeError, OSError, KeyboardInterrupt, subprocess.TimeoutExpired):
                self.log("uncertain", **fields)
                raise
            stats = dict(fields, answer_sha256=digest(text.encode()), answer_bytes=len(text.encode()),
                         elapsed_s=time.monotonic() - started, warning=bool(warning), metadata=metadata)
            try:
                tokens = token_counts(self.pin["provider"], metadata["usage"])
            except (ValueError, KeyError, TypeError):
                save(reply, dict(stats, text=text))
                self.log("stopped", reason="invalid_usage", **fields)
                raise
            if tokens["total_tokens"] > 100000:
                # Log the observation even if a usage warning stops the turn
                # before Dart can attach it to a committed chapter.
                bg = fields["background_bytes"]
                if tokens["output_tokens"] >= 20000:
                    cause = "high_output"
                elif stage == "review":
                    cause = "large_review"
                elif bg > 45000 or bg > fields["section_bytes"]:
                    cause = "large_background"
                else:
                    cause = "long_section"
                stats.update(token_observation_exceeded=True, main_cause=cause)
            save(reply, dict(stats, text=text, tokens=tokens))
            self.log("response", **tokens, **stats)
            if warning:
                raise warning
        raw = text.encode()
        if answer.exists() and answer.read_bytes() != raw:
            raise ValueError("Answer changed after receipt.")
        save(answer, raw)
        return answer

    def verify_response(self, section, stage, binding):
        call = safe(self.work / "calls" / section / stage)
        receipt = load(call / "reply.json")
        marker = load(call / "calling.json")
        answer_hash = binding[f"{stage}_sha256"]
        if (any(receipt[k] != v for k, v in marker.items())
                or receipt["tokens"] != token_counts(self.pin["provider"], receipt["metadata"]["usage"])
                or receipt["tokens"] != binding[f"{stage}_tokens"]
                or receipt["answer_sha256"] != answer_hash
                or digest(receipt["text"].encode()) != answer_hash
                or digest(safe(call / "answer.raw").read_bytes()) != answer_hash
                or receipt["stage_sha256"] != binding[f"{stage}_stage_sha256"]):
            raise ValueError("Saved response differs from the checked chapter stage.")

    def window_options(self):
        return {"window-profiles": (self.pin["profiles"] or {}).get("path"),
                "max-request-bytes": self.pin["max_request_bytes"], "provider": self.pin["provider"],
                "model": self.pin["model"], **self.pin["window"]}

    def briefing(self):
        sections = [item["section_id"] for item in self.pin["chapters"]]
        last = sections[-1]
        archive = safe(self.work / "archives" / f"{last}.json")
        for item in self.pin["chapters"]:
            section = item["section_id"]
            commit = safe(self.work / "calls" / section / "committed.json")
            if not commit.exists():
                raise ValueError("Complete all pinned chapters before requesting a briefing.")
            binding = load(self.work / "bundles" / section / "final" / "receipt.json")
            if (binding["input_sha256"] != item["sha256"] or binding["archive_sha256"] != load(commit)["sha256"]
                    or (section == last and binding["archive_sha256"] != load(archive)["sha256"])):
                raise ValueError("Chapter or archive changed before briefing.")
            for stage in ("draft", "review") if "review_sha256" in binding else ("draft",):
                self.verify_response(section, stage, binding)
        folder = safe(self.work / "briefing")
        memory = safe(self.work / "memory.json")
        volume = last.split(".")[0]
        if any(folder.glob("rejected-*")):
            raise ValueError("Inspect the rejected briefing. No automatic retry.")
        if not memory.exists():
            reply = safe(self.work / "calls" / last / "briefing" / "reply.json")
            if (folder / "receipt.json").exists() and not reply.exists():
                raise ValueError("Existing handoff without a batch reply. Check usage before continuing.")
            options = {"out": folder, "volume": volume, "archive": archive,
                       "memory": (self.pin["memory"] or {}).get("path"), **self.window_options()}
            status = dart(options, action="prepare-briefing")
            if status["coverage"] != sections or status["section_id"] != last:
                raise ValueError("Handoff coverage differs from the pinned batch.")
            answer = self.turn(folder, status)
            if not answer:
                return
            options.update({"save": memory, "answer": answer, "usage": answer.with_name("reply.json"),
                            "stage-sha256": status["stage_sha256"]})
            dart(options, action="commit-briefing")
        report = dart({"volume": volume, "work": self.work, "archive": archive, "memory": memory},
                      action="volume-report")
        path = safe(self.work / "volume-report.json")
        if path.exists():
            if load(path) != report:
                raise ValueError("Existing volume report differs from replay. Inspect both before replacing it.")
        else:
            save(path, report)
        print(f"Complete · {memory} · {path}")

    def run(self):
        archive = (self.pin["archive"] or {}).get("path")
        expected = (self.pin["archive"] or {}).get("sha256")
        for item in self.pin["chapters"]:
            section = item["section_id"]
            bundle = safe(self.work / "bundles" / section)
            output = safe(self.work / "archives" / f"{section}.json")
            options = {"out": bundle, "save": output, "chapter": item["path"], "archive": archive,
                       "memory": (self.pin["memory"] or {}).get("path"),
                       "soft-bytes": self.pin["soft_bytes"], **self.window_options()}
            # Later inputs or the preceding output may have been edited
            # while a previous chapter's model calls were in flight.
            if (digest(safe(Path(item["path"])).read_bytes()) != item["sha256"]
                    or (archive and digest(safe(Path(archive)).read_bytes()) != expected)
                    or fingerprint(options["window-profiles"]) != self.pin["profiles"]
                    or fingerprint(options["memory"]) != self.pin["memory"]):
                raise ValueError("Chapter inputs or baseline changed during the batch.")
            pause = self.pin["pause_on_large_gap"]
            status = dart(options, pause)
            if status["next"] == "paused" and self.args.accept_large_gap == section:
                pause = False
                self.log("accepted_gap", section_id=section)
                status = dart(options, pause)
            while status["next"] != "done":
                stage = status["next"]
                if stage == "paused":
                    self.log("paused", section_id=section, reason="suspect_large_gap")
                    print(f"Paused at {section}. Inspect {bundle / 'audit_plan.json'} before --accept-large-gap.")
                    return
                if stage not in ("draft", "review") or status["section_id"] != section:
                    raise ValueError("Unexpected Dart stage.")
                folder = safe(bundle / "review") if stage == "review" else bundle
                if stage == "review":
                    self.verify_response(section, "draft", load(folder / "manifest.json"))
                    if status["suspect_large_gap"]:
                        print(f"Warning · {section} · suspect_large_gap")
                answer = self.turn(folder, status)
                if not answer:
                    return
                # The draft receipt may have changed while A+ was in flight.
                if stage == "review":
                    self.verify_response(section, "draft", load(folder / "manifest.json"))
                opts = dict(options)
                opts["review" if stage == "review" else "answer"] = answer
                opts["usage"] = answer.with_name("reply.json")
                opts["stage-sha256"] = status["stage_sha256"]
                status = dart(opts, pause)
            # This also runs after a crash between Dart publishing the
            # immutable archive and Python observing the commit.
            receipt = load(bundle / "final" / "receipt.json")
            for stage in ("draft", "review") if status["path"] == "A+" else ("draft",):
                self.verify_response(section, stage, receipt)
            commit = safe(self.work / "calls" / section / "committed.json")
            if commit.exists():
                if load(commit) != status:
                    raise ValueError("Committed archive changed.")
            else:
                self.log("committed", **status)
                if status.get("tokens", {}).get("token_observation_exceeded"):
                    print(f"Warning · {section} · token_observation_exceeded · "
                          f"{status['tokens']['total_tokens']} · {status['tokens']['main_cause']}")
                save(commit, status)
            archive = output
            expected = digest(output.read_bytes())
        print(f"Complete · {archive}")


def run(args):
    if args.command == "run":
        pin = settings(args, {})
        args.work.mkdir(mode=0o700, parents=True)
    with lock(args.work, name=".batch-v4.lock"):
        path = args.work / "batch.json"
        if args.command == "run":
            save(path, pin)
        else:
            pin = settings(args, load(path))
        batch = Batch(args, pin)
        if args.command == "briefing":
            batch.briefing()
        else:
            batch.run()


def main(argv=None):
    args = parse_args(argv)
    try:
        run(args)
    except KeyboardInterrupt:
        print("Interrupted. Inspect receipts and check usage before resuming.", file=sys.stderr)
        return 130
    except (OSError, KeyError, ValueError, TypeError, RuntimeError, subprocess.TimeoutExpired) as exc:
        print(f"Stopped: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
