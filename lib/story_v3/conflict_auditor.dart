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

/// Check unmodified row contents and references before deciding whether any
/// rows can be omitted. A premature mystery closure can only become a clue.
List<_Issue> _preflight(
  StoryIndex index,
  V3Json draft,
  Set<String> visible,
  String section,
  Map<String, String> paragraphs,
  List<V3Json> diagnostics,
) {
  final changes = v3Rows(draft, 'transitions');
  final checked = checkedChapterDraft(
    {
      ...draft,
      'transitions': [
        for (final t in changes)
          _premature(t) ? {...t, 'action': 'update_clue'} : t,
      ],
    },
    section,
    paragraphs,
    [],
  );
  final kinds = {
    for (final e in index.entities.values)
      if (visible.contains(e['id'])) e['id'] as String: e['kind'] as String,
    for (final e in v3Rows(checked, 'new_entities'))
      e['local_id'] as String: e['kind'] as String,
  };
  final records = {
    for (final r in index.records.values)
      if (visible.contains(r['id'])) r['id'] as String: r,
  };
  final groups = IdentityGroups();
  for (final id in index.groups.keys) {
    groups.link(id, index.representative(id));
  }
  for (final table in [...v3RecordTables, 'transitions']) {
    for (final row in v3Rows(checked, table)) {
      for (final id in referencedEntities(row)) {
        _require(kinds.containsKey(id), 'Unseen draft entity $id');
      }
      if (table == 'transitions') continue;
      final fact = SeriesRecord({
        ...row,
        'type': table,
        'id': row['local_id'],
        'section_id': section,
      });
      validateEntityKinds(fact, kinds);
      if (!fact.historicalOnly) records[fact.id] = fact.json;
      if (fact.confirmedLink) groups.link(fact.source, fact.target);
    }
  }
  final issues = <_Issue>[];
  final replacements = <String>{};
  final ignored = <String>{};
  for (final (i, t) in v3Rows(checked, 'transitions').indexed) {
    final original = changes[i];
    final change = SeriesTransition({
      ...t,
      'section_id': section,
      'id': t['local_id'],
    });
    final old = records[change.target];
    if (old == null || old['resolved_by'] != null) {
      throw FormatException(
        "Invalid or unseen target ${change.target} in ${t['local_id']}",
      );
    }
    if (change.replacement case String id) {
      _require(replacements.add(id), 'Reused replacement $id');
    }
    if (_canRewriteCrossTargetRelationshipSupersede(
      change,
      SeriesRecord(old),
      records,
      groups,
      changes,
      i,
    )) {
      changes[i] = {
        ...original,
        'action': 'retract',
        'replacement_record_id': null,
      };
      diagnostics.add(_rewrittenCrossTargetRelationshipSupersede(original));
      continue;
    }
    final strong = transitionStrengthSufficient(
      change,
      SeriesRecord(old),
      records,
      groups,
    );
    if (_premature(original)) {
      issues.add(
        _Issue('premature_resolve', 'transitions', original, old, [
          'downgrade',
        ]),
      );
      continue;
    }
    if (strong) continue;
    _require(
      index.records.containsKey(change.target) &&
          changes.where((r) => r['target_record_id'] == change.target).length ==
              1,
      "Cannot isolate weak change ${t['local_id']} for ${change.target}",
    );
    if (change.action == TransitionAction.retract) {
      ignored.add(t['local_id']);
      diagnostics.add(_ignoredRetraction(original));
      continue;
    }
    final next = records[change.replacement]!;
    _require(
      old['type'] == 'state_slots' &&
          _sameDimension('state_slots', next, old, index),
      "Unsafe weak replacement ${change.replacement} for ${change.target}",
    );
    final slot = v3Rows(
      draft,
      'state_slots',
    ).singleWhere((r) => r['local_id'] == change.replacement);
    issues.add(_weakSlot(index, draft, slot, old, original));
  }
  changes.removeWhere((r) => ignored.contains(r['local_id']));
  return issues;
}

