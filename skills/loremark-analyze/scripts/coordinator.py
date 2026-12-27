#!/usr/bin/env python3
"""Advance one private volume at a time. Run from the Loremark repository root."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

HELPER = Path(__file__).with_name("bundle_helper.py")


def is_batch_work(work):
    # Both modes use progress.json. Legacy Claude batches predate batch.json.
    return any((work / name).exists() for name in (
        "batch.json", "trial.json", "claude.jsonl", "codex.jsonl", "antigravity.jsonl"
    ))


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    start = commands.add_parser("start", help="choose the scope and prepare the first request")
    start.add_argument("--epub", type=Path, required=True)
    start.add_argument("--previous", type=Path, help="previous volume's store")
    start.add_argument("--previous-epub", type=Path)
    mode = start.add_mutually_exclusive_group()
    mode.add_argument("--full", action="store_true", help="inherit without selection")
    mode.add_argument("--attributes", choices=["all"], help="expand selected history")
    start.add_argument("--original", action="store_true", help="page without --compact")
    start.add_argument("--sections", help="comma-separated IDs instead of main text")
    start.add_argument("--from", dest="first", help="first eligible section ID (inclusive)")
    start.add_argument("--through", help="last eligible section ID (inclusive)")
    start.add_argument("--skip", help="comma-separated IDs to exclude")
    step = commands.add_parser("step", help="accept one answer and prepare the next request")
    resume = commands.add_parser("resume", help="reconcile with status without applying answers")
    retry = resume.add_mutually_exclusive_group()
    retry.add_argument("--fresh", action="store_true", help="replace the pending bundle")
    retry.add_argument("--reselect", action="store_true", help="restart opening selection")
    for cmd in (start, step, resume):
        cmd.add_argument("work", type=Path)
    args = parser.parse_args(argv)
    if args.command == "start":
        if bool(args.previous) != bool(args.previous_epub):
            parser.error("supply both --previous and --previous-epub")
        if (args.attributes or args.full) and not args.previous:
            parser.error("--attributes and --full require previous volume inputs")
    return args


def scope(args, sections):
    ids = list(sections)
    include = set(args.sections.split(",")) if args.sections is not None else {
        key for key, row in sections.items() if row["main_text"]
    }
    omit = set(args.skip.split(",")) if args.skip is not None else set()
    unknown = (include | omit | {args.first, args.through}) - set(ids) - {None}
    if unknown:
        raise ValueError(f"Unknown section IDs: {sorted(unknown)}")
    start = ids.index(args.first) if args.first else 0
    end = ids.index(args.through) + 1 if args.through else len(ids)
    eligible = include - omit
    selected = [key for key in ids[start:end] if key in eligible]
    if not selected:
        raise ValueError("Empty scope. Check the section IDs and range.")
    return selected


def invoke(command):
    result = subprocess.run(command, capture_output=True, encoding="utf-8")
    if result.returncode and not result.stdout.strip():
        raise ValueError(result.stderr.strip() or f"{command[0]} failed")
    data = json.loads(result.stdout)
    if result.returncode and data.get("ok") is not False:
        raise ValueError(result.stderr.strip() or str(data))
    return data


def offline(command, **options):
    return invoke(["dart", "run", "tool/story_update/offline.dart", command, "--json",
                   *(f"--{key}={value}" for key, value in options.items())])


def save(path, text):
    temp = path.with_suffix(path.suffix + ".tmp")
    temp.write_text(text, encoding="utf-8")
    temp.replace(path)


def warning_key(issue):
    # Paths of newly introduced entities change once they enter the history.
    return [issue["code"], issue["record_id"], issue["message"]]


def advance(args, output):
    work = args.work.resolve()
    progress = work / "progress.json"
    if args.command == "start":
        if progress.exists() or (work / "CHECKPOINT.md").exists() or (work / "run.jsonl").exists():
            raise ValueError("Existing progress. Use resume or a separate work directory.")
        state = dict(epub=str(args.epub.resolve()), compact=not args.original,
                     previous={}, selection=None, pending=None, warnings=[], issues=[])
    else:
        state = json.loads(progress.read_text(encoding="utf-8"))
    book = {"epub": state["epub"], "store": work / "store"}
    status = offline("status", **book)
    if not status["ok"]:
        raise ValueError(status["error"])
    sections = {row["section_id"]: row for row in status["sections"]}
    if args.command == "start":
        mode = "standalone"
        if args.previous:
            if status["processed_count"]:
                raise ValueError("Opening flags cannot change a committed volume.")
            state["previous"] = {"previous": str(args.previous.resolve()),
                                 "previous-epub": str(args.previous_epub.resolve())}
            mode = "full" if args.full else "selection"
            if args.attributes:
                mode = "selection+all"
        elif status["series"]:
            mode = "frozen selection" if "selection_id" in status else "frozen full"
        state.update(mode=mode, epub_sha256=status["epub_sha256"],
                     sections=scope(args, sections))
        work.mkdir(parents=True, exist_ok=True)
    elif state["epub_sha256"] != status["epub_sha256"]:
        raise ValueError("EPUB changed since start. Use a separate work directory.")

    ids = state["sections"]
    done = [key for key in ids if sections[key]["status"] == "processed"]
    target = next((key for key in ids if key not in done), None)
    opening = state["previous"].copy() if not status["processed_count"] else {}
    selecting = bool(opening) and state["mode"] != "full"
    if state.get("revision", 0) > status["revision"]:
        raise ValueError("Store rolled back or missing. Verify before starting a new run.")
    if (state.get("revision") != status["revision"] or
            (state["pending"] and state["pending"]["section"] != target)):
        state.update(revision=status["revision"], pending=None)
    if args.command == "resume":
        if args.reselect and not selecting:
            raise ValueError("No opening selection to restart.")
        if args.reselect or args.fresh:
            if args.reselect or (state["pending"] or {}).get("kind") == "select":
                state["selection"] = None
            state["pending"] = None

    def checkpoint():
        output.update(revision=state["revision"], processed=len(done), total=len(ids))
        save(progress, json.dumps(state, ensure_ascii=False, indent=2) + "\n")
        save(work / "CHECKPOINT.md", "\n".join([
            "# Loremark volume", "",
            f"- EPUB: {state['epub']} ({state['epub_sha256']})",
            f"- Carryover: {state['mode']}, selection: {state['selection']}",
            f"- Revision: {state['revision']}, completed: {len(done)}/{len(ids)}",
            f"- Next: {target}, bundle: {(state['pending'] or {}).get('bundle')}",
            f"- Excluded: {', '.join(key for key in sections if key not in ids)}",
            f"- Prior-volume warnings: {len(state['warnings'])}, "
            f"latest record warnings: {len(state['issues'])}. Full details in run.jsonl.", "",
            *(f"- [{'x' if key in done else ' '}] {key}" for key in ids), "",
        ]))

    def log(event, **details):
        with (work / "run.jsonl").open("a", encoding="utf-8") as file:
            row = dict(time=datetime.now(timezone.utc).isoformat(), event=event,
                       section=target, **details)
            print(json.dumps(row, ensure_ascii=False), file=file)

    def call(command, bundle, **options):
        output["stage"] = command
        size = Path(options["answer"]).stat().st_size if "answer" in options else None
        result = offline(command, **book, **opening, bundle=bundle, **options)
        accepted = result["ok"] and (command != "apply" or result.get("status") == "committed")
        if command == "apply" and accepted:
            output["committed"] = target
        log(command, bundle=str(bundle), result=result, answer_bytes=size)
        for warning in result["warnings"]:
            if warning not in state["warnings"]:
                state["warnings"].append(warning)
                output.setdefault("warnings", []).append(warning)
        issues = result["issues"]
        if not accepted:
            output.setdefault("issues", []).extend(i for i in issues if i["severity"] == "error")
            raise ValueError(result.get("error") or f"{command} did not commit")
        if command == "apply":
            # Quote repairs may contain source text. Keep the details in the private log.
            output["issues"] = [
                {k: v for k, v in i.items() if k != "message"} for i in issues
                if not i.get("record_id") or warning_key(i) not in state["issues"]
            ]
            state["issues"] = [warning_key(i) for i in issues if i.get("record_id")]
        for key in ("selected_count", "candidate_count"):
            if key in result:
                output[key] = result[key]
        return result

    def prepare(command):
        if command == "select" and not (work / "selection").exists():
            bundle = str(work / "selection")
        else:
            directory = work / "bundles"
            directory.mkdir(exist_ok=True)
            prefix = "selection" if command == "select" else target
            bundle = tempfile.mkdtemp(prefix=prefix + "-", dir=directory)
        result = call(command, bundle, **({"section": target} if command == "export" else {}))
        if command == "select":
            state["selection"] = bundle
        elif "selection" in opening and not {"selected_count", "candidate_count"} <= result.keys():
            raise ValueError("Missing opening selection counts.")
        state["pending"] = dict(kind=command, section=target, bundle=bundle)

    def check_target():
        output["stage"] = "scope"
        if target and sections[target]["status"] != "pending":
            row = sections[target]
            raise ValueError(f"{target} is {row['status']}: {row.get('problem') or 'check scope'}")

    check_target()
    if args.command == "start":
        # Freeze a valid scope before the first export so it can be resumed.
        checkpoint()
    try:
        pending = state["pending"]
        if selecting and state["selection"]:
            opening["selection"] = state["selection"]
            if state["mode"] == "selection+all":
                opening["attributes"] = "all"
        if pending and args.command == "step":
            output["stage"] = "answer"
            answer = Path(pending["bundle"]) / "answer.json"
            if not answer.is_file():
                raise ValueError(f"Missing {answer}")
            if pending["kind"] == "select":
                prepare("export")
            else:
                committed = call("apply", pending["bundle"], section=target, answer=answer)
                done.append(target)
                target = next((key for key in ids if key not in done), None)
                state.update(revision=committed["revision"], pending=None)
                opening.clear()
                selecting = False
                checkpoint()
                check_target()
        if not target:
            output["complete"] = True
            return
        if not state["pending"]:
            prepare("select" if selecting and not state["selection"] else "export")
        task = state["pending"]
        bundle = Path(task["bundle"])
        request = str(bundle / "request.txt")
        output["stage"] = "plan"
        plan = invoke([sys.executable, str(HELPER), "plan", request,
                       *(["--compact"] if state["compact"] else [])])
        output["task"] = dict(kind=task["kind"], section=target, request=request,
                              answer=str(bundle / "answer.json"), pages=plan["pages"],
                              compact=state["compact"])
        log("plan", **{k: v for k, v in output["task"].items() if k != "section"})
    except (OSError, ValueError, KeyError):
        output.update(section=target, pending=state["pending"])
        raise
    finally:
        checkpoint()


def main(argv=None):
    args = parse_args(argv)
    output = {"ok": True, "stage": "status"}
    try:
        # The batch runner calls advance() directly under its journal lock.
        if is_batch_work(args.work):
            raise ValueError("This is a CLI batch. Use loremark-batch to resume it.")
        advance(args, output)
        output.pop("stage")
    except (OSError, ValueError, KeyError) as error:
        output.update(ok=False, error=str(error))
    print(json.dumps(output, ensure_ascii=False))
    return 0 if output["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
