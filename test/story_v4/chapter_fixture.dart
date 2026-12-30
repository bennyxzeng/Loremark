import 'package:loremark/story_v4/answer_schema.dart';
import 'package:loremark/story_v4/compact_codec.dart';
import 'package:loremark/story_v4/series_merge.dart';
import 'package:loremark/story_v4/series_model.dart';

const calibrationDir = String.fromEnvironment(
  'V4_CALIBRATION_DIR',
  defaultValue: '.scratch/loremark-v3',
);

String p(int n) => 'p${n.toString().padLeft(4, '0')}';

class Chapter {
  Chapter(this.id, this.lines, {String? era}) {
    if (era != null) draft['era_id'] = era;
  }
  final String id;
  final List<String> lines;
  final draft = <String, dynamic>{'eras': <Json>[]};
  Map<String, String> get paragraphs => {
    for (final (i, line) in lines.indexed) p(i + 1): line,
  };

  Json add(String table, int at, Json row) {
    final fact = <String, dynamic>{
      'evidence': [
        [p(at), lines[at - 1]],
      ],
      ...row,
    };
    (draft[table] ??= <Json>[]).add(fact);
    return fact;
  }

  void era(String id, String? label, int at, {String? after, String? before}) =>
      add('eras', at, {
        'era_id': id,
        'label': ?label,
        if (after != null) 'after': [after],
        if (before != null) 'before': [before],
      });

  void person(
    String key,
    String name,
    int at, {
    String kind = "character",
    String? tag,
  }) {
    (draft['new_entities'] ??= <Json>[]).add({'local_id': key, 'kind': kind});
    for (final table in ['names', 'disambiguators']) {
      add(table, at, {
        'local_id': '$table$key',
        'entity_id': key,
        'value': table == 'names' ? name : tag ?? name,
      });
    }
  }

  Json slot(
    String who,
    String value,
    int at, {
    String key = 'role_or_title',
    String? era,
    String? time,
  }) => add('state_slots', at, {
    'local_id': 's${draft['state_slots']?.length ?? 0}',
    'entity_id': who,
    'slot': key,
    'value': value,
    'era_id': ?era,
    'temporal_context': ?time,
  });

  Json scene(
    String who,
    int start,
    int end, {
    String? era,
    String? time,
    bool open = false,
  }) {
    final order = (draft['scenes']?.length ?? 0) + 1;
    return add('scenes', start, {
      'local_id': 'scene$order',
      'scene_order': order,
      'start_paragraph_id': p(start),
      'end_paragraph_id': p(end),
      'participant_ids': [who],
      'location_id': null,
      'summary': lines[start - 1],
      'hooks': <String>[],
      'carryover_status': open ? 'ongoing' : 'closed',
      'era_id': ?era,
      'temporal_context': ?time,
    });
  }

  TimelineMerge commit(List<Json> log) {
    final result = mergeTimelineChapter(
      sections: log,
      sectionId: id,
      paragraphs: paragraphs,
      draft: draft,
    );
    log.add(result.section);
    return result;
  }
}

List<Json> cite(Iterable<dynamic> pairs) => [
  for (final [id, quote] in pairs) {'paragraph_id': id, 'quote': quote},
];

/// Spell a decision as the reviewer does. [payload] is a phrase, citations as
/// [paragraph, quote] pairs, or a phrase followed by its citations.
Json decision(String id, String action, [Object? payload]) {
  final (text, pairs) = switch (payload) {
    [String text, List pairs] => (text, pairs),
    List pairs => (null, pairs),
    _ => (payload as String?, const []),
  };
  return {'id': id, 'action': action, 'text': text, 'evidence': cite(pairs)};
}

Json reviewOf(Iterable<Json> questions, List Function(Json) choose) => {
  'decisions': [
    for (final q in questions)
      if (choose(q) case [String action, final payload])
        if (q['actions'].every(reviewActions.contains))
          decision(q['id'], action, payload)
        else
          throw StateError("Schema lacks an action of ${q['actions']}"),
  ],
};

/// The model's spelling of a hand-written draft, with every field present.
Json answerOf(Chapter c) => {
  'schema_version': timelineVersion,
  'section_id': c.id,
  'era_id': c.draft['era_id'],
  for (final table in chapterColumns.entries)
    table.key: [
      for (final row in c.draft[table.key] ?? [])
        {
          for (final key in table.value)
            key: key == 'evidence'
                ? cite(row[key])
                : row[key] ??
                      (switch (key) {
                        'after' || 'before' || 'related_entity_ids' => [],
                        'temporal_context' => 'current',
                        'assertion' => 'explicit',
                        _ => null,
                      }),
        },
    ],
};
