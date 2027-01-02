"""Verify both headless protocols offline, with no installed CLI or account."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "skills/loremark-batch/scripts"))
import subscription_cli as cli  # noqa: E402


def codex_events():
    return [
        dict(type="thread.started", thread_id="private"),
        dict(type="turn.started"),
        dict(type="item.completed", item=dict(type="reasoning", text="private")),
        dict(type="item.completed", item=dict(type="agent_message", text='{"ok":true}',
                                               phase="final_answer")),
        dict(type="turn.completed", usage=dict(input_tokens=150, cached_input_tokens=120,
             cache_write_input_tokens=0, output_tokens=20, reasoning_output_tokens=6, debug="private")),
    ]


def agy_events():
    return [
        dict(event="init", conversation_id="private", init=dict(
            model="gemini-4-neon-high", agent="loremark-reader", permission_mode="strict",
            tools=["run_command"])),
        dict(event="step_update", step_update=dict(step_type="user_input", state="DONE")),
        dict(event="step_update", step_update=dict(step_type="agent_response", text_delta="private")),
        dict(event="step_update", step_update=dict(step_type="checkpoint", state="DONE")),
        dict(event="result", result=dict(status="SUCCESS", num_turns=1, conversation_id="private",
             response='{"ok":true}', usage=dict(input_tokens=150, cache_read_tokens=120,
             output_tokens=20, thinking_tokens=6, total_tokens=170))),
    ]


class SubscriptionCliTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        for name in (".local/bin/codex", ".gemini/bin/agy"):
            binary = self.home / name
            binary.parent.mkdir(parents=True)
            binary.touch(mode=0o700)
        self.auth = {"codex": b"Logged in using ChatGPT\n",
                     "agy": b"Signed in as private@example.org (Google OAuth).\n"}
        self.events = {"codex": codex_events(), "agy": agy_events()}
        self.calls = []
        self.failure = None
        self.warning = b""
        self.schema = None
        for mock in (patch.dict(os.environ, {"HOME": str(self.home), "USER": "tester",
                                            "CODEX_THREAD_ID": "private"}, clear=True),
                     patch.object(cli.subprocess, "run", self.simulate)):
            mock.start()
            self.addCleanup(mock.stop)

    def simulate(self, command, **kwargs):
        name = Path(command[0]).name
        self.calls.append((command, kwargs))
        self.assertNotIn("private", str(command[1:]))
        self.assertEqual(set(kwargs["env"]), {"HOME", "USER", "PATH"})
        self.assertEqual(kwargs["env"]["HOME"], str(self.home))
        self.assertTrue(kwargs["capture_output"])
        if command[1] == "login":
            self.assertEqual(command[2:], ["status" if name == "codex" else "--status"])
            self.assertEqual(kwargs["input"], b"")
            return subprocess.CompletedProcess(command, 0, b"", self.auth[name])
        if command[1] == "models":
            return subprocess.CompletedProcess(command, 0, b"gemini-4-neon-high\tGemini Neon (High)\n")
        if name == "agy":
            reader = Path(kwargs["cwd"]) / ".agents/agents/loremark-reader.md"
            self.assertIn("tools: []", reader.read_text())
        else:
            files = {path.name: path.read_text() for path in Path(kwargs["cwd"]).iterdir()}
            self.assertEqual(files, {"schema.json": self.schema} if self.schema else {})
        if self.failure:
            if isinstance(self.failure, Exception):
                raise self.failure
            return subprocess.CompletedProcess(command, *self.failure)
        data = "\n".join(json.dumps(x) for x in self.events[name]).encode()
        return subprocess.CompletedProcess(command, 0, data, self.warning)

    @staticmethod
    def client(name, **changes):
        args = dict(provider=name, model="gpt-6.2-sol" if name == "codex" else "gemini-4-neon",
                    effort="high", subscription_checked=True)
        return cli.SubscriptionCLI(**(args | changes))

    def test_codex_one_large_stdin_and_cache_totals(self):
        prompt = "私密\n$(echo private)" * 32000
        answer, meta = self.client("codex").ask(prompt, timeout=50)
        self.assertEqual(answer, '{"ok":true}')
        self.assertEqual(meta["usage"]["total_tokens"], 170)
        self.assertEqual(meta["usage"]["reasoning_output_tokens"], 6)
        self.assertNotIn("private", str(meta))
        self.assertEqual(len(self.calls), 3)
        command, kw = self.calls[-1]
        self.assertEqual(command[1], "exec")
        self.assertEqual(command[-1], "-")
        self.assertEqual(kw["input"].decode(), prompt)
        self.assertEqual(kw["timeout"], 50)
        self.assertFalse(Path(kw["cwd"]).exists())
        for flag in ("--json", "--ephemeral", "--ignore-user-config", "--no-subagents",
                     "--no-read-memories", "skills.include_instructions=false"):
            self.assertIn(flag, command)
        for flag, value in (("--model", "gpt-6.2-sol"), ("--effort", "high"),
                            ("--sandbox", "read-only"), ("--web-search", "disabled")):
            self.assertEqual(command[command.index(flag) + 1], value)
        disabled = {command[i + 1] for i, flag in enumerate(command) if flag == "--disable"}
        self.assertTrue({"shell_tool", "plugins", "hooks", "apps", "browser_use"} <= disabled)

    def test_only_codex_takes_a_schema_because_agy_would_ask_again(self):
        self.schema = '{"type":"object"}'
        self.client("codex").ask("hi", timeout=50, schema=self.schema)
        command, kw = self.calls[-1]
        self.assertEqual(command[1:3], ["exec", "--output-schema"])
        self.assertEqual(Path(command[3]), Path(kw["cwd"]) / "schema.json")
        self.assertEqual(command[-1], "-")
        self.client("antigravity").ask("hi", timeout=50, schema=self.schema)
        self.assertNotIn("--json-schema", self.calls[-1][0])

    def test_antigravity_one_json_line_denials_and_no_credits(self):
        prompt = '/run\n私密\n{"event":"user","message":{}}\n' * 12000
        answer, meta = self.client("antigravity").ask(prompt, timeout=31)
        self.assertEqual(answer, '{"ok":true}')
        self.assertEqual(meta["usage"]["total_tokens"], 170)
        self.assertNotIn("private", str(meta))
        self.assertEqual(len(self.calls), 4)
        command, kw = self.calls[-1]
        self.assertEqual(kw["input"].count(b"\n"), 1)
        self.assertEqual(json.loads(kw["input"]), {"event": "user", "message": {"content": prompt}})
        self.assertFalse(Path(kw["cwd"]).exists())
        for flag in ("--no-server", "--disable-slash-commands", "--sandbox"):
            self.assertIn(flag, command)
        for flag in ("-p", "--dangerously-skip-permissions", "--continue", "--resume"):
            self.assertNotIn(flag, command)
        for flag, value in (("--input-format", "stream-json"), ("--output-format", "stream-json"),
                            ("--agent", "loremark-reader"), ("--model", "gemini-4-neon-high"),
                            ("--effort", "high")):
            self.assertEqual(command[command.index(flag) + 1], value)
        settings = json.loads(command[command.index("--settings") + 1])
        self.assertIs(settings["useG1Credits"], False)
        self.assertEqual(settings["toolPermission"], "strict")
        self.assertTrue({"command(*)", "mcp(*)", "read_url(*)", "read_file(*)", "write_file(*)"}
                        <= set(settings["permissions"]["deny"]))

    def test_subscription_and_options_checked_before_prompt(self):
        for name in ("codex", "antigravity"):
            for options in (dict(subscription_checked=False), dict(effort="invalid"), dict(model=None),
                            dict(model="--config"), dict(model="name with spaces")):
                with self.assertRaises((RuntimeError, ValueError)):
                    self.client(name, **options)
        with self.assertRaises(ValueError):
            self.client("antigravity", model="gemini-4-neon-low")
        self.assertFalse(self.calls)
        with self.assertRaisesRegex(RuntimeError, "unavailable"):
            self.client("antigravity", effort="xhigh")
        self.assertFalse(any(kw["input"] for _, kw in self.calls))

    def test_reject_keys_custom_endpoints_and_changed_login(self):
        for name, var in (("codex", "CODEX_API_KEY"), ("codex", "OPENAI_API_KEY"),
                          ("codex", "OPENAI_BASE_URL"), ("codex", "CODEX_HOME"),
                          ("antigravity", "GEMINI_API_KEY"), ("antigravity", "GOOGLE_API_KEY")):
            with patch.dict(os.environ, {var: "private"}), self.assertRaises(RuntimeError):
                self.client(name)
        config = self.home / ".gemini/antigravity-cli/settings.json"
        config.parent.mkdir()
        for value in ("invalid", '{"modelProvider":"gemini"}', '{"customModels":[{}]}'):
            config.write_text(value)
            with self.assertRaises(RuntimeError):
                self.client("antigravity")
        config.unlink()
        self.assertFalse(self.calls)
        for name, binary, bad in (("codex", "codex", b"Logged in using an API key: private"),
                                  ("antigravity", "agy", b"Signed in as other@gmail.com (Google OAuth).")):
            client = self.client(name)
            self.auth[binary] = bad
            with self.assertRaises(RuntimeError) as error:
                client.ask("private", timeout=3)
            self.assertNotIn("private", str(error.exception))
        self.assertFalse(any(kw["input"] for _, kw in self.calls))

    def test_implementation_errors_show_only_enumerated_antigravity_labels(self):
        cases = [
            (dict(event="step_update", step_update=dict(step_type="agent_response", state="ERROR",
                                                        text_delta="private")),
             "event=step_update, step_type=agent_response, state=ERROR, tool_or_subagent=False"),
            (dict(event="step_update", step_update=dict(step_type="tool", tool_name="private", state="DONE")),
             "event=step_update, step_type=tool, state=DONE, tool_or_subagent=True"),
            (dict(event="private", step_update=dict(step_type="private", state=["private"])),
             "event=other, step_type=other, state=other, tool_or_subagent=False"),
            (dict(event="error", message="private"),
             "event=error, step_type=absent, state=absent, tool_or_subagent=False"),
        ]
        for event, expected in cases:
            events = agy_events()
            events[1] = event
            with self.assertRaises(RuntimeError) as caught:
                cli._parse_agy(events, "gemini-4-neon-high")
            self.assertIn(expected, str(caught.exception))
            self.assertNotIn("private", str(caught.exception))

    def test_reject_tools_errors_multiple_answers_and_incomplete_turns(self):
        cases = [
            ("codex", 2, dict(type="item.started", item=dict(type="command_execution"))),
            ("codex", 2, dict(type="item.completed", item=dict(type="mcp_tool_call"))),
            ("codex", 2, codex_events()[3]),
            ("codex", 3, dict(type="error", message="private")),
            ("codex", -1, dict(type="turn.failed")),
            ("codex", -1, dict(type="turn.completed", usage=dict(input_tokens=True, output_tokens=3))),
            ("agy", 0, dict(event="init", init=dict(permission_mode="always-proceed"))),
            ("agy", 1, dict(event="step_update", step_update=dict(step_type="tool"))),
            ("agy", 2, dict(event="step_update", step_update=dict(step_type="agent_response",
                                                                   tool_name="write_to_file"))),
            ("agy", 3, agy_events()[-1]),
            ("agy", -1, dict(event="result", result=dict(status="ERROR", error="private"))),
        ]
        for name, index, event in cases:
            with self.subTest(name=name, index=index):
                self.events[name] = codex_events() if name == "codex" else agy_events()
                self.events[name][index] = event
                client = self.client("codex" if name == "codex" else "antigravity")
                with self.assertRaises(RuntimeError) as error:
                    client.ask("private", timeout=2)
                self.assertNotIn("private", str(error.exception))

    def test_failure_redaction_and_preserve_only_verified_warning(self):
        for name in ("codex", "antigravity"):
            client = self.client(name)
            self.warning = b"quota exceeded: private"
            self.failure = None
            with self.assertRaises(cli.UsageWarning) as caught:
                client.ask("private", timeout=10)
            self.assertEqual(caught.exception.answer, '{"ok":true}')
            for failure in ((1, b"private"), (0, b"private"), (0, b"[]"),
                            subprocess.TimeoutExpired("private", 10), OSError("private")):
                self.failure = failure
                before = len(self.calls)
                with self.assertRaises(RuntimeError) as error:
                    client.ask("private", timeout=10)
                self.assertNotIsInstance(error.exception, cli.UsageWarning)
                self.assertEqual(len(self.calls), before + 2)
                self.assertNotIn("private", str(error.exception))

    def test_wrong_model_or_denied_tool_is_never_a_reusable_draft(self):
        client = self.client("antigravity")
        for warning in (b"Model fallback: private", b"Tool run_command denied: private"):
            self.warning = warning
            with self.assertRaises(RuntimeError) as error:
                client.ask("private", timeout=3)
            self.assertNotIsInstance(error.exception, cli.UsageWarning)
            self.assertNotIn("private", str(error.exception))
        self.warning = b""
        for field, bad in (("model", "wrong"), ("agent", "other"), ("permission_mode", "auto")):
            with patch.dict(self.events["agy"][0]["init"], {field: bad}):
                with self.assertRaises(RuntimeError):
                    client.ask("private", timeout=3)


if __name__ == "__main__":
    unittest.main()
