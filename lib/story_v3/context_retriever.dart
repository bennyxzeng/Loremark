import 'dart:convert';
import 'dart:math';

import 'compact_codec.dart';
import 'series_model.dart';
import 'story_matching.dart';

int _bytes(String text) => utf8.encode(text).length;

typedef ChapterRequest = ({
  String request,
  V3Json metrics,
  Set<String> visibleIds,
  Set<String> coldMysteryIds,
});

ChapterRequest chapterRequest({
  required V3Json snapshot,
  required Map<String, String> paragraphs,
  required String sectionId,
  required String volumeId,
  V3Json? briefing,
  int? budgetBytes,
  Set<String>? recentSections,
}) {
  if (budgetBytes != null && budgetBytes <= 0) {
    throw const FormatException('Expected positive budget');
  }
  final context = _Context(snapshot, volumeId, briefing);
  context.retrieve(
    ChapterTerms(paragraphs.values),
    recentSections: recentSections,
  );
  final bg = context.render(budgetBytes);
  final body = StringBuffer('NEW_SECTION $sectionId\n');
  for (final p in paragraphs.entries) {
    body.writeln('${p.key} ${p.value}');
  }
  final prompt = storyPrompt('update_chapter_v3');
  final request = '$prompt\n$chapterHeaders\n${bg.request}$body';
  return (
    request: request,
    visibleIds: bg.visibleIds,
    coldMysteryIds: bg.coldMysteryIds,
    metrics: {
      ...bg.metrics,
      'new_section_bytes': _bytes(body.toString()),
      'request_bytes': _bytes(request),
    },
  );
}

({String request, Set<String> visibleIds}) briefingRequest({
  required V3Json snapshot,
  required String volumeId,
  V3Json? briefing,
}) {
  final context = _Context(snapshot, volumeId, briefing, refresh: true);
  context.retrieve(null);
  final bg = context.render(null);
  return (
    request: '${storyPrompt("update_briefing_v3")}\n$volumeId\n${bg.request}',
    visibleIds: bg.visibleIds,
  );
}

const _headings = {
  'prior_briefing': 'PRIOR_BRIEFING [板块,有效性,依据,内容]',
  'recent_scenes': 'VOLUME_RECENT scenes [id,卷/章,起,止,参与,地点,摘要,接续,钩子]',
  'transitions': 'VOLUME_RECENT transitions [卷/章,动作,原id,新id,说明]',
  'cards': 'RECALLED_ARCHIVE cards [id,类别,[name/alias/tag,记录id,文字]...]',
  'state_slots': 'state_slots [id,卷/章,主体,格,值,关联]',
  'core_traits': 'core_traits [id,卷/章,主体,特征]',
  'identity_links': 'identity_links [id,卷/章,源,目标,揭晓段]',
  'relationships': 'relationships [id,卷/章,源,目标,类,标签,说明,关联]',
  'scenes': 'scenes [id,卷/章,起,止,参与,地点,摘要,接续,钩子]',
  'mysteries': 'mysteries [id,问题,关联,最新线索]',
  'cold_mysteries': 'cold_mysteries [id,问题,可选最新线索]',
};

class _Row {
  _Row(
    this.table,
    this.id,
    List cells,
    this.priority, {
    this.refs = const {},
    this.visible = const {},
  }) : text = '${jsonEncode(cells)}\n';
  final String table, id, text;
  final int priority;
  final Set<String> refs, visible;
  late final int bytes = _bytes(text);
}

String _short(V3Json row) =>
    (row['section_id'] as String).replaceFirst('.section-', '/');

final _quotations = RegExp(
  r'「([^「」]+)」|『([^『』]+)』|“([^“”]+)”|"([^"]+)"|‘([^‘’]+)’',
);

bool _echoedQuote(ChapterTerms terms, V3Json scene, Set<String> direct) {
  if (scene['assertion'] != 'inferred' ||
      scene['carryover_status'] != 'closed' ||
      (scene['hooks'] as List).isNotEmpty ||
      !(scene['participant_ids'] as List).any(direct.contains)) {
    return false;
  }
  for (final m in _quotations.allMatches(scene['summary'])) {
    final quote = normalizedName(m[0]!);
    if (quote.runes.length >= 6 && terms.exact(quote)) return true;
  }
  return false;
}

final _fate = RegExp(
  r'生死|死活|战死|阵亡|遇难|幸存|存活|活着|死亡|死了|下落|失踪|去向|alive|surviv|dead|missing|whereabouts',
  caseSensitive: false,
);
final _alive = RegExp(
  r'存活|活着|幸存|健在|生还|在世|无恙|alive|surviv',
  caseSensitive: false,
);

