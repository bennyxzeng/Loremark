import 'series_model.dart';

/// Fields specific to each hand-authored table. No positional model
/// protocol is assumed at the timeline layer.
const factFields = {
  'names': ['entity_id', 'value', 'reveal_paragraph_id'],
  'aliases': ['entity_id', 'value'],
  'disambiguators': ['entity_id', 'value'],
  'identity_links': ['source_id', 'target_id', 'reveal_paragraph_id'],
  'scenes': [
    'scene_order',
    'start_paragraph_id',
    'end_paragraph_id',
    'participant_ids',
    'location_id',
    'summary',
    'carryover_status',
    'hooks',
  ],
  'state_slots': ['entity_id', 'slot', 'value', 'related_entity_ids'],
  'core_traits': ['entity_id', 'value'],
  'relationships': [
    'source_id',
    'target_id',
    'category',
    'label',
    'description',
    'related_entity_ids',
  ],
  'transitions': [
    'action',
    'target_record_id',
    'replacement_record_id',
    'description',
  ],
};

const knowledge = {'names', 'aliases', 'disambiguators', 'identity_links'};

void checkFields(Json input, Iterable<String> fields) {
  final unknown = input.keys.where((k) => !fields.contains(k));
  require(unknown.isEmpty, 'Unknown fields $unknown');
}

class ChapterSource {
  ChapterSource(this.sectionId, this.paragraphs, {this.legacyReplay = false}) {
    compareSeriesSections(sectionId, sectionId);
    require(paragraphs.isNotEmpty, 'Empty chapter $sectionId');
    for (final key in paragraphs.keys) {
      paragraphNumber(key);
    }
  }
  final bool legacyReplay;
  final String sectionId;
  final Map<String, String> paragraphs;

  int position(dynamic id) {
    require(paragraphs.containsKey(id), 'Unknown paragraph $sectionId/$id');
    return paragraphNumber(id);
  }

  /// A citation must match the specified paragraph, without moving the
  /// reveal to an earlier repeated occurrence of the same words.
  List<Json> evidence(dynamic pairs) {
    if (pairs is! List || pairs.isEmpty || pairs.length > 2) {
      throw const FormatException('Expected one or two citations');
    }
    return pairs.map<Json>((pair) {
      if (pair is! List || pair.length != 2) {
        throw const FormatException('Expected [paragraph_id, quote]');
      }
      final id = pair.first;
      position(id);
      final quote = textOf(pair.last, 'quote');
      require(
        quote.runes.length <= 300 && paragraphs[id]!.contains(quote),
        'Invalid citation at $sectionId/$id',
      );
      return {'section_id': sectionId, 'paragraph_id': id, 'quote': quote};
    }).toList();
  }

  Json fact(String table, Json input) {
    final fields = factFields[table]!;
    checkFields(input, [
      'local_id',
      'era_id',
      'temporal_context',
      'assertion',
      'attributed_to_id',
      'evidence',
      ...fields,
    ]);
    final id = localId(input['local_id']);
    final row = <String, dynamic>{
      'assertion': 'explicit',
      'attributed_to_id': null,
      'temporal_context': 'current',
      ...input,
      'evidence': evidence(input['evidence']),
    };
    final assertion = row['assertion'];
    require(
      const {'explicit', 'inferred', 'reported'}.contains(assertion),
      'Invalid assertion at $id',
    );
    require(
      (assertion == 'reported') == (row['attributed_to_id'] != null),
      'Only reported facts require a speaker at $id',
    );
    if (assertion == 'reported') textOf(row['attributed_to_id'], 'speaker');
    final mode = row['temporal_context'];
    require(
      const {
        'current',
        'flashback',
        'future',
        'hypothetical',
        'unknown',
      }.contains(mode),
      'Invalid temporal_context at $id',
    );
    if (knowledge.contains(table) || table == 'transitions') {
      require(mode == 'current', '$table requires current evidence');
    }
    for (final k in fields) {
      switch (k) {
        case 'participant_ids' || 'hooks' || 'related_entity_ids':
          row[k] = stringsOf(row[k] ?? [], k);
        case 'scene_order':
          require(row[k] is int && row[k] > 0, 'Invalid scene order');
        case 'replacement_record_id' || 'location_id':
          if (row[k] != null) textOf(row[k], k);
        case 'reveal_paragraph_id':
          if (table == 'identity_links' || row[k] != null) position(row[k]);
        default:
          textOf(row[k], k);
      }
    }
    switch (table) {
      case 'identity_links':
        require(
          legacyReplay || assertion == 'explicit',
          'Identity links require explicit evidence at $id',
        );
      case 'state_slots':
        if (!legacyReplay && row['slot'] == 'vital_status') {
          final status = vitalStatus(row['value']);
          require(status != null, 'Invalid vital_status at $id');
          require(
            status != '死亡' || assertion == 'explicit',
            'Death requires explicit evidence at $id',
          );
        }
      case 'names':
        require(
          assertion == 'explicit',
          'Primary name requires explicit evidence',
        );
      case 'disambiguators':
        require(row['value'].runes.length <= 28, 'Disambiguator too long');
      case 'scenes':
        final start = position(row['start_paragraph_id']);
        final end = position(row['end_paragraph_id']);
        for (final e in rowsOf(row, 'evidence')) {
          final n = position(e['paragraph_id']);
          require(start <= n && n <= end, 'Citation outside scene $id');
        }
        require(
          const {'ongoing', 'closed'}.contains(row['carryover_status']) &&
              row['hooks'].length <= 2,
          'Invalid scene $id',
        );
      case 'relationships':
        require(
          const {
            'kinship',
            'hierarchy',
            'bond_or_stance',
            'belief_or_pact',
          }.contains(row['category']),
          'Invalid relationship at $id',
        );
      case 'transitions':
        final action = row['action'];
        require(
          const {'retract', 'supersede', 'resolve'}.contains(action) &&
              (action == 'supersede') == (row['replacement_record_id'] != null),
          'Invalid transition $id',
        );
    }
    return row;
  }
}

