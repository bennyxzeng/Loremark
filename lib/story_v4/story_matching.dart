import 'dart:math';

import '../story_v3/story_matching.dart'
    show ChapterTerms, namePairs, normalizedName, weakCharacterName;
import 'series_model.dart';

/// Index only an already bounded V4 projection. Document frequencies, name
/// ambiguity and identity expansion must all be computed on the same prefix.
class StoryIndex {
  StoryIndex(Json snapshot) {
    for (final e in rowsOf(snapshot, 'entities')) {
      kinds[e['id']] = e['kind'];
    }
    for (final group in snapshot['identity_groups'] as List) {
      final ids = Set<String>.from(group);
      for (final id in ids) {
        groups[id] = ids;
      }
    }
    for (final row in rowsOf(snapshot, 'records')) {
      final r = SeriesRecord(row);
      records[r.id] = row;
      if (const {'names', 'aliases', 'disambiguators'}.contains(r.type)) {
        (labels[r.subject] ??= []).add(row);
        if (r.type == 'names') names[r.subject] = row['value'];
        if (r.type != 'disambiguators') {
          final key = normalizedName(row['value']);
          (owners[key] ??= {}).add(canonical(r.subject));
        }
      }
    }
    for (final row in rowsOf(snapshot, 'history')) {
      final r = SeriesRecord(row);
      history[r.id] = row;
      // Use the effective status after a resolve. Never revive withdrawn or
      // replaced scenes. Flashbacks exist only in history, not active records.
      if (r.type == 'scenes' && (!r.current || records.containsKey(r.id))) {
        scenes.add(records[r.id] ?? row);
      }
    }
  }

  final kinds = <String, String>{}, names = <String, String>{};
  final groups = <String, Set<String>>{}, owners = <String, Set<String>>{};
  final labels = <String, List<Json>>{};
  final records = <String, Json>{}, history = <String, Json>{};
  final scenes = <Json>[];

  String canonical(String id) => groups[id]?.first ?? id;
  Set<String> expand(Iterable<String> ids) => {
    for (final id in ids) ...groups[id] ?? {id},
  };

  /// Shared by pre-draft retrieval and local follow-up searches. Return the
  /// ranked candidates before applying the caller's recency and size limits.
  StoryMatches search(Iterable<String> paragraphs) {
    final terms = ChapterTerms(paragraphs);
    final direct = <String>{}, hints = <String>{};
    final mentions = <String>{};
    for (final entry in labels.entries) {
      final id = entry.key;
      final person = kinds[id] == 'character';
      for (final row in entry.value) {
        final value = row['value'] as String;
        final key = normalizedName(value);
        if (key.isEmpty) continue;
        final tag = row['type'] == 'disambiguators';
        if (tag && key.runes.length < 3) continue;
        if (!terms.exact(key, numbered: !person)) {
          if (!tag && terms.approximate(key, numbered: !person)) hints.add(id);
          continue;
        }
        final weak = person && weakCharacterName(key);
        // A one-character personal name can stand alone as an actor. Never
        // promote an arbitrary substring of a longer word or a common title.
        final actor =
            key.runes.length == 1 &&
            (terms.repeatedActor(value) ||
                RegExp(
                  '(?:^|[^\\p{L}\\p{N}])${RegExp.escape(key)}(?=说|与|和|在|从|走|看|想|问|[，。！？：、]|\$)',
                  unicode: true,
                  multiLine: true,
                ).hasMatch(paragraphs.join('\n').toLowerCase()));
        if ((weak && !actor) || (owners[key]?.length ?? 0) > 1) {
          if (!weak || key.runes.length > 1 || actor) hints.add(id);
        } else {
          direct.add(id);
          mentions.add(key);
        }
      }
    }

    final present = expand(direct);
    final matched = StoryMatches(present, hints.difference(present));
    final people = present
        .where((i) => kinds[i] == 'character')
        .map(canonical)
        .toSet();
    final corpus = _Terms(paragraphs, mentions);
    for (final row in scenes) {
      corpus.add(row, [row['summary'], ...List<String>.from(row['hooks'])]);
    }
    for (final row in records.values) {
      if (row['type'] == 'relationships') {
        corpus.add(row, [row['label'], row['description']]);
      }
    }
    for (final row in scenes) {
      final count = (row['participant_ids'] as List)
          .cast<String>()
          .map(canonical)
          .toSet()
          .intersection(people)
          .length;
      final hit = corpus.score(row, pair: count >= 2);
      if (hit != null) matched.scenes.add(hit);
    }
    for (final row in records.values) {
      if (row['type'] != 'relationships' ||
          (present.contains(row['source_id']) ==
              present.contains(row['target_id']))) {
        continue;
      }
      final hit = corpus.score(row);
      if (hit != null) matched.relationships.add(hit);
    }
    matched.scenes.sort(_bestFirst);
    matched.relationships.sort(_bestFirst);
    return matched;
  }
}

