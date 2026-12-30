part of 'series_bundle.dart';

/// Inspect only committed artifacts. Never invoke advance, acquire a write
/// lock, regenerate a missing receipt or infer charges from journal lines.
Json _volumeReport(
  Map<String, String> options,
  String path,
  String memoryPath,
  String volume,
  String work,
) {
  final archive = readObject(File(path));
  final sections = checkedSections(archive);
  final memory = readObject(File(memoryPath));
  final replay = replayTimeline(archive, sections, memory).report;
  final handoffs = rowsOf(memory, 'handoffs');
  final entry = handoffs.last;
  require(
    volumeOf(entry['section_id']) == volume &&
        entry['section_id'] == sections.last['section_id'],
    'Supply the timeline and handoff ending at $volume',
  );
  final coverage = stringsOf(entry['coverage'], 'coverage');
  final chapters = rowsOf(
    archive,
    'chapters',
  ).where((c) => volumeOf(c['section_id']) == volume).toList();
  require(
    jsonEncode(coverage) ==
        jsonEncode([for (final c in chapters) c['section_id']]),
    'Handoff coverage differs from the timeline',
  );
  final end = options['briefing-dir'] ?? '$work/briefing';
  final problems = <String>{};
  final batch = File('$work/batch.json');
  final automated = batch.existsSync();
  final pin = automated ? readObject(batch) : null;
  if (pin != null &&
      jsonEncode(coverage) !=
          jsonEncode([
            for (final c in rowsOf(pin, 'chapters')) c['section_id'],
          ])) {
    problems.add('batch_coverage_mismatch');
  }
  for (final root in {work, end}) {
    for (final f in Directory(
      root,
    ).listSync(recursive: true, followLinks: false)) {
      final name = f.path.split(Platform.pathSeparator).last;
      if (name == 'stopped.json' ||
          name.startsWith('rejected-') ||
          (name == 'calling.json' &&
              !File('${f.parent.path}/reply.json').existsSync())) {
        problems.add(f.path);
      }
      if (name == 'audit_plan.json' &&
          !File('${f.parent.path}/final/receipt.json').existsSync()) {
        problems.add('Uncommitted ${f.parent.path}');
      }
    }
  }
  final report = _VolumeStats();
  for (final chapter in chapters) {
    final id = chapter['section_id'] as String;
    final dir = '$work/bundles/$id';
    final binding = readObject(File('$dir/final/receipt.json'));
    _verifyBundle(Directory('$dir/final'), {
      'chapter.json': jsonEncode(chapter),
    });
    final plan = readObject(File('$dir/audit_plan.json'));
    require(
      binding['section_id'] == id &&
          plan['section_id'] == id &&
          binding['audit_sha256'] == jsonHash(plan) &&
          (id != coverage.last ||
              binding['archive_sha256'] == archive['sha256']),
      'Audit or archive binding mismatch at $id',
    );
    final calls = automated ? '$work/calls/$id' : null;
    if (calls != null) {
      final committed = readObject(File('$calls/committed.json'));
      final source = rowsOf(
        pin!,
        'chapters',
      ).where((c) => c['section_id'] == id).singleOrNull;
      final prefix = readObject(File('$work/archives/$id.json'));
      checkedSections(prefix);
      require(
        prefix['sha256'] == binding['archive_sha256'] &&
            committed['sha256'] == binding['archive_sha256'] &&
            committed['section_id'] == id &&
            source?['sha256'] == binding['input_sha256'],
        'Batch commit mismatch at $id',
      );
    }
    final draft = _checkedCall(dir, 'draft', binding, calls);
    final review = plan['path'] == 'A+'
        ? _checkedCall('$dir/review', 'review', binding, calls)
        : null;
    require(
      (review != null) == binding.containsKey('review_sha256') &&
          (review != null || !Directory('$dir/review').existsSync()),
      'Unexpected review for $id',
    );
    report.chapter(id, plan, draft, review);
    if (chapter.containsKey('distinct_pairs')) {
      report.distinct += rowsOf(chapter, 'distinct_pairs').length;
    }
  }
  final receipt = readObject(File('$end/receipt.json'));
  final checksum = receipt.remove('sha256');
  final request = File('$end/request.txt').readAsBytesSync();
  require(
    jsonHash(receipt) == checksum &&
        receipt['section_id'] == coverage.last &&
        receipt['memory_sha256'] == memory['sha256'] &&
        receipt['request_sha256'] == bytesHash(request) &&
        receipt['manifest_sha256'] ==
            bytesHash(File('$end/manifest.json').readAsBytesSync()),
    'Briefing receipt mismatch',
  );
  if (receipt.containsKey('stage_sha256')) {
    final stage = _Stage(
      Directory(end),
      utf8.decode(request),
      readObject(File('$end/manifest.json')),
      readObject(File('$end/schema.json')),
    );
    require(stage.hash == receipt['stage_sha256'], 'Stale briefing stage');
    _verifyBatchCall(
      '$work/calls/${coverage.last}',
      'briefing',
      stage,
      receipt['answer_sha256'],
      Tokens.parse(receipt['tokens']),
    );
  }
  final briefing = report.briefing(entry, receipt, request.length, sections);
  final preview = options['next-chapter'] == null
      ? null
      : _preview(options, sections, handoffs, report.peakBackground);
  if (preview?['red'] == true) problems.add('next_chapter_requires_review');
  return {
    'ok': problems.isEmpty,
    'volume': volume,
    'coverage': coverage,
    'problems': problems.toList(),
    'replay': {
      ...replay,
      'archive_sha256': archive['sha256'],
      'memory_sha256': memory['sha256'],
    },
    ...report.summary,
    'briefing': briefing,
    'preview': ?preview,
  };
}

