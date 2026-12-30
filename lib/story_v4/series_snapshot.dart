import 'dart:collection';

import 'era_timeline.dart';
import 'series_model.dart';
import 'series_validation.dart';

Json seriesSnapshot(
  List<Json> sections, {
  String? sectionId,
  String? paragraphId,
}) {
  require(
    paragraphId == null || sectionId != null,
    'Paragraph requires section',
  );
  final cutoff = paragraphId == null ? null : paragraphNumber(paragraphId);
  final projection = SeriesProjection();
  for (final section in sections) {
    final id = section['section_id'] as String;
    if (sectionId != null && compareSeriesSections(id, sectionId) > 0) break;
    projection.append(section, through: id == sectionId ? cutoff : null);
    if (id == sectionId) break;
  }
  return projection.toJson();
}

class _Boundary {
  final eras = <Json>[];
  final facts = <Json>[];
  final changes = <Json>[];
}

/// Reconstruct the prefix, never filter the final state backwards. At each
/// paragraph all newly known facts and their explicit changes act together.
class SeriesProjection {
  // Private preview diagnostics only. Read the active values *before*
  // each paragraph, before a later value can hide a same-chapter death.
  final reversals = <({Json dead, Json alive})>[];
  final hierarchyPeaks = <String, Json>{};
  final timeline = EraTimeline();
  final entities = <String, Json>{};
  final records = <String, Json>{};
  final history = <Json>[];
  final transitions = <Json>[];
  final sceneLinks = <Json>[];
  final distinctPairs = <Json>[];
  String? _last;
  IdentityGroups? _groups;

  IdentityGroups get groups {
    if (_groups case final cached?) return cached;
    final result = IdentityGroups();
    for (final r in records.values) {
      if (SeriesRecord(r).confirmedLink) {
        result.link(r['source_id'], r['target_id']);
      }
    }
    return _groups = result;
  }

  void append(
    Json section, {
    int? through,
    bool validate = false,
    bool legacyRelations = false,
  }) {
    require(
      section['schema_version'] == timelineVersion,
      'Expected a V4 section',
    );
    final id = section['section_id'] as String;
    require(
      _last == null || compareSeriesSections(id, _last!) > 0,
      'Sections out of order at $id',
    );
    _last = id;
    final introductions = {
      for (final e in rowsOf(section, 'entities')) e['id'] as String: e,
    };
    final added = introductions.keys.toSet();
    final named = <String>{};
    final events = SplayTreeMap<int, _Boundary>();
    void collect(String table, List<Json> Function(_Boundary) select) {
      for (final r in rowsOf(section, table)) {
        final at = paragraphNumber(r['visible_from_paragraph_id']);
        if (through != null && at > through) continue;
        select(events.putIfAbsent(at, _Boundary.new)).add(r);
      }
    }

    void collectLinks(String key, List<Json> output) {
      if (!section.containsKey(key)) return;
      for (final link in rowsOf(section, key)) {
        if (through == null ||
            paragraphNumber(link['visible_from_paragraph_id']) <= through) {
          output.add(link);
        }
      }
    }

    collectLinks('scene_links', sceneLinks);
    collectLinks('distinct_pairs', distinctPairs);
    collect('eras', (e) => e.eras);
    collect('records', (e) => e.facts);
    collect('transitions', (e) => e.changes);

    for (final entry in events.entries) {
      final event = entry.value;
      timeline.reveal(event.eras);
      if (section['era_id'] case String era when timeline.known(era)) {
        timeline.defaultEra = era;
      }
      var changed = event.eras.isNotEmpty;
      final alive = validate
          ? event.facts
                .where(
                  (r) =>
                      SeriesRecord(r).current &&
                      r['attributed_to_id'] == null &&
                      recordedVital(r) == '存活',
                )
                .toList()
          : const <Json>[];
      final merging =
          validate && event.facts.any((r) => SeriesRecord(r).confirmedLink);
      final deaths = alive.isEmpty && !merging
          ? const <Json>[]
          : records.values.where((r) => recordedVital(r) == '死亡').toList();
      for (final row in event.facts) {
        final fact = SeriesRecord(row);
        history.add(row);
        if (fact.type == 'names' || fact.type == 'aliases') {
          if (introductions.remove(fact.subject) case final entity?) {
            entities[fact.subject] = entity;
          }
        }
        if (fact.type == 'names') named.add(fact.subject);
        if (!fact.current) continue;
        if (fact.confirmedLink) _groups = null;
        if (fact.type == 'state_slots') timeline.track(row);
        if (fact.confirmedLink || fact.type == 'state_slots') changed = true;
        records[fact.id] = row;
      }
      for (final row in event.changes) {
        final change = SeriesTransition(row);
        final old = records[change.target];
        if (old == null || old['resolved_by'] != null) {
          throw FormatException('Inactive target ${change.target}');
        }
        final target = SeriesRecord(old);
        if (validate) {
          checkTransition(
            change,
            target,
            records,
            groups,
            legacyRelations: legacyRelations,
          );
          timeline.checkTransition(change, target, records);
        }
        if (row['action'] == 'resolve') {
          records[target.id] = {
            ...old,
            'carryover_status': 'closed',
            'resolved_by': row['id'],
          };
        } else {
          records.remove(target.id);
          if (target.type == 'state_slots') {
            timeline.endState(target, change);
            changed = true;
          }
          if (target.confirmedLink) {
            _groups = null;
            changed = true;
          }
        }
        transitions.add(row);
      }
      if (changed) timeline.selectStates(records, groups);
      for (final dead in deaths) {
        final owner = groups.canonical(dead['entity_id']);
        // A link can also make a formerly separate living identity
        // supersede a death without adding a new state at this boundary.
        final candidates = {
          ...alive,
          if (merging && !records.containsKey(dead['id']))
            ...records.values.where(
              (r) => r['attributed_to_id'] == null && recordedVital(r) == '存活',
            ),
        };
        for (final next in candidates) {
          if (groups.canonical(next['entity_id']) == owner) {
            reversals.add((dead: dead, alive: next));
          }
        }
      }
      if (validate) {
        final totals = checkActive(
          records.values,
          groups,
          legacyRelations: legacyRelations,
        );
        for (final count in totals.entries) {
          if (count.value <= 4 ||
              entities[count.key]?['kind'] != 'character' ||
              count.value <= (hierarchyPeaks[count.key]?['count'] ?? 0)) {
            continue;
          }
          hierarchyPeaks[count.key] = {
            'kind': 'hierarchy_over_four',
            'entity_id': count.key,
            'count': count.value,
            'paragraph_id': paragraphId(entry.key),
          };
        }
      }
    }
    if (validate) {
      require(
        introductions.isEmpty && added.every(named.contains),
        'Missing primary names',
      );
    }
  }

  Json toJson() => {
    'era_id': timeline.defaultEra,
    'eras': timeline.directory,
    'entities': entities.values.toList(),
    'records': records.values.toList(),
    'history': history,
    'transitions': transitions,
    if (sceneLinks.isNotEmpty) 'scene_links': sceneLinks,
    if (distinctPairs.isNotEmpty) 'distinct_pairs': distinctPairs,
    'identity_groups': groups.toJson(),
  };
}
