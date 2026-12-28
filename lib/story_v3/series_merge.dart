import 'dart:math';

import 'series_model.dart';
import 'series_snapshot.dart';
import 'series_validation.dart';
import 'story_matching.dart';

const currentMergeVersion = 2;

class V3MergeResult {
  const V3MergeResult(
    this.section,
    this.snapshot,
    this.idMap,
    this.counters,
    this.repairs,
  );
  final V3Json section;
  final V3Json snapshot;
  final Map<String, String> idMap;
  final Map<String, int> counters;
  final List<V3Json> repairs;
}

/// Takes an adjudicated draft, with the exact allowlist authorized for this
/// request. [entityRemap] is only for duplicate spellings of an existing
/// entity. Separately introduced identities always require an explicit link.
/// No mutation is made to the caller's inputs or to prior chapters.
V3MergeResult mergeChapter({
  required List<V3Json> sections,
  required String sectionId,
  required Map<String, String> paragraphs,
  required V3Json draft,
  required Set<String> visibleIds,
  int mergeVersion = currentMergeVersion,
  Map<String, int> counters = const {},
  Map<String, String> entityRemap = const {},
}) {
  if (mergeVersion != 1 && mergeVersion != currentMergeVersion) {
    throw FormatException('Unknown merge version $mergeVersion');
  }
  final repairs = <V3Json>[];
  final data = checkedChapterDraft(draft, sectionId, paragraphs, repairs);
  final projection = SeriesProjection();
  for (final section in sections) {
    projection.append(section);
  }
  final maxIds = {
    for (final prefix in ['c', 'g', 'l', 'f', 't']) prefix: 0,
  };
  for (final rows in [
    projection.entities.values,
    projection.history,
    projection.transitions,
  ]) {
    for (final row in rows) {
      final id = row['id'] as String;
      maxIds[id[0]] = max(maxIds[id[0]]!, int.parse(id.substring(1)));
    }
  }
  for (final entry in counters.entries) {
    if (maxIds[entry.key] != entry.value) {
      throw FormatException('Stale counter ${entry.key}');
    }
  }

  final ids = <String, String>{};
  String allocate(String local, String prefix) {
    final n = maxIds[prefix]! + 1;
    maxIds[prefix] = n;
    return ids[local] =
        prefix +
        n.toString().padLeft(prefix == 'f' || prefix == 't' ? 6 : 3, '0');
  }

  final added = <V3Json>[];
  final kinds = {
    for (final e in projection.entities.values)
      e['id'] as String: e['kind'] as String,
  };
  for (final entity in v3Rows(data, 'new_entities')) {
    final local = entity['local_id'] as String;
    final kind = EntityKind.values.byName(entity['kind']);
    final existing = entityRemap[local];
    if (existing != null) {
      if (kinds[existing] != kind.name || !visibleIds.contains(existing)) {
        throw FormatException('Invalid remap $local → $existing');
      }
      ids[local] = existing;
    } else {
      final id = allocate(local, kind.prefix);
      kinds[id] = kind.name;
      added.add({'id': id, 'kind': kind.name, 'section_id': sectionId});
    }
  }
  if (!ids.keys.toSet().containsAll(entityRemap.keys)) {
    throw const FormatException('Remap must refer to a new entity');
  }
  for (final table in ['names', 'disambiguators']) {
    final owners = v3Rows(data, table).map((row) => row['entity_id']).toSet();
    if (!owners.containsAll(ids.keys)) {
      throw FormatException('New entity missing $table');
    }
  }

  String entityId(String ref) {
    if (ids[ref] case final mapped?) return mapped;
    if (visibleIds.contains(ref) && projection.entities.containsKey(ref)) {
      return ref;
    }
    throw FormatException('Unknown or invisible entity $ref');
  }

  final facts = <V3Json>[];
  final changes = v3Rows(data, 'transitions');
  for (final table in [...v3RecordTables, 'transitions']) {
    for (final row in v3Rows(data, table)) {
      final owner = row['entity_id'];
      final remapped = entityRemap.containsKey(owner);
      if (table == 'identity_links' &&
          (entityRemap.containsKey(row['source_id']) ||
              entityRemap.containsKey(row['target_id']))) {
        throw const FormatException(
          'An independent identity cannot be remapped',
        );
      }
      row['section_id'] = sectionId;
      for (final key in v3EntityFields) {
        if (row[key] case String ref) row[key] = entityId(ref);
      }
      for (final key in v3EntityLists) {
        if (row[key] case List refs) {
          final values = refs.cast<String>().map(entityId).toList();
          if (values.toSet().length != values.length) {
            throw FormatException('Duplicate $key after remap');
          }
          row[key] = values;
        }
      }
      if (table == 'transitions') continue;
      row['type'] = table;
      validateEntityKinds(SeriesRecord(row), kinds);

      if (remapped) {
        // A duplicate introduction cannot silently rewrite the old card.
        if (table == 'disambiguators') continue;
        if (table == 'names' || table == 'aliases') {
          final duplicate = projection.records.values.any(
            (r) =>
                (r['type'] == 'names' || r['type'] == 'aliases') &&
                r['entity_id'] == row['entity_id'] &&
                r['value'] == row['value'],
          );
          if (duplicate) continue;
          if (table == 'names') row['type'] = 'aliases';
        }
      }
      facts.add(row);
    }
  }

  if (facts.isEmpty && changes.isEmpty) {
    throw const FormatException(
      'A chapter needs at least one fact or transition',
    );
  }
  _orderByVisibility(facts, changes, projection, mergeVersion);
  final newFacts = <String, String>{};
  for (final row in facts) {
    final local = row.remove('local_id') as String;
    row['id'] = newFacts[local] = allocate(local, 'f');
  }
  for (final change in changes) {
    final target = change['target_record_id'] as String;
    if (!newFacts.containsKey(target) &&
        (!visibleIds.contains(target) ||
            !projection.records.containsKey(target))) {
      throw FormatException('Inactive or invisible transition target $target');
    }
    change['target_record_id'] = newFacts[target] ?? target;
    if (change['replacement_record_id'] case String local) {
      if (!newFacts.containsKey(local)) {
        throw FormatException('Invalid replacement $local');
      }
      change['replacement_record_id'] = newFacts[local];
    }
    change['id'] = allocate(change.remove('local_id'), 't');
  }
  final section = <String, dynamic>{
    'section_id': sectionId,
    'entities': added,
    'records': facts,
    'transitions': changes,
  };
  projection.append(section, validate: true);
  return V3MergeResult(section, projection.toJson(), ids, maxIds, repairs);
}

