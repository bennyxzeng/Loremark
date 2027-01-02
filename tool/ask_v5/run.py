#!/usr/bin/env python3
"""Run or replay V5 reader turns. Only Dart's bounded prompt goes to the CLI."""

import argparse
import json
import re
import subprocess
import sys
import time
from contextlib import nullcontext
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "skills/loremark-batch/scripts"))

import claude_print  # noqa: E402
import cli_v5  # noqa: E402
from batch_io import digest, load, lock, safe, save, single_object  # noqa: E402
from batch_v5 import check_usage  # noqa: E402
from output_limit import OutputLimit  # noqa: E402
from subscription_cli import NotSubmitted, SubscriptionCLI  # noqa: E402

PUBLIC = ROOT / "LAMS/v5/benchmarks/ask_eval_public.json"
PROMPTS = ROOT / "assets/ask_v5"
MODELS = (*claude_print.READER_MODELS, "gemini-4-neon", "gemini-helium")
LOCK_DIR = ROOT / ".scratch"
ROUNDS = 7
PROTOCOLS = ("grounded", "focused", "pilot", "careful", "guided")
ENGINE = ["tool/ask_v5/serve.dart"]
STRINGS = {"type": "array", "items": {"type": "string"}}
SCHEMA = json.dumps({
    "type": "object", "additionalProperties": False, "required": ["actions", "answer"],
    "properties": {
        "answer": {"type": "string"},
        "actions": {"type": "array", "items": {
            "type": "object", "additionalProperties": False, "properties": {
                "find_text": STRINGS, "volume": {"type": "integer"}, "read_ranges": STRINGS,
            },
        }},
    },
}, separators=(",", ":"))
# Each structured-output branch has its own complete set of required fields.
# This leaves the Dart action protocol unchanged, including optional volume.
_ACTION_FIELDS = {"find_text": STRINGS, "read_ranges": STRINGS, "volume": {"type": "integer"}}
_codex_schema = json.loads(SCHEMA)
_codex_schema["properties"]["actions"]["items"] = {"anyOf": [
    {"type": "object", "additionalProperties": False, "required": keys,
     "properties": {key: _ACTION_FIELDS[key] for key in keys}}
    for keys in (["find_text"], ["find_text", "volume"], ["read_ranges"])
]}
CODEX_SCHEMA = json.dumps(_codex_schema, separators=(",", ":"))


def provider(model):
    if model in claude_print.READER_MODELS:
        return "claude"
    if model in MODELS:
        return "antigravity"
    if isinstance(model, str) and re.fullmatch(r"gpt-[a-zA-Z0-9][a-zA-Z0-9._-]{0,122}", model):
        return "codex"
    raise ValueError("Expected a supported Claude/Gemini model or an explicit gpt- model ID.")


def serial_guard(args):
    if args.command != "run" or provider(args.model) != "codex":
        return nullcontext()
    # Different WORK directories must not start simultaneous Codex sessions.
    safe(LOCK_DIR).mkdir(mode=0o700, exist_ok=True)
    return lock(LOCK_DIR, name=".ask-v5-codex.lock")


