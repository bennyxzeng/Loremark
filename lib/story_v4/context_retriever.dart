import 'dart:convert';
import 'dart:math';

import 'chapter_memory.dart';
import 'series_model.dart';
import 'series_snapshot.dart';
import 'series_validation.dart';
import 'story_matching.dart';

/// An observation threshold, not the provider's model window.
const defaultSoftBytes = 45000;

typedef ChapterContext = ({String text, Set<String> visibleIds, Json metrics});
int byteCount(String text) => utf8.encode(text).length;

/// Replaying against a complete archive is safe: even vocabulary, recency
/// and document frequencies come from strictly before the requested chapter.
ChapterContext chapterContext({
  required List<Json> sections,
  required String sectionId,
  required Map<String, String> paragraphs,
  List<Json> handoffs = const [],
  int? softBytes = defaultSoftBytes,
  bool Function(String background)? fits,
}) {
  ChapterSource(sectionId, paragraphs);
  require(softBytes == null || softBytes > 0, 'Expected positive softBytes');
  final prefix = sections
      .where((s) => compareSeriesSections(s['section_id'], sectionId) < 0)
      .toList();
  final prior = [for (final s in prefix) s['section_id'] as String];
  final snapshot = seriesSnapshot(prefix);
  final index = StoryIndex(snapshot);
  final memory = ChapterMemory(
    index,
    prior,
    sectionId,
    handoffs,
    rowsOf(snapshot, 'transitions'),
  );
  final builder = _Context(
    index,
    index.search(
      paragraphs.values,
      milestones: memory.experiences.values.expand((m) => m.keys),
    ),
    memory,
    snapshot,
    prior,
    volumeOf(sectionId),
  );
  builder.select();
  return builder.render(softBytes, fits);
}

enum _Trim { weakHistory, crossVolumeOpen, oneSided }

class _Row {
  _Row(this.table, this.id, this.cells, this.refs, this.trim);
  final String table, id;
  final List cells;
  final Set<String> refs;
  final _Trim? trim;
}

List _qualifiers(Json row) => [
  if (row['assertion'] != 'explicit')
    [row['assertion'], row['attributed_to_id']],
  if (row['temporal_context'] != 'current') row['temporal_context'],
];

List _cells(Json row) {
  final keys = switch (row['type']) {
    'scenes' => [
      'start_paragraph_id',
      'end_paragraph_id',
      'participant_ids',
      'location_id',
      'summary',
      'carryover_status',
      'hooks',
    ],
    'state_slots' => ['entity_id', 'slot', 'value', 'related_entity_ids'],
    'core_traits' => ['entity_id', 'value'],
    'identity_links' => ['source_id', 'target_id', 'reveal_paragraph_id'],
    'relationships' => [
      'source_id',
      'target_id',
      'category',
      'label',
      'description',
      'related_entity_ids',
    ],
    _ => throw StateError('Unexpected fact ${row['type']}'),
  };
  return [
    row['id'],
    (row['section_id'] as String).replaceFirst('.section-', '/'),
    row['era_id'],
    for (final key in keys) row[key],
    ..._qualifiers(row),
  ];
}

class _Context {
  _Context(
    this.index,
    this.matches,
    this.memory,
    this.snapshot,
    this.prior,
    this.volume,
  );
  final StoryIndex index;
  final StoryMatches matches;
  final ChapterMemory memory;
  final Json snapshot;
  final List<String> prior;
  final String volume;
  Set<String> get direct => matches.direct;
  late final recent = prior.reversed
      .where((s) => volumeOf(s) == volume)
      .take(3)
      .toList();
  final orgs = <String>{}, bridges = <String>{};
  late final briefingNames = index.mentionedNames(
    memory.briefing.map((entry) => entry.last),
  );
  late final withdrawn = {
    for (final t in rowsOf(snapshot, 'transitions'))
      if (t['action'] == 'retract') t['target_record_id'],
  };
  final rows = <String, _Row>{};
  final sources = <String, Set<String>>{};
  final scores = <String, double>{};
  final omitted = <String, String>{};

  void note(String id, String reason) => (sources[id] ??= {}).add(reason);

