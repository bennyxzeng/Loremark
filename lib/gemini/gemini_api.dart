import '../story_update/story_book.dart' show JsonMap;
import '../story_update/story_model_choice.dart';

const geminiModelsUrl =
    'https://generativelanguage.googleapis.com/v1beta/models';
const geminiKeyHeader = 'x-goog-api-key';

Uri geminiGenerationUri(StoryModelChoice model, {bool stream = false}) =>
    Uri.parse(
      '$geminiModelsUrl/${model.id}:'
      '${stream ? 'streamGenerateContent?alt=sse' : 'generateContent'}',
    );

JsonMap geminiText(String text) => {
  'parts': [
    {'text': text},
  ],
};

JsonMap geminiThinking(StoryModelChoice model, StoryEffort? effort) => {
  'thinkingConfig': {
    'thinkingLevel': model.resolveEffort(effort?.name).name.toUpperCase(),
  },
};

JsonMap? geminiCandidate(JsonMap response) =>
    (response['candidates'] as List?)?.firstOrNull as JsonMap?;

List<JsonMap> geminiParts(JsonMap? candidate) =>
    ((candidate?['content'] as JsonMap?)?['parts'] as List? ?? const [])
        .cast<JsonMap>();

String? geminiBlockReason(JsonMap response) {
  final reason = (response['promptFeedback'] as JsonMap?)?['blockReason'];
  return reason is String && reason != 'BLOCK_REASON_UNSPECIFIED'
      ? reason
      : null;
}

/// Shared statuses for GenerateContent and StreamGenerateContent.
({String status, JsonMap? error}) geminiFinish({
  required String? reason,
  String? blockReason,
}) {
  if (blockReason != null) {
    return (
      status: 'refusal',
      error: {'category': 'refusal', 'message': 'Gemini blocked the prompt.'},
    );
  }
  final status = switch (reason) {
    'STOP' => 'completed',
    'MAX_TOKENS' || 'CONTINUATION' => 'incomplete',
    'SAFETY' ||
    'RECITATION' ||
    'LANGUAGE' ||
    'BLOCKLIST' ||
    'PROHIBITED_CONTENT' ||
    'SPII' ||
    'IMAGE_SAFETY' ||
    'IMAGE_PROHIBITED_CONTENT' ||
    'IMAGE_RECITATION' ||
    'ESCALATION' ||
    'PUP_LIMITED_DISABLED' => 'refusal',
    _ => 'failed',
  };
  final error = switch (status) {
    'completed' => null,
    'refusal' => {
      'category': 'refusal',
      'message': 'Gemini blocked the response.',
    },
    'incomplete' => {
      'category': 'incomplete',
      'message': 'Gemini reached the output limit.',
    },
    _ => {
      'category': 'response_failed',
      'message': 'Gemini did not finish generating a response.',
    },
  };
  return (status: status, error: error);
}

/// Maps Google RPC errors, including invalid keys returned as HTTP 400.
String? geminiErrorCategory(Map error) {
  final details = error['details'];
  if (details is List &&
      details.whereType<Map>().any(
        (detail) =>
            detail['reason'] == 'API_KEY_INVALID' ||
            detail['reason'] == 'API_KEY_EXPIRED',
      )) {
    return 'authentication';
  }
  return switch (error['status']) {
    'UNAUTHENTICATED' => 'authentication',
    'PERMISSION_DENIED' => 'permission_denied',
    'RESOURCE_EXHAUSTED' => 'rate_limit',
    'DEADLINE_EXCEEDED' => 'timeout',
    _ => null,
  };
}

/// Uses the existing token counters, with thinking counted as output.
JsonMap? geminiUsage(JsonMap response) {
  final usage = response['usageMetadata'] as JsonMap?;
  if (usage == null) return null;
  int count(String name) => (usage[name] as int?) ?? 0;
  return {
    'input_tokens':
        count('promptTokenCount') + count('toolUsePromptTokenCount'),
    'input_tokens_details': {'cached_tokens': count('cachedContentTokenCount')},
    'output_tokens':
        count('candidatesTokenCount') + count('thoughtsTokenCount'),
    'output_tokens_details': {'reasoning_tokens': count('thoughtsTokenCount')},
    'total_tokens': count('totalTokenCount'),
  };
}
