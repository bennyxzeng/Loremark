#!/usr/bin/env python3
"""Serial subscription CLI requests for an initialized Loremark V3 series."""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from functools import partial
from pathlib import Path

import claude_print
import subscription_cli
from batch import single_object

REPO = Path(__file__).resolve().parents[3]


class Paused(Exception):
    """The next fresh model call would exceed the per-invocation allowance."""


class Rejected(Exception):
    """The operator must inspect and explicitly retry this action."""


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("command", choices=("run", "resume"))
    parser.add_argument("work", type=Path, help="new private directory for run, same directory on resume")
    parser.add_argument("--root", required=True, type=Path, help="initialized Dart V3 series")
    parser.add_argument("--provider", required=True, choices=("claude", "codex", "antigravity", "agy"))
    parser.add_argument("--model")
    parser.add_argument("--effort")
    parser.add_argument("--subscription-checked", required=True, action="store_true",
                        help="confirm account, remaining subscription allowance and overage settings")
    parser.add_argument("--max-calls", required=True, type=int, help="all turns including independent reviews")
    parser.add_argument("--timeout", type=int, default=1800, help="seconds per model call")
    parser.add_argument("--budget-bytes", type=int, help="optional background budget for experiments")
    parser.add_argument("--quote-moved", choices=("on", "off"), help="adjacent paragraph correction (default on)")
    parser.add_argument("--quote-snapped", choices=("on", "off"), help="near quotation correction (default on)")
    parser.add_argument("--retry", action="store_true",
                        help="resume only: retry a rejected/uncertain packet or bundle after archiving it")
    args = parser.parse_args(argv)
    if min(args.timeout, args.max_calls, args.budget_bytes if args.budget_bytes is not None else 1) < 1:
        parser.error("Timeout, budget and max calls must be positive.")
    if args.retry and args.command != "resume":
        parser.error("--retry requires resume.")
    if args.provider == "agy":
        args.provider = "antigravity"
    if args.work.is_symlink():
        parser.error("WORK cannot be a symlink.")
    args.work, args.root = args.work.resolve(), args.root.resolve()
    if args.root == args.work or args.root in args.work.parents or args.work in args.root.parents:
        parser.error("Use separate WORK and series directories.")
    return args


def digest(data):
    return hashlib.sha256(data).hexdigest()


def safe(path):
    if path.is_symlink() or path.resolve() != path:
        raise ValueError(f"Unexpected symlink at {path}")
    return path


def load(path):
    return single_object(safe(path).read_text(encoding="utf-8"))


def save(path, data):
    safe(path)
    if not isinstance(data, bytes):
        data = json.dumps(data, ensure_ascii=False).encode()
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
        try:
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
            os.replace(file.name, path)
        finally:
            Path(file.name).unlink(missing_ok=True)


@contextmanager
def lock(directory):
    with safe(directory / ".batch-v3.lock").open("a") as file:
        try:
            fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError(f"Another batch is active at {directory}.") from None
        yield


def dart(root, command, **options):
    args = ["dart", "tool/story_v3/cli.dart", command, "--json", f"--root={root}"]
    args += [f"--{key.replace('_', '-')}={value}" for key, value in options.items() if value is not None]
    run = subprocess.run(args, cwd=REPO, capture_output=True)
    try:
        result = single_object(run.stdout.decode())
    except ValueError:
        raise RuntimeError(f"Dart {command} returned no valid result. Check the SDK and dependencies.") from None
    if run.returncode or result.get("ok") is not True:
        error = result.get("error", f"Dart {command} failed")
        if command in ("audit-draft", "apply-chapter", "apply-briefing") and error.startswith("FormatException:"):
            raise Rejected(error)
        raise RuntimeError(f"Dart {command} failed. Check the series and bundle before resuming.")
    return result