def fingerprint(data):
    return digest(json.dumps(data, ensure_ascii=False, sort_keys=True, allow_nan=False).encode())


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("run", allow_abbrev=False)
    replay = commands.add_parser("replay", allow_abbrev=False)
    replay.add_argument("--through", metavar="TURN_KEY",
                        help="verify only the completed prefix ending at this result, including its history")
    for command in (run, replay):
        command.add_argument("work", type=Path)
        command.add_argument("--dart", default="dart", help="Dart SDK executable")
    run.add_argument("--sources", type=Path, required=True)
    run.add_argument("--model", required=True, help=", ".join(MODELS) + ", or gpt-… via Codex CLI")
    run.add_argument("--effort", choices=claude_print.READER_EFFORTS)
    run.add_argument("--persona", choices=("A", "B", "none"), default="A",
                     help="reader voice A (default), B, or none to omit the entire persona template")
    run.add_argument("--protocol", choices=PROTOCOLS, default="grounded",
                     help="evidence instructions (default grounded)")
    run.add_argument("--pinyin", type=Path, help="enable local homophone suggestions")
    run.add_argument("--review", action="store_true",
                     help="request one final citation check within the same per-turn budget")
    repair = run.add_mutually_exclusive_group()
    repair.add_argument("--confirm-echo", metavar="RECEIPT_SHA256",
                        help="accept one inspected, byte-identical duplicate lookup in an existing receipt")
    repair.add_argument("--confirm-text", metavar="RECEIPT_SHA256",
                        help="use one inspected citation-bearing plaintext receipt as the entire answer")
    repair.add_argument("--confirm-lookup", metavar="RECEIPT_SHA256",
                        help="accept one inspected lookup object followed by a stray character")
    run.add_argument("--max-calls", type=int, required=True, help="new requests this invocation")
    run.add_argument("--subscription-checked", action="store_true", required=True,
                     help="confirm CLI login, subscription allowance and overage settings")
    group = run.add_mutually_exclusive_group(required=True)
    group.add_argument("--cases", help="public: standard, noisy, all or CSV like RY-05,R86-08:n")
    group.add_argument("--question", help="single question with --book, --section, --at")
    for key in ("book", "section", "at"):
        run.add_argument("--" + key)
    args = parser.parse_args(argv)
    if args.work.is_symlink():
        parser.error("WORK cannot be a symlink.")
    args.work = args.work.resolve()
    if args.command == "run":
        try:
            selected = provider(args.model)
        except ValueError as error:
            parser.error(str(error))
        if args.effort is None:
            args.effort = "high" if selected == "claude" else "medium"
        if args.max_calls < 1:
            parser.error("Use a positive --max-calls.")
        direct = (args.book, args.section, args.at)
        if (args.cases is None and not all(direct)) or (args.cases is not None and any(direct)):
            parser.error("Use --book, --section and --at only with --question.")
    return args


def questions(args):
    """Project the question sheet locally. No answer key or next turn is sent."""
    if args.cases is None:
        yield dict(id="manual", variant="standard", turn=1, question=args.question,
                   book=args.book, section=args.section, at=args.at)
        return
    sheet = load(PUBLIC)
    if sheet.get("scope") != "public_reviewable":
        raise ValueError("Expected the public question sheet.")
    cases = {s["id"]: s for s in sheet["cases"]}
    if len(cases) != len(sheet["cases"]):
        raise ValueError("Duplicate public case.")
    if args.cases in ("standard", "noisy", "all"):
        selected = [key for key in cases] if args.cases != "noisy" else []
        if args.cases != "standard":
            selected += [key + ":n" for key, s in cases.items() if s["turns"][0].get("noisy_query")]
    else:
        selected = args.cases.split(",")
    for spec in selected:
        key, _, flag = spec.strip().partition(":")
        noisy = flag == "n"
        if key not in cases or flag not in ("", "n") or not re.fullmatch(r"R(?:86|Y)-[0-9]{2}", key):
            raise ValueError("Expected public case IDs, optionally suffixed with :n.")
        case = cases[key]
        if not case["turns"] or (noisy and not case["turns"][0].get("noisy_query")):
            raise ValueError(f"No such variant for {key}.")
        for num, row in enumerate(case["turns"], 1):
            if row["turn"] != num:
                raise ValueError("Invalid turn order.")
            query = (row.get("noisy_query") if noisy else None) or row["query"]
            yield dict(id=key, variant="noisy" if noisy else "standard", turn=num, question=query,
                       book=case["book"], section=case["section_id"], at=case["at"])


def prompt_hashes(persona, protocol, review=False):
    names = ["protocol"] if persona == "none" else ["reader", "protocol", persona]
    if review:
        names.append("review")
    if protocol == "guided":
        names.append("careful")
    if protocol == "grounded":
        names.append("guided")
    if protocol != "pilot":
        names.append(protocol)
    if persona not in ("A", "B", "none") or protocol not in PROTOCOLS:
        raise ValueError("Unknown reader instructions.")
    return {name: digest(safe(PROMPTS / f"{name}.txt").read_bytes()) for name in names}


