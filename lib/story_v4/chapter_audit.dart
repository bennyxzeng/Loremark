import 'dart:convert';
import 'dart:math';

import 'answer_schema.dart';
import 'chapter_request.dart';
import 'compact_codec.dart';
import 'context_retriever.dart';
import 'draft_quotes.dart';
import 'era_timeline.dart';
import 'series_files.dart';
import 'series_merge.dart';
import 'series_model.dart';
import 'series_snapshot.dart';
import 'series_validation.dart';
import 'story_matching.dart';

part 'chapter_checks.dart';
part 'chapter_review.dart';
part 'spoiler_scan.dart';
part 'vital_review.dart';

typedef CheckedChapter = ({Json chapter, TimelineMerge merged});

/// A is validated against exactly what was sent. An A+ proposal may only
/// confirm the precomputed edits in this plan. Never deserialize a plan.
ChapterAudit auditChapter(ChapterRequest request, Json answer) {
  final draft = decodeChapter(answer, request.sectionId);
  final audit = ChapterAudit._(request, draft);
  audit._prepare();
  return audit;
}

class ChapterAudit {
  ChapterAudit._(this._input, this._draft)
    : _before = StoryIndex(seriesSnapshot(_input.prefix)),
      _source = ChapterSource(_input.sectionId, _input.paragraphs);

  final ChapterRequest _input;
  final ChapterSource _source;
  final Json _draft;
  final StoryIndex _before;
  late final TimelineMerge _trial;
  late final _local = {for (final e in _trial.idMap.entries) e.value: e.key};
  late final _records = rowsOf(_trial.section, 'records');
  final _issues = <Json>[];
  final _search = <Json>[];
  final _gap = <String, dynamic>{};
  final _corrections = <Json>[];
  List<Json> get issues => List.unmodifiable(_issues);
  String _ref(String id) => _local[id] ?? id;

  Json get plan => {
    'schema_version': timelineVersion,
    'section_id': _source.sectionId,
    'path': issues.isEmpty ? 'A' : 'A+',
    'warnings': [
      ..._trial.warnings,
      if (_input.metrics['trimmed'].isNotEmpty) {'kind': 'background_trimmed'},
      if (_input.metrics['over_budget_bytes'] > 0)
        {'kind': 'background_over_budget'},
    ],
    'trimming': _trimming(),
    'quote_corrections': _corrections,
    'cold_search': _search,
    'gap': _gap,
    'suspect_large_gap':
        _gap['records'].length > 2 &&
        _gap['scenes'].length > 1 &&
        _gap['actors'].length > 1,
    'issues': issues,
    'review_bytes': byteCount(request),
    if (issues.isNotEmpty) 'review_window': reviewWindow,
  };

  Json _trimming() {
    final metrics = _input.metrics;
    final candidates = metrics['candidates'] as Json;
    final removed = {
      for (final e in candidates.entries)
        if (e.value['display'] == 'omitted' &&
            metrics['trimmed'].contains(e.value['reason']))
          e.key: e.value['reason'],
    };
    final selected = {
      for (final hit in _search)
        if (hit['reason'] == 'selected' && removed.containsKey(hit['record']))
          hit['record'],
    };
    return {
      'removed': removed,
      'recalled': selected.toList(),
      'removed_count': removed.length,
      'recalled_count': selected.length,
    };
  }

  late final reviewWindow = _input.window.check(
    'review',
    byteCount(_text),
    questions: issues.length,
    section: _input.metrics['section_bytes'],
    background: _input.metrics['selected_bytes'],
  );
  late final String _text = _packet();
  String get request {
    if (_issues.isNotEmpty) reviewWindow;
    return _text;
  }

  String _packet() {
    if (_issues.isEmpty) return '';
    final union = {for (final q in _issues) ...q['paragraph_ids'] as List};
    final cutoffs = _issues
        .where((q) => q['kind'] == 'premature_text')
        .map((q) => _source.position(q['through']));
    // Even the common era directory must not advertise a later label
    // or a later order edge to an early spoiler question.
    final directory = cutoffs.isEmpty
        ? _trial.snapshot
        : seriesSnapshot(
            [..._input.prefix, _trial.section],
            sectionId: _source.sectionId,
            paragraphId: paragraphId(cutoffs.reduce(min)),
          );
    final disputed = {
      for (final q in _issues)
        if (q['table'] == 'eras') q['target'],
    };
    final packet = {
      'section_id': _source.sectionId,
      'eras': [
        for (final r in rowsOf(directory, 'eras'))
          {
            'era_id': _ref(r['era_id']),
            if (!disputed.contains(_ref(r['era_id']))) 'label': r['label'],
            'after': (r['after'] as List).cast<String>().map(_ref).toList(),
          },
      ],
      'questions': _issues,
      'paragraphs': {
        for (final e in _source.paragraphs.entries)
          if (union.contains(e.key)) e.key: e.value,
      },
    };
    final text = '${storyPrompt("review")}\nREVIEW\n${jsonEncode(packet)}\n';
    return text;
  }

