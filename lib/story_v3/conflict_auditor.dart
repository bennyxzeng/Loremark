import 'dart:convert';
import 'dart:math';

import 'compact_codec.dart';
import 'series_model.dart';
import 'series_validation.dart';
import 'story_matching.dart';

void _require(bool test, String message) {
  if (!test) throw FormatException(message);
}

bool _premature(V3Json t) =>
    t['action'] == 'resolve' && t['assertion'] != 'explicit';

/// Validate the original visibility boundary *before* exposing any additional
/// ids. Only premature mystery closures can defer validation to review.
void _preflight(
  V3Json draft,
  Set<String> visibleIds,
  String sectionId,
  Map<String, String> paragraphs,
) {
  final allowed = {
    ...visibleIds,
    for (final table in v3DraftTables)
      for (final row in v3Rows(draft, table)) row['local_id'],
  };
  for (final table in v3DraftTables) {
    for (final row in v3Rows(draft, table)) {
      for (final id in [
        ...referencedEntities(row),
        if (row['target_record_id'] != null) row['target_record_id'],
        if (row['replacement_record_id'] != null) row['replacement_record_id'],
      ]) {
        _require(allowed.contains(id), 'Unseen draft reference $id');
      }
    }
  }
  checkedChapterDraft(
    {
      ...draft,
      'transitions': [
        for (final t in v3Rows(draft, 'transitions'))
          _premature(t) ? {...t, 'action': 'update_clue'} : t,
      ],
    },
    sectionId,
    paragraphs,
    [],
  );
}

class _Issue {
  _Issue(
    this.kind,
    this.table,
    this.draft,
    this.old,
    this.actions, {
    this.transitions = const [],
    this.overlap = 0,
    this.labels = const [],
  });
  final String kind, table;
  final V3Json draft, old;
  final List<String> actions, transitions;
  final int overlap;
  final List<V3Json> labels;
  String get target => old['id'] ?? old['local_id'];
  String get local => draft['local_id'];
  V3Json wire(String id) => {
    'id': id,
    'kind': kind,
    'table': table,
    'local_id': local,
    'target': target,
    'actions': actions,
    if (transitions.isNotEmpty) 'transitions': transitions,
    if (overlap > 0) 'overlap': overlap,
  };
}

Iterable<_Issue> _collisions(StoryIndex index, V3Json draft) sync* {
  for (final entity in v3Rows(draft, 'new_entities')) {
    final id = entity['local_id'];
    final labels = [
      for (final table in ['names', 'aliases', 'disambiguators'])
        for (final r in v3Rows(draft, table))
          if (r['entity_id'] == id) {...r, 'type': table},
    ];
    final linked = v3Rows(
      draft,
      'identity_links',
    ).any((r) => referencedEntities(r).contains(id));
    for (final entry in index.labels.entries) {
      final old = index.entities[entry.key]!;
      if (old['kind'] != entity['kind']) continue;
      final overlap = labels.any(
        (a) => entry.value.any((b) {
          final tagA = a['type'] == 'disambiguators',
              tagB = b['type'] == 'disambiguators';
          if (tagA != tagB) {
            final short = normalizedName((tagA ? b : a)['value']);
            return short.runes.length >= 2 &&
                normalizedName((tagA ? a : b)['value']).contains(short);
          }
          return similarNames(a['value'], b['value']);
        }),
      );
      if (overlap) {
        yield _Issue('name_collision', 'new_entities', entity, old, [
          'keep',
          if (!linked) 'remap',
        ], labels: labels);
      }
    }
  }
}

bool _sameDimension(String table, V3Json row, V3Json old, StoryIndex index) {
  bool same(String field) {
    final a = row[field], b = old[field];
    return a == b ||
        (a != null &&
            b != null &&
            index.representative(a) == index.representative(b));
  }

  if (old['type'] != table || !same('attributed_to_id')) return false;
  return switch (table) {
    'names' || 'disambiguators' => row['entity_id'] == old['entity_id'],
    'state_slots' => same('entity_id') && old['slot'] == row['slot'],
    'relationships' =>
      same('source_id') &&
          same('target_id') &&
          old['category'] == row['category'] &&
          normalizedName(row['label']) == normalizedName(old['label']),
    'core_traits' => same('entity_id') && row['value'] == old['value'],
    _ => false,
  };
}

