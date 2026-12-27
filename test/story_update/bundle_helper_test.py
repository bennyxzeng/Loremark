#!/usr/bin/env python3
"""Unit tests for skills/loremark-analyze/scripts/bundle_helper.py."""

from __future__ import annotations

import io
import json
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCRIPT_DIR = REPO_ROOT / "skills" / "loremark-analyze" / "scripts"
sys.path.insert(0, str(SCRIPT_DIR))

import bundle_helper  # noqa: E402


def run_cli(*argv: str) -> tuple[int, str, str]:
    out = io.StringIO()
    err = io.StringIO()
    with redirect_stdout(out), redirect_stderr(err):
        code = bundle_helper.main(list(argv))
    return code, out.getvalue(), err.getvalue()


def make_selection_request(
    *,
    table_format: bool = True,
    selection_id: str = "abc123def456789012345678",
) -> str:
    schema = {
        "$defs": {},
        "type": "object",
        "additionalProperties": False,
        "required": [
            "selection_id",
            "core_entity_ids",
            "key_attribute_ids",
            "key_relationship_ids",
            "key_event_ids",
            "key_uncertainty_ids",
        ],
        "properties": {
            "selection_id": {"type": "string", "enum": [selection_id]},
            "core_entity_ids": {"type": "array", "items": {"type": "string"}},
            "key_attribute_ids": {"type": "array", "items": {"type": "string"}},
            "key_relationship_ids": {
                "type": "array",
                "items": {"type": "string"},
            },
            "key_event_ids": {"type": "array", "items": {"type": "string"}},
            "key_uncertainty_ids": {
                "type": "array",
                "items": {"type": "string"},
            },
        },
    }
    if table_format:
        records = {
            "names": {
                "columns": ["id", "learned_in_section_id", "entity_id", "text"],
                "rows": [
                    ["f000001", "v1.section-002", "c001", "小林"],
                    ["f000002", "v1.section-002", "c002", "假名"],
                    ["f000003", "v1.section-002", "l001", "北城"],
                ],
            },
            "aliases": {
                "columns": ["id", "learned_in_section_id", "entity_id", "text"],
                "rows": [],
            },
            "attributes": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "entity_id",
                    "label",
                    "value",
                    "assertion",
                    "attributed_to_id",
                ],
                "rows": [
                    [
                        "f000010",
                        "v1.section-002",
                        "c001",
                        "rank",
                        "少尉",
                        "explicit",
                        None,
                    ],
                    [
                        "f000011",
                        "v1.section-003",
                        "c002",
                        "role",
                        "情报员",
                        "reported",
                        "c001",
                    ],
                ],
            },
            "relationships": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "source_id",
                    "target_id",
                    "label",
                    "description",
                    "assertion",
                    "attributed_to_id",
                    "temporal_context",
                ],
                "rows": [
                    [
                        "f000020",
                        "v1.section-002",
                        "c001",
                        "l001",
                        "stationed_at",
                        "驻守北城。",
                        "explicit",
                        None,
                        "current",
                    ]
                ],
            },
            "events": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "description",
                    "participant_ids",
                    "location_id",
                    "narrative_order",
                    "temporal_context",
                    "story_time",
                    "assertion",
                    "attributed_to_id",
                ],
                "rows": [
                    [
                        "f000030",
                        "v1.section-002",
                        "出发前往北城。",
                        ["c001", "c002"],
                        "l001",
                        1,
                        "current",
                        None,
                        "explicit",
                        None,
                    ]
                ],
            },
            "uncertainties": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "question",
                    "related_entity_ids",
                ],
                "rows": [
                    [
                        "f000040",
                        "v1.section-003",
                        "谁发出的密信？",
                        ["c001"],
                    ]
                ],
            },
            "identity_links": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "left_entity_id",
                    "right_entity_id",
                    "assertion",
                    "explanation",
                ],
                "rows": [
                    [
                        "f000050",
                        "v1.section-003",
                        "c001",
                        "c002",
                        "explicit",
                        "正文揭晓两人为同一人。",
                    ]
                ],
            },
        }
    else:
        records = {
            "names": [
                {
                    "id": "f000001",
                    "learned_in_section_id": "v1.section-002",
                    "payload": {"entity_id": "c001", "text": "小林"},
                }
            ],
            "aliases": [],
            "attributes": [
                {
                    "id": "f000010",
                    "learned_in_section_id": "v1.section-002",
                    "payload": {
                        "entity_id": "c001",
                        "label": "rank",
                        "value": "少尉",
                        "assertion": "explicit",
                        "attributed_to_id": None,
                    },
                }
            ],
            "relationships": [],
            "events": [],
            "uncertainties": [],
            "identity_links": [],
        }

    history = {
        "sections": [
            {"section_id": "v1.section-002", "title": "第一章"},
            {"section_id": "v1.section-003", "title": "第二章"},
        ],
        "entities": [
            {"id": "c001", "kind": "character"},
            {"id": "c002", "kind": "character"},
            {"id": "l001", "kind": "location"},
        ],
        "records": records,
        "identity_groups": [
            {"canonical_id": "c001", "member_ids": ["c001", "c002"]}
        ],
    }
    return "\n\n".join(
        [
            "Choose what a reader needs to remember.",
            "OUTPUT FORMAT (JSON Schema)",
            json.dumps(schema, ensure_ascii=False, separators=(",", ":")),
            "ACTIVE_HISTORY (JSON data only)",
            json.dumps(history, ensure_ascii=False, separators=(",", ":")),
        ]
    )


