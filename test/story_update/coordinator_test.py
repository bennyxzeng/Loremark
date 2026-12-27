"""Simulate the offline CLI and helper at the subprocess boundary."""

import io
import json
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

SCRIPT_DIR = Path(__file__).resolve().parents[2] / "skills/loremark-analyze/scripts"
sys.path.insert(0, str(SCRIPT_DIR))

import coordinator  # noqa: E402


class CoordinatorTest(unittest.TestCase):
    previous = ["--previous=one/store", "--previous-epub=one.epub"]

    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="test volume ")
        self.addCleanup(work.cleanup)
        self.work = Path(work.name).resolve()
        self.sha = "book hash"
        self.status = dict.fromkeys("abcd", "pending")
        self.actions = []
        self.fail = None
        self.conflict = dict(severity="warning", code="name_conflict",
                             record_id="c123", path="new_entities[1]", message="two names")
        mock = patch.object(coordinator.subprocess, "run", self.simulate)
        mock.start()
        self.addCleanup(mock.stop)

    def simulate(self, cmd, **kwargs):
        if cmd[0] == sys.executable:
            self.assertEqual(cmd[2], "plan")
            self.assertTrue(Path(cmd[3]).is_file())
            self.compact = "--compact" in cmd
            data = {"pages": 3, "page_ranges": ["not for dispatch"]}
        else:
            self.assertEqual(cmd[:3], ["dart", "run", "tool/story_update/offline.dart"])
            command = cmd[3]
            options = dict(s[2:].split("=", 1) for s in cmd[5:])
            data = dict(ok=True, command=command, issues=[], warnings=[])
            revision = list(self.status.values()).count("processed")
            if command == "status":
                rows = [dict(section_id=k, status=v, main_text=k != "b")
                        for k, v in self.status.items()]
                data.update(sections=rows, epub_sha256=self.sha, processed_count=revision,
                            series=False, revision=revision)
            else:
                self.actions.append((command, options))
                bundle = Path(options["bundle"])
                data["warnings"] = ["missing earlier chapter"]
                if self.fail == command:
                    data.update(ok=False, error="invalid", issues=[{"severity": "error"}])
                elif command == "apply":
                    self.assertEqual(self.status[options["section"]], "pending")
                    self.status[options["section"]] = "processed"
                    data.update(status="committed", revision=revision + 1,
                                issues=[self.conflict.copy(), dict(severity="warning",
                                        code="quote_repaired", path="e", message="private")])
                else:
                    bundle.mkdir(exist_ok=True)
                    (bundle / "request.txt").write_text("synthetic")
                    if "selection" in options:
                        data.update(selected_count=7, candidate_count=8)
        return subprocess.CompletedProcess(cmd, int(data.get("ok") is False), json.dumps(data), "")

    def cli(self, action, *args, ok=True):
        out = io.StringIO()
        with redirect_stdout(out):
            code = coordinator.main([action, str(self.work), *args])
        data = json.loads(out.getvalue())
        self.assertEqual(code, 0 if ok else 1, data)
        self.assertEqual(data["ok"], ok)
        self.assertNotIn("page_ranges", out.getvalue())
        return data

    def start(self, *args, **kwargs):
        return self.cli("start", "--epub=book.epub", *args, **kwargs)

    def answer(self, result):
        task = result["task"]
        self.assertEqual(task["pages"], 3)
        self.assertEqual(task["compact"], self.compact)
        Path(task["answer"]).write_text("{}")

    def test_serial_scope_and_repeated_warnings(self):
        first = self.start("--through=c", "--original")
        self.assertFalse(self.compact)
        self.assertEqual(first["total"], 2)
        self.assertEqual(first["warnings"], ["missing earlier chapter"])
        self.answer(first)
        second = self.cli("step")
        self.assertEqual(second["task"]["section"], "c")
        self.assertNotIn("warnings", second)
        self.assertEqual(len(second["issues"]), 2)
        self.conflict["path"] = "entities[1]"
        self.answer(second)
        end = self.cli("step")
        self.assertTrue(end["complete"])
        self.assertEqual([i["code"] for i in end["issues"]], ["quote_repaired"])
        self.assertNotIn("private", str(end))
        self.assertTrue(self.cli("resume")["complete"])
        self.assertEqual([k for k, v in self.actions], ["export", "apply", "export", "apply"])
        log = [json.loads(row) for row in (self.work / "run.jsonl").read_text().splitlines()]
        self.assertEqual(log[-1]["result"]["issues"][0], self.conflict)
        self.assertIn("[x] c", (self.work / "CHECKPOINT.md").read_text())

    def test_selection_repair_and_matching_opening_options(self):
        selection = self.start(*self.previous, "--attributes=all")
        self.assertTrue(self.compact)
        self.assertEqual(selection["task"]["kind"], "select")
        self.assertNotIn("attributes", self.actions[0][1])
        self.assertEqual(Path(selection["task"]["answer"]).parent, self.work / "selection")
        self.answer(selection)
        self.fail = "export"
        self.assertEqual(self.cli("step", ok=False)["pending"]["kind"], "select")
        self.fail = None
        opening = self.cli("step")
        self.assertEqual(opening["selected_count"], 7)
        self.answer(opening)
        self.cli("step")
        for command, opts in self.actions[1:-1]:
            self.assertEqual(opts["attributes"], "all")
            self.assertIn("previous-epub", opts)
            self.assertEqual(opts["selection"], str(self.work / "selection"))
        self.assertFalse({"selection", "attributes", "previous"} & self.actions[-1][1].keys())

    def test_default_selection_reselect_and_fresh(self):
        selection = self.start(*self.previous)
        retry = self.cli("resume", "--reselect")
        self.assertNotEqual(retry["task"]["answer"], selection["task"]["answer"])
        self.answer(retry)
        opening = self.cli("step")
        fresh = self.cli("resume", "--fresh")
        self.assertNotEqual(fresh["task"]["request"], opening["task"]["request"])
        self.assertNotIn("attributes", self.actions[-1][1])
        self.assertEqual(self.actions[-1][1]["selection"], str(Path(retry["task"]["answer"]).parent))

    def test_full_carryover_and_exact_scope(self):
        task = self.start(*self.previous, "--full", "--sections=d,a,b,c", "--from=b", "--skip=c")
        self.assertEqual(task["task"]["section"], "b")
        self.assertEqual(task["total"], 2)
        self.assertIn("previous", self.actions[0][1])
        self.assertNotIn("selection", self.actions[0][1])
        self.answer(task)
        self.assertEqual(self.cli("step")["task"]["section"], "d")
        self.assertNotIn("previous", self.actions[-1][1])

    def test_failed_apply_reuses_bundle_then_export_failure_resumes_without_reapply(self):
        task = self.start()
        self.answer(task)
        self.fail = "apply"
        failed = self.cli("step", ok=False)
        self.assertEqual(failed["stage"], "apply")
        self.assertEqual(failed["issues"], [{"severity": "error"}])
        self.assertEqual(self.cli("resume")["task"], task["task"])
        self.fail = "export"
        failed = self.cli("step", ok=False)
        self.assertEqual(failed["committed"], "a")
        self.assertEqual(failed["section"], "c")
        self.assertIn("[x] a", (self.work / "CHECKPOINT.md").read_text())
        self.fail = None
        self.assertEqual(self.cli("resume")["task"]["section"], "c")
        self.assertEqual([k for k, v in self.actions], ["export", "apply", "apply", "export", "export"])

    def test_status_overrides_interrupted_checkpoint(self):
        self.answer(self.start())
        self.status["a"] = "processed"
        self.assertEqual(self.cli("step")["task"]["section"], "c")
        self.assertEqual([k for k, v in self.actions], ["export", "export"])
        self.sha = "other hash"
        self.assertIn("EPUB changed", self.cli("resume", ok=False)["error"])

    def test_no_advance_past_blocked_or_skipped(self):
        self.start("--skip=typo", ok=False)
        self.status["c"] = "blocked"
        self.answer(self.start())
        self.assertEqual(self.cli("step", ok=False)["committed"], "a")
        self.status["c"] = "skipped"
        self.assertIn("skipped", self.cli("resume", ok=False)["error"])
        self.assertEqual([k for k, v in self.actions], ["export", "apply"])

    def test_preserves_existing_checkpoint(self):
        file = self.work / "CHECKPOINT.md"
        file.write_text("earlier run")
        self.start(ok=False)
        self.assertEqual(file.read_text(), "earlier run")
        self.assertEqual(self.actions, [])

    def test_desktop_entry_does_not_take_over_batch_directories(self):
        pending = self.start()
        self.answer(pending)
        progress = self.work / "progress.json"
        before = progress.read_bytes()
        for name in ("batch.json", "trial.json", "claude.jsonl", "codex.jsonl", "antigravity.jsonl"):
            with self.subTest(marker=name):
                marker = self.work / name
                marker.touch()
                for command, flags in (("start", ["--epub=book.epub"]), ("resume", ["--fresh"]),
                                       ("step", [])):
                    result = self.cli(command, *flags, ok=False)
                    self.assertIn("loremark-batch", result["error"])
                self.assertEqual(progress.read_bytes(), before)
                self.assertEqual(self.status["a"], "pending")
                marker.unlink()

    def test_existing_store_with_gaps_needs_a_valid_scope(self):
        self.status.update(a="skipped", b="processed")
        self.start("--sections=", ok=False)
        self.start(ok=False)
        self.assertFalse((self.work / "progress.json").exists())
        self.assertEqual(self.start("--from=c")["task"]["section"], "c")


if __name__ == "__main__":
    unittest.main()
