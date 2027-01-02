import 'dart:convert';
import 'dart:math';

typedef _Hit = ({String input, String term, int score, int offset});

/// Spellings to try, never entity links or evidence. Construct afresh using
/// only the published names and readable paragraphs of the same snapshot.
class VisibleLexicon {
  VisibleLexicon({
    required Iterable<String> names,
    required Iterable<String> paragraphs,
    required this._pinyin,
  }) {
    final aliases = <String>{};
    for (final name in names) {
      for (final word in _words.allMatches(name)) {
        final term = word[0]!;
        if (_add(term) && _han.hasMatch(term)) aliases.add(term);
      }
    }
    // Two forms of address may share the unadorned name. Do not infer
    // that they refer to the same person.
    final sorted = aliases.toList()..sort();
    for (var i = 1; i < sorted.length; i++) {
      final a = sorted[i - 1], b = sorted[i];
      var j = 0;
      while (j < a.length && j < b.length && a[j] == b[j]) {
        j++;
      }
      if (j >= 2 && a.length - j <= 2 && b.length - j <= 2) {
        _add(a.substring(0, j));
      }
    }
    final source = StringBuffer();
    final quoted = <String>{};
    for (final text in paragraphs) {
      source.writeln(text);
      for (final match in _quoted.allMatches(text)) {
        final term = match[1]!;
        // A single two-character quote is often just a piece of dialogue.
        if (term.length > 2 || !quoted.add(term)) _add(term);
      }
      // A transliterated name can appear mid-passage, before any name
      // record is published. Require an explicit word boundary on the left.
      for (final match in _foreign.allMatches(text)) {
        _add(match[1]!);
      }
    }
    _source = source.toString();
    _index();
  }

  late final String _source;
  final Map<String, dynamic> _pinyin;
  final _terms = <String>{};
  static final _han = RegExp(r'[\u3400-\u9fff]');
  static final _words = RegExp(r'[\u3400-\u9fff]+|[a-zA-Z]+');
  static final _quoted = RegExp(
    r'[「『《]([\u3400-\u9fff]{2,12}|[a-zA-Z]{5,24})[」』》]',
  );
  static final _foreign = RegExp(
    r'(?:^|[，。！？、：\s「『])([\u3400-\u9fff]{2,6})[·．・](?=[\u3400-\u9fff])',
  );

  bool _add(String term) {
    final chinese = _han.hasMatch(term);
    if (term.length < (chinese ? 2 : 5) || term.length > (chinese ? 12 : 24)) {
      return false;
    }
    return _terms.add(term);
  }

  // A non-phonetic substitution is allowed only inside a long word. Bucket
  // by first syllable so matching does not scan all names at every offset.
  Iterable<String> _starts(String ch) sync* {
    final sounds = _sounds(ch);
    if (sounds.isEmpty) {
      yield ch;
    } else {
      yield* sounds.map(_fold);
    }
  }

  final _bySound = <String, Set<String>>{};
  final _latin = <String, String>{};
  void _index() {
    for (final term in _terms) {
      if (_han.hasMatch(term)) {
        for (final key in _starts(term[0])) {
          (_bySound[key] ??= {}).add(term);
        }
      } else {
        _latin[term.toLowerCase()] = term;
      }
    }
  }

  /// Up to five tentative alternatives. Exact matches do not need hints.
  List<String> suggest(String question) {
    final hits = <_Hit>[];
    final covered = <int>{};
    final lower = question.toLowerCase();
    final seen = <String, bool>{};
    // Preserve actual spellings anywhere in the visible text, including
    // variants that the published name table did not record.
    bool inBook(String word) =>
        seen.putIfAbsent(word, () => _source.contains(word));

    for (final match in _words.allMatches(question)) {
      final run = match[0]!;
      if (!_han.hasMatch(run)) {
        final word = run.toLowerCase();
        if (_latin.containsKey(word)) continue;
        for (final MapEntry(key: name, value: term) in _latin.entries) {
          if (!lower.contains(name) && _nearLatin(word, name) && !inBook(run)) {
            hits.add((input: run, term: term, score: 1, offset: match.start));
          }
        }
        continue;
      }
      for (var i = 0; i + 1 < run.length; i++) {
        final candidates = {
          for (final key in _starts(run[i])) ...?_bySound[key],
        };
        final offset = match.start + i;
        for (final term in candidates) {
          if (i + term.length > run.length) continue;
          final typed = run.substring(i, i + term.length);
          if (term == typed) {
            for (var j = 0; j < term.length; j++) {
              covered.add(offset + j);
            }
            continue;
          }
          if (_terms.contains(typed) || question.contains(term)) continue;
          final score = _score(typed, term);
          if (score != null && !inBook(typed)) {
            hits.add((input: typed, term: term, score: score, offset: offset));
          }
        }
      }
    }
    return _rank(hits, covered);
  }

