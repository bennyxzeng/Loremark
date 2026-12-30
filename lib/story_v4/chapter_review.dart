part of 'chapter_audit.dart';

/// The only operands supplied by the reviewer are a quote from the
/// question's scope, or a neutral text replacement. IDs come from code.
extension _Review on ChapterAudit {
  // A string is an extract. A composed neutral phrase needs separate
  // literal support from this question. Do not replace the original
  // evidence or shift its visibility to the reviewer's citation.
  String _neutralText(Json q, dynamic payload) {
    final allowed = q['paragraph_ids'] as List;
    if (payload is List && payload.length == 2) {
      final text = textOf(payload.first, 'neutral text');
      final evidence = _source.evidence(payload.last);
      final words = wordPairs(text).toSet();
      require(
        evidence.every((e) => allowed.contains(e['paragraph_id'])) &&
            evidence.any((e) => wordPairs(e['quote']).any(words.contains)),
        'Unsupported neutral rewrite',
      );
      return text;
    }
    final text = textOf(payload, 'neutral text');
    require(
      allowed.any((p) => _source.paragraphs[p]!.contains(text)),
      'Neutral excerpt outside authorized paragraphs',
    );
    return text;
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
          final text = _neutralText(q, payload);
          require(
            !(q['forbidden'] as List).cast<String>().any(text.contains),
            'Forbidden text for ${q['id']}',
          );
          if (target['slot'] == 'vital_status') {
            require(
              vitalStatus(text) == vitalStatus(target['value']),
              'Neutral wording cannot change vital status',
            );
          }
          target[q['field']] = text;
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
    final merged = _merge(draft, keep, visible, links, droppedTags);
    final refs = {for (final e in merged.idMap.entries) e.value: e.key};
    String ref(Json r) => refs[r['id']] ?? r['id'];
    // Removing a scene must not silently turn a memory into a current
    // fact. A rewritten row keeps its original reading boundary as well.
    final original = {for (final r in _records) _ref(r['id']): r};
    for (final row in rowsOf(merged.section, 'records')) {
      final id = ref(row);
      final prior = original[id];
      if (prior == null) continue;
      require(
        prior['temporal_context'] == row['temporal_context'] &&
            prior['era_id'] == row['era_id'] &&
            (!checkedText.contains(id) || _at(prior) == _at(row)),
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
        risk['forbidden'].isEmpty && checkedText.contains(risk['target']),
        'Unresolved premature text at ${risk['target']}',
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
      },
      merged: merged,
    );
  }
}
