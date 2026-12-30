import 'dart:math';

import 'era_timeline.dart';
import 'series_model.dart';
import 'series_snapshot.dart';
import 'series_validation.dart';
import 'timeline_chapter.dart';

typedef TimelineMerge = ({
  Json section,
  Json snapshot,
  Map<String, String> idMap,
  List<({Json dead, Json alive})> reversals,
  List<Json> warnings,
});

/// All work happens on a private projection. The caller can append the
/// returned section only after every reading boundary has passed validation.
TimelineMerge mergeTimelineChapter({
  required List<Json> sections,
  required String sectionId,
  required Map<String, String> paragraphs,
  required Json draft,
  Set<String>? visibleIds,
  Set<String> keepOpen = const {},
  List<Json> sceneLinks = const [],
  List<Json> distinctPairs = const [],
  int reviewVersion = 0,
  bool replay = false,
  Set<String> droppedTags = const {},
}) {
  final view = SeriesProjection();
  for (final section in sections) {
    view.append(section);
  }
  final chapter = TimelineChapter(
    view.timeline,
    ChapterSource(
      sectionId,
      paragraphs,
      legacyReplay: replay && reviewVersion < 2,
    ),
  );
  final legacyV3 = reviewVersion > 0 && reviewVersion < 4;
  final data = chapter.prepare(draft, legacyEraDefault: legacyV3);
  final ids = <String, String>{...chapter.ids};
  final kinds = {
    for (final e in view.entities.values)
      e['id'] as String: e['kind'] as String,
  };
  final counts = {'f': view.history.length, 't': view.transitions.length};
  for (final id in kinds.keys) {
    counts[id[0]] = (counts[id[0]] ?? 0) + 1;
  }
  String allocate(String ref, String prefix) {
    final n = counts[prefix] = (counts[prefix] ?? 0) + 1;
    final width = prefix == 'f' || prefix == 't' ? 6 : 3;
    return ids[ref] = prefix + n.toString().padLeft(width, '0');
  }

  final added = <Json>[];
  final entities = <String, String>{};
  for (final e in rowsOf(data, 'new_entities')) {
    final kind = e['kind'] as String;
    final ref = e['local_id'] as String;
    final id = allocate(ref, entityPrefixes[kind]!);
    entities[ref] = id;
    kinds[id] = kind;
    added.add({'id': id, 'kind': kind, 'section_id': sectionId});
  }
  for (final table in ['names', 'disambiguators']) {
    final owners = rowsOf(data, table).map((r) => r['entity_id']).toSet();
    if (table == 'disambiguators' && reviewVersion >= 2) {
      require(
        droppedTags.every(
          (id) => entities.containsKey(id) && !owners.contains(id),
        ),
        'Invalid reviewed omission',
      );
      owners.addAll(droppedTags);
    }
    require(owners.containsAll(entities.keys), 'New entity missing $table');
  }
  String entity(String ref) {
    if (entities[ref] case final id?) return id;
    require(
      view.entities.containsKey(ref) && (visibleIds?.contains(ref) ?? true),
      'Unknown or hidden entity $ref',
    );
    return ref;
  }

  final facts = <Json>[];
  final changes = rowsOf(data, 'transitions');
  for (final table in factFields.keys) {
    for (final row in rowsOf(data, table)) {
      row['section_id'] = sectionId;
      for (final key in entityFields) {
        if (row[key] case String ref) row[key] = entity(ref);
      }
      for (final key in entityLists) {
        if (row[key] case List refs) {
          row[key] = refs.cast<String>().map(entity).toList();
        }
      }
      if (table == 'transitions') continue;
      row['type'] = table;
      checkOwners(row, kinds);
      facts.add(row);
    }
  }
  require(
    facts.isNotEmpty || changes.isNotEmpty || chapter.eras.isNotEmpty,
    'Empty chapter delta',
  );
  _orderByVisibility(
    facts,
    changes,
    view,
    chapter.starts,
    entities.values.toSet(),
    paragraphs,
    reviewVersion,
  );
  final fresh = <String, String>{};
  for (final row in facts) {
    final local = row.remove('local_id') as String;
    row['id'] = fresh[local] = allocate(local, 'f');
  }
  for (final row in changes) {
    final target = row['target_record_id'] as String;
    require(
      fresh.containsKey(target) ||
          (view.records.containsKey(target) &&
              (visibleIds?.contains(target) ?? true)),
      'Inactive or hidden target $target',
    );
    row['target_record_id'] = fresh[target] ?? target;
    if (row['replacement_record_id'] case String ref) {
      row['replacement_record_id'] = fresh[ref]!;
    }
    row['id'] = allocate(row.remove('local_id'), 't');
  }
  require(
    distinctPairs.isEmpty || reviewVersion >= 3,
    'Unreviewed distinct pairs',
  );
  final section = <String, dynamic>{
    'schema_version': timelineVersion,
    'section_id': sectionId,
    'era_id': chapter.eraId,
    'eras': chapter.eras,
    'entities': added,
    'records': facts,
    'transitions': changes,
    if (distinctPairs.isNotEmpty)
      'distinct_pairs': _distinctPairs(
        distinctPairs,
        chapter.source,
        facts,
        fresh,
        view,
        visibleIds,
        kinds,
      ),
    if (sceneLinks.isNotEmpty)
      'scene_links': _sceneLinks(
        sceneLinks,
        chapter.source,
        facts,
        fresh,
        view,
        visibleIds,
      ),
  };
  final goals = [
    if (reviewVersion >= 2)
      for (final r in view.records.values)
        if (TimelineChapter.isGoal(r)) r,
  ];
  try {
    view.append(
      section,
      validate: true,
      legacyRelations: replay && reviewVersion < 3,
    );
  } on TimelineReview catch (error) {
    // Only a rejected preview needs to address a specific draft edge or
    // transition. Never put local IDs in the immutable section.
    for (final issue in error.issues) {
      if (issue['kind'] == 'era_cycle' || issue['kind'] == 'era_conflict') {
        final refs = {for (final e in ids.entries) e.value: e.key};
        for (final k in ['earlier', 'later', 'change_id', 'target']) {
          if (refs.containsKey(issue[k])) issue[k] = refs[issue[k]];
        }
      }
    }
    rethrow;
  }
  if (distinctPairs.isNotEmpty) {
    for (final pair in rowsOf(section, 'distinct_pairs')) {
      require(
        view.groups.canonical(pair['source_id']) !=
            view.groups.canonical(pair['target_id']),
        'Conflicting keep and link decisions',
      );
    }
  }
  chapter.checkOpenItems(
    section,
    ids,
    view.records,
    view.groups,
    keepOpen,
    reviewVersion: reviewVersion,
    priorGoals: goals,
  );
  return (
    section: section,
    snapshot: view.toJson(),
    idMap: ids,
    reversals: view.reversals,
    warnings: view.hierarchyPeaks.values.toList(),
  );
}

