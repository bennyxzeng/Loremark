part of 'chapter_audit.dart';

/// The only operands supplied by the reviewer are a quote from the
/// question's scope, or a neutral text replacement. IDs come from code.
extension _Review on ChapterAudit {
  // A string is an extract. A composed neutral phrase needs separate
  // literal support from this question. Return that support so the stored
  // evidence still backs the rewritten text.
  ({String text, List<List<String>>? evidence}) _neutralText(
    Json q,
    Json target,
    dynamic payload,
  ) {
    final allowed = (q['paragraph_ids'] as List).cast<String>();
    if (payload is List && payload.length == 2) {
      final text = textOf(payload.first, 'neutral text');
      final evidence = _source.evidence(payload.last);
      final words = wordPairs(text).toSet();
      require(
        evidence.every((e) => allowed.contains(e['paragraph_id'])) &&
            evidence.any((e) => wordPairs(e['quote']).any(words.contains)),
        'Unsupported neutral rewrite',
      );
      return (
        text: text,
        evidence: [
          for (final e in evidence)
            [e['paragraph_id'] as String, e['quote'] as String],
        ],
      );
    }
    final text = textOf(payload, 'neutral text');
    final hits = [
      for (final p in allowed)
        if (_source.paragraphs[p]!.contains(text)) p,
    ];
    require(hits.isNotEmpty, 'Neutral excerpt outside authorized paragraphs');
    final prior = target['evidence'] as List;
    if (prior.any((pair) => (pair.last as String).contains(text))) {
      return (text: text, evidence: null);
    }
    final cited = {for (final pair in prior) pair.first as String};
    final pool = hits.where(cited.contains).toList();
    final best = (pool.isNotEmpty ? pool : hits).reduce(
      (a, b) => paragraphNumber(a) >= paragraphNumber(b) ? a : b,
    );
    return (
      text: text,
      evidence: [
        [best, text],
      ],
    );
  }

