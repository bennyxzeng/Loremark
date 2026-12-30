part of 'series_bundle.dart';

/// Re-enter the same transaction for manual replies, batch calls and
/// crash recovery. No editable progress flag selects the next operation.
Json _advance(Map<String, String> options, Directory dir, File save) {
  final idFile = options['chapter'];
  if (idFile == null) throw const FormatException('Missing --chapter');
  final draftPath = options['answer'], reviewPath = options['review'];
  require(
    draftPath == null || reviewPath == null,
    'Submit one answer at a time',
  );
  final pin = options['stage-sha256'];
  require(
    (pin == null && !options.containsKey('usage')) ||
        draftPath != null ||
        reviewPath != null,
    'Missing answer for stage',
  );
  final fresh = !dir.existsSync();
  final stopped = File('${dir.path}/stopped.json');
  require(!stopped.existsSync(), 'Stopped. Inspect ${stopped.path}');
  if (fresh) {
    require(
      draftPath == null && reviewPath == null && !save.existsSync(),
      'Export the chapter first into a fresh bundle and archive',
    );
  }
  final raw = File(idFile).readAsBytesSync();
  final chapter = _object(raw);
  checkFields(chapter, ['schema_version', 'section_id', 'paragraphs']);
  require(
    chapter['schema_version'] == timelineVersion,
    'Expected a V4 chapter',
  );
  final id = textOf(chapter['section_id'], 'section_id');
  final archive = options['archive'] == null
      ? null
      : readObject(File(options['archive']!));
  final sections = archive == null ? <Json>[] : checkedSections(archive);
  final chapters = archive == null ? <Json>[] : rowsOf(archive, 'chapters');
  require(
    chapters.length == sections.length &&
        (sections.isEmpty ||
            compareSeriesSections(sections.last['section_id'], id) < 0),
    'Only append an unprocessed chapter after the committed prefix',
  );
  final memory = options['memory'] == null
      ? null
      : readObject(File(options['memory']!));
  require(memory == null || archive != null, 'Memory requires a timeline');
  final earlier = memory == null
      ? <Json>[]
      : checkedHandoffs(memory, archive!, sections);
  require(
    earlier.isEmpty || volumeOf(earlier.last['section_id']) != volumeOf(id),
    'Cannot extend a volume after its handoff',
  );
  final request = chapterRequest(
    sections: sections,
    sectionId: id,
    paragraphs: Map<String, String>.from(chapter['paragraphs']),
    handoffs: earlier,
    softBytes: options['soft-bytes'] == null
        ? defaultSoftBytes
        : int.parse(options['soft-bytes']!),
    window: _window(options),
  );
  final common = <String, dynamic>{
    'schema_version': timelineVersion,
    'section_id': id,
    'save': save.absolute.path,
    'baseline_sha256': jsonHash({
      'timeline': archive?['sha256'],
      'memory': memory?['sha256'],
    }),
    'input_sha256': bytesHash(raw),
    'section_bytes': request.metrics['section_bytes'],
    'background_bytes': request.metrics['selected_bytes'],
    'prompt_sha256': {
      for (final key in ['chapter', 'review'])
        key: bytesHash(utf8.encode(storyPrompt(key))),
    },
  };
  final draftStage = _Stage(dir, request.request, {
    ...common,
    'stage': 'draft',
    'visible_ids': request.context.visibleIds.toList()..sort(),
    'metrics': request.metrics,
  }, chapterSchema);
  draftStage.exportOrVerify();
  final output = <String, dynamic>{
    'ok': true,
    'section_id': id,
    'section_bytes': common['section_bytes'],
    'background_bytes': common['background_bytes'],
    'draft_window': request.metrics['window'],
  };
  final planFile = File('${dir.path}/audit_plan.json');
  final reviewDir = Directory('${dir.path}/review');
  final finalDir = Directory('${dir.path}/final');
  final processed = save.existsSync() || finalDir.existsSync();
  try {
    final draft = draftStage.answer(
      draftPath,
      draftPath != null ? pin : null,
      options['usage'],
    );
    if (draft == null) {
      require(
        !processed &&
            !reviewDir.existsSync() &&
            !planFile.existsSync() &&
            reviewPath == null,
        'Missing draft receipt',
      );
      return {...output, ...draftStage.pending};
    }
    final audit = auditChapter(request, draft);
    final plan = audit.plan;
    final existed = planFile.existsSync();
    require(
      existed || (!processed && !reviewDir.existsSync()),
      'Missing audit plan',
    );
    _verifyOrPublish(planFile, plan);
    output.addAll({
      'path': plan['path'],
      'suspect_large_gap': plan['suspect_large_gap'],
      'issues': audit.issues.length,
      'review_bytes': plan['review_bytes'],
      'review_window': ?plan['review_window'],
      'warnings': plan['warnings'],
      'trimming': plan['trimming'],
      'quote_corrections': plan['quote_corrections'],
      'draft_tokens': ?draftStage.bill?.observed(
        section: common['section_bytes'],
        background: common['background_bytes'],
      ),
    });
    final chain = <String, dynamic>{
      ...common,
      'draft_stage_sha256': draftStage.hash,
      'draft_sha256': draftStage.answerHash,
      'draft_tokens': ?draftStage.bill?.counts,
      'audit_sha256': jsonHash(plan),
    };
    Json? review;
    Tokens? total = draftStage.bill;
    if (audit.issues.isNotEmpty) {
      if (plan['suspect_large_gap'] &&
          options.containsKey('pause-on-large-gap') &&
          !reviewDir.existsSync()) {
        require(
          reviewPath == null && !processed,
          'Large gap has not been approved',
        );
        return {...output, 'next': 'paused'};
      }
      final stage = _Stage(reviewDir, audit.request, {
        ...chain,
        'stage': 'review',
        'window': plan['review_window'],
        'permissions': [
          for (final q in audit.issues)
            {
              for (final k in ['id', 'actions', 'visible_ids', 'paragraph_ids'])
                k: q[k],
            },
        ],
      }, reviewSchema);
      require(
        reviewDir.existsSync() || (!processed && reviewPath == null),
        'Missing review export',
      );
      stage.exportOrVerify();
      review = stage.answer(
        reviewPath,
        reviewPath != null ? pin : null,
        options['usage'],
      );
      if (review == null) {
        require(!processed, 'Missing review receipt');
        return {...output, ...stage.pending};
      }
      chain.addAll({
        'review_stage_sha256': stage.hash,
        'review_sha256': stage.answerHash,
        'review_tokens': ?stage.bill?.counts,
      });
      total = total == null || stage.bill == null ? null : total + stage.bill!;
      output['review_tokens'] = stage.bill?.observed(
        review: plan['review_bytes'],
      );
    } else {
      require(
        !reviewDir.existsSync() && reviewPath == null,
        'Unexpected review for A',
      );
    }
    final checked = audit.finish(review);
    final content = <String, dynamic>{
      'schema_version': timelineVersion,
      'chapters': [...chapters, checked.chapter],
      'sections': [...sections, checked.merged.section],
      'snapshot_sha256': jsonHash(checked.merged.snapshot),
    };
    final result = {...content, 'sha256': jsonHash(content)};
    final files = {
      'chapter.json': jsonEncode(checked.chapter),
      'receipt.json': jsonEncode({
        ...chain,
        'archive_sha256': result['sha256'],
      }),
    };
    if (finalDir.existsSync()) {
      _verifyBundle(finalDir, files);
    } else {
      require(!save.existsSync(), 'Output already exists');
      _writeBundle(finalDir, files);
    }
    if (save.existsSync()) {
      require(
        save.readAsStringSync() == jsonEncode(result),
        'Committed archive changed',
      );
    } else {
      publishArchive(save, result);
    }
    return {
      ...output,
      'review_request_bytes': plan['review_bytes'],
      'tokens': ?total?.observed(
        section: common['section_bytes'],
        background: common['background_bytes'],
        review: plan['review_bytes'],
      ),
      'next': 'done',
      'archive': save.path,
      'sha256': result['sha256'],
    };
  } on Object catch (e) {
    // Raw bytes and the request were already persisted before decoding.
    // A rejection cannot be turned into a fresh model call by resuming.
    _verifyOrPublish(stopped, {'error': e.toString(), 'automatic_retries': 0});
    throw FormatException('Stopped at ${dir.path}: $e');
  }
}