def make_plan(args, *, legacy=False):
    sources = load(args.sources.resolve(strict=True))
    files = {}

    def pin(name, *, optional=False):
        path = Path(name)
        if not path.is_absolute():
            path = args.sources.parent / path
        path = path.resolve()
        if str(path) not in files:
            files[str(path)] = None if optional and not path.exists() else digest(safe(path).read_bytes())
        return str(path)

    pinyin = pin(args.pinyin.resolve()) if args.pinyin else None
    turns = []
    for row in questions(args):
        source = sources[row["book"]]
        section = re.fullmatch(r"v([1-9][0-9]*)\.(section-[0-9]{3,})", row["section"])
        if not section or not re.fullmatch(r"p[0-9]{4,}", row["at"]) or not row["question"].strip():
            raise ValueError("Expected a question at a complete series paragraph.")
        volume = int(section[1])
        if volume > 10000:
            raise ValueError("Unexpected volume.")
        values = dict(volume=volume, section=section[2])
        key = f"{row['id']}.{row['variant']}.{row['turn']}"
        volumes = source.get("volumes", range(1, volume + 1))
        turn = dict(row, key=key, volumes=[n for n in volumes if n <= volume])
        if source.get("story"):
            turn["story"] = pin(source["story"])
        if source.get("chapters"):
            turn["chapters"] = [pin(name) for name in source["chapters"]]
        if "story" not in turn and "chapters" not in turn:
            raise ValueError("Supply a V5 story or ordered raw chapters.")
        if "epub" in source:
            turn["epub"] = pin(source["epub"].format(**values), optional=True)
            turn["xhtml"] = source["xhtml"].format(**values)
        turns.append(turn)
    if not turns or len({t["key"] for t in turns}) != len(turns):
        raise ValueError("Empty or duplicate selection.")
    plan = dict(version=1, model=args.model, effort=args.effort, persona=args.persona,
                pinyin=pinyin, files=files, turns=turns, rounds=ROUNDS)
    if not legacy:
        plan.update(protocol=args.protocol, prompts=prompt_hashes(args.persona, args.protocol, args.review))
        if args.review:
            plan["review"] = True
    return plan


def plan_for(args):
    manifest = safe(args.work / "manifest.json")
    journal = safe(args.work / "journal.json")
    if args.command == "run":
        legacy = manifest.exists() and "protocol" not in load(manifest)
        if legacy and (args.protocol != "pilot" or args.review or args.persona == "none"):
            raise ValueError("For a pre-protocol run, use replay or explicitly choose --protocol pilot.")
        plan = make_plan(args, legacy=legacy)
        if not manifest.exists():
            if {p.name for p in args.work.iterdir()} - {".lock", ".DS_Store"}:
                raise ValueError("New run requires an empty WORK.")
            save(journal, dict(plan=fingerprint(plan), requests=[]))
            save(manifest, plan)
        elif load(manifest) != plan:
            raise ValueError("Changed sources, questions or model settings. Use a new WORK.")
    else:
        plan = load(manifest)
        for name, sha in plan["files"].items():
            path = safe(Path(name))
            if sha != (digest(path.read_bytes()) if path.exists() else None):
                raise ValueError("Changed reader input.")
    state = load(journal)
    provider(plan["model"])
    if (state["plan"] != fingerprint(plan) or plan["version"] != 1 or plan["rounds"] != ROUNDS
            or plan["effort"] not in claude_print.READER_EFFORTS):
        raise ValueError("Invalid reader manifest.")
    return plan, state


def exchange(engine, message):
    engine.stdin.write(json.dumps(message, ensure_ascii=False, allow_nan=False) + "\n")
    engine.stdin.flush()
    line = engine.stdout.readline()
    if not line:
        raise RuntimeError("Dart reader stopped without a response.")
    response = single_object(line)
    if "error" in response:
        raise RuntimeError("Dart reader rejected the request or response. Inspect the local trace.")
    return response


