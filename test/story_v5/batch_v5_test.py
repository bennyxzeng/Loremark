"""Offline V5 transport tests. A tiny NDJSON child stands in for Dart."""

import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "skills/loremark-batch/scripts"))
import batch_v5 as batch  # noqa: E402
import claude_print  # noqa: E402
import openai_api  # noqa: E402
import subscription_cli  # noqa: E402

REAL_ENGINE = batch.ENGINE
ENGINE = """
import json, sys
from pathlib import Path
answers = []
for file in sorted(Path(sys.argv[1]).glob('*.json'), key=lambda p: int(p.stem[1:].split('.')[0])):
    row = json.loads(file.read_bytes())
    task = dict(id=file.stem, request=row["paragraphs"]["p0001"], schema={"type":"object"},
                max_output_tokens=20000, background_bytes=0)
    print(json.dumps(task), flush=True)
    answer = json.loads(input())
    if answer.get("invalid"):
        print(json.dumps({"error":"private error"}), flush=True)
        sys.exit(1)
    answers.append(answer)
print(json.dumps({"done":True, "archive":{"answers":answers}}), flush=True)
"""
USAGE = dict(input_tokens=4000, output_tokens=3000, total_tokens=7000, cached_input_tokens=2000,
             reasoning_output_tokens=1000)


