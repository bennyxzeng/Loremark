part of 'chapter_audit.dart';

/// Only the chapter and its committed prefix participate. In particular
/// neither name frequencies nor later changes come from a future chapter.
class _SpoilerScan {
  _SpoilerScan(this.audit, this.merged) {
    for (final p in source.paragraphs.entries) {
      final n = paragraphNumber(p.key);
      for (final pair in wordPairs(p.value).toSet()) {
        (occurrences[pair] ??= []).add(n);
      }
    }
    final oldNames = before.history.values
        .where(_label)
        .map((r) => r['value'])
        .toSet();
    for (final label in rows.where(_label)) {
      final name = label['value'] as String;
      if (oldNames.contains(name)) continue;
      int? firstPos;
      for (final p in source.paragraphs.entries) {
        if (!p.value.contains(name)) continue;
        final n = paragraphNumber(p.key);
        if (firstPos == null || n < firstPos) firstPos = n;
      }
      if (name.runes.length == 1) {
        if (label['type'] == 'names') {
          singleNames.add((
            who: before.canonical(label['entity_id']),
            name: name,
            reveal: _at(label),
            firstPos: firstPos,
          ));
        }
        continue;
      }
      if (name.runes.length < 2) continue;
      final reveal = max(_at(label), firstPos ?? 0);
      names[name] = min(names[name] ?? reveal, reveal);
    }
    for (final row in rows) {
      final at = _at(row);
      final subjects = referencedEntities(row).map(before.canonical).toSet();
      for (final who in subjects) {
        final last = draftTerms[who] ??= {};
        for (final pair in _terms(row)) {
          last[pair] = max(last[pair] ?? 0, at);
        }
      }
      if (SeriesRecord(row).confirmedLink) {
        for (final who in [row['source_id'], row['target_id']]) {
          changes[before.canonical(who)] = at;
        }
      } else if (SeriesRecord(row).current &&
          const {'死亡', '未知'}.contains(recordedVital(row)) &&
          row['attributed_to_id'] == null) {
        changes[before.canonical(row['entity_id'])] = at;
      }
    }
  }
  static final _particle = RegExp('[的了着过吗呢]');
  final ChapterAudit audit;
  final TimelineMerge merged;
  ChapterSource get source => audit._source;
  StoryIndex get before => audit._before;
  late final rows = rowsOf(merged.section, 'records');
  late final local = {for (final e in merged.idMap.entries) e.value: e.key};
  late final labels = [
    ...before.records.values.where(_label),
    ...rows.where(_label),
  ];
  late final scenes = rows.where((r) => r['type'] == 'scenes').toList();
  final occurrences = <String, List<int>>{};
  final draftTerms = <String, Map<String, int>>{};
  final names = <String, int>{};
  final singleNames =
      <({String who, String name, int reveal, int? firstPos})>[];
  final changes = <String, int>{};
  late final known = {
    for (final r in before.history.values) ..._terms(r),
    for (final s in audit._input.prefix)
      for (final e in rowsOf(s, 'eras')) ..._terms(e),
  };

  Iterable<String> _terms(Json r) sync* {
    for (final key in ['value', 'description', 'label', 'summary']) {
      if (r[key] case String text) yield* wordPairs(text);
    }
    for (final hook in r['hooks'] ?? []) {
      yield* wordPairs(hook);
    }
  }

  // The permitted source is the cited paragraph(s) plus the preceding
  // portion of that scene. An unrelated earlier scene grants no permission.
  Set<String> _allowed(Json row, int at) {
    final cites = audit._quotes(row).map(paragraphNumber).toSet();
    final allowed = {...cites};
    for (final s in scenes) {
      if (row['type'] == 'scenes' && s != row) continue;
      final start = paragraphNumber(s['start_paragraph_id']);
      final end = paragraphNumber(s['end_paragraph_id']);
      if (s != row && !cites.any((n) => start <= n && n <= end)) continue;
      for (final n in source.paragraphs.keys.map(paragraphNumber)) {
        if (start <= n && n <= min(at, end)) allowed.add(n);
      }
    }
    return {
      for (final n in allowed) ...wordPairs(source.paragraphs[paragraphId(n)]!),
    };
  }

