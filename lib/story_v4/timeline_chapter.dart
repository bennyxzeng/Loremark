import 'dart:math';

import 'era_timeline.dart';
import 'series_model.dart';
import 'series_validation.dart';

/// Resolve chapter defaults, independent era evidence and scene inheritance.
class TimelineChapter {
  TimelineChapter(this.prior, this.source);

  final EraTimeline prior;
  final ChapterSource source;
  final ids = <String, String>{};
  final eras = <Json>[];
  final starts = <String, int>{};
  String? eraId;

  /// A later explicit safety update is a reason to check an earlier
  /// commitment, never evidence that every scene involving that actor ended.
  /// Only the adjudicator can resolve/retract a specific item or keep it.
  void checkOpenItems(
    Json section,
    Map<String, String> ids,
    Map<String, Json> active,
    IdentityGroups groups,
    Set<String> keepOpen,
  ) {
    final local = {for (final e in ids.entries) e.value: e.key};
    final pending = <Json>[];
    final issues = <Json>[];
    final unused = keepOpen.toSet();
    for (final row in rowsOf(section, 'records')) {
      final fact = SeriesRecord(row);
      if (!fact.current) continue;
      if (active.containsKey(fact.id) &&
          active[fact.id]!['resolved_by'] == null &&
          (fact.ongoing ||
              row['slot'] == 'active_goal' ||
              row['category'] == 'belief_or_pact')) {
        pending.add(row);
      }
      if (row['slot'] != 'vital_status' || !fact.explicit) continue;
      for (final old in pending) {
        if (old['era_id'] != row['era_id'] ||
            old['visible_from_paragraph_id'] ==
                row['visible_from_paragraph_id'] ||
            !referencedEntities(old)
                .map(groups.canonical)
                .contains(groups.canonical(fact.subject))) {
          continue;
        }
        final key = '${local[old['id']]}/${local[fact.id]}';
        if (unused.remove(key)) continue;
        issues.add({
          'kind': 'related_open',
          'key': key,
          'target': old,
          'witness': row,
          'actions': ['keep', old['type'] == 'scenes' ? 'resolve' : 'retract'],
        });
      }
    }
    if (unused.isNotEmpty) throw FormatException('Unknown open items: $unused');
    if (issues.isNotEmpty) throw TimelineReview(issues);
  }

  String _resolve(dynamic ref) {
    if (ref is String) {
      if (prior.known(ref)) return ref;
      if (ids[ref] case final id?) return id;
    }
    throw FormatException('Unknown era $ref at ${source.sectionId}');
  }

  void _declarations(Json draft) {
    final rows = draft.containsKey('eras')
        ? rowsOf(draft, 'eras')
        : const <Json>[];
    for (final row in rows) {
      checkFields(row, const [
        'era_id',
        'label',
        'after',
        'before',
        'evidence',
      ]);
      if (row['label'] != null) {
        final ref = localId(row['era_id']);
        textOf(row['label'], 'era label');
        require(!ids.containsKey(ref), 'Duplicate era $ref');
        ids[ref] =
            'e${(prior.length + ids.length + 1).toString().padLeft(3, '0')}';
      }
    }
    for (final row in rows) {
      final id = _resolve(row['era_id']);
      final evidence = source.evidence(row['evidence']);
      final at = evidence
          .map((e) => paragraphNumber(e['paragraph_id']))
          .reduce(max);
      if (row['label'] != null) starts[id] = at;
      List<String> edges(String key) =>
          stringsOf(row[key] ?? [], key).map(_resolve).toList();
      final after = edges('after'), before = edges('before');
      if (row['label'] == null && after.isEmpty && before.isEmpty) {
        throw FormatException(
          'Expected a declaration or order evidence for $id',
        );
      }
      eras.add({
        'era_id': id,
        'label': ?row['label'],
        'after': after,
        'before': before,
        'evidence': evidence,
        'visible_from_paragraph_id': paragraphId(at),
      });
    }
    eras.sort(
      (a, b) =>
          paragraphNumber(a['visible_from_paragraph_id'])
              .compareTo(paragraphNumber(b['visible_from_paragraph_id'])),
    );
    final ref = draft['era_id'] ?? prior.defaultEra ?? ids.keys.singleOrNull;
    if (ref != null) eraId = _resolve(ref);
  }

  Json prepare(Json draft) {
    checkFields(draft, ['eras', 'era_id', 'new_entities', ...factFields.keys]);
    _declarations(draft);
    final data = <String, dynamic>{};
    final seen = ids.keys.toSet();
    final scenes = <Json>[];
    for (final table in ['new_entities', ...factFields.keys]) {
      final rows = table == 'scenes' ? scenes : <Json>[];
      data[table] = rows;
      if (!draft.containsKey(table)) continue;
      for (final input in rowsOf(draft, table)) {
        final local = localId(input['local_id']);
        require(seen.add(local), 'Duplicate local ID $local');
        if (table == 'new_entities') {
          checkFields(input, const ['local_id', 'kind']);
          require(
            entityPrefixes.containsKey(input['kind']),
            'Invalid entity kind',
          );
          rows.add(input);
          continue;
        }
        final row = source.fact(table, input);
        final ref = row['era_id'];
        if (ref != null) row['era_id'] = _resolve(ref);
        // Explicit identity knowledge is tied to the reveal paragraph.
        if (!knowledge.contains(table)) {
          if (table == 'scenes') {
            require(
              row['scene_order'] == scenes.length + 1 &&
                  (scenes.isEmpty ||
                      source.position(scenes.last['start_paragraph_id']) <=
                          source.position(row['start_paragraph_id'])),
              'Invalid scene order at $local',
            );
          } else {
            _inherit(row, scenes);
          }
          row['era_id'] ??= eraId;
          require(
            row['era_id'] != null || row['temporal_context'] != 'current',
            'Missing era for $local',
          );
          require(
            table != 'transitions' || row['temporal_context'] == 'current',
            'Non-real scene cannot change $local',
          );
        }
        rows.add(row);
      }
    }
    // A dream can describe an apparent identity without revealing it.
    // Handle links here so scene matching is independent of table order.
    for (final link in rowsOf(data, 'identity_links')) {
      _inherit(link, scenes);
    }
    for (final declaration in eras) {
      final context = <String, dynamic>{
        ...declaration,
        'local_id': declaration['era_id'],
        'temporal_context': 'current',
      };
      _inherit(context, scenes);
      require(
        context['temporal_context'] == 'current',
        'A flashback or non-real scene cannot establish an era or order',
      );
    }
    return data;
  }

  void _inherit(Json row, List<Json> scenes) {
    final periods = <String>{};
    final modes = <String>{};
    for (final quote in rowsOf(row, 'evidence')) {
      final point = source.position(quote['paragraph_id']);
      for (final scene in scenes) {
        if (source.position(scene['start_paragraph_id']) <= point &&
            point <= source.position(scene['end_paragraph_id'])) {
          if (scene['era_id'] case String era) periods.add(era);
          modes.add(scene['temporal_context']);
        }
      }
    }
    require(
      (periods.length <= 1 || row['era_id'] != null) && modes.length <= 1,
      "Ambiguous scene time for ${row['local_id']}",
    );
    row['era_id'] ??= periods.singleOrNull;
    if (row['temporal_context'] == 'current' && modes.isNotEmpty) {
      row['temporal_context'] = modes.single;
    }
  }
}
