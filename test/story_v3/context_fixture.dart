import 'package:loremark/story_v3/compact_codec.dart';
import 'package:loremark/story_v3/series_model.dart';

const section = 'v3.section-002';
String pid(int i) => 'p${i.toString().padLeft(4, '0')}';
const quote = '「晨星」在此。';
final paragraphs = {
  for (var i = 1; i <= 9; i++) pid(i): i == 5 ? quote : '原文第$i段。',
};
V3Json compact([V3Json? overrides]) => {
  for (final key in v3DraftTables) key: [],
  ...?overrides,
};
V3Json draft(V3Json overrides) => decodeChapter(compact(overrides), section);
const tail = [
  'explicit',
  null,
  'current',
  [
    ['p0005', quote],
  ],
];

class Archive {
  final entities = <V3Json>[];
  final records = <V3Json>[];
  final transitions = <V3Json>[];
  final groups = <List<String>>[];
  String fact(String type, V3Json data, {String at = 'v1.section-001'}) {
    final id = 'f${(records.length + 1).toString().padLeft(6, '0')}';
    records.add({
      'id': id,
      'type': type,
      'section_id': at,
      'visible_from_paragraph_id': 'p0001',
      'temporal_context': 'current',
      'assertion': 'explicit',
      'attributed_to_id': null,
      ...data,
    });
    return id;
  }

  void entity(String id, String name, {String? alias, String? tag}) {
    entities.add({
      'id': id,
      'section_id': 'v1.section-001',
      'kind': switch (id[0]) {
        'g' => 'organization',
        'c' => 'character',
        _ => 'location',
      },
    });
    fact('names', {'entity_id': id, 'value': name});
    fact('disambiguators', {'entity_id': id, 'value': tag ?? '居住在$name附近'});
    if (alias != null) fact('aliases', {'entity_id': id, 'value': alias});
  }

  String scene(
    List<String> cast, {
    String at = 'v1.section-001',
    List<String> hooks = const [],
    String status = 'ongoing',
    String summary = '旧约定尚未实现。',
  }) => fact('scenes', {
    'participant_ids': cast,
    'scene_order': 1,
    'start_paragraph_id': 'p0001',
    'end_paragraph_id': 'p0003',
    'summary': summary,
    'hooks': hooks,
    'carryover_status': status,
    'location_id': null,
  }, at: at);
  String mystery(String text, List<String> ids) =>
      fact('mysteries', {'question': text, 'related_entity_ids': ids});
  String slot(
    String id,
    String slot,
    String value, {
    List<String> related = const [],
  }) => fact('state_slots', {
    'entity_id': id,
    'slot': slot,
    'value': value,
    'related_entity_ids': related,
  });
  V3Json get snapshot => {
    'entities': entities,
    'records': records,
    'history': records,
    'identity_groups': groups,
    'transitions': transitions,
  };
}