class StoryMatches {
  StoryMatches(this.direct, this.hints);
  final Set<String> direct, hints;
  final scenes = <StoryHit>[], relationships = <StoryHit>[];
}

class StoryHit {
  StoryHit(this.row, this.score, this.sources);
  final Json row;
  String get id => row['id'];
  final double score;
  final Set<String> sources;
}

int _bestFirst(StoryHit a, StoryHit b) {
  final diff = b.score.compareTo(a.score);
  if (diff != 0) return diff;
  final date = compareSeriesSections(b.row['section_id'], a.row['section_id']);
  return date != 0 ? date : b.id.compareTo(a.id);
}

final _words = RegExp(r'[\p{L}\p{N}]+', unicode: true);
final _photos = RegExp('合照|合影|相片');

/// Binary term frequency. A repeated mention in a long chapter earns no
/// extra votes. Exclude the names that seeded the search from the event text.
class _Terms {
  _Terms(Iterable<String> paragraphs, Set<String> names) {
    if (names.isNotEmpty) {
      final longest = names.toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      _mentions = RegExp(longest.map(RegExp.escape).join('|'));
    }
    query = _pairs(paragraphs);
  }
  RegExp? _mentions;
  late final Set<String> query;
  final _frequency = <String, int>{};
  final _matches = <String, Set<String>>{};

  Set<String> _pairs(Iterable<String> texts) {
    final pairs = <String>{};
    for (final text in texts) {
      var s = text.toLowerCase().replaceAll(_photos, '照片');
      if (_mentions case final pattern?) s = s.replaceAll(pattern, ' ');
      for (final word in _words.allMatches(s)) {
        pairs.addAll(namePairs(word[0]!));
      }
    }
    return pairs;
  }

  void add(Json row, List<String> text) {
    final common = _pairs(text).intersection(query);
    _matches[row['id']] = common;
    for (final pair in common) {
      _frequency[pair] = (_frequency[pair] ?? 0) + 1;
    }
  }

  StoryHit? score(Json row, {bool pair = false}) {
    final n = _matches.length;
    final weights = <String, double>{};
    for (final term in _matches[row['id']]!) {
      final df = _frequency[term]!;
      if (df > 1 && df * 4 > n) continue;
      weights[term] = log((n + 2) / (df + .5));
    }
    final hook =
        row['hooks'] is List &&
        _pairs((row['hooks'] as List).cast<String>()).any(weights.containsKey);
    final lexical = weights.values.fold(0.0, (a, b) => a + b);
    final bonus = log(n + 2);
    if (!pair && !hook && lexical < bonus / 2) return null;
    return StoryHit(row, lexical + (hook ? bonus : 0) + (pair ? bonus : 0), {
      if (weights.isNotEmpty) 'idf',
      if (hook) 'hook',
      if (pair) 'co_participants',
    });
  }
}
