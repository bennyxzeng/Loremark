"""Test the subscription boundary without running any installed Claude binary."""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT_DIR = Path(__file__).resolve().parents[2] / "skills/loremark-batch/scripts"
sys.path.insert(0, str(SCRIPT_DIR))

import claude_print as cli  # noqa: E402
from output_limit import OutputLimit  # noqa: E402


class ClaudePrintTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.home = Path(work.name).resolve()
        self.binary = self.home / ".local/bin/claude"
        self.binary.parent.mkdir(parents=True)
        self.binary.touch(mode=0o700)
        self.status = dict(loggedIn=True, authMethod="claude.ai", apiProvider="firstParty",
                           subscriptionType="max", email="private@example.org", orgId="private")
        self.reply = dict(type="result", subtype="success", result=' {"answer":"私密"}\n',
                          stop_reason="end_turn", num_turns=1, duration_ms=100, is_error=False,
                          modelUsage={cli.MODEL: {"provider": "firstParty",
                                                  "canonicalModel": cli.MODEL, "private": "private"}},
                          fast_mode_state="off", fast_mode_disabled_reason="private",
                          total_cost_usd=0.2, session_id="private",
                          usage=dict(input_tokens=100, output_tokens=60,
                                     cache_read_input_tokens=3, speed="standard",
                                     fallback_credit=None, other="private"))
        self.calls = []
        self.failure = None
        for mock in (patch.dict(os.environ, {"HOME": str(self.home), "USER": "test-user",
                                            "OTHER_KEY": "private"},
                                clear=True),
                     patch.object(cli, "_confirmed", None),
                     patch.object(cli.subprocess, "run", self.simulate)):
            mock.start()
            self.addCleanup(mock.stop)

    def simulate(self, command, **kwargs):
        self.calls.append((command, kwargs))
        self.assertEqual(command[0], str(self.binary))
        self.assertEqual(list(Path(kwargs["cwd"]).iterdir()), [])
        self.assertTrue(kwargs["capture_output"])
        self.assertEqual(kwargs["env"]["USER"], "test-user")
        self.assertNotIn("OTHER_KEY", kwargs["env"])
        self.assertNotIn("--bare", command)
        self.assertNotIn("--fallback-model", command)
        for flag in ("--safe-mode", "--restricted", "--strict-mcp-config"):
            self.assertIn(flag, command)
        if "-p" in command:
            if self.failure:
                if isinstance(self.failure, Exception):
                    raise self.failure
                return subprocess.CompletedProcess(command, *self.failure)
            data = self.reply
        else:
            self.assertEqual(command[-3:], ["auth", "status", "--json"])
            self.assertEqual(kwargs["input"], b"")
            data = self.status
        return subprocess.CompletedProcess(command, 0, json.dumps(data).encode())

    def structured(self, *content, **changes):
        """The verbose reply to a request with a schema."""
        result = dict(self.reply, result=None, stop_reason="tool_use", num_turns=2,
                      terminal_reason="completed")
        return [dict(type="system", subtype="init"),
                *(dict(type="assistant", message=dict(content=[block])) for block in content),
                dict(type="rate_limit_event", rate_limit_info=dict(status="allowed", isUsingOverage=False)),
                dict(result, **changes)]

    def ask(self, **changes):
        options = dict(prompt="私密 $(echo private)", model="claude-opus-5-6",
                       effort="high", timeout=321)
        return cli.ask(**(options | changes))

    def test_single_turn_and_filtered_metadata(self):
        info = cli.preflight(subscription_checked=True)
        answer, meta = self.ask()
        self.assertEqual(len(self.calls), 3)  # startup, recheck, print
        command, kw = self.calls[-1]
        for key, value in (("--model", cli.MODEL), ("--effort", "high"), ("--tools", ""),
                           ("--max-turns", "1"), ("--permission-mode", "dontAsk"),
                           ("--output-format", "json"), ("--setting-sources", "")):
            self.assertEqual(command[command.index(key) + 1], value)
        self.assertIn("--no-session-persistence", command)
        self.assertIn("--disable-slash-commands", command)
        self.assertTrue(json.loads(command[command.index("--settings") + 1])["disableAllHooks"])
        self.assertEqual(kw["input"].decode(), "私密 $(echo private)")
        self.assertEqual(kw["timeout"], 321)
        self.assertEqual(kw["env"]["CLAUDE_CODE_MAX_RETRIES"], "0")
        self.assertEqual(kw["env"]["CLAUDE_CODE_DISABLE_FAST_MODE"], "1")
        self.assertFalse(Path(kw["cwd"]).exists())
        self.assertEqual(answer, self.reply["result"])
        self.assertEqual(meta["usage"]["cache_read_input_tokens"], 3)
        self.assertEqual(meta["usage"]["speed"], "standard")
        self.assertEqual(meta["total_cost_usd"], 0.2)
        self.assertNotIn("private", str((info, command[1:], meta)))
        self.assertNotIn("私密", str((command, meta)))

    def test_schema_answer_comes_from_the_submission(self):
        cli.preflight(subscription_checked=True)
        submit = dict(type="tool_use", name="StructuredOutput", input={"answer": "私密", "era_id": None})
        talk = dict(type="text", text="private")
        self.failure = (0, json.dumps(self.structured(talk, submit)).encode())
        answer, meta = self.ask(schema='{"type":"object"}')
        command, _ = self.calls[-1]
        self.assertEqual(command[command.index("--json-schema") + 1], '{"type":"object"}')
        self.assertEqual(command[command.index("--max-turns") + 1], "1")
        self.assertIn("--verbose", command)
        self.assertEqual(answer, '{"answer":"私密","era_id":null}')
        self.assertEqual((meta["num_turns"], meta["stop_reason"]), (1, "tool_use"))
        self.assertNotIn("private", str(meta))

    def test_output_limit_is_local_to_the_requested_generation(self):
        cli.preflight(subscription_checked=True)
        for invalid in (True, 0, -1, "20000"):
            with self.assertRaises(RuntimeError):
                self.ask(max_output_tokens=invalid)
        self.ask(max_output_tokens=20000)
        self.ask()
        limits = [kw["env"].get("CLAUDE_CODE_MAX_OUTPUT_TOKENS") for _, kw in self.calls]
        self.assertEqual(limits, [None, None, "20000", None, None])

    def test_rejected_schema_answer_is_returned_for_the_caller_to_save(self):
        cli.preflight(subscription_checked=True)
        stopped = dict(subtype="error_max_turns", is_error=True, terminal_reason="max_turns")
        broken = {"__unparsedToolInput": {"raw": '{"answer":"私', "len": 13}}
        for block, stop, expected in (
                (dict(type="tool_use", input={"other": 1}), "tool_use", '{"other":1}'),
                (dict(type="tool_use", input=broken), "tool_use", '{"answer":"私'),
                (dict(type="text", text='{"answer":1}'), "end_turn", '{"answer":1}')):
            self.failure = (1, json.dumps(self.structured(block, stop_reason=stop, **stopped)).encode())
            before = len(self.calls)
            self.assertEqual(self.ask(schema="{}")[0], expected)
            self.assertEqual(len(self.calls), before + 2)
        self.failure = (1, json.dumps(self.structured(dict(type="tool_use", input=broken),
                                                      stop_reason="max_tokens", **stopped)).encode())
        with self.assertRaises(OutputLimit) as error:
            self.ask(schema="{}")
        self.assertEqual(error.exception.answer, '{"answer":"私')

    def test_schema_reply_must_be_one_finished_request(self):
        cli.preflight(subscription_checked=True)
        submit = dict(type="tool_use", input={"answer": 1})
        for code, reply in ((0, self.structured()), (0, self.structured(submit, submit, num_turns=3)),
                            (0, self.structured(submit, num_turns=3)), (0, self.structured(submit, modelUsage={})),
                            (1, self.structured(submit, subtype="error_during_execution", is_error=True)),
                            (0, []), (0, ["private"]), (0, dict(self.reply))):
            self.failure = (code, json.dumps(reply).encode())
            with self.subTest(reply=reply), self.assertRaises(RuntimeError) as error:
                self.ask(schema="{}")
            self.assertNotIsInstance(error.exception, cli.UsageWarning)
            self.assertNotIn("private", str(error.exception))
        for info in (dict(status="allowed_warning"), dict(status="allowed", isUsingOverage=True)):
            events = self.structured(submit)
            events[-2]["rate_limit_info"] = info
            self.failure = (0, json.dumps(events).encode())
            with self.assertRaises(cli.UsageWarning) as error:
                self.ask(schema="{}")
            self.assertEqual(error.exception.answer, '{"answer":1}')

    def test_explicit_confirmation_required_and_reset_before_rechecking(self):
        with self.assertRaises(RuntimeError):
            self.ask()
        with self.assertRaises(RuntimeError):
            cli.preflight()
        self.assertEqual(self.calls, [])
        cli.preflight(subscription_checked=True)
        with self.assertRaises(RuntimeError):
            cli.preflight(subscription_checked="yes")
        with self.assertRaises(RuntimeError):
            self.ask()
        self.assertEqual(len(self.calls), 1)

    def test_reject_provider_or_auth_environment_before_launch(self):
        for name in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
                     "CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_USE_BEDROCK",
                     "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CONFIG_DIR"):
            with self.subTest(name=name), patch.dict(os.environ, {name: "private"}):
                with self.assertRaises(RuntimeError) as error:
                    cli.preflight(subscription_checked=True)
                self.assertNotIn("private", str(error.exception))
        self.assertEqual(self.calls, [])

    def test_auth_rechecked_before_every_request(self):
        cli.preflight(subscription_checked=True)
        for change in (dict(loggedIn=False), dict(authMethod="apiKey"), dict(email=None),
                       dict(apiProvider="bedrock"), dict(apiKeySource="private"),
                       dict(subscriptionType="team"), dict(subscriptionType=None),
                       dict(orgId="changed"), dict(email="changed"), dict(apiKeyHelper="private")):
            with self.subTest(change=change), patch.dict(self.status, change):
                with self.assertRaises(RuntimeError):
                    self.ask()
        self.assertFalse(any("-p" in cmd for cmd, _ in self.calls))

    def test_reject_different_model_effort_or_invalid_input(self):
        cli.preflight(subscription_checked=True)
        for change in (dict(model="opus"), dict(effort="max"), dict(prompt=" "), dict(timeout=0)):
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                self.ask(**change)
        self.assertEqual(len(self.calls), 1)

    def test_reject_incomplete_or_unexpected_output_without_retry(self):
        cli.preflight(subscription_checked=True)
        for change in (dict(is_error=True), dict(result=""), dict(stop_reason="max_tokens"),
                       dict(subtype="error"), dict(num_turns=2), dict(modelUsage={}),
                       dict(modelUsage={cli.MODEL: {}, "sonnet": {}}),
                       dict(modelUsage={cli.MODEL: {"provider": "gateway", "canonicalModel": cli.MODEL}}),
                       dict(modelUsage={cli.MODEL: {"provider": "firstParty", "canonicalModel": "opus"}}),
                       dict(usage={"input_tokens": "private", "output_tokens": 4}),
                       dict(total_cost_usd="private"), dict(duration_ms=None),
                       dict(fast_mode_state="on"), dict(terminal_reason="blocking_limit"),
                       dict(usage={**self.reply["usage"], "speed": "fast"}),
                       dict(rate_limit_info={"status": "allowed_warning"}),
                       dict(usage_credits=True), dict(overage=True)):
            before = len(self.calls)
            with self.subTest(change=change), patch.dict(self.reply, change):
                with self.assertRaises(RuntimeError) as error:
                    self.ask()
                self.assertNotIn("private", str(error.exception))
                self.assertEqual(len(self.calls), before + 2)

    def test_warned_reply_must_be_verified_before_preserving_it(self):
        cli.preflight(subscription_checked=True)
        self.failure = (0, json.dumps(self.reply).encode(), b"Usage credits: private")
        with self.assertRaises(cli.UsageWarning) as caught:
            self.ask()
        self.assertEqual(caught.exception.answer, self.reply["result"])
        self.assertNotIn("private", str(caught.exception.metadata))
        self.failure = (0, json.dumps(dict(self.reply, modelUsage={})).encode(), b"Usage credits")
        with self.assertRaises(RuntimeError) as caught:
            self.ask()
        self.assertNotIsInstance(caught.exception, cli.UsageWarning)

    def test_failures_never_echo_unsafe_cli_output_or_retry(self):
        cli.preflight(subscription_checked=True)
        for failure in ((1, b"private"), (0, b"private"), (0, b"[]"),
                        (0, json.dumps(self.reply).encode(), b"Usage credits: private"),
                        subprocess.TimeoutExpired("private", 1), OSError("private")):
            self.failure = failure
            before = len(self.calls)
            with self.assertRaises(RuntimeError) as error:
                self.ask()
            self.assertNotIn("private", str(error.exception))
            self.assertEqual(len(self.calls), before + 2)


if __name__ == "__main__":
    unittest.main()