  void add(
    Json row,
    String reason, {
    String? table,
    _Trim? trim,
    String? experience,
  }) {
    final id = row['id'] as String;
    note(id, reason);
    if (rows.containsKey(id)) return;
    final cells = _cells(row);
    rows[id] = _Row(
      table ?? row['type'],
      id,
      experience == null ? cells : [experience, row['type'], cells],
      referencedEntities(row).toSet(),
      trim,
    );
  }

  void select() {
    for (final id in direct) {
      note(id, 'direct');
      for (final label in index.labels[id]!) {
        note(label['id'], 'card_label');
        if (label['attributed_to_id'] case String speaker) {
          note(speaker, 'speaker');
        }
      }
    }
    for (final id in briefingNames) {
      note(id, 'briefing_name');
    }
    for (final id in matches.hints) {
      note(id, 'name_candidate');
    }
    for (final hit in [
      ...matches.scenes,
      ...matches.relationships,
      ...matches.states,
    ]) {
      scores[hit.id] = hit.score;
      for (final source in hit.sources) {
        note(hit.id, source);
      }
    }
    _organizations();
    _facts();
    _scenes();
    _experiences();
    for (final row in rows.values) {
      for (final id in row.refs) {
        note(id, row.table);
      }
    }
  }

  // Do not turn an organization into a new search seed. An explicit
  // affiliation takes precedence over incidental hierarchy relationships.
  void _organizations() {
    bool named(String id) =>
        direct.contains(id) && index.kinds[id] == 'character';
    void bridge(Json row, Iterable<String> refs) {
      final units = refs.where((id) => index.kinds[id] == 'organization');
      if (units.isEmpty) return;
      orgs.addAll(index.expand(units));
      bridges.add(row['id']);
    }

    final members = <String>{};
    for (final row in index.records.values) {
      if (row['slot'] == 'affiliation' &&
          SeriesRecord(row).explicit &&
          named(row['entity_id'])) {
        bridge(row, (row['related_entity_ids'] as List).cast<String>());
        if (bridges.contains(row['id'])) {
          members.add(index.canonical(row['entity_id']));
        }
      }
    }
    for (final row in index.records.values) {
      if (row['category'] != 'hierarchy' || !SeriesRecord(row).explicit) {
        continue;
      }
      final a = row['source_id'] as String, b = row['target_id'] as String;
      if (named(a) && !members.contains(index.canonical(a))) bridge(row, [b]);
      if (named(b) && !members.contains(index.canonical(b))) bridge(row, [a]);
    }
    for (final id in orgs) {
      note(id, 'organization');
    }
  }

  void _facts() {
    final window = recent.take(2).toSet();
    final events = matches.relationships.take(5).map((hit) => hit.id).toSet();
    final changed = <String>{};
    final seen = <(String, String, String?)>{};
    for (final row in index.history.values) {
      final fact = SeriesRecord(row);
      if (fact.type != 'state_slots' || !fact.current) continue;
      final key = (
        index.canonical(fact.subject),
        row['slot'] as String,
        row['attributed_to_id'] as String?,
      );
      if (!seen.add(key) && window.contains(row['section_id'])) {
        changed.add(fact.id);
      }
    }
    for (final row in index.records.values) {
      final fact = SeriesRecord(row);
      final recentChange = window.contains(row['section_id']);
      switch (fact.type) {
        case 'state_slots':
          if (direct.contains(fact.subject)) add(row, 'direct');
          if (orgs.contains(fact.subject) &&
              const {'org_status', 'active_mission'}.contains(row['slot'])) {
            add(row, 'organization');
          }
          if (changed.contains(fact.id)) {
            add(row, 'recent_change', table: 'recent_states');
          }
        case 'core_traits':
          if (direct.contains(fact.subject)) add(row, 'direct');
        case 'identity_links':
          if (recentChange || referencedEntities(row).any(direct.contains)) {
            add(row, recentChange ? 'recent_identity' : 'direct');
          }
        case 'relationships':
          final a = direct.contains(row['source_id']),
              b = direct.contains(row['target_id']);
          if (a && b) {
            add(row, 'both_present');
          } else if (bridges.contains(fact.id)) {
            add(row, 'organization');
          } else if (a || b) {
            final recentPact = recent.contains(row['section_id']);
            if (recentPact || events.contains(fact.id)) {
              add(
                row,
                recentPact ? 'recent_relationship' : 'event',
                trim: _Trim.oneSided,
              );
            } else {
              omitted[fact.id] = scores.containsKey(fact.id)
                  ? 'below_top_five'
                  : 'one_side_only';
            }
          }
      }
    }
    // A withdrawal carries its own explanation. Never print the hidden
    // target ID as a side effect of reporting the recent change.
    for (final t in rowsOf(snapshot, 'transitions')) {
      if (!window.contains(t['section_id']) || t['action'] != 'retract') {
        continue;
      }
      final old = index.history[t['target_record_id']]!;
      if (!const {'identity_links', 'state_slots'}.contains(old['type'])) {
        continue;
      }
      final id = t['id'] as String;
      note(id, 'recent_withdrawal');
      rows[id] = _Row(
        'withdrawals',
        id,
        [
          id,
          t['section_id'],
          t['era_id'],
          old['type'],
          referencedEntities(old).toList(),
          t['description'],
          ..._qualifiers(t),
        ],
        {...referencedEntities(old), ...referencedEntities(t)},
        null,
      );
    }
  }

