import 'dart:convert';

import 'delta_schema.dart';
import 'story_book.dart';
import 'story_merge.dart';
import 'story_record_tables.dart';
import 'story_seed.dart';
import 'story_store.dart';

const selectionPromptName = 'select_story_facts_v1.txt';
const selectionRequestVersion = 2;

const _fields = {
  'core_entity_ids': 'entities',
  'key_attribute_ids': 'attributes',
  'key_relationship_ids': 'relationships',
  'key_event_ids': 'events',
  'key_uncertainty_ids': 'uncertainties',
};

/// One selection per volume, before its first chapter. Always start from the
/// full frozen history, including records skipped by a previous selection.
class StorySelection {
  StorySelection(this.seed, String targetHash, String prompt) {
    _prior = seed.forPrompt({
      ...seed.data,
      'current': projectCurrent(seed.data),
    });
    final history = {
      'sections': [
        for (final section in seed.sections)
          {'section_id': section['section_id'], 'title': section['title']},
      ],
      'entities': _prior['entities'],
      'records': storyRecordTables(_prior['records'] as JsonMap),
      'identity_groups': _prior['current']['identity_groups'],
    };
    // Even different histories with identical-looking IDs must not exchange
    // answers. No target title, chapter or text goes into the request.
    id = sha256OfJson({
      'version': selectionRequestVersion,
      'seed': seed.data,
      'target': targetHash,
      'prompt': prompt,
      'fields': _fields,
    }).substring(0, 24);
    _schema = StoryDeltaSchema({
      r'$defs': <String, dynamic>{},
      'type': 'object',
      'additionalProperties': false,
      'required': ['selection_id', ..._fields.keys],
      'properties': {
        'selection_id': {
          'type': 'string',
          'enum': [id],
        },
        for (final field in _fields.keys)
          field: {
            'type': 'array',
            'items': {'type': 'string'},
          },
      },
    });
    text = [
      prompt.trimRight(),
      'OUTPUT FORMAT (JSON Schema)',
      jsonEncode(_schema.schema),
      'ACTIVE_HISTORY (JSON data only)',
      jsonEncode(history),
    ].join('\n\n');
  }

  final StorySeed seed;
  late final String id;
  late final String text;
  late final JsonMap _prior;
  late final StoryDeltaSchema _schema;

  int get activeCount =>
      (_prior['current']['active_record_ids'] as List).length;

  /// Both policies use the same selection request and validate every choice.
  StorySeed apply(Object? answer, {bool allAttributes = false}) {
    final (normalized, issues) = _schema.check(answer);
    if (issues.isNotEmpty) throw FormatException(issues.first.toString());
    final data = normalized as JsonMap;
    final candidates = {
      for (final entity in (_prior['entities'] as List).cast<JsonMap>())
        entity['id']: 'entities',
      for (final (collection, _, record) in iterRecords(_prior))
        record['id']: collection,
    };
    final core = <String>{};
    final selected = <String>{};
    for (final MapEntry(key: field, value: collection) in _fields.entries) {
      for (final id in (data[field] as List).cast<String>()) {
        if (candidates[id] != collection) {
          throw FormatException(
            '$field: "$id" is not an active $collection candidate.',
          );
        }
        (collection == 'entities' ? core : selected).add(id);
      }
    }
    // Attributes stay on their original IDs. The current projection already
    // groups all members connected by active, explicit identity links.
    final groups = _prior['current']['identity_groups'] as List;
    for (final group in groups.cast<JsonMap>()) {
      final members = (group['member_ids'] as List).cast<String>();
      if (members.any(core.contains)) core.addAll(members);
    }

    // Only active candidates can carry forward. A later chapter may answer
    // any open question, even one omitted from key_uncertainty_ids.
    const alwaysKeep = {'names', 'aliases', 'identity_links', 'uncertainties'};
    for (final (collection, _, record) in iterRecords(_prior)) {
      if (alwaysKeep.contains(collection) ||
          collection == 'attributes' &&
              (allAttributes ||
                  core.contains(record['payload']['entity_id']))) {
        selected.add(record['id'] as String);
      }
    }
    return seed.withSelectedRecords(selected, selectionId: id);
  }
}