V3Json _ignoredRetraction(V3Json change) => {
  'reason': 'weak_retract',
  'outcome': 'keep',
  'target': change['target_record_id'],
  'local_id': change['local_id'],
  'evidence': change['evidence'],
};

bool _canRewriteCrossTargetRelationshipSupersede(
  SeriesTransition change,
  SeriesRecord target,
  Map<String, V3Json> records,
  IdentityGroups groups,
  List<V3Json> changes,
  int index,
) {
  if (change.action != TransitionAction.supersede ||
      target.type != 'relationships') {
    return false;
  }
  final replacementId = change.replacement;
  if (replacementId == null || replacementId == change.target) return false;
  final nextRow = records[replacementId];
  if (nextRow == null ||
      nextRow['section_id'] != change.json['section_id'] ||
      nextRow['resolved_by'] != null) {
    return false;
  }
  final next = SeriesRecord(nextRow);
  if (next.type != 'relationships' ||
      (target.current && !next.current) ||
      nextRow['category'] != target.json['category']) {
    return false;
  }
  String? canon(String? value) =>
      value == null ? null : groups.canonical(value);
  if (canon(nextRow['attributed_to_id']) !=
      canon(target.json['attributed_to_id'])) {
    return false;
  }
  final sameSource =
      canon(nextRow['source_id']) == canon(target.json['source_id']);
  final sameTarget =
      canon(nextRow['target_id']) == canon(target.json['target_id']);
  if (sameSource == sameTarget) return false;
  if (target.explicit && change.json['assertion'] != 'explicit') return false;
  for (var k = 0; k < changes.length; k++) {
    if (k == index) continue;
    final other = changes[k];
    if (other['target_record_id'] == change.target ||
        other['replacement_record_id'] == change.target ||
        other['target_record_id'] == replacementId ||
        other['replacement_record_id'] == replacementId) {
      return false;
    }
  }
  return true;
}

V3Json _rewrittenCrossTargetRelationshipSupersede(V3Json change) => {
  'reason': 'cross_target_relationship_supersede',
  'outcome': 'retract',
  'target': change['target_record_id'],
  'local_id': change['local_id'],
  'replacement_record_id': change['replacement_record_id'],
  'evidence': change['evidence'],
};

