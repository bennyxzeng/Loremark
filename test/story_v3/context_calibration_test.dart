import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/conflict_auditor.dart';
import 'package:loremark/story_v3/context_retriever.dart';
import 'package:loremark/story_v3/series_model.dart';

import 'context_fixture.dart';

/// To save the per-class counts locally, add --dart-define=SAVE_V3_CALIBRATION=true.
/// Synthetic measurements exercise coverage and overflow, not model quality.
void main() {
  test(
    'fourteen-volume synthetic context: no implicit cutoff, measured soft caps',
    () {
      final a = Archive();
      final mentions = <String>[];
      final essential = <String>{};
      String id(int n) => 'c${n.toString().padLeft(3, '0')}';
      for (var i = 1; i <= 320; i++) {
        final name = String.fromCharCodes([
          for (var j = 0; j < 4; j++) 0x6000 + i * 4 + j,
        ]);
        a.entity(id(i), name, tag: '第$i任守护者，居于海岸灯塔。');
        final slot = a.slot(id(i), 'location', '西部河谷第$i街区的钟楼附近');
        final trait = a.fact('core_traits', {
          'entity_id': id(i),
          'value': '可以辨识第$i种远古星图文字',
        });
        if (i <= 72) {
          mentions.add(name);
          essential.addAll([id(i), slot, trait]);
          final org = 'g${i.toString().padLeft(3, '0')}';
          a.entity(org, '星光第$i船队', tag: '远航调查与补给船团');
          essential.add(
            a.slot(org, 'active_mission', '从边境港口带回失踪的守护者', related: [id(i)]),
          );
        } else if (i <= 132) {
          mentions.add('${name.substring(0, 2)}北${name.substring(2)}');
        }
        a.mystery('编号$i的钥匙究竟落在何处？', [id(i)]);
      }
      for (var v = 1; v <= 13; v++) {
        for (var i = 1; i <= 36; i++) {
          a.scene(
            [id(i + 1)],
            at: 'v$v.section-001',
            summary: '第$v卷渡口传来消息，守护者将在第$i个满月沿河谷而上，寻找失散的船员。',
          );
        }
      }
      final target = a.scene(
        [id(1)],
        at: 'v13.section-001',
        hooks: ['晨星'],
        summary: '听到晨星发出的求救信号之后必须赶去救援。',
      );
      const sid = 'v14.section-001';
      final text = {'p0001': mentions.join('，'), 'p0005': '他们把失踪者带回了北港。'};
      // The draft discovers an old thread through its summary, without an
      // exact name/hook match in the supplied text for the old scene itself.
      final d = decodeForCalibration(sid, text['p0005']!);
      final reports = <V3Json>[];
      for (final budget in <int?>[null, 30000, 60000, 90000]) {
        final req = chapterRequest(
          snapshot: a.snapshot,
          volumeId: 'v14',
          sectionId: sid,
          paragraphs: text,
          budgetBytes: budget,
        );
        final m = req.metrics;
        expect(req.visibleIds, containsAll(essential));
        expect(req.request, contains(text['p0001']!));
        expect(m['candidate_bytes'], greaterThan(90000));
        final omitted = m['omitted_ids'] as List;
        if (budget == null) {
          expect(m['candidate_bytes'], m['selected_bytes']);
          expect(omitted, isEmpty);
        } else {
          expect(omitted, isNotEmpty);
          expect(
            m['selected_bytes'],
            lessThanOrEqualTo(budget + m['over_budget_bytes']),
          );
        }
        final audit = <String, dynamic>{};
        final packets = auditDraft(
          snapshot: a.snapshot,
          sectionId: sid,
          paragraphs: text,
          draft: d,
          visibleIds: req.visibleIds,
          coldMysteryIds: req.coldMysteryIds,
          metrics: audit,
        ).packets;
        final disputed = packets
            .expand((p) => v3Rows(p, 'issues'))
            .map((r) => r['target'])
            .toSet();
        expect(disputed, contains(target));
        reports.add({
          'budget': budget,
          'candidate_bytes': m['candidate_bytes'],
          'selected_bytes': m['selected_bytes'],
          'overflow': m['over_budget_bytes'],
          'candidate_entities': m['candidate_matched_entities'],
          'selected_entities': m['retained_matched_entities'],
          'candidate_omissions': omitted.length,
          'essential_retained': essential.intersection(req.visibleIds).length,
          'essential_total': essential.length,
          'target_visible': req.visibleIds.contains(target),
          'target_audited': disputed.contains(target),
          'packets': packets.length,
          'audit': audit,
          'by_class': m['by_class'],
        });
      }
      expect(reports[1]['overflow'], greaterThan(0));
      expect(reports[1]['target_visible'], false);
      if (const bool.fromEnvironment('SAVE_V3_CALIBRATION')) {
        final out = File('.scratch/loremark-v3/context-calibration.json');
        out.parent.createSync(recursive: true);
        out.writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(reports),
        );
      }
    },
  );
}

V3Json decodeForCalibration(String sid, String statement) => {
  for (final table in v3DraftTables) table: <V3Json>[],
  'scenes': [
    {
      'local_id': 'beat',
      'scene_order': 1,
      'participant_ids': ['c001'],
      'location_id': null,
      'start_paragraph_id': 'p0005',
      'end_paragraph_id': 'p0005',
      'summary': '晨星救援完成。',
      'hooks': <String>[],
      'carryover_status': 'closed',
      'temporal_context': 'current',
      'assertion': 'explicit',
      'attributed_to_id': null,
      'evidence': [
        {'section_id': sid, 'paragraph_id': 'p0005', 'quote': statement},
      ],
    },
  ],
};