class Transport:
    """Only instantiate a provider when the next new request has been authorized."""

    def __init__(self, args, plan):
        self.args = args
        self.settings = SimpleNamespace(model=plan["model"], effort=plan["effort"])
        self.settings.provider = provider(self.settings.model)
        self.claude = self.settings.provider == "claude"
        self.gemini = self.settings.provider == "antigravity"
        self.slug = f"{self.settings.model}-{self.settings.effort}" if self.gemini else self.settings.model
        self.schema = {"claude": SCHEMA, "codex": CODEX_SCHEMA}.get(self.settings.provider)
        self.reserve = 10000 if self.claude else 30000
        self.cli = None
        self.new = 0

    def prepare(self, response, previous):
        prompt, final = response["prompt"], response["final_only"]
        if not isinstance(prompt, str) or not prompt.strip() or type(final) is not bool:
            raise ValueError("Invalid Ask prompt.")
        if previous and not prompt.startswith(previous[0] + "\n"):
            raise ValueError("Changed reader prompt prefix.")
        body, schema, estimate = cli_v5.prepare(
            self.settings.provider, prompt, self.schema, previous, reserve=self.reserve)
        if estimate > 100000:
            raise ValueError("Request exceeds the 100K token preflight limit.")
        return dict(prompt=body, schema=schema, estimate=estimate, final_only=final)

    def preflight(self):
        if self.args.command != "run":
            raise ValueError("Incomplete replay. No requests sent.")
        if self.new >= self.args.max_calls:
            raise Paused("Reached --max-calls.")
        if self.cli is None:
            if self.claude:
                claude_print.preflight(subscription_checked=self.args.subscription_checked)
                self.cli = claude_print
            else:
                self.cli = SubscriptionCLI(self.settings.provider, self.settings.model, self.settings.effort,
                                           subscription_checked=self.args.subscription_checked)
                if self.cli.slug != self.slug:
                    raise RuntimeError("Requested CLI model/effort is unavailable.")
        if self.gemini:
            left = self.cli.gemini_quota()
            if min(left.values()) < 0.02:
                raise Paused("Gemini quota below 2%.")
            return left
        return None

    def send(self, request):
        self.new += 1
        if self.claude:
            try:
                return self.cli.ask_reader(
                    request["prompt"], model=self.settings.model, effort=self.settings.effort,
                    timeout=1500, schema=request["schema"], max_output_tokens=self.reserve)
            except claude_print.UsageWarning as warning:
                return warning.answer, dict(warning.metadata, quota_warning=True)
        return cli_v5.ask(self.cli, request["prompt"], request["schema"], reserve=self.reserve)

    def check(self, request, receipt):
        counts = cli_v5.usage(self.settings, receipt["metadata"], gemini_slug=self.slug)
        total, _ = check_usage({"usage": counts}, self.reserve)
        elapsed = receipt["elapsed_ms"]
        if total > request["estimate"] or type(elapsed) is not int or elapsed < 0:
            raise ValueError("Request exceeded preflight estimate or invalid duration.")
        return dict(counts, elapsed_ms=elapsed)


class Paused(RuntimeError):
    pass


def echoed_lookup(raw):
    """Never choose between different actions, repair JSON or extract prose."""
    text = raw.strip()
    _, end = json.JSONDecoder().raw_decode(text)
    first = text[:end]
    if len(text) < 2 * end or not text.endswith(first) or re.search(r'[{}\[\]]', text[end:-end]):
        raise ValueError("Not two identical lookup objects.")
    return lookup_only(first)


def suffixed_lookup(raw):
    text = raw.strip()
    _, end = json.JSONDecoder().raw_decode(text)
    if not re.fullmatch(r"[^\s\[\]{}\"\\`]", text[end:].strip()):
        raise ValueError("Expected one stray character after the lookup.")
    return lookup_only(text[:end])


def lookup_only(text):
    reply = single_object(text)
    if set(reply) != {"answer", "actions"} or reply["answer"] != "" or not (
            isinstance(reply["actions"], list) and 1 <= len(reply["actions"]) <= 3):
        raise ValueError("Only a lookup can be confirmed.")
    return reply


