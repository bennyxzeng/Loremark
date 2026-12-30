import '../story_v4/answer_schema.dart';
import '../story_v4/series_model.dart';
import 'passage.dart';

/// A single append-only ledger. Neither a later viewpoint nor a flashback
/// edits a prior statement. Caller supplies only IDs actually in the prompt.
class Ledger {
  Ledger({List<Json> prefix = const []}) {
    for (final entry in prefix) {
      for (final name in rowsOf(entry, 'names')) {
        _kinds[name['ref']] = name['kind'];
      }
      entries.add(entry);
    }
  }

  final entries = <Json>[];
  final _kinds = <String, String>{};

  Json append(Passage p, Json answer, Set<String> visible) {
    if (entries.isNotEmpty) {
      final previous = entries.last;
      final order = compareSeriesSections(previous['section'], p.section);
      require(
        order <= 0 &&
            (order < 0 ||
                paragraphNumber(previous['last']) + 1 ==
                    paragraphNumber(p.first)),
        'Non-consecutive passage ${p.id}',
      );
    }
    if (entries.isEmpty || entries.last['section'] != p.section) {
      require(p.first == 'p0001', 'Missing opening of ${p.section}');
    }
    final tables = passageSchema['properties'] as Map<String, Json>;
    answerObject(answer, tables.keys, p.id);
    List<Json> rows(String table) {
      final fields = (tables[table]!['items']['required'] as List)
          .cast<String>();
      final result = [
        for (final r in rowsOf(answer, table))
          {...answerObject(r, fields, table)},
      ];
      // The background uses section/pNNNN. Accept the same spelling only
      // for this section. Range and literal checks below still apply.
      final field = table == 'scenes' ? 'end' : 'at';
      final prefix = '${p.section}/';
      for (final row in result) {
        final value = row[field];
        if (value is String && value.startsWith(prefix)) {
          row[field] = value.substring(prefix.length);
        }
      }
      return result;
    }

    final names = rows('names'),
        links = rows('links'),
        scenes = rows('scenes'),
        updates = rows('changes');
    final local = <String, String>{};
    final added = <String, String>{};
    final firstSeen = <String, int>{};
    int position(dynamic at) {
      require(p.source.containsKey(at), 'Unknown paragraph $at in ${p.id}');
      return paragraphNumber(at);
    }

    void anchor(Json row, String key) {
      final at = row['at'];
      position(at);
      final literal = textOf(row[key], key);
      require(
        p.source[at]!.contains(literal),
        '$key is not literal at $at: $literal',
      );
    }

    String ref(dynamic value) {
      final id = textOf(value, 'reference');
      if (visible.contains(id) && _kinds.containsKey(id)) return id;
      if (local[id] case final key?) return key;
      throw FormatException('Unknown or unlisted reference $id');
    }

    void check(Json row, String field, List<String> choices) {
      require(choices.contains(row[field]), 'Invalid $field: ${row[field]}');
    }

    // Models often group changes by actor. The last record used by recall
    // must be the last one read. Preserve the writer's order within a paragraph.
    for (final table in [names, links, updates]) {
      final index = {for (final (i, row) in table.indexed) row: i};
      table.sort((a, b) {
        final order = position(a['at']).compareTo(position(b['at']));
        return order != 0 ? order : index[a]!.compareTo(index[b]!);
      });
    }
    for (final row in names) {
      anchor(row, 'name');
      check(row, 'kind', kinds);
      final key = textOf(row['ref'], 'ref');
      if (RegExp(r'^n[1-9][0-9]*$').hasMatch(key) && !local.containsKey(key)) {
        final id = 'E${_kinds.length + added.length + 1}';
        local[key] = id;
        added[id] = row['kind'];
        firstSeen[id] = position(row['at']);
      }
      final id = ref(key);
      require(
        (_kinds[id] ?? added[id]) == row['kind'],
        'Conflicting kinds for $key',
      );
      row['ref'] = id;
    }
    for (final row in links) {
      anchor(row, 'quote');
      final a = ref(row['a']), b = ref(row['b']);
      final at = position(row['at']);
      require(
        a != b && (_kinds[a] ?? added[a]) == (_kinds[b] ?? added[b]),
        'Incompatible identity link $a and $b',
      );
      require(
        (firstSeen[a] ?? 0) <= at && (firstSeen[b] ?? 0) <= at,
        'Identity link before introduction at ${row['at']}',
      );
      row['a'] = a;
      row['b'] = b;
    }

    var next = position(p.first);
    for (final row in scenes) {
      final end = position(row['end']);
      require(end >= next, 'Scene ends out of order at ${row['end']}');
      row['start'] = paragraphId(next);
      next = end + 1;
      check(row, 'mode', modes);
      textOf(row['period'], 'period');
      textOf(row['summary'], 'summary');
      row['present'] = stringsOf(row['present'], 'present').map(ref).toList();
    }
    require(next == position(p.last) + 1, 'Last scene must end at ${p.last}');
    for (final row in updates) {
      anchor(row, 'quote');
      check(row, 'kind', changes);
      check(row, 'basis', bases);
      textOf(row['text'], 'text');
      row['who'] = ref(row['who']);
      if (row['other'] != null) row['other'] = ref(row['other']);
      final scene = scenes.firstWhere(
        (s) => position(s['end']) >= position(row['at']),
      );
      row['period'] = scene['period'];
      row['mode'] = scene['mode'];
    }
    // Publish only after every reference, range and source anchor passes.
    final entry = <String, dynamic>{
      'section': p.section,
      'first': p.first,
      'last': p.last,
      'paragraphs': p.source,
      'names': names,
      'links': links,
      'scenes': scenes,
      'changes': updates,
    };
    entries.add(entry);
    _kinds.addAll(added);
    return entry;
  }
}

