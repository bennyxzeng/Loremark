import 'chapter_memory.dart';
import 'series_model.dart';
import 'series_validation.dart';
import 'story_matching.dart';

const _recordId = {'type': 'string', 'pattern': r'^f[0-9]{6,}$'};
const _entry = {
  'type': 'object',
  'additionalProperties': false,
  'required': ['text', 'supporting_record_ids'],
  'properties': {
    'text': {'type': 'string', 'minLength': 1},
    'supporting_record_ids': {
      'type': 'array',
      'items': _recordId,
      'uniqueItems': true,
      'minItems': 1,
    },
  },
};

Json briefingSchema(String sectionId) => {
  r'$schema': 'https://json-schema.org/draft/2020-12/schema',
  'type': 'object',
  'additionalProperties': false,
  'required': ['schema_version', 'section_id', ...briefingKeys],
  'properties': {
    'schema_version': {'const': timelineVersion},
    'section_id': {'const': sectionId},
    for (final key in briefingKeys) key: {'type': 'array', 'items': _entry},
    'key_experiences': {
      'type': 'array',
      'uniqueItems': true,
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['entity_id', 'record_id'],
        'properties': {
          'entity_id': {'type': 'string', 'pattern': r'^c[0-9]{3,}$'},
          'record_id': _recordId,
        },
      },
    },
  },
};

class BriefingScope {
  BriefingScope(this.index, [this.previous = const {}]);
  final Map<String, Map<String, Json>> previous;
  final StoryIndex index;
  final supports = <String>{}, entities = <String>{}, backfill = <String>{};

  /// Return observations separately from the validated answer. Never shorten
  /// prose, drop a bad pointer or request a replacement answer.
  Json validate(Json answer, String sectionId) {
    checkFields(answer, [
      'schema_version',
      'section_id',
      ...briefingKeys,
      'key_experiences',
    ]);
    require(
      answer['schema_version'] == timelineVersion &&
          answer['section_id'] == sectionId,
      'Expected a V4 handoff for $sectionId',
    );
    var runes = 0, entries = 0, maxSupports = 0;
    for (final key in briefingKeys) {
      for (final (i, item) in rowsOf(answer, key).indexed) {
        checkFields(item, ['text', 'supporting_record_ids']);
        final at = '$key/$i';
        final text = textOf(item['text'], '$at.text');
        final refs = stringsOf(
          item['supporting_record_ids'],
          '$at.supporting_record_ids',
        );
        require(refs.isNotEmpty, 'Missing evidence for $at');
        for (final ref in refs) {
          require(
            supports.contains(ref) &&
                index.records.containsKey(ref) &&
                index.records[ref]!['resolved_by'] == null,
            'Inactive or hidden support $ref at $at',
          );
        }
        _checkStatus(text, refs, at);
        entries++;
        runes += text.runes.length;
        if (refs.length > maxSupports) maxSupports = refs.length;
      }
    }
    require(runes <= 3000, 'Briefing exceeds 3000 runes ($runes)');
    final marks = <(String, String)>{};
    if (answer.containsKey('key_experiences')) {
      for (final mark in rowsOf(answer, 'key_experiences')) {
        checkFields(mark, ['entity_id', 'record_id']);
        final id = textOf(mark['entity_id'], 'entity_id');
        final ref = textOf(mark['record_id'], 'record_id');
        final row = index.records[ref];
        require(
          entities.contains(id) &&
              (supports.contains(ref) || backfill.contains(ref)) &&
              row != null &&
              row['resolved_by'] == null &&
              ownsExperience(index, id, row),
          'Invalid or hidden key experience $id/$ref',
        );
        require(
          previous[index.canonical(id)]?[ref] == null &&
              marks.add((index.canonical(id), ref)),
          'Duplicate key experience $id/$ref',
        );
      }
    }
    return {
      'runes': runes,
      'entries': entries,
      'max_supports': maxSupports,
      'marks': marks.length,
      'observations': [
        if (runes > 1800) 'over_1800_runes',
        if (entries > 30) 'over_30_entries',
        if (maxSupports > 3) 'over_3_supports',
      ],
    };
  }

  // A narrow check for explicit present-tense contradictions. Ambiguous
  // subjects and incomparable eras need semantic review.
  void _checkStatus(String text, List<String> refs, String at) {
    final cited = <String>{
      for (final id in refs)
        if (index.records[id]?['entity_id'] case String owner)
          if (index.kinds[owner] == 'character') index.canonical(owner),
    };
    for (final clause in text.split(RegExp('[。！？；，]'))) {
      final claim = _status(clause);
      if (claim == null || _qualified.hasMatch(clause)) continue;
      final named = <String>{
        for (final id in index.labels.keys)
          if (index.kinds[id] == 'character' &&
              index.labels[id]!.any(
                (r) =>
                    r['type'] != 'disambiguators' &&
                    clause.contains(r['value']),
              ))
            index.canonical(id),
      };
      // A shared callsign alone is ambiguous. A cited slot can identify
      // one of its owners, but can't override a different, explicit name.
      final owner = named.isEmpty
          ? cited.singleOrNull
          : named.singleOrNull ?? named.intersection(cited).singleOrNull;
      if (owner == null) continue;
      final statuses = index.records.values.where(
        (r) =>
            r['slot'] == 'vital_status' &&
            SeriesRecord(r).explicit &&
            index.canonical(r['entity_id']) == owner,
      );
      final state = statuses.singleOrNull;
      if (state == null) continue;
      final known = recordedVital(state);
      if (known != null && known != claim) {
        throw FormatException(
          "Conflicting vital_status at $at: $owner ${state['id']}",
        );
      }
    }
  }
}

final _qualified = RegExp(
  '曾经|当年|此前|过去|一度|原本|回忆|据说|传闻|是否|尚未|并未|未能|没有|不再|可能|如果|希望|以为|误以|否认|未确认|未证实|谣言',
);
final _missing = RegExp('安危未明|安危不明|下落不明|生死未卜|生死不明|失联|失踪');
final _dead = RegExp('(?:阵亡|死亡|牺牲|丧生|身亡|去世)(?!者|名单|人数|率|的|消息|风险|威胁)');
final _safe = RegExp('平安|存活|安然无恙|安全脱险|已脱险|获救|还活着');
String? _status(String text) {
  // A reason in parentheses can itself mention a different status.
  final stated = RegExp(r'(存活|死亡|未知)(?=[（(]|$)').firstMatch(text);
  if (stated != null) return stated[1];
  if (_missing.hasMatch(text)) return '未知';
  if (_dead.hasMatch(text)) return '死亡';
  if (_safe.hasMatch(text)) return '存活';
  return null;
}