def cited_prose(raw):
    """Accept only a whole, operator-selected plain answer. Never extract actions."""
    text = raw.strip()
    plain = re.sub(r"\[v[1-9]\d*\.section-\d{3,}/p\d{4,}\]", "", text)
    if (plain == text or not plain.strip() or text[0] in '[{"`'
            or re.search(r"[{}\[\]`]|find_text|read_ranges|\bactions\b", plain)):
        raise ValueError("Expected only plain prose with paragraph citations.")
    return dict(answer=text, actions=[])


CONFIRMATIONS = {
    "echo": ("confirmed_echoes", echoed_lookup),
    "text": ("confirmed_texts", cited_prose),
    "lookup": ("confirmed_lookups", suffixed_lookup),
}


class Run:
    """Journal every request before launch. A missing receipt always stops the run."""

    def __init__(self, args):
        self.work = args.work
        self.plan, self.state = plan_for(args)
        self.transport = Transport(args, self.plan)
        self.index = 0
        self.live = args.command == "run"
        self.confirmations = {k: getattr(args, "confirm_" + k) for k in CONFIRMATIONS
                              if getattr(args, "confirm_" + k, None) is not None}

    def status(self, state, reason=None):
        if self.live:
            save(self.work / "status.json", dict(
                state=state, reason=reason, recorded=len(self.state["requests"]), matched_receipts=self.index,
                new_calls=self.transport.new, max_calls=self.transport.args.max_calls))

    def check_prompts(self):
        if "protocol" in self.plan:
            hashes = prompt_hashes(self.plan["persona"], self.plan["protocol"], self.plan.get("review", False))
            if hashes != self.plan["prompts"]:
                raise ValueError("Reader instructions changed. Restore the original prompts.")

    def request(self, folder, num, settings):
        req = safe(folder / f"request-{num}.json")
        got = safe(folder / f"receipt-{num}.json")
        request = dict(settings, key=folder.name, round=num, plan=self.state["plan"])
        stamp = fingerprint(request)
        requests = self.state["requests"]
        fresh = self.index == len(requests)
        if fresh:
            if self.confirmations:
                raise ValueError("No matching receipt to confirm. No new requests sent.")
            if req.exists() or got.exists() or (folder / "result.json").exists():
                raise ValueError("Unjournaled request, result or receipt.")
            left = self.transport.preflight()
            self.check_prompts()
            print(f"Sending {folder.name} #{num} ({self.transport.new + 1} new).", flush=True)
            save(req, request)
            requests.append(stamp)
            save(self.work / "journal.json", self.state)
            start = time.monotonic()
            try:
                raw, metadata = self.transport.send(request)
            except NotSubmitted:
                # This exception only covers a pre-launch identity mismatch.
                self.transport.new -= 1
                requests.pop()
                save(self.work / "journal.json", self.state)
                req.unlink()
                raise
            except OutputLimit as error:
                save(folder / f"truncated-{num}.json", dict(raw=error.answer, metadata=error.metadata))
                raise
            receipt = dict(request=stamp, raw=raw, metadata=metadata, quota_before=left,
                           elapsed_ms=round((time.monotonic() - start) * 1000))
            save(got, dict(receipt, sha256=fingerprint(receipt)))
        elif stamp != requests[self.index] or load(req) != request:
            raise ValueError("Changed request or tool result.")
        elif not got.exists():
            raise ValueError("Unresolved CLI request. Do not retry. Inspect the provider and saved trace.")
        receipt = load(got)
        if receipt.pop("sha256") != fingerprint(receipt) or receipt["request"] != stamp:
            raise ValueError("Receipt does not match the request.")
        self.index += 1
        return receipt, fresh

    def turn(self, engine, row, history):
        key = row["key"]
        if not re.fullmatch(r"(?:manual|R(?:86|Y)-[0-9]{2})\.(?:standard|noisy)\.[1-9][0-9]*", key):
            raise ValueError("Invalid turn key.")
        folder = safe(self.work / key)
        if self.live:
            folder.mkdir(mode=0o700, exist_ok=True)
        fields = ("story", "chapters", "volumes", "section", "at", "question", "epub", "xhtml")
        start = {k: row[k] for k in fields if k in row}
        self.check_prompts()
        start["protocol"] = self.plan.get("protocol", "pilot")
        if self.plan.get("review"):
            start["review"] = True
        start.update(history=history, persona=self.plan["persona"])
        if self.plan["pinyin"]:
            start["pinyin"] = self.plan["pinyin"]
        response = exchange(engine, {"start": start})
        calls = []
        previous = None
        for num in range(1, ROUNDS + 1):
            request = self.transport.prepare(response, previous)
            if num == ROUNDS and not request["final_only"]:
                raise ValueError("The last request must be answer-only.")
            receipt, fresh = self.request(folder, num, request)
            counts = self.transport.check(request, receipt)
            calls.append(counts)
            previous = request["prompt"], counts["input_tokens"]
            try:
                reply = single_object(cli_v5.neon_content(receipt["raw"]))
            except json.JSONDecodeError:
                # Default to a hard stop. An operator can inspect the original
                # receipt, then allow only those exact bytes on a later run.
                stamp = fingerprint(receipt)
                if fresh:
                    raise
                for kind, (field, parse) in CONFIRMATIONS.items():
                    if stamp == self.confirmations.get(kind) or stamp in self.state.get(field, []):
                        reply = parse(receipt["raw"])
                        if stamp == self.confirmations.get(kind):
                            del self.confirmations[kind]
                        break
                else:
                    raise
                if stamp not in self.state.get(field, []):
                    self.state.setdefault(field, []).append(stamp)
                    save(self.work / "journal.json", self.state)
                counts["confirmed_" + kind] = stamp
            response = exchange(engine, {"reply": reply})
            warning = fresh and receipt["metadata"].get("quota_warning")
            if "result" in response:
                result = dict(response["result"], calls=calls)
                path = safe(folder / "result.json")
                if self.live and not path.exists():
                    save(path, result)
                elif load(path) != result:
                    raise ValueError("Changed answer or citations.")
                print(f"Verified {key}, {len(calls)} calls, {sum(c['total_tokens'] for c in calls)} tokens.",
                      flush=True)
                if not warning:
                    return result["history_entry"]
            if warning:
                raise Paused("CLI usage warning. Check subscription before resuming.")
            if request["final_only"]:
                raise ValueError("Expected an answer on the final request.")
        raise ValueError("Too many reader requests.")

    def execute(self):
        history = []
        through = getattr(self.transport.args, "through", None)
        turns = self.plan["turns"]
        if through is not None:
            # Require an explicit endpoint. Do not silently shorten verification
            # when a later receipt, request or answer is missing.
            keys = [row["key"] for row in turns]
            if through not in keys:
                raise ValueError("Unknown replay endpoint.")
            turns = turns[:keys.index(through) + 1]
        with subprocess.Popen([self.transport.args.dart, *ENGINE], cwd=ROOT, stdin=subprocess.PIPE,
                              stdout=subprocess.PIPE, encoding="utf-8") as engine:
            for row in turns:
                if row["turn"] == 1:
                    history = []
                history.append(self.turn(engine, row, history))
            if len(turns) == len(self.plan["turns"]) and self.index != len(self.state["requests"]):
                raise ValueError("Unexpected extra journal entries.")
        if engine.returncode:
            raise RuntimeError("Dart reader failed to shut down cleanly.")


def main(argv=None):
    args = parse_args(argv)
    try:
        if args.command == "run":
            args.work.mkdir(mode=0o700, parents=True, exist_ok=True)
        with serial_guard(args), lock(args.work, name=".lock"):
            run = Run(args)
            run.status("running")
            try:
                run.execute()
            except Paused as pause:
                run.status("paused", str(pause))
                print(f"Paused. {pause} {run.transport.new} new calls.")
                return 0
            except (Exception, KeyboardInterrupt) as error:
                run.status("stopped", str(error) or type(error).__name__)
                raise
            if args.command == "replay" and args.through:
                print(f"Prefix verified through {args.through}. {run.index}/{len(run.state['requests'])} "
                      "journal entries, 0 new. No verification beyond this turn.")
                return 0
            run.status("complete")
            print(f"Complete. {run.index} requests, {run.transport.new} new.")
        return 0
    except (OSError, ValueError, RuntimeError, KeyError, TypeError, IndexError, AttributeError) as error:
        print(f"Stopped. {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
