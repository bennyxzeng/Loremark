import 'dart:convert';

import 'briefing_request.dart';
import 'chapter_memory.dart';
import 'series_files.dart';
import 'series_model.dart';
import 'series_snapshot.dart';
import 'story_matching.dart';

/// A baseline covers exactly the read prefix, including the original text
/// (even unquoted paragraphs), and the earlier accepted handoffs. Appending
/// a later volume must not invalidate an earlier handoff.
Json _boundary(
  Json archive,
  List<Json> sections,
  List<Json> earlier,
  String at,
) {
  final end = sections.lastIndexWhere(
    (s) => volumeOf(s['section_id']) == volumeOf(at),
  );
  require(
    end >= 0 && sections[end]['section_id'] == at,
    'Not a processed volume end: $at',
  );
  require(
    earlier.isEmpty ||
        compareSeriesSections(earlier.last['section_id'], at) < 0,
    'Handoffs must be appended in volume order',
  );
  final chapters = rowsOf(archive, 'chapters').take(end + 1).toList();
  require(
    chapters.length == end + 1 && chapters.last['section_id'] == at,
    'Source mismatch at $at',
  );
  final paragraphs = Map<String, String>.from(chapters.last['paragraphs']);
  final last = paragraphs.keys
      .map(paragraphNumber)
      .reduce((a, b) => a > b ? a : b);
  return {
    'visible_from': '$at:${paragraphId(last)}',
    'baseline_sha256': jsonHash({
      'chapters': chapters,
      'sections': sections.take(end + 1).toList(),
      'handoffs': earlier,
    }),
  };
}

/// The caller supplies the same paragraph-bounded snapshot used by cards.
/// The current volume is not eligible until the very last source paragraph,
/// even if the last fact was visible much earlier.
ChapterMemory memoryAt(
  Json view,
  List<Json> sections,
  List<Json> handoffs,
  String at,
  String? paragraph,
) {
  final handoff = handoffs.where((h) => h['section_id'] == at).singleOrNull;
  final complete =
      handoff != null &&
      (paragraph == null || handoff['visible_from'] == '$at:$paragraph');
  return ChapterMemory(
    StoryIndex(view),
    [
      for (final s in sections)
        if (compareSeriesSections(s['section_id'], at) <= 0)
          s['section_id'] as String,
    ],
    at,
    handoffs,
    rowsOf(view, 'transitions'),
    atVolumeEnd: complete,
  );
}

class HandoffPlan {
  HandoffPlan({
    required Json archive,
    required List<Json> sections,
    required String volume,
    required List<Json> earlier,
    List<String> backfill = const [],
  }) : _earlier = earlier,
       _sections = sections,
       request = briefingRequest(
         sections: sections,
         volume: volume,
         handoffs: earlier,
         backfill: backfill,
       ) {
    _boundaryData = _boundary(archive, sections, earlier, request.sectionId);
  }

  final List<Json> _sections, _earlier;
  final BriefingRequest request;
  late final Json _boundaryData;

  Json get manifest => {
    'schema_version': timelineVersion,
    'section_id': request.sectionId,
    ..._boundaryData,
    'coverage': request.coverage,
    'metrics': request.metrics,
  };

  /// Never mutate the timeline, the answer, or an earlier handoff.
  Json accept(Json answer) => _accept(answer, stamp: true);

  Json _accept(Json answer, {required bool stamp}) {
    final stats = request.validate(answer);
    final at = request.sectionId;
    final entry = <String, dynamic>{
      ...answer,
      if (stamp && answer.containsKey('key_experiences'))
        'key_experiences': [
          for (final mark in rowsOf(answer, 'key_experiences'))
            {...mark, 'tagged_at': _boundaryData['visible_from']},
        ],
      ..._boundaryData,
      'coverage': request.coverage,
      'backfill': request.input['delta']['backfill'] ?? [],
      'input_sha256': jsonHash(request.input),
      'stats': stats,
    };
    final view = seriesSnapshot(_sections, sectionId: at);
    Json projection(List<Json> handoffs) {
      final memory = memoryAt(view, _sections, handoffs, at, null);
      return {
        'effective': memory.effective,
        'stale': memory.stale,
        'experiences': memory.experiences,
      };
    }

    entry['projection_sha256'] = jsonHash({
      'snapshot': view,
      'before': projection(_earlier),
      'after': projection([..._earlier, entry]),
    });
    return entry;
  }

  Json commit(Json answer) {
    final entry = accept(answer);
    final file = <String, dynamic>{
      'schema_version': timelineVersion,
      'handoffs': [..._earlier, entry],
    };
    return {...file, 'sha256': jsonHash(file)};
  }
}

/// Normal reads check the complete file checksum and the last baseline,
/// which already binds all earlier versions. Replay independently rebuilds
/// each incremental input, revalidates each answer and compares projections.
List<Json> checkedHandoffs(
  Json file,
  Json archive,
  List<Json> sections, {
  bool replay = false,
}) {
  final content = {...file};
  final hash = content.remove('sha256');
  require(
    file['schema_version'] == timelineVersion && hash == jsonHash(content),
    'V4 memory checksum mismatch',
  );
  final entries = rowsOf(content, 'handoffs');
  require(entries.isNotEmpty, 'Empty memory archive');
  if (!replay) {
    final last = entries.last;
    final boundary = _boundary(
      archive,
      sections,
      entries.take(entries.length - 1).toList(),
      last['section_id'],
    );
    require(
      last['baseline_sha256'] == boundary['baseline_sha256'] &&
          last['visible_from'] == boundary['visible_from'],
      'Handoff baseline changed',
    );
    return entries;
  }
  final earlier = <Json>[];
  for (final entry in entries) {
    final at = textOf(entry['section_id'], 'section_id');
    final plan = HandoffPlan(
      archive: archive,
      sections: sections,
      volume: volumeOf(at),
      earlier: earlier,
      backfill: stringsOf(entry['backfill'], 'backfill'),
    );
    final answer = {...entry}
      ..removeWhere(
        (key, _) => const {
          'coverage',
          'backfill',
          'visible_from',
          'baseline_sha256',
          'input_sha256',
          'stats',
          'projection_sha256',
        }.contains(key),
      );
    // Older archives stored only the handoff-wide boundary. Reproduce
    // that encoding on replay without accepting model-written metadata.
    final marks = answer.containsKey('key_experiences')
        ? rowsOf(answer, 'key_experiences')
        : const <Json>[];
    final stamped = marks.any((r) => r.containsKey('tagged_at'));
    if (stamped) {
      answer['key_experiences'] = [
        for (final mark in marks) {...mark}..remove('tagged_at'),
      ];
    }
    final rebuilt = plan._accept(answer, stamp: stamped);
    require(
      jsonEncode(rebuilt) == jsonEncode(entry),
      'Handoff replay mismatch at $at',
    );
    earlier.add(rebuilt);
  }
  return earlier;
}
