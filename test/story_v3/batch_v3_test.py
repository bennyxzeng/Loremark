"""Offline V3 batch integration: real Dart CLI with mocked subscription transports."""

import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "skills/loremark-batch/scripts"))
import batch_v3 as batch  # noqa: E402


def delta(**tables):
    obj = {name: [] for name in ("new_entities", "names", "aliases", "disambiguators",
           "identity_links", "state_slots", "core_traits", "relationships", "scenes",
           "mysteries", "transitions")}
    return json.dumps(dict(obj, **tables))


FIRST = delta(mysteries=[["who", "Who is the Grey Fox?", [], "explicit", None, "current",
                          [["p0006", "Grey Fox"]]]])
SECOND = delta(transitions=[["clue", "resolve", "f000001", None, "Possibly Petr.", "inferred",
                             None, "current", [["p0004", "Petr Lask"]]]])
REVIEW = json.dumps(dict(decisions=[["i1", "downgrade", None]]))
BRIEFING = json.dumps(dict(macro_situation=[], core_cast_anchors=[], active_commitments=[],
                           open_mysteries_focus=[dict(text="Still unknown.", supporting_record_ids=["f000001"])]))
USAGE = {"usage": {"input_tokens": 10, "output_tokens": 7, "cache_read_input_tokens": 5,
                   "cache_creation_input_tokens": 3}}


