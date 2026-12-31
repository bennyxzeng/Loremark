import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/ledger.dart';
import 'package:loremark/story_v5/memory.dart';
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
  test('a name on a card locates details even without a cast credit', () {
    final p = Passage(_section, {
      'p0001': '旧相册上写着阿汀的名字。',
      'p0002': '照片里的她梳着鱼骨辫。',
      'p0003': '我这才知道，阿汀曾来过北站。',
    });
    final answer = _scene(p.last, '翻看相册后，我发现阿汀来过北站。');
    rowsOf(answer, 'scenes').single['present'] = <String>[];
    answer['names'] = [
      {'ref': 'n1', 'kind': '人物', 'name': '阿汀', 'at': p.first},
    ];
    final log = Ledger()..append(p, answer, {});
    final early = ReadingView.at(log.entries, _section, p.first);
    expect(early.names, isEmpty);
    final name = ReadingView.at(log.entries, _section, p.last).names.single;
    final locator = "${name['section']}/${name['at']}";
    expect(
      () => sceneSource(log.entries, _section, p.first, locator),
      throwsFormatException,
    );
    final window = readingWindow(log.entries, _section, 'p0002');
    expect(window['paragraphs']['p0002'], p.source['p0002']);
    expect(window['paragraphs'], isNot(contains('p0003')));
    final card = ReadingView.at(
      log.entries,
      _section,
      p.last,
    ).snapshot(entity: name['ref']);
    expect(card['scenes'], isEmpty);
    expect(jsonEncode(card), isNot(contains('鱼骨辫')));
    final source = sceneSource(log.entries, _section, p.last, locator);
    expect(source['paragraphs'], p.source);
  });

  test('a visible scene or change opens only its own original range', () {
    final records = rowsOf(_story(), 'entries');
    final window = readingWindow(records, _section, 'p0002');
    final bg = window['background'];
    final firstScene = bg['近场'].first.first as String;
    final change = bg['历次变化（按相关性，非现状）'].single.first as String;
    expect(sceneSource(records, _section, 'p0002', firstScene), {
      'section': sample.section,
      'paragraphs': {'p0001': sample.source['p0001']},
    });
    final old = sceneSource(records, _section, 'p0002', change);
    expect(old['section'], sample.section);
    expect(old['paragraphs'].keys, ['p0002', 'p0003', 'p0004']);
    expect(
      sceneSource(records, _section, 'p0002', '$_section/p0001')['paragraphs'],
      {'p0001': '又到北站。'},
    );
    final last = sceneSource(records, _section, 'p0004', '$_section/p0003');
    expect(last['paragraphs'], records.last['paragraphs']);
    expect(
      bytes(jsonEncode(last['paragraphs'])),
      lessThanOrEqualTo(sourceLimit),
    );
  });

  test('unavailable scenes and invalid reading positions cannot be opened', () {
    final records = rowsOf(_story(), 'entries');
    for (final bad in [
      '$_section/p0002', // read text in an unfinished passage
      '$_section/p0004', // unread text
      'v3.section-001/p0001',
      '$_section/p9000',
      'p0001',
      '$_section//p0001',
    ]) {
      expect(
        () => sceneSource(records, _section, 'p0003', bad),
        throwsFormatException,
      );
    }
    expect(
      () => sceneSource(records, _section, 'p0005', '$_section/p0001'),
      throwsFormatException,
    );
  });

  test('offline window excludes all generated fields of an open passage', () {
    final records = rowsOf(_story(), 'entries');
    final alternative = rowsOf(_story(ending: '目击者'), 'entries');
    // A writer can use a later revelation to pick even a literal name or
    // an earlier anchor. None of this answer belongs in the open window.
    alternative.last['names'] = [
      {'ref': 'E2', 'at': 'p0002', 'kind': '人物', 'name': '钟'},
    ];
    final window = readingWindow(records, _section, 'p0003');
    expect(window, readingWindow(alternative, _section, 'p0003'));
    expect(window['passage_complete'], isFalse);
    expect(window['paragraphs'], {'p0002': '纸上画着钟。', 'p0003': '落款是阿汀。'});
    expect(window['background']['上段末尾'], ['又到北站。']);
    expect(jsonEncode(window), isNot(contains('真凶')));
    expect(
      bytes(jsonEncode(window['background'])),
      lessThanOrEqualTo(backgroundLimit),
    );
    expect(
      bytes(jsonEncode(window['paragraphs'])),
      lessThanOrEqualTo(sourceLimit),
    );
    final done = readingWindow(records, _section, 'p0004');
    expect(done['passage_complete'], isTrue);
    expect(done['paragraphs'], records.last['paragraphs']);
    expect(done['background']['上段末尾'], ['又到北站。']);
    expect(jsonEncode(done['background']), contains('真凶'));
    expect(readSource(records, _section, 'p0003').keys, [
      'p0001',
      'p0002',
      'p0003',
    ]);
    expect(
      () => readingWindow(records, _section, 'p0005'),
      throwsFormatException,
    );
    expect(
      () => readingWindow(records, 'v1.section-003', 'p0001'),
      throwsFormatException,
    );
  });

  test(
    'finishing a passage still finds the original speaker of a repeated line',
    () {
      final log = Ledger();
      const line = '潮水向西退去的时候，把第四扇蓝窗打开。';
      for (var i = 1; i <= 14; i++) {
        final p = Passage('v$i.section-001', {
          'p0001': i == 1 || i == 14 ? line : '今天有雨。',
          if (i == 14) 'p0002': '她合上信。',
        });
        final summary = i == 1
            ? '守塔人叮嘱信使。'
            : i == 14
            ? '姑娘读完来信。'
            : '气温骤降。';
        final answer = _scene(p.last, summary);
        answer['scenes'].single['present'] = [];
        log.append(p, answer, {});
      }
      for (final at in ['p0001', 'p0002']) {
        final w = readingWindow(log.entries, 'v14.section-001', at);
        final bg = w['background'];
        expect(bg['旧场'].first.first, 'v1.section-001/p0001');
        expect(bg['上段末尾'], ['今天有雨。']);
        expect(jsonEncode(bg).contains('姑娘读完来信。'), at == 'p0002');
      }
    },
  );

  test('opening window has no background before its first passage ends', () {
    final records = rowsOf(_story(), 'entries');
    final window = readingWindow(records, sample.section, 'p0001');
    expect(window['paragraphs'], {'p0001': '北站来了一位旅客。'});
    expect((window['background'] as Map).values, everyElement(isEmpty));
  });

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
