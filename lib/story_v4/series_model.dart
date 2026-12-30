/// Checked, flat records in the V4 local timeline log.
typedef Json = Map<String, dynamic>;

// The era is a separate column. A cause may qualify a status, never
// introduce a fourth main value. Share the pattern with the JSON schema.
const vitalPattern =
    r'^(存活|死亡|未知)(?:（(?!\s*）)[^（）()\r\n]+）|\((?!\s*\))[^（）()\r\n]+\))?$';
final _vital = RegExp(vitalPattern);
String? vitalStatus(String value) => _vital.firstMatch(value)?[1];

// Only when reading a previously committed prefix. Fresh drafts must use
// the three canonical values even when continuing an older archive.
String? recordedVital(Json row) {
  if (row['slot'] != 'vital_status') return null;
  final value = row['value'] as String;
  return vitalStatus(value) ??
      switch (value.split(RegExp('[（(]')).first) {
        '安危未明' || '下落不明' => '未知',
        '阵亡' || '身亡' || '去世' || '牺牲' => '死亡',
        _ => null,
      };
}

const timelineVersion = '4.0';
const currentReviewVersion = 4;
const entityPrefixes = {'character': 'c', 'organization': 'g', 'location': 'l'};
const stateKeys = {
  'character': {
    'vital_status',
    'affiliation',
    'role_or_title',
    'location',
    'active_goal',
    'limiting_condition',
  },
  'organization': {
    'org_status',
    'parent_org',
    'base_location',
    'active_mission',
  },
  'location': {'place_status', 'parent_region'},
};

const entityFields = [
  'entity_id',
  'source_id',
  'target_id',
  'location_id',
  'attributed_to_id',
];
const entityLists = ['participant_ids', 'related_entity_ids'];

Iterable<String> referencedEntities(Json row) sync* {
  for (final k in entityFields) {
    if (row[k] case String ref) yield ref;
  }
  for (final k in entityLists) {
    if (row[k] case List ids) yield* ids.cast<String>();
  }
}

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

final _local = RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]*$');
final _stable = RegExp(r'^(?:[cglft]\d+|e\d{3,})$');
String localId(dynamic value) {
  final id = textOf(value, 'local ID');
  require(_local.hasMatch(id) && !_stable.hasMatch(id), 'Invalid local ID $id');
  return id;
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

extension type SeriesRecord(Json json) {
  String get id => json['id'];
  String get type => json['type'];
  String get subject => json['entity_id'];
  bool get current => json['temporal_context'] == 'current';
  bool get explicit => json['assertion'] == 'explicit';
  bool get confirmedLink => type == 'identity_links' && current && explicit;
  bool get ongoing => type == 'scenes' && json['carryover_status'] == 'ongoing';
}

extension type SeriesTransition(Json json) {
  String get target => json['target_record_id'];
  String? get replacement => json['replacement_record_id'];
}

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

  List<List<String>> toJson() {
    final result = <String, List<String>>{};
    for (final id in _parent.keys.toList()..sort()) {
      (result[canonical(id)] ??= []).add(id);
    }
    return result.values.toList();
  }
}
