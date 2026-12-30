part of 'chapter_audit.dart';

extension _VitalReview on ChapterAudit {
  void _guardVitals() {
    for (final pair in _trial.reversals) {
      final dead = pair.dead, alive = pair.alive;
      final local = alive['section_id'] == _source.sectionId;
      final anchors = local
          ? _quotes(alive)
          : _records
                .where((r) => SeriesRecord(r).confirmedLink)
                .expand(_quotes);
      _ask(
        {
          'kind': 'vital_reversal',
          'target': _ref(alive['id']),
          'item': _view(dead),
          'candidate': _view(alive),
          'confirm_at': anchors.toList(),
          'visible_ids': [_ref(dead['id']), _ref(alive['id'])],
          'actions': ['confirm', if (local) 'drop'],
        },
        [
          if (dead['section_id'] == _source.sectionId) ..._quotes(dead),
          ...anchors,
        ],
      );
    }
    for (final hit in _unresolved(_trial)) {
      final old = hit.old, scene = hit.scene;
      _ask(
        {
          'kind': 'vital_status_recheck',
          'target': old['entity_id'],
          'item': _view(old),
          'scene': _view(scene),
          'visible_ids': [old['entity_id'], old['id'], _ref(scene['id'])],
          'actions': [if (hit.mentions.isNotEmpty) 'update_vital', 'keep'],
        },
        hit.mentions,
        from: hit.start,
        through: _source.position(scene['end_paragraph_id']),
      );
    }
  }

  /// Stay within a qualifying scene and a comparable era. A mention in
  /// someone else's conversation cannot establish physical presence.
  Iterable<({Json old, Json scene, int start, List<String> mentions})>
  _unresolved(TimelineMerge merged) sync* {
    final rows = rowsOf(merged.section, 'records');
    final unknown = _before.records.values.where(
      (r) => r['attributed_to_id'] == null && recordedVital(r) == '未知',
    );
    if (unknown.isEmpty || !rows.any((r) => r['type'] == 'scenes')) return;
    final index = StoryIndex(merged.snapshot);
    final timeline = EraTimeline()
      ..reveal([
        for (final era in rowsOf(merged.snapshot, 'eras'))
          {...era, 'before': <String>[]},
      ]);
    final scenes = rows.where(
      (r) => r['type'] == 'scenes' && SeriesRecord(r).current,
    );
    final done = <String>{};
    int boundary(Json? r) =>
        r?['section_id'] == _source.sectionId ? _at(r!) : 0;
    for (final old in unknown) {
      final id = old['entity_id'] as String;
      final owner = index.canonical(id);
      bool eligible(Json r) =>
          old['era_id'] == r['era_id'] ||
          timeline.earlier(old['era_id'], r['era_id']);
      if (done.contains(owner) ||
          rows.any(
            (r) =>
                SeriesRecord(r).current &&
                r['attributed_to_id'] == null &&
                const {'存活', '死亡'}.contains(recordedVital(r)) &&
                index.canonical(r['entity_id']) == owner &&
                eligible(r) &&
                index.records.containsKey(r['id']),
          )) {
        continue;
      }
      final people = index.expand([id]);
      final names = <String, int>{};
      for (final who in people) {
        final reveal = boundary(index.identityBoundary(id, id, [who]));
        for (final r in [
          ..._before.labels[who] ?? <Json>[],
          ...index.labels[who] ?? <Json>[],
        ]) {
          final value = r['value'] as String;
          final at = max(reveal, boundary(r));
          names[value] = min(names[value] ?? at, at);
        }
      }
      Json? fallback;
      for (final scene in scenes.where(eligible)) {
        final actors = (scene['participant_ids'] as List).cast<String>();
        if (!actors.any(people.contains)) continue;
        // A later reveal must not authorize a correction on an earlier,
        // separately named appearance, even within the same scene.
        final reveal = boundary(index.identityBoundary(id, id, actors));
        final lo = max(_source.position(scene['start_paragraph_id']), reveal);
        final hi = _source.position(scene['end_paragraph_id']);
        if (lo > hi) continue;
        final mentions = <String>[];
        for (final e in _source.paragraphs.entries) {
          final n = paragraphNumber(e.key);
          if (n >= lo &&
              n <= hi &&
              names.entries.any(
                (name) => name.value <= n && e.value.contains(name.key),
              )) {
            mentions.add(e.key);
          }
        }
        if (mentions.isEmpty) {
          fallback ??= scene;
          continue;
        }
        done.add(owner);
        yield (old: old, scene: scene, start: lo, mentions: mentions);
        break;
      }
      // No name anchor grants no evidence. Never send the whole scene
      // or infer survival from the participant list alone.
      if (fallback != null && done.add(owner)) {
        yield (
          old: old,
          scene: fallback,
          start: _source.position(fallback['start_paragraph_id']),
          mentions: <String>[],
        );
      }
    }
  }
}