class _Context {
  _Context(this.snapshot, this.volume, this.briefing, {this.refresh = false})
    : index = StoryIndex(snapshot);

  final V3Json snapshot;
  final String volume;
  final V3Json? briefing;
  final bool refresh;
  final StoryIndex index;
  final rows = <_Row>[];
  final hits = <String>{}, strong = <String>{}, support = <String>{};
  final reasons = <String, Set<String>>{};
  final echoed = <String>{};
  final organizations = <String>{};
  final bridges = <String>{};
  final weakMentions = <String>{};
  final lastKnown = <String>{};

  // Only follow an explicit current membership from a named person once.
  // Do not turn the resulting organizations into new scene/relationship seeds.
  void _currentOrganizations(Set<String> direct) {
    bool namedPerson(String id) =>
        direct.contains(id) && index.entities[id]?['kind'] == 'character';
    for (final row in index.records.values) {
      final fact = SeriesRecord(row);
      if (!fact.current || !fact.explicit) continue;
      final linked = <String>{};
      if (fact.type == 'relationships' && row['category'] == 'hierarchy') {
        if (namedPerson(fact.source)) linked.add(fact.target);
        if (namedPerson(fact.target)) linked.add(fact.source);
      } else if (fact.type == 'state_slots' &&
          row['slot'] == 'affiliation' &&
          namedPerson(fact.subject)) {
        linked.addAll((row['related_entity_ids'] as List).cast<String>());
      }
      linked.removeWhere((id) => index.entities[id]?['kind'] != 'organization');
      if (linked.isEmpty) continue;
      bridges.add(fact.id);
      organizations.addAll(index.expand(linked));
    }
    if (organizations.isNotEmpty) reasons['organization'] = organizations;
  }

  bool _inVolume(V3Json row) =>
      (row['section_id'] as String).startsWith('$volume.');

  void _hit(String why, Iterable<String> ids) {
    final group = index.expand(ids);
    hits.addAll(group);
    if (why != 'approximate' && why != 'repeated_actor') strong.addAll(group);
    (reasons[why] ??= {}).addAll(group);
  }

  void _checkBriefing(List<V3Json> changes) {
    if (briefing == null) return;
    final changed = changes.map((t) => t['target_record_id']).toSet();
    for (final key in v3BriefingKeys) {
      for (final item in v3Rows(briefing!, key)) {
        final ids = List<String>.from(item['supporting_record_ids']);
        final stale = ids
            .where(
              (id) => !index.records.containsKey(id) || changed.contains(id),
            )
            .toList();
        // A resolved scene stays in the archive. It no longer supports an
        // outstanding commitment, even though the same record id still exists.
        if (stale.isEmpty) {
          support.addAll(ids);
          for (final id in ids) {
            _hit('briefing', referencedEntities(index.records[id]!));
          }
        }
        rows.add(
          _Row('prior_briefing', '$key-${rows.length}', [
            key,
            stale.isEmpty ? 'active' : {'stale': stale},
            ids,
            if (stale.isEmpty || refresh) item['text'],
          ], 0),
        );
      }
    }
  }

