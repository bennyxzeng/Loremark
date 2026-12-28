/// V3 uses one flat JSON row per fact. Stable IDs never change, even when
/// readers learn that two previously separate identities are the same.
typedef V3Json = Map<String, dynamic>;

const v3RecordTables = [
  'names',
  'aliases',
  'disambiguators',
  'identity_links',
  'state_slots',
  'core_traits',
  'relationships',
  'scenes',
  'mysteries',
];
const v3DraftTables = ['new_entities', ...v3RecordTables, 'transitions'];
const v3BriefingKeys = [
  'macro_situation',
  'core_cast_anchors',
  'active_commitments',
  'open_mysteries_focus',
];

enum EntityKind {
  character('c'),
  organization('g'),
  location('l');

  const EntityKind(this.prefix);
  final String prefix;
}

enum SlotKey {
  vitalStatus('vital_status', EntityKind.character),
  affiliation('affiliation', EntityKind.character),
  roleOrTitle('role_or_title', EntityKind.character),
  location('location', EntityKind.character),
  activeGoal('active_goal', EntityKind.character),
  limitingCondition('limiting_condition', EntityKind.character),
  orgStatus('org_status', EntityKind.organization),
  parentOrg('parent_org', EntityKind.organization),
  baseLocation('base_location', EntityKind.organization),
  activeMission('active_mission', EntityKind.organization),
  placeStatus('place_status', EntityKind.location),
  parentRegion('parent_region', EntityKind.location);

  const SlotKey(this.key, this.owner);
  final String key;
  final EntityKind owner;
}

enum TemporalContext { current, past, future, hypothetical, unknown }

enum Assertion { explicit, inferred, reported }

enum TransitionAction {
  supersede('supersede'),
  retract('retract'),
  resolve('resolve'),
  updateClue('update_clue');

  const TransitionAction(this.key);
  final String key;
}

enum RelationshipCategory {
  kinship('kinship'),
  hierarchy('hierarchy'),
  bondOrStance('bond_or_stance'),
  beliefOrPact('belief_or_pact');

  const RelationshipCategory(this.key);
  final String key;
}

const v3EntityFields = [
  'entity_id',
  'source_id',
  'target_id',
  'location_id',
  'attributed_to_id',
];
const v3EntityLists = ['participant_ids', 'related_entity_ids'];

Iterable<String> referencedEntities(V3Json row) sync* {
  for (final key in v3EntityFields) {
    if (row[key] case String id) yield id;
  }
  for (final key in v3EntityLists) {
    if (row[key] case List ids) yield* ids.cast<String>();
  }
}

List<V3Json> v3Rows(V3Json data, String key) {
  final rows = data[key];
  if (rows is! List || rows.any((row) => row is! V3Json)) {
    throw FormatException('Expected an array of objects at $key');
  }
  return rows.cast<V3Json>();
}

final _sectionPattern = RegExp(r'^v([1-9]\d*)\.section-(\d{3,})$');
final _paragraphPattern = RegExp(r'^p(\d{4,})$');

int _positiveNumber(String? digits, int width, String id) {
  final number = digits == null ? null : int.tryParse(digits);
  if (number == null ||
      number < 1 ||
      number.toString().padLeft(width, '0') != digits) {
    throw FormatException('Invalid reading position: $id');
  }
  return number;
}

(int, int) _sectionIndex(String id) {
  final parts = _sectionPattern.firstMatch(id);
  return (_positiveNumber(parts?[1], 1, id), _positiveNumber(parts?[2], 3, id));
}

int compareSeriesSections(String a, String b) {
  final (va, sa) = _sectionIndex(a);
  final (vb, sb) = _sectionIndex(b);
  return va == vb ? sa.compareTo(sb) : va.compareTo(vb);
}

int paragraphNumber(String id) =>
    _positiveNumber(_paragraphPattern.firstMatch(id)?[1], 4, id);

/// Typed views over checked, flat rows. No nested payloads or second schema
/// are serialized into the chapter log.
extension type SeriesRecord(V3Json json) {
  String get id => json['id'];
  String get type => json['type'];
  String get sectionId => json['section_id'];
  String get subject => json['entity_id'];
  String get source => json['source_id'];
  String get target => json['target_id'];
  String? get speaker => json['attributed_to_id'];
  bool get current => json['temporal_context'] == 'current';
  bool get explicit => json['assertion'] == 'explicit';
  bool get confirmedLink => type == 'identity_links' && current && explicit;
  bool get ongoing => type == 'scenes' && json['carryover_status'] == 'ongoing';

  /// Events and mysteries can refer to other times. Descriptions of a
  /// hypothetical, remembered or predicted state never fill a current slot.
  bool get historicalOnly =>
      !current &&
      switch (type) {
        'state_slots' || 'core_traits' || 'relationships' => true,
        _ => false,
      };
}

extension type SeriesTransition(V3Json json) {
  String get target => json['target_record_id'];
  String? get replacement => json['replacement_record_id'];
  TransitionAction get action =>
      TransitionAction.values.firstWhere((a) => a.key == json['action']);
}

/// Reconstructed for each cutoff. ID equality in the log is never rewritten.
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
    if (x == y) return;
    _parent[x] = _parent[y] = x.compareTo(y) < 0 ? x : y;
  }

  List<List<String>> toJson() {
    final result = <String, List<String>>{};
    for (final id in _parent.keys.toList()..sort()) {
      (result[canonical(id)] ??= []).add(id);
    }
    return result.values.toList();
  }
}