void checkOwners(Json row, Map<String, String> kinds) {
  final a = row['source_id'], b = row['target_id'];
  switch (row['type']) {
    case 'state_slots':
      require(
        stateKeys[kinds[row['entity_id']]]!.contains(row['slot']),
        'Invalid slot or owner: ${row['slot']}',
      );
    case 'identity_links' || 'relationships':
      require(
        a != b && (row['type'] != 'identity_links' || kinds[a] == kinds[b]),
        'Incompatible endpoints $a and $b',
      );
    case 'scenes':
      require(
        (row['location_id'] == null ||
                kinds[row['location_id']] == 'location') &&
            !(row['participant_ids'] as List).any(
              (i) => kinds[i] == 'location',
            ),
        'Invalid scene participants or location',
      );
  }
}

/// Apply uniqueness after all changes and reveals at the same boundary.
/// Counts are diagnostic only. A legitimate fifth appointment must pass.
Map<String, int> checkActive(
  Iterable<Json> records,
  IdentityGroups groups, {
  bool legacyRelations = false,
}) {
  final appointments = <String, int>{};
  final seen = <Record>{};
  final counts = <String, int>{};
  String? canon(dynamic id) => id == null ? null : groups.canonical(id);
  for (final r in records) {
    final type = r['type'];
    final speaker = canon(r['attributed_to_id']);
    final owner = canon(r['entity_id']);
    if (type == 'core_traits') {
      final n = counts[owner!] = (counts[owner] ?? 0) + 1;
      require(n <= 3, 'Too many core traits for $owner');
    }
    if (!legacyRelations && r['category'] == 'hierarchy') {
      final source = canon(r['source_id'])!;
      final target = canon(r['target_id'])!;
      require(
        seen.add(('hierarchy', source, target, speaker)),
        'Duplicate hierarchy $source -> $target for $speaker. Use supersede.',
      );
      appointments[source] = (appointments[source] ?? 0) + 1;
      continue;
    }
    final key = switch (type) {
      'names' || 'disambiguators' => (type, r['entity_id']),
      'core_traits' => (type, owner, r['value'], speaker),
      'relationships' => (
        type,
        canon(r['source_id']),
        canon(r['target_id']),
        r['category'],
        r['label'],
        speaker,
        r['era_id'],
      ),
      _ => null,
    };
    if (key != null) require(seen.add(key), 'Duplicate current fact $key');
  }
  return appointments;
}

void checkTransition(
  SeriesTransition change,
  SeriesRecord target,
  Map<String, Json> records,
  IdentityGroups groups, {
  bool legacyRelations = false,
}) {
  final t = change.json;
  final old = target.json;
  String? canon(dynamic id) => id == null ? null : groups.canonical(id);
  if (!legacyRelations && t['attributed_to_id'] != null) {
    require(
      canon(t['attributed_to_id']) == canon(old['attributed_to_id']),
      "cross_speaker_${t['action']}: ${target.id}",
    );
  }
  require(
    !target.explicit || t['assertion'] == 'explicit',
    'Weak change to ${target.id}',
  );
  switch (t['action']) {
    case 'resolve':
      require(
        target.ongoing && t['assertion'] == 'explicit',
        'Only an ongoing scene can be explicitly resolved',
      );
    case 'retract':
      require(target.type != 'names', 'Replace the primary name instead');
      if (!legacyRelations && old['category'] == 'hierarchy') {
        require(
          t['assertion'] == 'explicit',
          'Withdrawal needs explicit evidence',
        );
        final replaced = records.values.any(
          (r) =>
              r != old &&
              r['category'] == 'hierarchy' &&
              r['section_id'] == t['section_id'] &&
              r['visible_from_paragraph_id'] ==
                  t['visible_from_paragraph_id'] &&
              [
                'source_id',
                'target_id',
                'attributed_to_id',
              ].every((k) => canon(old[k]) == canon(r[k])),
        );
        require(!replaced, 'Use supersede for a change of post');
      }
    case 'supersede':
      final next = records[change.replacement];
      if (next == null ||
          next == old ||
          next['section_id'] != t['section_id'] ||
          next['resolved_by'] != null ||
          next['type'] != target.type) {
        throw FormatException('Invalid replacement for ${target.id}');
      }
      bool same(String k) => canon(old[k]) == canon(next[k]);
      require(
        same('attributed_to_id'),
        'cross_speaker_supersede: ${target.id}',
      );
      if (target.type == 'relationships') {
        require(
          same('target_id'),
          'cross_target_relationship_supersede: ${target.id}',
        );
      }
      require(
        !target.explicit || next['assertion'] == 'explicit',
        'Invalid replacement for ${target.id}',
      );
      final matches = switch (target.type) {
        'state_slots' => same('entity_id') && old['slot'] == next['slot'],
        'core_traits' => same('entity_id'),
        'relationships' =>
          same('source_id') && old['category'] == next['category'],
        'names' ||
        'aliases' ||
        'disambiguators' => old['entity_id'] == next['entity_id'],
        'scenes' => next['temporal_context'] == old['temporal_context'],
        'identity_links' => {
          old['source_id'],
          old['target_id'],
        }.containsAll([next['source_id'], next['target_id']]),
        _ => false,
      };
      require(matches, 'Incompatible replacement for ${target.id}');
    default:
      throw FormatException("Invalid action ${t['action']}");
  }
}
