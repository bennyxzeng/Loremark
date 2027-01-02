import 'dart:convert';

import '../reader/epub_sections.dart';
import '../story_v5/ledger.dart';
import '../story_v5/memory.dart';
import '../story_v5/passage.dart';
import '../story_v5/series_model.dart';

int _volume(String section) =>
    int.parse(section.substring(1, section.indexOf('.')));

/// The caller grants whole prior volumes and a single complete paragraph
/// boundary in the current one. No operation can move this cursor.
class AskSnapshot {
  AskSnapshot._(
    this.sourceId,
    this.section,
    this.at,
    this.text,
    this._published,
    this.page,
    this._aligned,
  );

  final String sourceId, section, at;
  final Map<String, String> text, page;
  final List<Json> _published;
  final bool _aligned;
  String get cursor => '$section/$at';

  /// [sourceId] binds saved conversations to one work and edition, and
  /// never enters the model input. [unannotated] can extend the archive
  /// (or be the entire book) with ordered V5 chapter exports.
  factory AskSnapshot.at({
    required String sourceId,
    required List<Json> entries,
    required Set<int> volumes,
    required String section,
    required String at,
    List<Json> unannotated = const [],
    String? xhtml,
  }) {
    textOf(sourceId, 'sourceId');
    compareSeriesSections(section, section);
    paragraphNumber(at);
    require(
      volumes.contains(_volume(section)) && volumes.every((v) => v > 0),
      'Missing permission for current volume',
    );
    final all = [...entries];
    for (final chapter in unannotated) {
      final id = textOf(chapter['section_id'], 'section_id');
      if (compareSeriesSections(id, section) > 0) break;
      for (final p in Passage.split(chapter)) {
        all.add({
          'section': id,
          'first': p.first,
          'last': p.last,
          'paragraphs': p.source,
        });
      }
    }
    final cut = readingCut(all, section, at);
    final published = <Json>[];
    final raw = <String, String>{};
    var contiguous = true;
    var previousVolume = 0;
    String? previousSection;
    var next = 1;
    void add(String id, Map<String, String> paragraphs) {
      if (id != previousSection) {
        require(
          previousSection == null ||
              compareSeriesSections(previousSection!, id) < 0,
          'Out of order sections',
        );
        previousSection = id;
        next = 1;
      }
      final volume = _volume(id);
      if (!volumes.contains(volume) || volume > previousVolume + 1) {
        contiguous = false;
      }
      previousVolume = volume;
      for (final row in paragraphs.entries) {
        require(
          row.key == paragraphId(next++),
          'Non-consecutive paragraphs in $id',
        );
        if (volumes.contains(volume)) {
          raw['$id/${row.key}'] = textOf(row.value, row.key);
        }
      }
    }

    for (final (i, e) in cut.completed.indexed) {
      final ps = (e['paragraphs'] as Map).cast<String, String>();
      require(
        ps.keys.first == e['first'] && ps.keys.last == e['last'],
        'Invalid passage bounds',
      );
      add(e['section'], ps);
      if (i < entries.length && contiguous) published.add(e);
    }
    if (!cut.atEnd) add(section, cut.current.source);
    require(raw.keys.lastOrNull == '$section/$at', 'Missing reader position');
    final keys = raw.keys.where((k) => k.startsWith('$section/')).toList();
    final count = _alignedCount(xhtml, keys, raw);
    final selected = <String>[];
    var remaining = pageTextWindow;
    // Very short dialogue lines can cost more in locators than prose.
    // Preserve the cursor and expose dropped earlier lines through lookup.
    var encoded = 2;
    for (final key in keys.reversed) {
      if (count != null && selected.length >= count) break;
      final line = raw[key]!;
      if (count == null && selected.isNotEmpty && remaining < line.length) {
        break;
      }
      encoded += bytes(jsonEncode({key: line})) - 1;
      if (encoded > 15000 && selected.isNotEmpty) break;
      selected.add(key);
      remaining -= line.length + 1;
    }
    return AskSnapshot._(
      sourceId,
      section,
      at,
      Map.unmodifiable(raw),
      (jsonDecode(jsonEncode(published)) as List).cast<Json>(),
      Map.unmodifiable({for (final key in selected.reversed) key: raw[key]!}),
      count == selected.length,
    );
  }

