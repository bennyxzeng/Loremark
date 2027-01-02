import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/ask_v5/evidence.dart';
import 'package:loremark/ask_v5/snapshot.dart';
import 'package:loremark/ask_v5/turn.dart';
import 'package:loremark/story_v5/ledger.dart';
import 'package:loremark/story_v5/passage.dart';
import 'package:loremark/story_v5/series_model.dart';

import '../story_v5/ledger_test.dart' show sample, draft;

const s = 'v1.section-002';
const t = 'v2.section-002';
const u = 'v3.section-002';
const a = '$s/p0002';
const b = '$t/p0001';
List<Json> book({String secret = '失踪'}) {
  final log = Ledger()..append(Passage(s, {...sample.source}), draft(), {});
  for (final id in [t, u]) {
    final p = Passage(id, {
      'p0001': '旅行开始。',
      'p0002': '他$secret了。',
      'p0003': '$secret。',
    });
    log.append(p, {
      'names': [
        {'ref': 'n1', 'name': secret, 'kind': '人物', 'at': 'p0002'},
      ],
      'links': [],
      'scenes': [
        {
          'mode': '主线',
          'period': '次日',
          'present': ['n1'],
          'summary': '绝密$secret',
          'end': 'p0003',
        },
      ],
      'changes': [],
    }, {});
  }
  return log.entries;
}

AskSnapshot cut({
  String section = t,
  String at = 'p0001',
  List<Json>? entries,
  Set<int> volumes = const {1, 2, 3},
  String? xhtml,
}) => AskSnapshot.at(
  sourceId: 'edition',
  entries: entries ?? book(),
  section: section,
  at: at,
  volumes: volumes,
  xhtml: xhtml,
);
AskTurn ask(AskSnapshot snap, [List<Json> history = const []]) => AskTurn(
  snapshot: snap,
  question: '旅客呢？',
  instructions: '读书',
  history: history,
);
Json finish(AskTurn turn, String answer) =>
    turn.accept({'answer': answer, 'actions': []})['result'];
Json read(List<String> specs) => {'read_ranges': specs};
Json search(List<String> words, {int? volume}) => {
  'find_text': words,
  'volume': ?volume,
};
Json searchStep(String word) => {
  'actions': [
    search([word]),
  ],
  'answer': '',
};

