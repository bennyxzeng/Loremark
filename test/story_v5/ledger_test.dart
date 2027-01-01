import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v5/ledger.dart';
import 'package:loremark/story_v5/passage.dart';
import 'package:loremark/story_v5/series_model.dart';

final sample = Passage('v1.section-002', {
  'p0001': '北站来了一位旅客。',
  'p0002': '阿汀失踪了。',
  'p0003': '那位旅客就是阿汀。',
  'p0004': '她拾起了一把绿伞。',
});

Json draft() => {
  'names': [
    {'ref': 'n2', 'kind': '人物', 'name': '阿汀', 'at': 'p0002'},
    {'ref': 'n1', 'kind': '人物', 'name': '旅客', 'at': 'p0001'},
  ],
  'links': [
    {'a': 'n1', 'b': 'n2', 'at': 'p0003', 'quote': '旅客就是阿汀'},
  ],
  'scenes': [
    {
      'period': '北站',
      'mode': '主线',
      'present': ['n1'],
      'end': 'p0001',
      'summary': '拿绿伞的旅客来了。',
    },
    {
      'period': '北站',
      'mode': '主线',
      'present': ['n2'],
      'end': 'p0004',
      'summary': '阿汀拾伞。',
    },
  ],
  'changes': [
    {
      'who': 'n2',
      'other': null,
      'kind': '安危',
      'basis': '转述',
      'text': '有人以为阿汀失踪，其实她就在北站。',
      'at': 'p0002',
      'quote': '阿汀失踪了',
    },
  ],
};

