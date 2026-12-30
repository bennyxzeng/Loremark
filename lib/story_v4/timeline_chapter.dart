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

  /// Only a specific, explicit change to a participant can put an open
  /// item up for review. One question per target, even with many witnesses.
  void checkOpenItems(
    Json section,
    Map<String, String> ids,
    Map<String, Json> active,
    IdentityGroups groups,
    Set<String> keepOpen, {
    required int reviewVersion,
    required List<Json> priorGoals,
  }) {
    final unifiedReview = reviewVersion != 0;
    final local = {for (final e in ids.entries) e.value: e.key};
    final pending = active.values
        .where(
          (r) =>
              r['resolved_by'] == null &&
              (unifiedReview ||
                  (r['section_id'] == source.sectionId &&
                      r['slot'] != 'active_mission')) &&
              (SeriesRecord(r).ongoing ||
                  isGoal(r) ||
                  r['category'] == 'belief_or_pact'),
        )
        .toList();
    final issues = <Json>[];
    final unused = keepOpen.toSet();
    final checked = <String>{};
    final links = active.values
        .where((r) => SeriesRecord(r).confirmedLink)
        .toList();
    final newLinks = links
        .where((r) => r['section_id'] == source.sectionId)
        .toList();
    // A late link can itself prompt review. It must never make an earlier
    // death a valid witness against an identity not yet connected then.
    IdentityGroups visibleGroups(int through) {
      bool seen(Json r) =>
          r['section_id'] != source.sectionId ||
          source.position(r['visible_from_paragraph_id']) <= through;
      if (!unifiedReview || newLinks.every(seen)) return groups;
      final known = IdentityGroups();
      for (final r in links.where(seen)) {
        known.link(r['source_id'], r['target_id']);
      }
      return known;
    }

    final witnesses = reviewVersion >= 2
        ? _witnesses(section, priorGoals, visibleGroups)
        : rowsOf(section, 'records');
    for (final row in witnesses) {
      final fact = SeriesRecord(row);
      if (!fact.current || !fact.explicit) continue;
      final death = recordedVital(row) == '死亡';
      final closure =
          fact.type == 'scenes' &&
          (reviewVersion >= 2 || !fact.ongoing) &&
          (reviewVersion >= 2 ? _directClosure : _legacyClosure).hasMatch(
            row['summary'],
          );
      // Unversioned, hand-authored 10-1 archives used any same-chapter
      // explicit safety update and stored one keep key per witness.
      if (unifiedReview) {
        if (!death && !fact.confirmedLink && !isGoal(row) && !closure) continue;
      } else if (row['slot'] != 'vital_status') {
        continue;
      }
      final known = visibleGroups(
        source.position(row['visible_from_paragraph_id']),
      );
      final actors = _actors(row).map(known.canonical).toSet();
      final era = row['era_id'] ?? eraId;
      if (era == null) continue;
      for (final old in pending) {
        final id = old['id'] as String;
        final participants = unifiedReview
            ? _actors(old)
            : referencedEntities(old);
        if ((unifiedReview && checked.contains(id)) ||
            (old['section_id'] == source.sectionId &&
                source.position(old['visible_from_paragraph_id']) >=
                    source.position(row['visible_from_paragraph_id'])) ||
            (old['era_id'] != era &&
                (!unifiedReview || !prior.earlier(old['era_id'], era))) ||
            !participants.map(known.canonical).any(actors.contains)) {
          continue;
        }
        if (unifiedReview &&
            !death &&
            !fact.confirmedLink &&
            !_relatedTask(old, row, reviewVersion)) {
          continue;
        }
        checked.add(id);
        final key = '${local[id] ?? id}/${local[fact.id]}';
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

  static final _legacyClosure = RegExp(
    '兑现|履约|失约|毁约|取消|达成|完成|告终|结束|撤销|放弃|破裂|终止',
  );
  static final _directClosure = RegExp(
    '(?<!未|没|不|将|要|准备|计划|没有|尚未|希望|试图)(?:${_legacyClosure.pattern})',
  );

  static bool isGoal(Json row) =>
      const {'active_goal', 'active_mission'}.contains(row['slot']);

  static Iterable<String> _actors(Json row) => switch (row['type']) {
    'scenes' => (row['participant_ids'] as List).cast<String>(),
    'relationships' ||
    'identity_links' => <String>[row['source_id'], row['target_id']],
    _ => <String>[row['entity_id']],
  };

  /// A new objective alone is not a completion. For an actual replacement
  /// or withdrawal, match the *previous* task against open items, even if
  /// the new goal (e.g. "return home") shares none of its wording.
  Iterable<Json> _witnesses(
    Json section,
    List<Json> priorGoals,
    IdentityGroups Function(int) visibleGroups,
  ) sync* {
    final goals = {for (final r in priorGoals) r['id']: r};
    final rows =
        [...rowsOf(section, 'records'), ...rowsOf(section, 'transitions')]
          ..sort(
            (a, b) => source
                .position(a['visible_from_paragraph_id'])
                .compareTo(source.position(b['visible_from_paragraph_id'])),
          );
    for (final r in rows) {
      if (!SeriesRecord(r).current || !SeriesRecord(r).explicit) continue;
      if (r['action'] != null) {
        final old = goals.remove(r['target_record_id']);
        if (old != null) {
          yield {
            ...r,
            'type': 'transitions',
            'slot': old['slot'],
            'entity_id': old['entity_id'],
            'previous_goal': old['value'],
          };
        }
        continue;
      }
      if (!isGoal(r)) {
        yield r;
        continue;
      }
      final known = visibleGroups(
        source.position(r['visible_from_paragraph_id']),
      );
      for (final old in goals.values.toList()) {
        if (old['slot'] != r['slot'] ||
            old['attributed_to_id'] != null ||
            known.canonical(old['entity_id']) !=
                known.canonical(r['entity_id']) ||
            (old['era_id'] != r['era_id'] &&
                !prior.earlier(old['era_id'], r['era_id']))) {
          continue;
        }
        goals.remove(old['id']);
        if (old['value'] != r['value']) {
          yield {...r, 'previous_goal': old['value']};
        }
      }
      goals[r['id']] = r;
    }
  }

  static bool _relatedTask(Json old, Json change, int version) {
    final text = [
      if (change['previous_goal'] != null)
        change['previous_goal']
      else
        change['value'],
      change['summary'],
      ...?change['hooks'] as List?,
    ].whereType<String>().join(' ');
    final anchors = [
      old['value'],
      if (version == 1) old['label'],
      old['description'],
      old['summary'],
      ...?old['hooks'] as List?,
    ].whereType<String>();
    if (anchors.any((s) => s.runes.length >= 2 && text.contains(s))) {
      return true;
    }
    if (version < 2) return false;
    return [change['previous_goal'], ...?change['hooks'] as List?]
        .whereType<String>()
        .any((s) => s.runes.length >= 2 && anchors.any((a) => a.contains(s)));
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

  Json prepare(Json draft, {bool legacyEraDefault = false}) {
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
          if (row['temporal_context'] == 'current' || legacyEraDefault) {
            row['era_id'] ??= eraId;
          }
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