Iterable<String> _subjects(V3Json r) =>
    referencedEntities({...r, 'attributed_to_id': null});

// A shared protagonist alone makes a candidate, not a dispute. Strip known
// names before looking for matching clue text or ordinary word bigrams.
bool _corroborated(StoryIndex index, V3Json row, V3Json old) {
  final names = {
    for (final id in index.expand([..._subjects(old), ..._subjects(row)]))
      for (final label in index.labels[id] ?? const <V3Json>[])
        if (label['type'] != 'disambiguators') normalizedName(label['value']),
  };
  Set<String> terms(V3Json r, {bool includeEvidence = false}) {
    final parts = <String>[
      for (final k in ['value', 'description', 'label', 'summary', 'question'])
        if (r[k] != null) r[k],
      if (r['latest_clue'] != null) r['latest_clue']['description'],
      if (r['hooks'] != null) ...List<String>.from(r['hooks']),
      if (includeEvidence)
        for (final e in v3Rows(r, 'evidence')) e['quote'],
    ];
    final keys = <String>{};
    for (final part in parts) {
      var clean = normalizedName(part);
      for (final name in names) {
        if (name.isNotEmpty) clean = clean.replaceAll(name, ' ');
      }
      for (final word in clean.split(' ')) {
        keys.addAll(namePairs(word));
      }
    }
    return keys..removeAll(const {
      '是否',
      '什么',
      '为何',
      '怎么',
      '如何',
      '那个',
      '他们',
      '她们',
      '这个',
      '自己',
      '一个',
    });
  }

  return terms(old).intersection(terms(row, includeEvidence: true)).isNotEmpty;
}

/// Pick the strongest witness for each open record. A single shared participant
/// remains a candidate, even if other records match two or more participants.
List<_Issue> _issues(
  StoryIndex index,
  V3Json draft,
  Set<String> visible,
  V3Json? metrics,
) {
  final candidatesSeen = <String>{};
  final result = [..._collisions(index, draft)];
  final changes = v3Rows(draft, 'transitions');
  final handled = changes.map((t) => t['target_record_id']).toSet();
  for (final t in changes.where(_premature)) {
    final target = t['target_record_id'];
    final old =
        index.records[target] ??
        v3Rows(
          draft,
          'mysteries',
        ).where((r) => r['local_id'] == target).firstOrNull;
    _require(
      old != null && (old['type'] == null || old['type'] == 'mysteries'),
      'Only mystery resolutions can become clues',
    );
    result.add(
      _Issue('premature_resolve', 'transitions', t, old!, ['downgrade']),
    );
  }
  final byEntity = <String, List<V3Json>>{};
  for (final old in index.records.values) {
    if (handled.contains(old['id'])) continue;
    for (final id in _subjects(old).map(index.representative).toSet()) {
      (byEntity[id] ??= []).add(old);
    }
  }
  final best = <String, _Issue>{};
  for (final table in v3RecordTables) {
    for (final row in v3Rows(draft, table)) {
      if (row['temporal_context'] != 'current') continue;
      final ids = _subjects(row).map(index.representative).toSet();
      final candidates = {
        for (final id in ids) ...byEntity[id] ?? const <V3Json>[],
      };
      for (final old in candidates) {
        final fact = SeriesRecord(old);
        if (_sameDimension(table, row, old, index)) {
          best[fact.id] = _Issue(
            visible.contains(fact.id) ? 'missing_supersede' : 'hidden_conflict',
            table,
            row,
            old,
            ['drop', 'transition'],
            transitions: ['supersede'],
          );
          continue;
        }
        if (!const {
          'state_slots',
          'relationships',
          'identity_links',
          'scenes',
        }.contains(table)) {
          continue;
        }
        final actions = switch (fact.type) {
          'mysteries' => ['update_clue', 'resolve'],
          'scenes' when fact.ongoing => ['resolve'],
          'state_slots'
              when const {
                'active_goal',
                'active_mission',
              }.contains(old['slot']) =>
            ['retract'],
          'relationships' when old['category'] == 'belief_or_pact' => [
            'retract',
          ],
          _ => const <String>[],
        };
        if (actions.isEmpty) continue;
        final overlap = _subjects(old)
            .map(index.representative)
            .toSet()
            .intersection(ids)
            .length;
        candidatesSeen.add(fact.id);
        final change =
            table == 'identity_links' ||
            (table == 'state_slots' &&
                const {
                  'vital_status',
                  'org_status',
                  'place_status',
                  'limiting_condition',
                }.contains(row['slot']));
        final directTarget =
            (fact.type == 'state_slots' || fact.type == 'relationships') &&
            (old['related_entity_ids'] as List)
                .cast<String>()
                .map(index.representative)
                .any(ids.contains);
        if (overlap < 2 &&
            !change &&
            !directTarget &&
            !_corroborated(index, row, old)) {
          continue;
        }
        final existing = best[fact.id];
        if (existing != null &&
            (existing.kind != 'related_open' || existing.overlap >= overlap)) {
          continue;
        }
        best[fact.id] = _Issue(
          'related_open',
          table,
          row,
          old,
          ['keep', 'transition'],
          transitions: actions,
          overlap: overlap,
        );
      }
    }
  }
  final ranked = best.values.toList()
    ..sort((a, b) {
      final order = b.overlap.compareTo(a.overlap);
      return order != 0 ? order : a.target.compareTo(b.target);
    });
  metrics?.addAll({
    'related_candidate_count': candidatesSeen.length,
    'related_review_count': ranked
        .where((i) => i.kind == 'related_open')
        .length,
    'weak_ids': candidatesSeen.difference(best.keys.toSet()).toList(),
    'issue_count': result.length + ranked.length,
  });
  return [...result, ...ranked];
}