Tokens? _usageFor(String? path, List<int> answer, {String? stage}) {
  if (path == null) return null;
  final data = _object(File(path).readAsBytesSync());
  if (data.containsKey('tokens')) {
    require(
      data['stage_sha256'] == stage &&
          data['answer_sha256'] == bytesHash(answer),
      'Usage belongs to a different answer',
    );
    return Tokens.parse(data['tokens']);
  }
  return Tokens.parse(data);
}

Json _object(List<int> bytes) {
  final text = utf8.decode(bytes);
  if (text.trimLeft().startsWith('{') && !text.trimRight().endsWith('}')) {
    throw const FormatException(
      'Suspected max_tokens truncation. Check input window and output limit.',
    );
  }
  // The standard decoder otherwise silently keeps the last duplicate key.
  // A reviver sees each pair, then its enclosing map after keys collapse.
  var keys = 0;
  final dynamic value;
  try {
    value = jsonDecode(
      text,
      reviver: (key, value) {
        if (key is String) keys++;
        if (value is Map) keys -= value.length;
        return value;
      },
    );
  } on FormatException catch (e) {
    if (e.offset == text.length && text.trimLeft().startsWith('{')) {
      throw const FormatException(
        'Suspected max_tokens truncation. Check input window and output limit.',
      );
    }
    rethrow;
  }
  require(keys == 0, 'Duplicate JSON key');
  if (value is! Json) {
    throw const FormatException('Expected a single JSON object');
  }
  return value;
}

