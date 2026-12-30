import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/memory.dart';
import 'package:loremark/story_v5/passage.dart';

import '../../tool/story_v5/engine.dart';
import 'ledger_test.dart' show sample, draft;

void main() {
  test('both ends of the last change survive a crowded roster', () {
    final memory = StoryMemory()
      ..remember({
        'section': 'v1.section-001',
        'paragraphs': {'p0001': '今晨林安被调到西山天文台。'},
        'names': [
          {'kind': '人物', 'ref': 'E1', 'name': '林安', 'at': 'p0001'},
          {'kind': '组织', 'ref': 'E2', 'name': '西山天文台', 'at': 'p0001'},
          for (var i = 3; i < 30; i++)
            {'kind': '人物', 'ref': 'E$i', 'name': '旅客$i', 'at': 'p0001'},
        ],
        'links': [],
        'scenes': [],
        'changes': [
          {
            'at': 'p0001',
            'who': 'E1',
            'other': 'E2',
            'kind': '身份职责',
            'basis': '事实',
            'period': '今晨',
            'mode': '主线',
            'text': '林安被调到西山天文台。',
          },
        ],
      });
    final query = Passage('v1.section-002', {
      'p0001':
          '她和天文台的同事正在接待${[for (var i = 3; i < 30; i++) '旅客$i'].join('、')}。',
    });
    final bg = memory.recall(query);
    expect(bg.visible, containsAll(['E1', 'E2']));
    expect(jsonDecode(bg.text)['历次变化（按相关性，非现状）'].single.sublist(3, 5), [
      'E1',
      'E2',
    ]);
    expect(bytes(bg.text), lessThanOrEqualTo(backgroundLimit));
  });

  test(
    'a rare short clue recalls an anonymous actor ahead of stock phrases',
    () {
      final memory = StoryMemory();
      for (var n = 1; n <= 30; n++) {
        final first = n == 1;
        final name = first ? '戴兜帽的人' : '邮差$n';
        final text = first
            ? '在车站，戴兜帽的人托邮差送走一只青瓷鹭。'
            : '邮差$n想知道，究竟是什么样的表情，让他一直没有说话。';
        memory.remember({
          'section': 'v$n.section-001',
          'paragraphs': {'p0001': text},
          'names': [
            {'kind': '人物', 'ref': 'E$n', 'name': name, 'at': 'p0001'},
          ],
          'links': [],
          'changes': [],
          'scenes': [
            {
              'start': 'p0001',
              'period': '冬季',
              'mode': '主线',
              'summary': text,
              'present': ['E$n'],
            },
          ],
        });
      }
      final query = Passage('v31.section-001', {
        'p0001': '究竟是什么样的表情让他一直没有说话？她捡起了青瓷鹭。',
      });
      final bg = memory.recall(query);
      final data = jsonDecode(bg.text);
      expect(data['旧场'].first[3], contains('E1'));
      expect(bg.visible, contains('E1'));
      for (final scene in [...data['旧场'], ...data['近场']]) {
        expect(bg.visible, containsAll(scene[3]));
      }
    },
  );

  test(
    'hot relationships, old names and a distant scene at volumes 14 and 50',
    () {
      final memory = StoryMemory();
      final query = Passage('v51.section-002', {'p0001': '叶舟看见阿汀又拿出缺角青瓷印。'});
      for (var n = 1; n <= 50; n++) {
        memory.remember({
          'section': 'v$n.section-002',
          'paragraphs': {'p0001': '两人在码头。'},
          'names': [
            if (n == 1) ...[
              {'kind': '人物', 'ref': 'E1', 'name': '阿汀', 'at': 'p0001'},
              {'kind': '人物', 'ref': 'E2', 'name': '叶舟', 'at': 'p0001'},
            ],
            for (var j = 1; j <= 20; j++)
              {
                'kind': '人物',
                'ref': 'E${100 * n + j}',
                'name': '车站旅客$n-$j',
                'at': 'p0001',
              },
          ],
          'links': [],
          'scenes': [
            for (var j = 1; j <= 10; j++)
              {
                'present': ['E1', 'E2'],
                'start': paragraphId(j),
                'period': '冬季',
                'mode': '主线',
                'summary': n == 1 && j == 1
                    ? '阿汀把缺角青瓷印交给叶舟。'
                    : '阿汀和叶舟第$n 年第$j 次在码头搬运物资，等待下一班船。',
              },
          ],
          'changes': [
            for (var j = 1; j <= 100; j++)
              {
                'who': 'E1',
                'other': 'E2',
                'kind': '关系',
                'text': '叶舟和阿汀第$n 年第$j 次因调度发生争执。',
                'at': paragraphId(j),
                'mode': '主线',
                'basis': '事实',
                'period': '冬季',
              },
          ],
        });
        if (![1, 14, 50].contains(n)) continue;
        final bg = memory.recall(query);
        expect(bytes(bg.text), lessThanOrEqualTo(backgroundLimit));
        expect(bg.visible, containsAll(['E1', 'E2']));
        expect(bg.text, contains('缺角青瓷印'));
        expect(bg.text, contains('第$n 年第100 次'));
        expect(memory.recall(query).text, bg.text);
        if (n > 1) expect(bg.visible.length, lessThan(200));
      }
    },
  );

  test('only one correction on a rejected reply, without reading ahead', () {
    final chapters = <Json>[
      {'section_id': sample.section, 'paragraphs': sample.source},
      {
        'section_id': 'v1.section-003',
        'paragraphs': {'p0001': '秘密结局'},
      },
    ];
    final prompt = File('assets/story_v5/read.txt').readAsStringSync();
    final tasks = <Json>[];
    final archive = buildStory(chapters, prompt, (task) {
      tasks.add(task);
      if (tasks.length == 1) return {...draft(), 'scenes': []};
      if (tasks.length == 2) return draft();
      return {
        'names': [],
        'links': [],
        'changes': [],
        'scenes': [
          {
            'end': 'p0001',
            'period': '春',
            'mode': '主线',
            'summary': '结局',
            'present': ['E1'],
          },
        ],
      };
    });
    expect(tasks, hasLength(3));
    expect(tasks[1]['id'], endsWith('.repair'));
    expect(archive['repairs'], hasLength(1));
    for (final task in tasks.take(2)) {
      expect(task['request'], isNot(contains('秘密结局')));
      expect(
        bytes(task['request']) +
            bytes(jsonEncode(task['schema'])) +
            4096 +
            outputReserve,
        lessThanOrEqualTo(contextLimit),
      );
    }
    expect(tasks.last['request'], contains('阿汀'));
    var calls = 0;
    expect(
      () => buildStory(chapters, prompt, (_) {
        calls++;
        return {};
      }),
      throwsFormatException,
    );
    expect(calls, 2);
  });
}
