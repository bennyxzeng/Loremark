part of 'story_matching.dart';

bool weakCharacterName(String name) =>
    v3.weakCharacterName(name) ||
    const {
      '少校',
      '中校',
      '上校',
      '大校',
      '少尉',
      '中尉',
      '上尉',
      '大尉',
      '少将',
      '中将',
      '上将',
      '司令',
      '司令官',
      '殿下',
      '陛下',
    }.contains(normalizedName(name));

String _codes(String text) => normalizeIdentifiers(text, codeBoundaries: true);
String _nameKey(String name, String kind) {
  final key = normalizedName(name);
  return kind == 'character' ? key : _codes(key);
}

final _digits = RegExp(r'[0-9０-９]+');
final _identifier = RegExp(r'#\d+#');
final _han = RegExp(r'^\p{Script=Han}{3,5}$', unicode: true);
final _ordinal = RegExp(r'^第(?:#\d+#)?');

/// Count distinct visible owners, not spellings. A proposed short name
/// must not count itself as a second *long* name ending in that suffix.
class _ShortNames {
  final _tails = <(String, String), Set<String>>{};
  Iterable<String> tails(String name) sync* {
    final chars = name.runes.toList();
    for (var start = chars.length - 2; start > 0; start--) {
      final tail = String.fromCharCodes(chars, start);
      if (tail.contains('#')) break;
      yield tail;
    }
  }

  void index(String kind, String name, String owner) {
    for (final tail in [name, ...tails(name)]) {
      (_tails[(kind, tail)] ??= {}).add(owner);
    }
  }

  bool unique(String kind, String tail, {String? except}) {
    final owners = _tails[(kind, tail)];
    return owners != null && owners.where((id) => id != except).length == 1;
  }

  Iterable<String> starts(String name) sync* {
    yield String.fromCharCode(name.runes.first);
    if (_ordinal.firstMatch(name) case final prefix?) {
      yield* name.substring(prefix.end).runes.take(2).map(String.fromCharCode);
    }
  }

  bool skipped(String short, String long) {
    if (!_han.hasMatch(short) ||
        long.endsWith(short) ||
        !starts(long).any(short.startsWith)) {
      return false;
    }
    var at = 0;
    for (final rune in short.runes) {
      final ch = String.fromCharCode(rune);
      final next = long.indexOf(ch, at);
      if (next < 0) return false;
      at = next + ch.length;
    }
    return true;
  }
}

extension NameCollisions on StoryIndex {
  bool collides(Json a, Json b) {
    final kind = kinds[a['entity_id']]!;
    final x = _nameKey(a['value'], kind), y = _nameKey(b['value'], kind);
    if (x.isEmpty || y.isEmpty) return false;
    if (kind == 'character') {
      // Shared Latin letters alone must not turn a personal name into
      // the numbered spelling of an otherwise unrelated name.
      if (_digits.hasMatch(x) != _digits.hasMatch(y)) return false;
      return !weakCharacterName(x) &&
          !weakCharacterName(y) &&
          similarNames(x, y, numbered: false);
    }
    if (x == y) return true;
    final (short, long) = x.length < y.length ? (x, y) : (y, x);
    if (short.contains('#') && long.contains('#')) {
      final left = _identifier.allMatches(short).map((m) => m[0]).join();
      final right = _identifier.allMatches(long).map((m) => m[0]).join();
      if (left != right) return false;
    }
    if (long.endsWith(short)) {
      final proposed = short == x ? a : b;
      return short.runes.length >= 2 &&
          _shortNames.unique(
            kind,
            short,
            except: canonical(proposed['entity_id']),
          );
    }
    return _shortNames.skipped(short, long) ||
        similarNames(short, long, numbered: false);
  }
}

// Normalize each token before joining it to avoid absorbing the first
// digit of the following clause into a trailing identifier.
String _codeText(Iterable<String> paragraphs) => paragraphs
    .map(
      (p) =>
          _words.allMatches(p.toLowerCase()).map((m) => _codes(m[0]!)).join(),
    )
    .join('\n');

class _NameQuery {
  _NameQuery(this.terms, this.paragraphs);
  final ChapterTerms terms;
  final Iterable<String> paragraphs;
  late final codes = _codeText(paragraphs);
  late final words = {
    for (final p in paragraphs)
      for (final m in _words.allMatches(p.toLowerCase())) _codes(m[0]!),
  };

  bool actor(String name) =>
      terms.repeatedActor(name) || terms.text.contains('的$name');

  bool candidate(_ShortNames index, String kind, String key) {
    final numbers = _identifier.allMatches(key).map((m) => m[0]!).toList();
    final full = key.runes.toList();
    final tails = index.tails(key).where((s) => index.unique(kind, s)).toList();
    final starts = index.starts(key).toSet();
    for (final word in words) {
      if (numbers.isNotEmpty &&
          word.contains('#') &&
          !numbers.every(word.contains)) {
        continue;
      }
      if (tails.any(word.contains)) return true;
      for (final start in starts) {
        for (final hit in start.allMatches(word)) {
          final chars = word
              .substring(hit.start, min(hit.start + 10, word.length))
              .runes
              .take(5)
              .toList();
          for (var n = 3; n <= chars.length; n++) {
            if (index.skipped(String.fromCharCodes(chars, 0, n), key)) {
              return true;
            }
          }
        }
      }
    }
    // Do not let an approximate overlap on just a common tail or a
    // different code undo the structural exclusions above.
    return numbers.isEmpty &&
        full.length >= 3 &&
        terms.text.contains(String.fromCharCodes(full, 0, 2)) &&
        terms.approximate(key);
  }
}