/// A fact cannot precede its era, its last citation, referenced people's
/// introductions, a relevant identity reveal, or the other half of a change.
void _orderByVisibility(
  List<Json> facts,
  List<Json> changes,
  SeriesProjection view,
  Map<String, int> starts,
  Set<String> newEntities,
  Map<String, String> paragraphs,
  int reviewVersion,
) {
  final legacyV3 = reviewVersion > 0 && reviewVersion < 4;
  final rows = [...facts, ...changes];
  final order = {for (final (i, row) in rows.indexed) row: i};
  final byId = {for (final r in facts) r['local_id']: r};
  final points = <Json, int>{};
  final dependencies = <Json, Set<Json>>{};
  void after(Json row, Json? other) {
    if (other != null && other != row) (dependencies[row] ??= {}).add(other);
  }

  for (final row in rows) {
    points[row] = [
      starts[row['era_id']] ?? 0,
      for (final e in rowsOf(row, 'evidence'))
        paragraphNumber(e['paragraph_id']),
      if (row['reveal_paragraph_id'] case String reveal)
        paragraphNumber(reveal),
      if (row['end_paragraph_id'] case String end) paragraphNumber(end),
    ].reduce(max);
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
  final names = <String, Set<String>>{};
  final primaryNames = <String, Json>{};
  final introducers = <String, List<Json>>{};
  final renames = <String, Json>{};
  final links = facts.where((row) => SeriesRecord(row).confirmedLink).toList();
  for (final r in [...view.records.values, ...facts]) {
    if (r['type'] == 'names' || r['type'] == 'aliases') {
      (names[r['entity_id']] ??= {}).add(r['value']);
    }
    if (r['local_id'] == null) continue;
    final isReplacement = replacements.contains(r['local_id']);
    if (r['type'] == 'names') {
      if (isReplacement) {
        renames[r['entity_id']] = r;
      } else {
        primaryNames[r['entity_id']] = r;
        (introducers[r['entity_id']] ??= []).add(r);
      }
    } else if (!legacyV3 &&
        r['type'] == 'aliases' &&
        !isReplacement &&
        newEntities.contains(r['entity_id'])) {
      (introducers[r['entity_id']] ??= []).add(r);
    }
  }
  final firstCharPos = <String, int?>{};
  int? charFirst(String ch) => firstCharPos.putIfAbsent(ch, () {
    int? first;
    for (final p in paragraphs.entries) {
      if (!p.value.contains(ch)) continue;
      final n = paragraphNumber(p.key);
      if (first == null || n < first) first = n;
    }
    return first;
  });

  final introDeps = <Json, Set<String>>{};
  for (final row in rows) {
    final target = row['target_record_id'];
    final old = byId[target] ?? view.records[target];
    final refs = {
      ...referencedEntities(row),
      if (old != null) ...referencedEntities(old),
    };
    // In reviewed chapters the text guard sees the *original* boundary.
    // A stray name must not hide its own violation by delaying a whole
    // tag, scene or state until the later link. Structural joins still wait.
    final guarded =
        reviewVersion >= 2 &&
        const {
          'disambiguators',
          'state_slots',
          'core_traits',
          'relationships',
          'scenes',
        }.contains(row['type']);
    final withdrawal =
        reviewVersion >= 2 &&
        row['action'] == 'retract' &&
        row['assertion'] == 'explicit' &&
        view.records[target]?['type'] == 'state_slots';
    final rowText = [
      for (final key in ['value', 'label', 'description', 'summary'])
        if (row[key] case String s) s,
      if (row['hooks'] case List hooks) ...hooks.cast<String>(),
      for (final e in rowsOf(row, 'evidence')) e['quote'] as String,
    ];
    for (final ref in refs) {
      if (legacyV3) {
        after(row, primaryNames[ref]);
      } else if (introducers[ref] case final labels?) {
        // Wait for at least one visible name or alias of a new entity.
        if (!labels.contains(row)) {
          (introDeps[row] ??= {}).add(ref);
        }
        // In unreviewed chapters (or transitions not scanned by A+), keep
        // a row that already mentions a late primary name from leaking it.
        if ((reviewVersion == 0 || row['action'] != null) &&
            row['type'] != 'names') {
          final primary = primaryNames[ref];
          if (primary != null && primary != row) {
            final name = primary['value'] as String;
            final unseenSingle =
                name.runes.length == 1 &&
                (charFirst(name) == null || charFirst(name)! > points[row]!);
            if ((name.runes.length >= 2 || unseenSingle) &&
                rowText.any((s) => s.contains(name))) {
              after(row, primary);
            }
          }
        }
      }
      if (!guarded && !withdrawal && row['type'] != 'names') {
        after(row, renames[ref]);
      }
    }
    if (withdrawal) {
      for (final label in facts.where(
        (r) => r['type'] == 'names' || r['type'] == 'aliases',
      )) {
        if ([
          row['description'],
          for (final e in rowsOf(row, 'evidence')) e['quote'],
        ].any((s) => s.contains(label['value']))) {
          after(row, label);
        }
      }
    }
    // Preserve separate trajectories until a row actually joins the two
    // identities or uses the other person's name.
    for (final link in links) {
      final a = link['source_id'], b = link['target_id'];
      if (!refs.contains(a) && !refs.contains(b)) continue;
      final own = refs.contains(a) ? a : b;
      final other = names[own == a ? b : a] ?? const <String>{};
      // A shared callsign isn't a reveal. Preserve the separate early
      // introduction if this identity already uses that name in its own
      // right. A later alias cannot grant retrospective permission.
      final shared = <String>{};
      if (reviewVersion != 0) {
        final ownLabels = legacyV3
            ? [?primaryNames[own]]
            : introducers[own] ?? const <Json>[];
        for (final label in ownLabels) {
          if ((legacyV3 || points[label]! <= points[row]!) &&
              rowsOf(label, 'evidence').every(
                (e) => paragraphNumber(e['paragraph_id']) <= points[row]!,
              )) {
            shared.add(label['value'] as String);
          }
        }
      }
      final text = [
        for (final key in ['value', 'label', 'description', 'summary'])
          if (!guarded || key == 'label')
            if (row[key] case String s) s,
        if (row['hooks'] case List hooks) ...hooks.cast<String>(),
        if (!guarded)
          for (final e in rowsOf(row, 'evidence')) e['quote'] as String,
      ];
      if ((refs.contains(a) && refs.contains(b)) ||
          text.any(
            (s) =>
                other.any((name) => !shared.contains(name) && s.contains(name)),
          )) {
        after(row, link);
      }
    }
  }
  // Monotone propagation handles joint reveals, two-way replacements, and
  // earliest-visible entity introductions.
  var changed = true;
  while (changed) {
    changed = false;
    for (final entry in dependencies.entries) {
      for (final other in entry.value) {
        if (points[entry.key]! < points[other]!) {
          points[entry.key] = points[other]!;
          changed = true;
        }
      }
    }
    for (final entry in introDeps.entries) {
      for (final ref in entry.value) {
        final earliest = introducers[ref]!.map((r) => points[r]!).reduce(min);
        if (points[entry.key]! < earliest) {
          points[entry.key] = earliest;
          changed = true;
        }
      }
    }
  }
  for (final row in rows) {
    row['visible_from_paragraph_id'] = paragraphId(points[row]!);
  }
  int compare(Json a, Json b) {
    final diff = points[a]!.compareTo(points[b]!);
    return diff == 0 ? order[a]!.compareTo(order[b]!) : diff;
  }

  facts.sort(compare);
  changes.sort(compare);
}

/// A confirmed echo is a pointer, never a rewrite of the historical scene.
/// The extra evidence can disclose the connection later than the new scene.
List<Json> _sceneLinks(
  List<Json> links,
  ChapterSource source,
  List<Json> facts,
  Map<String, String> fresh,
  SeriesProjection prior,
  Set<String>? visible,
) {
  final seen = <(String, String)>{};
  return links.map((link) {
    checkFields(link, ['source_id', 'target_id', 'evidence']);
    final from = fresh[link['source_id']];
    final to = textOf(link['target_id'], 'target_id');
    final scene = facts
        .where((r) => r['id'] == from && r['type'] == 'scenes')
        .singleOrNull;
    final old =
        prior.records[to] ??
        prior.history
            .where((r) => r['id'] == to && !SeriesRecord(r).current)
            .singleOrNull;
    if (scene == null ||
        old?['type'] != 'scenes' ||
        !(visible?.contains(to) ?? true) ||
        !seen.add((from!, to))) {
      throw const FormatException('Invalid scene association');
    }
    final evidence = source.evidence(link['evidence']);
    final at = evidence
        .map((e) => source.position(e['paragraph_id']))
        .reduce(max);
    require(
      at >= source.position(scene['start_paragraph_id']),
      'Premature association',
    );
    return <String, dynamic>{
      'section_id': source.sectionId,
      'source_id': from,
      'target_id': to,
      'evidence': evidence,
      'visible_from_paragraph_id': paragraphId(
        max(at, source.position(scene['visible_from_paragraph_id'])),
      ),
    };
  }).toList();
}

/// Keep uses the two reviewed label references, never caller-chosen
/// provisional entity numbers. A simultaneous remap can renumber both.
List<Json> _distinctPairs(
  List<Json> pairs,
  ChapterSource source,
  List<Json> facts,
  Map<String, String> fresh,
  SeriesProjection prior,
  Set<String>? visible,
  Map<String, String> kinds,
) {
  final labels = {
    for (final r in facts)
      if (r['type'] == 'names' || r['type'] == 'aliases') r['id']: r,
  };
  final seen = <(String, String)>{};
  final result = <Json>[];
  for (final pair in pairs) {
    checkFields(pair, [
      'source_label',
      'target_label',
      'visible_from_paragraph_id',
    ]);
    final at = source.position(pair['visible_from_paragraph_id']);
    String owner(String field, {bool localOnly = false}) {
      final ref = textOf(pair[field], field);
      final row =
          labels[fresh[ref]] ??
          (!localOnly && (visible?.contains(ref) ?? true)
              ? prior.records[ref]
              : null);
      if (row == null ||
          !const {'names', 'aliases'}.contains(row['type']) ||
          (row['section_id'] == source.sectionId &&
              source.position(row['visible_from_paragraph_id']) > at)) {
        throw FormatException('Invalid or premature distinct label $ref');
      }
      return row['entity_id'];
    }

    final a = owner('source_label', localOnly: true), b = owner('target_label');
    require(a != b && kinds[a] == kinds[b], 'Invalid distinct pair');
    if (!seen.add(entityPair(a, b))) continue;
    result.add({
      'section_id': source.sectionId,
      'source_id': a,
      'target_id': b,
      'visible_from_paragraph_id': paragraphId(at),
    });
  }
  return result;
}
