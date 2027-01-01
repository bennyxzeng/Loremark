"""Exercise the subscription choice boundaries without contacting a provider."""

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "skills/loremark-batch/scripts"))

import claude_print as claude  # noqa: E402
import cli_v5  # noqa: E402


class TransportTest(unittest.TestCase):
    @patch.object(claude, "_confirmed", "same")
    @patch.object(claude, "_identity", return_value="same")
    @patch.object(claude, "_binary", return_value="binary")
    @patch.object(claude, "_run")
    def test_explicit_sonnet_preserves_story_limits(self, run, binary, identity):
        model = "claude-sonnet-5-6"
        kwargs = dict(prompt="private", model=model, effort="medium", timeout=5,
                      schema="{}", max_output_tokens=10000)
        with self.assertRaises(RuntimeError):
            claude.ask(**kwargs)
        with self.assertRaises(RuntimeError):
            claude.ask_reader(**dict(kwargs, model="sonnet"))
        with self.assertRaises(RuntimeError):
            claude.ask_reader(**dict(kwargs, effort="max"))
        run.assert_not_called()
        run.return_value = dict(
            type="result", stop_reason="tool_use", num_turns=2, answer="{}",
            usage=dict(input_tokens=10, output_tokens=1), duration_ms=50, total_cost_usd=0.0,
            modelUsage={model: dict(canonicalModel=model, provider="firstParty")})
        result, metadata = claude.ask_reader(**kwargs)
        self.assertEqual(("{}", model, "medium"), (result, metadata["model"], metadata["effort"]))
        args = run.call_args.args[1]
        self.assertEqual("medium", args[args.index("--effort") + 1])
        self.assertEqual("", args[args.index("--tools") + 1])
        self.assertEqual(10000, run.call_args.kwargs["max_output_tokens"])
        with self.assertRaisesRegex(RuntimeError, "Unexpected Claude"):
            claude.ask_reader(**dict(kwargs, model=claude.MODEL))

    def test_gemini_plain_prompt_and_pinned_effort(self):
        prefix = "文" * 5000
        prompt = prefix + "\n材料"
        request, schema, estimate = cli_v5.prepare(
            "antigravity", prompt, None, (prefix, 1000), reserve=30000)
        self.assertEqual((prompt, None, 1000 + 7 + 4096 + 24576 + 30000), (request, schema, estimate))
        with self.assertRaisesRegex(ValueError, "prefix"):
            cli_v5.prepare("antigravity", prompt, None, ("other", 10), reserve=30000)
        args = SimpleNamespace(provider="antigravity", model="gemini-helium", effort="medium")
        slug = "gemini-helium-medium"
        response = dict(requested_model=slug, effort=args.effort, num_turns=1,
                        usage=dict(input_tokens=12, output_tokens=9, total_tokens=21))
        self.assertEqual(21, cli_v5.usage(args, response, gemini_slug=slug)["total_tokens"])
        with self.assertRaisesRegex(ValueError, "Unexpected CLI"):
            cli_v5.usage(args, response)
