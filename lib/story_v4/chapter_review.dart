part of 'chapter_audit.dart';

/// The only operands supplied by the reviewer are a quote from the
/// question's scope, or a neutral text replacement. IDs come from code.
extension _Review on ChapterAudit {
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
        continue;
      }
      if (action == 'rewrite_neutral') {
        final text = textOf(payload, 'neutral text');
        require(
          (q['paragraph_ids'] as List).any(
            (p) => _source.paragraphs[p]!.contains(text),
          ),
          'Neutral text must be a literal excerpt within scope',
        );
        final target = rowsOf(
          draft,
          q['table'],
        ).singleWhere((r) => r['local_id'] == q['target']);
        target[q['field']] = text;
        continue;
      }
      final evidence = _source.evidence(payload);
      final at = evidence
          .map((e) => _source.position(e['paragraph_id']))
          .reduce(max);
      require(
        evidence.every((e) => q['paragraph_ids'].contains(e['paragraph_id'])) &&
            (q['from'] == null || at >= _source.position(q['from'])),
        'Out-of-scope evidence for ${q['id']}',
      );
      final target = q['target'] as String;
      visible.add(target);
      var id = "review_${q['id']}";
      while (!used.add(id)) {
        id += '_';
      }
      switch (action) {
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
          if (q['kind'] == 'related_open') {
            require(at >= _at(q['witness']), 'Change precedes witness');
          }
          final witness = q['witness'] ?? q['new_scene'];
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
    final merged = _merge(draft, keep, visible, links);
    require(_premature(merged).isEmpty, 'Unresolved premature text');
    return (
      chapter: <String, dynamic>{
        'section_id': _source.sectionId,
        'review_version': 1,
        'paragraphs': _source.paragraphs,
        'draft': draft,
        if (keep.isNotEmpty) 'keep_open': keep.toList(),
        if (links.isNotEmpty) 'scene_links': links,
      },
      merged: merged,
    );
  }
}
