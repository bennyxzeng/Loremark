part of 'chapter_audit.dart';

bool _collision(String a, String b, String kind) {
  if (weakCharacterName(a) || weakCharacterName(b)) return false;
  if (similarNames(a, b, numbered: kind != 'character')) return true;
  if (kind != 'organization') return false;
  // A shortened organization name can retain non-adjacent characters.
  // Treat only a substantial ordered subsequence as a question, never a link.
  final x = normalizedName(a), y = normalizedName(b);
  final (short, long) = x.length < y.length ? (x, y) : (y, x);
  if (short.runes.length < 3 ||
      long.length > short.length * 4 ||
      !long.startsWith(short[0])) {
    return false;
  }
  var at = 0;
  for (final rune in short.runes) {
    final ch = String.fromCharCode(rune);
    final next = long.indexOf(ch, at);
    if (next < 0) return false;
    at = next + ch.length;
  }
  return true;
}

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
            !_collision(row['value'], old['value'], kind) ||
            !seen.add(x.compareTo(y) < 0 ? (x, y) : (y, x))) {
          continue;
        }
        final dossier = [
          ..._before.labels[other] ?? <Json>[],
          ..._before.scenes.reversed
              .where((r) => referencedEntities(r).contains(other))
              .take(1),
        ];
        final source = _ref(who), target = _ref(other);
        final names = {
          for (final r in [...dossier, old])
            if (_label(r) && r['value'] != row['value']) r['value'] as String,
        };
        final at = max(
          _at(row),
          old['section_id'] == _source.sectionId ? _at(old) : 0,
        );
        final together = [
          for (final p in _source.paragraphs.entries)
            if (paragraphNumber(p.key) >= at &&
                p.value.contains(row['value']) &&
                names.any(p.value.contains))
              p.key,
        ];
        _ask(
          {
            'kind': 'name_collision',
            'source': source,
            'target': target,
            'candidate': _view(row),
            'other': _view(old),
            'dossier': dossier.map(_view).toList(),
            'visible_ids': {
              source,
              target,
              for (final r in dossier) r['id'] as String,
            }.toList(),
            // Don't grant a link at the first shared callsign when a
            // distinct old name is only supplied together with it later.
            'from': together.firstOrNull ?? paragraphId(at),
            'actions': ['keep', 'link'],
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
    final timeline = EraTimeline()
      ..reveal([
        for (final era in rowsOf(_trial.snapshot, 'eras'))
          {...era, 'before': <String>[]},
      ]);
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
          'actions': [
            'keep',
            'associate',
            if (SeriesRecord(old).ongoing &&
                SeriesRecord(scene).current &&
                (old['era_id'] == scene['era_id'] ||
                    timeline.earlier(old['era_id'], scene['era_id'])))
              'resolve',
          ],
        },
        [..._quotes(scene), scene['end_paragraph_id']],
      );
    }
  }

  // Guard the free-text surfaces affected by a supplemental identity.
  // A review answer can't introduce arbitrary replacement prose.
  void _guardText() {
    for (final risk in _premature(_trial)) {
      _ask(
        {
          ...risk,
          'kind': 'premature_text',
          'actions': ['rewrite_neutral'],
        },
        [risk['through']],
        through: paragraphNumber(risk['through']),
      );
    }
  }

  Iterable<Json> _premature(TimelineMerge merged) sync* {
    final rows = rowsOf(merged.section, 'records');
    final oldNames = _before.records.values
        .where(_label)
        .map((r) => r['value'])
        .toSet();
    final names = <String, int>{};
    for (final label in rows.where(_label)) {
      final name = label['value'] as String;
      if (name.runes.length < 2 || oldNames.contains(name)) continue;
      final first = _source.paragraphs.entries
          .where((p) => p.value.contains(name))
          .firstOrNull;
      final at = max(
        _at(label),
        first == null ? 0 : paragraphNumber(first.key),
      );
      names[name] = min(names[name] ?? at, at);
    }
    final pairs = <String, int>{};
    for (final p in _source.paragraphs.entries) {
      for (final pair in namePairs(p.value)) {
        pairs.putIfAbsent(pair, () => paragraphNumber(p.key));
      }
    }
    final known = <String>{
      for (final r in _before.records.values)
        for (final k in ['summary', 'value', 'label', 'description'])
          if (r[k] case String s) ...namePairs(s),
    };
    final local = {for (final e in merged.idMap.entries) e.value: e.key};
    for (final row in rows) {
      if (!const {
        'disambiguators',
        'scenes',
        'names',
        'aliases',
      }.contains(row['type'])) {
        continue;
      }
      final key = row['type'] == 'scenes' ? 'summary' : 'value';
      final value = row[key] as String;
      final at = _at(row);
      final late = {
        for (final e in names.entries)
          if (e.value > at && value.contains(e.key)) e.key,
        for (final pair in namePairs(value))
          if ((pairs[pair] ?? 0) > at && !known.contains(pair)) pair,
      };
      if (late.isEmpty) continue;
      final ref = local[row['id']]!;
      yield {
        'target': ref,
        'table': row['type'],
        'field': key,
        'value': value,
        'through': paragraphId(at),
        'forbidden': late.toList(),
        'visible_ids': [ref],
      };
    }
  }
}