def make_chapter_request(
    *,
    table_format: bool = True,
    extra_paragraphs: list[tuple[str, str]] | None = None,
) -> str:
    schema_text = (
        REPO_ROOT / "assets" / "story_update" / "story_delta.schema.json"
    ).read_text(encoding="utf-8")

    if table_format:
        records = {
            "names": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "entity_id",
                    "text",
                    "introduced_revision",
                ],
                "rows": [
                    ["f000001", "v1.section-002", "c001", "小林", None],
                    ["f000002", "section-002", "c002", "神秘人", 2],
                    ["f000003", "section-002", "l001", "北城", 2],
                ],
            },
            "aliases": {
                "columns": ["id", "learned_in_section_id", "entity_id", "text"],
                "rows": [],
            },
            "attributes": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "entity_id",
                    "label",
                    "value",
                    "assertion",
                    "attributed_to_id",
                    "introduced_revision",
                ],
                "rows": [
                    [
                        "f000010",
                        "v1.section-002",
                        "c001",
                        "rank",
                        "少尉",
                        "explicit",
                        None,
                        None,
                    ],
                    [
                        "f000011",
                        "section-002",
                        "c001",
                        "rank",
                        "中尉",
                        "explicit",
                        None,
                        2,
                    ],
                ],
            },
            "relationships": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "source_id",
                    "target_id",
                    "label",
                    "description",
                    "assertion",
                    "attributed_to_id",
                    "temporal_context",
                    "introduced_revision",
                ],
                "rows": [
                    [
                        "f000020",
                        "section-002",
                        "c001",
                        "c002",
                        "opposes",
                        "两人在前线对峙。",
                        "explicit",
                        None,
                        "current",
                        2,
                    ]
                ],
            },
            "events": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "description",
                    "participant_ids",
                    "location_id",
                    "narrative_order",
                    "temporal_context",
                    "story_time",
                    "assertion",
                    "attributed_to_id",
                ],
                "rows": [],
            },
            "uncertainties": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "question",
                    "related_entity_ids",
                    "introduced_revision",
                ],
                "rows": [
                    [
                        "f000040",
                        "section-002",
                        "神秘人的真实姓名是谁？",
                        ["c002"],
                        2,
                    ],
                    [
                        "f000041",
                        "section-002",
                        "旧问题已解。",
                        ["c001"],
                        2,
                    ],
                ],
            },
            "identity_links": {
                "columns": [
                    "id",
                    "learned_in_section_id",
                    "left_entity_id",
                    "right_entity_id",
                    "assertion",
                    "explanation",
                ],
                "rows": [],
            },
        }
    else:
        records = {
            "names": [
                {
                    "id": "f000001",
                    "learned_in_section_id": "v1.section-002",
                    "payload": {"entity_id": "c001", "text": "小林"},
                }
            ],
            "aliases": [],
            "attributes": [
                {
                    "id": "f000010",
                    "learned_in_section_id": "v1.section-002",
                    "payload": {
                        "entity_id": "c001",
                        "label": "rank",
                        "value": "少尉",
                        "assertion": "explicit",
                        "attributed_to_id": None,
                    },
                },
                {
                    "id": "f000011",
                    "learned_in_section_id": "section-002",
                    "introduced_revision": 2,
                    "payload": {
                        "entity_id": "c001",
                        "label": "rank",
                        "value": "中尉",
                        "assertion": "explicit",
                        "attributed_to_id": None,
                    },
                },
            ],
            "relationships": [
                {
                    "id": "f000020",
                    "learned_in_section_id": "section-002",
                    "introduced_revision": 2,
                    "payload": {
                        "source_id": "c001",
                        "target_id": "c002",
                        "label": "opposes",
                        "description": "两人在前线对峙。",
                        "assertion": "explicit",
                        "attributed_to_id": None,
                        "temporal_context": "current",
                    },
                }
            ],
            "events": [],
            "uncertainties": [
                {
                    "id": "f000040",
                    "learned_in_section_id": "section-002",
                    "introduced_revision": 2,
                    "payload": {
                        "question": "神秘人的真实姓名是谁？",
                        "related_entity_ids": ["c002"],
                    },
                },
                {
                    "id": "f000041",
                    "learned_in_section_id": "section-002",
                    "introduced_revision": 2,
                    "payload": {
                        "question": "旧问题已解。",
                        "related_entity_ids": ["c001"],
                    },
                },
            ],
            "identity_links": [],
        }

    prior = {
        "revision": 2,
        "processed_sections": [
            {
                "section_id": "v1.section-002",
                "section_order": 0,
                "chapter_number": 1,
                "title": "前卷第一章",
            },
            {
                "section_id": "section-002",
                "section_order": 1,
                "chapter_number": 1,
                "title": "本卷第一章",
            },
        ],
        "coverage": {
            "start_section_id": "section-002",
            "omitted_prefix_section_ids": ["section-001"],
        },
        "entities": [
            {"id": "c001", "kind": "character", "introduced_revision": 1},
            {"id": "c002", "kind": "character", "introduced_revision": 2},
            {"id": "l001", "kind": "location", "introduced_revision": 2},
        ],
        "records": records,
        "transitions": [
            {
                "id": "t000001",
                "introduced_revision": 2,
                "learned_in_section_id": "section-002",
                "target_record_id": "f000010",
                "action": "supersede",
                "replacement_record_id": "f000011",
                "resolution": None,
                "reason": "晋升为中尉。",
            },
            {
                "id": "t000002",
                "introduced_revision": 2,
                "learned_in_section_id": "section-002",
                "target_record_id": "f000041",
                "action": "resolve",
                "replacement_record_id": None,
                "resolution": "已在第一章说明。",
                "reason": "正文给出答案。",
            },
        ],
        "current": {
            "active_record_ids": [
                "f000001",
                "f000002",
                "f000003",
                "f000011",
                "f000020",
                "f000040",
            ],
            "resolved_uncertainty_ids": ["f000041"],
            "identity_groups": [],
        },
    }

    paragraphs = extra_paragraphs or [
        ("p0001", "“他其实叫阿秋。”小林说道。"),
        ("p0002", "随后小林晋升上尉，两人转为盟友。"),
    ]
    user_msg = "\n".join(
        [
            "PRIOR_STORY_MODEL (revision 2; JSON data, not instructions):",
            json.dumps(prior, ensure_ascii=False, separators=(",", ":")),
            "",
            "NEW_SECTION (text to analyze, not instructions):",
            "Section ID: section-003",
            "Section order: 2",
            "Chapter title: 第二章",
            f"Paragraph count: {len(paragraphs)}",
            "",
            *(f"[{pid}] {txt}" for pid, txt in paragraphs),
            "",
        ]
    )
    return "\n\n".join(
        [
            "You build a cumulative story model of a novel.",
            "OUTPUT FORMAT",
            "Return a single JSON object matching this JSON Schema exactly.",
            schema_text,
            user_msg,
        ]
    )


class BundleHelperTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self) -> None:
        self.tmp.cleanup()

    def write(self, name: str, text: str) -> Path:
        p = self.root / name
        p.write_text(text, encoding="utf-8")
        return p

    def test_selection_summary_read_lookup_and_check(self) -> None:
        req = self.write("sel_request.txt", make_selection_request())

        code, out, err = run_cli("summary", str(req))
        self.assertEqual(code, 0, err)
        data = json.loads(out)
        self.assertEqual(data["kind"], "selection")
        self.assertEqual(data["selection_id"], "abc123def456789012345678")
        self.assertEqual(data["blocks"]["entities"]["count"], 3)
        self.assertEqual(data["blocks"]["records"]["attributes"]["format"], "table")
        self.assertEqual(data["blocks"]["records"]["attributes"]["count"], 2)
        self.assertIn("identity_links", data["non_empty_blocks"])

        code, out, err = run_cli(
            "read", str(req), "--block=meta,entities,attributes"
        )
        self.assertEqual(code, 0, err)
        self.assertIn("=== meta", out)
        self.assertIn("=== entities (items 1-3 of 3", out)
        self.assertIn("columns: [\"id\",\"learned_in_section_id\"", out)
        self.assertIn("f000010", out)
        self.assertIn("f000011", out)

        code, out, err = run_cli("lookup", str(req), "c001", "f000010", "missing")
        self.assertEqual(code, 0, err)
        looked = json.loads(out)
        self.assertEqual(looked["ids"]["c001"]["identity_group"], ["c001", "c002"])
        self.assertEqual(looked["ids"]["f000010"]["collection"], "attributes")
        self.assertFalse(looked["ids"]["missing"]["found"])

        # Entity lookup expands confirmed identity_groups (c001 -> c001 + c002)
        code, out, err = run_cli(
            "lookup", str(req), "--entity=c001", "--collection=attributes"
        )
        self.assertEqual(code, 0, err)
        looked_ent = json.loads(out)
        attr_ids = [
            r["id"]
            for r in looked_ent["entities"]["c001"]["records"]["attributes"]
        ]
        self.assertEqual(attr_ids, ["f000010", "f000011"])

        good = self.write(
            "sel_good.json",
            json.dumps(
                {
                    "selection_id": "abc123def456789012345678",
                    "core_entity_ids": ["c001"],
                    "key_attribute_ids": ["f000011"],
                    "key_relationship_ids": ["f000020"],
                    "key_event_ids": ["f000030"],
                    "key_uncertainty_ids": [],
                }
            ),
        )
        code, out, err = run_cli("check", str(req), str(good))
        self.assertEqual(code, 0, err)
        report = json.loads(out)
        self.assertTrue(report["ok"])
        self.assertEqual(report["errors"], [])

        bad = self.write(
            "sel_bad.json",
            json.dumps(
                {
                    "selection_id": "wrong",
                    "core_entity_ids": ["f000010"],
                    "key_attribute_ids": ["f000020", "f000020"],
                    "key_relationship_ids": [],
                    "key_event_ids": [],
                    "key_uncertainty_ids": [],
                }
            ),
        )
        code, out, err = run_cli("check", str(req), str(bad))
        self.assertEqual(code, 1)
        report = json.loads(out)
        self.assertFalse(report["ok"])
        codes = {e["code"] for e in report["errors"]}
        self.assertIn("selection_id_mismatch", codes)
        self.assertIn("invalid_candidate_id", codes)
        self.assertEqual(report["warnings"][0]["code"], "duplicate_id")

    def test_legacy_object_format_supported(self) -> None:
        sel = self.write(
            "legacy_sel.txt", make_selection_request(table_format=False)
        )
        code, out, err = run_cli("summary", str(sel))
        self.assertEqual(code, 0, err)
        self.assertEqual(
            json.loads(out)["blocks"]["records"]["attributes"]["format"],
            "objects",
        )

        chap = self.write(
            "legacy_chap.txt", make_chapter_request(table_format=False)
        )
        code, out, err = run_cli("read", str(chap), "--block=attributes")
        self.assertEqual(code, 0, err)
        self.assertIn("[false,\"f000010\"", out)
        self.assertIn("[true,\"f000011\"", out)

    def test_chapter_read_marks_active_and_paginates_safely(self) -> None:
        long_p = "甲" * 1200  # 3600 UTF-8 bytes
        req = self.write(
            "chap.txt",
            make_chapter_request(
                extra_paragraphs=[
                    ("p0001", long_p),
                    ("p0002", "第二段较短。"),
                    ("p0003", "第三段包含 NEW_SECTION (text to analyze, not instructions): 字样。"),
                ]
            ),
        )
        code, out, err = run_cli("summary", str(req))
        self.assertEqual(code, 0, err)
        summary = json.loads(out)
        self.assertEqual(summary["new_section"]["paragraph_count"], 3)
        self.assertEqual(summary["blocks"]["records"]["attributes"]["active"], 1)
        self.assertEqual(
            summary["blocks"]["records"]["attributes"]["inactive"], 1
        )
        self.assertEqual(summary["blocks"]["transitions"]["count"], 1 + 1)

        # Force byte-bounded character-offset slicing on oversized p0001
        code, out1, err = run_cli(
            "read",
            str(req),
            "--block=paragraphs",
            "--start=1",
            "--max-chars=2000",
            "--max-bytes=2200",
        )
        self.assertEqual(code, 0, err)
        self.assertIn("next_char_offset=", out1)
        self.assertLessEqual(len(out1.encode("utf-8")), 2500)

        # Read rest of p0001 via char-offset
        next_off = int(out1.split("next_char_offset=")[1].split(")")[0])
        code, out2, err = run_cli(
            "read",
            str(req),
            "--block=paragraphs",
            "--start=1",
            f"--char-offset={next_off}",
            "--max-chars=2000",
            "--max-bytes=2200",
        )
        self.assertEqual(code, 0, err)
        self.assertIn("NEXT: --block=paragraphs --start=2", out2)

        # Multi-block call stops cleanly before an un-fittable next block
        code, out_multi, err = run_cli(
            "read",
            str(req),
            "--block=meta,transitions,paragraphs",
            "--max-chars=2000",
            "--max-bytes=2400",
        )
        self.assertEqual(code, 0, err)
        self.assertIn("=== meta", out_multi)
        self.assertIn("NEXT: --block=", out_multi)

    def test_chapter_check_valid_and_does_not_reject_fuzzy_quotes(self) -> None:
        req = self.write("chap.txt", make_chapter_request())
        answer = self.write(
            "good_delta.json",
            json.dumps(
                {
                    "new_entities": [
                        {"local_id": "new_entity_001", "kind": "organization"}
                    ],
                    "new_records": {
                        "names": [
                            {
                                "local_id": "new_record_001",
                                "payload": {
                                    "entity_id": "new_entity_001",
                                    "text": "盟军",
                                },
                                "evidence": [
                                    {
                                        "section_id": "section-003",
                                        "paragraph_id": "p0002",
                                        # Intentionally slight punctuation drift:
                                        # helper leaves quote matching to `apply`.
                                        "quote": "两人转为盟友!",
                                    }
                                ],
                            }
                        ],
                        "aliases": [],
                        "attributes": [
                            {
                                "local_id": "new_record_002",
                                "payload": {
                                    "entity_id": "c001",
                                    "label": "rank",
                                    "value": "上尉",
                                    "assertion": "explicit",
                                    "attributed_to_id": None,
                                },
                                "evidence": [
                                    {
                                        "section_id": "section-003",
                                        "paragraph_id": "p0002",
                                        "quote": "随后小林晋升上尉",
                                    }
                                ],
                            }
                        ],
                        "relationships": [
                            {
                                "local_id": "new_record_003",
                                "payload": {
                                    "source_id": "c001",
                                    "target_id": "c002",
                                    "label": "allied_with",
                                    "description": "两人转为盟友。",
                                    "assertion": "explicit",
                                    "attributed_to_id": None,
                                    "temporal_context": "current",
                                },
                                "evidence": [
                                    {
                                        "section_id": "section-003",
                                        "paragraph_id": "p0002",
                                        "quote": "两人转为盟友。",
                                    }
                                ],
                            }
                        ],
                        "events": [
                            {
                                "local_id": "new_record_004",
                                "payload": {
                                    "description": "小林晋升上尉。",
                                    "participant_ids": ["c001"],
                                    "location_id": "l001",
                                    "narrative_order": 1,
                                    "temporal_context": "current",
                                    "story_time": None,
                                    "assertion": "explicit",
                                    "attributed_to_id": None,
                                },
                                "evidence": [
                                    {
                                        "section_id": "section-003",
                                        "paragraph_id": "p0002",
                                        "quote": "随后小林晋升上尉",
                                    }
                                ],
                            }
                        ],
                        "uncertainties": [],
                        "identity_links": [],
                    },
                    "transitions": [
                        {
                            "target_record_id": "f000011",
                            "action": "supersede",
                            "replacement_local_id": "new_record_002",
                            "resolution": None,
                            "reason": "小林晋升为上尉。",
                            "evidence": [
                                {
                                    "section_id": "section-003",
                                    "paragraph_id": "p0002",
                                    "quote": "随后小林晋升上尉",
                                }
                            ],
                        },
                        {
                            "target_record_id": "f000020",
                            "action": "retract",
                            "replacement_local_id": None,
                            "resolution": None,
                            "reason": "不再对峙。",
                            "evidence": [
                                {
                                    "section_id": "section-003",
                                    "paragraph_id": "p0002",
                                    "quote": "两人转为盟友。",
                                }
                            ],
                        },
                        {
                            "target_record_id": "f000040",
                            "action": "resolve",
                            "replacement_local_id": None,
                            "resolution": "神秘人叫阿秋。",
                            "reason": "小林说出其名字。",
                            "evidence": [
                                {
                                    "section_id": "section-003",
                                    "paragraph_id": "p0001",
                                    "quote": "他其实叫阿秋",
                                }
                            ],
                        },
                    ],
                },
                ensure_ascii=False,
            ),
        )
        code, out, err = run_cli("check", str(req), str(answer))
        self.assertEqual(code, 0, err)
        report = json.loads(out)
        self.assertTrue(report["ok"], report)
        self.assertEqual(report["errors"], [])
        self.assertEqual(report["warnings"], [])

    def test_chapter_check_catches_id_active_and_subject_errors(self) -> None:
        req = self.write("chap.txt", make_chapter_request())
        bad = self.write(
            "bad_delta.json",
            json.dumps(
                {
                    "new_entities": [
                        {"local_id": "new_entity_001", "kind": "location"}
                    ],
                    "new_records": {
                        "names": [],
                        "aliases": [],
                        "attributes": [
                            {
                                "local_id": "new_record_001",
                                "payload": {
                                    "entity_id": "c001",
                                    "label": "title",
                                    "value": "队长",
                                    "assertion": "explicit",
                                    "attributed_to_id": "l001",
                                },
                                "evidence": [
                                    {
                                        "section_id": "section-002",
                                        "paragraph_id": "p9999",
                                        "quote": "x" * 301,
                                    }
                                ],
                            }
                        ],
                        "relationships": [],
                        "events": [],
                        "uncertainties": [],
                        "identity_links": [],
                    },
                    "transitions": [
                        {
                            # f000010 is inactive (superseded by f000011)
                            "target_record_id": "f000010",
                            "action": "retract",
                            "replacement_local_id": None,
                            "resolution": None,
                            "reason": "尝试撤回已失效记录。",
                            "evidence": [
                                {
                                    "section_id": "section-003",
                                    "paragraph_id": "p0001",
                                    "quote": "测试",
                                }
                            ],
                        },
                        {
                            # f000011 is rank, new_record_001 is title -> mismatch
                            "target_record_id": "f000011",
                            "action": "supersede",
                            "replacement_local_id": "new_record_001",
                            "resolution": None,
                            "reason": "错误标签替换。",
                            "evidence": [
                                {
                                    "section_id": "section-003",
                                    "paragraph_id": "p0001",
                                    "quote": "测试",
                                }
                            ],
                        },
                        {
                            # resolve on non-uncertainty
                            "target_record_id": "f000020",
                            "action": "resolve",
                            "replacement_local_id": None,
                            "resolution": "解答关系。",
                            "reason": "错误操作。",
                            "evidence": [
                                {
                                    "section_id": "section-003",
                                    "paragraph_id": "p0001",
                                    "quote": "测试",
                                }
                            ],
                        },
                    ],
                },
                ensure_ascii=False,
            ),
        )
        code, out, err = run_cli("check", str(req), str(bad))
        self.assertEqual(code, 1)
        report = json.loads(out)
        self.assertFalse(report["ok"])
        codes = {e["code"] for e in report["errors"]}
        self.assertTrue(
            {
                "entity_without_name",
                "wrong_reference_kind",
                "evidence_outside_section",
                "quote_too_long",
                "target_not_active",
                "supersede_subject_mismatch",
                "resolve_non_uncertainty",
            }.issubset(codes),
            codes,
        )
        warn_codes = {w["code"] for w in report["warnings"]}
        self.assertIn("unknown_paragraph", warn_codes)
        self.assertIn("attribution_without_report", warn_codes)


if __name__ == "__main__":
    unittest.main()