def settings(args, status, previous):
    if args.provider != previous.get("provider", args.provider):
        raise ValueError("Use the original provider on resume.")
    model = args.model or previous.get("model")
    effort = args.effort or previous.get("effort")
    if args.provider == "claude":
        model, effort = model or claude_print.MODEL, effort or claude_print.EFFORT
        if (model, effort) != (claude_print.MODEL, claude_print.EFFORT):
            raise ValueError("Claude requires Claude Opus 5.6 at high effort.")
    else:
        model, effort = subscription_cli.options(args.provider, model, effort)
    scope = [{k: v[k] for k in ("volume_id", "epub_sha256", "targets", "inputs")}
             for v in status["volumes"]]
    if not scope:
        raise ValueError("Register at least one volume with the V3 CLI first.")
    pin = dict(version=3, root=str(args.root), work=str(args.work), scope=scope,
               initial_base=previous.get("initial_base", status["base_sha256"]),
               provider=args.provider, model=model, effort=effort,
               budget_bytes=args.budget_bytes or previous.get("budget_bytes"),
               quote_repair={key: (value == "on" if value else previous.get("quote_repair", {}).get(key, True))
                             for key, value in (("moved", args.quote_moved), ("snapped", args.quote_snapped))})
    if (previous or args.command == "resume") and pin != previous:
        raise ValueError("Series, scope or settings changed. Restore the pinned batch before resuming.")
    return pin


def client(args, pin):
    model, effort = pin["model"], pin["effort"]
    if args.provider == "claude":
        claude_print.preflight(subscription_checked=args.subscription_checked)
        return partial(claude_print.ask, model=model, effort=effort)
    return subscription_cli.SubscriptionCLI(args.provider, model, effort,
        subscription_checked=args.subscription_checked).ask


def position(status):
    return sum(len(v["committed"]) + int(v["briefing"]) for v in status["volumes"])


def task(status):
    if status["next"] == "done":
        return None
    return status["section_id"] or f'{status["volume_id"]}.briefing'


