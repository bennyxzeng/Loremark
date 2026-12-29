import 'dart:convert';

import 'briefing_validation.dart';
import 'chapter_memory.dart';
import 'context_retriever.dart';
import 'series_files.dart';
import 'series_model.dart';
import 'series_snapshot.dart';
import 'story_matching.dart';

/// Only [request] and [schema] go to the model. Permissions come from the
/// rows actually sent, never from the universe of records on disk.
class BriefingRequest {
  BriefingRequest._(this.coverage, this.input, this._scope);

  final List<String> coverage;
  final Json input;
  final BriefingScope _scope;
  String get sectionId => coverage.last;
  Json get schema => briefingSchema(sectionId);
  late final request =
      '${storyPrompt("briefing")}\nVOLUME_END $sectionId\n${jsonEncode(input)}\n';
  Json get metrics => {
    'request_bytes': byteCount(request),
    'by_block': {
      for (final e in input.entries) e.key: byteCount(jsonEncode(e.value)),
    },
    'support_ids': _scope.supports.toList()..sort(),
    'entity_ids': _scope.entities.toList()..sort(),
    'backfill': _scope.backfill.toList()..sort(),
  };

  Json validate(Json answer) => _scope.validate(answer, sectionId);
}

/// Select the actual processed chapters of one volume. No future section,
/// glossary, or prior volume's scene list participates in this request.
BriefingRequest briefingRequest({
  required List<Json> sections,
  required String volume,
  List<Json> handoffs = const [],
  List<String> backfill = const [],
}) {
  final current = sections
      .where((s) => volumeOf(s['section_id']) == volume)
      .toList();
  require(current.isNotEmpty, 'No processed chapters for $volume');
  final coverage = [for (final s in current) s['section_id'] as String];
  final prefix = sections
      .where((s) => compareSeriesSections(s['section_id'], coverage.last) <= 0)
      .toList();
  final snapshot = seriesSnapshot(prefix);
  final index = StoryIndex(snapshot);
  final memory = ChapterMemory(
    index,
    [for (final s in prefix) s['section_id'] as String],
    coverage.last,
    handoffs,
    rowsOf(snapshot, 'transitions'),
  );
  final refresh = _Refresh(index, memory, current, snapshot);
  final input = refresh.build(stringsOf(backfill, 'backfill'));
  return BriefingRequest._(coverage, input, refresh.scope);
}

class _Refresh {
  _Refresh(this.index, this.memory, this.sections, this.snapshot);
  final StoryIndex index;
  final ChapterMemory memory;
  final List<Json> sections;
  final Json snapshot;
  late final scope = BriefingScope(index);
  final inactive = <String>{};
  final major = <String>{};
  final eras = <String>{};
  final states = <List>[];
  final shown = <String>{};
  late final currentStates = index.records.values
      .where((row) => row['type'] == 'state_slots')
      .toList();

  void _expose(Json row) {
    final id = row['id'] as String;
    shown.add(id);
    if (row['era_id'] case String era) eras.add(era);
    scope.entities.addAll(referencedEntities(row));
    if (index.records[id] == null ||
        index.records[id]!['resolved_by'] != null) {
      inactive.add(id);
    } else {
      scope.supports.add(id);
    }
  }

  // A superseded state may have no transition row: an era edge alone can
  // change which value is current. Match the same slot and the same speaker.
  List<String> _replacements(String id) {
    final old = index.history[id]!;
    if (old['type'] != 'state_slots') {
      return [
        for (final s in sections)
          for (final t in rowsOf(s, 'transitions'))
            if (t['target_record_id'] == id &&
                t['replacement_record_id'] != null)
              t['replacement_record_id'] as String,
      ];
    }
    String? canon(dynamic id) => id == null ? null : index.canonical(id);
    return [
      for (final row in currentStates)
        if (row['id'] != id &&
            row['slot'] == old['slot'] &&
            canon(row['entity_id']) == canon(old['entity_id']) &&
            canon(row['attributed_to_id']) == canon(old['attributed_to_id']))
          row['id'] as String,
    ];
  }

  Json _previous() {
    final prior = memory.previous;
    if (prior == null) return {};
    final result = <String, dynamic>{};
    for (final key in briefingKeys) {
      final items = <Json>[];
      for (final (i, item) in rowsOf(prior, key).indexed) {
        final bad = memory.stale['$key/$i'] ?? const <String>[];
        final invalid = {for (final id in bad) id: _replacements(id)};
        items.add({...item, if (invalid.isNotEmpty) 'invalid': invalid});
        for (final id in stringsOf(item['supporting_record_ids'], 'support')) {
          if (!bad.contains(id)) scope.supports.add(id);
          // Don't expand the participants of an old scene. An old core
          // state identifies its actual owner, even for one-letter names.
          if (key == 'core_cast_anchors') {
            if (index.history[id]?['entity_id'] case String owner) {
              major.add(owner);
            }
          }
        }
        for (final ref in invalid.values.expand((ids) => ids)) {
          if (index.records[ref]?['type'] == 'state_slots') {
            major.add(index.records[ref]!['entity_id']);
          }
        }
      }
      result[key] = items;
    }
    major.addAll(
      index.mentionedNames(
        rowsOf(prior, 'core_cast_anchors').map<String>((item) => item['text']),
      ),
    );
    return result;
  }