  void retrieve(ChapterTerms? terms, {Set<String>? recentSections}) {
    final changes = v3Rows(snapshot, 'transitions').where(_inVolume).toList();
    _checkBriefing(changes);
    final window =
        recentSections ??
        ({
          for (final r in [...v3Rows(snapshot, 'history'), ...changes])
            if (_inVolume(r)) r['section_id'] as String,
        }.toList()..sort(compareSeriesSections)).reversed.take(2).toSet();
    for (final t in changes) {
      if (!refresh &&
          (!window.contains(t['section_id']) || t['action'] == 'update_clue')) {
        continue;
      }
      rows.add(
        _Row('transitions', t['id'], [
          _short(t),
          t['action'],
          t['target_record_id'],
          t['replacement_record_id'],
          t['description'],
          ...qualifiers(t),
        ], 3),
      );
    }
    if (terms != null) {
      for (final e in index.labels.entries) {
        final names = e.value
            .where((row) => row['type'] != 'disambiguators')
            .map((row) => row['value'] as String);
        final person = index.entities[e.key]!['kind'] == 'character';
        final distinctive = names.where(
          (n) => !person || !weakCharacterName(n),
        );
        if (distinctive.any((n) => terms.exact(n, numbered: !person))) {
          _hit('exact', [e.key]);
        } else if (distinctive.any(
          (n) => terms.approximate(n, numbered: !person),
        )) {
          _hit('approximate', [e.key]);
        } else if (person && names.where(weakCharacterName).any(terms.exact)) {
          // A weak mention alone is insufficient. Repeated independent
          // uses can recall an optional card without seeding a bridge.
          weakMentions.add(e.key);
          if (names.any(terms.repeatedActor)) _hit('repeated_actor', [e.key]);
        }
      }
    }
    final direct = reasons['exact'] ?? const <String>{};
    _currentOrganizations(direct);
    final scenes = index.records.values
        .where((r) => r['type'] == 'scenes')
        .toList();
    final previous = v3Rows(snapshot, 'history').lastOrNull?['section_id'];
    final hooked = <String>{};
    for (final scene in scenes) {
      if ((refresh && _inVolume(scene)) ||
          (!refresh && scene['section_id'] == previous)) {
        _hit(refresh ? 'volume' : 'previous', referencedEntities(scene));
      }
      if (terms != null &&
          (scene['hooks'] as List).cast<String>().any(terms.exact)) {
        hooked.add(scene['id']);
        _hit('hook', referencedEntities(scene));
      } else if (terms != null && _echoedQuote(terms, scene, direct)) {
        echoed.add(scene['id']);
      }
    }
    final unknown = <String, List<V3Json>>{};
    for (final row in index.records.values) {
      if (row['type'] != 'mysteries' || !_fate.hasMatch(row['question'])) {
        continue;
      }
      for (final id in index.expand(
        (row['related_entity_ids'] as List).cast<String>(),
      )) {
        (unknown[id] ??= []).add(row);
      }
    }
    for (final row in index.records.values) {
      final fact = SeriesRecord(row);
      final refs = referencedEntities(row).toSet();
      final related = refs.any(hits.contains);
      final pinned = support.contains(fact.id);
      var table = fact.type;
      final base = [fact.id, _short(row)];
      List<dynamic> cells;
      var priority = 0;
      switch (table) {
        case 'state_slots':
          final unitStatus =
              organizations.contains(fact.subject) &&
              const {'active_mission', 'org_status'}.contains(row['slot']);
          final reverse =
              const {'active_goal', 'active_mission'}.contains(row['slot']) &&
              related;
          if (!pinned &&
              !hits.contains(fact.subject) &&
              !unitStatus &&
              !reverse &&
              !(refresh && _inVolume(row))) {
            continue;
          }
          final doubts = [
            if (row['slot'] == 'vital_status' && _alive.hasMatch(row['value']))
              for (final q in unknown[fact.subject] ?? const <V3Json>[])
                if (compareSeriesSections(q['section_id'], fact.sectionId) >
                        0 ||
                    (q['section_id'] == fact.sectionId &&
                        paragraphNumber(q['visible_from_paragraph_id']) >=
                            paragraphNumber(row['visible_from_paragraph_id'])))
                  q['id'],
          ];
          if (doubts.isNotEmpty) lastKnown.add(fact.id);
          cells = [
            ...base,
            fact.subject,
            row['slot'],
            doubts.isNotEmpty
                ? "仅为当时记录（${row['value']}），另有相关疑点，请核对${doubts.join('、')}"
                : row['value'],
            row['related_entity_ids'],
          ];
        case 'core_traits':
          if (!pinned && !hits.contains(fact.subject)) continue;
          cells = [...base, fact.subject, row['value']];
        case 'identity_links':
          if (!pinned && !related) continue;
          cells = [
            ...base,
            fact.source,
            fact.target,
            row['reveal_paragraph_id'],
          ];
        case 'relationships':
          final both = hits.contains(fact.source) && hits.contains(fact.target);
          if (!pinned &&
              !both &&
              !bridges.contains(fact.id) &&
              !(related && row['category'] == 'belief_or_pact') &&
              !(refresh && _inVolume(row))) {
            continue;
          }
          cells = [
            ...base,
            fact.source,
            fact.target,
            row['category'],
            row['label'],
            row['description'],
            row['related_entity_ids'],
          ];
          if (!both && !pinned && !bridges.contains(fact.id)) priority = 1;
        case 'scenes':
          final recent = _inVolume(row);
          final keep =
              hooked.contains(fact.id) ||
              echoed.contains(fact.id) ||
              pinned ||
              (recent && (refresh || fact.sectionId == previous));
          if (!keep && !(fact.ongoing && (recent || related))) continue;
          if (recent) table = 'recent_scenes';
          cells = [
            ...base,
            row['start_paragraph_id'],
            row['end_paragraph_id'],
            row['participant_ids'],
            row['location_id'],
            row['summary'],
            row['carryover_status'],
            row['hooks'],
          ];
          if (!keep) priority = recent ? 1 : 2;
        case 'mysteries':
          cells = [fact.id, row['question']];
          final clue = row['latest_clue'] as V3Json?;
          if (pinned || related || refresh) {
            cells.addAll([
              row['related_entity_ids'],
              if (clue != null) [clue['description'], ...qualifiers(clue)],
            ]);
          } else {
            table = 'cold_mysteries';
            // No update_clue in the chapter change list. Carry the latest
            // clue here too, without granting access to omitted entity IDs.
            if (clue != null) {
              cells.add([clue['description'], ...qualifiers(clue)]);
            }
            priority = 5;
            refs.clear();
          }
        default:
          continue; // names, tags and aliases are grouped by entity
      }
      if (!pinned &&
          priority < 4 &&
          !refs.any(strong.contains) &&
          !refs.any(organizations.contains) &&
          !(fact.type == 'scenes' &&
              (_inVolume(row) || hooked.contains(fact.id)))) {
        priority = 4;
      }
      if (table != 'cold_mysteries') cells.addAll(qualifiers(row));
      rows.add(
        _Row(table, fact.id, cells, priority, refs: refs, visible: {fact.id}),
      );
    }
  }