V3Json _summary(V3Json r) {
  final out = V3Json.of(r)
    ..remove('evidence')
    ..remove('visible_from_paragraph_id');
  if (out['latest_clue'] case V3Json clue) out['latest_clue'] = _summary(clue);
  return out;
}

List<V3Json> auditDraft({
  required V3Json snapshot,
  required String sectionId,
  required Map<String, String> paragraphs,
  required V3Json draft,
  required Set<String> visibleIds,
  V3Json? metrics,
}) {
  _preflight(draft, visibleIds, sectionId, paragraphs);
  final index = StoryIndex(snapshot);
  final issues = _issues(index, draft, visibleIds, metrics);
  if (issues.isEmpty) return [];
  final prompt = storyPrompt('reconcile_v3');
  final pids = paragraphs.keys.toList();
  final offsets = {for (final (i, id) in pids.indexed) id: i};
  V3Json packet(int start, int end) {
    final selected = <int>{};
    final disputes = <V3Json>[];
    final cards = <String>{};
    final proposed = <String, V3Json>{}, archive = <String, V3Json>{};
    for (var i = start; i < end; i++) {
      final issue = issues[i];
      disputes.add(issue.wire('i${i + 1}'));
      for (final row in [issue.draft, ...issue.labels]) {
        proposed[row['local_id']] = {
          ..._summary(row),
          if (row['evidence'] != null)
            'citations': [
              for (final e in v3Rows(row, 'evidence')) e['paragraph_id'],
            ],
        };
        for (final e in row['evidence'] ?? []) {
          final pos = offsets[e['paragraph_id']]!;
          for (
            var k = max(0, pos - 2);
            k <= min(pids.length - 1, pos + 2);
            k++
          ) {
            selected.add(k);
          }
        }
      }
      if (issue.kind == 'name_collision') {
        cards.add(issue.target);
      } else {
        archive[issue.target] = _summary(issue.old);
        cards.addAll(
          referencedEntities(issue.old).where(index.entities.containsKey),
        );
      }
    }
    final ids = (selected.toList()..sort()).map((i) => pids[i]).toList();
    final request = [
      prompt,
      sectionId,
      '争议 ${jsonEncode(disputes)}',
      '草稿 ${jsonEncode(proposed.values.toList())}',
      '旧记录 ${jsonEncode(archive.values.toList())}',
      '名册 ${jsonEncode(cards.map(index.card).toList())}',
      for (final id in ids) '$id ${paragraphs[id]}',
    ].join('\n');
    return {
      'issues': disputes,
      'request': request,
      'paragraph_ids': ids,
      'characters': request.runes.length,
    };
  }

  final packets = <V3Json>[];
  for (var start = 0; start < issues.length;) {
    var end = start + 1;
    var current = packet(start, end);
    while (end < issues.length) {
      final next = packet(start, end + 1);
      if (next['characters'] > 3000) break;
      current = next;
      end++;
    }
    packets.add(current);
    start = end;
  }
  return packets;
}