typedef _Call = ({Json manifest, Json answer, Tokens? bill, bool warning});

_Call _checkedCall(String dir, String key, Json binding, String? calls) {
  final manifest = readObject(File('$dir/manifest.json'));
  final stage = _Stage(
    Directory(dir),
    File('$dir/request.txt').readAsStringSync(),
    {...manifest}..removeWhere(
      (k, _) => const {
        'next',
        'stage_sha256',
        'request_sha256',
        'schema_sha256',
        'request_bytes',
      }.contains(k),
    ),
    readObject(File('$dir/schema.json')),
  );
  require(
    manifest['section_id'] == binding['section_id'] &&
        manifest['stage'] == key &&
        stage.hash == binding['${key}_stage_sha256'] &&
        stage.pending.entries.every((e) => manifest[e.key] == e.value),
    'Stale $key manifest at $dir',
  );
  // No incoming answer: a missing receipt is an error, never a new call.
  final answer = stage.answer(null, null, null);
  if (answer == null ||
      stage.answerHash != binding['${key}_sha256'] ||
      jsonEncode(stage.bill?.counts) != jsonEncode(binding['${key}_tokens'])) {
    throw FormatException('Invalid $key receipt at $dir');
  }
  final warning =
      calls != null &&
      _verifyBatchCall(calls, key, stage, stage.answerHash!, stage.bill);
  return (
    manifest: manifest,
    answer: answer,
    bill: stage.bill,
    warning: warning,
  );
}

bool _verifyBatchCall(
  String calls,
  String key,
  _Stage stage,
  String answerHash,
  Tokens? bill,
) {
  final marker = readObject(File('$calls/$key/calling.json'));
  final reply = readObject(File('$calls/$key/reply.json'));
  require(
    marker.entries.every((e) => reply[e.key] == e.value) &&
        marker['stage_sha256'] == stage.hash &&
        marker['request_sha256'] == stage.requestHash &&
        reply['answer_sha256'] == answerHash &&
        bytesHash(utf8.encode(reply['text'])) == answerHash &&
        bytesHash(File('$calls/$key/answer.raw').readAsBytesSync()) ==
            answerHash &&
        jsonEncode(reply['tokens']) == jsonEncode(bill?.counts),
    'Invalid $key call at $calls',
  );
  return reply['warning'] == true;
}

