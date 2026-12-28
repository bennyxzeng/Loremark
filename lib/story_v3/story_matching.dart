import 'dart:math';

import 'series_model.dart';

final _punctuation = RegExp(r'[^\p{L}\p{N}]', unicode: true);
String normalizedName(String text) =>
    text.toLowerCase().replaceAll(_punctuation, '');

Set<String> namePairs(String text) {
  final letters = text.runes.toList();
  return {
    for (var i = 1; i < letters.length; i++)
      String.fromCharCodes([letters[i - 1], letters[i]]),
  };
}

/// Match within one paragraph, without counting unrelated occurrences in
/// different parts of the book toward the same fuzzy hit.
class ChapterTerms {
  ChapterTerms(Iterable<String> paragraphs)
    : text = paragraphs.map(normalizedName).join('\n') {
    for (final p in text.split('\n')) {
      for (final pair in namePairs(p)) {
        (occurrences[pair] ??= {}).add(p);
      }
    }
  }
  final String text;
  final occurrences = <String, Set<String>>{};
  bool exact(String term) {
    final key = normalizedName(term);
    return key.isNotEmpty && text.contains(key);
  }

  bool approximate(String term) {
    final key = normalizedName(term);
    if (key.runes.length < 3) return false;
    final pairs = namePairs(key);
    final counts = <String, int>{};
    for (final pair in pairs) {
      for (final p in occurrences[pair] ?? const <String>{}) {
        final hits = counts[p] = (counts[p] ?? 0) + 1;
        if (hits * 2 >= pairs.length && (hits >= 2 || key.runes.length == 3)) {
          return true;
        }
        // Short names can lose two adjoining bigrams to one substitution.
        if (key.runes.length <= 5 &&
            p.contains(key[0]) &&
            p.contains(key[key.length - 1])) {
          final start = String.fromCharCode(key.runes.first);
          final end = String.fromCharCode(key.runes.last);
          if (RegExp(
            '$start.{1,${key.runes.length}}$end',
            unicode: true,
          ).hasMatch(p)) {
            return true;
          }
        }
      }
    }
    return false;
  }
}

/// Additional pairwise test for proposed names. Never merge on this score.
bool similarNames(String a, String b) {
  final x = normalizedName(a);
  final y = normalizedName(b);
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y) return true;
  final left = x.runes.toList(), right = y.runes.toList();
  if (min(left.length, right.length) < 3) return false;
  final limit = max(left.length, right.length);
  if ((left.length - right.length).abs() > limit * .5) return false;
  final xp = namePairs(x), yp = namePairs(y);
  final common = xp.intersection(yp).length;
  if (common >= 2 && common * 2 >= min(xp.length, yp.length)) return true;
  var previous = List.generate(right.length + 1, (i) => i);
  for (final (i, rune) in left.indexed) {
    final next = [i + 1];
    for (final (j, other) in right.indexed) {
      next.add(
        min(
          min(next.last, previous[j + 1]) + 1,
          previous[j] + (rune == other ? 0 : 1),
        ),
      );
    }
    previous = next;
  }
  return previous.last * 3 <= limit;
}

/// Index only the provided snapshot. Neither retrieval nor audit can see
/// inactive aliases or inferred identity links as confirmed identities.
class StoryIndex {
  StoryIndex(V3Json snapshot) {
    for (final entity in v3Rows(snapshot, 'entities')) {
      entities[entity['id']] = entity;
    }
    for (final fact in v3Rows(snapshot, 'records')) {
      records[fact['id']] = fact;
      if (const {'names', 'aliases', 'disambiguators'}.contains(fact['type'])) {
        (labels[fact['entity_id']] ??= []).add(fact);
      }
    }
    for (final ids in snapshot['identity_groups'] as List) {
      final group = Set<String>.from(ids);
      for (final id in group) {
        groups[id] = group;
      }
    }
  }
  final entities = <String, V3Json>{};
  final records = <String, V3Json>{};
  final labels = <String, List<V3Json>>{};
  final groups = <String, Set<String>>{};
  Set<String> expand(Iterable<String> ids) => {
    for (final id in ids) ...groups[id] ?? {id},
  };
  String representative(String id) => groups[id]?.first ?? id;

  List<dynamic> card(String id) => [
    id,
    entities[id]!['kind'],
    for (final row in labels[id] ?? const <V3Json>[])
      [
        switch (row['type']) {
          'names' => 'name',
          'aliases' => 'alias',
          _ => 'tag',
        },
        row['id'],
        row['value'],
        ...qualifiers(row),
      ],
  ];
}

List<dynamic> qualifiers(V3Json row) => [
  if (row['assertion'] != null && row['assertion'] != 'explicit')
    row['assertion'],
  if (row['attributed_to_id'] != null) row['attributed_to_id'],
  if (row['temporal_context'] != null && row['temporal_context'] != 'current')
    row['temporal_context'],
];
