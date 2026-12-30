import 'dart:convert';
import 'dart:math';

import '../story_v3/story_matching.dart' show normalizedName;
import '../story_v4/series_model.dart';
import 'ledger.dart';
import 'passage.dart';

/// Exact serialized sizes, including delimiters. All pools are optional;
/// in particular even a protagonist's relationships compete for space.
class _Pool {
  _Pool(this.remaining);
  int remaining;
  final rows = <Object>[];
  bool add(Object row) {
    final size = bytes(jsonEncode(row)) + 1;
    if (size > remaining) return false;
    rows.add(row);
    remaining -= size;
    return true;
  }
}

Set<String> _terms(String text) {
  final out = <String>{};
  for (final word in text.split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))) {
    final chars = word.toLowerCase().runes.toList();
    for (var i = 0; i < chars.length - 1; i++) {
      for (final n in [2, 4]) {
        if (i + n <= chars.length) {
          out.add(String.fromCharCodes(chars, i, i + n));
        }
      }
    }
  }
  return out;
}

class Background {
  Background(this.text, this.visible);
  final String text;
  final Set<String> visible;
}

/// The full index stays local. Only material from already accepted passages
/// enters it. A scene hit never recursively adds all facts for its cast.
class StoryMemory {
  final _view = ReadingView();
  final _termsByScene = <Set<String>>[];
  final _frequency = <String, int>{};
  List<String> _tail = [];

  void remember(Json entry) {
    _view.include(entry);
    for (final row in rowsOf(entry, 'scenes')) {
      final terms = _terms(row['summary']);
      _termsByScene.add(terms);
      for (final term in terms) {
        _frequency[term] = (_frequency[term] ?? 0) + 1;
      }
    }
    _tail = (entry['paragraphs'] as Map).values
        .cast<String>()
        .toList()
        .reversed
        .take(8)
        .toList();
  }

  Background recall(Passage p) {
    final raw = p.source.values.join('\n');
    final body = p.source.values.map(normalizedName).join('\n');
    final query = _terms(raw);
    final alias = <String, Set<String>>{},
        kind = <String, String>{},
        hits = <String, double>{};
    String key(String id) => _view.groups.canonical(id);
    final literal = <String>{};
    for (final row in _view.names) {
      final id = key(row['ref']);
      kind[id] = row['kind'];
      final name = row['name'] as String;
      if (!(alias[id] ??= {}).add(name)) continue;
      final term = normalizedName(name);
      if (term.isEmpty || !body.contains(term)) continue;
      literal.add(name);
      final count = term.allMatches(body).take(6).length;
      hits[id] = max(
        hits[id] ?? 0.0,
        term.runes.length == 1
            ? count * 0.6
            : 4.0 + count + min(4, term.length),
      );
    }

    final scenes = _view.scenes;
    final recent = _Pool(3400), history = _Pool(3200), tail = _Pool(900);
    for (final line in _tail) {
      if (!tail.add(line)) break;
    }
    final focus = <String, double>{...hits};
    void includeCast(Json row, double score) {
      for (final actor in (row['present'] as List).cast<String>().map(key)) {
        focus[actor] = max(score, focus[actor] ?? 0);
      }
    }

    List<Object> sceneLine(Json row) => [
      '${row['section']}/${row['start']}',
      row['mode'],
      row['period'],
      row['summary'],
    ];
    var boundary = scenes.length;
    while (boundary > 0 && recent.rows.length < 6) {
      final row = scenes[boundary - 1];
      if (!recent.add(sceneLine(row))) break;
      includeCast(row, 5.0 - recent.rows.length * 0.5);
      boundary--;
    }
    // Prefer rare phrases over repeated settings or generic action words.
    final scored = <(double, int)>[];
    for (var i = 0; i < boundary; i++) {
      final terms = _termsByScene[i];
      double score = 0;
      for (final t in terms.where(query.contains)) {
        final rarity = log((scenes.length + 1) / _frequency[t]!);
        score += rarity * (t.runes.length == 4 ? 4 : 1);
      }
      if (score > 0) scored.add((score / sqrt(terms.length), i));
    }
    scored.sort(_bestFirst);
    for (final (_, i) in scored) {
      if (history.rows.length >= 6) break;
      if (history.add(sceneLine(scenes[i]))) includeCast(scenes[i], 2);
    }

    final roster = _Pool(5100);
    final visible = <String>{};
    // Recent introductions are useful for pronouns and anonymous returnees.
    final ids = alias.keys.toList().reversed.toList();
    final ranked = [for (final (i, id) in ids.indexed) (focus[id] ?? 0.0, -i)]
      ..sort(_bestFirst);
    for (final (_, i) in ranked) {
      final id = ids[-i], labels = alias[id]!;
      final names = <String>{
        ...labels.where(literal.contains),
        labels.first,
        ...labels.toList().reversed,
      };
      if (roster.add([id, kind[id], names.take(8).toList()])) visible.add(id);
    }

    final facts = _Pool(6700);
    final candidates = <(double, int)>[];
    final seen = <(String, String?, String, String)>{};
    final updates = _view.updates;
    for (var i = updates.length - 1; i >= 0; i--) {
      final row = updates[i];
      final who = key(row['who']),
          other = row['other'] == null ? null : key(row['other']);
      if (!visible.contains(who) && !visible.contains(other)) continue;
      final strength = max(focus[who] ?? 0.0, focus[other] ?? 0.0);
      final both = hits.containsKey(who) && hits.containsKey(other);
      final fresh = seen.add((who, other, row['kind'], row['basis']));
      final score =
          strength +
          (both ? 6 : 0) +
          (fresh ? 6 : 0) +
          4 / (updates.length - i);
      candidates.add((score, i));
    }
    candidates.sort(_bestFirst);
    for (final (_, i) in candidates) {
      final row = updates[i];
      final who = key(row['who']),
          other = row['other'] == null ? null : key(row['other']);
      facts.add([
        '${row['section']}/${row['at']}',
        row['mode'],
        row['period'],
        visible.contains(who) ? who : null,
        visible.contains(other) ? other : null,
        row['kind'],
        row['basis'],
        row['text'],
      ]);
    }
    final text = jsonEncode({
      '名册': roster.rows,
      '近场': recent.rows.reversed.toList(),
      '旧场': history.rows,
      '历次变化（按相关性，非现状）': facts.rows,
      '上段末尾': tail.rows.reversed.toList(),
    });
    require(
      bytes(text) <= backgroundLimit,
      'Internal background budget exceeded',
    );
    return Background(text, visible);
  }

  static int _bestFirst((double, int) a, (double, int) b) {
    final score = b.$1.compareTo(a.$1);
    return score == 0 ? b.$2.compareTo(a.$2) : score;
  }
}
