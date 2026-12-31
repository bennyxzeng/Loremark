import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/memory.dart';
import 'package:loremark/story_v5/passage.dart';

import '../../tool/story_v5/engine.dart';
import 'ledger_test.dart' show sample, draft;

void main() {
  Json scene(int index, String source, String summary) => {
    'section': 'v$index.section-001',
    'paragraphs': {'p0001': source},
    'names': [
      {'kind': '人物', 'ref': 'E$index', 'at': 'p0001', 'name': '信使$index'},
    ],
    'links': [],
    'scenes': [
      {
        'start': 'p0001',
        'end': 'p0001',
        'mode': '主线',
        'period': '秋天',
        'summary': summary,
        'present': ['E$index'],
      },
    ],
    'changes': [],
  };

  test('unrelated volumes do not make stock phrases outrank a rare clue', () {
    final memory = StoryMemory();
    const clue = '瓷铃骨';
    const chatter = '问起，近来，生活，如何，神情，改变，摇头，摆手，微笑，回答';
    memory.remember(scene(1, '信使1放下了$clue。', '有人寄存了一串$clue，托付给最早到站的年轻信使。'));
    final query = Passage('v999.section-001', {
      'p0001': '$chatter。你听说过$clue吗？',
    });
    for (var i = 2; i <= 520; i++) {
      memory.remember(
        scene(i, '信使$i正在第$i间仓库。', i <= 35 ? chatter : '另一码头装船卸货。'),
      );
      if (i == 35 || i == 520) {
        final bg = memory.recall(query);
        expect(jsonDecode(bg.text)['旧场'].first.first, 'v1.section-001/p0001');
        expect(bg.visible, contains('E1'));
      }
    }
  });

  test('a repeated line retrieves its scene without adding a second copy of the source', () {
    const line = '海潮转向的时候，一定要把四扇蓝色窗户全都打开';
    final memory = StoryMemory()
      ..remember(scene(1, '信使1说：「$line」。', '守塔人叮嘱信使。'));
    for (var i = 2; i <= 50; i++) {
      memory.remember(scene(i, '信使$i送信去了。', '车站冬季照常发车。'));
    }
    final bg = memory.recall(
      Passage('v51.section-001', {'p0001': '还记得这句话吗？$line！'}),
    );
    final past = jsonDecode(bg.text)['旧场'] as List;
    expect(past.first.last, '守塔人叮嘱信使。');
    expect(bg.text, isNot(contains('蓝色窗户')));
    expect(bg.visible, contains('E1'));
    expect(past.map((row) => row.first).toSet(), hasLength(past.length));
    expect(bytes(bg.text), lessThanOrEqualTo(backgroundLimit));
  });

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

  test('a late callsign and the original name can follow eight hits', () {
    final titles = [for (var i = 1; i <= 8; i++) '第$i任守灯人'];
    final names = ['林安', ...titles, '雨燕', '夜班信使'];
    final entry = scene(1, names.join('、'), '旧时的守灯人有过多个头衔。');
    entry['names'] = [
      for (final name in names)
        {'kind': '人物', 'ref': 'E1', 'name': name, 'at': 'p0001'},
    ];
    final memory = StoryMemory()..remember(entry);
    final bg = memory.recall(
      Passage('v14.section-001', {'p0001': '${titles.join("、")}。来电代号「雨燕」。'}),
    );
    final row = (jsonDecode(bg.text)['名册'] as List).single;
    expect(row[0], 'E1');
    expect(row[2], [...titles, '雨燕', '林安']);
    expect(bytes(bg.text), lessThanOrEqualTo(backgroundLimit));
  });

  test('returning aliases share a bounded allowance across actors', () {
    final memory = StoryMemory();
    final all = <String>[];
    for (var i = 1; i <= 20; i++) {
      final labels = [
        for (var j = 0; j < 24; j++)
          '船${i.toString().padLeft(2, "0")}号${j.toString().padLeft(2, "0")}',
      ];
      final entry = scene(i, labels.join('、'), '信使换乘其他船只。');
      entry['names'] = [
        for (final name in labels)
          {'kind': '人物', 'ref': 'E$i', 'name': name, 'at': 'p0001'},
      ];
      memory.remember(entry);
      all.addAll(labels);
    }
    final bg = memory.recall(
      Passage('v21.section-001', {'p0001': all.join('、')}),
    );
    final roster = jsonDecode(bg.text)['名册'] as List;
    expect(roster, hasLength(20));
    final overflow = [for (final row in roster) ...(row[2] as List).skip(8)];
    expect(overflow, isNotEmpty);
    expect(
      overflow.fold<int>(0, (n, x) => n + bytes(jsonEncode(x)) + 1),
      lessThanOrEqualTo(400),
    );
    expect(bytes(bg.text), lessThanOrEqualTo(backgroundLimit));
  });

  test('extra aliases cannot crowd a returning actor out of the roster', () {
    final memory = StoryMemory();
    for (var i = 1; i <= 40; i++) {
      final labels = [
        i == 1 ? '白塔信使' : '信使$i',
        if (i == 1) '竹',
        for (var j = 1; j <= 7; j++) '西岸第$i区第$j号送信员',
      ];
      final entry = scene(i, labels.join('，'), '信使收到了委托。');
      entry['names'] = [
        for (final name in labels)
          {'kind': '人物', 'ref': 'E$i', 'name': name, 'at': 'p0001'},
      ];
      memory.remember(entry);
    }
    final query = Passage('v41.section-001', {
      'p0001': '竹与${[for (var i = 2; i <= 40; i++) '信使$i'].join('、')}重逢。',
    });
    final bg = memory.recall(query);
    final roster = jsonDecode(bg.text)['名册'] as List;
    expect(roster, hasLength(40));
    expect(
      roster.singleWhere((row) => row.first == 'E1').last,
      containsAll(['竹', '白塔信使']),
    );
    expect(roster.any((row) => row.last.length > 2), isTrue);
    expect(bytes(bg.text), lessThanOrEqualTo(backgroundLimit));
    expect(memory.recall(query).text, bg.text);
  });

  test('a returning name can recover its sole encounter without promoting shared titles', () {
    final memory = StoryMemory();
    for (var i = 1; i <= 20; i++) {
      final entry = scene(i, '信使$i到了邮局。', '在邮局遇到一位旅客。');
      if (i <= 2) {
        entry['names'] = [
          ...rowsOf(entry, 'names'),
          {'kind': '人物', 'ref': 'E$i', 'name': '东站来客', 'at': 'p0001'},
        ];
        entry['paragraphs']['p0001'] = '东站来客信使$i到了邮局。';
      }
      memory.remember(entry);
    }
    List oldScenes(String who) {
      final bg = memory.recall(
        Passage('v21.section-001', {'p0001': '$who记起邮局的事。'}),
      );
      return jsonDecode(bg.text)['旧场'];
    }

    expect(oldScenes('信使1').first.first, 'v1.section-001/p0001');
    expect(oldScenes('东站来客').first.first, 'v14.section-001/p0001');
  });

  group('identity evidence in a crowded background', () {
    const distinction = '写信的春灯与送信的春灯只是同名。';
    const shared = ['春灯'];
    ({List<String> identities, List<String> ordinary}) recall({
      List<String> first = shared,
      List<String> second = shared,
      bool reverse = false,
      bool linked = false,
      bool anotherPair = false,
      List<String> records = const [distinction],
    }) {
      String worker(int i) => '中转员${i.toString().padLeft(2, '0')}';
      final workers = [for (var i = 3; i <= 40; i++) worker(i)];
      final labels = [
        first,
        second,
        for (final (i, name) in workers.indexed)
          [name, if (anotherPair && i < 2) '秋月'],
        if (linked) shared,
      ];
      final entry = scene(1, labels.expand((row) => row).join('、'), '大家聚在码头。');
      entry['names'] = [
        for (final (i, names) in labels.indexed)
          for (final name in names)
            {'kind': '人物', 'ref': 'E${i + 1}', 'name': name, 'at': 'p0001'},
      ];
      if (linked) {
        entry['links'] = [
          {'a': 'E41', 'b': 'E2', 'at': 'p0001'},
        ];
      }
      Json change(String who, String other, String kind, String text) => {
        'who': who,
        'other': other,
        'kind': kind,
        'text': text,
        'at': 'p0001',
        'mode': '主线',
        'period': '冬季',
        'basis': '事实',
      };
      entry['changes'] = [
        if (anotherPair) change('E3', 'E4', '身份职责', '秋月是两任船长的呼号。'),
        for (final text in records)
          change(reverse ? 'E2' : 'E1', reverse ? 'E1' : 'E2', '身份职责', text),
        for (var i = 3; i <= 40; i++)
          change('E1', 'E$i', '关系', '春灯和${worker(i)}约好轮流去下游的港口接船。'),
      ];
      final memory = StoryMemory()..remember(entry);
      final query = Passage('v2.section-001', {
        'p0001': '春灯、${workers.join("、")}${anotherPair ? "、秋月" : ""}',
      });
      final bg = memory.recall(query);
      expect(bg.visible, hasLength(40));
      expect(bytes(bg.text), lessThanOrEqualTo(backgroundLimit));
      final rows = jsonDecode(bg.text)['历次变化（按相关性，非现状）'] as List;
      expect(rows.length, lessThan(workers.length));
      expect(rows.any((r) => r.last.contains('中转员40约好')), isTrue);
      List<String> texts(String kind) => [
        for (final row in rows)
          if (row[5] == kind) row.last as String,
      ];
      return (identities: texts('身份职责'), ordinary: texts('关系'));
    }

    test('unused space preserves the ordinary facts in order', () {
      final before = recall(records: []);
      final after = recall();
      expect(after.identities, [distinction]);
      expect(after.ordinary, before.ordinary);
    });

    test('shared aliases work in either direction and in any position', () {
      for (final reverse in [false, true]) {
        for (final names in [
          ['春灯', '林枫'],
          ['林枫', '春灯'],
        ]) {
          final result = recall(
            first: names,
            second: ['沈青', '春灯'],
            reverse: reverse,
          );
          expect(result.identities, [distinction]);
        }
      }
    });

    test('count normalized aliases once per linked identity', () {
      final result = recall(first: ['春·灯'], second: ['沈青', '春灯'], linked: true);
      expect(result.identities, [distinction]);
    });

    test('unrelated duties get no priority', () {
      expect(recall(records: ['林枫指派沈青管理仓库。']).identities, isEmpty);
    });

    test('a title shared with a third identity gets no priority', () {
      // Worker E3 is also known as 中转员03.
      expect(
        recall(
          first: ['中转员03'],
          second: ['中转员03'],
          records: ['两任中转员03分属不同辖区。'],
        ).identities,
        isEmpty,
      );
    });

    test('each pair gets priority for its latest matching record', () {
      expect(
        recall(
          anotherPair: true,
          records: ['上一任春灯是写信人。', distinction, '林枫调去东站。'],
        ).identities,
        unorderedEquals([distinction, '秋月是两任船长的呼号。']),
      );
    });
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
              'end': 'p0001',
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
          'paragraphs': {
            for (var j = 1; j <= 10; j++) paragraphId(j): '两人在码头。',
          },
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
                'end': paragraphId(j),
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