  void _scenes() {
    if (prior.isEmpty) return;
    final last = prior.last;
    final same = volumeOf(last) == volume;
    final previous = index.scenes
        .where(
          (s) => same
              ? s['section_id'] == last
              : volumeOf(s['section_id']) == volumeOf(last),
        )
        .toList();
    // Visibility can be delayed by a reveal in a later paragraph. Retain
    // narrative scene order at a volume boundary, not insertion order.
    previous.sort((a, b) {
      final section = compareSeriesSections(a['section_id'], b['section_id']);
      return section != 0
          ? section
          : (a['scene_order'] as int).compareTo(b['scene_order']);
    });
    if (!same && previous.length > 2) {
      previous.removeRange(0, previous.length - 2);
    }
    for (final scene in previous) {
      add(scene, same ? 'previous' : 'volume_end', table: 'recent_scenes');
    }
    for (final scene in index.scenes) {
      final fact = SeriesRecord(scene);
      if (!fact.current || !fact.ongoing) continue;
      final refs = referencedEntities(scene);
      if (recent.contains(scene['section_id']) &&
          (refs.any(direct.contains) ||
              refs.any(orgs.contains) ||
              scores.containsKey(fact.id))) {
        add(scene, 'recent_open');
      } else if (refs.any(direct.contains) &&
          !rows.containsKey(fact.id) &&
          !scores.containsKey(fact.id)) {
        omitted[fact.id] = 'participant_only';
      }
    }
    var rank = 0;
    for (final hit in matches.scenes) {
      if (rows.containsKey(hit.id)) continue;
      if (++rank > 5) {
        omitted[hit.id] = 'below_top_five';
        continue;
      }
      final crossOpen =
          SeriesRecord(hit.row).ongoing &&
          volumeOf(hit.row['section_id']) != volume;
      final trim = rank > 2
          ? _Trim.weakHistory
          : crossOpen
          ? _Trim.crossVolumeOpen
          : null;
      add(hit.row, 'history', trim: trim);
      _historicalStates(hit.row, trim);
    }
  }

  void _historicalStates(Json scene, _Trim? trim) {
    final people = index.expand(
      (scene['participant_ids'] as List).cast<String>(),
    );
    final start = paragraphNumber(scene['start_paragraph_id']);
    final end = paragraphNumber(scene['end_paragraph_id']);
    for (final row in index.history.values) {
      if (row['type'] != 'state_slots' ||
          row['section_id'] != scene['section_id'] ||
          row['era_id'] != scene['era_id'] ||
          row['temporal_context'] != scene['temporal_context'] ||
          !direct.contains(row['entity_id']) ||
          !people.contains(row['entity_id']) ||
          index.records.containsKey(row['id']) ||
          withdrawn.contains(row['id'])) {
        continue;
      }
      if (rowsOf(row, 'evidence').any((e) {
        final at = paragraphNumber(e['paragraph_id']);
        return start <= at && at <= end;
      })) {
        add(row, 'scene_state', table: 'historical_states', trim: trim);
      }
    }
  }