/// Decisions carry neither a free-form target nor an arbitrary replacement.
/// Both are taken from one server-generated issue in this specific packet.
({V3Json draft, Map<String, String> entityRemap, Set<String> visibleIds})
reconcileDraft({
  required V3Json draft,
  required List<V3Json> packets,
  required List<V3Json> answers,
  required String sectionId,
}) {
  _require(packets.length == answers.length, 'Expected one answer per packet');
  final result = <String, dynamic>{
    for (final t in v3DraftTables) t: v3Rows(draft, t).map(V3Json.of).toList(),
  };
  final remap = <String, String>{};
  final extra = <String>{};
  final used = {
    for (final t in v3DraftTables)
      for (final r in v3Rows(draft, t)) r['local_id'],
  };
  for (final (n, packet) in packets.indexed) {
    final pending = {
      for (final issue in v3Rows(packet, 'issues')) issue['id']: issue,
    };
    final answer = answers[n];
    checkKeys(answer, ['decisions'], 'review');
    _require(answer['decisions'] is List, 'Expected decisions');
    for (final choice in answer['decisions'] as List) {
      _require(
        choice is List && choice.length == 3,
        'Expected [id,action,argument]',
      );
      final issue = pending.remove(choice[0]);
      if (issue == null || !(issue['actions'] as List).contains(choice[1])) {
        throw FormatException('Unexpected review decision $choice');
      }
      final id = issue['local_id'] as String;
      final target = issue['target'] as String;
      final arg = choice[2];
      if (choice[1] != 'transition') {
        _require(arg == null, 'Expected null argument');
      }
      switch (choice[1]) {
        case 'keep':
          continue;
        case 'remap':
          _require(!remap.containsKey(id), 'Cannot remap $id twice');
          remap[id] = target;
          extra.add(target);
        case 'drop':
          v3Rows(
            result,
            issue['table'],
          ).removeWhere((r) => r['local_id'] == id);
        case 'downgrade':
          v3Rows(
            result,
            'transitions',
          ).singleWhere((r) => r['local_id'] == id)['action'] = 'update_clue';
        case 'transition':
          _require(
            arg is List &&
                arg.length == 4 &&
                (issue['transitions'] as List).contains(arg[0]) &&
                (arg[2] == 'explicit' ||
                    (arg[2] == 'inferred' && arg[0] != 'resolve')),
            'Invalid transition for ${choice[0]}',
          );
          var local = 'review_${choice[0]}';
          while (!used.add(local)) {
            local = '${local}_';
          }
          final change = decodeChapterRow('transitions', [
            local,
            arg[0],
            target,
            arg[0] == 'supersede' ? id : null,
            arg[1],
            arg[2],
            null,
            'current',
            arg[3],
          ], sectionId);
          for (final e in v3Rows(change, 'evidence')) {
            _require(
              (packet['paragraph_ids'] as List).contains(e['paragraph_id']),
              'Evidence outside packet',
            );
          }
          v3Rows(result, 'transitions').add(change);
          extra.add(target);
      }
    }
    _require(pending.isEmpty, 'Missing decisions for ${pending.keys}');
  }
  return (draft: result, entityRemap: remap, visibleIds: extra);
}