void main() {
  test('card pages keep the current identity when opening older evidence', () {
    final log = Ledger();
    for (var v = 1; v <= 14; v++) {
      final p = Passage('v$v.section-002', sample.source);
      final a = draft();
      if (v != 14) a['links'] = <Json>[];
      if (v > 1) {
        a['names'] = <Json>[];
        a['scenes'][0]['present'] = ['E1'];
        a['scenes'][1]['present'] = ['E2'];
        a['changes'][0]['who'] = 'E2';
      }
      if (v == 14) {
        a['links'][0]['a'] = 'E1';
        a['links'][0]['b'] = 'E2';
      }
      a['scenes'][0]['summary'] = '旅客第$v次到访。${'灯🌙"\n' * 210}';
      log.append(p, a, {'E1', 'E2'});
    }
    const last = 'v14.section-002';
    final before = ReadingView.at(log.entries, last, 'p0003');
    expect(jsonEncode(before.cardPage('E1')), isNot(contains('阿汀')));
    expect(before.cardPage('E3'), {'records': [], 'next': null});
    final view = ReadingView.at(log.entries, last, 'p0004');
    final items = <Json>[];
    int? offset = 0;
    var count = 0;
    while (offset != null) {
      final page = view.cardPage('E2', offset: offset);
      expect(view.cardPage('E1', offset: offset), page);
      expect(bytes(jsonEncode(page)), lessThanOrEqualTo(backgroundLimit));
      items.addAll(rowsOf(page, 'records'));
      offset = page['next'];
      if (offset != null) expect(offset, items.length);
      expect(++count, lessThan(50));
    }
    expect(count, greaterThan(1));
    expect(items.first['section'], last);
    expect(items.last['section'], sample.section);
    final full = view.snapshot(entity: 'E1');
    for (final table in full.keys) {
      final restored = [
        for (final item in items.reversed)
          if (item['table'] == table) ({...item}..remove('table')),
      ];
      expect(restored, full[table]);
    }
    expect(() => view.cardPage('E1', offset: -1), throwsFormatException);
    expect(
      () => view.cardPage('E1', offset: items.length),
      throwsFormatException,
    );
  });

  test(
    'an oversized card record returns its locator, never a clipped claim',
    () {
      final a = draft();
      a['scenes'][0]['summary'] = '他离开了。' * 1000;
      final log = Ledger()..append(sample, a, {});
      final view = ReadingView.at(log.entries, sample.section, sample.last);
      final page = view.cardPage('E1');
      expect(bytes(jsonEncode(page)), lessThanOrEqualTo(backgroundLimit));
      final ref = rowsOf(
        page,
        'records',
      ).singleWhere((r) => r['source_only'] == true);
      expect(ref, {
        'table': 'scenes',
        'section': sample.section,
        'at': 'p0001',
        'source_only': true,
      });
      expect(page['next'], isNull);
      expect(
        sceneSource(
          log.entries,
          sample.section,
          sample.last,
          "${ref['section']}/${ref['at']}",
        )['paragraphs'],
        {'p0001': sample.source['p0001']},
      );
      expect(
        view.snapshot(entity: 'E1')['scenes'][0]['summary'],
        a['scenes'][0]['summary'],
      );
    },
  );

  test('the same literal can be a person, place or group until revealed', () {
    final snapshots = <String>{};
    for (final kind in kinds) {
      final p = Passage('v1.section-002', {
        'p0001': '纸上只写了北辰。',
        'p0002': '他不明白那是什么。',
        'p0003': '北辰指的是$kind。',
      });
      final log = Ledger()
        ..append(p, {
          'names': [
            {'ref': 'n1', 'kind': kind, 'at': 'p0001', 'name': '北辰'},
          ],
          'links': [],
          'scenes': [
            {
              'mode': '主线',
              'period': '冬',
              'end': 'p0003',
              'summary': '谜底是$kind。',
              'present': [],
            },
          ],
          'changes': [],
        }, {});
      final before = ReadingView.at(log.entries, p.section, 'p0002');
      snapshots.add(jsonEncode(before.snapshot(entity: 'E1')));
      expect(before.names, isEmpty);
      expect(
        ReadingView.at(log.entries, p.section, p.last).names.single['kind'],
        kind,
      );
    }
    expect(snapshots, hasLength(1));
  });

  test('identical openings cannot expose a second ID for an impostor', () {
    final openings = <String>{}, endings = <String>{};
    for (final fake in [false, true]) {
      final log = Ledger()..append(sample, draft(), {});
      final p = Passage('v2.section-001', {
        'p0001': '阿汀推门进来。',
        'p0002': '值夜人请她出示证件。',
        'p0003': fake ? '证件是假的，来人冒用了阿汀的名字。' : '核验通过。就是她本人。',
      });
      log.append(
        p,
        {
          'names': [
            if (fake) {'ref': 'n1', 'kind': '人物', 'name': '阿汀', 'at': p.first},
            {'ref': 'n2', 'kind': '人物', 'name': '值夜人', 'at': 'p0002'},
          ],
          'links': [],
          'scenes': [
            {
              ...rowsOf(draft(), 'scenes').first,
              'present': [fake ? 'n1' : 'E1', 'n2'],
              'end': p.last,
              'summary': p.source[p.last],
            },
          ],
          'changes': [],
        },
        {'E1'},
      );
      ReadingView view(String at) => ReadingView.at(log.entries, p.section, at);
      for (final at in [p.first, 'p0002']) {
        final earlier = view(at);
        expect(earlier.snapshot(entity: 'E3')['names'], isEmpty);
        expect(earlier.names, hasLength(2));
        openings.add(jsonEncode(earlier.snapshot()));
      }
      final end = view(p.last);
      expect(
        end.names.where((n) => n['name'] == '阿汀'),
        hasLength(fake ? 2 : 1),
      );
      endings.add(jsonEncode(end.snapshot()));
      expect(jsonEncode(view(p.first).snapshot()), openings.first);
    }
    expect(openings, hasLength(1));
    expect(endings, hasLength(2));
  });

  test('qualified paragraph IDs are local only to the exact input section', () {
    for (final separator in ['/', '.']) {
      final answer = draft();
      for (final key in answer.keys) {
        final field = key == 'scenes' ? 'end' : 'at';
        for (final row in rowsOf(answer, key)) {
          row[field] = '${sample.section}$separator${row[field]}';
        }
      }
      final saved = jsonEncode(answer);
      expect(
        Ledger().append(sample, answer, {}),
        Ledger().append(sample, draft(), {}),
      );
      expect(jsonEncode(answer), saved);
    }
    final answer = draft();
    for (final bad in [
      'v2.section-002/p0003',
      'v1.section-002/p0099',
      'x/p0003',
      'v2.section-002.p0003',
      'v1.section-002.p0099',
      'v1.section-002.p0004', // Real ID, wrong evidence for this quote.
      'v1.section-002.p0001-p0003',
      'v1.section-002..p0003',
      'v1.section-0020.p0003',
    ]) {
      answer['links'][0]['at'] = bad;
      expect(() => Ledger().append(sample, answer, {}), throwsFormatException);
    }
  });

  test('a shared ref cannot silently reveal an alias mid-passage', () {
    final answer = draft();
    answer['names'][0]['ref'] = 'n1';
    answer['scenes'][1]['present'] = ['n1'];
    answer['changes'][0]['who'] = 'n1';
    answer['links'] = [];
    final log = Ledger()..append(sample, answer, {});
    final later = Passage('v2.section-001', {
      'p0001': '捡到一张林茵的名片。',
      'p0002': '林茵就是那位旅客。',
    });
    log.append(
      later,
      {
        'names': [
          {'ref': 'E1', 'kind': '人物', 'name': '林茵', 'at': 'p0001'},
        ],
        'links': [],
        'scenes': [
          {
            ...answer['scenes'][0] as Json,
            'end': 'p0002',
            'present': ['E1'],
          },
        ],
        'changes': [],
      },
      {'E1'},
    );
    List<String> labels(Passage p, String at) => ReadingView.at(
      log.entries,
      p.section,
      at,
    ).names.map((row) => row['name'] as String).toList();
    expect(labels(sample, 'p0002'), isEmpty);
    expect(labels(sample, sample.last), ['旅客', '阿汀']);
    expect(labels(later, later.first), ['旅客', '阿汀']);
    expect(labels(later, later.last), ['旅客', '阿汀', '林茵']);
    expect(labels(sample, 'p0002'), isEmpty);
  });

  test('changes follow paragraph order, retaining ties and the raw draft', () {
    final answer = draft();
    final change = answer['changes'].single as Json;
    answer['changes'] = [
      {...change, 'at': 'p0004', 'quote': '绿伞', 'text': '拿伞'},
      for (var i = 0; i < 50; i++) {...change, 'text': '记录$i'},
      {...change, 'at': 'p0001', 'quote': '旅客', 'text': '进站', 'who': 'n1'},
    ];
    final raw = jsonEncode(answer);
    final log = Ledger()..append(sample, answer, {});
    final view = ReadingView.at(log.entries, sample.section, sample.last);
    expect(view.updates.map((r) => r['text']), [
      '进站',
      for (var i = 0; i < 50; i++) '记录$i',
      '拿伞',
    ]);
    expect(jsonEncode(answer), raw);
  });

  test('literal identity is reversible, even when an early summary leaks', () {
    final log = Ledger();
    final raw = draft(), original = jsonEncode(raw);
    log.append(sample, raw, {});
    expect(jsonEncode(raw), original);
    Json card(int n, String id) => ReadingView.at(
      log.entries,
      sample.section,
      paragraphId(n),
    ).snapshot(entity: id);
    expect(jsonEncode(card(1, 'E1')), isNot(contains('阿汀')));
    expect(card(1, 'E2')['names'], isEmpty);
    final before = card(2, 'E2');
    expect(before['names'], isEmpty);
    expect(jsonEncode(before), isNot(contains('北站')));
    expect(card(3, 'E1')['names'], isEmpty);
    expect(card(3, 'E1')['links'], isEmpty);
    expect(jsonEncode(card(3, 'E1')), isNot(contains('绿伞')));
    expect(card(4, 'E1')['names'], hasLength(2));
    expect(card(4, 'E1')['links'].single['at'], 'p0003');
    expect(card(4, 'E1'), card(4, 'E2'));
    expect(card(4, 'E1')['scenes'].first['start'], 'p0001');
    expect(card(4, 'E1')['scenes'].last['start'], 'p0002');
    expect(card(4, 'E1')['changes'].single['basis'], '转述');
    expect(card(2, 'E2'), before);
    expect(readSource(log.entries, sample.section, 'p0002').keys, [
      'p0001',
      'p0002',
    ]);
    expect(() => card(5, 'E1'), throwsFormatException);
  });

  test(
    'invalid citation, missing scene, premature or unknown links are atomic',
    () {
      final log = Ledger();
      for (final corrupt in <void Function(Json)>[
        (r) => r['links'][0]['quote'] = '她就是阿汀',
        (r) => r['links'][0] = {
          'a': 'n1',
          'b': 'n2',
          'at': 'p0001',
          'quote': '旅客',
        },
        (r) => r['scenes'].removeLast(),
        (r) => r['changes'][0]['who'] = 'E1',
        (r) => r['names'][0]['name'] = '旅客',
        (r) => r['changes'][0]['quote'] = '阿汀过世了',
      ]) {
        final answer = jsonDecode(jsonEncode(draft())) as Json;
        corrupt(answer);
        expect(() => log.append(sample, answer, {}), throwsFormatException);
        expect(log.entries, isEmpty);
      }
      expect(log.append(sample, draft(), {})['names'].first['ref'], 'E1');
    },
  );

  test(
    'backfill leaves a later report intact, only visible IDs are writable',
    () {
      final log = Ledger()..append(sample, draft(), {});
      final p = Passage('v2.section-002', {'p0001': '三年前阿汀任北站站长。'});
      final a = <String, dynamic>{
        'names': [],
        'links': [],
        'scenes': [
          {
            'period': '三年前',
            'mode': '倒叙',
            'present': ['E1'],
            'end': 'p0001',
            'summary': '阿汀任站长。',
          },
        ],
        'changes': [
          {
            'who': 'E1',
            'other': null,
            'kind': '身份职责',
            'basis': '事实',
            'text': '任站长',
            'at': 'p0001',
            'quote': '任北站站长',
          },
        ],
      };
      expect(() => log.append(p, a, {}), throwsFormatException);
      log.append(p, a, {'E1'});
      final card = ReadingView.at(
        log.entries,
        p.section,
        p.last,
      ).snapshot(entity: 'E2');
      expect(card['changes'], hasLength(2));
      expect(card['changes'].last['mode'], '倒叙');
      expect(card['changes'].first['basis'], '转述');
      expect(
        jsonEncode(
          ReadingView.at(log.entries, sample.section, sample.last).snapshot(),
        ),
        isNot(contains('站长')),
      );
    },
  );
}
