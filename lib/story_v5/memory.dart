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
    if (!reserve(row)) return false;
    rows.add(row);
    return true;
  }

  bool reserve(Object row) {
    final size = bytes(jsonEncode(row)) + 1;
    if (size > remaining) return false;
    remaining -= size;
    return true;
  }
}

// A long stock phrase can be unique even when every character in it is
// common. Score distinct adjacent pairs by the rarity of *both* characters.
Set<(int, int)> _pairs(String text) {
  final result = <(int, int)>{};
  for (final word in text.toLowerCase().split(
    RegExp(r'[^\p{L}\p{N}]+', unicode: true),
  )) {
    final chars = word.runes.toList();
    for (var i = 1; i < chars.length; i++) {
      result.add((chars[i - 1], chars[i]));
    }
  }
  return result;
}

// Index half-overlapping runs from the original paragraph range. A quote
// may never appear in the summary. Only the matching scene is sent.
Iterable<String> _phrases(String text, {required int step}) sync* {
  final chars = normalizedName(text).runes.toList();
  for (var i = 0; i + 12 <= chars.length; i += step) {
    yield String.fromCharCodes(chars, i, i + 12);
  }
}

class Background {
  Background(this.text, this.visible);
  final String text;
  final Set<String> visible;
}

/// A bounded, offline view for consumers that need evidence at the cursor.
/// Never retrieve from the unfinished passage's generated annotations.
Json readingWindow(List<Json> entries, String section, String at) {
  final cut = readingCut(entries, section, at);
  final memory = StoryMemory();
  for (final (i, entry) in cut.completed.indexed) {
    // At the boundary its annotations are visible, but the current text is
    // still the query. Indexing it would make a unique old quote ambiguous
    // and replace the previous tail with paragraphs we already return.
    final current = cut.atEnd && i == cut.completed.length - 1;
    memory._remember(entry, indexSource: !current);
  }
  final background = memory.recall(cut.current);
  return {
    'section': section,
    'through': at,
    'passage_complete': cut.atEnd,
    'background': jsonDecode(background.text),
    'paragraphs': cut.current.source,
  };
}

/// The full index stays local. Only material from already accepted passages
/// enters it. A scene hit never recursively adds all facts for its cast.
class StoryMemory {
  final _view = ReadingView();
  final _termsByScene = <Set<(int, int)>>[];
  final _frequency = <int, int>{};
  final _sourceScene = <String, int>{};
  List<String> _tail = [];
  int _lastChangeStart = 0;

  void remember(Json entry) => _remember(entry, indexSource: true);

  void _remember(Json entry, {required bool indexSource}) {
    _lastChangeStart = _view.updates.length;
    _view.include(entry);
    final paragraphs = (entry['paragraphs'] as Map).cast<String, String>();
    for (final row in rowsOf(entry, 'scenes')) {
      final index = _termsByScene.length;
      if (indexSource) {
        final last = paragraphNumber(row['end']);
        final raw = StringBuffer();
        for (var i = paragraphNumber(row['start']); i <= last; i++) {
          raw.write(paragraphs[paragraphId(i)]!);
        }
        for (final phrase in _phrases(raw.toString(), step: 6)) {
          _sourceScene.update(
            phrase,
            (old) => old == index ? index : -1,
            ifAbsent: () => index,
          );
        }
      }
      final text = (row['summary'] as String).toLowerCase();
      final terms = _pairs(text);
      _termsByScene.add(terms);
      for (final term in text.runes.toSet()) {
        _frequency[term] = (_frequency[term] ?? 0) + 1;
      }
    }
    if (indexSource) {
      _tail = paragraphs.values.toList().reversed.take(8).toList();
    }
  }