  void _experiences() {
    final people = direct
        .where((id) => index.kinds[id] == 'character')
        .map(index.canonical)
        .toSet();
    if (people.isEmpty) return;
    final appearances = <String, List<String>>{};
    for (final scene in index.scenes) {
      if (!const {'current', 'flashback'}.contains(scene['temporal_context'])) {
        continue;
      }
      for (final owner
          in (scene['participant_ids'] as List)
              .cast<String>()
              .map(index.canonical)
              .toSet()
              .intersection(people)) {
        (appearances[owner] ??= []).add(scene['id']);
      }
    }
    final core = anchorOwners(
      index,
      memory.effective['core_cast_anchors'] ?? [],
    ).map(index.canonical).toSet();
    final previousVolume = prior.reversed
        .map(volumeOf)
        .where((v) => v != volume)
        .firstOrNull;
    for (final owner in people) {
      final marks = memory.experiences[owner] ?? {};
      final past = appearances[owner] ?? [];
      final ranked = marks.keys.toList()
        ..sort((a, b) {
          final diff = (scores[b] ?? 0).compareTo(scores[a] ?? 0);
          return diff != 0 ? diff : b.compareTo(a);
        });
      var count = 0;
      void show(String id, String reason) {
        if (rows.containsKey(id) || count >= 3) return;
        final row = index.records[id] ?? index.history[id]!;
        omitted.remove(id);
        add(
          row,
          reason,
          // Unmarked minor-role history stays an ordinary scene. Using
          // the milestone slot would advertise a future tag on rollback.
          table: marks.containsKey(id) ? 'key_experiences' : 'scenes',
          experience: marks[id]?['entity_id'],
          trim: _Trim.weakHistory,
        );
        count++;
      }

      for (final id in ranked) {
        note(id, 'key_experience');
        if (scores.containsKey(id)) show(id, 'key_experience');
        if (!rows.containsKey(id)) {
          omitted.putIfAbsent(id, () => 'experience_not_selected');
        }
      }
      // A direct return after an absence. Never fill unused slots for a
      // regular character merely because they have a long list of marks.
      if (count > 0 || ranked.any(rows.containsKey) || core.contains(owner)) {
        continue;
      }
      if (past.isNotEmpty && past.length <= 3) {
        final last = index.history[past.last]!['section_id'];
        if (recent.contains(last)) continue;
        for (final id in {...ranked, ...past.reversed}.take(2)) {
          show(id, 'minor_return');
        }
      } else if (ranked.isNotEmpty && previousVolume != null) {
        final recentAppearance = [...past, ...ranked].any((id) {
          final v = volumeOf(index.history[id]!['section_id']);
          return v == volume || v == previousVolume;
        });
        if (recentAppearance) continue;
        for (final id in ranked.take(2)) {
          show(id, 'returning_cast');
        }
      }
    }
  }

  ChapterContext render(int? softBytes, bool Function(String)? fits) {
    final removed = <_Trim>{};
    var result = _pack(removed);
    final original = byteCount(result.text);
    var withinWindow = fits?.call(result.text) ?? true;
    for (final step in _Trim.values) {
      if (withinWindow &&
          (softBytes == null || byteCount(result.text) <= softBytes)) {
        break;
      }
      if (!rows.values.any((r) => r.trim == step)) continue;
      removed.add(step);
      result = _pack(removed);
      withinWindow = fits?.call(result.text) ?? true;
    }
    final size = byteCount(result.text);
    if (!withinWindow) {
      throw FormatException(
        'Request exceeds input window after trimming optional rows (background $size bytes). No chapter text or required content was truncated.',
      );
    }
    final diagnostics = <String, Json>{};
    for (final id in {...sources.keys, ...omitted.keys}) {
      final table = result.tables[id];
      final row = rows[id];
      diagnostics[id] = {
        'sources': sources[id]?.toList() ?? [],
        'score': ?scores[id],
        'display': table ?? 'omitted',
        'reason': table != null
            ? (row?.trim == null ? 'required' : 'retained')
            : omitted[id] ?? row?.trim?.name ?? 'unused_reference',
        'bytes': result.sizes[id] ?? 0,
      };
    }
    return (
      text: result.text,
      visibleIds: Set.unmodifiable(result.visible),
      metrics: {
        'candidate_bytes': original,
        'selected_bytes': size,
        'soft_budget_bytes': softBytes,
        'over_budget_bytes': softBytes == null ? 0 : max(0, size - softBytes),
        'trimmed': [for (final step in removed) step.name],
        'by_table': result.byTable,
        'candidates': diagnostics,
        'stale_briefing': memory.stale,
      },
    );
  }

