import 'dart:math';

import 'series_model.dart';

/// Only the initial draft gets these options. Merge, replay and review
/// answers always go through the strict verifier.
class QuoteRepairOptions {
  const QuoteRepairOptions({this.moved = true, this.snapped = true});

  final bool moved, snapped;
  V3Json toJson() => {'moved': moved, 'snapped': snapped};

  factory QuoteRepairOptions.fromJson(Object? value) {
    if (value case {'moved': bool m, 'snapped': bool s}) {
      return QuoteRepairOptions(moved: m, snapped: s);
    }
    throw const FormatException('Invalid quote repair settings');
  }
}

typedef DraftSpan = ({String pid, String text, int distance});

/// Never use a near match to establish a name, reveal an identity,
/// or withdraw/resolve an old fact.
DraftSpan? repairDraftQuote(
  QuoteRepairOptions options,
  V3Json draft,
  String table,
  V3Json row,
  Map<String, String> paragraphs,
  String pid,
  String quote,
) {
  final length = quote.runes.length;
  if (length < 12 || (!options.moved && !options.snapped)) return null;
  if (!const {
    'state_slots',
    'core_traits',
    'relationships',
    'scenes',
    'mysteries',
  }.contains(table)) {
    return null;
  }
  if (table == 'relationships' &&
      v3Rows(draft, 'transitions').any(
        (r) =>
            r['target_record_id'] == row['local_id'] ||
            r['replacement_record_id'] == row['local_id'],
      )) {
    return null;
  }
  final refs = referencedEntities(row).toSet();
  final links = v3Rows(draft, 'identity_links');
  if (links.any(
    (r) => refs.contains(r['source_id']) || refs.contains(r['target_id']),
  )) {
    return null;
  }
  final names = v3Rows(draft, 'names');
  final replacements = {
    for (final t in v3Rows(draft, 'transitions')) t['replacement_record_id'],
  };
  if (names.any(
    (r) =>
        refs.contains(r['entity_id']) &&
        (r['reveal_paragraph_id'] != null ||
            replacements.contains(r['local_id'])),
  )) {
    return null;
  }

  final here = paragraphNumber(pid);
  bool safe(String other) {
    final there = paragraphNumber(other);
    if (pid != other && (!options.moved || (here - there).abs() != 1)) {
      return false;
    }
    for (final scene in v3Rows(draft, 'scenes')) {
      final first = scene['start_paragraph_id'],
          last = scene['end_paragraph_id'];
      if (first is! String || last is! String) return false;
      bool inside(int n) =>
          n >= paragraphNumber(first) && n <= paragraphNumber(last);
      if (inside(here) != inside(there)) return false;
    }
    for (final r in [...names, ...links]) {
      if (r['reveal_paragraph_id'] case String reveal) {
        if (reveal == pid || reveal == other) return false;
      }
    }
    return true;
  }

  // A displaced exact match must be unique throughout the chapter. Do
  // not snap to a local lookalike when an exact quote is out of bounds.
  String? exact;
  for (final entry in paragraphs.entries) {
    final start = entry.value.indexOf(quote);
    if (start < 0) continue;
    if (exact != null || entry.value.indexOf(quote, start + 1) >= 0) {
      return null;
    }
    exact = entry.key;
  }
  if (exact != null) {
    return safe(exact) ? (pid: exact, text: quote, distance: 0) : null;
  }
  if (!options.snapped) return null;

  final query = quote.runes.toList();
  final limit = min(2, length ~/ 10);
  DraftSpan? best;
  var tied = false;
  for (final entry in paragraphs.entries) {
    if ((paragraphNumber(entry.key) - here).abs() > 1) continue;
    for (final span in _nearest(query, entry.value, limit)) {
      if (best == null || span.distance < best.distance) {
        best = (pid: entry.key, text: span.text, distance: span.distance);
        tied = false;
      } else if (best.distance == span.distance) {
        tied = true;
      }
    }
  }
  return best == null || tied || !safe(best.pid) ? null : best;
}

/// Sellers substring distance over Unicode scalars. Keep the original
/// spelling, and refuse distinct equally near occurrences. For alternative
/// endings of the same occurrence prefer the original quotation length.
Iterable<({String text, int distance})> _nearest(
  List<int> query,
  String source,
  int limit,
) sync* {
  final text = source.runes.toList();
  final n = text.length + 1;
  var costs = List.filled(n, 0), starts = List.generate(n, (i) => i);
  var next = List.filled(n, 0), nextStarts = List.filled(n, 0);
  for (var i = 0; i < query.length; i++) {
    var low = next[0] = i + 1;
    for (var j = 1; j < n; j++) {
      final replace = costs[j - 1] + (text[j - 1] == query[i] ? 0 : 1);
      final cost = next[j] = min(replace, 1 + min(costs[j], next[j - 1]));
      nextStarts[j] = cost == replace
          ? starts[j - 1]
          : cost == costs[j] + 1
          ? starts[j]
          : nextStarts[j - 1];
      low = min(low, cost);
    }
    if (low > limit) return;
    (costs, next) = (next, costs);
    (starts, nextStarts) = (nextStarts, starts);
  }
  final endings = <int, int>{};
  for (var j = 1; j < n; j++) {
    final start = starts[j];
    if (costs[j] > limit || j - start > 300) continue;
    final previous = endings[start];
    int gap(int end) => (end - start - query.length).abs();
    if (previous == null ||
        costs[j] < costs[previous] ||
        costs[j] == costs[previous] && gap(j) < gap(previous)) {
      endings[start] = j;
    }
  }
  for (final e in endings.entries) {
    yield (
      text: String.fromCharCodes(text, e.key, e.value),
      distance: costs[e.value],
    );
  }
}