  static List<String> _rank(List<_Hit> hits, Set<int> covered) {
    hits.sort((a, b) {
      if (a.score != b.score) return a.score.compareTo(b.score);
      final size = b.term.length.compareTo(a.term.length);
      if (size != 0) return size;
      if (a.offset != b.offset) return a.offset.compareTo(b.offset);
      return a.term.compareTo(b.term);
    });
    final hints = <String>[];
    for (final hit in hits) {
      // Don't split a longer, better match into unrelated short fragments.
      if ((hit.input.length == 2 &&
              (covered.contains(hit.offset) ||
                  covered.contains(hit.offset + 1))) ||
          hints.any((s) => s.contains(hit.input) && s.contains(hit.term))) {
        continue;
      }
      final hint = '${hit.input} → ${hit.term}';
      if (utf8.encode(jsonEncode([...hints, hint])).length > 250) continue;
      hints.add(hint);
      if (hit.input.length > 2) {
        for (var i = 0; i < hit.input.length; i++) {
          covered.add(hit.offset + i);
        }
      }
      if (hints.length == 5) break;
    }
    return hints;
  }

  final _syllables = <String, List<String>>{};
  List<String> _sounds(String ch) => _syllables.putIfAbsent(
    ch,
    () => (_pinyin[ch] as List?)?.cast<String>() ?? const [],
  );
  final _fuzzy = <String, String>{};
  String _fold(String x) => _fuzzy.putIfAbsent(x, () => _foldSyllable(x));

  // No Cartesian products for polyphonic words. Prefer exact syllables,
  // then fuzzy syllables, then a single error in a longer, anchored term.
  int? _score(String input, String term) {
    var shared = 0, penalty = 0;
    for (var i = 0; i < input.length; i++) {
      if (input[i] == term[i]) {
        shared++;
        continue;
      }
      final a = _sounds(input[i]), b = _sounds(term[i]);
      if (a.isEmpty || b.isEmpty) return null;
      if (a.first == b.first) continue;
      if (a.any(b.contains)) {
        penalty++;
      } else if (term.length > 2 &&
          a.any((x) => b.any((y) => _fold(x) == _fold(y)))) {
        penalty += 2;
      } else if (input.length >= 5 && i > 0 && i < input.length - 1) {
        penalty += 4;
      } else {
        return null;
      }
      if (penalty > 5) return null;
    }
    if (penalty > 0 && shared == 0 || penalty >= 4 && shared < 2) return null;
    return penalty;
  }

  static String _foldSyllable(String sound) => sound
      .replaceFirstMapped(RegExp(r'^([zcs])h'), (m) => m[1]!)
      .replaceFirst(RegExp('^n'), 'l')
      .replaceFirst(RegExp('^f'), 'h')
      .replaceFirstMapped(RegExp(r'([aei]n)g$'), (m) => m[1]!);

  static bool _nearLatin(String a, String b) {
    final limit = b.length >= 9 ? 2 : 1;
    if ((a.length - b.length).abs() > limit) return false;
    var previous = List.generate(b.length + 1, (i) => i);
    for (var i = 0; i < a.length; i++) {
      final row = [i + 1];
      for (var j = 0; j < b.length; j++) {
        final shift = min(previous[j + 1], row[j]) + 1;
        final replace = previous[j] + (a[i] == b[j] ? 0 : 1);
        row.add(min(shift, replace));
      }
      previous = row;
    }
    return previous.last <= limit;
  }
}