  List _row(Json row) {
    _expose(row);
    final fields = switch (row['type']) {
      'scenes' => ['participant_ids', 'summary', 'carryover_status'],
      'relationships' => [
        'source_id',
        'target_id',
        'category',
        'label',
        'description',
        'related_entity_ids',
      ],
      'identity_links' => ['source_id', 'target_id'],
      'state_slots' => ['entity_id', 'slot', 'value', 'related_entity_ids'],
      _ => ['entity_id', 'value'],
    };
    return [
      row['id'],
      (row['section_id'] as String).replaceFirst('.section-', '/'),
      row['era_id'],
      for (final f in fields) row[f],
      if (!SeriesRecord(row).explicit)
        [row['assertion'], row['attributed_to_id']],
      if (!SeriesRecord(row).current) row['temporal_context'],
    ];
  }

  Json build(List<String> backfill) {
    final prior = _previous();
    final delta = <String, dynamic>{'default_era': snapshot['era_id']};
    final scenes = <List>[];
    final counts = <String, int>{};
    final transitions = <List>[];
    final introductions = <Json>[];
    final newEntities = {
      for (final section in sections)
        for (final entity in rowsOf(section, 'entities')) entity['id'],
    };
    if (snapshot['era_id'] case String era) eras.add(era);
    for (final section in sections) {
      for (final era in rowsOf(section, 'eras')) {
        eras.add(era['era_id']);
        eras.addAll(List<String>.from(era['before']));
        eras.addAll(List<String>.from(era['after']));
      }
      for (final original in rowsOf(section, 'records')) {
        final row = index.records[original['id']] ?? original;
        final r = SeriesRecord(row);
        if (r.type == 'scenes') {
          scenes.add(_row(row));
          if (r.current) {
            final group = (row['participant_ids'] as List)
                .cast<String>()
                .map(index.canonical)
                .toSet();
            for (final id in group) {
              counts[id] = (counts[id] ?? 0) + 1;
            }
          }
        } else if (const {
              'names',
              'aliases',
              'disambiguators',
              'core_traits',
            }.contains(r.type) &&
            newEntities.contains(r.subject)) {
          introductions.add(row);
          scope.entities.add(r.subject);
        } else {
          (delta[r.type] ??= <List>[]).add(_row(row));
          if (r.type == 'state_slots' && scope.supports.contains(r.id)) {
            if (row['slot'] == 'vital_status' ||
                index.kinds[r.subject] == 'organization' ||
                !newEntities.contains(r.subject)) {
              major.add(r.subject);
            }
          }
          if (r.confirmedLink) {
            major.addAll([row['source_id'], row['target_id']]);
          }
        }
      }
      for (final t in rowsOf(section, 'transitions')) {
        eras.add(t['era_id']);
        transitions.add([
          t['action'],
          t['target_record_id'],
          t['replacement_record_id'],
          t['era_id'],
          t['description'],
        ]);
      }
    }
    major.addAll(counts.keys.where((id) => counts[id]! > 1));
    final cast = index.expand(major);
    scope.entities.addAll(cast);
    final nameIds = <String, String>{};
    for (final row in introductions) {
      final r = SeriesRecord(row);
      if (cast.contains(r.subject) ||
          (counts[index.canonical(r.subject)] ?? 0) != 1) {
        (delta[r.type] ??= <List>[]).add(_row(row));
      } else if (r.type == 'names' && index.records.containsKey(r.id)) {
        nameIds[r.subject] = r.id;
        scope.supports.add(r.id);
      }
    }
    for (final row in currentStates) {
      if (cast.contains(row['entity_id']) && !shown.contains(row['id'])) {
        states.add(_row(row));
      }
    }
    if (transitions.isNotEmpty) delta['transitions'] = transitions;
    if (inactive.isNotEmpty) delta['inactive'] = inactive.toList();
    delta['eras'] = [
      for (final era in rowsOf(snapshot, 'eras'))
        if (eras.contains(era['era_id']))
          [era['era_id'], era['label'], era['after']],
    ];

    // Optional manually identified older scenes are eligible only as
    // pointers. Do not retrieve text or authorize new briefing support.
    for (final ref in backfill) {
      final old = index.records[ref];
      require(
        old != null &&
            old['type'] == 'scenes' &&
            old['resolved_by'] == null &&
            compareSeriesSections(
                  old['section_id'],
                  sections.first['section_id'],
                ) <
                0,
        'Invalid backfill scene $ref',
      );
      scope.backfill.add(ref);
    }
    if (backfill.isNotEmpty) delta['backfill'] = backfill;
    return {
      'prior_briefing': prior,
      'delta': delta,
      'scenes': scenes,
      'cast': {
        'roster': [
          for (final id in scope.entities) [id, index.names[id], ?nameIds[id]],
        ],
        'core': cast.toList(),
        'unchanged_states': states,
      },
    };
  }
}
