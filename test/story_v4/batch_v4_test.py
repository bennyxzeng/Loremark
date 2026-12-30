"""Real V4 Dart CLI, synthetic chapters and mocked single-turn clients."""

import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "skills/loremark-batch/scripts"))
import batch_v4 as batch  # noqa: E402

FIRST, SECOND = "v1.section-001", "v1.section-002"
USAGE = {"usage": {"input_tokens": 9, "cache_read_input_tokens": 3, "output_tokens": 4}}
FIELDS = {table: fields.split() for table, fields in dict(
    eras="era_id label after before evidence",
    new_entities="local_id kind",
    names="local_id entity_id value reveal_paragraph_id assertion attributed_to_id evidence",
    aliases="local_id entity_id value assertion attributed_to_id evidence",
    disambiguators="local_id entity_id value assertion attributed_to_id evidence",
    identity_links="local_id source_id target_id reveal_paragraph_id assertion attributed_to_id evidence",
    scenes="local_id scene_order start_paragraph_id end_paragraph_id participant_ids location_id summary "
           "carryover_status hooks era_id temporal_context assertion attributed_to_id evidence",
    state_slots="local_id entity_id slot value related_entity_ids era_id temporal_context assertion "
                "attributed_to_id evidence",
    core_traits="local_id entity_id value era_id temporal_context assertion attributed_to_id evidence",
    relationships="local_id source_id target_id category label description related_entity_ids era_id "
                  "temporal_context assertion attributed_to_id evidence",
    transitions="local_id action target_record_id replacement_record_id description era_id assertion "
                "attributed_to_id evidence").items()}


def cite(pairs):
    return [dict(paragraph_id=p, quote=quote) for p, quote in pairs]


def named(table, cells):
    row = dict(zip(FIELDS[table], cells, strict=True))
    return dict(row, evidence=cite(row["evidence"])) if "evidence" in row else row


def delta(section, **rows):
    tables = {table: [named(table, row) for row in rows.get(table, [])] for table in FIELDS}
    return json.dumps(dict(tables, schema_version="4.0", section_id=section, era_id=None))


def review(*decisions):
    return json.dumps({"decisions": [dict(id=f"i{i}", action=action, text=text, evidence=cite(pairs))
                                     for i, (action, text, pairs) in enumerate(decisions, 1)]})


def scene(n, who, text, hooks, status="closed"):
    p = f"p{n:04}"
    return [f"s{n}", n, p, p, [who], None, text, status, hooks, None, "current", "explicit", None, [[p, text]]]


def initial(**rows):
    base = dict(eras=[["sea", "海上", [], [], [["p0001", "小兰"]]]], new_entities=[["lan", "character"]],
                names=[["name", "lan", "小兰", None, "explicit", None, [["p0001", "小兰"]]]],
                disambiguators=[["tag", "lan", "水手", "explicit", None, [["p0001", "水手"]]]])
    return delta(FIRST, **dict(base, **rows))


PLAIN = initial()
DISPUTE = initial(scenes=[scene(1, "lan", "小兰水手约好明天再见", [], "ongoing")],
                  state_slots=[["dead", "lan", "vital_status", "死亡", [], None, "current", "explicit",
                                None, [["p0002", "小兰去世"]]]])
REVIEW = review(("resolve", None, [["p0002", "小兰去世"]]))


