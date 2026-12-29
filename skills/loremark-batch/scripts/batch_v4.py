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
import subscription_cli
from batch import single_object
from batch_io import client, digest, load, lock, provider_options, safe, save

REPO = Path(__file__).resolve().parents[3]


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("command", choices=("run", "resume"))
    parser.add_argument("work", type=Path)
    parser.add_argument("--chapter", action="append", type=Path, help="one per chapter in reading order")
    parser.add_argument("--archive", type=Path, help="prior checked V4 timeline")
    parser.add_argument("--memory", type=Path, help="prior checked V4 handoffs")
    parser.add_argument("--soft-bytes", type=int)
    parser.add_argument("--max-request-bytes", type=int)
    parser.add_argument("--pause-on-large-gap", action="store_true", default=None)
    parser.add_argument("--accept-large-gap", metavar="SECTION", help="resume a paused section after inspection")
    parser.add_argument("--provider", choices=("claude", "codex", "antigravity", "agy"), required=True)
    parser.add_argument("--model")
    parser.add_argument("--effort")
    parser.add_argument("--subscription-checked", required=True, action="store_true",
                        help="confirm account, remaining subscription allowance and overage settings")
    parser.add_argument("--max-calls", required=True, type=int, help="new turns this invocation, including A+")
    parser.add_argument("--timeout", type=int, default=1800)
    args = parser.parse_args(argv)
    if any(n is not None and n <= 0 for n in (args.max_calls, args.timeout, args.soft_bytes, args.max_request_bytes)):
        parser.error("Call, time and size limits must be positive.")
    if args.command == "run" and (not args.chapter or args.accept_large_gap):
        parser.error("run requires --chapter and cannot accept a gap in advance.")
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
    pin = dict(version=4, work=str(args.work), provider=args.provider, model=model, effort=effort, chapters=chapters,
               archive=fingerprint(args.archive or (previous.get("archive") or {}).get("path")),
               memory=fingerprint(args.memory or (previous.get("memory") or {}).get("path")),
               soft_bytes=args.soft_bytes or previous.get("soft_bytes"),
               max_request_bytes=args.max_request_bytes or previous.get("max_request_bytes"),
               pause_on_large_gap=args.pause_on_large_gap or previous.get("pause_on_large_gap", False))
    if args.command == "resume" and pin != previous:
        raise ValueError("Changed inputs, baseline or provider settings. Restore the pinned batch.")
    return pin


def dart(options, pause):
    command = ["dart", "tool/story_v4/series_bundle.dart", "advance"]
    command.extend(f"--{k}={v}" for k, v in options.items() if v is not None)
    if pause:
        command.append("--pause-on-large-gap")
    run = subprocess.run(command, cwd=REPO, capture_output=True)
    if run.returncode:
        raise ValueError(f"Dart stopped. Inspect {options['out']} and verify the original inputs.")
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
        if digest(request) != status["request_sha256"]:
            raise ValueError("Modified request.")
        fields = {key: status[key] for key in ("section_id", "stage_sha256", "request_sha256", "request_bytes")}
        fields["stage"] = stage
        # Keep call markers independent of Dart's regenerable bundle.
        call = safe(self.work / "calls" / section / stage)
        call.mkdir(parents=True, exist_ok=True)
        marker, reply, answer = (safe(call / name) for name in ("calling.json", "reply.json", "answer.raw"))
        if reply.exists():
            receipt = load(reply)
            if (load(marker) != fields or any(receipt[k] != v for k, v in fields.items())
                    or digest(receipt["text"].encode()) != receipt["answer_sha256"]):
                raise ValueError("Reply checksum or stage mismatch.")
            self.log("reuse", **fields)
            text = receipt["text"]
        elif marker.exists() or answer.exists():
            raise ValueError(f"Unknown call outcome at {call}. Check subscription usage. No automatic retry.")
        else:
            if not self.remaining:
                self.log("paused", reason="max_calls", **fields)
                print("Paused at --max-calls.")
                return None
            if self.ask is None:
                self.ask = client(self.args, self.pin)
            self.remaining -= 1
            save(marker, fields)
            self.log("calling", **fields)
            started = time.monotonic()
            warning = None
            try:
                text, metadata = self.ask(request.decode(), timeout=self.args.timeout)
            except (claude_print.UsageWarning, subscription_cli.UsageWarning) as error:
                warning = error
                text, metadata = error.answer, error.metadata
            except (RuntimeError, OSError, KeyboardInterrupt):
                self.log("uncertain", **fields)
                raise
            stats = dict(fields, answer_sha256=digest(text.encode()), answer_bytes=len(text.encode()),
                         elapsed_s=time.monotonic() - started, warning=bool(warning), metadata=metadata)
            save(reply, dict(stats, text=text))
            usage = metadata["usage"]
            total = usage["input_tokens"] + usage["output_tokens"]
            if self.pin["provider"] == "claude":
                total += usage.get("cache_read_input_tokens", 0) + usage.get("cache_creation_input_tokens", 0)
            else:
                total = usage.get("total_tokens", total)
            self.log("response", total_tokens=total, **stats)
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
                or receipt["answer_sha256"] != answer_hash
                or digest(receipt["text"].encode()) != answer_hash
                or digest(safe(call / "answer.raw").read_bytes()) != answer_hash
                or receipt["stage_sha256"] != binding[f"{stage}_stage_sha256"]):
            raise ValueError("Saved response differs from the checked chapter stage.")

    def run(self):
        archive = (self.pin["archive"] or {}).get("path")
        expected = (self.pin["archive"] or {}).get("sha256")
        for item in self.pin["chapters"]:
            section = item["section_id"]
            bundle = safe(self.work / "bundles" / section)
            output = safe(self.work / "archives" / f"{section}.json")
            options = {"out": bundle, "save": output, "chapter": item["path"], "archive": archive,
                       "memory": (self.pin["memory"] or {}).get("path"),
                       "soft-bytes": self.pin["soft_bytes"], "max-request-bytes": self.pin["max_request_bytes"]}
            # Later inputs or the preceding output may have been edited
            # while a previous chapter's model calls were in flight.
            if (digest(safe(Path(item["path"])).read_bytes()) != item["sha256"]
                    or (archive and digest(safe(Path(archive)).read_bytes()) != expected)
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
                opts = dict(options)
                opts["review" if stage == "review" else "answer"] = answer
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
                save(commit, status)
            archive = output
            expected = digest(output.read_bytes())
        print(f"Complete · {archive}")


def run(args):
    if args.command == "run":
        args.work.mkdir(mode=0o700, parents=True)
    with lock(args.work, name=".batch-v4.lock"):
        path = args.work / "batch.json"
        previous = load(path) if args.command == "resume" else {}
        pin = settings(args, previous)
        if args.command == "run":
            save(path, pin)
        Batch(args, pin).run()


def main(argv=None):
    args = parse_args(argv)
    try:
        run(args)
    except KeyboardInterrupt:
        print("Interrupted. Inspect receipts and check usage before resuming.", file=sys.stderr)
        return 130
    except (OSError, KeyError, ValueError, TypeError, RuntimeError) as exc:
        print(f"Stopped: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
