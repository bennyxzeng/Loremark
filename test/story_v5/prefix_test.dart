import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/ledger.dart';
import 'package:loremark/story_v5/passage.dart';

import '../../tool/story_v5/archive.dart';
import '../../tool/story_v5/engine.dart';
import 'ledger_test.dart' show sample, draft;

const _section = 'v2.section-010';

Json _story({String ending = '真凶'}) {
  final log = Ledger()..append(sample, draft(), {});
  final a = Passage(_section, {'p0001': '又到北站。'});
  final b = Passage(_section, {
    'p0002': '纸上画着钟。',
    'p0003': '落款是阿汀。',
    'p0004': '阿汀是$ending。',
  });
  log.append(a, _scene(a.last, '北站'), {'E1'});
  log.append(
    b,
    {
      ..._scene(b.last, ending),
      'names': [
        {'ref': 'E1', 'at': 'p0004', 'kind': '人物', 'name': ending},
      ],
    },
    {'E1'},
  );
  return storyArchive(log.entries, [
    {'passage': a.id, 'reason': '上次错误'},
    {'passage': b.id, 'reason': '末尾的$ending'},
  ]);
}

Json _scene(String end, String text) => {
  'names': [],
  'changes': [],
  'links': [],
  'scenes': [
    {
      'mode': '主线',
      'period': '今日',
      'present': ['E1'],
      'summary': text,
      'end': end,
    },
  ],
};

void main() {
  test('unread variants cannot influence the fork, request or result', () {
    List<String> resume(String ending) {
      final story = _story(ending: ending);
      final raw = jsonEncode(story);
      final fork = readerPrefix(story, _section, 'p0003');
      expect(jsonEncode(story), raw);
      expect(fork.base['repairs'].single['reason'], '上次错误');
      expect(fork.pending!['paragraphs'].keys, ['p0002', 'p0003']);
      final tasks = <Json>[];
      final branch = buildStory([fork.pending!], '顺读', (task) {
        tasks.add(task);
        return _scene('p0003', '阿汀在纸上落款。');
      }, base: fork.base);
      expect(tasks, hasLength(1));
      expect(tasks.single['id'], '$_section.p0002-p0003');
      final entries = rowsOf(branch, 'entries');
      expect(readSource(entries, _section, 'p0003').length, 3);
      expect(
        () => ReadingView.at(entries, _section, 'p0004'),
        throwsFormatException,
      );
      expect(
        ReadingView.at(entries, _section, 'p0003').scenes.last['summary'],
        '阿汀在纸上落款。',
      );
      final values = [
        fork.base,
        fork.pending,
        tasks,
        branch,
      ].map(jsonEncode).toList();
      expect(values.join(), isNot(contains(ending)));
      return values;
    }

    expect(resume('真凶'), resume('目击者'));
  });

  test('first passage, exact boundary and unknown paragraph', () {
    final story = _story();
    final first = readerPrefix(story, sample.section, 'p0001');
    expect(first.base['entries'], isEmpty);
    expect(first.base['repairs'], isEmpty);
    expect(first.pending!['paragraphs'], {'p0001': '北站来了一位旅客。'});
    final before = readerPrefix(story, _section, 'p0001');
    expect(before.base['entries'], hasLength(2));
    expect(before.pending, isNull);
    expect(jsonEncode(before.base), isNot(contains('真凶')));
    final complete = readerPrefix(story, _section, 'p0004');
    expect(complete.base, story);
    expect(complete.pending, isNull);
    expect(() => readerPrefix(story, _section, 'p0005'), throwsFormatException);
    expect(
      () => readerPrefix(story, 'v1.section-003', 'p0001'),
      throwsFormatException,
    );
  });

  test('same-section gaps and overlaps stop before any request', () {
    final fork = readerPrefix(_story(), _section, 'p0003');
    var sent = 0;
    for (final at in ['p0001', 'p0003']) {
      expect(
        () => buildStory(
          [
            {
              'section_id': _section,
              'paragraphs': {at: '错误边界'},
            },
          ],
          '顺读',
          (task) {
            sent++;
            return {};
          },
          base: fork.base,
        ),
        throwsFormatException,
      );
    }
    expect(sent, 0);
  });
}