  void _ask(Json issue, Iterable<String> anchors, {int? from, int? through}) {
    final positions = anchors.map(_source.position).toSet();
    final allowed = [
      for (final id in _source.paragraphs.keys)
        if ((from == null || paragraphNumber(id) >= from) &&
            (through == null || paragraphNumber(id) <= through) &&
            positions.any((p) => (p - paragraphNumber(id)).abs() <= 2))
          id,
    ];
    require(
      allowed.isNotEmpty ||
          (issue['kind'] == 'vital_status_recheck' && positions.isEmpty),
      'Empty review scope',
    );
    _issues.add({
      'id': 'i${_issues.length + 1}',
      ...issue,
      'visible_ids': issue['visible_ids'] ?? <String>[],
      'paragraph_ids': allowed,
    });
  }

  Iterable<String> _quotes(Json row) =>
      rowsOf(row, 'evidence').map<String>((e) => e['paragraph_id']);

  // Use local IDs for all new rows. The private projection's provisional
  // stable IDs may change when a new fact is inserted before another.
  Json _view(Json row) => {
    for (final e in row.entries)
      if (e.key != 'evidence')
        e.key: switch (e.key) {
          'id' ||
          'era_id' ||
          'target_record_id' ||
          'replacement_record_id' ||
          'entity_id' ||
          'source_id' ||
          'target_id' ||
          'location_id' ||
          'attributed_to_id' when e.value is String => _ref(e.value),
          'participant_ids' || 'related_entity_ids' =>
            (e.value as List).cast<String>().map(_ref).toList(),
          _ => e.value,
        },
  };

  TimelineMerge _merge(
    Json draft,
    Set<String> keep,
    Set<String> visible,
    List<Json> links, {
    Set<String> droppedTags = const {},
    List<Json> distinctPairs = const [],
  }) => mergeTimelineChapter(
    sections: _input.prefix,
    sectionId: _source.sectionId,
    paragraphs: _source.paragraphs,
    draft: draft,
    visibleIds: visible,
    keepOpen: keep,
    sceneLinks: links,
    distinctPairs: distinctPairs,
    reviewVersion: currentReviewVersion,
    droppedTags: droppedTags,
  );

  /// Quarantine only the exact disputed edge/change. Re-run the full
  /// validator after each removal, so a cycle can't mask a bad later row.
  void _prepare() {
    _corrections.addAll(restoreDraftQuotes(_draft, _input.paragraphs));
    final open = <Json>[];
    while (true) {
      try {
        _trial = _merge(
          _draft,
          {for (final q in open) q['key']},
          _input.context.visibleIds,
          [],
        );
        break;
      } on TimelineReview catch (e) {
        final first = e.issues.first;
        switch (first['kind']) {
          case 'era_cycle':
            _quarantineEdge(first);
          case 'era_conflict':
            final rows = rowsOf(_draft, 'transitions');
            final change = rows.singleWhere(
              (r) => r['local_id'] == first['change_id'],
            );
            rows.remove(change);
            _ask({
              'kind': 'era_conflict',
              'change': change,
              'target_era_id': first['target_era_id'],
              'visible_ids': [first['target'], first['change_id']],
              'actions': ['drop_change'],
            }, _quotes(first));
          case 'related_open':
            if (open.isNotEmpty) rethrow;
            open.addAll(e.issues);
          default:
            rethrow;
        }
      }
    }
    for (final q in open) {
      final old = q['target'] as Json, witness = q['witness'] as Json;
      final target = _ref(old['id']);
      _ask(
        {
          'kind': 'related_open',
          'key': q['key'],
          'target': target,
          'item': _view(old),
          'witness': _view(witness),
          'actions': q['actions'],
          'visible_ids': [target, _ref(witness['id'])],
        },
        [
          if (old['section_id'] == _source.sectionId) ..._quotes(old),
          ..._quotes(witness),
        ],
      );
    }
    _collisions();
    _coldSearch();
    _guardVitals();
    for (final risk in _SpoilerScan(this, _trial).risks()) {
      _ask(
        {
          ...risk.issue,
          'kind': 'premature_text',
          'actions': ['rewrite_neutral', 'drop', 'keep'],
        },
        risk.anchors,
        from: risk.from,
        through: risk.through,
      );
    }
  }

  void _quarantineEdge(Json issue) {
    final dir = issue['direction'];
    final root = dir == 'after' ? issue['later'] : issue['earlier'];
    final other = dir == 'after' ? issue['earlier'] : issue['later'];
    final rows = rowsOf(_draft, 'eras');
    final quotes = [
      for (final e in rowsOf(issue, 'evidence'))
        [e['paragraph_id'], e['quote']],
    ];
    final row = rows.firstWhere(
      (r) =>
          r['era_id'] == root &&
          (r[dir] as List).contains(other) &&
          jsonEncode(r['evidence']) == jsonEncode(quotes),
    );
    row[dir] = (row[dir] as List).where((id) => id != other).toList();
    if (row['label'] == null && row['after'].isEmpty && row['before'].isEmpty) {
      rows.remove(row);
    }
    _ask({
      'kind': 'era_cycle',
      'earlier': issue['earlier'],
      'later': issue['later'],
      'evidence': quotes,
      'visible_ids': [root, other],
      'actions': ['drop_edge'],
    }, _quotes(issue));
  }

  CheckedChapter finish([Json? review]) => _apply(review);
}
