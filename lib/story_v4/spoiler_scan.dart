part of 'chapter_audit.dart';

/// Two checks on free text that is visible early. A concrete name revealed
/// later is forbidden. A later death, disappearance or identity link asks the
/// reviewer to read the earlier tag, since only a reader can judge a paraphrase.
/// Ordinary words are never matched. A summary may reuse them freely.
///
/// Only the chapter and its committed prefix participate. In particular
/// neither names nor later changes come from a future chapter.
class _SpoilerScan {
  _SpoilerScan(this.audit, this.merged) {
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
      if (name.runes.length < 2) continue;
      final reveal = max(_at(label), firstPos ?? 0);
      names[name] = min(names[name] ?? reveal, reveal);
    }
    for (final row in rows) {
      final at = _at(row);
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
  final names = <String, int>{};
  final changes = <String, int>{};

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
      if (!checkChange && lateNames.isEmpty) continue;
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
          'forbidden': lateNames.toList(),
          if (checkChange) 'check_paraphrase': true,
          'visible_ids': [target],
        },
        // A summary covers its whole scene. Quotes near the end alone would
        // leave the reviewer no source for the first half.
        anchors: type == 'scenes'
            ? source.paragraphs.keys.toList()
            : [...audit._quotes(row), through],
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