class Batch:
    def __init__(self, args, pin):
        self.args, self.pin = args, pin
        self.root, self.work = args.root, args.work
        self.progress = self.work / "progress.json"
        self.ask = None
        self.remaining = args.max_calls

    def log(self, event, **fields):
        row = dict(time=datetime.now(timezone.utc).isoformat(), event=event,
                   provider=self.args.provider, model=self.pin["model"], effort=self.pin["effort"], **fields)
        with safe(self.work / "journal.jsonl").open("a", encoding="utf-8") as file:
            print(json.dumps(row, ensure_ascii=False), file=file)
            file.flush()
            os.fsync(file.fileno())

    def checkpoint(self, state):
        save(self.progress, dict(state=state, base_sha256=self.status["base_sha256"],
                                position=position(self.status), task=task(self.status),
                                action=self.status["next"], volume_id=self.status["volume_id"]))

    def check_resume(self):
        if not self.progress.exists():
            if (self.pin["initial_base"] != self.status["base_sha256"]
                    or (self.work / "bundles").exists() or (self.work / "journal.jsonl").exists()):
                raise ValueError("Missing batch checkpoint. Inspect the current series and work first.")
            # Interrupted after persisting the settings but before starting any turn.
            self.checkpoint("ready")
            return
        prior = load(self.progress)
        if prior["base_sha256"] == self.status["base_sha256"]:
            return
        # The apply process may have died *after* committing the Dart head
        # but before writing our checkpoint. Accept only this exact bundle.
        if prior["state"] == "applying" and position(self.status) == prior["position"] + 1:
            volume = prior["volume_id"]
            folder = self.root / "volumes" / volume
            head = (folder / "volume_model.json" if prior["action"] == "chapter"
                    else self.root / "briefings" / f"{volume}_briefing.json")
            run = load(head)["provenance_sha256"]
            hashes = load(folder / "provenance" / run / "checksums.json")
            bundle = self.work / "bundles" / prior["task"]
            if (load(bundle / "manifest.json")["base_sha256"] == prior["base_sha256"]
                    and all(digest(safe(bundle / name).read_bytes()) == sha
                            for name, sha in hashes.items() if name != "merge.json")):
                self.log("recovered_commit", task=prior["task"])
                self.checkpoint("ready")
                return
        raise ValueError("Stale batch. Series advanced outside this work directory. Inspect status first.")

    def turn(self, folder, kind, request_hash, answer_name, issues=None):
        self.pending_folder = folder
        request = safe(folder / "request.txt").read_bytes()
        if digest(request) != request_hash:
            raise ValueError("Modified request. A fresh export is required.")
        reply, answer = safe(folder / "reply.json"), safe(folder / answer_name)
        marker = safe(folder / "calling.json")
        fields = dict(task=task(self.status), kind=kind, bundle=str(folder.relative_to(self.work)),
                      request_sha256=request_hash, request_bytes=len(request))
        if reply.exists():
            saved = load(reply)
            if saved["request_sha256"] != request_hash or digest(saved["text"].encode()) != saved["answer_sha256"]:
                raise ValueError("Saved reply does not match the request or checksum.")
            text = saved["text"]
            self.log("reuse", **fields)
        elif marker.exists() or answer.exists():
            raise Rejected("Unknown call outcome or missing reply receipt. Check usage before retrying.")
        else:
            if not self.remaining:
                raise Paused
            if self.ask is None:
                self.ask = client(self.args, self.pin)
            self.remaining -= 1
            save(marker, fields)
            self.log("calling", **fields)
            print(f"{fields['task']} · {kind} · {fields['request_bytes']} bytes", flush=True)
            started = time.monotonic()
            warning = None
            try:
                text, metadata = self.ask(request.decode(), timeout=self.args.timeout)
            except (claude_print.UsageWarning, subscription_cli.UsageWarning) as exc:
                warning = exc
                text, metadata = exc.answer, exc.metadata
            except (RuntimeError, OSError, KeyboardInterrupt):
                self.log("uncertain", **fields, elapsed_s=time.monotonic() - started)
                raise
            counts = metadata["usage"]
            total = counts["input_tokens"] + counts["output_tokens"]
            if self.args.provider == "claude":
                total += counts.get("cache_creation_input_tokens", 0) + counts.get("cache_read_input_tokens", 0)
            else:
                total = counts.get("total_tokens", total)
            stats = dict(**fields, elapsed_s=time.monotonic() - started, metadata=metadata,
                         total_tokens=total, answer_bytes=len(text.encode()), answer_sha256=digest(text.encode()),
                         warning=warning is not None)
            # Persist the original response and usage together, even if malformed.
            save(reply, dict(**stats, text=text))
            self.log("response", **stats)
            print(f"{kind} · {total} tokens · {stats['answer_bytes']} bytes returned", flush=True)
            if warning:
                self.checkpoint("warning")
                raise warning
        raw = text.encode()
        try:
            candidate = single_object(text)
        except (ValueError, RecursionError):
            raise Rejected(f"Expected one JSON object in {reply}.") from None
        # Attribute malformed decisions to their individual packet. The Dart
        # reconciler remains authoritative for evidence and merge semantics.
        if issues is not None:
            allowed = {item["id"]: item["actions"] for item in issues}
            rows = candidate.get("decisions")
            if (set(candidate) != {"decisions"} or not isinstance(rows, list)
                    or any(not isinstance(row, list) or len(row) != 3 or not isinstance(row[0], str)
                           or row[1] not in allowed.pop(row[0], []) for row in rows) or allowed):
                raise Rejected(f"Expected a decision per issue in {reply}.")
        if answer.exists():
            if answer.read_bytes() != raw:
                raise ValueError("Validated answer differs from the saved response.")
        else:
            save(answer, raw)
        self.pending_folder = None

    def advance(self, bundle):
        chapter = self.status["next"] == "chapter"
        kind = self.status["next"]
        exported = dart(self.root, f"export-{kind}", bundle=bundle,
                        budget_bytes=self.pin["budget_bytes"] if chapter else None,
                        **({f"quote_{k}": "on" if v else "off"
                            for k, v in self.pin["quote_repair"].items()} if chapter else {}))
        if exported["base_sha256"] != self.status["base_sha256"]:
            raise ValueError("Series changed during export.")
        self.log("export", task=task(self.status), metrics=exported["metrics"])
        self.turn(bundle, kind, exported["request_sha256"], "draft_answer.json" if chapter else "answer.json")
        if chapter:
            audit = dart(self.root, "audit-draft", bundle=bundle)
            self.log("audit", task=task(self.status), packets=audit["reconcile_count"], metrics=audit["metrics"])
            for packet in audit["packets"]:
                folder = safe(bundle / packet["request"]).parent
                if folder.parent != bundle or folder / "answer.json" != bundle / packet["answer"]:
                    raise ValueError("Unexpected packet path.")
                self.turn(folder, "reconcile", packet["request_sha256"], "answer.json", packet["issues"])
        self.checkpoint("applying")
        result = dart(self.root, f"apply-{kind}", bundle=bundle)
        self.log("committed", task=task(self.status), base_sha256=result["base_sha256"],
                 repairs=len(result.get("repairs", [])) +
                 sum(d["reason"] == "quote_repair" for d in result.get("diagnostics", [])))
        print(f"Committed {task(self.status)}", flush=True)
        return result["base_sha256"]

    def run(self, status):
        self.status = status
        if self.args.command == "resume":
            self.check_resume()
        else:
            self.checkpoint("ready")
        while self.status["next"] != "done":
            bundle = safe(self.work / "bundles" / task(self.status))
            self.pending_folder = None
            if self.args.retry:
                failed = [folder for folder in [bundle, *bundle.glob("reconcile-*")]
                          if (folder / "rejected.json").exists() or
                          ((folder / "calling.json").exists() and not (folder / "reply.json").exists())]
                if len(failed) != 1:
                    raise ValueError("No rejected or uncertain action to retry. Use resume without --retry.")
                rejected = self.work / "rejected"
                safe(rejected).mkdir(exist_ok=True)
                target = safe(failed[0])
                target.rename(rejected / f"{bundle.name}-{target.name}-{time.time_ns()}")
                self.log("retry", task=task(self.status), scope=target.name)
                self.args.retry = False
            self.checkpoint("pending")
            try:
                committed = self.advance(bundle)
            except Paused:
                self.checkpoint("paused")
                self.log("paused", task=task(self.status))
                print("Paused at --max-calls. Check usage before resuming.")
                return
            except Rejected as exc:
                target = self.pending_folder or bundle
                if target.exists():
                    save(target / "rejected.json", {"error": str(exc)})
                self.checkpoint("rejected")
                self.log("rejected", task=task(self.status), scope=target.name)
                raise ValueError(f"Inspect {target}. Use resume --retry to archive and redo this action.") from None
            self.status = dart(self.root, "status")
            settings(self.args, self.status, self.pin)
            if self.status["base_sha256"] != committed:
                raise ValueError("Series advanced during the batch. Check status before resuming.")
            self.checkpoint("ready")
        self.checkpoint("complete")
        self.log("complete", position=position(self.status))
        print(f"Complete · {self.root}")


def run(args):
    if not (args.root / "series.json").is_file():
        raise ValueError("Initialize the V3 series and register volumes first.")
    with lock(args.root):
        status = dart(args.root, "status")
        pin_file = args.work / "batch.json"
        previous = load(pin_file) if args.command == "resume" else {}
        pin = settings(args, status, previous)
        if args.command == "run":
            args.work.mkdir(mode=0o700, parents=True)
        with lock(args.work):
            if args.command == "run":
                save(pin_file, pin)
            Batch(args, pin).run(status)


def main(argv=None):
    args = parse_args(argv)
    try:
        run(args)
    except KeyboardInterrupt:
        print("Interrupted. Inspect status and check usage before resuming.", file=sys.stderr)
        return 130
    except (OSError, KeyError, RuntimeError, ValueError) as exc:
        print(f"Stopped: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
