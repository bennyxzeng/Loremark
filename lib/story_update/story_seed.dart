import 'story_book.dart';
import 'story_merge.dart';

/// A volume-opening pass can select a subset of the active facts.
/// Selection affects only the prompt. The complete history stays in the seed.
typedef SelectStoryFacts = Set<String> Function(JsonMap previous);

/// A frozen prefix of the cumulative model. Revision numbers keep counting
/// across volumes, but the EPUB order and the snapshot chain are book-local.
class StorySeed {
  StorySeed.fromJson(this.data) {
    if (data['seed_version'] != 1 || volumes.isEmpty || length == 0) {
      throw const FormatException('Invalid story seed');
    }
    final books = <String>{};
    var end = 0;
    for (final (i, volume) in volumes.indexed) {
      final next = volume['through_revision'] as int;
      if (!books.add(volume['epub_sha256'] as String) ||
          next <= end ||
          next > length ||
          volume['key'] != 'v${i + 1}') {
        throw const FormatException('Invalid seed volume sequence');
      }
      for (; end < next; end++) {
        final section = sections[end];
        if (section['section_id'] !=
                '${volume['key']}.${section['source_section_id']}' ||
            section['section_order'] != end + 1 - length ||
            section['href'] != null) {
          throw const FormatException('Invalid seed section');
        }
      }
    }
    if (end != length) throw const FormatException('Incomplete seed');
  }

  final JsonMap data;
  List<JsonMap> get volumes => (data['volumes'] as List).cast<JsonMap>();
  List<JsonMap> get sections =>
      (data['processed_sections'] as List).cast<JsonMap>();
  int get length => sections.length;

  /// [previous] is a fully validated, joined model. Only qualify the sections
  /// entering the seed for the first time, including every evidence pointer.
  factory StorySeed.freeze({
    required JsonMap previous,
    required StorySeed? prefix,
    required String sourceHash,
    required String language,
    required List<String> missingSections,
    SelectStoryFacts? select,
  }) {
    final volumes = prefix?.volumes ?? const <JsonMap>[];
    final key = 'v${volumes.length + 1}';
    final sections = (previous['processed_sections'] as List).cast<JsonMap>();
    final boundary = prefix?.length ?? 0;
    JsonMap qualify(JsonMap item) {
      if ((item['introduced_revision'] as int) <= boundary) return item;
      return {
        ...item,
        'learned_in_section_id': '$key.${item['learned_in_section_id']}',
        'evidence': [
          for (final e in (item['evidence'] as List).cast<JsonMap>())
            {...e, 'section_id': '$key.${e['section_id']}'},
        ],
      };
    }

    final records = previous['records'] as JsonMap;
    final revision = previous['revision'] as JsonMap;
    final seed = StorySeed.fromJson({
      'seed_version': 1,
      'volumes': [
        ...volumes,
        {
          'key': key,
          ...previous['book'] as JsonMap,
          'language': language,
          'through_revision': revision['number'],
          'revision_id': revision['id'],
          'source_sha256': sourceHash,
          'missing_story_sections': missingSections,
          'coverage': previous['coverage'],
          'provenance': previous['provenance'],
        },
      ],
      'processed_sections': [
        for (final (i, s) in sections.indexed)
          {
            ...s,
            if (i >= boundary) ...{
              'section_id': '$key.${s['section_id']}',
              'source_section_id': s['section_id'],
              'source_order': s['section_order'],
              'source_href': s['href'],
              'href': null,
            },
            'section_order': i + 1 - sections.length,
          },
      ],
      'entities': previous['entities'],
      'records': {
        for (final name in storyCollections)
          name: (records[name] as List).cast<JsonMap>().map(qualify).toList(),
      },
      'transitions': (previous['transitions'] as List)
          .cast<JsonMap>()
          .map(qualify)
          .toList(),
    });
    return select == null ? seed : seed.withSelectedRecords(select(previous));
  }

  StorySeed withSelectedRecords(Set<String> selected, {String? selectionId}) =>
      StorySeed.fromJson({
        ...data,
        'selection_id': ?selectionId,
        'selected_record_ids': selected.toList()..sort(),
      });

  Set<String>? get selectedRecordIds =>
      (data['selected_record_ids'] as List?)?.cast<String>().toSet();

  void checkBook(String hash, String? language) {
    if (volumes.any((v) => v['epub_sha256'] == hash)) {
      throw const FormatException('This EPUB already occurs in the series.');
    }
    if (language == null || volumes.any((v) => v['language'] != language)) {
      throw const FormatException(
        'Series EPUBs need matching declared languages.',
      );
    }
  }

  /// On disk each revision holds only the local suffix and a hash of the
  /// shared seed. The current projection is always over the joined history.
  JsonMap join(JsonMap local) => _combine(local, joining: true);

  JsonMap split(JsonMap joined, String hash) => {
    ..._combine(joined, joining: false),
    'seed': {'sha256': hash},
  };

  JsonMap _combine(JsonMap model, {required bool joining}) {
    List<dynamic> combine(String name, {bool records = false}) {
      List<dynamic> items(JsonMap value) =>
          ((records ? value['records'] as JsonMap : value)[name] as List);
      final prefix = items(data);
      final source = items(model);
      final local = joining ? source : source.skip(prefix.length).toList();
      if (local.any(
            (s) => ((s as JsonMap)['introduced_revision'] as int) <= length,
          ) ||
          prefix.any(
            (s) => ((s as JsonMap)['introduced_revision'] as int) > length,
          )) {
        throw const FormatException('Item on wrong side of volume boundary');
      }
      return joining ? [...prefix, ...local] : local;
    }

    return {
      ...model,
      'schema_version': joining ? '2.0' : '2.1',
      for (final name in ['processed_sections', 'entities', 'transitions'])
        name: combine(name),
      'records': {
        for (final name in storyCollections) name: combine(name, records: true),
      },
    }..remove('seed');
  }

  /// Keep the current volume as-is. Filter older facts against today's
  /// projection, so a superseded fact never comes back in the next prompt.
  JsonMap forPrompt(JsonMap joined) {
    final current = joined['current'] as JsonMap;
    final active = (current['active_record_ids'] as List).toSet();
    final selected = selectedRecordIds;
    final records = joined['records'] as JsonMap;
    bool local(JsonMap item) => (item['introduced_revision'] as int) > length;
    final visible = <String>{};
    List<JsonMap> compact(String collection) {
      final items = <JsonMap>[];
      for (final r in (records[collection] as List).cast<JsonMap>()) {
        final id = r['id'] as String;
        if (local(r)) {
          items.add(r);
        } else if (active.contains(id) &&
            (selected == null || selected.contains(id))) {
          items.add({
            'id': id,
            'learned_in_section_id': r['learned_in_section_id'],
            'payload': r['payload'],
          });
        } else {
          continue;
        }
        visible.add(id);
      }
      return items;
    }

    final transitions = (joined['transitions'] as List)
        .cast<JsonMap>()
        .where(local)
        .toList();
    return {
      ...joined,
      'records': {for (final name in storyCollections) name: compact(name)},
      'transitions': transitions,
      'current': {
        ...current,
        'active_record_ids': active.where(visible.contains).toList(),
        'resolved_uncertainty_ids': [
          for (final t in transitions)
            if (t['action'] == 'resolve') t['target_record_id'],
        ],
      },
    };
  }
}