void main() {
  test(
    'short lines keep the page budget without losing the cursor or lookup',
    () {
      final snap = AskSnapshot.at(
        sourceId: 'dialogue',
        entries: [],
        volumes: {1},
        section: s,
        at: 'p1000',
        unannotated: [
          {
            'section_id': s,
            'paragraphs': {for (var i = 1; i <= 1000; i++) paragraphId(i): '嗯'},
          },
        ],
      );
      expect(snap.page.keys.last, '$s/p1000');
      expect(bytes(jsonEncode(snap.page)), lessThanOrEqualTo(15000));
      expect(snap.coverage['unindexed_before_page'].first, '$s/p0001');
      final turn = ask(snap);
      expect(turn.request['final_only'], false);
      expect(
        turn.accept({
          'actions': [
            read([a]),
          ],
          'answer': '',
        })['prompt'],
        contains(a),
      );
      expect(finish(turn, '读到了[$a]')['citations'], contains(a));
    },
  );

  test('mutating future prose, annotations, and later volumes leaves bytes unchanged', () {
    final changed = book(secret: '别的结局')..removeLast();
    changed[1]['links'] = [
      {'a': 'E1', 'b': 'E7', 'at': 'p0001'},
    ];
    changed[1]['changes'] = [
      {'quote': 'forbidden'},
    ];
    final first = ask(cut()), other = ask(cut(entries: changed));
    expect(first.request, other.request);
    expect(first.request['prompt'], isNot(contains('绝密')));
    expect(first.accept(searchStep('他')), other.accept(searchStep('他')));
    expect(finish(first, '答[$b][$t/p0002]'), finish(other, '答[$b][$t/p0002]'));
    expect(cut(at: 'p0002').names, isNot(contains('失踪')));
    expect(cut(at: 'p0003').names, contains('失踪'));
  });

  test('published snapshot cannot change after construction', () {
    final entries = book();
    final snapshot = cut(entries: entries);
    entries.first['names'].clear();
    entries.first['paragraphs']['p0001'] = '改动';
    expect(snapshot.names, contains('旅客'));
    expect(snapshot.text['$s/p0001'], isNot('改动'));
    expect(() => snapshot.text.clear(), throwsUnsupportedError);
  });

  test(
    'rollback clips the entire history suffix, even after a later safe turn',
    () {
      final early = finish(ask(cut()), '同页[$b]')['history_entry'] as Json;
      final late = finish(ask(cut(at: 'p0002')), '泄漏')['history_entry'] as Json;
      final back = ask(cut(), [early, late, early]);
      expect(back.request, ask(cut(), [early]).request);
      expect(back.request['prompt'], isNot(contains('泄漏')));
      expect(early['answer'], '同页');
      for (final invalid in [
        {...early, 'source': 'other'},
        {
          ...early,
          'volumes': [1, 2, 4],
        },
        {...early, 'source': null},
      ]) {
        expect(ask(cut(), [invalid, early]).request, ask(cut()).request);
      }
    },
  );

  test('lost volumes also revoke dependent summaries, scenes and history', () {
    final snap = cut(section: u, at: 'p0003', volumes: {1, 3});
    expect(snap.volumes, [1, 3]);
    expect(snap.coverage['ledger_through'], '$s/p0004');
    expect(snap.scene('$u/p0001'), isNull);
    expect(snap.scene(a), isNotNull);
    expect(snap.text, contains('$u/p0003'));
    expect(jsonEncode(ask(snap).request), isNot(contains('绝密')));
    expect(Evidence(snap).query(search(['旅行'], volume: 2))['raw'], isEmpty);
    final old = finish(ask(cut(section: u)), '不可见')['history_entry'];
    expect(snap.historyPrefix([old]), isEmpty);
    final missing = book()..removeAt(1);
    expect(
      cut(section: u, at: 'p0003', entries: missing).coverage['ledger_through'],
      '$s/p0004',
    );
  });

  test('never guess a missing position or accept corrupt order', () {
    expect(() => cut(at: 'p0004'), throwsFormatException);
    expect(() => cut(section: 'v4.section-001'), throwsFormatException);
    expect(() => cut(volumes: {1}), throwsFormatException);
    expect(
      () => cut(entries: book()..insert(1, book().first)),
      throwsFormatException,
    );
    expect(
      () => cut(entries: book()..first['paragraphs'].remove('p0002')),
      throwsFormatException,
    );
  });

  test(
    'EPUB aligned by prefix, mismatches fall back to the verified original',
    () {
      const x = '<html><body><p>旅行开始。</p><p>后文</p></body></html>';
      expect(cut(xhtml: x).coverage['page'], 'exact');
      final wrong = cut(xhtml: x.replaceAll('旅行', '泄漏'));
      expect(wrong.coverage['page'], 'paragraph_only');
      expect(wrong.page, {b: '旅行开始。'});
      expect(cut(xhtml: 'broken').page, wrong.page);
    },
  );

  test('raw-only chapters and unindexed gap are still searchable', () {
    final snap = AskSnapshot.at(
      sourceId: 'raw',
      entries: [],
      volumes: {1},
      section: s,
      at: 'p0060',
      unannotated: [
        {
          'section_id': s,
          'paragraphs': {
            for (var i = 1; i <= 62; i++) paragraphId(i): '车站$i ${'甲' * 100}',
          },
        },
      ],
    );
    expect(snap.coverage['ledger_through'], isNull);
    expect(snap.coverage['unindexed_before_page'].first, '$s/p0001');
    expect(snap.page.keys.last, '$s/p0060');
    expect(snap.names, isEmpty);
    expect(ask(snap).request['prompt'], isNot(contains('车站61 ')));
    final ev = Evidence(snap);
    final result = ev.query(read(['$s/p0001-p0050', '$s/p0002-p0005']));
    expect(result['notes'].join(), contains('41'));
    expect(result['raw'].length, lessThanOrEqualTo(41));
    expect(bytes(jsonEncode(result['raw'])), lessThanOrEqualTo(10000));
    expect(ev.query(search(['车站60']))['raw'], isEmpty);
  });

  test('different keywords outrank recency, ties favor recent and only 14 are returned', () {
    final snap = AskSnapshot.at(
      sourceId: 'raw',
      entries: [],
      volumes: {1, 2},
      section: t,
      at: 'p0001',
      unannotated: [
        {
          'section_id': s,
          'paragraphs': {
            for (var i = 1; i <= 20; i++) paragraphId(i): i == 1 ? '雨伞和花' : '花',
          },
        },
        {
          'section_id': t,
          'paragraphs': {'p0001': '风'},
        },
      ],
    );
    final ev = Evidence(snap);
    final result = ev.query(search(['花', '伞']));
    expect(result['raw'].length, 14);
    expect(result['raw'].keys.take(2), ['$s/p0001', '$s/p0020']);
    expect(ev.query(search(['伞', '花']))['notes'].join(), contains('重复'));
  });

  test(
    'scene expansion, overlapping ranges and strict malformed tool handling',
    () {
      final ev = Evidence(cut());
      for (final misuse in [
        {'path': '/tmp'},
        {
          ...search(['她']),
          'at': 'p9999',
        },
        search(['a', 'a']),
        read(['$s/p0002-p0001']),
      ]) {
        expect(ev.query(misuse)['raw'], isEmpty);
      }
      expect(ev.query(read(['scene:$b']))['raw'], isEmpty);
      expect(ev.query(read(['scene:$a', '$s/p0003-p0004']))['raw'].keys, [
        a,
        '$s/p0003',
        '$s/p0004',
      ]);
      expect(
        ev.query(read(['$t/p0002']))['notes'],
        ev.query(read(['$t/p9999']))['notes'],
      );
    },
  );

  test('only actually delivered whole paragraphs can be cited, ranges are all or nothing', () {
    final ev = Evidence(cut());
    expect(ev.query(read([a]), limit: 5)['raw'], isEmpty);
    expect(ev.verify('说法[$a][$b]')['removed'], ['[$a]']);
    ev.query(search(['失踪']));
    final checked = ev.verify(
      '说法[$a][$b][$a-p0004][$t/p0002][page/1][v01.section-002/p0001]',
    );
    expect(checked['answer'], '说法[$a][$b]');
    expect(checked['citations'].keys, [a, b]);
    expect(checked['removed'], hasLength(4));
    ev.query(read(['scene:$a']));
    expect(ev.verify('查证[$a-p0004]')['citations'].length, 3);
    expect(
      ev.verify('往后看 E123')['warnings'],
      containsAll(['internal_id', 'spoiler_hint', 'no_citations']),
    );
  });

  test('turn consumes one exclusive action or answer and preserves the request prefix', () {
    final turn = ask(cut());
    for (final bad in <Json>[
      {},
      {'actions': [], 'answer': ''},
      {...searchStep('a'), 'answer': '答'},
      {...searchStep('b'), 'shell': true},
    ]) {
      expect(() => turn.accept(bad), throwsFormatException);
    }
    final first = turn.request['prompt'] as String;
    final next = turn.accept(searchStep('阿汀'));
    expect(next['prompt'], startsWith('$first\n'));
    final result = finish(turn, '旅客就是阿汀。[$s/p0003]');
    expect(result['citations'], contains('$s/p0003'));
    expect(() => turn.request, throwsFormatException);
    expect(() => finish(turn, '二次提交'), throwsFormatException);
  });

  test(
    'review only repeats granted citations and keeps drafts out of history',
    () {
      final turn = AskTurn(
        snapshot: cut(),
        question: '哪儿？',
        instructions: '看书',
        reviewInstructions: '复核原段',
      );
      final first = turn.request['prompt'] as String;
      final review = turn.accept({
        'answer': '草稿[$b][$a][$t/p0002]',
        'actions': [],
      });
      expect(review['prompt'], startsWith('$first\n复核原段\n'));
      expect(review['prompt'], contains('"cited_raw":{"$b":"旅行开始。"}'));
      // The ledger prefix may contain a scene at a. The review cannot
      // preserve a citation for it without the corresponding paragraph.
      expect(review['prompt'].substring(first.length), isNot(contains(a)));
      expect(review['prompt'], isNot(contains('$t/p0002')));
      expect(review['final_only'], true);
      expect(() => turn.accept(searchStep('查书')), throwsFormatException);
      final result = finish(turn, '定稿[$b][$a]');
      expect(result['review']['status'], 'reviewed');
      expect(result['review']['draft']['removed'], ['[$a]', '[$t/p0002]']);
      expect(result['history_entry']['answer'], '定稿');
      expect(result['removed'], ['[$a]']);
      expect(result['stop'], 'answered');
      expect(() => turn.request, throwsFormatException);
    },
  );

  test('review never exceeds the call or prompt budget', () {
    AskTurn make() => AskTurn(
      snapshot: cut(),
      question: '谁？',
      instructions: '书',
      reviewInstructions: '再次核对',
    );
    final turn = make();
    for (var n = 1; n < AskTurn.maxCalls; n++) {
      turn.accept(searchStep('词$n'));
    }
    final result = finish(turn, '末轮[$b]');
    expect(result['review']['status'], 'skipped_limit');
    expect(result['stop'], 'limit');
    final huge = finish(make(), '超' * 26000);
    expect(huge['review']['status'], 'skipped_limit');
  });

  test('seventh request is always final and there is no eighth', () {
    final turn = ask(cut());
    for (var n = 1; n < 7; n++) {
      expect(turn.request['final_only'], false);
      turn.accept(searchStep('词$n'));
    }
    expect(turn.request['final_only'], true);
    expect(() => turn.accept(searchStep('词7')), throwsFormatException);
    expect(finish(turn, '未找到')['stop'], 'limit');
  });
}