void _verifyOrPublish(File file, Json content) {
  if (file.existsSync()) {
    require(
      file.readAsStringSync() == jsonEncode(content),
      'Changed ${file.path}',
    );
  } else {
    publishArchive(file, content);
  }
}

class _Stage {
  _Stage(this.dir, this.request, this.manifest, this.schema);
  final Directory dir;
  final String request;
  final Json manifest;
  final Json schema;
  late final requestHash = bytesHash(utf8.encode(request));
  late final schemaHash = jsonHash(schema);
  late final hash = jsonHash({
    ...manifest,
    'request_sha256': requestHash,
    'schema': schema,
  });
  String? answerHash;
  Tokens? bill;

  Json get pending => {
    'next': manifest['stage'],
    'stage_sha256': hash,
    'request_sha256': requestHash,
    'schema_sha256': schemaHash,
    'request_bytes': byteCount(request),
  };

  void exportOrVerify() {
    final files = {
      'request.txt': request,
      'schema.json': jsonEncode(schema),
      'manifest.json': jsonEncode({...manifest, ...pending}),
    };
    if (dir.existsSync()) {
      _verifyBundle(dir, files);
    } else {
      _writeBundle(dir, files);
    }
  }

  Json? answer(String? path, String? expectedStage, String? usage) {
    require(
      expectedStage == null || expectedStage == hash,
      'Stale answer stage',
    );
    final reply = Directory('${dir.path}/reply');
    final incoming = path == null ? null : File(path).readAsBytesSync();
    final supplied = incoming == null
        ? null
        : _usageFor(usage, incoming, stage: hash);
    if (!reply.existsSync()) {
      if (incoming == null) return null;
      bill = supplied;
      final tmp = dir.createTempSync('.reply-');
      try {
        File('${tmp.path}/answer.raw').writeAsBytesSync(incoming, flush: true);
        File('${tmp.path}/receipt.json')
            .writeAsStringSync(jsonEncode(_receipt(incoming)), flush: true);
        tmp.renameSync(reply.path);
      } finally {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      }
    }
    final bytes = File('${reply.path}/answer.raw').readAsBytesSync();
    final saved = readObject(File('${reply.path}/receipt.json'));
    if (saved.containsKey('tokens')) bill = Tokens.parse(saved['tokens']);
    require(
      supplied == null ||
          jsonEncode(supplied.counts) == jsonEncode(bill?.counts),
      'Stored token counts changed',
    );
    _verifyBundle(reply, {'receipt.json': jsonEncode(_receipt(bytes))});
    answerHash = bytesHash(bytes);
    require(
      incoming == null || bytesHash(incoming) == answerHash,
      'Previously saved answer changed',
    );
    return _object(bytes);
  }

  Json _receipt(List<int> bytes) => {
    'stage_sha256': hash,
    'answer_sha256': bytesHash(bytes),
    'tokens': ?bill?.counts,
  };
}