/// An added name on an existing ID asserts an identity even with no link.
/// Until the writer's entire passage is read, show only the first literal
/// label of each new ID and explicit, anchored links. Even the kind of
/// entity named by a label may be revealed only in the last paragraph.
class ReadingView {
  final names = <Json>[],
      links = <Json>[],
      scenes = <Json>[],
      updates = <Json>[];
  final groups = IdentityGroups();

  void include(Json entry, {int? through}) {
    final section = entry['section'] as String;
    final partial = through != null && paragraphNumber(entry['last']) > through;
    final known = partial
        ? {for (final row in names) row['ref'] as String}
        : null;
    for (final row in rowsOf(entry, 'names')) {
      if (through != null && paragraphNumber(row['at']) > through) continue;
      if (known != null && !known.add(row['ref'])) continue;
      final label = {'section': section, ...row};
      if (partial) label.remove('kind');
      names.add(label);
    }
    for (final row in rowsOf(entry, 'links')) {
      if (through != null && paragraphNumber(row['at']) > through) continue;
      links.add({'section': section, ...row});
      groups.link(row['a'], row['b']);
    }
    if (partial) return;
    for (final row in rowsOf(entry, 'scenes')) {
      scenes.add({'section': section, ...row});
    }
    for (final row in rowsOf(entry, 'changes')) {
      updates.add({'section': section, ...row});
    }
  }

  static ReadingView at(List<Json> entries, String section, String paragraph) {
    final limit = paragraphNumber(paragraph);
    final view = ReadingView();
    for (final entry in entries) {
      final order = compareSeriesSections(entry['section'], section);
      if (order > 0) break;
      if (order < 0) {
        view.include(entry);
      } else {
        view.include(entry, through: limit);
        if ((entry['paragraphs'] as Map).containsKey(paragraph)) return view;
      }
    }
    throw FormatException('Unprocessed reading position $section/$paragraph');
  }

  Json snapshot({String? entity}) {
    bool matches(String? id) =>
        entity == null ||
        (id != null && groups.canonical(id) == groups.canonical(entity));
    return {
      'names': [
        for (final row in names)
          if (matches(row['ref'])) row,
      ],
      'links': [
        for (final row in links)
          if (matches(row['a'])) row,
      ],
      'scenes': [
        for (final row in scenes)
          if (entity == null ||
              (row['present'] as List).cast<String>().any(matches))
            row,
      ],
      'changes': [
        for (final row in updates)
          if (matches(row['who']) || matches(row['other'])) row,
      ],
    };
  }
}

/// Separate complete, reusable records from the source at a reading cursor.
/// Even literal annotations of an unfinished passage are excluded here.
({List<Json> completed, Passage current, bool atEnd}) readingCut(
  List<Json> entries,
  String section,
  String at,
) {
  final limit = paragraphNumber(at);
  final completed = <Json>[];
  for (final entry in entries) {
    final order = compareSeriesSections(entry['section'], section);
    if (order > 0) break;
    if (order < 0 || paragraphNumber(entry['last']) < limit) {
      completed.add(entry);
      continue;
    }
    final source = (entry['paragraphs'] as Map).cast<String, String>();
    if (!source.containsKey(at)) break;
    final atEnd = entry['last'] == at;
    if (atEnd) completed.add(entry);
    return (
      completed: completed,
      current: Passage(section, {
        for (final row in source.entries)
          if (paragraphNumber(row.key) <= limit) row.key: row.value,
      }),
      atEnd: atEnd,
    );
  }
  throw FormatException('Unprocessed reading position $section/$at');
}

/// Open the scene containing any reader-visible source anchor, including
/// a name or link on a character card. Scene boundaries are annotations,
/// so only a finished passage can be expanded.
Json sceneSource(
  List<Json> entries,
  String section,
  String at,
  String locator,
) {
  final cut = readingCut(entries, section, at);
  final parts = locator.split('/');
  require(parts.length == 2, 'Expected a section/paragraph locator');
  final key = parts.last;
  for (final e in cut.completed) {
    if (e['section'] != parts.first) continue;
    final source = (e['paragraphs'] as Map).cast<String, String>();
    if (!source.containsKey(key)) continue;
    final index = paragraphNumber(key);
    for (final scene in rowsOf(e, 'scenes')) {
      final start = paragraphNumber(scene['start']);
      final end = paragraphNumber(scene['end']);
      if (index < start || index > end) continue;
      return {
        'section': parts.first,
        'paragraphs': {
          for (var i = start; i <= end; i++)
            paragraphId(i): source[paragraphId(i)]!,
        },
      };
    }
  }
  throw FormatException('No visible scene at $locator');
}

/// The retained paragraph IDs stay in the original section's coordinate
/// system, including in a partially read passage. No model annotations here.
Map<String, String> readSource(
  List<Json> entries,
  String section,
  String through,
) {
  final limit = paragraphNumber(through);
  final result = <String, String>{};
  for (final entry in entries) {
    if (entry['section'] != section) continue;
    final source = (entry['paragraphs'] as Map).cast<String, String>();
    for (final row in source.entries) {
      if (paragraphNumber(row.key) <= limit) result[row.key] = row.value;
    }
    if (result.containsKey(through)) return result;
  }
  throw FormatException('Unprocessed reading position $section/$through');
}