  int? _quotedScene(String raw, int boundary) {
    final hits = <int, int>{};
    for (final phrase in _phrases(raw, step: 1).toSet()) {
      final i = _sourceScene[phrase];
      if (i != null && i >= 0 && i < boundary) hits[i] = (hits[i] ?? 0) + 1;
    }
    final ranked = [for (final h in hits.entries) (h.value.toDouble(), h.key)]
      ..sort(_bestFirst);
    return ranked.firstOrNull?.$2;
  }

  Background recall(Passage p) {
    final raw = p.source.values.join('\n');
    final body = p.source.values.map(normalizedName).join('\n');
    final query = _pairs(raw);
    final alias = <String, Set<String>>{},
        kind = <String, String>{},
        hits = <String, double>{};
    String key(String id) => _view.groups.canonical(id);
    final literal = <String>{};
    final owners = <String, Set<String>>{};
    for (final row in _view.names) {
      final id = key(row['ref']);
      kind[id] = row['kind'];
      final name = row['name'] as String;
      if (!(alias[id] ??= {}).add(name)) continue;
      final term = normalizedName(name);
      if (term.isEmpty || !body.contains(term)) continue;
      literal.add(name);
      if (term.runes.length > 1) {
        (owners[term] ??= {}).add(id);
      }
      final count = term.allMatches(body).take(6).length;
      hits[id] = max(
        hits[id] ?? 0.0,
        term.runes.length == 1
            ? count * 0.6
            : 4.0 + count + min(4, term.length),
      );
    }

    final scenes = _view.scenes;
    final recent = _Pool(2450), history = _Pool(2350), tail = _Pool(650);
    for (final line in _tail) {
      if (!tail.add(line)) break;
    }
    final focus = <String, double>{...hits};
    void promote(String ref, double score) {
      final id = key(ref);
      focus[id] = max(score, focus[id] ?? 0);
    }

    // A newly assigned unit or an absent relative can be central to the
    // next passage without being physically present or named in full again.
    for (final row in _view.updates.skip(_lastChangeStart)) {
      promote(row['who'], 3);
      if (row['other'] != null) promote(row['other'], 3);
    }
    void includeCast(Json row, double score) {
      for (final actor in (row['present'] as List).cast<String>()) {
        promote(actor, score);
      }
    }

    Iterable<String> cast(Json row) =>
        (row['present'] as List).cast<String>().map(key);
    List<Object> sceneLine(Json row) => [
      '${row['section']}/${row['start']}',
      row['mode'],
      row['period'],
      cast(row).toSet().toList(),
      row['summary'],
    ];
    var boundary = scenes.length;
    while (boundary > 0 && recent.rows.length < 6) {
      final row = scenes[boundary - 1];
      if (!recent.add(sceneLine(row))) break;
      includeCast(row, 5.0 - recent.rows.length * 0.5);
      boundary--;
    }
    // For an unambiguous name returning after just one encounter, that
    // scene may be the only way to find the other participants.
    final appearances = {
      for (final ids in owners.values)
        if (ids.length == 1) ids.single: 0,
    };
    for (final scene in scenes) {
      for (final id in cast(scene).toSet()) {
        if (appearances.containsKey(id)) appearances[id] = appearances[id]! + 1;
      }
    }
    // Keep relative weights stable when many unrelated scenes are added.
    // Smoothing limits the influence of one-off characters such as digits.
    double rarity(int char) => 1 / sqrt(_frequency[char]! + 3);
    final scored = <(double, int)>[];
    for (var i = 0; i < boundary; i++) {
      final terms = _termsByScene[i];
      double score = 0;
      for (final (left, right) in terms.where(query.contains)) {
        score += rarity(left) * rarity(right);
      }
      if (score == 0) continue;
      if (cast(scenes[i]).any((id) => appearances[id] == 1)) score *= 2;
      scored.add((score / sqrt(terms.length), i));
    }
    scored.sort(_bestFirst);
    // Reserve at most one of the existing slots for a repeated passage.
    final quoted = _quotedScene(raw, boundary);
    for (final i in [
      ?quoted,
      for (final (_, j) in scored)
        if (j != quoted) j,
    ]) {
      if (history.rows.length >= 6) break;
      if (history.add(sceneLine(scenes[i]))) includeCast(scenes[i], 2);
    }

    // Reserve a little of the existing background for exact matches that
    // would otherwise fall off a long list. Shared across the whole roster.
    final roster = _Pool(3000), overflow = _Pool(400);
    final extra = <(List<String>, Iterable<String>)>[];
    final visible = <String>{};
    // Recent introductions are useful for pronouns and anonymous returnees.
    final ids = alias.keys.toList().reversed.toList();
    final ranked = [for (final (i, id) in ids.indexed) (focus[id] ?? 0.0, -i)]
      ..sort(_bestFirst);
    for (final (rank, i) in ranked) {
      if (rank == 0 && visible.length >= 20) break;
      final id = ids[-i], labels = alias[id]!;
      // Give returning actors room before filling any spare space with
      // aliases. Losing a single short name can split a long-running card.
      final names = {...labels.where(literal.contains), labels.first};
      final selected = names.take(8).toList();
      if (roster.add([id, kind[id], selected])) {
        visible.add(id);
        for (final name in names.skip(8)) {
          if (overflow.reserve(name)) selected.add(name);
        }
        if (selected.length < 8) {
          extra.add((selected, labels.toList().reversed));
        }
      }
    }
    for (final (selected, rest) in extra) {
      for (final name in rest) {
        if (selected.length == 8) break;
        if (!selected.contains(name) && roster.reserve(name)) {
          selected.add(name);
        }
      }
    }

    // Only a label matched in this passage and shared by exactly two known
    // identities singles out a pair. Count owners before trimming the roster.
    final shared = <(String, String), List<String>>{};
    for (final MapEntry(key: term, value: ids) in owners.entries) {
      if (ids.length != 2 || !visible.containsAll(ids)) continue;
      (shared[entityPair(ids.first, ids.last)] ??= []).add(term);
    }

    final identities = <(double, int)>[];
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
      // Prefer only the newest identity record mentioning a matched label
      // per unordered pair. All other facts keep their ordinary scores.
      if (other != null && row['kind'] == '身份职责' && shared.isNotEmpty) {
        final pair = entityPair(who, other);
        final terms = shared[pair];
        if (terms != null && terms.any(normalizedName(row['text']).contains)) {
          identities.add((strength, i));
          shared.remove(pair);
          continue;
        }
      }
      final score =
          strength +
          (both ? 6 : 0) +
          (fresh ? 6 : 0) +
          4 / (updates.length - i);
      candidates.add((score, i));
    }
    List<Object?> factLine(int i) {
      final row = updates[i];
      final who = key(row['who']),
          other = row['other'] == null ? null : key(row['other']);
      return [
        '${row['section']}/${row['at']}',
        row['mode'],
        row['period'],
        visible.contains(who) ? who : null,
        visible.contains(other) ? other : null,
        row['kind'],
        row['basis'],
        row['text'],
      ];
    }

    const factLimit = 3950;
    final facts = _Pool(factLimit);
    identities.sort(_bestFirst);
    for (final (_, i) in identities) {
      facts.add(factLine(i));
    }
    // Charge identity rows to unused space first, so ordinary facts don't
    // lose room when other pools have space left. Neither may grow unbounded.
    final unused =
        recent.remaining +
        history.remaining +
        tail.remaining +
        roster.remaining +
        overflow.remaining;
    facts.remaining += min(unused, factLimit - facts.remaining);
    candidates.sort(_bestFirst);
    for (final (_, i) in candidates) {
      facts.add(factLine(i));
    }
    // A scene can promote a long-absent actor. Only reuse those IDs
    // that also fit in the final roster.
    for (final row in [...recent.rows, ...history.rows].cast<List<Object>>()) {
      (row[3] as List<String>).removeWhere((id) => !visible.contains(id));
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
