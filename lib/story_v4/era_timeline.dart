import 'series_model.dart';

/// Local review items. A rejected chapter never becomes part of the log.
class TimelineReview extends FormatException {
  TimelineReview(this.issues)
    : super('Timeline review required: ${issues.first['kind']}');
  final List<Json> issues;
}

/// Only the already-read prefix lives here. Direct edges retain their own
/// evidence in the chapter log, independently of either endpoint's debut.
class EraTimeline {
  final _labels = <String, String>{};
  final _after = <String, Set<String>>{};
  final _states = <String, Json>{};
  String? defaultEra;

  int get length => _labels.length;
  bool known(String id) => _labels.containsKey(id);

  List<Json> get directory => [
    for (final entry in _labels.entries)
      {
        'era_id': entry.key,
        'label': entry.value,
        'after': _after[entry.key]!.toList(),
      },
  ];

  bool earlier(String a, String b) {
    final seen = <String>{};
    bool visit(String node) =>
        seen.add(node) && _after[node]!.any((id) => id == a || visit(id));
    return visit(b);
  }

  void reveal(Iterable<Json> rows) {
    // All declarations at one boundary are visible before their edges.
    for (final r in rows) {
      if (r['label'] case String label) {
        final id = r['era_id'] as String;
        if (known(id)) throw FormatException('Duplicate era $id');
        _labels[id] = label;
        _after[id] = {};
      }
    }
    for (final r in rows) {
      final id = r['era_id'] as String;
      void connect(String from, String to, String direction) {
        if (!known(from) || !known(to)) {
          throw FormatException('Unrevealed era in $from < $to');
        }
        if (from == to || earlier(to, from)) {
          throw TimelineReview([
            {
              'kind': 'era_cycle',
              'direction': direction,
              'earlier': from,
              'later': to,
              'evidence': r['evidence'],
              'eras': directory,
            },
          ]);
        }
        _after[to]!.add(from);
      }

      if (!known(id)) throw FormatException('Unrevealed era $id');
      for (final prev in r['after']) {
        connect(prev, id, 'after');
      }
      for (final next in r['before']) {
        connect(id, next, 'before');
      }
    }
  }

  /// An explicit action cannot bypass the partial order. The replacement
  /// and the action must describe the same change, at the same story time.
  void checkTransition(
    SeriesTransition change,
    SeriesRecord old,
    Map<String, Json> records,
  ) {
    if (!const {
      'state_slots',
      'relationships',
      'core_traits',
      'scenes',
    }.contains(old.type)) {
      return;
    }
    final era = change.json['era_id'] as String;
    final prior = old.json['era_id'] as String;
    if (!old.current ||
        (era != prior && !earlier(prior, era)) ||
        (change.replacement != null &&
            records[change.replacement]?['era_id'] != era)) {
      throw TimelineReview([
        {
          'kind': 'era_conflict',
          'change_id': change.json['id'],
          'target': old.id,
          'target_era_id': prior,
          'era_id': era,
          'evidence': change.json['evidence'],
        },
      ]);
    }
  }

  void track(Json row) => _states[row['id']] = row;

  void endState(SeriesRecord target, SeriesTransition change) {
    _states.remove(target.id);
    if (change.replacement != null) return;
    // A withdrawal is also dated. An earlier chapter read later cannot
    // revive the expired goal, even if no successor is known yet.
    track({
      ...target.json,
      ...change.json,
      'entity_id': target.subject,
      'attributed_to_id': target.json['attributed_to_id'],
      'withdrawn': true,
    });
  }