Json _preview(
  Map<String, String> options,
  List<Json> sections,
  List<Json> handoffs,
  int peak,
) {
  final chapter = readObject(File(options['next-chapter']!));
  checkFields(chapter, ['schema_version', 'section_id', 'paragraphs']);
  final id = textOf(chapter['section_id'], 'section_id');
  final current = volumeOf(sections.last['section_id']);
  require(
    chapter['schema_version'] == timelineVersion &&
        volumeOf(id) == 'v${int.parse(current.substring(1)) + 1}',
    'Expected the next volume',
  );
  final req = chapterRequest(
    sections: sections,
    sectionId: id,
    paragraphs: Map<String, String>.from(chapter['paragraphs']),
    handoffs: handoffs,
    window: _window(options),
    softBytes: int.parse(options['soft-bytes'] ?? '$defaultSoftBytes'),
  );
  final index = StoryIndex(seriesSnapshot(sections));
  final slots = <(String, String, String?), List<Json>>{};
  for (final row in index.records.values) {
    if (row['type'] != 'state_slots' ||
        !req.context.visibleIds.contains(row['id'])) {
      continue;
    }
    final speaker = row['attributed_to_id'];
    final key = (
      index.canonical(row['entity_id']),
      row['slot'] as String,
      speaker == null ? null : index.canonical(speaker),
    );
    (slots[key] ??= []).add(row);
  }
  // Incomparable eras are legal. Flag divergent live values for inspection
  // without changing their order or mixing different speakers.
  final conflicts = [
    for (final e in slots.entries)
      if (e.value.map((r) => r['value']).toSet().length > 1)
        {
          'entity_id': e.key.$1,
          'slot': e.key.$2,
          'speaker': e.key.$3,
          'states': [
            for (final r in e.value)
              {
                for (final k in ['id', 'era_id', 'value', 'section_id'])
                  k: r[k],
              },
          ],
        },
  ];
  final m = req.metrics;
  final size = m['selected_bytes'] as int;
  return {
    'section_id': id,
    'red':
        conflicts.isNotEmpty ||
        m['stale_briefing'].isNotEmpty ||
        m['window']['warnings'].contains('long_section_red'),
    'state_conflicts': conflicts,
    'stale_briefing': m['stale_briefing'],
    'background_bytes': size,
    'request_bytes': m['request_bytes'],
    'window': m['window'],
    'background_spike': size > defaultSoftBytes && size > 2 * peak,
    'request_sha256': bytesHash(utf8.encode(req.request)),
  };
}

enum _Category {
  relatedOpen,
  nameCollision,
  coldScene,
  chronology,
  spoilerAndVital;

  static _Category of(String kind) => switch (kind) {
    'related_open' => relatedOpen,
    'name_collision' => nameCollision,
    'cold_scene' => coldScene,
    'era_cycle' || 'era_conflict' => chronology,
    'premature_text' ||
    'vital_status_recheck' ||
    'vital_reversal' => spoilerAndVital,
    _ => throw FormatException('Unknown review kind $kind'),
  };
}

class _Questions {
  int count = 0, changed = 0;
  double estimatedTokens = 0;
}

class _VolumeStats {
  final chapters = <Json>[], warnings = <Json>[], missing = <String>[];
  final groups = {for (final kind in _Category.values) kind: _Questions()};
  final stages = <String, Tokens>{};
  final paths = {'A': 0, 'A+': 0};
  int peakBackground = 0,
      distinct = 0,
      corrections = 0,
      rewrites = 0,
      removed = 0,
      recalled = 0;
  Json? peak;

  Json? _record(
    String id,
    String stage,
    Tokens? bill, {
    int section = 0,
    int background = 0,
    int review = 0,
  }) {
    if (bill == null) {
      if (stage != 'chapter') missing.add('$id/$stage');
      return null;
    }
    if (stage != 'chapter') {
      stages[stage] = (stages[stage] ?? const Tokens.zero()) + bill;
    }
    final counts = bill.observed(
      section: section,
      background: background,
      review: review,
    );
    if (counts['token_observation_exceeded'] == true) {
      warnings.add({
        'section_id': id,
        'stage': stage,
        'kind': 'token_observation_exceeded',
        'main_cause': counts['main_cause'],
        'total_tokens': bill.total,
      });
    }
    return counts;
  }