  Iterable<({Json issue, List<String> anchors, int? from, int through})>
  risks() sync* {
    final links = rows.where((r) => SeriesRecord(r).confirmedLink).toList();
    final joined = IdentityGroups();
    for (final r in links) {
      joined.link(
        before.canonical(r['source_id']),
        before.canonical(r['target_id']),
      );
    }
    for (final row in [...rows, ...rowsOf(merged.section, 'eras')]) {
      final type = row['type'] ?? 'eras';
      final field = switch (type) {
        'names' ||
        'aliases' ||
        'disambiguators' ||
        'state_slots' ||
        'core_traits' => 'value',
        'scenes' => 'summary',
        'relationships' => 'description',
        'eras' => 'label',
        _ => null,
      };
      if (field == null || row[field] == null) continue;
      final text = row[field] as String;
      final at = _at(row);
      final subjects = referencedEntities(row).map(before.canonical).toSet();
      final visible = IdentityGroups();
      for (final link in links.where((r) => _at(r) <= at)) {
        visible.link(
          before.canonical(link['source_id']),
          before.canonical(link['target_id']),
        );
      }
      final owners = subjects.map(visible.canonical).toSet();
      final ownNames = <String>{
        for (final r in labels)
          if (owners.contains(
                visible.canonical(before.canonical(r['entity_id'])),
              ) &&
              (r['section_id'] != source.sectionId || _at(r) <= at) &&
              (names[r['value']] ?? 0) <= at)
            r['value'],
      };
      // The name itself can be old while the connection to this particular
      // person is new. A shared, already visible callsign is not a reveal.
      final lateNames = {
        for (final e in names.entries)
          if (e.value > at && text.contains(e.key)) e.key,
      };
      for (final r in labels) {
        final who = before.canonical(r['entity_id']);
        final name = r['value'] as String;
        if (name.runes.length < 2 ||
            ownNames.contains(name) ||
            !text.contains(name)) {
          continue;
        }
        if (!owners.contains(visible.canonical(who)) &&
            subjects.any(
              (id) => joined.canonical(id) == joined.canonical(who),
            )) {
          lateNames.add(name);
        }
      }
      for (final entry in singleNames) {
        if (entry.reveal <= at ||
            ownNames.contains(entry.name) ||
            !text.contains(entry.name)) {
          continue;
        }
        if ((entry.firstPos == null || entry.firstPos! > at) &&
            subjects.any(
              (id) => joined.canonical(id) == joined.canonical(entry.who),
            )) {
          lateNames.add(entry.name);
        }
      }
      final lateTerms = <String>{};
      if (const {
        'disambiguators',
        'scenes',
        'names',
        'aliases',
      }.contains(type)) {
        final allowed = _allowed(row, at);
        for (final pair in wordPairs(text)) {
          // Pairs straddling a grammatical particle (e.g. 的大) are
          // not independent content terms, even if seen only once.
          if (_particle.hasMatch(pair) ||
              allowed.contains(pair) ||
              known.contains(pair)) {
            continue;
          }
          final hits = occurrences[pair] ?? const <int>[];
          final later = hits.isNotEmpty && hits.last > at;
          // As in historical retrieval, suppress high-frequency pairs.
          if (later &&
                  (hits.length <= 2 ||
                      pow(hits.length, 3) <= source.paragraphs.length) ||
              subjects.any((id) => (draftTerms[id]?[pair] ?? 0) > at)) {
            lateTerms.add(pair);
          }
        }
      }
      // An era named after a person whose fate changes later is also
      // a label. Catch paraphrased outcomes without a genre vocabulary.
      final affected = type == 'eras'
          ? labels.any(
              (r) =>
                  (changes[before.canonical(r['entity_id'])] ?? 0) > at &&
                  r['value'].runes.length > 1 &&
                  text.contains(r['value']),
            )
          : type == 'disambiguators' &&
                subjects.any((id) => (changes[id] ?? 0) > at);
      final checkChange =
          affected &&
          !audit._quotes(row).any((p) => source.paragraphs[p]!.contains(text));
      if (!checkChange && lateNames.isEmpty && lateTerms.isEmpty) continue;
      // Don't repeat every adjacent pair of an already forbidden name.
      lateTerms.removeWhere(
        (term) => lateNames.any((name) => name.contains(term)),
      );
      final target = local[row['id'] ?? row['era_id']]!;
      final through = paragraphId(at);
      yield (
        issue: {
          'target': target,
          'table': type,
          'field': field,
          'value': text,
          'through': through,
          'roster': ownNames.toList(),
          'forbidden': {...lateNames, ...lateTerms}.toList(),
          if (checkChange) 'check_paraphrase': true,
          'visible_ids': [target],
        },
        anchors: [...audit._quotes(row), through],
        from: type == 'scenes'
            ? source.position(row['start_paragraph_id'])
            : null,
        through: type == 'scenes'
            ? min(at, source.position(row['end_paragraph_id']))
            : at,
      );
    }
  }
}
