import 'dart:convert';
import 'dart:math';

import '../story_v5/passage.dart';
import '../story_v5/series_model.dart';
import 'evidence.dart';
import 'snapshot.dart';

/// One question and its evidence loop. Each request is self-contained.
/// The local driver must not reuse a provider conversation between requests.
class AskTurn {
  AskTurn({
    required this.snapshot,
    required this.question,
    required String instructions,
    this.lookupInstructions,
    this.reviewInstructions,
    List<Json> history = const [],
    Suggestions? suggest,
  }) : evidence = Evidence(snapshot, suggest: suggest) {
    textOf(question, 'question');
    require(bytes(jsonEncode(question)) <= 3000, 'Question too long');
    final safe = snapshot.historyPrefix(history);
    final prior = <Json>[];
    var remaining = 6000;
    for (final row in safe.reversed) {
      final item = {
        'question': stripMarkers(row['question']),
        'answer': stripMarkers(row['answer']),
      };
      remaining -= bytes(jsonEncode(item)) + 1;
      if (remaining < 0) break;
      prior.insert(0, item);
    }
    final query = [
      if (prior.isNotEmpty) prior.last['question'],
      question,
    ].join('\n');
    _hints = suggest?.call(query) ?? [];
    final data = {
      'coverage': snapshot.coverage,
      'history': prior,
      'question': question,
      if (_hints.isNotEmpty) '近音候选（只作查找提示）': _hints,
      '记录（只作线索）': snapshot.recall([query, ..._hints].join('\n')),
      'page_raw': snapshot.page,
    };
    _prompt = '$instructions\n${jsonEncode(data)}';
    _next();
    require(bytes(_prompt) <= 44500, 'Initial evidence exceeds budget');
  }
  final AskSnapshot snapshot;
  final String question;
  final String? lookupInstructions;
  final String? reviewInstructions;
  final Evidence evidence;
  late final List<String> _hints;
  static const maxCalls = 7;
  static const _maxPrompt = 74000;
  late String _prompt;
  var _call = 0;
  var _finalOnly = false;
  var _closed = false;
  Json? _draft;

  void _next() {
    _call++;
    _finalOnly = _call >= maxCalls || bytes(_prompt) > _maxPrompt - 5000;
    final instruction = _finalOnly
        ? '只可回答'
        : lookupInstructions ?? '证据足够就答，否则可查书';
    _prompt += '\n第$_call/$maxCalls 次，$instruction。';
  }

  Json get request {
    require(!_closed, 'Question closed');
    return {'prompt': _prompt, 'final_only': _finalOnly};
  }

  // Repeat only citations which already passed the evidence gate. No new
  // search rights, context reset or extra round beyond the original limits.
  bool _review(Json checked) {
    final instructions = reviewInstructions;
    if (instructions == null || _finalOnly) return false;
    final data = <String, dynamic>{
      'draft': checked['answer'],
      'cited_raw': checked['citations'],
    };
    final prefix = '$_prompt\n$instructions\n';
    final suffix = '\n第${_call + 1}/$maxCalls 次，只可回答。';
    String build() => '$prefix${jsonEncode(data)}$suffix';
    var next = build();
    if (bytes(next) > _maxPrompt) {
      // All paragraphs are still present in the original prefix.
      data.remove('cited_raw');
      next = build();
      if (bytes(next) > _maxPrompt) return false;
    }
    _draft = checked;
    _prompt = next;
    _call++;
    _finalOnly = true;
    return true;
  }

  Json accept(Json reply) {
    require(
      !_closed && reply.length == 2 && reply['answer'] is String,
      'Invalid answer structure',
    );
    final actions = rowsOf(reply, 'actions');
    final answer = (reply['answer'] as String).trim();
    require(
      answer.isEmpty != actions.isEmpty,
      'Expected either actions or an answer',
    );
    if (answer.isNotEmpty) {
      final checked = evidence.verify(answer);
      if (_review(checked)) return request;
      _closed = true;
      return {
        'result': {
          'status': 'answered',
          ...checked,
          'history_entry': {
            'source': snapshot.sourceId,
            'volumes': snapshot.volumes,
            'cursor': snapshot.cursor,
            'question': question,
            'answer': stripMarkers(checked['answer']),
          },
          'coverage': snapshot.coverage,
          'page': snapshot.page.keys.toList(),
          'hints': _hints,
          'tools': evidence.trace,
          if (reviewInstructions != null)
            'review': _draft == null
                ? {'status': 'skipped_limit'}
                : {'status': 'reviewed', 'draft': _draft},
          'stop': _finalOnly && _draft == null ? 'limit' : 'answered',
        },
      };
    }
    require(
      !_finalOnly && actions.length <= 3 && bytes(jsonEncode(actions)) <= 2000,
      'Invalid action budget',
    );
    var available = min(16000, _maxPrompt - bytes(_prompt) - 3200);
    final results = <Json>[];
    for (final action in actions) {
      final data = evidence.query(action, limit: max(0, available));
      results.add(data);
      available -= bytes(jsonEncode(data['raw']));
    }
    _prompt += '\n${jsonEncode({'results': results})}';
    _next();
    require(bytes(_prompt) <= _maxPrompt, 'Evidence exceeds budget');
    return request;
  }
}