  /// Per identity, slot and source, retain all maximal visible eras. This
  /// also runs on edge-only chapters and identity reveals. Never remove a
  /// row from history, or use a numeric era ID as a chronological tiebreak.
  void selectStates(Map<String, Json> records, IdentityGroups groups) {
    final slots = <(String, String, String?), List<Json>>{};
    for (final row in _states.values) {
      final speaker = row['attributed_to_id'] as String?;
      final key = (
        groups.canonical(row['entity_id']),
        row['slot'] as String,
        speaker == null ? null : groups.canonical(speaker),
      );
      (slots[key] ??= []).add(row);
    }
    for (final rows in slots.values) {
      for (final old in rows) {
        var active = old['withdrawn'] != true;
        for (final next in rows) {
          if (identical(old, next)) continue;
          final a = old['era_id'] as String;
          final b = next['era_id'] as String;
          if (a == b) {
            final section = compareSeriesSections(
              old['section_id'],
              next['section_id'],
            );
            final order = section != 0
                ? section
                : paragraphNumber(old['visible_from_paragraph_id']).compareTo(
                    paragraphNumber(next['visible_from_paragraph_id']),
                  );
            if (order > 0) continue;
            if (order == 0 && next['withdrawn'] == true) continue;
            if (order == 0 && old['withdrawn'] != true) {
              throw TimelineReview([
                {
                  'kind': 'simultaneous_states',
                  'target': old['id'],
                  'other': next['id'],
                  'era_id': a,
                },
              ]);
            }
          } else if (!earlier(a, b)) {
            continue;
          }
          if (old['withdrawn'] != true &&
              old['assertion'] == 'explicit' &&
              next['assertion'] != 'explicit') {
            throw TimelineReview([
              {
                'kind': 'weak_replacement',
                'target': old['id'],
                'other': next['id'],
              },
            ]);
          }
          active = false;
          // Rows masked only by a revealed identity must be recoverable
          // if that link is subsequently disproved.
          if (old['entity_id'] == next['entity_id'] &&
              old['attributed_to_id'] == next['attributed_to_id']) {
            _states.remove(old['id']);
          }
          break;
        }
        if (active) {
          records[old['id']] = old;
        } else {
          records.remove(old['id']);
        }
      }
    }
  }
}

/// A card is a view of an already bounded snapshot. A future entity ID,
/// including one on the far side of an unrevealed link, matches nothing.
Json timelineCard(Json snapshot, String entityId) {
  final ids = {entityId};
  for (final group in snapshot['identity_groups'] as List) {
    if (group.contains(entityId)) ids.addAll(group.cast<String>());
  }
  final labels = {
    for (final era in rowsOf(snapshot, 'eras')) era['era_id']: era['label'],
  };
  Json tagged(Json row) => {
    ...row,
    if (row['era_id'] != null) 'era_label': labels[row['era_id']],
  };
  final records = rowsOf(snapshot, 'records');
  final entities = [
    for (final e in rowsOf(snapshot, 'entities'))
      if (ids.contains(e['id'])) e,
  ];
  final names = [
    for (final r in records)
      if (r['type'] == 'names' && ids.contains(r['entity_id'])) tagged(r),
  ];
  final aliases = [
    for (final r in records)
      if (r['type'] == 'aliases' && ids.contains(r['entity_id'])) tagged(r),
  ];
  String? displayName;
  if (entities.isNotEmpty) {
    final canonical = ids.reduce((a, b) => a.compareTo(b) < 0 ? a : b);
    final best =
        names.where((r) => r['entity_id'] == canonical).lastOrNull ??
        names.lastOrNull ??
        aliases.firstOrNull;
    displayName = best?['value'] as String? ?? canonical;
  }
  return {
    'display_name': displayName,
    'entities': entities,
    'names': names,
    'aliases': aliases,
    for (final type in [
      'disambiguators',
      'state_slots',
      'core_traits',
      'relationships',
      'scenes',
    ])
      type: [
        for (final r in records)
          if (r['type'] == type &&
              (switch (type) {
                'relationships' =>
                  ids.contains(r['source_id']) || ids.contains(r['target_id']),
                'scenes' => referencedEntities(r).any(ids.contains),
                _ => ids.contains(r['entity_id']),
              }))
            tagged(r),
      ],
    'history': [
      for (final r in rowsOf(snapshot, 'history'))
        if (referencedEntities(r).any(ids.contains)) tagged(r),
    ],
  };
}