class BatchV5Test(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.work = self.root / "work"
        self.inputs = self.root / "sources"
        self.inputs.mkdir()
        self.first = self.work / "calls" / "v2.section-002"
        self.chapter(10)
        self.chapter(2)
        for key, value in [("ENGINE", [sys.executable, "-c", ENGINE]), ("OpenAI", None)]:
            handle = patch.object(batch, key, value) if value else patch.object(batch, key)
            self.addCleanup(handle.stop)
            setattr(self, key, handle.start())
        self.ask = self.OpenAI.return_value.ask
        self.ask.return_value = ('{\n  "name": "小兰"\n}', {"usage": USAGE})

    def chapter(self, n, text="原文"):
        section = f"v{n}.section-002"
        batch.save(self.inputs / f"{section}.json", {"section_id": section, "paragraphs": {"p0001": text + section}})

    def cli(self, *, replay=False, calls=2, usd="100", expected=0, effort="high", base=None, report=False):
        argv = ["replay" if replay else "run", str(self.work)]
        if not replay:
            argv.extend([f"--inputs={self.inputs}", "--provider=openai", "--api-billing-checked",
                         "--model=gpt-6.2-sol", f"--effort={effort}", f"--max-calls={calls}"])
            if usd is not None:
                argv.append(f"--max-usd={usd}")
        if report:
            argv.append("--report")
        if base:
            argv.append(f"--base={base}")
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(out):
            code = batch.main(argv)
        self.assertEqual(code, expected, out.getvalue())
        for private in ("小兰", "原文", "private error"):
            self.assertNotIn(private, out.getvalue())
        return out.getvalue()

    def test_numeric_order_pause_restart_and_offline_replay(self):
        self.assertIn("--max-calls", self.cli(calls=1))
        self.assertFalse((self.work / "story.json").exists())
        self.OpenAI.assert_called_once_with(batch.MODEL, "high", disable_implicit_cache=True)
        self.assertEqual(batch.load(self.work / "batch.json")["prompt_cache_mode"], "explicit")
        self.ask.assert_called_once_with("原文v2.section-002", schema='{"type":"object"}',
                                         max_output_tokens=20000, timeout=1800)
        self.assertEqual(batch.load(self.first / "reply.json")["text"], self.ask.return_value[0])
        self.assertIn("14000 tokens", self.cli(calls=1))
        self.assertEqual(self.ask.call_count, 2)
        self.assertEqual(batch.load(self.work / "story.json"), {"answers": [{"name": "小兰"}] * 2})
        self.assertEqual((self.first / "reply.json").stat().st_mode & 0o077, 0)
        self.OpenAI.reset_mock()
        self.assertIn("0 new", self.cli())
        self.inputs.rename(self.root / "moved")
        self.assertIn("0 new", self.cli(replay=True))
        self.OpenAI.assert_not_called()

    def test_call_cap_is_cumulative_for_cost_and_reserves_output(self):
        self.assertIn("--max-usd", self.cli(usd="0.20"))
        self.OpenAI.assert_not_called()
        self.assertIn("--max-usd", self.cli(usd="0.24"))
        self.assertEqual(self.ask.call_count, 1)
        self.assertIn("--max-usd", self.cli(usd="0.24"))
        self.assertEqual(self.ask.call_count, 1)
        self.assertIn("0.080000", self.cli(usd="1"))

    def test_resume_inherits_last_explicit_budget_without_changing_receipts(self):
        self.assertIn("--max-usd", self.cli(usd=None, expected=1))
        self.OpenAI.assert_not_called()
        self.assertIn("Paused", self.cli(usd="0.20"))
        self.assertIn("Paused", self.cli(usd=None))
        self.OpenAI.assert_not_called()
        self.assertIn("Paused", self.cli(usd="0.24"))
        saved = (self.first / "request.json").read_bytes()
        self.assertIn("Paused", self.cli(usd=None))
        self.assertEqual(self.ask.call_count, 1)
        self.assertIn("Complete", self.cli(usd="1"))
        self.assertEqual(saved, (self.first / "request.json").read_bytes())
        self.assertIn("0 new", self.cli(replay=True))

    def test_missing_or_changed_budget_never_raises_limit_on_resume(self):
        self.cli(calls=1, usd="0.24")
        path = self.work / "budget.json"
        batch.save(path, dict(batch.load(path), units=batch.UNITS_PER_USD))
        self.assertIn("--max-usd", self.cli(usd=None, expected=1))
        path.unlink()
        self.assertIn("--max-usd", self.cli(usd=None, expected=1))
        self.assertIn("Paused", self.cli(usd="0.24"))
        self.assertEqual(self.ask.call_count, 1)
        self.cli(usd="1")
        path.unlink()
        self.assertIn("0 new", self.cli(replay=True))
        self.assertEqual(self.ask.call_count, 2)

    def test_bad_inventory_leaves_work_reusable(self):
        for path in self.inputs.iterdir():
            path.unlink()
        self.assertIn("No chapter inputs", self.cli(expected=1))
        self.chapter(2)
        batch.save(self.inputs / "v10.section-002.json", {"section_id": "v10.section-003"})
        self.assertIn("section_id", self.cli(expected=1))
        self.OpenAI.assert_not_called()
        self.chapter(10)
        self.assertIn("Complete", self.cli())
        self.assertEqual(self.ask.call_count, 2)

    def test_misspelled_source_chapter_is_not_silently_skipped(self):
        path = self.inputs / "v10.section-002.json"
        for name in ("v10.sectoin-002.json", "v10.section-002.JSON", "part.json", "v10.section-002.json.txt",
                     "v10.section-002", "v10.section-002.josn", "v10.section-002.json.lock"):
            temp = path.rename(self.inputs / name)
            self.assertIn("Invalid chapter file name", self.cli(expected=1))
            self.assertFalse((self.work / "batch.json").exists())
            temp.rename(path)
        self.OpenAI.assert_not_called()
        (self.inputs / "v10.section-002.json.lock").touch()
        (self.inputs / ".DS_Store").touch()
        self.assertIn("Paused", self.cli(calls=1))
        (self.inputs / "v3section-001.json").touch()
        self.assertIn("Invalid chapter file name", self.cli(expected=1))
        self.assertEqual(self.ask.call_count, 1)

    def test_base_resolves_parent_but_never_follows_an_archive_symlink(self):
        original = self.root / "story.json"
        batch.save(original, {"entries": []})
        alias = self.root / "linked.json"
        alias.symlink_to(original)
        self.assertIn("symlink", self.cli(base=alias, expected=1))
        self.assertIn("regular", self.cli(base=self.inputs, expected=1))
        self.OpenAI.assert_not_called()
        self.assertIn("Paused", self.cli(calls=1, base=self.inputs / ".." / original.name))
        self.assertIn("Complete", self.cli(base=original))
        self.assertEqual((self.work / "base.json").read_bytes(), original.read_bytes())
        self.assertEqual(self.ask.call_count, 2)

    def test_finder_metadata_does_not_block_setup_resume_or_replay(self):
        self.work.mkdir()
        (self.work / ".DS_Store").write_bytes(b"finder")
        self.assertIn("Paused", self.cli(calls=1))
        for folder in (self.work / "inputs", self.work / "calls", self.first):
            (folder / ".DS_Store").write_bytes(b"finder")
        self.assertIn("Complete", self.cli())
        self.assertIn("0 new", self.cli(replay=True))
        self.assertEqual(self.ask.call_count, 2)
        self.assertEqual([p.read_bytes() for p in self.work.rglob(".DS_Store")], [b"finder"] * 4)

    def test_only_regular_finder_metadata_is_ignored(self):
        def reject_extras(folder):
            for name in ("unknown.json", ".other"):
                extra = folder / name
                extra.touch()
                self.cli(expected=1)
                extra.unlink()
            finder = folder / ".DS_Store"
            finder.mkdir()
            self.cli(expected=1)
            finder.rmdir()
            finder.symlink_to(self.inputs / "v2.section-002.json")
            self.cli(expected=1)
            finder.unlink()

        self.work.mkdir()
        reject_extras(self.work)
        self.OpenAI.assert_not_called()
        self.cli(calls=1)
        reject_extras(self.work / "inputs")
        reject_extras(self.work / "calls")
        self.assertEqual(self.ask.call_count, 1)

    def test_authorization_and_dollar_limits(self):
        with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
            batch.parse_args(["run", str(self.work), f"--inputs={self.inputs}", "--provider=openai", "--max-calls=1"])
        with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
            batch.parse_args(["run", str(self.work), f"--inputs={self.inputs}", "--provider=openai",
                              "--api-billing-checked", "--max-calls=1", "--wait-for-5h-reset"])
        for usd in ["nan", "inf", "100.01", "0", "-3", "oops"]:
            with self.assertRaises(SystemExit):
                self.cli(usd=usd)
        self.OpenAI.assert_not_called()

    def subscription(self, provider, *options, calls=2, expected=0):
        args = ["run", str(self.work), f"--inputs={self.inputs}", f"--provider={provider}",
                "--subscription-checked", f"--max-calls={calls}", *options]
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(out):
            code = batch.main(args)
        self.assertEqual(code, expected, out.getvalue())
        self.OpenAI.assert_not_called()
        for private in ("小兰", "原文", "private error"):
            self.assertNotIn(private, out.getvalue())
        return out.getvalue()

    @patch.object(claude_print, "preflight")
    def test_claude_requires_subscription_and_opus_high(self, preflight):
        for option in ("--model=gpt-6.2-sol", "--effort=medium", "--max-usd=1", "--wait-for-5h-reset"):
            with self.assertRaises(SystemExit):
                self.subscription("claude", option)
        with self.assertRaises(SystemExit):
            self.codex(model=claude_print.MODEL)
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            batch.parse_args(["run", str(self.work), f"--inputs={self.inputs}", "--provider=claude",
                              "--api-billing-checked", "--max-calls=1"])
        self.assertFalse(self.work.exists())
        preflight.assert_not_called()

    @patch.object(batch, "ENGINE", REAL_ENGINE)
    @patch.object(claude_print, "_confirmed", None)
    @patch.object(claude_print, "_binary", return_value="claude")
    @patch.object(claude_print, "_run")
    def test_claude_dart_correction_quota_resume_and_cache_accounting(self, run, binary):
        scene = dict(end="p0001", period="雨季", mode="主线", present=[], summary="原文")
        valid = dict(names=[], links=[], scenes=[scene], changes=[])
        answers = iter([{}, valid, valid])
        prompts = []

        def simulate(path, flags, **kwargs):
            if flags == ["auth", "status", "--json"]:
                return dict(loggedIn=True, authMethod="claude.ai", apiProvider="firstParty",
                            subscriptionType="max", email="test@example.org", orgId="test")
            prompts.append(kwargs["prompt"])
            self.assertEqual(path, "claude")
            self.assertEqual(flags[0], "-p")
            self.assertEqual(flags[flags.index("--max-turns") + 1], "1")
            self.assertEqual(flags[flags.index("--tools") + 1], "")
            self.assertEqual(flags[flags.index("--json-schema") + 1], kwargs["schema"])
            self.assertIn("scenes", json.loads(kwargs["schema"])["properties"])
            self.assertEqual(kwargs["max_output_tokens"], 20000)
            self.assertEqual(kwargs["timeout"], 1500)
            model = dict(provider="firstParty", canonicalModel=claude_print.MODEL)
            return dict(type="result", answer=json.dumps(next(answers)), num_turns=2, stop_reason="tool_use",
                        usage=dict(input_tokens=10, cache_read_input_tokens=100, cache_creation_input_tokens=50,
                                   output_tokens=200), duration_ms=100, total_cost_usd=0.12,
                        modelUsage={claude_print.MODEL: model}, _stderr_usage_warning=len(prompts) == 2)

        run.side_effect = simulate
        self.assertIn(".repair", self.subscription("claude", calls=1))
        pin = batch.load(self.work / "batch.json")
        self.assertEqual((pin["provider"], pin["model"], pin["effort"]), ("claude", "claude-opus-5-6", "high"))
        self.assertFalse((self.work / "budget.json").exists())
        self.assertIn("Changed", self.codex(expected=1))
        self.assertIn("Changed", self.cli(expected=1))
        self.assertIn("Claude usage", self.subscription("claude", expected=1))
        self.assertTrue(prompts[1].startswith(prompts[0] + "\n上次答复未入库"))
        self.assertIn("1 new", self.subscription("claude", "--model=claude-opus-5-6", "--effort=high"))
        self.assertEqual(len(prompts), 3)
        self.assertEqual(run.call_count, 9)  # Three startup checks, three rechecks, three prompts.
        for prompt, key in zip(prompts, batch.load(self.work / "stages.json")["ids"]):
            sent = batch.load(self.work / "calls" / key / "request.json")
            self.assertEqual(sent["request"], prompt)
            self.assertEqual(sent["max_output_tokens"], 20000)
            self.assertEqual(sent["preflight_estimate"],
                             len(prompt.encode()) + len(batch.compact(sent["schema"])) + 8192 + 20000)
        binary.reset_mock()
        self.assertIn("Claude subscription", self.subscription("claude"))
        stats = json.loads(self.cli(replay=True, report=True))
        binary.assert_not_called()
        total = stats["total"]
        self.assertEqual((total["calls"], total["corrections"], total["quota_warnings"]), (3, 1, 1))
        self.assertEqual((total["input_tokens"], total["output_tokens"], total["total_tokens"]), (480, 600, 1080))
        self.assertEqual((total["cached_input_tokens"], total["cache_write_input_tokens"]), (300, 150))
        self.assertEqual(total["cli_list_usd"], 0.36)
        self.assertNotIn("usd_upper_estimate", total)
        self.assertNotIn("usd_standard_estimate", total)
        self.assertEqual(stats["sections"]["v2.section-002"]["total_tokens"], 720)

    @patch.object(claude_print, "_confirmed", None)
    @patch.object(claude_print, "_binary", return_value="claude")
    @patch.object(claude_print, "_run")
    def test_claude_changed_login_is_unsent_but_unknown_outcome_is_never_retried(self, run, binary):
        status = dict(loggedIn=True, authMethod="claude.ai", apiProvider="firstParty",
                      subscriptionType="pro", email="test@example.org", orgId="test")
        run.side_effect = [dict(status, authMethod="apiKey"), status, dict(status, orgId="other"),
                           status, status, RuntimeError("network")]
        self.assertIn("subscription login", self.subscription("claude", expected=1))
        self.assertIn("installation changed", self.subscription("claude", expected=1))
        self.assertFalse(self.first.exists())
        self.assertEqual(batch.load(self.work / "stages.json"), {"ids": []})
        self.assertIn("network", self.subscription("claude", expected=1))
        self.assertIn("Unknown call outcome", self.subscription("claude", expected=1))
        self.assertEqual(sum("-p" in c.args[1] for c in run.call_args_list), 1)

    @patch.object(claude_print, "preflight")
    @patch.object(claude_print, "ask")
    def test_claude_rejects_oversize_or_inconsistent_receipts_even_on_replay(self, ask, preflight):
        self.chapter(2, "雨" * 24000)
        self.assertIn("100K", self.subscription("claude", expected=1))
        preflight.assert_not_called()
        self.chapter(2)
        raw = dict(input_tokens=100, cache_read_input_tokens=200, cache_creation_input_tokens=50,
                   output_tokens=150)
        meta = dict(model=claude_print.MODEL, effort="high", num_turns=1, usage=raw, total_cost_usd=0.5)
        for i, change in enumerate([
                dict(model="other"), dict(num_turns=2), dict(effort="low"), dict(total_cost_usd=-1),
                dict(usage=dict(raw, output_tokens=20001)), dict(usage=dict(raw, cache_read_input_tokens=99000)),
                dict(usage=dict(raw, cache_creation_input_tokens=True)), dict(usage=dict(raw, input_tokens=-1)),
                dict(usage={"input_tokens": 5, "output_tokens": 1})]):
            self.work = self.root / f"bad-claude-{i}"
            ask.return_value = ("{}", dict(meta, **change))
            self.subscription("claude", expected=1)
            self.subscription("claude", expected=1)
            self.cli(replay=True, expected=1)
            self.assertFalse((self.work / "story.json").exists())
            self.assertEqual(ask.call_count, i + 1)
        preflight.assert_called_with(subscription_checked=True)

    def codex(self, *options, model=batch.MODEL, **kwargs):
        return self.subscription("codex", f"--model={model}", *options, **kwargs)

    @patch.object(batch.cli_v5, "SubscriptionCLI")
    def test_codex_requires_explicit_subscription_and_model_without_api_options(self, client):
        for option in ("--api-billing-checked", "--max-usd=1", "--wait-for-5h-reset", "--effort=invalid"):
            with self.assertRaises(SystemExit):
                self.codex(option)
        for option in ([], ["--model=--config"], ["--model=gemini-4-neon-high"]):
            with self.assertRaises(SystemExit):
                self.subscription("codex", *option)
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            batch.parse_args(["run", str(self.work), f"--inputs={self.inputs}", "--provider=codex",
                              "--model=gpt-6.2-sol", "--api-billing-checked", "--max-calls=1"])
        self.assertFalse(self.work.exists())
        client.assert_not_called()

    @patch.object(batch, "ENGINE", REAL_ENGINE)
    @patch.object(subscription_cli, "_identity", return_value=(1, "codex"))
    @patch.object(subscription_cli, "_run")
    def test_codex_schema_dart_repair_warning_resume_and_offline_report(self, run, identity):
        scene = dict(end="p0001", period="雨季", mode="主线", present=[], summary="原文")
        valid = json.dumps(dict(names=[], links=[], scenes=[scene], changes=[]))

        def result(answer, warning=b""):
            usage = dict(USAGE)
            del usage["total_tokens"]
            events = [dict(type="thread.started"), dict(type="turn.started"),
                      dict(type="item.completed", item=dict(type="agent_message", text=answer, phase="final_answer")),
                      dict(type="turn.completed", usage=usage)]
            return subprocess.CompletedProcess([], 0, b"\n".join(map(batch.compact, events)), warning)

        run.side_effect = [result("{}"), result(valid, b"usage limit"), result(valid)]
        self.assertIn(".repair", self.codex(calls=1))
        pin = batch.load(self.work / "batch.json")
        self.assertEqual((pin["provider"], pin["model"], pin["effort"]), ("codex", batch.MODEL, "high"))
        self.assertNotIn("prompt_cache_mode", pin)
        self.assertFalse((self.work / "budget.json").exists())
        self.assertIn("Changed", self.codex("--effort=medium", expected=1))
        self.assertIn("Changed", self.codex(model="gpt-6.3-astra", expected=1))
        self.assertIn("Changed", self.cli(expected=1))
        self.assertIn("Changed", self.neon(expected=1))
        run.assert_called_once()
        self.assertIn("Codex /status", self.codex(expected=1))
        self.assertFalse((self.work / "story.json").exists())
        self.assertIn("1 new", self.codex())
        self.assertEqual(run.call_count, 3)
        original, repair, _ = run.call_args_list
        self.assertEqual(original.args[:2], ("codex", "codex"))
        self.assertEqual(original.args[2][:5], ["exec", "--model", batch.MODEL, "--effort", "high"])
        self.assertIn("--ephemeral", original.args[2])
        self.assertIn("--no-subagents", original.args[2])
        self.assertTrue(repair.kwargs["payload"].decode().startswith(
            original.kwargs["payload"].decode() + "\n上次答复未入库"))
        for call, key in zip(run.call_args_list, batch.load(self.work / "stages.json")["ids"]):
            sent = batch.load(self.work / "calls" / key / "request.json")
            self.assertEqual(call.kwargs["payload"], sent["request"].encode())
            self.assertEqual(call.kwargs["schema"], batch.compact(sent["schema"]).decode())
            self.assertIn("scenes", sent["schema"]["properties"])
            self.assertNotIn("max_output_tokens", sent)
            self.assertEqual(sent["input_sha256"], batch.digest(call.kwargs["payload"]))
        identity.reset_mock()
        self.assertIn("Codex subscription", self.codex())
        stats = json.loads(self.cli(replay=True, report=True))
        identity.assert_not_called()
        self.assertEqual(stats["sections"]["v2.section-002"]["corrections"], 1)
        self.assertEqual(stats["total"]["quota_warnings"], 1)
        self.assertEqual(stats["total"]["total_tokens"], 21000)
        self.assertEqual(stats["total"]["cached_input_tokens"], 6000)
        self.assertEqual(stats["total"]["reasoning_output_tokens"], 3000)
        self.assertEqual(stats["requests"][0]["preflight_estimate"],
                         len(original.kwargs["payload"]) + len(original.kwargs["schema"].encode()) + 24576 + 30000)
        self.assertLessEqual(stats["total"]["max_preflight_estimate"], 100000)
        self.assertNotIn("usd_", str(stats))

    @patch.object(subscription_cli, "_binary")
    @patch.object(subprocess, "run")
    def test_codex_rejects_auth_overrides_and_key_login_before_sending(self, run, binary):
        binary.return_value = sys.executable
        with patch.dict(os.environ, {"OPENAI_API_KEY": "private error"}, clear=True):
            self.assertIn("overrides", self.codex(expected=1))
        run.assert_not_called()
        run.return_value = subprocess.CompletedProcess([], 0, b"", b"Logged in using an API key: private error")
        with patch.dict(os.environ, {}, clear=True):
            self.assertIn("ChatGPT login", self.codex(expected=1))
        run.assert_called_once()
        self.assertEqual(run.call_args.args[0][1:], ["login", "status"])
        self.assertFalse(self.first.exists())

    @patch.object(subscription_cli, "_identity")
    @patch.object(subscription_cli, "_run")
    def test_codex_only_resets_markers_before_launch(self, run, identity):
        identity.side_effect = [(1, "codex", 10), (1, "codex", 11)] + [(1, "codex", 11)] * 2
        self.assertIn("installation changed", self.codex(expected=1))
        self.assertFalse(self.first.exists())
        run.assert_not_called()
        run.side_effect = RuntimeError("network")
        self.assertIn("network", self.codex(expected=1))
        self.assertIn("Unknown call outcome", self.codex(expected=1))
        run.assert_called_once()

    @patch.object(subscription_cli, "_identity", return_value=(1, "codex"))
    @patch.object(subscription_cli, "_run")
    def test_codex_length_stop_never_sends_a_correction_or_retries(self, run, identity):
        events = [dict(type="thread.started"), dict(type="turn.started"),
                  dict(type="item.completed", item=dict(type="agent_message", text="private error")),
                  dict(type="turn.failed", incomplete_details=dict(reason="max_output_tokens"))]
        run.return_value = subprocess.CompletedProcess([], 0, b"\n".join(map(batch.compact, events)), b"")
        self.assertIn("max_output_tokens", self.codex(expected=1))
        self.assertNotIn("private error", (self.first / "stopped.json").read_text())
        self.assertFalse((self.first / "reply.json").exists())
        self.assertIn("No automatic retry", self.codex(expected=1))
        self.assertIn("No automatic retry", self.cli(replay=True, expected=1))
        run.assert_called_once()

    @patch.object(batch.cli_v5, "SubscriptionCLI")
    def test_codex_preflight_replay_and_single_turn_limits(self, client):
        self.chapter(2, "复" * 16000)
        self.assertIn("100K", self.codex(expected=1))
        client.assert_not_called()
        self.chapter(2)
        cli = client.return_value
        meta = dict(requested_model=batch.MODEL, effort="medium", num_turns=1, usage=USAGE)
        for i, change in enumerate([
            dict(requested_model="other"), dict(effort="high"), dict(num_turns=True), dict(num_turns=2),
            dict(usage=dict(USAGE, cached_input_tokens=5000)), dict(usage=dict(USAGE, total_tokens=7001)),
            dict(usage=dict(USAGE, input_tokens=53000, total_tokens=56000)),
        ]):
            self.work = self.root / f"invalid-{i}"
            cli.ask.return_value = ("{}", dict(meta, **change))
            self.codex("--effort=medium", expected=1)
            self.codex("--effort=medium", expected=1)
            self.cli(replay=True, expected=1)
            self.assertFalse((self.work / "story.json").exists())
            self.assertEqual(cli.ask.call_count, i + 1)
        client.assert_called_with("codex", batch.MODEL, "medium", subscription_checked=True)
        cli.gemini_quota.assert_not_called()

    def neon(self, *options, **kwargs):
        return self.subscription("antigravity", *options, **kwargs)

    def test_neon_cannot_switch_billing_model_or_effort(self):
        for opt in ["--model=gpt-6.2-sol", "--api-billing-checked", "--effort=medium", "--max-usd=1"]:
            with self.assertRaises(SystemExit):
                self.neon(opt)
        for provider, flag in [("antigravity", "--api-billing-checked"), ("openai", "--subscription-checked")]:
            with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                batch.parse_args(["run", str(self.work), f"--inputs={self.inputs}", f"--provider={provider}",
                                  flag, "--max-calls=1"])
        self.assertFalse(self.work.exists())

    def test_neon_only_reuses_exact_measured_prefix_and_a_single_fenced_object(self):
        prompt = "甲" * 10500
        body, schema, _ = batch.cli_v5.prepare("antigravity", prompt, "{}", reserve=20000)
        self.assertIsNone(schema)
        extra = "\n" + "乙" * 6000
        _, _, unmeasured = batch.cli_v5.prepare("antigravity", prompt + extra, "{}", reserve=20000)
        self.assertGreater(unmeasured, batch.LIMIT)
        _, _, measured = batch.cli_v5.prepare("antigravity", prompt + extra, "{}", (body, 12000), reserve=20000)
        self.assertEqual(measured, 12000 + len(extra.encode()) + 4096 + 24576 + 30000)
        with self.assertRaises(ValueError):
            batch.cli_v5.prepare("antigravity", prompt + extra, '{"other":true}', (body, 12000), reserve=20000)
        for value in ['notes\n```json\n{}\n```', '```json\n{} {}\n```', '```\n{"x":1,"x":2}\n```']:
            with self.assertRaises(ValueError):
                batch.single_object(batch.cli_v5.neon_content(value))

    @staticmethod
    def neon_metadata(**changes):
        raw = dict(input_tokens=8700, output_tokens=21000, total_tokens=29700,
                   cache_read_tokens=32, thinking_tokens=18000)
        return dict(requested_model=batch.cli_v5.NEON_SLUG, effort="high", num_turns=1, usage=dict(raw, **changes))

    @patch.object(subscription_cli, "_identity")
    @patch.object(subscription_cli, "_run")
    def test_neon_quota_uses_only_the_current_gemini_subscription(self, run, identity):
        identity.return_value = (1, "agy")
        run.return_value.stdout = b"gemini-4-neon-high"
        cli = subscription_cli.SubscriptionCLI("antigravity", "gemini-4-neon", "high", subscription_checked=True)
        buckets = [dict(window="weekly", remaining_fraction=0.5), dict(window="5h", remaining_fraction=0)]
        group = dict(name="Gemini Models", buckets=buckets)
        unrelated = dict(name="Other", buckets=[dict(window="extra", remaining_fraction=0)])
        command = dict(name="usage", data=dict(groups=[group, unrelated]))
        report = dict(status="SUCCESS", command=command, response="private error")
        run.return_value.stdout = json.dumps(report).encode()
        self.assertEqual(cli.gemini_quota(), {"weekly": 0.5, "5h": 0})
        run.assert_called_with("antigravity", "agy", ["usage", "--json"])
        buckets[1]["reset_time"] = "2026-12-31T06:58:09Z"
        run.return_value.stdout = json.dumps(report).encode()
        self.assertEqual(cli.gemini_quota(with_resets=True), (
            {"weekly": 0.5, "5h": 0}, {"weekly": None, "5h": buckets[1]["reset_time"]}))
        for bad in [[], [buckets[0]] * 2, [{}], *[
                [dict(window="5h", remaining_fraction=x)] for x in (None, True, "low", -1, 1.1, float("nan"))]]:
            group["buckets"] = bad
            run.return_value.stdout = json.dumps(report).encode()
            with self.assertRaisesRegex(RuntimeError, "^Cannot verify Gemini quota. Check agy usage.$"):
                cli.gemini_quota()
        identity.return_value = (2, "agy")
        run.reset_mock()
        with self.assertRaisesRegex(RuntimeError, "login"):
            cli.gemini_quota()
        run.assert_not_called()

    @patch.object(batch.cli_v5, "SubscriptionCLI")
    def test_neon_checks_quota_before_marking_or_sending_a_new_stage(self, client):
        cli = client.return_value
        cli.slug = batch.cli_v5.NEON_SLUG
        cli.ask.return_value = ("{}", self.neon_metadata())
        cli.gemini_quota.side_effect = [
            RuntimeError("Check agy usage."), {"weekly": 0.01, "5h": 0.85},
            {"weekly": 0.5, "5h": 0.02}, {"weekly": 0.5, "5h": 0.019}, {"weekly": 0.3, "5h": 1},
        ]
        self.assertIn("Check agy usage", self.neon(expected=1))
        self.assertIn("0 new", self.neon())
        cli.ask.assert_not_called()
        self.assertFalse(self.first.exists())
        self.assertIn("below 2%", self.neon())
        self.assertEqual(batch.load(self.work / "stages.json")["ids"], [self.first.name])
        self.assertFalse((self.first.parent / "v10.section-002").exists())
        self.assertIn("1 new", self.neon())
        self.assertEqual(cli.ask.call_count, 2)
        self.assertEqual(cli.gemini_quota.call_count, 5)
        self.assertIn("0 new", self.neon())
        self.assertEqual(cli.gemini_quota.call_count, 5)

    @patch.object(batch.cli_v5, "time")
    @patch.object(batch.cli_v5, "SubscriptionCLI")
    def test_neon_can_wait_for_the_announced_reset_without_starting_a_request(self, client, clock):
        cli = client.return_value
        cli.slug = batch.cli_v5.NEON_SLUG
        cli.ask.return_value = ("{}", self.neon_metadata())
        clock.time.return_value = 0
        first = {"weekly": 0.5, "5h": 0.01}
        times = {"5h": "1970-01-01T02:00:00+01:00"}
        recovered = {"weekly": 0.4, "5h": 0.99}
        cli.gemini_quota.side_effect = [(first, times), recovered, (recovered, times)]

        def before_reset(seconds):
            self.assertEqual(seconds, 3605)
            cli.ask.assert_not_called()
            self.assertFalse(self.first.exists())
            self.assertEqual(batch.load(self.work / "stages.json"), {"ids": []})

        clock.sleep.side_effect = before_reset
        self.assertIn("Waiting for Gemini", self.neon("--wait-for-5h-reset", calls=1))
        clock.sleep.assert_called_once()
        self.assertEqual(cli.ask.call_count, 1)
        self.assertIn("1 new", self.neon("--wait-for-5h-reset"))
        self.assertEqual(cli.ask.call_count, 2)
        self.assertEqual(cli.gemini_quota.call_count, 3)
        self.assertIn("0 new", self.neon("--wait-for-5h-reset"))
        self.assertEqual(cli.gemini_quota.call_count, 3)

    @patch.object(batch.cli_v5, "time")
    @patch.object(batch.cli_v5, "SubscriptionCLI")
    def test_neon_does_not_wait_for_weekly_or_unverified_resets_and_rechecks_once(self, client, clock):
        cli = client.return_value
        cli.slug = batch.cli_v5.NEON_SLUG
        clock.time.return_value = 0
        times = {"5h": "1970-01-01T01:00:00Z"}
        low = {"weekly": 0.9, "5h": 0}
        for state in [({"5h": 0, "weekly": 0.01}, times), ({"weekly": 0}, times),
                      (low, {}), (low, {"5h": "invalid"}), (low, {"5h": "1970-01-01T01:00:00"}),
                      (low, {"5h": "1970-01-01T06:00:00Z"}), (low, {"5h": "1969-12-30T01:00:00Z"})]:
            cli.gemini_quota.return_value = state
            self.assertIn("below 2%", self.neon("--wait-for-5h-reset"))
        clock.sleep.assert_not_called()
        cli.gemini_quota.side_effect = [(low, times), low]
        self.assertIn("below 2%", self.neon("--wait-for-5h-reset"))
        clock.sleep.assert_called_once_with(3605)
        cli.gemini_quota.side_effect = [(low, times), {"weekly": 0.6}]
        self.assertIn("windows changed", self.neon("--wait-for-5h-reset", expected=1))
        cli.gemini_quota.side_effect = [(low, times), RuntimeError("Repeat the Antigravity login preflight.")]
        self.assertIn("Repeat the Antigravity", self.neon("--wait-for-5h-reset", expected=1))
        self.assertFalse(self.first.exists())
        cli.ask.assert_not_called()

    @patch.object(subscription_cli, "_identity")
    @patch.object(subscription_cli, "_run")
    def test_neon_update_between_quota_and_ask_is_definitely_unsent(self, run, identity):
        initial, updated = (1, "agy", 10), (1, "agy", 11)
        identity.side_effect = [initial, initial, updated]
        catalog = type("Result", (), {"stdout": b"gemini-4-neon-high"})
        group = dict(name="Gemini Models", buckets=[dict(window="5h", remaining_fraction=0.6)])
        quota = dict(status="SUCCESS", command=dict(name="usage", data=dict(groups=[group])))
        run.side_effect = [catalog, type("Result", (), {"stdout": json.dumps(quota).encode()})]
        self.assertIn("installation changed", self.neon(expected=1))
        self.assertEqual([c.args[2] for c in run.call_args_list], [["models"], ["usage", "--json"]])
        self.assertFalse(self.first.exists())
        self.assertEqual(batch.load(self.work / "stages.json"), {"ids": []})
        # The same message after launch is not enough to prove non-submission.
        with patch.object(batch.cli_v5, "SubscriptionCLI") as client:
            cli = client.return_value
            cli.slug = batch.cli_v5.NEON_SLUG
            cli.gemini_quota.return_value = {"5h": 1}
            cli.ask.side_effect = [("{}", self.neon_metadata()), RuntimeError("installation changed")]
            self.assertIn("installation changed", self.neon(expected=1))
            self.assertTrue((self.first / "reply.json").is_file())
            self.assertIn("Unknown call outcome", self.neon(expected=1))
            self.assertEqual(cli.ask.call_count, 2)

    @patch.object(batch.cli_v5, "SubscriptionCLI")
    def test_neon_quota_warning_stops_then_reuses_the_full_answer(self, client):
        cli = client.return_value
        cli.slug = batch.cli_v5.NEON_SLUG
        cli.gemini_quota.return_value = {"5h": 1}
        answer = '```json\n{"name":"小兰"}\n```'
        meta = self.neon_metadata()
        cli.ask.side_effect = [batch.cli_v5.UsageWarning(answer, meta), ("{}", meta)]
        self.assertIn("Quota warning", self.neon("--model=gemini-4-neon-high", expected=1))
        client.assert_called_once_with("antigravity", "gemini-4-neon", "high", subscription_checked=True)
        prompt = cli.ask.call_args.args[0]
        self.assertIn('{"type":"object"}\n原文v2.section-002', prompt)
        self.assertEqual(cli.ask.call_args.kwargs, {"timeout": 1200})
        self.assertFalse((self.work / "budget.json").exists())
        self.assertEqual(batch.load(self.first / "reply.json")["text"], answer)
        self.assertEqual(batch.load(self.first / "request.json")["input_sha256"], batch.digest(prompt.encode()))
        self.assertIn("Changed source or model", self.cli(expected=1))
        self.assertIn("1 new", self.neon("--model=gemini-4-neon"))
        self.assertEqual(cli.ask.call_count, 2)
        self.assertEqual(batch.load(self.work / "story.json")["answers"], [{"name": "小兰"}, {}])
        client.reset_mock()
        stats = json.loads(self.cli(replay=True, report=True))
        client.assert_not_called()
        self.assertEqual(stats["total"]["total_tokens"], 59400)
        self.assertEqual(stats["total"]["quota_warnings"], 1)
        self.assertEqual(stats["total"]["reasoning_output_tokens"], 36000)
        self.assertEqual(stats["total"]["cached_input_tokens"], 64)
        self.assertLessEqual(stats["total"]["max_preflight_estimate"], 100000)
        self.assertNotIn("usd_upper_estimate", stats["total"])
        self.assertNotIn("usd_standard_estimate", stats["sections"]["v2.section-002"])

    @patch.object(batch.cli_v5, "SubscriptionCLI")
    def test_neon_preflight_and_receipt_limits_are_both_checked(self, client):
        self.chapter(2, "复" * 16000)
        self.assertIn("100K", self.neon(expected=1))
        client.assert_not_called()
        self.chapter(2)
        cli = client.return_value
        cli.slug = "gemini-4-neon"
        self.work = self.root / "fallback"
        self.assertIn("unavailable", self.neon(expected=1))
        cli.ask.assert_not_called()
        cli.slug = batch.cli_v5.NEON_SLUG
        cli.gemini_quota.return_value = {"5h": 1}
        for fault, meta in [
            ("overflow", self.neon_metadata(output_tokens=91301, total_tokens=100001)),
            ("bad-sum", self.neon_metadata(total_tokens=5000)),
            ("bad-turns", dict(self.neon_metadata(), num_turns=2)),
            ("bad-effort", dict(self.neon_metadata(), effort="medium")),
            ("bad-model", dict(self.neon_metadata(), requested_model="other")),
            ("bad-thinking", self.neon_metadata(thinking_tokens=21001)),
        ]:
            self.work = self.root / fault
            cli.ask.reset_mock()
            cli.ask.return_value = ("{}", meta)
            self.neon(expected=1)
            self.neon(expected=1)
            cli.ask.assert_called_once()
            self.assertFalse((self.work / "story.json").exists())

    @patch.object(batch, "ENGINE", REAL_ENGINE)
    @patch.object(batch.cli_v5, "SubscriptionCLI")
    def test_neon_dart_correction_reuses_measured_input_and_stays_on_subscription(self, client):
        cli = client.return_value
        cli.slug = batch.cli_v5.NEON_SLUG
        cli.gemini_quota.return_value = {"5h": 1}
        scene = dict(end="p0001", period="雨季", mode="主线", present=[], summary="原文")
        valid = json.dumps(dict(names=[], links=[], scenes=[scene], changes=[]))
        cli.ask.side_effect = [(text, self.neon_metadata()) for text in ("{}", valid, valid)]
        self.assertIn(".repair", self.neon(calls=1))
        cli.gemini_quota.return_value = {"5h": 0}
        self.assertIn("below 2%", self.neon())
        self.assertEqual(cli.ask.call_count, 1)
        cli.gemini_quota.return_value = {"5h": 1}
        self.assertIn("2 new", self.neon())
        original, repair, _ = [call.args[0] for call in cli.ask.call_args_list]
        self.assertTrue(repair.startswith(original + "\n上次答复未入库"))
        self.assertEqual(cli.ask.call_count, 3)
        stats = json.loads(self.cli(replay=True, report=True))
        self.assertEqual(stats["sections"]["v2.section-002"]["corrections"], 1)
        self.assertEqual(stats["sections"]["v2.section-002"]["calls"], 2)
        self.assertEqual(stats["total"]["max_request_tokens"], 29700)
        self.assertEqual(stats["total"]["total_tokens"], 89100)

    def test_modified_settings_source_or_work_copy_stop(self):
        self.cli(calls=1)
        self.assertIn("Changed", self.cli(effort="medium", expected=1))
        self.chapter(10, "new")
        self.assertIn("Changed", self.cli(expected=1))
        self.chapter(10)
        (self.work / "inputs" / "v2.section-002.json").write_bytes(b"{}")
        self.cli(expected=1)
        self.assertEqual(self.ask.call_count, 1)

    def test_broken_progress_pipe_before_send_leaves_batch_resumable(self):
        class ClosedPipe(io.StringIO):
            def flush(self):
                raise BrokenPipeError("disconnected")

        argv = ["run", str(self.work), f"--inputs={self.inputs}", "--provider=openai",
                "--api-billing-checked", "--max-calls=2", "--max-usd=5"]
        with redirect_stdout(ClosedPipe()), redirect_stderr(io.StringIO()):
            self.assertEqual(batch.main(argv), 1)
        self.ask.assert_not_called()
        self.assertFalse(self.first.exists())
        self.assertEqual(batch.load(self.work / "stages.json"), {"ids": []})
        with io.TextIOWrapper(io.BytesIO(), encoding="ascii") as sink, redirect_stdout(sink):
            self.assertEqual(batch.main(argv), 0)
        self.assertEqual(self.ask.call_count, 2)
        self.assertIn("0 new", self.cli(replay=True))

    def test_no_resend_after_unknown_outcome(self):
        self.ask.side_effect = RuntimeError("network")
        self.cli(expected=1)
        self.assertTrue((self.first / "request.json").exists())
        self.assertIn("Unknown call outcome", self.cli(expected=1))
        self.first.rename(self.root / "hidden")
        self.assertIn("Missing", self.cli(expected=1))
        self.assertEqual(self.ask.call_count, 1)

    def test_failed_preparation_releases_only_the_unsent_call(self):
        self.cli(calls=1)
        original = (self.first / "reply.json").read_bytes()
        save = batch.save

        for fault in ["request.json", "stages.json", "reply.json"]:
            def no_space(path, data):
                if path.name == fault:
                    raise OSError(28, "No space left")
                save(path, data)

            with patch.object(batch, "save", no_space):
                self.assertIn("No space left", self.cli(expected=1))
            self.assertEqual((self.first / "reply.json").read_bytes(), original)
            if fault != "reply.json":
                self.assertEqual(self.ask.call_count, 1)
                self.assertEqual(batch.load(self.work / "stages.json")["ids"], [self.first.name])
                self.assertEqual(list(self.first.parent.iterdir()), [self.first])
        # The final failure occurred after sending. The marker must survive.
        self.assertIn("Unknown call outcome", self.cli(expected=1))
        self.assertEqual(self.ask.call_count, 2)

    @patch.dict(os.environ, OPENAI_API_KEY="")
    def test_local_key_is_never_exported_and_environment_has_priority(self):
        env = self.root / ".env"
        with patch.object(openai_api, "ENV_FILE", env):
            with self.assertRaisesRegex(ValueError, "OPENAI_API_KEY"):
                openai_api.api_key()
            env.write_text("OTHER=$(exit 1)\nexport OPENAI_API_KEY = 'sk-private' # local\n")
            self.assertEqual(openai_api.api_key(), "sk-private")
            self.assertFalse(os.environ["OPENAI_API_KEY"])
            with patch.dict(os.environ, OPENAI_API_KEY="sk-other"):
                self.assertEqual(openai_api.api_key(), "sk-other")
            env.write_text("OPENAI_API_KEY=sk-private\nOPENAI_API_KEY=sk-other")
            with self.assertRaisesRegex(ValueError, "Duplicate"):
                openai_api.api_key()

    @patch.dict(os.environ, OPENAI_API_KEY="sk-private")
    @patch("http.client.HTTPSConnection")
    def test_http_error_leaves_private_body_unread_and_does_not_retry(self, connection):
        http = connection.return_value
        response = http.getresponse.return_value
        response.status = 401
        client = openai_api.OpenAI(batch.MODEL, "high")
        with self.assertRaisesRegex(RuntimeError, "HTTP 401") as failure:
            client.ask("private text", timeout=5, schema="{}", max_output_tokens=20)
        self.assertNotIn("private", str(failure.exception))
        response.read.assert_not_called()
        http.request.assert_called_once()
        http.close.assert_called_once()

    @patch.object(batch, "OpenAI", openai_api.OpenAI)
    @patch.object(openai_api, "api_key", return_value="sk-local-test")
    @patch.object(openai_api, "_post")
    def test_sol_only_disables_implicit_writes_for_new_v5_work(self, post, _key):
        usage = dict(input_tokens=4000, output_tokens=3000, total_tokens=7000,
                     input_tokens_details=dict(cached_tokens=0, cache_write_tokens=0))
        part = dict(type="output_text", text="{}")
        message = dict(type="message", role="assistant", status="completed", content=[part])
        post.return_value = dict(model=batch.MODEL, usage=usage, status="completed", output=[message]), "req_demo"
        self.cli(calls=1)
        self.cli(calls=1)
        self.assertEqual(post.call_count, 2)
        for call in post.call_args_list:
            body = json.loads(call.args[0])
            self.assertEqual(body["prompt_cache_options"], {"mode": "explicit"})
            self.assertIsInstance(body["input"], str)
            self.assertFalse(body["store"])
            self.assertEqual(body["truncation"], "disabled")
            self.assertEqual(body["max_output_tokens"], 20000)
            self.assertEqual(body["reasoning"], {"effort": "high"})
            output = body["text"]["format"]
            self.assertEqual(output["type"], "json_schema")
            self.assertTrue(output["strict"])
            self.assertEqual(output["schema"], {"type": "object"})
        self.assertEqual(json.loads(self.cli(replay=True, report=True))["total"]["calls_with_write_counts"], 2)
        other = openai_api.OpenAI(batch.MODEL, "high")
        other.ask("sample", schema="{}", max_output_tokens=20000, timeout=10)
        self.assertNotIn("prompt_cache_options", json.loads(post.call_args.args[0]))

    @patch.object(batch, "OpenAI", openai_api.OpenAI)
    @patch.object(openai_api, "api_key", return_value="sk-local-test")
    @patch.object(openai_api, "_post")
    def test_stops_preserve_only_provider_receipts_and_never_resubmit(self, post, _key):
        usage = dict(input_tokens=4000, output_tokens=3000, total_tokens=7000,
                     input_tokens_details={"cached_tokens": 2000}, output_tokens_details={"reasoning_tokens": 1000})
        for reason in ("refusal", "max_output_tokens", "incomplete"):
            with self.subTest(reason=reason):
                self.work = self.root / reason
                folder = self.work / "calls" / self.first.name
                post.reset_mock()
                part = (dict(type="refusal", refusal="private error") if reason == "refusal"
                        else dict(type="output_text", text="小兰"))
                data = dict(model=batch.MODEL, id="resp_demo", usage=usage, status="completed",
                            output=[dict(type="message", role="assistant", status="completed", content=[part])])
                if reason != "refusal":
                    data.update(status="incomplete", incomplete_details={"reason": reason})
                post.return_value = data, "req_demo"
                for replay in (False, False, True):
                    self.assertIn(reason, self.cli(expected=1, replay=replay))
                self.assertFalse((folder / "reply.json").exists())
                self.assertFalse((self.work / "story.json").exists())
                path = folder / "stopped.json"
                receipt = batch.load(path)
                self.assertEqual(receipt["metadata"], dict(request_id="req_demo", response_id="resp_demo",
                                                           model=batch.MODEL, usage=USAGE))
                self.assertEqual(receipt["request_sha256"], batch.digest((folder / "request.json").read_bytes()))
                self.assertEqual(receipt["reason"], reason)
                for private in ("private error", "小兰", "sk-local-test"):
                    self.assertNotIn(private, str(receipt))
                batch.save(path, dict(receipt, metadata={}))
                self.assertIn("Invalid stopped receipt", self.cli(expected=1))
                post.assert_called_once()

    def test_no_charge_after_changed_request_or_receipt(self):
        self.cli(calls=1)
        for name in ("request.json", "reply.json"):
            path = self.first / name
            original = path.read_bytes()
            data = batch.load(path)
            data["injected"] = True
            batch.save(path, data)
            self.cli(expected=1)
            path.write_bytes(original)
        self.assertEqual(self.ask.call_count, 1)

    def test_replay_refuses_modified_archive_or_deleted_stage(self):
        self.cli()
        self.OpenAI.reset_mock()
        (self.work / "story.json").write_bytes(b"{}")
        self.assertIn("Archive differs", self.cli(replay=True, expected=1))
        self.first.rename(self.root / "removed")
        self.assertIn("Missing", self.cli(expected=1))
        self.OpenAI.assert_not_called()

    def test_stop_on_missing_or_invalid_usage_even_after_resume(self):
        self.ask.return_value = ("{}", {"usage": {}})
        self.assertIn("usage", self.cli(expected=1))
        self.assertIn("usage", self.cli(expected=1))
        self.assertEqual(self.ask.call_count, 1)
        for change in (dict(cached_input_tokens=5000), dict(total_tokens=7001), dict(output_tokens=True),
                       dict(reasoning_output_tokens=3100), dict(input_tokens=98000, total_tokens=101000)):
            with self.assertRaises(ValueError):
                batch.check_usage({"usage": dict(USAGE, **change)}, 20000)

    def test_engine_error_or_invalid_model_object_not_retried(self):
        self.ask.return_value = ('{"invalid":true}', {"usage": USAGE})
        self.assertIn("rejected", self.cli(expected=1))
        self.assertIn("rejected", self.cli(expected=1))
        self.assertTrue((self.work / "engine-error.json").is_file())
        self.assertEqual(self.ask.call_count, 1)

    def test_preflight_counts_utf8_bytes_schema_and_output(self):
        self.chapter(2, "雪" * 25300)
        self.assertIn("100K", self.cli(expected=1))
        self.OpenAI.assert_not_called()

    @patch.object(batch, "ENGINE", REAL_ENGINE)
    def test_base_extends_numbering_and_cannot_send_overlapping_or_tampered_history(self):
        scene = dict(end="p0001", period="雨季", mode="主线", present=["n1"], summary="一场雨")
        answer = dict(names=[dict(ref="n1", kind="人物", at="p0001", name="原文")],
                      links=[], scenes=[scene], changes=[])
        self.ask.return_value = (json.dumps(answer), {"usage": USAGE})
        self.cli()
        base = self.work / "story.json"
        self.work = self.root / "overlap"
        self.cli(base=base, expected=1)
        self.assertEqual(self.ask.call_count, 2)
        self.work = self.root / "continued"
        self.inputs = self.root / "later"
        self.inputs.mkdir()
        self.chapter(11)
        self.cli(base=base)
        self.assertIn("E2", self.ask.call_args.args[0])
        self.assertEqual(self.ask.call_count, 3)
        entries = batch.load(self.work / "story.json")["entries"]
        self.assertEqual([r["names"][0]["ref"] for r in entries], ["E1", "E2", "E3"])
        base.unlink()
        self.assertIn("0 new", self.cli(replay=True))
        (self.work / "base.json").write_bytes(b"{}")
        self.cli(replay=True, expected=1)
        self.assertEqual(self.ask.call_count, 3)

    @patch.object(batch, "ENGINE", REAL_ENGINE)
    def test_dart_repair_is_a_separate_budgeted_call_and_replays(self):
        scene = dict(end="p0001", period="雨季", mode="主线", present=[], summary="原文")
        valid = json.dumps(dict(names=[], links=[], scenes=[scene], changes=[]))
        self.ask.side_effect = [(answer, {"usage": USAGE}) for answer in ("{}", valid, valid)]
        self.assertIn(".repair", self.cli(calls=1))
        self.assertIn("21000 tokens", self.cli(calls=2))
        story = batch.load(self.work / "story.json")
        self.assertEqual(len(story["repairs"]), 1)
        self.assertEqual([row["section"] for row in story["entries"]], ["v2.section-002", "v10.section-002"])
        self.assertIn("0 new", self.cli(replay=True))
        stats = json.loads(self.cli(replay=True, report=True))
        self.assertEqual(stats["total"]["corrections"], 1)
        self.assertEqual(stats["total"]["passages"], 2)
        self.assertEqual(stats["total"]["calls"], 3)
        self.assertEqual(stats["total"]["reasoning_output_tokens"], 3000)
        self.assertLessEqual(stats["total"]["max_preflight_bound"], 100000)
        self.assertGreater(stats["total"]["max_preflight_bound"], 24096)
        self.assertEqual(stats["total"]["sections"], 2)
        self.assertEqual(stats["volumes"]["v2"]["total_tokens"], 14000)
        self.assertEqual(stats["total"]["max_request_tokens"], 7000)
        self.assertEqual(stats["total"]["cached_input_tokens"], 6000)
        self.assertEqual(stats["total"]["usd_upper_estimate"], 0.12)
        self.assertEqual(stats["total"]["usd_standard_estimate"], 0.1026)
        self.assertEqual(list(stats["sections"]), ["v2.section-002", "v10.section-002"])
        self.assertEqual(stats["sections"]["v2.section-002"], stats["volumes"]["v2"])
        self.assertEqual(stats["sections"]["v2.section-002"]["corrections"], 1)
        self.assertEqual(stats["sections"]["v2.section-002"]["usd_standard_estimate"], 0.0684)
        self.assertEqual(self.ask.call_count, 3)

    def test_chapter_cost_includes_all_passages_and_corrections_but_peak_is_one_call(self):
        rows = [
            dict(USAGE, id="v2.section-002." + part, background_bytes=12000, preflight_bound=80000)
            for part in ("p0001-p0030", "p0031-p0070", "p0031-p0070.repair")
        ]
        rows[-1].update(input_tokens=55000, total_tokens=58000, cached_input_tokens=0)
        rows[0].update(input_tokens=48000, total_tokens=51000, cached_input_tokens=48000)
        rows.append(dict(rows[1], id="v2.section-003.p0001-p0020"))
        stats = batch.usage_report(rows)
        chapter = stats["sections"]["v2.section-002"]
        self.assertEqual((chapter["calls"], chapter["passages"], chapter["corrections"]), (3, 2, 1))
        self.assertEqual(chapter["total_tokens"], 116000)
        self.assertEqual(chapter["max_request_tokens"], 58000)
        self.assertEqual(chapter["usd_standard_estimate"], 0.209)
        self.assertEqual(chapter["usd_upper_estimate"], 0.3575)
        self.assertEqual(stats["volumes"]["v2"]["sections"], 2)
        self.assertEqual(stats["total"]["total_tokens"], 123000)

    def test_sol_receipts_keep_write_counts_without_billing_cache_hits_twice(self):
        raw = dict(input_tokens=4000, output_tokens=3000, total_tokens=7000,
                   input_tokens_details=dict(cached_tokens=2000, cache_write_tokens=1500,
                                             cache_write_tokens_details=dict(ttl_30m_tokens=1500, ttl_12h_tokens=0)),
                   output_tokens_details=dict(reasoning_tokens=1000))
        receipt = openai_api._metadata({"usage": raw}, "request")
        self.assertEqual(receipt["usage"], dict(USAGE, cache_write_input_tokens=1500,
                                               cache_write_30m_tokens=1500, cache_write_12h_tokens=0))
        self.ask.side_effect = [("{}", receipt), ("{}", {"usage": USAGE})]
        self.cli()
        stats = json.loads(self.cli(replay=True, report=True))
        first = stats["sections"]["v2.section-002"]
        self.assertEqual(first["usd_standard_estimate"], 0.03495)
        self.assertEqual(stats["total"]["total_tokens"], 14000)
        self.assertEqual(stats["total"]["cache_write_input_tokens"], 1500)
        self.assertEqual(stats["total"]["calls_with_write_counts"], 1)
        self.assertEqual(stats["total"]["usd_standard_estimate"], 0.06915)
        self.assertEqual(stats["total"]["usd_upper_estimate"], 0.08)
        self.assertNotIn("cache_write_input_tokens", stats["requests"][1])

    def test_sol_rejects_overlapping_writes_and_unrequested_long_retention(self):
        for changes in [
            {"cache_write_input_tokens": 2001}, {"cache_write_input_tokens": -1},
            {"cache_write_input_tokens": True}, {"cache_write_30m_tokens": 500},
            {"cache_write_input_tokens": 1000, "cache_write_30m_tokens": 999},
            {"cache_write_input_tokens": 1000, "cache_write_30m_tokens": 999, "cache_write_12h_tokens": 1},
        ]:
            with self.assertRaisesRegex(ValueError, "cache writes"):
                batch.check_usage({"usage": dict(USAGE, **changes)}, 20000)

    def test_optional_reasoning_breakdown_does_not_silently_report_zero(self):
        usage = dict(USAGE)
        del usage["reasoning_output_tokens"]
        self.ask.return_value = ('{}', {"usage": usage})
        self.cli()
        stats = json.loads(self.cli(replay=True, report=True))
        self.assertIsNone(stats["total"]["reasoning_output_tokens"])
        self.assertIsNone(stats["sections"]["v2.section-002"]["reasoning_output_tokens"])
        self.assertEqual(stats["total"]["output_tokens"], 6000)
        self.assertEqual(stats["total"]["total_tokens"], 14000)


if __name__ == "__main__":
    unittest.main()