  static int? _alignedCount(
    String? xhtml,
    List<String> keys,
    Map<String, String> raw,
  ) {
    if (xhtml == null) return null;
    final full = sectionPlainText(xhtml);
    final lines = pageLines(full);
    String trim(String value) => value.replaceAll(RegExp(r'\s+'), '');
    if (lines.length < keys.length) return null;
    for (final (i, key) in keys.indexed) {
      if (trim(lines[i].text) != trim(raw[key]!)) return null;
    }
    final end = lines[keys.length - 1].end;
    final piece = textBeforePageEnd(xhtml, (end + 0.25) / full.length);
    if (piece == null || piece.isEmpty) return null;
    final count = pageLines(piece).length;
    if (count > keys.length ||
        trim(piece) !=
            trim(
              keys.skip(keys.length - count).map((key) => raw[key]!).join(),
            )) {
      return null;
    }
    return count;
  }

  late final List<int> volumes = List.unmodifiable(
    text.keys.map(_volume).toSet(),
  );
  Iterable<String> get names sync* {
    for (final e in _published) {
      for (final r in rowsOf(e, 'names')) {
        yield r['name'] as String;
      }
    }
  }

  String? get _watermark {
    final last = _published.lastOrNull;
    return last == null ? null : "${last['section']}/${last['last']}";
  }

  Json get coverage {
    final watermark = _watermark;
    final before = text.keys.takeWhile((k) => k != page.keys.first);
    final gap = watermark == null
        ? before
        : before.skipWhile((k) => k != watermark).skip(1);
    return {
      'cursor': cursor,
      'volumes': volumes,
      'ledger_through': watermark,
      'page': _aligned ? 'exact' : 'paragraph_only',
      if (gap.isNotEmpty) 'unindexed_before_page': [gap.first, gap.last],
    };
  }

  /// A hole invalidates every later exchange, even if the reader moved
  /// backwards in that exchange. Never pass old source markers.
  List<Json> historyPrefix(List<Json> history) {
    final kept = <Json>[];
    for (final row in history) {
      final used = row['volumes'];
      if (row['source'] != sourceId ||
          !text.containsKey(row['cursor']) ||
          used is! List ||
          used.isEmpty ||
          !used.every(volumes.contains) ||
          row['question'] is! String ||
          row['answer'] is! String) {
        break;
      }
      kept.add({'question': row['question'], 'answer': row['answer']});
    }
    return kept;
  }

  Json recall(String query) {
    final memory = StoryMemory();
    for (final e in _published) {
      memory.remember(e);
    }
    final data = jsonDecode(
      memory.recall(Passage(section, {'p0001': query})).text,
    );
    return {
      for (final key in ['近场', '旧场', '历次变化（按相关性，非现状）'])
        key: [
          for (final row in data[key] as List)
            [
              row[0],
              row[1],
              row[2],
              if (row.length == 8) ...[row[5], row[6]],
              row.last,
            ],
        ],
    };
  }

  /// Resolve a scene only inside the already published set. An unfinished
  /// passage is indistinguishable from an unknown scene.
  (String, String)? scene(String anchor) {
    for (final e in _published) {
      final id = e['section'];
      if (!anchor.startsWith('$id/') || !text.containsKey(anchor)) continue;
      final n = paragraphNumber(anchor.split('/').last);
      for (final row in rowsOf(e, 'scenes')) {
        if (n >= paragraphNumber(row['start']) &&
            n <= paragraphNumber(row['end'])) {
          return ('$id/${row['start']}', row['end'] as String);
        }
      }
    }
    return null;
  }
}
