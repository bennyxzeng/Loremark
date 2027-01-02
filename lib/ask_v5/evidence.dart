import 'dart:convert';
import 'dart:math';

import '../story_v5/passage.dart';
import '../story_v5/series_model.dart';
import 'snapshot.dart';

typedef Suggestions = List<String> Function(String query);
final _range = RegExp(
  r'^(v[1-9]\d*\.section-\d{3,})/(p\d{4,})(?:-(p\d{4,}))?$',
);

/// Per-question capabilities. All source access goes through the frozen prefix.
/// Even a valid locator from a previous exchange starts out uncitable.
class Evidence {
  Evidence(this.snapshot, {this.suggest}) : _seen = {...snapshot.page};
  final AskSnapshot snapshot;
  final Suggestions? suggest;
  final Map<String, String> _seen;
  final _queries = <String>{};
  final _trace = <Json>[];
  List<Json> get trace => List.unmodifiable(_trace);

  Iterable<String> _find(List<String> words, int? volume, List<String> notes) {
    final buckets = List.generate(words.length + 1, (_) => <String>[]);
    for (final row in snapshot.text.entries) {
      if (volume != null && !row.key.startsWith('v$volume.')) continue;
      final n = words.where(row.value.contains).length;
      if (n > 0) buckets[n].add(row.key);
    }
    final matches = buckets.reversed.expand((list) => list.reversed).toList();
    if (matches.length > 14) notes.add('仅显示前14条，可换更具体的词或限定卷次');
    if (matches.isEmpty && suggest != null) {
      final suggestions = suggest!(words.join(' '));
      if (suggestions.isNotEmpty) {
        notes.add('可见近音候选，仅供参考 ${suggestions.join('、')}');
      }
    }
    return matches.take(14);
  }

  Iterable<String> _read(List<String> ranges, List<String> notes) sync* {
    for (final spec in ranges) {
      final scene = spec.startsWith('scene:')
          ? snapshot.scene(spec.substring(6))
          : null;
      final match = _range.firstMatch(
        scene == null ? spec : '${scene.$1}-${scene.$2}',
      );
      if (match == null) {
        notes.add('该处无可提供原文');
        continue;
      }
      final lo = paragraphNumber(match[2]!);
      final hi = paragraphNumber(match[3] ?? match[2]!);
      require(hi >= lo, 'Range in reverse order');
      if (hi - lo >= 41) notes.add('单处上限41段');
      for (var i = 0; i <= min(hi - lo, 40); i++) {
        final key = '${match[1]}/${paragraphId(lo + i)}';
        if (!snapshot.text.containsKey(key)) {
          notes.add('该处无可提供原文');
          break;
        }
        yield key;
      }
    }
  }

  /// Bound the encoded paragraph map including locators. Do not issue
  /// citation rights until the entire action has been validated.
  Json query(Json action, {int limit = 10000}) {
    final notes = <String>[];
    final rows = <String, String>{};
    try {
      final find = action.containsKey('find_text');
      final key = find ? 'find_text' : 'read_ranges';
      require(
        action.keys.every((k) => k == key || (find && k == 'volume')),
        'Unknown field',
      );
      final terms = stringsOf(action[key], key);
      require(
        terms.isNotEmpty &&
            terms.length <= (find ? 8 : 4) &&
            terms.every((t) => t.length <= (find ? 24 : 80)),
        'Invalid terms',
      );
      final volume = action['volume'];
      require(
        !action.containsKey('volume') || (volume is int && volume > 0),
        'Invalid volume',
      );
      final canonical = jsonEncode([
        key,
        volume,
        find ? (terms.toList()..sort()) : terms,
      ]);
      if (!_queries.add(canonical)) {
        notes.add('重复查询，请用已有结果或改用其他线索');
      } else {
        final ids = (find ? _find(terms, volume, notes) : _read(terms, notes))
            .toSet();
        var remaining = min(10000, limit) - 2;
        var repeated = 0;
        for (final id in ids) {
          if (_seen.containsKey(id)) {
            repeated++;
            continue;
          }
          final line = snapshot.text[id]!;
          final size = bytes(jsonEncode({id: line})) - 1;
          if (size > remaining) {
            notes.add('已到本次取文字节上限，未列完');
            break;
          }
          remaining -= size;
          rows[id] = line;
        }
        if (repeated > 0) notes.add('$repeated 段已在上文，未重复列出');
        if (ids.isEmpty && notes.isEmpty) notes.add('未找到，试用现场原词');
      }
    } on FormatException {
      notes.add('参数无效，请核对字段、短词数或段号范围');
    }
    _seen.addAll(rows);
    _trace.add({
      'action': action,
      'delivered': rows.keys.toList(),
      'notes': notes,
    });
    return {'action': action, 'raw': rows, 'notes': notes};
  }

  Json verify(String answer) {
    final citations = <String, String>{};
    final removed = <String>[];
    final warnings = <String>[];
    final clean = answer.replaceAllMapped(_marker, (m) {
      final raw = m[0]!;
      final range = _range.firstMatch(raw.substring(1, raw.length - 1));
      if (range != null) {
        try {
          final lo = paragraphNumber(range[2]!);
          final hi = paragraphNumber(range[3] ?? range[2]!);
          if (hi >= lo && hi - lo < 41) {
            final keys = [
              for (var i = 0; i <= hi - lo; i++)
                '${range[1]}/${paragraphId(lo + i)}',
            ];
            if (keys.every(_seen.containsKey)) {
              for (final key in keys) {
                citations[key] = _seen[key]!;
              }
              return keys.map((key) => '[$key]').join();
            }
          }
        } on FormatException {
          // Invalid numbering is treated like an unknown source.
        }
      }
      removed.add(raw);
      return '';
    }).trim();
    final plain = stripMarkers(clean);
    require(plain.trim().isNotEmpty, 'Missing prose in answer');
    if (citations.isEmpty) warnings.add('no_citations');
    if (RegExp(r'E\d+|section-\d+|p\d{4,}').hasMatch(plain)) {
      warnings.add('internal_id');
    }
    if (RegExp('往后看|后面会|先保密|卖个关子|以后会解释|接着看就').hasMatch(plain)) {
      warnings.add('spoiler_hint');
    }
    return {
      'answer': clean,
      'citations': citations,
      'removed': removed,
      'warnings': warnings,
    };
  }
}

final _marker = RegExp(r'\[[^\[\]\n]*\]');
String stripMarkers(String value) => value.replaceAll(_marker, '');