  // Rebuild the reference closure after each trim. A participant mentioned
  // only in an omitted scene must disappear along with their permission.
  _Packet _pack(Set<_Trim> removed) {
    final packet = _Packet();
    packet.data['eras'] = [];
    for (final era in rowsOf(snapshot, 'eras')) {
      final id = era['era_id'] as String;
      note(id, 'era');
      packet.add('eras', id, [id, era['label'], era['after']]);
    }
    if (snapshot['era_id'] != null) {
      packet.data['default_era'] = snapshot['era_id'];
    }
    if (memory.briefing.isNotEmpty) {
      packet.data['prior_briefing'] = memory.briefing;
    }
    final selected = rows.values.where((r) => !removed.contains(r.trim));
    final refs = {
      ...matches.hints,
      ...briefingNames,
      ...orgs,
      for (final row in selected) ...row.refs,
    };
    for (final row in selected.where(
      (r) => r.table.startsWith('recent_') || r.table == 'withdrawals',
    )) {
      packet.add(row.table, row.id, row.cells);
    }
    for (final id in direct) {
      final labels = index.labels[id]!;
      packet.add('cards', id, [
        id,
        index.kinds[id],
        [
          for (final row in labels)
            [row['type'], row['id'], row['value'], ..._qualifiers(row)],
        ],
      ]);
      for (final row in labels) {
        packet.visible.add(row['id']);
        packet.tables[row['id']] = 'cards';
        packet.sizes[row['id']] = byteCount(
          jsonEncode([
            row['type'],
            row['id'],
            row['value'],
            ..._qualifiers(row),
          ]),
        );
        refs.addAll(referencedEntities(row));
      }
    }
    final duplicates = <String>{}, names = <String>{};
    for (final id in {...direct, ...refs}) {
      if (!names.add(index.names[id]!)) duplicates.add(index.names[id]!);
    }
    for (final id in refs.difference(direct)) {
      final name = index.names[id]!;
      final tag = index.labels[id]!
          .where(
            (l) =>
                l['type'] == 'disambiguators' && l['assertion'] == 'explicit',
          )
          .firstOrNull;
      // Disambiguate a shared name or alias without granting permission
      // to edit a candidate's state, or following its affiliation.
      final units = matches.ambiguous.contains(id)
          ? [
              for (final row in index.records.values)
                if (row['slot'] == 'affiliation' &&
                    SeriesRecord(row).explicit &&
                    index.canonical(row['entity_id']) == index.canonical(id))
                  "[${row['era_id']}] ${row['value']}",
            ]
          : const <String>[];
      final hints = [
        if ((duplicates.contains(name) || matches.ambiguous.contains(id)) &&
            tag != null &&
            tag['value'] != name)
          tag['value'],
        ...units,
      ];
      packet.add('roster', id, [
        id,
        index.kinds[id],
        name,
        if (hints.isNotEmpty) hints.join(' / '),
      ]);
    }
    for (final row in selected) {
      if (!packet.visible.contains(row.id)) {
        packet.add(row.table, row.id, row.cells);
      }
    }
    return packet;
  }
}

class _Packet {
  final data = <String, dynamic>{};
  final visible = <String>{};
  final sizes = <String, int>{};
  final tables = <String, String>{};
  late final text = jsonEncode(data);
  Json get byTable => {
    for (final entry in data.entries)
      entry.key: byteCount(jsonEncode(entry.value)),
  };

  void add(String table, String id, List cells) {
    (data[table] ??= <List>[]).add(cells);
    visible.add(id);
    tables[id] = table;
    sizes[id] = byteCount(jsonEncode(cells));
  }
}