  void chapter(String id, Json plan, _Call draft, _Call? review) {
    final metrics = draft.manifest['metrics'];
    final section = metrics['section_bytes'] as int,
        bg = metrics['selected_bytes'] as int;
    final size = plan['review_bytes'] as int;
    if (bg > peakBackground) peakBackground = bg;
    final path = plan['path'] as String;
    paths[path] = paths[path]! + 1;
    for (final w in rowsOf(plan, 'warnings')) {
      warnings.add({'section_id': id, ...w});
    }
    for (final kind in [
      ...metrics['window']['warnings'],
      if (review != null) ...plan['review_window']['warnings'],
      if (plan['suspect_large_gap']) 'suspect_large_gap',
      if (draft.warning || review?.warning == true) 'usage_warning',
    ]) {
      warnings.add({'section_id': id, 'kind': kind});
    }
    final trim = plan['trimming'];
    removed += trim['removed_count'] as int;
    recalled += trim['recalled_count'] as int;
    corrections += rowsOf(plan, 'quote_corrections').length;
    final issues = rowsOf(plan, 'issues');
    final actions = <String, String>{
      if (review != null)
        for (final d in review.answer['decisions']) d['id']: d['action'],
    };
    require(actions.length == issues.length, 'Missing review decisions at $id');
    for (final q in issues) {
      final group = groups[_Category.of(q['kind'])]!;
      group.count++;
      final action = actions[q['id']];
      require(
        action != null && q['actions'].contains(action),
        'Invalid decision at $id',
      );
      if (action != 'keep') group.changed++;
      if (action == 'rewrite_neutral') rewrites++;
      if (action == 'confirm' && q['kind'] == 'vital_reversal') {
        warnings.add({
          'section_id': id,
          'kind': 'vital_reversal_confirmed',
          'issue': q['id'],
          'target': q['target'],
        });
      }
      // One shared request has no measured per-question cost.
      group.estimatedTokens += (review?.bill?.total ?? 0) / issues.length;
    }
    final sum = draft.bill == null || (review != null && review.bill == null)
        ? null
        : draft.bill! + (review?.bill ?? const Tokens.zero());
    if (sum != null && (peak == null || sum.total > peak!['total_tokens'])) {
      peak = {'section_id': id, ...sum.counts};
    }
    chapters.add({
      'section_id': id,
      'path': path,
      'section_bytes': section,
      'background_bytes': bg,
      'candidate_bytes': metrics['candidate_bytes'],
      'request_bytes': draft.manifest['request_bytes'],
      'review_request_bytes': size,
      'trimming': trim,
      'stale_briefing': metrics['stale_briefing'],
      'draft_tokens': _record(
        id,
        'draft',
        draft.bill,
        section: section,
        background: bg,
      ),
      if (review != null)
        'review_tokens': _record(id, 'review', review.bill, review: size),
      'tokens': _record(
        id,
        'chapter',
        sum,
        section: section,
        background: bg,
        review: size,
      ),
    });
  }

  Json briefing(Json entry, Json receipt, int size, List<Json> sections) {
    final stats = entry['stats'] as Json;
    final id = entry['section_id'] as String;
    final old = {
      for (final section in sections)
        if (volumeOf(section['section_id']) != volumeOf(id))
          for (final row in rowsOf(section, 'records')) row['id'],
    };
    final backfilled = entry.containsKey('key_experiences')
        ? rowsOf(
            entry,
            'key_experiences',
          ).where((m) => old.contains(m['record_id'])).length
        : 0;
    for (final w in stats['observations']) {
      warnings.add({'section_id': id, 'stage': 'briefing', 'kind': w});
    }
    return {
      'request_bytes': size,
      ...stats,
      'key_experiences_added': stats['marks'] - backfilled,
      'key_experiences_backfilled': backfilled,
      'tokens': _record(
        id,
        'briefing',
        receipt['tokens'] == null ? null : Tokens.parse(receipt['tokens']),
        background: size,
      ),
    };
  }

  Json get summary {
    final total = stages.values.fold(const Tokens.zero(), (a, b) => a + b);
    final complete = missing.isEmpty;
    final review = stages['review']?.total ?? 0;
    return {
      'chapters': chapters,
      'calls': {'draft': chapters.length, 'review': paths['A+'], 'briefing': 1},
      'paths': paths,
      'peak_chapter': peak,
      'cost_complete': complete,
      'missing_usage': missing,
      'known_tokens': total.counts,
      'total_tokens': complete ? total.total : null,
      'stage_tokens': {for (final e in stages.entries) e.key: e.value.counts},
      'review_token_share': complete && total.total > 0
          ? review / total.total
          : null,
      'review_categories': {
        for (final e in groups.entries)
          e.key.name: {
            'questions': e.value.count,
            'non_keep': e.value.changed,
            'change_rate': e.value.count == 0
                ? null
                : e.value.changed / e.value.count,
            'estimated_share_of_review_tokens': complete && review > 0
                ? e.value.estimatedTokens / review
                : null,
          },
      },
      'spoiler_rewrites': rewrites,
      'quote_corrections': corrections,
      'distinct_pairs_added': distinct,
      'removed_count': removed,
      'recalled_count': recalled,
      'warnings': warnings,
    };
  }
}