class BatchV3Test(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name).resolve() / "batch"
        self.root = self.work.parent / "series"
        self.preflight = self.mock(batch.claude_print, "preflight")
        self.ask = self.mock(batch.claude_print, "ask")
        self.other = self.mock(batch.subscription_cli, "SubscriptionCLI")

    def mock(self, module, name):
        handle = patch.object(module, name)
        self.addCleanup(handle.stop)
        return handle.start()

    def init(self, sections="002"):
        batch.dart(self.root, "init", epub="test/fixtures/story_update/story.epub", sections=sections)

    def cli(self, *extra, provider="claude", command="resume", limit=1, expected=0):
        out = io.StringIO()
        with redirect_stderr(out), redirect_stdout(out):
            result = batch.main([command, str(self.work), "--root", str(self.root), "--provider", provider,
                                 "--subscription-checked", "--max-calls", str(limit), *extra])
        self.assertEqual(result, expected, out.getvalue())
        self.assertNotIn("Grey Fox", out.getvalue())
        return out.getvalue()

    def test_real_dart_serial_review_and_warning_resume(self):
        self.init("002,003")
        self.ask.side_effect = [(FIRST, USAGE), (SECOND, USAGE), ("{}", USAGE),
                                batch.claude_print.UsageWarning(REVIEW, USAGE), (BRIEFING, USAGE)]
        self.assertIn("Paused", self.cli("--budget-bytes=9000", "--quote-moved=off", command="run", limit=2))
        self.assertEqual(self.ask.call_count, 2)
        policy = dict(moved=False, snapped=True)
        self.assertEqual(batch.load(self.work / "batch.json")["quote_repair"], policy)
        bundle = self.work / "bundles/v1.section-002"
        self.assertEqual(batch.load(bundle / "manifest.json")["quote_repair"], policy)
        self.assertEqual(batch.load(bundle / "topical.json")["issues"], [])
        self.assertIn("changed", self.cli("--quote-moved=on", expected=1))
        self.assertIn("changed", self.cli("--quote-snapped=off", expected=1))
        self.assertEqual(self.ask.call_count, 2)
        self.assertIn("reconcile-001", self.cli(expected=1))
        self.assertIn("warning", self.cli("--retry", expected=1))
        self.assertEqual(batch.load(self.work / "progress.json")["state"], "warning")
        self.assertIn("Complete", self.cli())
        self.assertEqual(self.ask.call_count, 5)
        self.assertEqual(self.ask.call_args.kwargs, dict(model="claude-opus-5-6", effort="high", timeout=1800))
        self.assertIn("NEW_SECTION", self.ask.call_args_list[0].args[0])
        self.assertNotIn("NEW_SECTION", self.ask.call_args_list[2].args[0])
        self.assertEqual(self.ask.call_args_list[2], self.ask.call_args_list[3])
        self.assertNotIn("NEW_SECTION", self.ask.call_args_list[4].args[0])
        self.assertEqual(batch.dart(self.root, "replay")["verified_briefings"], 1)
        rows = [json.loads(line) for line in (self.work / "journal.jsonl").read_text().splitlines()]
        calls = [r for r in rows if r["event"] == "response"]
        self.assertEqual([r["kind"] for r in calls], ["chapter", "chapter", "reconcile", "reconcile", "briefing"])
        self.assertTrue(calls[3]["warning"])
        self.assertEqual([r["scope"] for r in rows if r["event"] == "retry"], ["reconcile-001"])
        for row, call in zip(calls, self.ask.call_args_list):
            self.assertEqual(row["total_tokens"], 25)
            self.assertEqual(row["request_bytes"], len(call.args[0].encode()))
            self.assertGreater(row["answer_bytes"], 0)
        self.assertNotIn("Grey Fox", json.dumps(rows))

    def test_rejected_response_archived_explicit_retry_and_stale_scope(self):
        self.init()
        self.ask.side_effect = [("malformed", USAGE), (FIRST, USAGE)]
        self.assertIn("resume --retry", self.cli(command="run", expected=1))
        self.cli(expected=1)
        self.assertEqual(self.ask.call_count, 1)
        self.assertIn("original provider", self.cli(provider="codex", expected=1))
        self.assertIn("changed", self.cli("--budget-bytes=1234", expected=1))
        self.assertIn("Paused", self.cli("--retry"))
        self.assertEqual(self.ask.call_count, 2)
        rejected = list((self.work / "rejected").glob("*/reply.json"))
        self.assertEqual(batch.load(rejected[0])["text"], "malformed")
        batch.dart(self.root, "add-volume", epub="test/fixtures/story_update/nav_order.epub")
        self.assertIn("changed", self.cli(expected=1))
        self.other.assert_not_called()

    def test_uncertain_outcome_and_series_lock(self):
        self.init()
        self.ask.side_effect = RuntimeError("timeout")
        with batch.lock(self.root):
            self.assertIn("Another batch", self.cli(command="run", expected=1))
        self.ask.assert_not_called()
        self.assertIn("timeout", self.cli(command="run", expected=1))
        self.assertIn("--retry", self.cli(expected=1))
        self.assertEqual(self.ask.call_count, 1)

    def test_codex_validation_failure_and_reuse(self):
        self.init()
        self.other.return_value.ask.return_value = ("{}", USAGE)
        self.assertIn("--retry", self.cli("--model=test", provider="codex", command="run", expected=1))
        self.other.assert_called_once_with("codex", "test", "medium", subscription_checked=True)
        self.cli(provider="codex", expected=1)
        self.other.return_value.ask.assert_called_once()
        self.ask.assert_not_called()

    def test_interrupted_before_first_checkpoint_and_after_apply(self):
        self.init()
        self.ask.side_effect = [(FIRST, USAGE), (BRIEFING, USAGE)]
        with patch.object(batch.Batch, "checkpoint", side_effect=KeyboardInterrupt):
            self.cli(command="run", expected=130)
        self.ask.assert_not_called()
        invoke = batch.dart

        def crash_after_commit(root, command, **kwargs):
            result = invoke(root, command, **kwargs)
            if command == "apply-chapter":
                raise KeyboardInterrupt
            return result

        with patch.object(batch, "dart", side_effect=crash_after_commit):
            self.cli(expected=130)
        stats = self.work / "bundles/v1.section-002/topical.json"
        original = stats.read_bytes()
        stats.write_text("{}")
        self.assertIn("Stale batch", self.cli(expected=1))
        stats.write_bytes(original)
        self.assertIn("Complete", self.cli())
        self.assertEqual(self.ask.call_count, 2)
        self.assertIn("recovered_commit", (self.work / "journal.jsonl").read_text())

    def test_provider_pins_and_explicit_confirmation(self):
        with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
            batch.main(["run", str(self.work), "--root", str(self.root), "--provider=claude", "--max-calls=1"])
        args = batch.parse_args(["run", str(self.work), "--root", str(self.root), "--provider=agy",
                                 "--model=sample-high", "--subscription-checked", "--max-calls=1"])
        status = dict(base_sha256="start", volumes=[dict(volume_id="v1", epub_sha256="x", targets=[], inputs={})])
        batch.client(args, batch.settings(args, status, {}))
        self.other.assert_called_once_with("antigravity", "sample", "high", subscription_checked=True)
        self.preflight.assert_not_called()


if __name__ == "__main__":
    unittest.main()