_Issue _weakSlot(
  StoryIndex index,
  V3Json draft,
  V3Json row,
  V3Json old, [
  V3Json? transition,
]) {
  // Removing the paired transition must not let another proposed value
  // slip through the handled-target filter when the old slot is withdrawn.
  for (final other in v3Rows(draft, 'state_slots')) {
    if (other['local_id'] == row['local_id'] ||
        other['temporal_context'] != 'current') {
      continue;
    }
    _require(
      !_sameDimension('state_slots', other, old, index),
      "Cannot isolate ${row['local_id']} for ${old['id']}: also proposed by ${other['local_id']}",
    );
  }

  for (final other in v3Rows(draft, 'transitions')) {
    if (other == transition) continue;
    _require(
      other['target_record_id'] != row['local_id'] &&
          other['replacement_record_id'] != row['local_id'],
      "Cannot discard ${row['local_id']} for ${old['id']}: referenced by ${other['local_id']}",
    );
  }
  return _Issue(
    'weak_replacement',
    'state_slots',
    row,
    old,
    ['keep', 'transition'],
    transitions: ['retract'],
    discard: transition,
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
    this.exposure,
    this.discard,
    this.score = 0,
  });
  final String kind, table;
  final V3Json draft, old;
  final List<String> actions, transitions;
  final int overlap, score;
  final String? exposure;
  final V3Json? discard;
  final List<V3Json> labels;
  String get target => old['id'] ?? old['local_id'];
  String get local => draft['local_id'];
  bool get weakLocation =>
      kind == 'weak_replacement' && old['slot'] == 'location';
  V3Json wire(String id) => {
    'id': id,
    'kind': kind,
    'table': table,
    'local_id': local,
    'target': target,
    'actions': actions,
    if (transitions.isNotEmpty) 'transitions': transitions,
    if (overlap > 0) 'overlap': overlap,
    if (exposure != null) 'exposure': exposure,
    if (discard != null) 'discard_transition': discard!['local_id'],
    if (transitions.isNotEmpty)
      'assertions': {
        for (final action in transitions)
          action: [
            'explicit',
            if (action == 'update_clue' ||
                (action != 'resolve' && old['assertion'] != 'explicit'))
              'inferred',
          ],
      },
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
          if (a['type'] == 'disambiguators' || b['type'] == 'disambiguators') {
            return false;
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

Iterable<String> _content(V3Json r, {bool citations = false}) sync* {
  for (final k in ['value', 'description', 'label', 'summary', 'question']) {
    if (r[k] case String s) yield s;
  }
  if (r['latest_clue'] != null) yield r['latest_clue']['description'];
  if (r['hooks'] != null) yield* List<String>.from(r['hooks']);
  if (citations) {
    for (final e in v3Rows(r, 'evidence')) {
      yield e['quote'];
    }
  }
}

/// A cold question often has no recalled owner in the draft. Find an
/// exact phrase before running the more expensive name-stripped comparison.
Iterable<String> _phrases(String text) sync* {
  final letters = normalizedName(text).runes.toList();
  for (var i = 4; i <= letters.length; i++) {
    yield String.fromCharCodes(letters, i - 4, i);
  }
}

/// Compare content separately from shared cast. A hook, distinctive phrase
/// or matching event is stronger than an incidental pair of common letters.
int _witnessScore(
  StoryIndex index,
  V3Json row,
  V3Json old, {
  required bool expanded,
}) {
  final names = {
    for (final id in index.expand([..._subjects(old), ..._subjects(row)]))
      for (final label in index.labels[id] ?? const <V3Json>[])
        if (label['type'] != 'disambiguators') normalizedName(label['value']),
  }.toList()..sort((a, b) => b.length.compareTo(a.length));
  String clean(String s) {
    var text = normalizedName(s);
    for (final name in names) {
      if (name.isNotEmpty) text = text.replaceAll(name, ' ');
    }
    return text;
  }

  final text = _content(row, citations: true).map(clean).join(' ');
  final context = _content(old).map(clean).join(' ');
  final hooks = (old['hooks'] as List? ?? []).cast<String>().map(clean);
  final hasHook = hooks.any(
    (s) => s.trim().runes.length >= 2 && text.contains(s),
  );
  Set<String> terms(String value) =>
      {for (final word in value.split(' ')) ...namePairs(word)}
        ..removeAll(const {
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
          '没有',
          '已经',
          '知道',
          '不知',
          '不是',
          '看到',
          '想到',
          '因为',
          '所以',
          '可以',
          '成为',
          '之后',
          '一起',
          '可能',
          '现在',
          '不能',
          '曾经',
          '时候',
          '仍然',
          '为了',
          '那样',
          '还有',
          '一直',
          '直在',
          '声音',
          '等人',
          '的手',
          '的事',
          '的他',
          '的她',
        });
  final common = terms(context).intersection(terms(text));
  // For a short single-person clue, prefer the specific object of a
  // question to an incidental match in the middle of a sentence.
  final object =
      old['type'] == 'mysteries' &&
      common.any((s) => !s.startsWith('的') && context.trim().endsWith(s));
  if (!hasHook && !object && common.length < (expanded ? 2 : 1)) return 0;
  return (hasHook ? 8 : 0) + (object ? 3 : 0) + common.length;
}

List<_Issue> _issues(
  StoryIndex index,
  V3Json draft,
  Set<String> visible,
  Set<String> cold,
  List<_Issue> repairs,
  V3Json? metrics,
) {
  final candidatesSeen = <String>{};
  final result = [..._collisions(index, draft), ...repairs];
  final changes = v3Rows(draft, 'transitions');
  final handled = changes.map((t) => t['target_record_id']).toSet();
  final byEntity = <String, List<V3Json>>{};
  final byPhrase = <String, List<V3Json>>{};
  for (final old in index.records.values) {
    if (handled.contains(old['id'])) continue;
    if (cold.contains(old['id']) && old['type'] == 'mysteries') {
      for (final key in _phrases(old['question']).toSet()) {
        (byPhrase[key] ??= []).add(old);
      }
    }
    for (final id in _subjects(old).map(index.representative).toSet()) {
      (byEntity[id] ??= []).add(old);
    }
  }
  final best = <String, _Issue>{};
  final isolated = {
    for (final issue in repairs)
      if (issue.kind == 'weak_replacement') issue.local,
  };
  for (final table in v3RecordTables) {
    for (final row in v3Rows(draft, table)) {
      if (row['temporal_context'] != 'current' ||
          isolated.contains(row['local_id'])) {
        continue;
      }
      final ids = _subjects(row).map(index.representative).toSet();
      final candidates = {
        for (final id in ids) ...byEntity[id] ?? const <V3Json>[],
      };
      for (final old in candidates) {
        if (!_sameDimension(table, row, old, index)) continue;
        final fact = SeriesRecord(old);
        _require(
          best[fact.id]?.kind == null || best[fact.id]?.kind == 'related_open',
          "Several conflicting rows for ${fact.id}: ${best[fact.id]?.local} and ${row['local_id']}",
        );
        if (fact.explicit && row['assertion'] != 'explicit') {
          _require(
            table == 'state_slots',
            "Unsafe weak replacement ${row['local_id']} for ${fact.id}",
          );
          best[fact.id] = _weakSlot(index, draft, row, old);
          isolated.add(row['local_id']);
        } else {
          best[fact.id] = _Issue(
            visible.contains(fact.id) ? 'missing_supersede' : 'hidden_conflict',
            table,
            row,
            old,
            ['drop', 'transition'],
            transitions: ['supersede'],
          );
        }
      }
      if (isolated.contains(row['local_id']) ||
          !const {
            'state_slots',
            'relationships',
            'identity_links',
            'scenes',
          }.contains(table)) {
        continue;
      }
      if (byPhrase.isNotEmpty) {
        for (final phrase in _content(row, citations: true).expand(_phrases)) {
          candidates.addAll(byPhrase[phrase] ?? const []);
        }
      }
      for (final old in candidates) {
        final fact = SeriesRecord(old);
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
        final existing = best[fact.id];
        if (existing != null && existing.kind != 'related_open') continue;
        final shared = _subjects(old)
            .map(index.representative)
            .toSet()
            .intersection(ids);
        final expanded = visible.contains(fact.id) && !cold.contains(fact.id);
        candidatesSeen.add(fact.id);
        final directTarget =
            (fact.type == 'state_slots' || fact.type == 'relationships') &&
            (old['related_entity_ids'] as List)
                .cast<String>()
                .map(index.representative)
                .any(ids.contains);
        final actorCount = shared
            .where((id) => index.entities[id]?['kind'] == 'character')
            .length;
        final topical = _witnessScore(index, row, old, expanded: expanded);
        final scene = table == 'scenes';
        final concrete =
            scene ||
            table == 'identity_links' ||
            (table == 'state_slots' &&
                const {
                  'vital_status',
                  'org_status',
                  'place_status',
                }.contains(row['slot']));
        if (shared.isEmpty && topical < 3) continue;
        // For an expanded goal without its owner, require specific evidence
        // about the task itself. A companion's activity alone is insufficient.
        if (expanded &&
            fact.type == 'state_slots' &&
            !ids.contains(index.representative(fact.subject)) &&
            !(directTarget && concrete && topical >= 3)) {
          continue;
        }
        final reverse =
            !expanded &&
            directTarget &&
            (scene || table == 'identity_links' || (concrete && topical > 0));
        final cast =
            !expanded &&
            actorCount >= 2 &&
            (scene || table == 'relationships' || table == 'identity_links');
        if (topical == 0 && !reverse && !cast) continue;
        final score =
            topical * 10 +
            (reverse ? 4 : 0) +
            (scene ? 2 : 0) +
            min<int>(3, actorCount);
        final issue = _Issue(
          'related_open',
          table,
          row,
          old,
          ['keep', 'transition'],
          transitions: actions,
          overlap: shared.length,
          score: score,
          exposure: expanded
              ? 'expanded'
              : cold.contains(fact.id)
              ? 'catalog'
              : 'hidden',
        );
        if (existing == null || score > existing.score) {
          best[fact.id] = issue;
        }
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

/// Build once from checked inputs. The CLI reruns this under the store lock,
/// never using editable packet files to authorize a decision or citation.
class DraftAudit {
  DraftAudit._(
    this._draft,
    this._section,
    this._paragraphs,
    this.diagnostics,
    this.packets,
  );
  final V3Json _draft;
  final String _section;
  final Map<String, String> _paragraphs;
  final List<V3Json> diagnostics;
  final List<V3Json> packets;
}

DraftAudit auditDraft({
  required V3Json snapshot,
  required String sectionId,
  required Map<String, String> paragraphs,
  required V3Json draft,
  required Set<String> visibleIds,
  Set<String> coldMysteryIds = const {},
  V3Json? metrics,
}) {
  final index = StoryIndex(snapshot);
  final working = {
    ...draft,
    'transitions': v3Rows(draft, 'transitions').toList(),
  };
  final diagnostics = <V3Json>[];
  final repairs = _preflight(
    index,
    working,
    visibleIds,
    sectionId,
    paragraphs,
    diagnostics,
  );
  final issues = _issues(
    index,
    working,
    visibleIds,
    coldMysteryIds,
    repairs,
    metrics,
  );
  return DraftAudit._(working, sectionId, paragraphs, diagnostics, [
    if (issues.isNotEmpty)
      _packet(issues, index, working, sectionId, paragraphs),
  ]);
}

final _movement = RegExp(
  r'离开|离去|离校|离场|走出|走进|抵达|到达|来到|归来|返回|搬离|迁出|入住|arrived|departed|\bleft\b',
  caseSensitive: false,
);
// Select possible acts of physical presence in the named person's clause.
// These are candidate passages only, never an automatic finding of absence.
final _physicalAction = RegExp(
  '${_movement.pattern}|'
  r'抬头|回头|转身|起身|站在|站起|坐在|坐下|伸手|握住|握手|牵起|拥抱|搀扶|挥手|行礼|走在|走向|踏进|进门|俯身|蹲下|\b(stood|sat|walked|shook hands|hugged)\b',
  caseSensitive: false,
);
final _clauseEnd = RegExp(r'[，。！？；：、,.!?;:]');

bool _namedAction(String text, Set<String> names) {
  if (!_physicalAction.hasMatch(text)) return false;
  for (final clause in text.split(_clauseEnd)) {
    final action = _physicalAction.firstMatch(clause);
    if (action != null &&
        names.any(clause.substring(0, action.start).contains)) {
      return true;
    }
  }
  return false;
}

Iterable<String> _citations(V3Json row) sync* {
  if (row['evidence'] == null) return;
  for (final e in v3Rows(row, 'evidence')) {
    yield e['paragraph_id'];
  }
}

V3Json _packet(
  List<_Issue> issues,
  StoryIndex index,
  V3Json draft,
  String sectionId,
  Map<String, String> paragraphs,
) {
  final pids = paragraphs.keys.toList();
  final offsets = {for (final (i, id) in pids.indexed) id: i};
  final selected = <String>{};
  final disputes = <V3Json>[];
  final cards = <String>{};
  final places = <String>{};
  final proposed = <String, V3Json>{}, archive = <String, V3Json>{};
  final scenes = v3Rows(
    draft,
    'scenes',
  ).where((s) => s['temporal_context'] == 'current');
  for (final (i, issue) in issues.indexed) {
    final allowed = <String>{};
    final owners = issue.kind == 'weak_replacement'
        ? index.expand([issue.old['entity_id']])
        : const <String>{};
    final ownerScenes = [
      if (owners.isNotEmpty)
        for (final s in scenes)
          if ((s['participant_ids'] as List).any(owners.contains)) s,
    ];
    bool inScene(V3Json scene, String pid) =>
        offsets[pid]! >= offsets[scene['start_paragraph_id']]! &&
        offsets[pid]! <= offsets[scene['end_paragraph_id']]!;
    void around(String pid) {
      final pos = offsets[pid]!;
      // Do not authorize neighboring text across a change of scene.
      final scene = issue.weakLocation
          ? ownerScenes.where((s) => inScene(s, pid)).firstOrNull
          : null;
      for (var k = max(0, pos - 2); k <= min(pids.length - 1, pos + 2); k++) {
        if (scene == null || inScene(scene, pids[k])) allowed.add(pids[k]);
      }
    }

    void propose(V3Json row) {
      proposed[row['local_id']] = {
        ..._summary(row),
        if (row['evidence'] != null) 'citations': _citations(row).toList(),
      };
    }

    for (final row in [issue.draft, ...issue.labels, ?issue.discard]) {
      propose(row);
      _citations(row).forEach(around);
    }
    if (issue.kind == 'weak_replacement') {
      final names = {
        for (final owner in owners)
          for (final label in index.labels[owner] ?? const <V3Json>[])
            if (label['type'] != 'disambiguators') label['value'] as String,
      };
      for (final scene in ownerScenes) {
        final start = scene['start_paragraph_id'] as String;
        allowed.add(start);
        if (issue.weakLocation) {
          propose(scene);
          if (scene['location_id'] case String id) {
            if (index.entities.containsKey(id)) {
              cards.add(id);
            } else {
              places.add(id);
              for (final name in v3Rows(
                draft,
                'names',
              ).where((r) => r['entity_id'] == id)) {
                allowed.addAll(
                  _citations(name).where((pid) => inScene(scene, pid)),
                );
              }
            }
          }
        }
        for (
          var k = offsets[start]!;
          k <= offsets[scene['end_paragraph_id']]!;
          k++
        ) {
          final text = paragraphs[pids[k]]!;
          if (issue.weakLocation
              ? _namedAction(text, names)
              : names.any(text.contains) && _movement.hasMatch(text)) {
            allowed.add(pids[k]);
          }
        }
      }
    }
    if (issue.kind == 'related_open') {
      final anchors = _citations(issue.draft).toSet();
      final subjects = index.expand(_subjects(issue.old));
      // A scene can corroborate another row describing the same event. Do
      // not inherit the rest of a long scene or an unrelated nearby scene.
      for (final scene in scenes) {
        final start = offsets[scene['start_paragraph_id']]!,
            end = offsets[scene['end_paragraph_id']]!;
        bool within(String id) => offsets[id]! >= start && offsets[id]! <= end;
        if (!anchors.any(within) || !_subjects(scene).any(subjects.contains)) {
          continue;
        }
        for (final r in [
          ...v3Rows(draft, 'state_slots'),
          ...v3Rows(draft, 'relationships'),
        ]) {
          if (r['temporal_context'] != 'current' ||
              !_subjects(r).any(subjects.contains)) {
            continue;
          }
          final marks = _citations(r).toList();
          if (!marks.every(within) ||
              !marks.any(anchors.contains) ||
              _witnessScore(index, r, issue.old, expanded: false) == 0) {
            continue;
          }
          propose(r);
          marks.forEach(around);
          if (_citations(scene).any(marks.contains)) propose(scene);
          final positions = marks.map((id) => offsets[id]!).toList()..sort();
          if (positions.last - positions.first <= 8) {
            allowed.addAll(pids.getRange(positions.first, positions.last + 1));
          }
        }
      }
      for (final change in v3Rows(draft, 'transitions')) {
        if (!const {'update_clue', 'resolve'}.contains(change['action']) ||
            !_citations(change).every(allowed.contains)) {
          continue;
        }
        if (index.records[change['target_record_id']]
            case final V3Json target) {
          if (_subjects(target).any(subjects.contains)) propose(change);
        }
      }
    }
    final ids = pids.where(allowed.contains).toList();
    disputes.add({
      ...issue.wire('i${i + 1}'),
      if (issue.weakLocation && ownerScenes.isNotEmpty)
        'context_scenes': [for (final scene in ownerScenes) scene['local_id']],
      'paragraph_ids': ids,
    });
    selected.addAll(ids);
    if (issue.kind == 'name_collision') {
      cards.add(issue.target);
    } else {
      archive[issue.target] = _summary(issue.old);
      cards.addAll(
        referencedEntities(issue.old).where(index.entities.containsKey),
      );
    }
  }
  final ids = pids.where(selected.contains).toList();
  final locationCards = [
    for (final id in places)
      [
        id,
        'location',
        for (final table in ['names', 'disambiguators'])
          for (final label in v3Rows(draft, table))
            if (label['entity_id'] == id)
              [
                table == 'names' ? 'name' : 'tag',
                label['local_id'],
                label['value'],
                ...qualifiers(label),
              ],
      ],
  ];
  final request = [
    storyPrompt('reconcile_v3'),
    if (issues.any((issue) => issue.weakLocation))
      storyPrompt('reconcile_location_v3'),
    sectionId,
    '争议 ${jsonEncode(disputes)}',
    '草稿 ${jsonEncode(proposed.values.toList())}',
    '旧记录 ${jsonEncode(archive.values.toList())}',
    '名册 ${jsonEncode(cards.map(index.card).toList())}',
    if (locationCards.isNotEmpty) '本章地点名册 ${jsonEncode(locationCards)}',
    for (final id in ids) '$id ${paragraphs[id]}',
  ].join('\n');
  return {
    'issues': disputes,
    'request': request,
    'paragraph_ids': ids,
    'characters': request.runes.length,
  };
}

/// Decisions carry neither a free-form target nor an arbitrary replacement.
/// Both are taken from one server-generated issue in this specific packet.
({
  V3Json draft,
  Map<String, String> entityRemap,
  Set<String> visibleIds,
  List<V3Json> diagnostics,
})
reconcileDraft({required DraftAudit audit, required List<V3Json> answers}) {
  final draft = audit._draft,
      packets = audit.packets,
      sectionId = audit._section;
  final diagnostics = [...audit.diagnostics];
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
      if (issue['kind'] == 'weak_replacement') {
        final discarded = v3Rows(
          result,
          'state_slots',
        ).singleWhere((r) => r['local_id'] == id);
        v3Rows(result, 'state_slots').remove(discarded);
        final prior = issue['discard_transition'];
        v3Rows(
          result,
          'transitions',
        ).removeWhere((r) => r['local_id'] == prior);
        diagnostics.add({
          'reason': 'weak_replacement',
          'target': target,
          'local_id': id,
          'transition_id': ?prior,
          'evidence': discarded['evidence'],
          'outcome':
              choice[1] == 'keep' ||
                  (arg is List && arg.length == 4 && arg[2] == 'inferred')
              ? 'keep'
              : 'retract',
        });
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
          final downgraded = v3Rows(
            result,
            'transitions',
          ).singleWhere((r) => r['local_id'] == id);
          downgraded['action'] = 'update_clue';
          diagnostics.add({
            'reason': 'premature_resolve',
            'local_id': id,
            'target': target,
            'evidence': downgraded['evidence'],
            'outcome': 'update_clue',
          });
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
              (issue['paragraph_ids'] as List).contains(e['paragraph_id']),
              'Evidence outside issue ${choice[0]}',
            );
          }
          // Validate before downgrading: even a discarded weak decision
          // must be well formed and quote its own authorized source text.
          checkedChapterDraft(
            {
              for (final key in v3DraftTables) key: <V3Json>[],
              'transitions': [change],
            },
            sectionId,
            {
              for (final pid in _citations(change))
                pid: audit._paragraphs[pid]!,
            },
            [],
          );
          if (!(issue['assertions'][arg[0]] as List).contains(arg[2])) {
            _require(
              arg[0] == 'retract' && arg[2] == 'inferred',
              'Insufficient evidence for ${choice[0]}',
            );
            diagnostics.add(_ignoredRetraction(change));
            continue;
          }
          v3Rows(result, 'transitions').add(change);
          extra.add(target);
      }
    }
    _require(pending.isEmpty, 'Missing decisions for ${pending.keys}');
  }
  return (
    draft: result,
    entityRemap: remap,
    visibleIds: extra,
    diagnostics: diagnostics,
  );
}
