import 'dart:math';

import '../story_v3/story_matching.dart'
    show
        ChapterTerms,
        namePairs,
        normalizedName,
        normalizeIdentifiers,
        similarNames;
import '../story_v3/story_matching.dart' as v3 show weakCharacterName;
import 'series_model.dart';

part 'name_matching.dart';

/// Index only an already bounded V4 projection. Document frequencies, name
/// ambiguity and identity expansion must all be computed on the same prefix.
class StoryIndex {
  StoryIndex(Json snapshot) {
    require(
      !snapshot.containsKey('schema_version') ||
          snapshot['schema_version'] == timelineVersion,
      'Expected a V4 projection',
    );
    for (final e in rowsOf(snapshot, 'entities')) {
      kinds[e['id']] = e['kind'];
    }
    for (final group in snapshot['identity_groups'] as List) {
      final ids = Set<String>.from(group);
      for (final id in ids) {
        groups[id] = ids;
      }
    }
    if (snapshot.containsKey('distinct_pairs')) {
      for (final pair in rowsOf(snapshot, 'distinct_pairs')) {
        distinct.add(
          entityPair(
            canonical(pair['source_id']),
            canonical(pair['target_id']),
          ),
        );
      }
    }
    for (final row in rowsOf(snapshot, 'records')) {
      final r = SeriesRecord(row);
      records[r.id] = row;
      if (const {'names', 'aliases', 'disambiguators'}.contains(r.type)) {
        (labels[r.subject] ??= []).add(row);
        if (r.type == 'names') names[r.subject] = row['value'];
        final kind = kinds[r.subject]!;
        final key = _nameKey(row['value'], kind);
        final owner = canonical(r.subject);
        (owners[key] ??= {}).add(owner);
        if (kind != 'character' && r.type != 'disambiguators') {
          _shortNames.index(kind, key, owner);
        }
      }
    }
    for (final id in kinds.keys) {
      names[id] ??=
          labels[id]
              ?.where((r) => r['type'] == 'aliases')
              .map((r) => r['value'] as String)
              .firstOrNull ??
          id;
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

  final distinct = <(String, String)>{};
  final _shortNames = _ShortNames();
  final kinds = <String, String>{}, names = <String, String>{};
  final groups = <String, Set<String>>{}, owners = <String, Set<String>>{};
  final labels = <String, List<Json>>{};
  final records = <String, Json>{}, history = <String, Json>{};
  final scenes = <Json>[];

  String canonical(String id) => groups[id]?.first ?? id;
  Set<String> expand(Iterable<String> ids) => {
    for (final id in ids) ...groups[id] ?? {id},
  };

  /// Earliest still-active reveal joining a viewer, an owner and at
  /// least one actual participant. A direct reference needs no link.
  Json? identityBoundary(
    String viewer,
    String owner,
    Iterable<String> participants,
  ) {
    final joined = IdentityGroups();
    bool connected() {
      final id = joined.canonical(owner);
      return joined.canonical(viewer) == id &&
          participants.any((p) => joined.canonical(p) == id);
    }

    if (connected()) return null;
    for (final r in history.values) {
      if (!SeriesRecord(r).confirmedLink || !records.containsKey(r['id'])) {
        continue;
      }
      joined.link(r['source_id'], r['target_id']);
      if (connected()) return r;
    }
    throw FormatException('No visible identity path from $viewer via $owner');
  }

  /// A briefing mention is not evidence for choosing between namesakes.
  /// Only the new chapter itself can put all ambiguous candidates on screen.
  Set<String> mentionedNames(Iterable<String> texts) {
    if (texts.isEmpty) return {};
    final body = texts.map(normalizedName).join('\n');
    final codes = _codeText(texts);
    return {
      for (final entry in labels.entries)
        if (entry.value.any((row) {
          final kind = kinds[entry.key]!;
          final name = _nameKey(row['value'], kind);
          return row['type'] != 'disambiguators' &&
              name.isNotEmpty &&
              (kind != 'character' || !weakCharacterName(name)) &&
              owners[name]?.length == 1 &&
              (kind == 'character' ? body : codes).contains(name);
        }))
          entry.key,
    };
  }

  /// Shared by pre-draft retrieval and local follow-up searches. Return the
  /// ranked candidates before applying the caller's recency and size limits.
  StoryMatches search(
    Iterable<String> paragraphs, {
    Iterable<String> milestones = const [],
  }) {
    final terms = ChapterTerms(paragraphs);
    final query = _NameQuery(terms, paragraphs);
    final direct = <String>{}, hints = <String>{};
    final ambiguous = <String, Set<String>>{};
    final mentions = <String>{};
    for (final entry in labels.entries) {
      final id = entry.key;
      final kind = kinds[id]!;
      final person = kind == 'character';
      for (final row in entry.value) {
        final key = _nameKey(row['value'], kind);
        final tag = row['type'] == 'disambiguators';
        if (key.isEmpty || (tag && key.runes.length < 3)) continue;
        if (person && weakCharacterName(key)) {
          // Only a contextual clue, never an exact personal identity.
          if (key.runes.length == 1 && query.actor(key)) hints.add(id);
          continue;
        }
        if (!(person ? terms.text : query.codes).contains(key)) {
          if (!tag &&
              (person
                  ? terms.approximate(key)
                  : query.candidate(_shortNames, kind, key))) {
            hints.add(id);
          }
          continue;
        }
        if ((owners[key]?.length ?? 0) > 1) {
          (ambiguous[id] ??= {}).add(row['value']);
          hints.add(id);
        } else {
          direct.add(id);
          mentions.add(key);
        }
      }
    }

    final present = expand(direct);
    final matched = StoryMatches(present, hints.difference(present));
    for (final id in matched.hints) {
      if (ambiguous[id] case final names?) matched.ambiguous[id] = names;
    }
    final people = present
        .where((i) => kinds[i] == 'character')
        .map(canonical)
        .toSet();
    final corpus = _Terms(paragraphs, mentions);
    // Keep optional state milestones out of the scene ranking corpus.
    final states = _Terms(paragraphs, mentions);
    final candidates = [
      for (final id in milestones.toSet())
        if (history[id] case final row?
            when row['type'] == 'state_slots' &&
                present.contains(row['entity_id']))
          row,
    ];
    for (final row in candidates) {
      states.add(row, [row['value']]);
    }
    for (final row in candidates) {
      final pair = (row['related_entity_ids'] as List).any(
        (other) =>
            present.contains(other) &&
            canonical(other) != canonical(row['entity_id']),
      );
      final hit = states.score(row, pair: pair);
      if (hit != null) matched.states.add(hit);
    }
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
          row['category'] == 'hierarchy' ||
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
  final ambiguous = <String, Set<String>>{};
  final scenes = <StoryHit>[],
      relationships = <StoryHit>[],
      states = <StoryHit>[];
}

class StoryHit {
  StoryHit(this.row, this.score, this.sources, this.terms);
  final Json row;
  String get id => row['id'];
  final double score;
  final Set<String> sources, terms;
}

int _bestFirst(StoryHit a, StoryHit b) {
  final diff = b.score.compareTo(a.score);
  if (diff != 0) return diff;
  final date = compareSeriesSections(b.row['section_id'], a.row['section_id']);
  return date != 0 ? date : b.id.compareTo(a.id);
}

final _words = RegExp(r'[\p{L}\p{N}]+', unicode: true);

/// Pair within words only. Never join across punctuation or paragraphs.
Iterable<String> wordPairs(String text) sync* {
  for (final word in _words.allMatches(text.toLowerCase())) {
    yield* namePairs(word[0]!);
  }
}

// Small, language-level equivalences. They do not reference a work or ID.
final _variants = {RegExp('合照|合影|相片'): '照片'};
final _ages = RegExp(r'[一二三四五六七八九十百零两〇0-9]+岁');

/// Binary term frequency. A repeated mention in a long chapter earns no
/// extra votes. Exclude the names that seeded the search from the event text.
class _Terms {
  _Terms(Iterable<String> paragraphs, Set<String> names) {
    if (names.isNotEmpty) {
      final longest = names.toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      _mentions = RegExp(longest.map(RegExp.escape).join('|'));
    }
    query = {};
    // A title is not an identity match. It can still help distinguish
    // events when a rare word in the same scene appears nearby in the query.
    for (final p in paragraphs) {
      final pairs = _pairs([p]);
      query.addAll(pairs);
      for (final title in pairs.where(weakCharacterName)) {
        final i = p.indexOf(title);
        if (i < 0) continue;
        (_nearTitle[title] ??= {}).addAll(
          _pairs([
            p.substring(max(0, i - 12), i),
            p.substring(i + title.length, min(p.length, i + title.length + 12)),
          ]),
        );
      }
    }
    _queryText = paragraphs.join('\n').toLowerCase();
  }
  RegExp? _mentions;
  late final Set<String> query;
  final _nearTitle = <String, Set<String>>{};
  late final String _queryText;
  final _frequency = <String, int>{};
  final _matches = <String, Set<String>>{};

  Set<String> _pairs(Iterable<String> texts) {
    final pairs = <String>{};
    for (final text in texts) {
      var s = text.toLowerCase();
      for (final variant in _variants.entries) {
        s = s.replaceAll(variant.key, variant.value);
      }
      pairs.addAll(_ages.allMatches(s).map((m) => m[0]!));
      if (_mentions case final pattern?) s = s.replaceAll(pattern, ' ');
      pairs.addAll(wordPairs(s));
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
      // As the archive grows, increasingly frequent pairs stop being
      // event-specific. Keep hapaxes even in very small archives.
      if (df > 1 && (df == n || (df >= 3 && df * df * df > n))) continue;
      weights[term] = log((n + 2) / (df + .5));
    }
    final hook =
        row['hooks'] is List &&
        (row['hooks'] as List).cast<String>().any(
          (h) =>
              _queryText.contains(h.toLowerCase()) &&
              _pairs([h]).any(weights.containsKey),
        );
    // Bound scattered overlaps in a long chapter. A specific object with
    // several spellings can also act as a hook without a literal repetition.
    final specific = weights.keys.any(
      (t) => _variants.containsValue(t) || _ages.hasMatch(t),
    );
    final nearby = _nearTitle.entries.any(
      (entry) =>
          _matches[row['id']]!.contains(entry.key) &&
          weights.keys.any((t) => entry.value.contains(t)),
    );
    final ordered = weights.values.toList()..sort((a, b) => b.compareTo(a));
    final lexical = ordered.indexed.fold(
      0.0,
      (sum, item) => sum + item.$2 / sqrt(item.$1 + 1),
    );
    final bonus = log(n + 2);
    if (!pair && !hook && lexical < bonus / 2) return null;
    return StoryHit(
      row,
      lexical +
          (specific || nearby
              ? 2 * bonus
              : hook
              ? bonus
              : 0) +
          (pair ? bonus : 0),
      {
        if (specific) 'specific_term',
        if (nearby) 'near_title',
        if (weights.isNotEmpty) 'idf',
        if (hook) 'hook',
        if (pair) 'co_participants',
      },
      weights.keys.toSet(),
    );
  }
}
