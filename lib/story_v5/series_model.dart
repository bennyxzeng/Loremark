typedef Json = Map<String, dynamic>;

List<Json> rowsOf(Json data, String key) {
  final rows = data[key];
  if (rows is! List || rows.any((r) => r is! Json)) {
    throw FormatException('Expected rows at $key');
  }
  return rows.cast<Json>();
}

void require(bool condition, String message) {
  if (!condition) throw FormatException(message);
}

String textOf(dynamic value, String key) {
  if (value is String && value.trim().isNotEmpty) return value;
  throw FormatException('Expected text at $key');
}

List<String> stringsOf(dynamic value, String key) {
  if (value is! List || value.toSet().length != value.length) {
    throw FormatException('Expected distinct strings at $key');
  }
  return [for (final item in value) textOf(item, key)];
}

final _section = RegExp(r'^v([1-9]\d*)\.section-(\d{3,})$');
final _paragraph = RegExp(r'^p(\d{4,})$');

int _index(String? digits, int width, String id) {
  final n = digits == null ? null : int.tryParse(digits);
  if (n == null || n < 1 || n.toString().padLeft(width, '0') != digits) {
    throw FormatException('Invalid reading position $id');
  }
  return n;
}

int paragraphNumber(String id) => _index(_paragraph.firstMatch(id)?[1], 4, id);
String paragraphId(int n) => 'p${n.toString().padLeft(4, '0')}';

int compareSeriesSections(String a, String b) {
  (int, int) parse(String id) {
    final match = _section.firstMatch(id);
    return (_index(match?[1], 1, id), _index(match?[2], 3, id));
  }

  final (v1, s1) = parse(a);
  final (v2, s2) = parse(b);
  return v1 == v2 ? s1.compareTo(s2) : v1.compareTo(v2);
}

final _punctuation = RegExp(r'[^\p{L}\p{N}]', unicode: true);
String normalizedName(String text) =>
    text.toLowerCase().replaceAll(_punctuation, '');

(String, String) entityPair(String a, String b) =>
    a.compareTo(b) <= 0 ? (a, b) : (b, a);

/// Rebuild from the links visible at the requested reading boundary.
class IdentityGroups {
  final _parent = <String, String>{};

  String canonical(String id) {
    final next = _parent[id];
    if (next == null || next == id) return id;
    return _parent[id] = canonical(next);
  }

  void link(String a, String b) {
    final x = canonical(a);
    final y = canonical(b);
    if (x != y) _parent[x] = _parent[y] = x.compareTo(y) < 0 ? x : y;
  }
}