  /// A row travels with every card needed to interpret it. Only complete
  /// optional rows are omitted. Pinned rows can exceed the experimental target.
  ChapterRequest render(int? budget) {
    final cards = <String, _Row>{};
    for (final id in {...hits, for (final row in rows) ...row.refs}) {
      cards[id] = _Row(
        'cards',
        id,
        index.card(id),
        strong.contains(id)
            ? 0
            : hits.contains(id)
            ? 4
            : 6,
        visible: {
          id,
          for (final r in index.labels[id] ?? const <V3Json>[])
            r['id'] as String,
        },
      );
    }
    final selected = <_Row>{};
    final headings = <String>{};
    var bytes = 0;
    final all = [...rows, ...cards.values];
    for (var priority = 0; priority <= 5; priority++) {
      for (final row in all.where((r) => r.priority == priority)) {
        final batch = {
          row,
          for (final id in row.refs) cards[id]!,
        }.difference(selected);
        final tables = batch.map((r) => r.table).toSet().difference(headings);
        final cost =
            batch.fold<int>(0, (n, r) => n + r.bytes) +
            tables.fold<int>(0, (n, t) => n + _bytes('${_headings[t]}\n'));
        if (priority > 0 && budget != null && bytes + cost > budget) continue;
        bytes += cost;
        headings.addAll(tables);
        selected.addAll(batch);
      }
    }
    final text = StringBuffer();
    final metrics = <String, V3Json>{};
    var candidate = 0;
    for (final entry in _headings.entries) {
      final group = all.where((r) => r.table == entry.key).toList();
      if (group.isEmpty) continue;
      final chosen = group.where(selected.contains).toList();
      if (chosen.isNotEmpty) {
        text.writeln(entry.value);
        for (final r in chosen) {
          text.write(r.text);
        }
      }
      int size(List<_Row> group) => group.isEmpty
          ? 0
          : group.fold(_bytes('${entry.value}\n'), (n, r) => n + r.bytes);
      candidate += size(group);
      metrics[entry.key] = {
        'candidate_bytes': size(group),
        'selected_bytes': size(chosen),
        'candidate_count': group.length,
        'selected_count': chosen.length,
        'omitted_ids': [
          for (final r in group)
            if (!selected.contains(r)) r.id,
        ],
      };
    }
    assert(_bytes(text.toString()) == bytes);
    final visible = {for (final r in selected) ...r.visible};
    return (
      request: text.toString(),
      visibleIds: visible,
      coldMysteryIds: {
        for (final r in selected)
          if (r.table == 'cold_mysteries') r.id,
      },
      metrics: {
        'candidate_bytes': candidate,
        'selected_bytes': bytes,
        'by_class': metrics,
        'soft_budget_bytes': budget,
        'over_budget_bytes': budget == null ? 0 : max(0, bytes - budget),
        'weak_name_mentions': weakMentions.toList(),
        'corroborated_weak_mentions': weakMentions
            .intersection(strong)
            .toList(),
        'last_known_vital_ids': lastKnown.where(visible.contains).toList(),
        'matched_entities': {
          for (final e in reasons.entries) e.key: e.value.toList(),
        },
        'echoed_scene_ids': echoed.toList(),
        'organization_bridge_ids': bridges.toList(),
        'available_entities': index.entities.length,
        'available_records': index.records.length,
        'visible_records': visible.where(index.records.containsKey).length,
        'omitted_ids': [
          for (final r in all)
            if (!selected.contains(r)) ...r.visible,
        ],
        'retained_matched_entities': hits
            .union(organizations)
            .where(visible.contains)
            .length,
        'candidate_matched_entities': hits.union(organizations).length,
      },
    );
  }
}
