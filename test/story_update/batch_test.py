"""Exercise the real coordinator, prompt renderer and checks without model calls."""

import hashlib
import fcntl
import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "skills/loremark-batch/scripts"))

import batch  # noqa: E402
import claude_batch  # noqa: E402
from bundle_helper_test import make_chapter_request, make_selection_request  # noqa: E402

SECTION = "section-003"
SELECTION = json.dumps(dict(selection_id="abc123def456789012345678", core_entity_ids=["c001"],
                            key_attribute_ids=[], key_relationship_ids=[], key_event_ids=[],
                            key_uncertainty_ids=[]))
RECORDS = {name: [] for name in batch.bundle_helper.COLLECTIONS}
RECORDS["names"] = [dict(local_id="new_record_001", payload=dict(entity_id="c001", text="小林"),
                         evidence=[dict(section_id=SECTION, paragraph_id="p0002", quote="小林")])]
DELTA = json.dumps(dict(new_entities=[], new_records=RECORDS, transitions=[]), ensure_ascii=False)
USAGE = {"usage": {"input_tokens": 456, "output_tokens": 123}}
REPLY = (DELTA, USAGE)


class BatchTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.work = Path(temp.name).resolve() / "new work"
        self.status = {SECTION: "pending"}
        self.actions = []
        self.failure = None
        self.source = self.work.parent / "history"
        self.source_model = self.source / "store" / "story_model.json"
        self.source_model.parent.mkdir(parents=True)
        self.source_model.write_bytes(b'{"revision": 3}\n')
        self.trial = ["--epub=book.epub", f"--source={self.source}", f"--section={SECTION}"]
        self.preflight = self.mock(batch.claude_print, "preflight")
        self.ask = self.mock(batch.claude_print, "ask", return_value=REPLY)
        self.mock(batch.coordinator, "offline", side_effect=self.offline)
        self.experiment = self.mock(batch, "experiment", side_effect=self.simulate_trial)

    def mock(self, target, name, **kwargs):
        mock = patch.object(target, name, **kwargs)
        self.addCleanup(mock.stop)
        return mock.start()

    def simulate_trial(self, command, options):
        self.assertEqual(options["output"], str(self.work))
        return self.offline(command, **options, bundle=self.work / "bundles" / SECTION)

    def offline(self, command, **options):
        result = dict(ok=True, warnings=[], issues=[])
        count = list(self.status.values()).count("processed")
        if command == "status":
            rows = [dict(section_id=k, main_text=True, status=v) for k, v in self.status.items()]
            return dict(**result, sections=rows, processed_count=count, revision=count,
                        epub_sha256="book", series=False)
        self.actions.append((command, options))
        if self.failure == command:
            self.failure = None
            result.update(ok=False, error="unexpected failure")
            return result
        bundle = Path(options["bundle"])
        if command == "apply":
            self.assertTrue((bundle / "answer.json").exists())
            self.assertEqual(self.status[options["section"]], "pending")
            if self.failure == "validation":
                self.failure = None
                return dict(ok=False, error="FormatException: validation_failed 1 error.",
                            warnings=[], status="validation_failed",
                            issues=[dict(severity="error", code="quote_not_found", message="private quote")])
            self.status[options["section"]] = "processed"
            result.update(status="committed", revision=count + 1)
        else:
            request = make_selection_request() if command == "select" else make_chapter_request()
            bundle.mkdir(exist_ok=True, parents=True)
            (bundle / "request.txt").write_text(request, encoding="utf-8")
            manifest = dict(request_sha256=hashlib.sha256(request.encode()).hexdigest(),
                            epub_sha256="book")
            if "source" in options:
                source = self.source_model.read_bytes()
                manifest["experiment_source_sha256"] = hashlib.sha256(source).hexdigest()
                manifest["base_sha256"] = None
                if count:
                    base = self.work / "store" / "story_model.json"
                    base.parent.mkdir()
                    base.write_bytes(b'{"revision": 1}\n')
                    manifest["base_sha256"] = hashlib.sha256(base.read_bytes()).hexdigest()
            (bundle / "manifest.json").write_text(json.dumps(manifest))
            if "selection" in options:
                result.update(selected_count=7, candidate_count=8)
        return result

    def cli(self, command, *extra, expected=0):
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(out):
            args = [command, str(self.work), "--subscription-checked", *extra]
            if not any(arg == "--provider" or arg.startswith("--provider=") for arg in extra):
                args.append("--provider=claude")
            if command == "run":
                args += ["--epub", "book.epub"]
            if command == "trial":
                args += self.trial
            code = batch.main(args)
        self.assertEqual(code, expected, out.getvalue())
        self.assertNotIn("小林", out.getvalue())
        self.assertNotIn("private quote", out.getvalue())
        return out.getvalue()

    def test_requires_explicit_confirmation_and_preflight_before_writing(self):
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            batch.main(["run", str(self.work), "--epub=book.epub", "--provider=claude"])
        self.preflight.assert_not_called()
        self.preflight.side_effect = RuntimeError("not logged in")
        self.cli("run", expected=1)
        self.preflight.assert_called_once_with(subscription_checked=True)
        self.assertFalse(self.work.exists())
        self.ask.assert_not_called()

    def test_new_entry_requires_explicit_provider_for_each_command(self):
        for command, flags in (("run", ["--epub=book.epub"]), ("resume", []), ("trial", self.trial)):
            with self.subTest(command=command), redirect_stderr(io.StringIO()) as err:
                with self.assertRaises(SystemExit):
                    batch.main([command, str(self.work), "--subscription-checked", *flags])
                self.assertIn("--provider", err.getvalue())
        self.preflight.assert_not_called()
        self.assertFalse(self.work.exists())

    def test_desktop_progress_cannot_be_resumed_as_a_batch(self):
        self.work.mkdir()
        progress = self.work / "progress.json"
        progress.write_text('{"epub":"book.epub"}')
        client = self.mock(batch.subscription_cli, "SubscriptionCLI")
        for provider in ("claude", "codex", "antigravity"):
            self.assertIn("loremark-analyze", self.cli("resume", "--provider", provider, expected=1))
        with redirect_stderr(io.StringIO()):
            self.assertEqual(claude_batch.main(["resume", str(self.work), "--subscription-checked"]), 1)
        self.preflight.assert_not_called()
        client.assert_not_called()
        self.assertEqual(list(self.work.iterdir()), [progress])
        self.assertEqual(progress.read_text(), '{"epub":"book.epub"}')

    def test_preparation_failure_distinguishes_missing_and_saved_progress(self):
        out = self.cli("run", "--through=section-999", expected=1)
        self.assertIn("new work directory", out)
        self.assertFalse((self.work / "progress.json").exists())
        self.work = self.work.parent / "retry"
        self.failure = "export"
        self.assertIn("resume", self.cli("run", expected=1))
        self.assertTrue((self.work / "progress.json").exists())
        self.ask.assert_not_called()
        self.cli("resume")
        self.ask.assert_called_once()

    def test_interruption_before_initial_checkpoint_cannot_resume(self):
        with patch.object(batch.coordinator, "offline", side_effect=KeyboardInterrupt):
            self.assertIn("new work directory", self.cli("run", expected=130))
        self.ask.assert_not_called()

    def test_serial_selection_scope_and_actual_usage(self):
        self.status["section-004"] = "pending"
        self.ask.side_effect = [(SELECTION, USAGE), REPLY]
        out = self.cli("run", "--previous", "old/store", "--previous-epub=old.epub",
                       "--through", SECTION, "--attributes=all", "--timeout=50")
        self.assertIn("tokens in 456 out 123", out)
        self.assertEqual([command for command, _ in self.actions], ["select", "export", "apply"])
        self.assertNotIn("attributes", self.actions[0][1])
        self.assertEqual(self.actions[2][1]["attributes"], "all")
        self.assertEqual(self.status["section-004"], "pending")
        select, chapter = self.ask.call_args_list
        self.assertIn("ACTIVE_HISTORY", select.args[0])
        self.assertIn("NEW_SECTION", chapter.args[0])
        self.assertEqual(chapter.kwargs, dict(timeout=50, model="claude-opus-5-6", effort="high"))
        log = [json.loads(r) for r in (self.work / "claude.jsonl").read_text().splitlines()]
        response = [row for row in log if row["event"] == "response"][-1]
        self.assertEqual(response["metadata"], REPLY[1])
        self.assertGreaterEqual(response["elapsed_s"], 0)
        self.cli("resume")
        self.assertEqual(self.ask.call_count, 2)

    def test_trial_resume_after_limit_and_already_committed(self):
        self.ask.side_effect = [RuntimeError("quota"), REPLY]
        self.cli("trial", "--repairs=2", "--attributes=all", expected=1)
        self.assertEqual(self.ask.call_count, 1)
        self.cli("trial", expected=1)
        self.cli("resume")
        self.source_model.write_bytes(b'{"revision": 4}\n')
        self.cli("resume")
        exported, applied = self.experiment.call_args_list
        self.assertEqual(exported.args[1], applied.args[1])
        self.assertEqual(applied.args[1]["attributes"], "all")
        self.assertEqual(self.ask.call_count, 2)

    def test_pending_trial_rejects_changed_source_or_prefix_before_spending(self):
        self.status = {"section-002": "processed", SECTION: "pending"}
        self.ask.side_effect = [RuntimeError("quota"), REPLY]
        self.cli("trial", expected=1)
        for model in (self.source_model, self.work / "store" / "story_model.json"):
            with self.subTest(model=model):
                original = model.read_bytes()
                model.write_bytes(original + b"\n")
                self.assertIn("changed", self.cli("resume", expected=1))
                self.ask.assert_called_once()
                model.write_bytes(original)
        self.cli("resume")
        self.assertEqual(self.ask.call_count, 2)

    def test_trial_export_failure_before_any_model_call_is_retryable(self):
        self.failure = "export"
        self.cli("trial", expected=1)
        self.assertFalse(self.work.exists())
        self.ask.assert_not_called()
        self.cli("trial")
        self.ask.assert_called_once()

    def test_warning_preserves_reply_and_stops_before_apply_or_next_request(self):
        self.ask.side_effect = batch.claude_print.UsageWarning(DELTA, USAGE)
        self.cli("run", "--repairs=1", expected=1)
        self.assertEqual(self.status[SECTION], "pending")
        self.assertEqual(next(self.work.rglob("claude-draft-*.txt")).read_text(), DELTA)
        self.assertFalse(list(self.work.rglob("answer.json")))
        self.cli("resume")
        self.assertEqual(self.ask.call_count, 1)
        self.assertEqual(self.status[SECTION], "processed")

    def test_concurrent_resume_never_dispatches(self):
        self.ask.side_effect = [RuntimeError("timeout"), REPLY]
        self.cli("run", expected=1)
        with (self.work / "claude.jsonl").open("a") as journal:
            fcntl.flock(journal, fcntl.LOCK_EX)
            self.assertIn("Another batch", self.cli("resume", expected=1))
            self.assertEqual(self.ask.call_count, 1)
        self.cli("resume")
        self.assertEqual(self.ask.call_count, 2)

    def test_run_accepts_flags_before_work_and_preserves_full_mode(self):
        args = batch.parse_args(["run", "--epub", "book.epub", str(self.work), "--previous=first",
                                 "--previous-epub=first.epub", "--full", "--subscription-checked",
                                 "--provider=claude"])
        self.assertEqual(args.work, self.work)
        self.assertTrue(args.start.full)
        self.assertEqual(args.start.epub, Path("book.epub"))

    def test_repair_budget_for_helper_and_dart(self):
        self.ask.side_effect = [("{}", USAGE), REPLY, (DELTA + "\n", USAGE)]
        self.failure = "validation"
        self.cli("run", "--repairs=2")
        self.assertIn("missing_field", self.ask.call_args_list[1].args[0])
        self.assertIn("quote_not_found", self.ask.call_args_list[2].args[0])
        drafts = sorted(self.work.rglob("claude-draft-*.txt"))
        self.assertEqual([p.read_text() for p in drafts], ["{}", DELTA])
        self.assertEqual(next(self.work.rglob("answer.json")).read_text(), DELTA + "\n")

    def test_repair_limit_stops_before_apply(self):
        self.ask.return_value = ("{}", USAGE)
        self.cli("trial", "--repairs=1", expected=1)
        self.cli("resume", expected=1)
        self.assertEqual(self.ask.call_count, 2)
        self.assertEqual(self.experiment.call_count, 1)
        self.assertFalse(list(self.work.rglob("answer.json")))

    def test_reject_malformed_or_ambiguous_json_without_retry(self):
        for text in ["[]", "null", "{}{}", "~~~{}~~~", '{"a":0,"a":1}', '{"a":NaN}', '{"a":']:
            with self.assertRaises(ValueError):
                batch.single_object(text)
        self.ask.return_value = ('{"partial":', USAGE)
        self.cli("run", "--repairs=2", expected=1)
        self.cli("resume", expected=1)
        self.assertEqual(next(self.work.rglob("claude-draft-*.txt")).read_text(), '{"partial":')
        self.assertEqual(self.ask.call_count, 1)
        self.assertFalse(list(self.work.rglob("answer.json")))

    def test_pause_limit_counts_selection_and_repairs(self):
        self.ask.side_effect = [(SELECTION, USAGE), ("{}", USAGE), REPLY]
        out = self.cli("run", "--previous=old/store", "--previous-epub=old.epub", "--max-calls=1")
        self.assertIn("Paused", out)
        self.assertEqual(self.ask.call_count, 1)
        self.assertIn("Paused", self.cli("resume", "--max-calls=1", "--repairs=1"))
        self.assertEqual(self.ask.call_count, 2)
        self.assertIn("Complete", self.cli("resume", "--max-calls=1", "--repairs=1"))
        self.assertEqual(self.ask.call_count, 3)

    def test_reuse_answer_after_program_error_without_overwriting(self):
        self.failure = "apply"
        self.cli("run", "--repairs=2", expected=1)
        answer = next(self.work.rglob("answer.json"))
        inode = answer.stat().st_ino
        self.cli("run", expected=1)
        self.cli("resume")
        self.assertEqual(self.ask.call_count, 1)
        self.assertEqual(answer.stat().st_ino, inode)

    def test_stop_after_commit_if_next_export_fails(self):
        self.status["section-004"] = "pending"

        def first(*args, **kwargs):
            self.failure = "export"
            return REPLY

        self.ask.side_effect = first
        self.assertIn(f"Committed {SECTION}", self.cli("run", "--repairs=2", expected=1))
        self.assertEqual(self.ask.call_count, 1)
        self.cli("resume")
        self.assertEqual([o["section"] for k, o in self.actions if k == "apply"],
                         [SECTION, "section-004"])

    def test_interrupt_then_tampered_bundle_stops_before_dispatch(self):
        self.ask.side_effect = KeyboardInterrupt()
        self.cli("run", expected=130)
        request = next(self.work.rglob("request.txt"))
        request.write_text(make_chapter_request() + "\n")
        self.cli("resume", expected=1)
        self.assertEqual(self.ask.call_count, 1)

    def test_codex_selection_pause_lock_resume_and_pinned_model(self):
        create = self.mock(batch.subscription_cli, "SubscriptionCLI")
        stats = {"usage": dict(input_tokens=456, cached_input_tokens=300, output_tokens=123,
                               reasoning_output_tokens=80, total_tokens=579)}
        send = create.return_value.ask
        send.side_effect = [(SELECTION, stats), (DELTA, stats)]
        out = self.cli("run", "--provider=codex", "--model=gpt-6.2-sol", "--effort=high",
                       "--previous=old/store", "--previous-epub=old.epub", "--max-calls=1")
        self.assertIn("Paused", out)
        self.assertIn("total 579", out)
        self.assertEqual(send.call_count, 1)
        self.assertIn("ACTIVE_HISTORY", send.call_args.args[0])
        pin = dict(provider="codex", model="gpt-6.2-sol", effort="high")
        self.assertEqual(json.loads((self.work / "batch.json").read_text()), pin)
        for flags in ([], ["--provider=agy"], ["--provider=codex", "--model=other"],
                      ["--provider=codex", "--effort=low"]):
            self.cli("resume", *flags, expected=1)
        self.assertEqual(create.call_count, 1)
        journal = self.work / "codex.jsonl"
        with journal.open("a") as file:
            fcntl.flock(file, fcntl.LOCK_EX)
            self.assertIn("Another batch", self.cli("resume", "--provider=codex", expected=1))
        self.assertEqual(send.call_count, 1)
        self.assertIn("Complete", self.cli("resume", "--provider=codex"))
        create.assert_called_with(**pin, subscription_checked=True)
        self.assertIn("NEW_SECTION", send.call_args.args[0])
        self.assertTrue(all(json.loads(row)["provider"] == "codex"
                            for row in journal.read_text().splitlines()))
        self.assertFalse((self.work / "claude.jsonl").exists())
        (self.work / "batch.json").unlink()
        self.assertIn("Missing batch.json", self.cli("resume", expected=1))
        self.preflight.assert_not_called()
        self.ask.assert_not_called()

    def test_antigravity_trial_warning_and_repair_resume(self):
        create = self.mock(batch.subscription_cli, "SubscriptionCLI")
        usage = {"usage": dict(input_tokens=456, cache_read_tokens=400, output_tokens=123,
                               thinking_tokens=12, total_tokens=579)}
        send = create.return_value.ask
        send.side_effect = [batch.subscription_cli.UsageWarning("{}", usage), (DELTA, usage)]
        out = self.cli("trial", "--provider=agy", "--model=gemini-4-neon-low", expected=1)
        self.assertIn("total 579", out)
        create.assert_called_once_with(provider="antigravity", model="gemini-4-neon",
                                       effort="low", subscription_checked=True)
        self.assertEqual(next(self.work.rglob("antigravity-draft-*.txt")).read_text(), "{}")
        self.assertFalse(list(self.work.rglob("answer.json")))
        self.assertIn("Complete", self.cli("resume", "--provider=antigravity", "--repairs=1",
                                            "--max-calls=1"))
        self.assertEqual(send.call_count, 2)
        self.assertIn("missing_field", send.call_args.args[0])
        self.assertEqual(self.status[SECTION], "processed")
        self.assertEqual(self.experiment.call_count, 2)
        self.ask.assert_not_called()

    def test_model_required_before_creation_and_old_claude_work_resumes(self):
        for provider in ("codex", "antigravity"):
            self.assertIn("--model", self.cli("run", f"--provider={provider}", expected=1))
        self.assertFalse(self.work.exists())
        self.ask.side_effect = [RuntimeError("timeout"), REPLY]
        with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            self.assertEqual(claude_batch.main(["run", str(self.work), "--epub=book.epub",
                                               "--subscription-checked"]), 1)
        self.preflight.assert_called_once_with(subscription_checked=True)
        (self.work / "batch.json").unlink()
        self.cli("resume", "--provider=codex", "--model=gpt-6.2-sol", expected=1)
        self.assertIn("Complete", self.cli("resume"))
        self.assertEqual(self.ask.call_count, 2)


if __name__ == "__main__":
    unittest.main()