  CheckedChapter _apply(Json? answer) {
    final decisions = <String, List>{};
    if (_issues.isEmpty) {
      require(answer == null, 'Unexpected review for A');
    } else {
      if (answer == null ||
          answer.length != 1 ||
          answer['decisions'] is! List) {
        throw const FormatException('Expected exactly one review object');
      }
      for (final row in answer['decisions']) {
        if (row is! List ||
            row.length != 3 ||
            row.first is! String ||
            decisions.containsKey(row.first)) {
          throw const FormatException('Invalid or repeated review decision');
        }
        decisions[row.first] = row;
      }
      require(decisions.length == _issues.length, 'Incomplete or extra review');
    }
    final draft = jsonDecode(jsonEncode(_draft)) as Json;
    final keep = <String>{};
    final visible = _input.context.visibleIds.toSet();
    final links = <Json>[];
    final distinct = <Json>[];
    final remaps = <String, String>{};
    final used = _trial.idMap.keys.toSet();
    final droppedTags = <String>{};
    final checkedText = <String>{};
    final confirmed = <(String, String)>{};
    final keptUnknown = <(String, String)>{};
    for (final q in _issues) {
      final row = decisions[q['id']];
      if (row == null || !q['actions'].contains(row[1])) {
        throw FormatException("Invalid decision for ${q['id']}");
      }
      final action = row[1], payload = row[2];
      if (action == 'keep' ||
          action == 'drop_edge' ||
          action == 'drop_change') {
        require(payload == null, 'Unexpected payload for $action');
        if (q['kind'] == 'related_open') keep.add(q['key']);
        if (q['kind'] == 'name_collision') {
          visible.add(q['other']['id']);
          // Keep has no separate citation. Wait for the last paragraph
          // the reviewer could have used to distinguish these two labels.
          final through = (q['paragraph_ids'] as List)
              .map(_source.position)
              .reduce(max);
          distinct.add({
            'source_label': q['candidate']['id'],
            'target_label': q['other']['id'],
            'visible_from_paragraph_id': paragraphId(
              max(through, _source.position(q['from'])),
            ),
          });
        }
        if (q['kind'] == 'premature_text') {
          require(q['forbidden'].isEmpty, 'Cannot keep forbidden text');
          checkedText.add(q['target']);
        }
        if (q['kind'] == 'vital_status_recheck') {
          keptUnknown.add((q['item']['id'], q['scene']['id']));
        }
        continue;
      }
      if (action == 'rewrite_neutral' || action == 'drop') {
        final table = q['table'] ?? 'state_slots';
        final rows = rowsOf(draft, table);
        final target = rows.singleWhere(
          (r) => table == 'eras'
              ? r['era_id'] == q['target'] && r['label'] != null
              : r['local_id'] == q['target'],
        );
        if (action == 'drop') {
          require(payload == null, 'Unexpected payload for drop');
          rows.remove(target);
          if (table == 'disambiguators' &&
              rowsOf(
                draft,
                'new_entities',
              ).any((r) => r['local_id'] == target['entity_id'])) {
            droppedTags.add(target['entity_id']);
          }
          if (table == 'scenes') {
            for (final (i, scene) in rows.indexed) {
              scene['scene_order'] = i + 1;
            }
          }
        } else {
          final rewritten = _neutralText(q, target, payload);
          require(
            !(q['forbidden'] as List).cast<String>().any(
              rewritten.text.contains,
            ),
            'Forbidden text for ${q['id']}',
          );
          if (target['slot'] == 'vital_status') {
            require(
              vitalStatus(rewritten.text) == vitalStatus(target['value']),
              'Neutral wording cannot change vital status',
            );
          }
          target[q['field']] = rewritten.text;
          if (rewritten.evidence case final evidence?) {
            // Keep the original last citation if the new support is earlier,
            // so a rewrite never surfaces before the row it replaces.
            int at(dynamic pair) => _source.position(pair.first);
            final last = (target['evidence'] as List).reduce(
              (a, b) => at(a) >= at(b) ? a : b,
            );
            target['evidence'] = evidence.any((e) => at(e) >= at(last))
                ? evidence
                : [evidence.first, last];
          }
          checkedText.add(q['target']);
        }
        continue;
      }
      final update = action == 'update_vital';
      if (update) {
        require(
          payload is List &&
              payload.length == 2 &&
              const {'存活', '死亡'}.contains(payload.first),
          'Invalid vital update',
        );
      }
      final evidence = _source.evidence(update ? payload.last : payload);
      final at = evidence
          .map((e) => _source.position(e['paragraph_id']))
          .reduce(max);
      require(
        evidence.every((e) => q['paragraph_ids'].contains(e['paragraph_id'])) &&
            (q['from'] == null || at >= _source.position(q['from'])),
        'Out-of-scope evidence for ${q['id']}',
      );
      final target = q['target'] as String;
      if (action == 'confirm') {
        require(
          evidence.any((e) => q['confirm_at'].contains(e['paragraph_id'])),
          'Confirmation must cite the disputed event',
        );
        confirmed.add((q['item']['id'], target));
        continue;
      }
      visible.add(target);
      var id = "review_${q['id']}";
      while (!used.add(id)) {
        id += '_';
      }
      switch (action) {
        case 'update_vital':
          rowsOf(draft, 'state_slots').add({
            'local_id': id,
            'entity_id': target,
            'slot': 'vital_status',
            'value': payload.first,
            'era_id': q['scene']['era_id'],
            'assertion': 'explicit',
            'evidence': payload.last,
          });
        case 'remap':
          final source = q['source'] as String;
          final label = q['candidate'] as Json;
          require(
            at == _at(label) &&
                evidence.any(
                  (e) =>
                      _source.position(e['paragraph_id']) == at &&
                      (e['quote'] as String).contains(label['value']),
                ),
            'Remap must cite the proposed name at its introduction',
          );
          require(
            !remaps.containsKey(source) &&
                !remaps.containsKey(target) &&
                !remaps.containsValue(source),
            'Conflicting remaps',
          );
          remaps[source] = target;
          rowsOf(draft, 'aliases').add({
            'local_id': label['id'],
            'entity_id': target,
            'value': label['value'],
            'evidence': payload,
          });
        case 'link':
          visible.add(q['source']);
          rowsOf(draft, 'identity_links').add({
            'local_id': id,
            'source_id': q['source'],
            'target_id': target,
            'reveal_paragraph_id': paragraphId(at),
            'evidence': payload,
          });
        case 'resolve' || 'retract':
          final witness = q['witness'] as Json;
          require(at >= _at(witness), 'Change precedes witness');
          rowsOf(draft, 'transitions').add({
            'local_id': id,
            'action': action,
            'target_record_id': target,
            'era_id': ?witness['era_id'],
            'description': action == 'resolve' ? '场次结束' : '事项撤回',
            'evidence': payload,
          });
        case 'associate':
          links.add({
            'source_id': q['source'],
            'target_id': target,
            'evidence': payload,
          });
        default:
          throw const FormatException('Unsupported action');
      }
    }
    // Recompute all reading boundaries. A new, unadjudicated conflict is a
    // stop, never a third call or fallback to the original draft.
    if (remaps.isNotEmpty) {
      _remapEntities(draft, remaps);
      droppedTags.removeAll(remaps.keys);
    }
    final merged = _merge(
      draft,
      keep,
      visible,
      links,
      droppedTags: droppedTags,
      distinctPairs: distinct,
    );
    final refs = {for (final e in merged.idMap.entries) e.value: e.key};
    String ref(Json r) => refs[r['id']] ?? r['id'];
    // Removing a scene must not silently turn a memory into a current
    // fact. A rewritten row must not push its reading boundary later.
    final original = {for (final r in _records) _ref(r['id']): r};
    for (final row in rowsOf(merged.section, 'records')) {
      final id = ref(row);
      final prior = original[id];
      if (prior == null) continue;
      require(
        prior['temporal_context'] == row['temporal_context'] &&
            prior['era_id'] == row['era_id'] &&
            (remaps.isEmpty ||
                checkedText.contains(id) ||
                _at(prior) <= _at(row)) &&
            (!checkedText.contains(id) || _at(row) <= _at(prior)),
        'Review changed the time or scope of $id',
      );
    }
    for (final pair in merged.reversals) {
      require(
        confirmed.contains((ref(pair.dead), ref(pair.alive))),
        'Unreviewed death reversal',
      );
    }
    for (final hit in _unresolved(merged)) {
      require(
        keptUnknown.contains((hit.old['id'], ref(hit.scene))),
        'Unreviewed unknown status',
      );
    }
    for (final risk in _SpoilerScan(this, merged).risks()) {
      // Only the semantic paraphrase alert is adjudicable. Neither keep
      // nor a simultaneous edit can waive a concrete forbidden name/term.
      require(
        risk.issue['forbidden'].isEmpty &&
            checkedText.contains(risk.issue['target']),
        'Unresolved premature text at ${risk.issue['target']}',
      );
    }
    return (
      chapter: <String, dynamic>{
        'section_id': _source.sectionId,
        'review_version': currentReviewVersion,
        if (droppedTags.isNotEmpty) 'dropped_tags': droppedTags.toList(),
        'paragraphs': _source.paragraphs,
        'draft': draft,
        if (keep.isNotEmpty) 'keep_open': keep.toList(),
        if (links.isNotEmpty) 'scene_links': links,
        if (distinct.isNotEmpty) 'distinct_pairs': distinct,
      },
      merged: merged,
    );
  }
}

/// Only a newly proposed organization or location can be folded into a
/// known dossier. Keep the established primary name and recognition tag.
/// Rewrite typed entity references, never record IDs, quotes or prose.
void _remapEntities(Json draft, Map<String, String> remaps) {
  rowsOf(
    draft,
    'new_entities',
  ).removeWhere((r) => remaps.containsKey(r['local_id']));
  for (final table in ['names', 'disambiguators']) {
    rowsOf(draft, table).removeWhere((r) => remaps.containsKey(r['entity_id']));
  }
  for (final table in factFields.keys) {
    for (final row in rowsOf(draft, table)) {
      for (final key in entityFields) {
        if (remaps[row[key]] case final target?) row[key] = target;
      }
      for (final key in entityLists) {
        if (row[key] case List ids) {
          row[key] = {for (final id in ids) remaps[id] ?? id}.toList();
        }
      }
    }
  }
}
