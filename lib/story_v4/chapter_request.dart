import 'dart:convert';

import 'chapter_audit.dart';
import 'compact_codec.dart';
import 'context_retriever.dart';
import 'era_timeline.dart';
import 'series_files.dart';
import 'series_merge.dart';
import 'series_model.dart';

/// The only string intended for the model is [request]. Permissions and
/// diagnostic data stay local. Rebuild before accepting an offline answer.
class ChapterRequest {
  ChapterRequest._(
    this.request,
    this.context,
    this.sectionId,
    this.prefix,
    this.paragraphs,
    this.metrics,
  );
  final String request, sectionId;
  final ChapterContext context;
  final Json metrics;
  final List<Json> prefix;
  final Map<String, String> paragraphs;

  /// Offline check follows the same gates as advance. It has no review
  /// answer, so surface the entire plan instead of accepting a trial.
  TimelineMerge validate(Json answer) {
    final audit = auditChapter(this, answer);
    if (audit.issues.isNotEmpty) throw TimelineReview(audit.issues);
    return audit.finish().merged;
  }
}

/// [fitsWindow] receives the entire assembled prompt. A provider can use its
/// actual tokenizer and reserve space for the answer. Byte caps are separate.
ChapterRequest chapterRequest({
  required List<Json> sections,
  required String sectionId,
  required Map<String, String> paragraphs,
  List<Json> handoffs = const [],
  int? softBytes = defaultSoftBytes,
  int? maxRequestBytes,
  bool Function(String request)? fitsWindow,
}) {
  require(
    maxRequestBytes == null || maxRequestBytes > 0,
    'Expected positive request limit',
  );
  final prefix = sections
      .where((s) => compareSeriesSections(s['section_id'], sectionId) < 0)
      .toList();
  final ids = paragraphs.keys.toList()
    ..sort((a, b) => paragraphNumber(a).compareTo(paragraphNumber(b)));
  final source = {for (final id in ids) id: paragraphs[id]!};
  final header = '${storyPrompt("chapter")}\n$chapterHeaders\nBACKGROUND\n';
  final body = 'NEW_SECTION $sectionId\n${jsonEncode(source)}\n';
  String assemble(String bg) => '$header$bg\n$body';
  bool fits(String bg) {
    final text = assemble(bg);
    return (maxRequestBytes == null || byteCount(text) <= maxRequestBytes) &&
        (fitsWindow == null || fitsWindow(text));
  }

  final context = chapterContext(
    sections: prefix,
    sectionId: sectionId,
    paragraphs: source,
    handoffs: handoffs,
    softBytes: softBytes,
    fits: maxRequestBytes != null || fitsWindow != null ? fits : null,
  );
  final request = assemble(context.text);
  return ChapterRequest._(request, context, sectionId, prefix, source, {
    ...context.metrics,
    'new_section_bytes': byteCount(body),
    'request_bytes': byteCount(request),
    'max_request_bytes': maxRequestBytes,
  });
}
