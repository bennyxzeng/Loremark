"""Exercise the real Ask journal with a synthetic Dart peer and fake CLI transports."""

import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tool/ask_v5"))

import run as runner  # noqa: E402
import subscription_cli  # noqa: E402

REAL_ENGINE = runner.ENGINE
REAL_PROMPTS = runner.PROMPTS
ENGINE = """
import json, sys
for line in sys.stdin:
    data = json.loads(line)
    if 'start' in data:
        row = data['start']
        prompt = row['question'] + ' ' + json.dumps(row['history'],ensure_ascii=False)
        index = 0
    elif data['reply']['answer']:
        text = data['reply']['answer']
        print(json.dumps({'result': {'history_entry':{'question':row['question'],'answer':text},
                        'answer':text,'citations':{},'removed':[],'warnings':[]}}), flush=True)
        continue
    else:
        index += 1
        prompt += '\\n' + json.dumps(data['reply'],ensure_ascii=False) + ' 核验'
    print(json.dumps({'prompt':prompt,'final_only':index==6}), flush=True)
"""
FIND = '{"answer":"","actions":[{"find_text":["雨"]}]}'
ANSWER = '{"answer":"下雨了","actions":[]}'
USAGE = dict(input_tokens=500, output_tokens=100, cache_read_tokens=20, thinking_tokens=10, total_tokens=600)
META = dict(requested_model="gemini-helium-medium", effort="medium", num_turns=1, usage=USAGE)


class ReaderRunTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name).resolve()
        self.enterContext(patch.object(runner, "LOCK_DIR", self.root / "shared"))
        self.work = self.root / "work"
        self.sources = self.root / "sources.json"
        self.public = self.root / "sheet.json"
        self.story = self.root / "story.json"
        self.story.write_text("privatematerial")
        self.epub = self.root / "book_2.epub"
        self.epub.write_text("privatematerial")
        runner.save(self.sources, {"86": dict(story="story.json", epub="book_{volume}.epub",
                                              xhtml="EPUB/{section}.xhtml")})
        runner.save(self.public, dict(scope="public_reviewable", cases=[
            dict(book="86", id="R86-01", section_id="v2.section-003", at="p0003", title="privatematerial",
                 turns=[dict(query="晴天？", turn=1, noisy_query="情天？", answer="privatematerial"),
                        dict(query="今天？", turn=2, noisy_query=None)]),
            dict(book="86", id="R86-02", section_id="v2.section-003", at="p0001",
                 turns=[dict(query="谁？", turn=1, noisy_query=None)])]))
        self.first = self.work / "R86-01.noisy.1"
        self.cli = self.enterContext(patch.object(runner, "SubscriptionCLI"))
        self.client = self.cli.return_value
        self.client.slug = META["requested_model"]
        self.client.gemini_quota.return_value = {"5h": .5, "weekly": .4}
        self.client.ask.return_value = ANSWER, META
        self.auth = self.enterContext(patch.object(runner.claude_print, "preflight"))
        self.claude = self.enterContext(patch.object(runner.claude_print, "ask_reader"))
        self.enterContext(patch.object(runner, "ENGINE", ["-c", ENGINE]))
        self.enterContext(patch.object(runner, "PUBLIC", self.public))
        self.prompts = self.root / "prompts"
        self.prompts.mkdir()
        for name in ("A", "B", "reader", "protocol", "focused", "careful", "guided", "grounded", "review"):
            (self.prompts / f"{name}.txt").write_text(name)
        self.enterContext(patch.object(runner, "PROMPTS", self.prompts))

    def invoke(self, *, replay=False, calls=10, cases="R86-01:n", code=0, model="gemini-helium", extra=(),
               dart=sys.executable):
        args = ["replay" if replay else "run", str(self.work), "--dart", dart]
        if replay:
            args += list(extra)
        else:
            args += ["--sources", str(self.sources), "--model", model, "--effort", "medium",
                     "--max-calls", str(calls), "--subscription-checked", *extra]
            if cases:
                args += ["--cases", cases]
        out = io.StringIO()
        with redirect_stdout(out), redirect_stderr(out):
            actual = runner.main(args)
        self.assertEqual(code, actual, out.getvalue())
        self.assertNotIn("privatematerial", out.getvalue())
        return out.getvalue()

    def test_question_projection_budget_recovery_and_replay(self):
        self.client.ask.side_effect = [(FIND, META), ('```json\n' + ANSWER + '\n```', META)] + [(ANSWER, META)] * 4
        self.assertIn("Paused", self.invoke(calls=1, cases="all"))
        self.assertEqual("paused", runner.load(self.work / "status.json")["state"])
        self.assertIn("Incomplete", self.invoke(replay=True, code=1))
        self.assertIn("5 new", self.invoke(cases="all"))
        self.assertEqual("complete", runner.load(self.work / "status.json")["state"])
        prompts = [c.args[0] for c in self.client.ask.call_args_list]
        self.assertEqual(6, self.client.gemini_quota.call_count)
        self.assertEqual(["晴天？ []", "谁？ []", "情天？ []"], [prompts[i] for i in (0, 3, 4)])
        self.assertIn("核验", prompts[1])
        self.assertIn("下雨了", prompts[2])
        self.assertIn("情天", prompts[5])
        self.assertNotIn("晴天", prompts[5])
        self.assertNotIn("privatematerial", str(prompts))
        plan = runner.load(self.work / "manifest.json")
        self.assertEqual("EPUB/section-003.xhtml", plan["turns"][0]["xhtml"])
        self.assertEqual(str(self.epub), plan["turns"][0]["epub"])
        self.assertEqual([1, 2], plan["turns"][0]["volumes"])
        self.assertEqual(600, runner.load(self.first / "result.json")["calls"][0]["total_tokens"])
        self.cli.reset_mock()
        self.assertIn("6 requests, 0 new", self.invoke(replay=True))
        self.assertIn("0 new", self.invoke(cases="all"))
        self.cli.assert_not_called()
        self.auth.assert_not_called()

    def test_warn_before_resuming_and_never_duplicate_a_completed_call(self):
        self.client.ask.side_effect = [runner.cli_v5.UsageWarning(ANSWER, META), (ANSWER, META)]
        self.assertIn("warning", self.invoke())
        self.assertTrue((self.first / "result.json").exists())
        self.assertIn("1 new", self.invoke())
        self.assertIn("0 new", self.invoke(replay=True))
        self.assertEqual(2, self.client.ask.call_count)

    def test_stop_before_submission_on_quota_or_slug_mismatch(self):
        self.client.slug = "gemini-helium-low"
        self.invoke(code=1)
        self.client.slug = META["requested_model"]
        self.client.gemini_quota.return_value = {"weekly": 0.011, "5h": 0.4}
        self.assertIn("quota", self.invoke())
        self.client.ask.assert_not_called()
        self.assertFalse((self.first / "request-1.json").exists())
        self.client.gemini_quota.return_value = {"weekly": .4, "5h": .9}
        self.assertIn("Complete", self.invoke())

    def test_unknown_outcome_and_deleted_artifacts_never_retry(self):
        self.client.ask.side_effect = RuntimeError("Disconnected.")
        self.invoke(code=1)
        self.assertEqual("stopped", runner.load(self.work / "status.json")["state"])
        self.assertIn("Unresolved", self.invoke(code=1))
        (self.first / "request-1.json").unlink()
        self.invoke(code=1)
        self.assertEqual(1, self.client.ask.call_count)

    def test_verified_unsent_call_can_resume(self):
        self.client.ask.side_effect = [runner.NotSubmitted(), (ANSWER, META), (ANSWER, META)]
        self.invoke(code=1)
        self.assertEqual(0, runner.load(self.work / "status.json")["new_calls"])
        self.assertFalse((self.first / "request-1.json").exists())
        self.assertIn("2 new", self.invoke())

    def test_explicit_prefix_replay_after_interruption_cannot_clear_pending_request(self):
        self.client.ask.side_effect = [(FIND, META), (ANSWER, META), RuntimeError("Disconnected.")]
        self.invoke(code=1)
        records = ["status.json", "journal.json", "manifest.json"]
        before = {k: (self.work / k).read_bytes() for k in records}
        self.cli.reset_mock()
        end = ["--through", self.first.name]
        self.assertIn("2/3 journal entries, 0 new", self.invoke(replay=True, extra=end))
        self.assertIn("Unknown replay endpoint", self.invoke(replay=True, extra=["--through", "x"], code=1))
        self.assertIn("Unresolved", self.invoke(replay=True, extra=["--through", "R86-01.noisy.2"], code=1))
        self.assertIn("Unresolved", self.invoke(replay=True, code=1))
        self.assertEqual(before, {k: (self.work / k).read_bytes() for k in records})
        runner.save(self.first / "result.json", {"answer": "changed"})
        self.assertIn("Changed answer", self.invoke(replay=True, extra=end, code=1))
        self.cli.assert_not_called()
        self.auth.assert_not_called()

    def test_invalid_json_quarantined(self):
        self.client.ask.return_value = '{"answer":"ok","answer":"no","actions":[]}', META
        self.assertIn("Duplicate", self.invoke(code=1))
        self.assertTrue((self.first / "receipt-1.json").exists())
        self.invoke(code=1)
        self.client.ask.assert_called_once()

    def test_manual_confirmation_binds_one_identical_echo_and_never_retries(self):
        self.client.ask.side_effect = [(FIND + " prose " + FIND, META), (ANSWER, META), (ANSWER, META)]
        self.invoke(code=1)
        original = runner.load(self.first / "receipt-1.json")
        self.invoke(code=1, extra=["--confirm-echo", "wrong"])
        self.assertEqual(1, self.client.ask.call_count)
        self.invoke(extra=["--confirm-echo", original["sha256"]])
        self.assertEqual(3, self.client.ask.call_count)
        self.assertEqual(original, runner.load(self.first / "receipt-1.json"))
        call = runner.load(self.first / "result.json")["calls"][0]
        self.assertEqual(original["sha256"], call["confirmed_echo"])
        self.assertIn("0 new", self.invoke(replay=True))
        for raw in [ANSWER + ANSWER, FIND + ANSWER, FIND * 3, FIND + " {{ " + FIND,
                    FIND + " trailing", FIND + FIND.replace("雨", "雪")]:
            with self.assertRaises(ValueError):
                runner.echoed_lookup(raw)

    def test_receipt_hash_drift_and_deleted_receipt(self):
        self.invoke(calls=1)
        receipt = self.first / "receipt-1.json"
        runner.save(receipt, dict(runner.load(receipt), raw=FIND))
        self.assertIn("Receipt", self.invoke(code=1))
        receipt.unlink()
        self.assertIn("Unresolved", self.invoke(code=1))
        self.client.ask.assert_called_once()

    def test_stray_lookup_suffix_needs_operator_confirmation_and_is_never_an_answer(self):
        self.client.ask.side_effect = [(FIND + "雨\n", META), (ANSWER, META), (ANSWER, META)]
        self.invoke(code=1)
        receipt = runner.load(self.first / "receipt-1.json")
        self.invoke(code=1, extra=["--confirm-lookup", "wrong"])
        self.assertIn("2 new", self.invoke(extra=["--confirm-lookup", receipt["sha256"]]))
        self.assertEqual(self.client.ask.call_count, 3)
        self.assertIn("0 new", self.invoke(replay=True))
        self.assertEqual(receipt, runner.load(self.first / "receipt-1.json"))
        for value in [ANSWER + "雨", FIND + "雨天", FIND + "[", FIND + "}", FIND * 2, FIND + ANSWER,
                      FIND, "前" + FIND, FIND.replace('"answer":""', '"answer":"雨"') + "雨"]:
            with self.assertRaises(ValueError):
                runner.suffixed_lookup(value)

    def test_operator_can_keep_an_entire_cited_text_without_repeating_inference(self):
        raw = "雨停了。[v2.section-003/p0001]\n"
        self.client.ask.side_effect = [(raw, META), (ANSWER, META)]
        self.invoke(code=1)
        receipt = runner.load(self.first / "receipt-1.json")
        self.invoke(code=1, extra=["--confirm-text", "another"])
        self.invoke(code=1, extra=["--confirm-echo", receipt["sha256"]])
        self.client.ask.assert_called_once()
        self.assertIn("1 new", self.invoke(extra=["--confirm-text", receipt["sha256"]]))
        result = runner.load(self.first / "result.json")
        self.assertEqual(raw.strip(), result["answer"])
        self.assertEqual(receipt["sha256"], result["calls"][0]["confirmed_text"])
        self.assertEqual(receipt, runner.load(self.first / "receipt-1.json"))
        self.assertIn("0 new", self.invoke(replay=True))
        self.assertEqual(self.client.ask.call_count, 2)
        for other in [FIND, "无引文", raw + FIND, FIND + raw, "```" + raw, raw + "[x]",
                      "[v1.section-001/p0001]", "read_ranges " + raw, '"' + raw + '"']:
            with self.assertRaises(ValueError):
                runner.cited_prose(other)

    def test_single_with_pinyin_and_source_mutation(self):
        letters = self.root / "pinyin.json"
        letters.write_text("{}")
        args = ["--persona", "B", "--pinyin", str(letters), "--section", "v2.section-001",
                "--at", "p0001", "--book", "86", "--question", "什么天气？"]
        self.assertIn("1 new", self.invoke(cases=None, extra=args))
        self.assertIn("0 new", self.invoke(replay=True))
        self.epub.write_text("different")
        self.invoke(replay=True, code=1)
        self.invoke(cases=None, extra=args, code=1)
        self.client.ask.assert_called_once()

    def test_malformed_or_excessive_usage(self):
        self.client.ask.return_value = ANSWER, dict(META, usage=dict(USAGE, total_tokens=10))
        self.assertIn("usage", self.invoke(code=1))
        self.invoke(code=1)
        self.client.ask.assert_called_once()

    def test_truncation_keeps_original_and_stops(self):
        self.client.ask.side_effect = runner.OutputLimit("partial")
        self.invoke(code=1)
        self.assertEqual("partial", runner.load(self.first / "truncated-1.json")["raw"])
        self.invoke(code=1)
        self.client.ask.assert_called_once()

    @patch.object(runner, "ENGINE", REAL_ENGINE)
    @patch.object(runner, "PROMPTS", REAL_PROMPTS)
    def test_real_dart_raw_chapters_cursor_and_citations(self):
        runner.save(self.sources, {"x": dict(chapters=["one.json", "two.json"])})
        runner.save(self.root / "one.json", dict(section_id="v1.section-002",
                                                  paragraphs={"p0001": "雨从南边来。"}))
        runner.save(self.root / "two.json", dict(section_id="v2.section-001",
                                                  paragraphs={"p0001": "又下雨了。", "p0002": "未来秘密"}))
        answer = "南边。[v1.section-002/p0001][v2.section-001/p0002]"
        self.client.ask.side_effect = [(FIND, META), (json.dumps(dict(answer=answer, actions=[])), META)]
        self.invoke(cases=None, dart="dart", extra=["--section", "v2.section-001", "--at", "p0001",
                                                  "--book", "x", "--question", "雨从哪里来？"])
        first, second = [c.args[0] for c in self.client.ask.call_args_list]
        self.assertIn((REAL_PROMPTS / "grounded.txt").read_text().strip(), first)
        self.assertIn((REAL_PROMPTS / "guided.txt").read_text().strip(), second)
        self.assertIn("又下雨了", first)
        self.assertNotIn("南边", first)
        self.assertIn("雨从南边来", second)
        self.assertNotIn("未来秘密", second)
        result = runner.load(self.work / "manual.standard.1/result.json")
        self.assertEqual(result["citations"], {"v1.section-002/p0001": "雨从南边来。"})
        self.assertNotIn("p0002", result["answer"])
        self.assertIn("0 new", self.invoke(replay=True, dart="dart"))
        self.assertEqual(self.client.ask.call_count, 2)

    @patch.object(runner, "ENGINE", REAL_ENGINE)
    @patch.object(runner, "PROMPTS", REAL_PROMPTS)
    def test_no_persona_sends_only_evidence_protocol_and_identical_reader_data(self):
        runner.save(self.sources, {"x": dict(chapters=["one.json"])})
        runner.save(self.root / "one.json", dict(section_id="v1.section-002", paragraphs={"p0001": "雨"}))
        data = []
        for voice, protocol in [("A", "focused"), ("B", "focused"), ("none", "focused"),
                                ("none", "pilot"), ("none", "grounded")]:
            self.work = self.root / f"{voice}-{protocol}"
            self.invoke(cases=None, dart="dart", extra=["--section", "v1.section-002", "--at", "p0001",
                        "--book", "x", "--question", "天气？", "--persona", voice, "--protocol", protocol])
            prompt = self.client.ask.call_args.args[0]
            data.append(json.loads(prompt.splitlines()[-2]))
            if voice == "none":
                plan = runner.load(self.work / "manifest.json")
                self.assertFalse({"A", "B", "reader"} & set(plan["prompts"]))
                for term in ("你是 Loremark", "看板娘", "说话气质", "语气", "像在页边", "书签精灵",
                             "阅读伙伴", "共读", "书卷气", "亲切、敏锐"):
                    self.assertNotIn(term, prompt)
                self.assertTrue(prompt.startswith("取证和回答协议"))
                self.assertIn("find_text", prompt)
                self.assertIn("只引用这轮出现的原段", prompt)
                self.assertIn("0 new", self.invoke(replay=True, dart="dart"))
            else:
                self.assertIn("你是 Loremark", prompt)
        self.assertTrue(all(row == data[0] for row in data))

    @patch.object(runner, "ENGINE", REAL_ENGINE)
    @patch.object(runner, "PROMPTS", REAL_PROMPTS)
    def test_guided_pins_careful_and_repeats_json_only_directions_after_local_lookup(self):
        runner.save(self.sources, {"x": dict(chapters=["one.json"])})
        runner.save(self.root / "one.json", dict(section_id="v1.section-002", paragraphs={"p0001": "雨"}))
        self.client.ask.side_effect = [(FIND, META), (ANSWER, META)]
        self.invoke(cases=None, dart="dart", extra=["--section", "v1.section-002", "--at", "p0001",
                                                  "--book", "x", "--question", "天气？", "--protocol", "guided"])
        prompts = [c.args[0] for c in self.client.ask.call_args_list]
        self.assertEqual([1, 2], [p.count((REAL_PROMPTS / "guided.txt").read_text().strip()) for p in prompts])
        self.assertIn((REAL_PROMPTS / "careful.txt").read_text().strip(), prompts[0])
        self.assertEqual(set(runner.load(self.work / "manifest.json")["prompts"]),
                         {"reader", "protocol", "A", "careful", "guided"})
        self.assertIn("0 new", self.invoke(replay=True, dart="dart"))

    @patch.object(runner, "ENGINE", REAL_ENGINE)
    @patch.object(runner, "PROMPTS", REAL_PROMPTS)
    def test_real_dart_review_resume_uses_checked_draft_and_exactly_one_more_call(self):
        runner.save(self.sources, {"x": dict(chapters=["one.json"])})
        runner.save(self.root / "one.json", dict(section_id="v1.section-002",
                                                  paragraphs={"p0001": "雨停了，船进港了。"}))
        draft = '{"answer":"下着雨进港。[v1.section-002/p0001][v1.section-002/p0002]","actions":[]}'
        final = '{"answer":"雨停了才进港。[v1.section-002/p0001]","actions":[]}'
        self.client.ask.side_effect = [(draft, META), (final, META)]
        flags = ["--section", "v1.section-002", "--at", "p0001", "--book", "x", "--question", "什么时候？"]
        self.assertIn("Paused", self.invoke(cases=None, dart="dart", extra=flags + ["--review"], calls=1))
        self.invoke(cases=None, dart="dart", extra=flags, code=1)
        self.assertIn("1 new", self.invoke(cases=None, dart="dart", extra=flags + ["--review"]))
        question, review = [c.args[0] for c in self.client.ask.call_args_list]
        self.assertTrue(review.startswith(question + "\n"))
        self.assertIn((REAL_PROMPTS / "review.txt").read_text().strip(), review)
        self.assertIn("下着雨进港", review)
        self.assertNotIn("p0002", review)
        result = runner.load(self.work / "manual.standard.1/result.json")
        self.assertEqual(result["history_entry"]["answer"], "雨停了才进港。")
        self.assertEqual(result["review"]["draft"]["removed"], ["[v1.section-002/p0002]"])
        self.assertIn("0 new", self.invoke(replay=True, dart="dart"))
        self.assertEqual(self.client.ask.call_count, 2)

    def test_claude_schema_token_cache_and_model_check(self):
        model = "claude-sonnet-5-6"
        meta = dict(model=model, effort="medium", num_turns=1, total_cost_usd=0.01,
                    usage=dict(input_tokens=100, cache_read_input_tokens=25, cache_creation_input_tokens=20,
                               output_tokens=10))
        self.claude.side_effect = [(ANSWER, meta), (ANSWER, dict(meta, model="unexpected"))]
        self.assertIn("Unexpected CLI", self.invoke(model=model, code=1))
        self.assertEqual(10000, self.claude.call_args.kwargs["max_output_tokens"])
        self.assertEqual(model, self.claude.call_args.kwargs["model"])
        self.assertEqual(runner.SCHEMA, self.claude.call_args.kwargs["schema"])
        summary = runner.load(self.first / "result.json")
        self.assertEqual(155, summary["calls"][0]["total_tokens"])
        self.cli.assert_not_called()

    def test_codex_serializes_across_work_dirs_and_replays_without_login(self):
        # Run the adapter, mocking both the account and the subprocess.
        model = "gpt-test"
        responses = iter([FIND, ANSWER, ANSWER])
        events = []

        def isolated(provider, binary, flags, *, payload, timeout, schema):
            self.assertEqual(("codex", "mock"), (provider, binary))
            self.assertIn("--ephemeral", flags)
            self.assertIn("--no-subagents", flags)
            self.assertIn(model, flags)
            self.assertNotIn(b"privatematerial", payload)
            kinds = json.loads(schema)["properties"]["actions"]["items"]["anyOf"]
            self.assertEqual([["find_text"], ["find_text", "volume"], ["read_ranges"]],
                             [action["required"] for action in kinds])
            self.assertTrue(all(set(k["required"]) == set(k["properties"]) for k in kinds))
            if not events:
                with patch.object(self, "work", self.root / "second"):
                    self.assertIn("Another batch", self.invoke(model=model, code=1))
                    self.assertFalse((self.work / "journal.json").exists())
            else:
                self.assertTrue((self.first / f"receipt-{len(events)}.json").exists())
            events.append(payload)
            result = [{"type": "thread.started"}, {"type": "turn.started"},
                      {"type": "item.completed", "item": {"type": "agent_message", "text": next(responses)}},
                      {"type": "turn.completed", "usage": dict(input_tokens=100, output_tokens=40,
                                                               cached_input_tokens=30, reasoning_output_tokens=8)}]
            return SimpleNamespace(stdout=b"\n".join(json.dumps(v).encode() for v in result), stderr=b"")

        with (patch.object(runner, "SubscriptionCLI", subscription_cli.SubscriptionCLI),
              patch.object(subscription_cli, "_identity", return_value=(1, "mock")) as identity,
              patch.object(subscription_cli, "_run", side_effect=isolated)):
            for n in range(1, 4):
                self.assertIn("1 new", self.invoke(model=model, calls=1))
                self.assertEqual(n, len(events))
            self.assertIn("核验", events[1].decode())
            self.assertIn("下雨了", events[2].decode())
            self.assertEqual(140, runner.load(self.first / "result.json")["calls"][0]["total_tokens"])
            identity.reset_mock()
            self.assertIn("3 requests, 0 new", self.invoke(replay=True))
            identity.assert_not_called()
        self.auth.assert_not_called()

    def test_codex_rejects_changed_model_and_does_not_query_gemini_or_retry(self):
        self.client.slug = "gpt-test"
        self.client.ask.return_value = ANSWER, dict(META, requested_model="gpt-other")
        self.assertIn("Unexpected CLI", self.invoke(model="gpt-test", code=1))
        self.assertIn("Unexpected CLI", self.invoke(model="gpt-test", code=1))
        self.client.ask.assert_called_once()
        self.client.gemini_quota.assert_not_called()
        for model in ("gpt-", "gpt-../path", "gpt- --flag", "model", "gemini-unknown"):
            with self.assertRaises(ValueError):
                runner.provider(model)

    def test_last_request_must_answer(self):
        self.client.ask.return_value = FIND, META
        self.assertIn("final request", self.invoke(code=1))
        self.invoke(code=1)
        self.assertEqual(7, self.client.ask.call_count)

    def test_replay_detects_result_and_tool_drift(self):
        self.client.ask.side_effect = [(FIND, META), (ANSWER, META), (ANSWER, META)]
        self.invoke()
        with patch.object(runner, "ENGINE", ["-c", ENGINE.replace("核验", "变化")]):
            self.assertIn("Changed request", self.invoke(replay=True, code=1))
        runner.save(self.first / "result.json", {"answer": "tampered"})
        self.assertIn("Changed answer", self.invoke(replay=True, code=1))

    def test_reject_sealed_or_missing_variants(self):
        self.invoke(cases="R86-02:n", code=1)
        self.invoke(cases="R86-01,R86-01", code=1)
        runner.save(self.public, {"scope": "sealed"})
        self.invoke(code=1)
        self.cli.assert_not_called()

    def test_focused_pins_only_active_prompts(self):
        opt = ["--protocol", "focused"]
        self.invoke(calls=1, extra=opt)
        manifest = runner.load(self.work / "manifest.json")
        self.assertEqual("focused", manifest["protocol"])
        self.assertEqual(set(manifest["prompts"]), {"A", "reader", "protocol", "focused"})
        (self.prompts / "B.txt").write_text("unused")
        self.assertIn("1 new", self.invoke(extra=opt))
        (self.prompts / "focused.txt").write_text("changed")
        self.assertIn("instructions changed", self.invoke(replay=True, code=1))
        self.invoke(extra=opt, code=1)
        self.assertEqual(2, self.client.ask.call_count)

    def test_reader_defaults_and_no_implicit_protocol_change_on_resume(self):
        def defaults(model):
            return runner.parse_args(["run", str(self.work), "--model", model, "--sources", str(self.sources),
                                      "--subscription-checked", "--cases", "all", "--max-calls", "1"])
        self.assertEqual("medium", defaults("gemini-4-neon").effort)
        self.assertEqual("medium", defaults("gpt-test").effort)
        self.assertEqual("high", defaults("claude-opus-5-6").effort)
        self.invoke(calls=1)
        manifest = runner.load(self.work / "manifest.json")
        self.assertEqual("grounded", manifest["protocol"])
        self.assertEqual(set(manifest["prompts"]), {"reader", "protocol", "A", "grounded", "guided"})
        self.invoke(code=1, extra=["--protocol", "focused"])
        self.client.ask.assert_called_once()

    def test_careful_replaces_focused_without_changing_persona(self):
        self.invoke(extra=["--protocol", "careful"])
        manifest = runner.load(self.work / "manifest.json")
        self.assertEqual(set(manifest["prompts"]), {"A", "reader", "protocol", "careful"})
        (self.prompts / "focused.txt").unlink()
        self.assertIn("0 new", self.invoke(replay=True))
        (self.prompts / "careful.txt").write_text("changed")
        self.assertIn("instructions changed", self.invoke(replay=True, code=1))

    def test_pilot_and_old_manifest_replay(self):
        pilot = ["--protocol", "pilot"]
        (self.prompts / "focused.txt").unlink()
        self.invoke(extra=pilot)
        manifest = runner.load(self.work / "manifest.json")
        self.assertEqual("pilot", manifest["protocol"])
        self.assertEqual(set(manifest["prompts"]), {"A", "reader", "protocol"})
        self.assertIn("0 new", self.invoke(replay=True))
        self.work = self.root / "legacy"
        original = runner.make_plan
        with patch.object(runner, "make_plan", lambda args, **kw: original(args, legacy=True)):
            self.invoke(extra=pilot)
        self.assertNotIn("protocol", runner.load(self.work / "manifest.json"))
        self.assertIn("0 new", self.invoke(replay=True))
        self.assertIn("--protocol pilot", self.invoke(code=1))
        self.assertIn("0 new", self.invoke(extra=pilot))
        self.assertEqual(4, self.client.ask.call_count)

    def test_detect_prompt_change_during_run_before_next_send(self):
        def drift(*a, **kw):
            (self.prompts / "reader.txt").write_text("updated")
            return FIND, META

        self.client.ask.side_effect = drift
        self.assertIn("instructions changed", self.invoke(code=1))
        self.client.ask.assert_called_once()

    def test_window_preflight_before_login(self):
        self.invoke(cases=None, extra=["--question", "字" * 16000, "--section", "v1.section-003",
                                     "--book", "86", "--at", "p0020"], code=1)
        self.cli.assert_not_called()
