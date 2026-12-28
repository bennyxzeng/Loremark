import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_v3/compact_codec.dart';
import 'package:loremark/story_v3/conflict_auditor.dart';
import 'package:loremark/story_v3/context_retriever.dart';
import 'package:loremark/story_v3/draft_quotes.dart';
import 'package:loremark/story_v3/series_files.dart';
import 'package:loremark/story_v3/series_model.dart';
import 'package:loremark/story_v3/series_store.dart';

/// Request, visible targets and audit packet selection are recomputed under
/// the series lock. Nothing supplied by an editable bundle grants visibility.
class SeriesBundle {
  SeriesBundle(this.session, this.dir);
  final SeriesSession session;
  final Directory dir;
  final _files = <String, String>{};
  late Set<String> _visible;
  Set<String> _cold = const {};
  File _file(String name) => File('${dir.path}/$name');

  /// Only generated files can be written here. Answers always come from the
  /// caller, and are read exactly once into the provenance package.
  void _generated(String name, String text, bool create) {
    final file = _file(name);
    if (create) {
      writeSeriesFile(file, text, immutable: true);
    } else if (!file.existsSync() || file.readAsStringSync() != text) {
      throw FormatException(
        'Missing or stale $name. Re-export or audit a fresh bundle.',
      );
    }
    _files[name] = text;
  }

  V3Json _answer(String name) {
    final text = _file(name).readAsStringSync();
    _files[name] = text;
    return parseObject(text, name);
  }

  V3Json execute(
    String command, {
    int? budgetBytes,
    QuoteRepairOptions quoteRepair = const QuoteRepairOptions(),
  }) {
    final create = command.startsWith('export-');
    final chapter = !command.endsWith('briefing');
    if (session.next != (chapter ? 'chapter' : 'briefing')) {
      throw FormatException('Cannot $command. Next action is ${session.next}.');
    }
    if (!create) {
      final manifest = readObject(_file('manifest.json'));
      if (manifest['base_sha256'] != session.baseSha256) {
        throw const FormatException('Stale base. Export the current request.');
      }
      budgetBytes = manifest['budget_bytes'];
      if (chapter) {
        quoteRepair = QuoteRepairOptions.fromJson(manifest['quote_repair']);
      }
    } else if (!_file('manifest.json').existsSync() &&
        dir.existsSync() &&
        dir.listSync().any((e) => e.path != _file('request.txt').path)) {
      throw const FormatException('Use a fresh bundle for a new request.');
    }
    final volume = session.volumeId!;
    final section = session.sectionId;
    String request;
    final metrics = <String, dynamic>{};
    if (chapter) {
      final r = chapterRequest(
        snapshot: session.snapshot,
        paragraphs: session.paragraphs(section!),
        sectionId: section,
        volumeId: volume,
        briefing: session.priorBriefing,
        budgetBytes: budgetBytes,
        recentSections: session.recentSections,
      );
      _visible = r.visibleIds;
      request = r.request;
      _cold = r.coldMysteryIds;
      metrics.addAll(r.metrics);
    } else {
      final r = briefingRequest(
        snapshot: session.snapshot,
        volumeId: volume,
        briefing: session.priorBriefing,
      );
      _visible = r.visibleIds;
      request = r.request;
    }
    final partial = session.partialVolumes;
    if (partial.isNotEmpty) {
      request =
          '注意：本系列仅分析了部分正文。不可将抽样视为全卷结论。未纳入的章节 ${jsonEncode(partial)}\n$request';
    }
    metrics['request_bytes'] = utf8.encode(request).length;
    final result = <String, dynamic>{
      'action': session.next,
      'volume_id': volume,
      'section_id': section,
      'base_sha256': session.baseSha256,
      'request_sha256': textHash(request),
      if (section != null) 'input_sha256': session.inputHash(section),
      'budget_bytes': budgetBytes,
      if (chapter) 'quote_repair': quoteRepair.toJson(),
      'metrics': metrics,
      'coverage': session.coverage,
      'partial_volumes': partial,
      'visible_ids': _visible.toList()..sort(),
      if (chapter) 'cold_mystery_ids': _cold.toList()..sort(),
    };
    _generated('request.txt', request, create);
    _generated('manifest.json', jsonEncode(result), create);
    if (create) return result;
    if (!chapter) {
      return session.commitBriefing(
        answer: _answer('answer.json'),
        visibleIds: _visible,
        artifacts: _files,
      );
    }
    return _audit(section!, quoteRepair, create: command == 'audit-draft');
  }

  V3Json _audit(
    String section,
    QuoteRepairOptions quoteRepair, {
    required bool create,
  }) {
    const draftName = 'draft_answer.json';
    final draft = decodeChapter(_answer(draftName), section);
    final auditMetrics = <String, dynamic>{};
    final plan = auditDraft(
      snapshot: session.snapshot,
      sectionId: section,
      paragraphs: session.paragraphs(section),
      draft: draft,
      visibleIds: _visible,
      coldMysteryIds: _cold,
      metrics: auditMetrics,
      quoteRepair: quoteRepair,
      briefing: session.priorBriefing,
    );
    final packets = plan.packets;
    final descriptors = <V3Json>[];
    for (final (index, packet) in packets.indexed) {
      final dir = 'reconcile-${(index + 1).toString().padLeft(3, "0")}';
      final request = packet['request'] as String;
      final path = '$dir/request.txt';
      if (create &&
          !_file('audit.json').existsSync() &&
          _file('$dir/answer.json').existsSync()) {
        throw const FormatException(
          'Unexpected reconciliation answer. Use a fresh bundle.',
        );
      }
      _generated(path, request, create);
      descriptors.add({
        'request': path,
        'answer': '$dir/answer.json',
        'request_sha256': textHash(request),
        'request_bytes': utf8.encode(request).length,
        'characters': packet['characters'],
        'paragraph_ids': packet['paragraph_ids'],
        'issues': packet['issues'],
      });
    }
    final audit = <String, dynamic>{
      'manifest_sha256': textHash(_files['manifest.json']!),
      'draft_sha256': textHash(_files[draftName]!),
      'reconcile_count': packets.length,
      'metrics': auditMetrics,
      'diagnostics': plan.diagnostics,
      'packets': descriptors,
    };
    _generated('audit.json', jsonEncode(audit), create);
    if (create) return audit;
    final reconciled = reconcileDraft(
      audit: plan,
      answers: [
        for (final descriptor in descriptors) _answer(descriptor['answer']),
      ],
    );
    return session.commitChapter(
      draft: reconciled.draft,
      diagnostics: reconciled.diagnostics,
      entityRemap: reconciled.entityRemap,
      visibleIds: {..._visible, ...reconciled.visibleIds},
      artifacts: _files,
      onValidated: () =>
          _generated('topical.json', jsonEncode(reconciled.topical), true),
    );
  }
}
