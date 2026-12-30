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
    : _raw = paragraphs.join('\n'),
      text = paragraphs.map(normalizedName).join('\n') {
    for (final p in text.split('\n')) {
      for (final pair in namePairs(p)) {
        (occurrences[pair] ??= {}).add(p);
      }
    }
  }
  final String text, _raw;

  /// Independent mentions as speaker or actor, never substrings in prose.
  bool repeatedActor(String name) {
    if (name.runes.length != 1) return false;
    final actor = RegExp(
      r'(?:^|[^\p{L}\p{N}])' +
          RegExp.escape(name) +
          r'(?=说|答|问|道|笑|喊|叫|走|站|看|听|点头|摇头|转身|开口|[，。！？：、]|$)',
      unicode: true,
      multiLine: true,
    );
    return actor.allMatches(_raw).take(2).length == 2;
  }

  final occurrences = <String, Set<String>>{};
  late final _numbered = normalizeIdentifiers(text);
  bool exact(String term, {bool numbered = false}) {
    final key = normalizedName(term);
    if (key.isEmpty) return false;
    if (numbered && _hasNumber(key)) {
      return _numbered.contains(normalizeIdentifiers(key));
    }
    return text.contains(key);
  }

  bool approximate(String term, {bool numbered = false}) {
    final key = normalizedName(term);
    if (key.runes.length < 3) return false;
    final pairs = namePairs(key);
    final wanted = numbered ? _extractNumbers(key) : const <BigInt>[];
    final counts = <String, int>{};
    for (final pair in pairs) {
      for (final p in occurrences[pair] ?? const <String>{}) {
        if (wanted.isNotEmpty) {
          final numbers = _extractNumbers(p);
          if (numbers.isNotEmpty && !wanted.every(numbers.contains)) continue;
        }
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

final _numberToken = RegExp(
  r'[0-9０-９]+[〇零一二两兩三四五六七八九十百千万萬亿億]*'
  r'|[〇零一二两兩三四五六七八九十百千万萬亿億]+',
);

const _chineseDigits = <String, int>{
  '〇': 0,
  '零': 0,
  '一': 1,
  '二': 2,
  '两': 2,
  '兩': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};

const _chineseUnits = <String, int>{
  '十': 10,
  '百': 100,
  '千': 1000,
  '万': 10000,
  '萬': 10000,
  '亿': 100000000,
  '億': 100000000,
};

BigInt _parseNumberToken(String token) {
  final ascii = StringBuffer();
  var hasUnit = false;
  for (final code in token.runes) {
    if (code >= 0xFF10 && code <= 0xFF19) {
      ascii.writeCharCode(code - 0xFF10 + 0x30);
    } else {
      final ch = String.fromCharCode(code);
      if (_chineseUnits.containsKey(ch)) hasUnit = true;
      ascii.write(ch);
    }
  }
  final normalized = ascii.toString();
  if (!hasUnit) {
    final digits = StringBuffer();
    for (final code in normalized.runes) {
      if (code >= 0x30 && code <= 0x39) {
        digits.writeCharCode(code);
      } else {
        digits.write(_chineseDigits[String.fromCharCode(code)]!);
      }
    }
    return BigInt.parse(digits.toString());
  }
  var total = BigInt.zero;
  var section = BigInt.zero;
  var current = BigInt.zero;
  var hasCurrent = false;
  var sawZero = false;
  int? lastUnit;
  final chars = normalized.runes.map(String.fromCharCode).toList();
  for (var i = 0; i < chars.length; i++) {
    final ch = chars[i];
    final code = ch.codeUnitAt(0);
    if (code >= 0x30 && code <= 0x39) {
      var j = i;
      while (j < chars.length &&
          chars[j].codeUnitAt(0) >= 0x30 &&
          chars[j].codeUnitAt(0) <= 0x39) {
        j++;
      }
      final value = BigInt.parse(chars.sublist(i, j).join());
      current = hasCurrent
          ? current * BigInt.from(10).pow(j - i) + value
          : value;
      hasCurrent = true;
      i = j - 1;
    } else if (_chineseDigits[ch] case final digit?) {
      if (digit == 0) {
        if (hasCurrent) current *= BigInt.from(10);
        sawZero = true;
        hasCurrent = true;
      } else {
        current = hasCurrent
            ? current * BigInt.from(10) + BigInt.from(digit)
            : BigInt.from(digit);
        hasCurrent = true;
      }
    } else if (_chineseUnits[ch] case final unit?) {
      final factor = BigInt.from(unit);
      if (unit >= 10000) {
        if (unit == 100000000 &&
            total > BigInt.zero &&
            total < factor &&
            section == BigInt.zero &&
            !hasCurrent) {
          total *= factor;
        } else {
          section += current;
          final multiplier = section == BigInt.zero && !hasCurrent
              ? BigInt.one
              : section;
          total += multiplier * factor;
        }
        section = BigInt.zero;
      } else {
        section += (hasCurrent ? current : BigInt.one) * factor;
      }
      current = BigInt.zero;
      hasCurrent = false;
      sawZero = false;
      lastUnit = unit;
    }
  }
  if (hasCurrent &&
      !sawZero &&
      lastUnit != null &&
      lastUnit >= 100 &&
      current > BigInt.zero &&
      current < BigInt.from(10)) {
    current *= BigInt.from(lastUnit ~/ 10);
  }
  return total + section + current;
}

// A numeral inside a personal name (百合, 千夏, 一郎) is not a unit
// identifier. Restrict normalization to ordinals, labeled numbers and units.
final _numberedSuffix = RegExp(
  r'^(?:号|號|年|班|区|區|队|隊|师|師|军|軍|团|團|旅|营|连|排|大军|大軍|室|楼|路|舰|艦|st|nd|rd|th)',
);
final _numberedPrefix = RegExp(
  r'(?:第|编号|編號|squad|squadron|unit|sector|division|room|no)$',
);

bool _identifier(String text, Match m) =>
    _numberedPrefix.hasMatch(text.substring(max(0, m.start - 8), m.start)) ||
    _numberedSuffix.hasMatch(
      text.substring(m.end, min(text.length, m.end + 2)),
    );

bool _hasNumber(String text) =>
    _numberToken.allMatches(text).any((m) => _identifier(text, m));

final _latinCode = RegExp(r'[a-zA-Z]{2}$');

/// V4 additionally recognizes adjacent Latin codes and delimits numbers so
/// that 13 cannot match the beginning of 130. Preserve V3 matching by default.
String normalizeIdentifiers(String text, {bool codeBoundaries = false}) =>
    text.replaceAllMapped(_numberToken, (m) {
      final latin =
          codeBoundaries &&
          m.start >= 2 &&
          _latinCode.hasMatch(text.substring(m.start - 2, m.start));
      if (!latin && !_identifier(text, m)) return m[0]!;
      final number = _parseNumberToken(m[0]!);
      return codeBoundaries ? '#$number#' : number.toString();
    });

List<BigInt> _extractNumbers(String text) => [
  for (final match in _numberToken.allMatches(text))
    if (_identifier(text, match)) _parseNumberToken(match[0]!),
];

bool _distinctNumbers(String a, String b) {
  final left = _extractNumbers(a);
  if (left.isEmpty) return false;
  final right = _extractNumbers(b);
  if (left.length != right.length) return false;
  for (var i = 0; i < left.length; i++) {
    if (left[i] != right[i]) return true;
  }
  return false;
}

bool weakCharacterName(String value) {
  final name = normalizedName(value);
  return name.runes.length <= 1 ||
      const {
        '队长',
        '副队长',
        '班长',
        '长官',
        '上官',
        '老师',
        '校长',
        '医生',
        '先生',
        '小姐',
        '母亲',
        '父亲',
        '哥哥',
        '姐姐',
        '弟弟',
        '妹妹',
        '少年',
        '少女',
        '男人',
        '女人',
        'captain',
        'commander',
        'teacher',
        'doctor',
      }.contains(name);
}

/// Additional pairwise test for proposed names. Never merge on this score.
bool similarNames(String a, String b, {bool numbered = true}) {
  var x = normalizedName(a);
  var y = normalizedName(b);
  if (x.isEmpty || y.isEmpty) return false;
  if (x == y) return true;
  if (numbered) {
    if (_distinctNumbers(x, y)) return false;
    x = normalizeIdentifiers(x);
    y = normalizeIdentifiers(y);
    if (x == y) return true;
  }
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