int _lastEvidence(V3Json row) {
  final marks = [
    for (final e in v3Rows(row, 'evidence')) e['paragraph_id'] as String,
    if (row['reveal_paragraph_id'] case String reveal) reveal,
    if (row['end_paragraph_id'] case String end) end,
  ];
  return marks.map(paragraphNumber).reduce(max);
}

/// Compute a single visibility boundary for every dependent row. In
/// particular, neither half of a supersession may become visible alone.
void _orderByVisibility(
  List<V3Json> facts,
  List<V3Json> changes,
  SeriesProjection prior,
  int mergeVersion,
) {
  final rows = [...facts, ...changes];
  final index = {for (final (i, r) in rows.indexed) r: i};
  final byId = {for (final row in facts) row['local_id']: row};
  final points = {for (final row in rows) row: _lastEvidence(row)};
  final dependencies = <V3Json, Set<V3Json>>{};
  void after(V3Json row, V3Json? other) {
    if (other != null && other != row) (dependencies[row] ??= {}).add(other);
  }

  final replacements = <String>{};
  for (final change in changes) {
    after(change, byId[change['target_record_id']]);
    if (change['replacement_record_id'] case String ref) {
      final replacement = byId[ref];
      if (replacement == null || !replacements.add(ref)) {
        throw FormatException('Unknown or reused replacement $ref');
      }
      after(change, replacement);
      after(replacement, change);
    }
  }

  final introductions = <String, V3Json>{};
  final renames = <String, V3Json>{};
  final links = <SeriesRecord>[];
  for (final row in facts) {
    final fact = SeriesRecord(row);
    if (fact.confirmedLink) links.add(fact);
    if (fact.type != 'names') continue;
    if (replacements.contains(row['local_id'])) {
      renames[fact.subject] = row;
    } else {
      introductions[fact.subject] = row;
    }
  }

  // A later direct primary-name replacement can inadvertently let an early
  // alias, event or tag disclose the link. Hold all such new attachments at
  // the reveal. Independent IDs retain their earlier, separate trajectories.
  final knownNames = <String, Set<String>>{};
  if (links.isNotEmpty) {
    for (final row in [...prior.records.values, ...facts]) {
      if (row['type'] == 'names' ||
          (row['type'] == 'aliases' && row.containsKey('id'))) {
        (knownNames[row['entity_id']] ??= {}).add(row['value']);
      }
    }
  }
  // Version 1 delayed even an independent withdrawal until a later rename.
  // Version 2 grants a narrow exception for an already known state slot.
  // Text can reveal a new identity even without a structured entity reference.
  final priorNames = {
    for (final r in prior.records.values)
      if (r['type'] == 'names' || r['type'] == 'aliases')
        (prior.groups.canonical(r['entity_id']), normalizedName(r['value'])),
  };
  final newLabels = facts.where(
    (r) =>
        (r['type'] == 'names' || r['type'] == 'aliases') &&
        !priorNames.contains((
          prior.groups.canonical(r['entity_id']),
          normalizedName(r['value']),
        )),
  );
  for (final row in rows) {
    final target =
        prior.records[row['target_record_id']] ?? byId[row['target_record_id']];
    final refs = {
      ...referencedEntities(row),
      if (target != null) ...referencedEntities(target),
    };
    var independent =
        mergeVersion >= 2 &&
        row['action'] == 'retract' &&
        row['assertion'] == 'explicit' &&
        target?['type'] == 'state_slots' &&
        prior.records.containsKey(row['target_record_id']) &&
        refs.every(prior.entities.containsKey);
    if (independent) {
      final text = [
        row['description'] as String,
        for (final e in v3Rows(row, 'evidence')) e['quote'] as String,
      ].map(normalizedName).toList();
      bool mentions(String name) {
        final normalized = normalizedName(name);
        return normalized.isNotEmpty && text.any((s) => s.contains(normalized));
      }

      for (final label in newLabels) {
        if (mentions(label['value'])) {
          independent = false;
          after(row, label);
        }
      }
      for (final link in links) {
        for (final endpoint in [link.source, link.target]) {
          if (refs.contains(endpoint) ||
              (knownNames[endpoint]?.any(mentions) ?? false)) {
            independent = false;
            after(row, link.json);
          }
        }
      }
    }
    for (final ref in refs) {
      after(row, introductions[ref]);
      if (!independent && row['type'] != 'names') after(row, renames[ref]);
    }
    for (final link in links) {
      final source = refs.contains(link.source);
      final dest = refs.contains(link.target);
      if (!source && !dest) continue;
      final opposite =
          knownNames[source ? link.target : link.source] ?? const <String>{};
      final text = [
        for (final key in [
          'value',
          'label',
          'description',
          'summary',
          'question',
        ])
          if (row[key] case String s) s,
        if (row['hooks'] case List hooks) ...hooks.cast<String>(),
      ];
      if ((source && dest) || text.any((s) => opposite.any(s.contains))) {
        after(row, link.json);
      }
    }
  }

  // Monotone maxima on a finite set of evidence points. Bidirectional
  // dependencies (supersessions) converge to one shared cutoff.
  bool changed;
  do {
    changed = false;
    for (final entry in dependencies.entries) {
      for (final other in entry.value) {
        if (points[entry.key]! < points[other]!) {
          points[entry.key] = points[other]!;
          changed = true;
        }
      }
    }
  } while (changed);
  for (final row in rows) {
    row['visible_from_paragraph_id'] =
        'p${points[row].toString().padLeft(4, '0')}';
  }
  int compare(V3Json a, V3Json b) {
    final order = points[a]!.compareTo(points[b]!);
    return order != 0 ? order : index[a]!.compareTo(index[b]!);
  }

  facts.sort(compare);
  changes.sort(compare);
}
