import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/compact_codec.dart';
import 'package:loremark/story_v3/series_merge.dart';
import 'package:loremark/story_v3/series_model.dart';

import 'context_fixture.dart';

void main() {
  test(
    'exact reversible columns including two citations and nested id lists',
    () {
      final wire = compact({
        'new_entities': [
          ['e1', 'character'],
        ],
        'names': [
          ['n1', 'e1', '七', null, ...tail],
        ],
        'aliases': [
          ['a1', 'e1', '星', ...tail],
        ],
        'disambiguators': [
          ['d1', 'e1', '主角', ...tail],
        ],
        'identity_links': [
          ['link1', 'e1', 'c001', 'p0005', ...tail],
        ],
        'state_slots': [
          [
            's1',
            'e1',
            'active_goal',
            '寻找',
            ['c001', 'g001'],
            ...tail,
          ],
        ],
        'core_traits': [
          ['k1', 'e1', '魔法', ...tail],
        ],
        'relationships': [
          ['r1', 'e1', 'c001', 'hierarchy', '师徒', '拜师', [], ...tail],
        ],
        'scenes': [
          [
            'b1',
            1,
            'p0004',
            'p0005',
            ['c001', 'e1'],
            null,
            '情报',
            'closed',
            ['红书', '海洋'],
            'reported',
            'c001',
            'hypothetical',
            [
              ['p0004', '☀️ 《书名》 "笔记"'],
              ['p0005', quote],
            ],
          ],
        ],
        'mysteries': [
          [
            'm1',
            '还会归来吗？',
            ['c001'],
            ...tail,
          ],
        ],
        'transitions': [
          ['u1', 'update_clue', 'm1', null, '新线索', ...tail],
        ],
      });
      final expanded = decodeChapter(wire, section);
      expect(expanded['scenes'][0]['evidence'][1], {
        'paragraph_id': 'p0005',
        'section_id': section,
        'quote': quote,
      });
      expect(encodeChapter(expanded, section), wire);
      expect(
        decodeChapter(encodeChapter(expanded, section), section),
        expanded,
      );
      expect(
        () => encodeChapter(expanded, 'v2.section-001'),
        throwsFormatException,
      );
      expanded['names'][0]['extra'] = 'lost';
      expect(() => encodeChapter(expanded, section), throwsFormatException);
    },
  );
  test('reject malformed cells, evidence and unknown fields', () {
    for (final invalid in [
      compact()..remove('scenes'),
      compact({'old_format': []}),
      compact({
        'names': [[]],
      }),
      compact({
        'aliases': [
          [
            'a',
            'e',
            'A',
            'explicit',
            null,
            'current',
            ['p0005', 'one'],
          ],
        ],
      }),
      compact({
        'aliases': [
          ['a', 'e', 'A', 'explicit', null, 'current', []],
        ],
      }),
      compact({
        'aliases': [
          [
            'a',
            'e',
            'A',
            'explicit',
            null,
            'current',
            [
              [1, 'quote'],
            ],
          ],
        ],
      }),
      compact({
        'state_slots': [
          [
            's',
            'e',
            'location',
            'here',
            [1],
            ...tail,
          ],
        ],
      }),
      compact({
        'new_entities': [
          ['e', 'character', false],
        ],
      }),
    ]) {
      expect(() => decodeChapter(invalid, section), throwsFormatException);
    }
  });
  test(
    'prompt example merges verbatim, rejects empty string in related ids',
    () {
      final prompt = storyPrompt('update_chapter_v3');
      final wire = jsonDecode(
        prompt.split('\n').singleWhere((s) => s.startsWith('{')),
      ) as V3Json;
      final raw = RegExp('假设 p0001 是「([^」]+)」').firstMatch(prompt)![1]!;
      final d = decodeChapter(wire, section);
      expect(encodeChapter(d, section), wire);
      final merged = mergeChapter(
        sections: [],
        sectionId: section,
        paragraphs: {'p0001': raw},
        draft: d,
        visibleIds: {},
      );
      expect(merged.repairs, isEmpty);
      expect(v3Rows(d, 'mysteries').map((r) => r['question']), [
        '门外是谁？',
        '来客为何敲门？',
      ]);
      expect(wire['state_slots'][0][4], isEmpty);
      for (final bad in ['', null, '[]']) {
        wire['state_slots'][0][4] = bad;
        expect(() => decodeChapter(wire, section), throwsFormatException);
      }
    },
  );

  test('schema positions and prompts match wire protocol', () {
    V3Json schema(String name) => jsonDecode(
      File('assets/story_v3/$name.schema.json').readAsStringSync(),
    );
    final chapter = schema('chapter_delta_v3');
    expect(chapter['required'], v3DraftTables);
    for (final table in v3DraftTables) {
      final items = chapter['properties'][table]['items'];
      expect(
        v3Rows(items, 'prefixItems').map((c) => c['title']),
        chapterColumns[table],
      );
      expect(items['minItems'], chapterColumns[table]!.length);
      expect(items['items'], false);
    }
    expect(schema('briefing_v3')['required'], v3BriefingKeys);
    expect(schema('reconcile_v3')['required'], ['decisions']);
    final prompt = storyPrompt('update_chapter_v3');
    for (final key in [
      ...SlotKey.values.map((s) => s.key),
      ...TemporalContext.values.map((s) => s.name),
      '独立 ID',
      'hierarchy',
      'update_clue',
      '禁止 supersede',
      'temporal_context 一律填 current',
      '不得直接追加第二条',
    ]) {
      expect(prompt, contains(key));
    }
    expect(prompt, isNot(contains('rank')));
  });
}