class BatchV4Test(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.work = self.root / "work"
        self.archive = self.work / "archives" / (FIRST + ".json")
        self.bundle = self.work / "bundles" / FIRST
        self.inputs = []
        self.chapter(FIRST, ["小兰水手约好明天再见。", "小兰去世。"])
        for obj, name in [(batch.claude_print, "preflight"), (batch.claude_print, "ask"),
                          (batch.subscription_cli, "SubscriptionCLI")]:
            handle = patch.object(obj, name)
            self.addCleanup(handle.stop)
            setattr(self, name, handle.start())

    def chapter(self, section, paragraphs):
        path = self.root / section
        batch.save(path, {"schema_version": "4.0", "section_id": section,
                          "paragraphs": {f"p{i:04}": text for i, text in enumerate(paragraphs, 1)}})
        if path not in self.inputs:
            self.inputs.append(path)

    def cli(self, *extra, start=False, expected=0, limit=1, provider="claude", command="resume"):
        args = ["run" if start else command, str(self.work), "--provider", provider,
                "--api-billing-checked" if provider == "openai" else "--subscription-checked",
                "--max-calls", str(limit), *extra]
        if start:
            args.extend(f"--chapter={path}" for path in self.inputs)
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(out):
            code = batch.main(args)
        self.assertEqual(code, expected, out.getvalue())
        self.assertNotIn("小兰", out.getvalue())
        return out.getvalue()

    def mock_api(self, *answers):
        connection = patch("http.client.HTTPSConnection")
        self.addCleanup(connection.stop)
        self.https = connection.start()
        self.http = self.https.return_value
        replies = []
        for answer in answers:
            message = dict(type="message", role="assistant", status="completed",
                           content=[dict(type="output_text", text=answer)])
            data = dict(status="completed", output=[dict(type="reasoning"), message],
                        id="resp_1", model="gpt-test-snapshot",
                        usage=dict(input_tokens=70, output_tokens=30, total_tokens=100,
                                   input_tokens_details=dict(cached_tokens=25),
                                   output_tokens_details=dict(reasoning_tokens=10)))
            replies.append(Mock(status=200, **{"read.return_value": json.dumps(data).encode(),
                                                "getheader.return_value": "req_1"}))
        self.http.getresponse.side_effect = replies
        return replies

    @patch.dict(os.environ, OPENAI_API_KEY="")
    def test_openai_local_key_only(self):
        env = self.root / ".env"
        with patch.object(batch.openai_api, "ENV_FILE", env):
            self.mock_api(PLAIN)
            self.assertIn("OPENAI_API_KEY", self.cli("--model=gpt-test", start=True, provider="openai", expected=1))
            self.assertFalse((self.work / "calls" / FIRST / "draft/calling.json").exists())
            env.write_text("OTHER=$(exit 1)\nexport OPENAI_API_KEY = 'sk-private' # local\n")
            self.assertEqual(batch.openai_api.api_key(), "sk-private")
            with patch.dict(os.environ, OPENAI_API_KEY="sk-other"):
                self.assertEqual(batch.openai_api.api_key(), "sk-other")
            self.assertIn("Complete", self.cli(provider="openai"))
            self.assertFalse(os.environ["OPENAI_API_KEY"])
            env.write_text("OPENAI_API_KEY=sk-private\nOPENAI_API_KEY=sk-other")
            with self.assertRaisesRegex(ValueError, "Duplicate"):
                batch.openai_api.api_key()

    def test_openai_billing_is_distinct_from_subscription(self):
        for provider, flag in (("openai", "--subscription-checked"), ("codex", "--api-billing-checked")):
            with self.assertRaises(SystemExit), redirect_stderr(io.StringIO()):
                batch.parse_args(["resume", str(self.work), "--provider", provider, flag, "--max-calls=1"])
        self.assertIn("--model", self.cli(start=True, expected=1, provider="openai"))
        self.assertFalse(self.work.exists())

    @patch.dict(os.environ, OPENAI_API_KEY="sk-private")
    def test_openai_strict_schemas_limits_and_resume(self):
        self.mock_api(DISPUTE, REVIEW)
        self.assertIn("Paused", self.cli("--model=gpt-test", "--effort=high", "--draft-reserve=25000",
                                        start=True, provider="openai"))
        self.assertIn("Changed inputs", self.cli("--model=other", provider="openai", expected=1))
        self.assertIn("Complete", self.cli(provider="openai"))
        self.assertIn("Complete", self.cli(provider="openai"))
        self.assertEqual(self.http.request.call_count, 2)
        self.https.assert_called_with("api.openai.com", timeout=1800)
        for call, folder, reserve in zip(self.http.request.call_args_list, (self.bundle, self.bundle / "review"),
                                         (25000, 12000), strict=True):
            method, endpoint, body, headers = call.args
            self.assertEqual((method, endpoint), ("POST", "/v1/responses"))
            self.assertEqual(headers["Authorization"], "Bearer sk-private")
            data = json.loads(body)
            self.assertEqual(data["input"], (folder / "request.txt").read_text())
            self.assertEqual(data["model"], "gpt-test")
            self.assertEqual(data["reasoning"], {"effort": "high"})
            self.assertEqual(data["max_output_tokens"], reserve)
            self.assertFalse(data["store"])
            self.assertEqual(data["truncation"], "disabled")
            self.assertEqual(data["text"]["format"], dict(type="json_schema", name="LoremarkV4", strict=True,
                                                          schema=batch.load(folder / "schema.json")))
        rows = [json.loads(line) for line in (self.work / "journal.jsonl").read_text().splitlines()]
        self.assertEqual([r["total_tokens"] for r in rows if r["event"] == "response"], [100, 100])
        self.assertEqual(rows[-1]["tokens"], dict(uncached_input_tokens=90, cache_write_tokens=0,
                                                 cache_read_tokens=50, output_tokens=60, total_tokens=200))
        for path in self.work.rglob("*"):
            if path.is_file():
                self.assertNotIn(b"sk-private", path.read_bytes())
        self.SubscriptionCLI.assert_not_called()
        self.ask.assert_not_called()

    @patch.dict(os.environ, OPENAI_API_KEY="sk-private")
    def test_openai_truncation_and_error_privacy(self):
        reply, error, refusal = self.mock_api(PLAIN, "sk-private", PLAIN)
        data = json.loads(reply.read.return_value)
        data.update(status="incomplete", incomplete_details=dict(reason="max_output_tokens"))
        reply.read.return_value = json.dumps(data).encode()
        self.assertIn("max_tokens", self.cli("--model=gpt-test", provider="openai", start=True, expected=1))
        self.assertIn("max_tokens", self.cli(provider="openai", expected=1))
        self.http.request.assert_called_once()
        self.assertEqual((self.work / "calls" / FIRST / "draft/truncated.raw").read_text(), PLAIN)
        error.status = 401
        ask = batch.openai_api.OpenAI("gpt-test", None).ask
        with self.assertRaisesRegex(RuntimeError, "HTTP 401") as failure:
            ask("private", timeout=5, schema="{}", max_output_tokens=20)
        self.assertNotIn("sk-private", str(failure.exception))
        error.read.assert_not_called()
        data = json.loads(refusal.read.return_value)
        data["output"][1]["content"] = [{"type": "refusal", "refusal": "private"}]
        refusal.read.return_value = json.dumps(data).encode()
        with self.assertRaisesRegex(RuntimeError, "refused"):
            ask("private", timeout=5, schema="{}", max_output_tokens=20)

    @patch.dict(os.environ, OPENAI_API_KEY="sk-private")
    def test_openai_separate_briefing_recovery_and_report(self):
        handoff = json.dumps(dict(schema_version="4.0", section_id=FIRST, macro_situation=[],
                                  core_cast_anchors=[], active_commitments=[], key_experiences=[]))
        self.mock_api(DISPUTE, REVIEW, handoff)
        self.assertIn("Paused", self.cli("--model=gpt-test", "--briefing-reserve=15000",
                                        start=True, provider="openai"))
        self.assertIn("Complete all pinned", self.cli(command="briefing", provider="openai", expected=1))
        self.http.request.assert_called_once()
        self.assertIn("Complete", self.cli(provider="openai"))
        self.assertEqual(self.http.request.call_count, 2)
        self.assertIn("Changed inputs", self.cli("--model=other", command="briefing", provider="openai", expected=1))
        original = batch.dart

        def interrupted(*args, **kwargs):
            if kwargs.get("action") == "commit-briefing":
                raise RuntimeError("interrupted")
            return original(*args, **kwargs)

        with patch.object(batch, "dart", interrupted):
            self.assertIn("interrupted", self.cli(command="briefing", provider="openai", expected=1))
        body = json.loads(self.http.request.call_args.args[2])
        self.assertEqual(body["max_output_tokens"], 15000)
        self.assertNotIn("reasoning", body)
        self.assertEqual(body["text"]["format"]["schema"], batch.load(self.work / "briefing/schema.json"))
        self.assertIn("Complete", self.cli(command="briefing", provider="openai"))
        report = batch.load(self.work / "volume-report.json")
        self.assertTrue(report["ok"])
        self.assertEqual(report["total_tokens"], 300)
        self.assertEqual(report["calls"], dict(draft=1, review=1, briefing=1))
        self.assertEqual(report["replay"]["replayed_handoffs"], 1)
        self.assertIn("Complete", self.cli(command="briefing", provider="openai"))
        reply = self.work / "calls" / FIRST / "briefing/reply.json"
        batch.save(reply, dict(batch.load(reply), text="{}"))
        self.assertIn("volume-report", self.cli(command="briefing", provider="openai", expected=1))
        self.assertEqual(self.http.request.call_count, 3)

    @patch.dict(os.environ, OPENAI_API_KEY="sk-private")
    def test_openai_no_resend_after_connection_loss(self):
        self.mock_api()
        self.http.getresponse.side_effect = TimeoutError("sk-private")
        out = self.cli("--model=gpt-test", start=True, provider="openai", expected=1)
        self.assertNotIn("sk-private", out)
        self.assertIn("Unknown call outcome", self.cli(provider="openai", expected=1))
        self.http.request.assert_called_once()

    @patch.dict(os.environ, OPENAI_API_KEY="sk-private")
    def test_openai_invalid_usage_never_commits_or_resends(self):
        response, = self.mock_api(PLAIN)
        data = json.loads(response.read.return_value)
        del data["usage"]["input_tokens_details"]
        response.read.return_value = json.dumps(data).encode()
        self.assertIn("Missing OpenAI token counts", self.cli("--model=gpt-test", start=True,
                                                             provider="openai", expected=1))
        self.cli(provider="openai", expected=1)
        self.http.request.assert_called_once()
        self.assertFalse(self.archive.exists())

    def test_one_review_limit_and_resume(self):
        self.ask.side_effect = [(DISPUTE, USAGE), (REVIEW, USAGE)]
        self.assertIn("Paused", self.cli(start=True))
        self.assertFalse(self.archive.exists())
        self.assertIn("Complete", self.cli())
        self.assertIn("Complete", self.cli())
        self.assertEqual(self.ask.call_count, 2)
        self.assertIn("NEW_SECTION", self.ask.call_args_list[0].args[0])
        self.assertNotIn("NEW_SECTION", self.ask.call_args_list[1].args[0])
        for call, folder in zip(self.ask.call_args_list, (self.bundle, self.bundle / "review"), strict=True):
            self.assertEqual(call.kwargs["schema"], (folder / "schema.json").read_text())
        journal = (self.work / "journal.jsonl").read_text()
        self.assertNotIn("小兰", journal)
        rows = [json.loads(line) for line in journal.splitlines()]
        calls = [row for row in rows if row["event"] == "response"]
        self.assertEqual([r["stage"] for r in calls], ["draft", "review"])
        self.assertEqual([r["total_tokens"] for r in calls], [16, 16])
        self.assertEqual(sum(r["event"] == "committed" for r in rows), 1)
        self.assertEqual(len(batch.load(self.archive)["sections"]), 1)

    def test_v03_yellow_sends_intact_red_needs_section_approval(self):
        self.chapter(FIRST, ["小兰水手" + "x" * 110000 + "尾段"])
        self.chapter(SECOND, ["小兰" + "y" * 160000 + "末尾"])
        self.ask.side_effect = [(PLAIN, USAGE), (delta(SECOND, state_slots=[
            ["job", "c001", "role_or_title", "水手", [], None, "current", "explicit",
             None, [["p0001", "小兰"]]]]), USAGE)]
        output = self.cli("--window-tokens=200000", start=True, limit=4)
        self.assertIn("long_section_yellow", output)
        self.assertIn("long_section_red", output)
        self.assertIn("x" * 110000 + "尾段", self.ask.call_args.args[0])
        self.assertIn("Changed inputs", self.cli("--window-tokens=300000", expected=1))
        self.assertIn("Paused", self.cli("--accept-long-section=" + FIRST))
        self.ask.assert_called_once()
        self.assertIn("Complete", self.cli("--accept-long-section=" + SECOND))
        self.assertIn("y" * 160000 + "末尾", self.ask.call_args.args[0])

    def test_v01_cached_counts_and_reasoning_are_not_billed_twice(self):
        for provider, keys in (("codex", dict(cached_input_tokens=200, reasoning_output_tokens=40)),
                               ("antigravity", dict(cache_read_tokens=200, thinking_tokens=40))):
            usage = dict(input_tokens=350, cache_write_input_tokens=50, output_tokens=80, total_tokens=430, **keys)
            self.assertEqual(batch.token_counts(provider, usage), dict(uncached_input_tokens=100,
                             cache_write_tokens=50, cache_read_tokens=200, output_tokens=80, total_tokens=430))

    def test_v01_chapter_over_100k_after_review_does_not_stop_or_double_count(self):
        self.chapter(SECOND, ["小兰的名字还留在册子上。"])
        follow = delta(SECOND, scenes=[scene(1, "c001", "小兰的名字还留在册子上", [])])
        regular = dict(usage=dict(input_tokens=50000, cache_read_input_tokens=20000,
                                  cache_creation_input_tokens=5000, output_tokens=20000))
        self.ask.side_effect = [(DISPUTE, regular), (REVIEW, dict(usage=dict(input_tokens=12000, output_tokens=1000))),
                                (follow, regular)]
        output = self.cli(start=True, limit=3)
        self.assertIn("token_observation_exceeded", output)
        self.assertIn("Complete", output)
        self.cli()
        self.assertEqual(self.ask.call_count, 3)
        rows = [json.loads(line) for line in (self.work / "journal.jsonl").read_text().splitlines()]
        calls = [r for r in rows if r["event"] == "response"]
        self.assertEqual([c["total_tokens"] for c in calls], [95000, 13000, 95000])
        a, b = [r for r in rows if r["event"] == "committed"]
        self.assertEqual(a["tokens"], dict(uncached_input_tokens=62000, cache_read_tokens=20000,
                         cache_write_tokens=5000, output_tokens=21000, total_tokens=108000,
                         token_observation_exceeded=True, main_cause="high_output"))
        self.assertEqual(b["tokens"]["total_tokens"], 95000)
        self.assertNotIn("token_observation_exceeded", b["tokens"])
        archive = self.work / "archives" / (SECOND + ".json")
        memory, handoff, usage = (self.root / n for n in ("memory", "briefing", "counts"))
        batch.save(handoff, dict(schema_version="4.0", section_id=SECOND, macro_situation=[],
                                 core_cast_anchors=[], active_commitments=[]))
        batch.save(usage, batch.token_counts("claude", USAGE["usage"]))
        def local(action, *extra, success=True):
            command = ["dart", "tool/story_v4/series_bundle.dart", action, "--volume=v1", f"--archive={archive}",
                       *extra]
            run = subprocess.run(command, cwd=batch.REPO, capture_output=True)
            self.assertEqual(run.returncode, 0 if success else 1, run.stderr)
            return json.loads(run.stdout if success else run.stderr)
        out = f"--out={self.work / 'briefing'}"
        local("export-briefing", out)
        local("commit-briefing", out, f"--answer={handoff}", f"--usage={usage}", f"--save={memory}")
        args = ["volume-report", f"--memory={memory}", f"--work={self.work}"]
        summary = local(*args)
        self.assertEqual(summary["total_tokens"], 203016)
        self.assertEqual(summary["peak_chapter"]["section_id"], FIRST)
        self.assertEqual(summary["calls"], dict(draft=2, review=1, briefing=1))
        self.assertEqual(summary["review_categories"]["relatedOpen"]["change_rate"], 1)
        self.assertEqual(summary["warnings"][0]["main_cause"], "high_output")
        self.assertEqual(summary["replay"]["replayed_sections"], 2)
        receipt = self.work / "calls" / FIRST / "review/reply.json"
        batch.save(receipt, dict(batch.load(receipt), text="{}"))
        self.assertIn("Invalid review call", local(*args, success=False)["error"])
        self.assertEqual(self.ask.call_count, 3)

    def test_v03_review_only_pause_and_no_duplicate_draft(self):
        self.chapter(FIRST, ["小兰水手约好明天再见。" + "x" * 45000, "小兰去世。"])
        self.ask.side_effect = [(DISPUTE, USAGE), (REVIEW, USAGE)]
        self.assertIn("oversized_review", self.cli(start=True, limit=2))
        self.ask.assert_called_once()
        self.assertFalse(self.archive.exists())
        self.assertIn("Complete", self.cli("--accept-oversized-review=" + FIRST))
        self.assertIn("x" * 45000, self.ask.call_args.args[0])
        self.assertEqual(self.ask.call_count, 2)

    def test_v03_window_stops_before_any_call(self):
        self.chapter(FIRST, ["小兰水手" + "x" * 160000])
        output = self.cli("--window-tokens=100000", start=True, expected=1)
        for key in ("section_bytes", "background_bytes", "estimated_input_tokens", "safe_input_tokens"):
            self.assertIn(key, output)
        self.assertFalse(self.archive.exists())
        self.preflight.assert_not_called()
        self.ask.assert_not_called()

    def test_v03_window_profiles_match_provider_and_model_and_are_pinned(self):
        profile = self.root / "windows.json"
        batch.save(profile, {"claude": {"other": {"window-tokens": 200000},
                                       batch.claude_print.MODEL: {"window-tokens": 33000}}})
        output = self.cli(f"--window-profiles={profile}", start=True, expected=1)
        self.assertIn("window_tokens=33000", output)
        batch.save(profile, {"claude": {batch.claude_print.MODEL: {"window-tokens": 200000}}})
        self.assertIn("Changed inputs", self.cli(expected=1))
        self.ask.assert_not_called()

    def test_v03_provider_limit_is_fatal_even_with_complete_json(self):
        self.ask.return_value = PLAIN, dict(USAGE, stop_reason="max_tokens")
        self.assertIn("max_tokens", self.cli(start=True, expected=1))
        self.assertIn("max_tokens", self.cli(expected=1))
        self.assertEqual((self.work / "calls" / FIRST / "draft/truncated.raw").read_text(), PLAIN)
        self.ask.assert_called_once()
        self.assertFalse(self.archive.exists())

    def test_v03_partial_json_is_preserved_and_never_retried(self):
        self.ask.return_value = '{"partial":{}', USAGE
        self.assertIn("max_tokens", self.cli(start=True, expected=1))
        self.assertIn("max_tokens", batch.load(self.bundle / "stopped.json")["error"])
        self.cli(expected=1)
        self.ask.assert_called_once()
        self.assertFalse(self.archive.exists())

    def test_five_appointments_are_a_local_warning_without_an_extra_call(self):
        clubs = ["学生会", "茶道部", "合唱团", "航模组", "摄影社"]
        self.chapter(FIRST, ["小兰水手加入了" + "、".join(clubs)])
        draft = json.loads(PLAIN)
        for i, club in enumerate(clubs):
            ref, quote = f"club{i}", [["p0001", club]]
            draft["new_entities"].append(named("new_entities", [ref, "organization"]))
            draft["names"].append(named("names", [f"name{i}", ref, club, None, "explicit", None, quote]))
            draft["disambiguators"].append(named("disambiguators", [f"tag{i}", ref, club, "explicit", None, quote]))
            draft["relationships"].append(named("relationships", [
                f"job{i}", "lan", ref, "hierarchy", "成员", "加入组织", [], None, "current", "explicit", None, quote]))
        self.ask.return_value = json.dumps(draft), USAGE
        self.assertIn("Complete", self.cli("--pause-on-large-gap", start=True))
        self.ask.assert_called_once()
        plan = batch.load(self.bundle / "audit_plan.json")
        self.assertEqual(plan["path"], "A")
        self.assertEqual(plan["warnings"], [{"kind": "hierarchy_over_four", "entity_id": "c001",
                                             "count": 5, "paragraph_id": "p0001"}])
        self.assertNotIn("hierarchy_over_four", self.archive.read_text())

    def test_spoiler_shares_one_packet_and_rejected_rewrite_stops_without_retry(self):
        body = ["路过。"] * 420
        body[377], body[378] = "小兰制止驾驶员争辩。", "驾驶员叫马塞尔。"
        body[412], body[419] = "小兰约定回港。", "小兰去世。"
        self.chapter(FIRST, body)
        draft = initial(
            eras=[["sea", "海上", [], [], [["p0378", "小兰"]]]],
            names=[["name", "lan", "小兰", None, "explicit", None, [["p0378", "小兰"]]]],
            aliases=[["driver", "lan", "马塞尔", "explicit", None, [["p0379", "马塞尔"]]]],
            disambiguators=[["tag", "lan", "制止马塞尔", "explicit", None, [["p0378", "制止驾驶员"]]]],
            scenes=[["plan", 1, "p0413", "p0413", ["lan"], None, body[412], "ongoing", [],
                     None, "current", "explicit", None, [["p0413", "约定回港"]]]],
            state_slots=[["dead", "lan", "vital_status", "死亡", [], None, "current", "explicit",
                          None, [["p0420", "小兰去世"]]]])
        answer = review(("keep", None, []), ("rewrite_neutral", "马塞尔", []))
        self.ask.side_effect = [(draft, USAGE), (answer, USAGE)]
        self.cli(start=True, expected=1, limit=2)
        packet = json.loads(self.ask.call_args_list[1].args[0].split("\nREVIEW\n")[1])
        normal, guard = packet["questions"]
        self.assertEqual(normal["kind"], "related_open")
        self.assertIn("p0414", normal["paragraph_ids"])
        self.assertIn("p0420", normal["paragraph_ids"])
        self.assertEqual(guard["paragraph_ids"], ["p0376", "p0377", "p0378"])
        self.assertNotIn("p0379", packet["paragraphs"])
        self.assertNotIn("马塞尔", guard["roster"])
        self.assertIn("马塞尔", guard["forbidden"])
        self.assertEqual(batch.load(self.bundle / "stopped.json")["automatic_retries"], 0)
        self.assertEqual((self.bundle / "review/reply/answer.raw").read_text(), answer)
        self.cli(expected=1)
        self.assertEqual(self.ask.call_count, 2)
        self.assertFalse(self.archive.exists())
        self.assertFalse((self.bundle / "final").exists())

    def test_interrupt_after_either_response_and_after_dart_commit(self):
        self.ask.side_effect = [(DISPUTE, USAGE), (REVIEW, USAGE)]
        invoke = batch.dart

        def interrupt(options, pause):
            if "stage-sha256" in options:
                raise KeyboardInterrupt
            return invoke(options, pause)

        with patch.object(batch, "dart", side_effect=interrupt):
            self.cli(start=True, expected=130)

        def after_review(options, pause):
            if "review" in options:
                raise KeyboardInterrupt
            return invoke(options, pause)

        with patch.object(batch, "dart", side_effect=after_review):
            self.cli(expected=130)

        def after_commit(options, pause):
            status = invoke(options, pause)
            if status["next"] == "done":
                raise KeyboardInterrupt
            return status

        with patch.object(batch, "dart", side_effect=after_commit):
            self.cli(expected=130)
        self.assertTrue(self.archive.exists())
        original = self.archive.read_bytes()
        self.cli()
        self.assertEqual(self.archive.read_bytes(), original)
        self.assertEqual(self.ask.call_count, 2)

    def test_quota_warning_keeps_answer_and_resume_never_bills_again(self):
        usage = {"usage": {"input_tokens": 78000, "output_tokens": 30000}}
        self.ask.side_effect = batch.claude_print.UsageWarning(PLAIN, usage)
        self.assertIn("warning", self.cli(start=True, expected=1))
        self.assertFalse(self.archive.exists())
        receipt = batch.load(self.work / "calls" / FIRST / "draft/reply.json")
        self.assertTrue(receipt["token_observation_exceeded"])
        self.assertEqual(receipt["main_cause"], "high_output")
        self.assertIn("Complete", self.cli())
        self.ask.assert_called_once()

    def test_v05_changed_draft_call_while_review_in_flight_stops_before_commit(self):
        def transport(prompt, *, model, effort, timeout, schema):
            if "NEW_SECTION" in prompt:
                return DISPUTE, USAGE
            receipt = self.work / "calls" / FIRST / "draft/reply.json"
            batch.save(receipt, dict(batch.load(receipt), text=PLAIN))
            return REVIEW, USAGE
        self.ask.side_effect = transport
        self.assertIn("Saved response", self.cli(start=True, expected=1, limit=2))
        self.assertFalse(self.archive.exists())
        self.cli(expected=1)
        self.assertEqual(self.ask.call_count, 2)

    def test_uncertain_never_retries(self):
        self.ask.side_effect = RuntimeError("timeout")
        self.cli(start=True, expected=1)
        self.assertIn("Unknown call outcome", self.cli(expected=1))
        self.ask.assert_called_once()

    def test_invalid_review_never_falls_back(self):
        self.ask.side_effect = [(DISPUTE, USAGE), ("bad", USAGE)]
        self.cli(start=True, expected=1, limit=2)
        self.cli(expected=1)
        self.assertEqual(self.ask.call_count, 2)
        self.assertFalse(self.archive.exists())
        self.assertEqual((self.bundle / "review/reply/answer.raw").read_bytes(), b"bad")

    def test_reject_input_drift_and_reject_edited_permissions_before_review(self):
        self.ask.return_value = DISPUTE, USAGE
        self.cli(start=True)
        source = self.inputs[0]
        original = source.read_bytes()
        source.write_bytes(original + b" ")
        self.assertIn("Changed inputs", self.cli(expected=1))
        source.write_bytes(original)
        (self.bundle / "audit_plan.json").write_text("{}")
        self.cli(expected=1)
        self.ask.assert_called_once()

    def test_skipped_field_is_saved_named_and_never_retried(self):
        draft = json.loads(initial(core_traits=[["t", "lan", "水手", None, "current", "explicit", None,
                                                  [["p0001", "水手"]]]]))
        del draft["core_traits"][0]["era_id"]
        self.ask.return_value = json.dumps(draft), USAGE
        self.cli(start=True, expected=1)
        self.assertIn("Missing fields (era_id) at core_traits[0]", batch.load(self.bundle / "stopped.json")["error"])
        self.assertEqual(json.loads((self.bundle / "reply/answer.raw").read_text()), draft)
        self.cli(expected=1)
        self.ask.assert_called_once()

    def test_modified_schema_is_never_sent(self):
        with patch.object(batch.Batch, "turn", return_value=None):
            self.cli(start=True)
        original = batch.dart

        def tamper(options, pause):
            status = original(options, pause)
            (self.bundle / "schema.json").write_text("{}")
            return status

        with patch.object(batch, "dart", side_effect=tamper):
            self.assertIn("Modified request or schema", self.cli(expected=1))
        self.ask.assert_not_called()

    def test_changed_draft_receipt_prevents_a_paid_review(self):
        self.ask.return_value = DISPUTE, USAGE
        self.cli(start=True)
        receipt = self.work / "calls" / FIRST / "draft" / "reply.json"
        batch.save(receipt, dict(batch.load(receipt), text=PLAIN))
        self.assertIn("Saved response", self.cli(expected=1))
        self.ask.assert_called_once()

    def test_gap_pauses_before_review_and_only_explicit_resume_continues(self):
        old = ["小兰水手找到琥珀罗盘", "她又借了海鸥绘本", "后来捡到翡翠铃铛"]
        terms = ["琥珀罗盘", "海鸥绘本", "翡翠铃铛"]
        self.chapter(FIRST, old)
        self.chapter("v1.section-002", ["小兰回家"])
        self.chapter("v1.section-003", ["小兰打开箱子", "阿甘翻看旧物"])
        a = initial(scenes=[scene(i, "lan", line, [terms[i - 1]]) for i, line in enumerate(old, 1)])
        b = delta(SECOND, scenes=[scene(1, "c001", "小兰回家", [])])
        c = delta("v1.section-003", new_entities=[["gan", "character"]],
                  names=[["n", "gan", "阿甘", None, "explicit", None, [["p0002", "阿甘"]]]],
                  disambiguators=[["t", "gan", "翻看旧物", "explicit", None, [["p0002", "翻看旧物"]]]],
                  scenes=[scene(1, "c001", "小兰打开箱子", terms[:2]), scene(2, "gan", "阿甘翻看旧物", terms[2:])])
        answer = review(("keep", None, []), ("keep", None, []))
        self.SubscriptionCLI.return_value.ask.side_effect = [(raw, USAGE) for raw in (a, b, c, answer)]
        self.assertIn("Paused at v1.section-003", self.cli("--model=test", "--pause-on-large-gap",
                                                         start=True, provider="codex", limit=6))
        self.assertEqual(self.SubscriptionCLI.return_value.ask.call_count, 3)
        self.assertIn("Paused at v1.section-003", self.cli("--accept-large-gap=" + FIRST, provider="codex"))
        self.assertEqual(self.SubscriptionCLI.return_value.ask.call_count, 3)
        self.assertIn("Complete", self.cli("--accept-large-gap=v1.section-003", provider="codex"))
        self.assertEqual(self.SubscriptionCLI.return_value.ask.call_count, 4)
        archive = self.work / "archives/v1.section-003.json"
        rebuilt = self.root / "rebuilt.json"
        subprocess.run(["dart", "tool/story_v4/timeline.dart", "rebuild", f"--input={archive}",
                        f"--out={rebuilt}"], cwd=batch.REPO, capture_output=True, check=True)
        self.assertEqual(archive.read_bytes(), rebuilt.read_bytes())
        self.ask.assert_not_called()


if __name__ == "__main__":
    unittest.main()
