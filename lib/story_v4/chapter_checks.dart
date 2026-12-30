part of 'chapter_audit.dart';

bool _label(Json row) => row['type'] == 'names' || row['type'] == 'aliases';
int _at(Json row) => paragraphNumber(row['visible_from_paragraph_id']);

extension _Checks on ChapterAudit {
  void _collisions() {
    final current = StoryIndex(_trial.snapshot);
    final labels = _before.records.values.where(_label).toList();
    final seen = <(String, String)>{};
    for (final row in _records.where(_label)) {
      final who = row['entity_id'] as String;
      final kind = current.kinds[who]!;
      for (final old in labels) {
        final other = old['entity_id'] as String;
        final x = current.canonical(who), y = current.canonical(other);
        if (x == y ||
            kind != current.kinds[other] ||
            current.distinct.contains(entityPair(x, y)) ||
            !current.collides(row, old) ||
            !seen.add(entityPair(x, y))) {
          continue;
        }
        final at = max(
          _at(row),
          old['section_id'] == _source.sectionId ? _at(old) : 0,
        );
        bool profile(Json r) =>
            r['type'] == 'disambiguators' ||
            _label(r) ||
            const {'affiliation', 'vital_status'}.contains(r['slot']);
        final dossier = [
          for (final r in _before.records.values)
            if (profile(r) &&
                _before.canonical(r['entity_id']) == _before.canonical(other))
              r,
          for (final r in _records)
            if (profile(r) && r['entity_id'] == other && _at(r) <= at) r,
          ..._before.scenes.reversed
              .where((r) => referencedEntities(r).contains(other))
              .take(1),
        ];
        final source = _ref(who), target = _ref(other);
        final names = {
          for (final r in [...dossier, old])
            if (_label(r) && r['value'] != row['value']) r['value'] as String,
        };
        final candidateProfile = [
          for (final r in _records)
            if (profile(r) && r != row && r['entity_id'] == who && _at(r) <= at)
              r,
        ];
        final together = [
          for (final p in _source.paragraphs.entries)
            if (paragraphNumber(p.key) >= at &&
                p.value.contains(row['value']) &&
                names.any(p.value.contains))
              p.key,
        ];
        final from = together.firstOrNull ?? paragraphId(at);
        final canRemap =
            kind != 'character' &&
            row['type'] == 'names' &&
            !_before.kinds.containsKey(who) &&
            _source.position(from) == _at(row) &&
            current.canonical(who) == who &&
            !current.groups.containsKey(who);
        _ask(
          {
            'kind': 'name_collision',
            'source': source,
            'target': target,
            'candidate': _view(row),
            'other': _view(old),
            'candidate_profile': candidateProfile.map(_view).toList(),
            'dossier': dossier.map(_view).toList(),
            'visible_ids': {
              source,
              target,
              for (final r in [row, old, ...dossier, ...candidateProfile])
                _ref(r['id']),
            }.toList(),
            // Don't grant a link at the first shared callsign when a
            // distinct old name is only supplied together with it later.
            'from': from,
            'actions': ['keep', 'link', if (canRemap) 'remap'],
          },
          [
            ..._quotes(row),
            if (old['section_id'] == _source.sectionId) ..._quotes(old),
            ...together,
          ],
        );
      }
      labels.add(row);
    }
  }

  void _coldSearch() {
    final hits = <String, ({StoryHit hit, Json scene, Json diagnostic})>{};
    final pending = {
      for (final q in _issues)
        if (q['kind'] == 'related_open') q['target'],
    };
    final sent = _input.context.visibleIds;
    for (final scene in _records.where((r) => r['type'] == 'scenes')) {
      final start = paragraphNumber(scene['start_paragraph_id']),
          end = paragraphNumber(scene['end_paragraph_id']);
      final actors = referencedEntities(scene).toSet();
      final query = <String>[
        scene['summary'],
        ...List<String>.from(scene['hooks']),
        for (final r in _records)
          if (_at(r) >= start &&
              _at(r) <= end &&
              referencedEntities(r).any(actors.contains))
            for (final k in ['value', 'description', 'label'])
              if (r[k] case String s) s,
        for (final id in actors) ?_before.names[id],
      ];
      final matches = _before.search(query).scenes;
      final ref = _ref(scene['id']);
      if (matches.isEmpty) _search.add({'scene': ref, 'reason': 'no_match'});
      for (final hit in matches) {
        final sameEra =
            scene['era_id'] != null && scene['era_id'] == hit.row['era_id'];
        final specific =
            hit.sources.contains('hook') ||
            hit.sources.contains('specific_term');
        final joint = hit.sources.contains('co_participants');
        final reason = sent.contains(hit.id)
            ? 'already_sent'
            : pending.contains(hit.id)
            ? 'already_under_review'
            : !specific &&
                  hit.terms.length < 2 &&
                  !(sameEra && joint && hit.terms.isNotEmpty)
            ? 'weak_overlap'
            : 'candidate';
        final d = <String, dynamic>{
          'scene': ref,
          'record': hit.id,
          'score': hit.score,
          'terms': hit.terms.toList(),
          'sources': hit.sources.toList(),
          'same_era': sameEra,
          'reason': reason,
        };
        _search.add(d);
        if (reason != 'candidate') continue;
        final previous = hits[hit.id];
        if (previous != null && previous.hit.score >= hit.score) {
          d['reason'] = 'duplicate';
        } else {
          previous?.diagnostic['reason'] = 'duplicate';
          hits[hit.id] = (hit: hit, scene: scene, diagnostic: d);
        }
      }
    }
    final ranked = hits.values.toList()
      ..sort((a, b) {
        final cmp = b.hit.score.compareTo(a.hit.score);
        return cmp != 0 ? cmp : a.hit.id.compareTo(b.hit.id);
      });
    _gap.addAll({
      'records': [for (final r in ranked) r.hit.id],
      'scenes': {for (final r in ranked) _ref(r.scene['id'])}.toList(),
      'actors': {
        for (final r in ranked)
          for (final id in r.scene['participant_ids'])
            _ref(_before.canonical(id)),
      }.toList(),
    });
    for (final (i, r) in ranked.indexed) {
      r.diagnostic['reason'] = i < 2 ? 'selected' : 'review_limit';
      if (i >= 2) continue;
      final old = r.hit.row, scene = r.scene;
      final source = _ref(scene['id']);
      _ask(
        {
          'kind': 'cold_scene',
          'source': source,
          'target': r.hit.id,
          'item': _view(old),
          'new_scene': _view(scene),
          'visible_ids': [source, r.hit.id],
          'from': scene['start_paragraph_id'],
          // A lexical match alone grants no authority to close a
          // commitment. Strong witnesses are handled by related_open.
          'actions': ['keep', 'associate'],
        },
        [..._quotes(scene), scene['end_paragraph_id']],
      );
    }
  }
}
