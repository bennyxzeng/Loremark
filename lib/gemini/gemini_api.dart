import '../story_update/story_book.dart' show JsonMap;
import '../story_update/story_model_choice.dart';

const _geminiOrigin = 'https://generativelanguage.googleapis.com';
const geminiModelsUrl = '$_geminiOrigin/v1beta/models';
final geminiInteractionsUri = Uri.parse('$_geminiOrigin/v1/interactions');
const geminiKeyHeader = 'x-goog-api-key';

JsonMap geminiText(String text) => {'type': 'text', 'text': text};

JsonMap buildGeminiInteraction({
  required StoryModelChoice model,
  required StoryEffort? effort,
  required String instructions,
  required List<JsonMap> input,
  required bool stream,
  String? toolChoice,
}) => {
  'model': model.id,
  'system_instruction': instructions,
  'input': input,
  'store': false,
  'background': false,
  'stream': stream,
  'generation_config': {
    'thinking_level': model.resolveEffort(effort?.name).name,
    'tool_choice': ?toolChoice,
  },
};

/// Maps Google RPC status names, Interactions error codes and ErrorInfo details.
String? geminiErrorCategory(Map error) {
  final details = error['details'];
  if (details is List) {
    for (final detail in details.whereType<Map>()) {
      final category = _geminiErrorCode(detail['reason']);
      if (category != null) return category;
    }
  }
  final code = error['code'];
  return (code is String ? _geminiErrorCode(code) : null) ??
      _geminiErrorCode(error['status']) ??
      _geminiErrorCode(code);
}

String? _geminiErrorCode(Object? code) => switch (code is String
    ? code.toLowerCase().split('/').last.replaceAll('-', '_')
    : code) {
  'api_key_invalid' ||
  'api_key_expired' ||
  'unauthenticated' ||
  'unauthorized' ||
  401 => 'authentication',
  'permission_denied' || 'forbidden' || 403 => 'permission_denied',
  'resource_exhausted' || 'too_many_requests' || 429 => 'rate_limit',
  'deadline_exceeded' ||
  'request_timeout' ||
  'gateway_timeout' ||
  408 ||
  504 => 'timeout',
  'unavailable' ||
  'internal' ||
  'internal_server_error' ||
  'service_unavailable' ||
  500 ||
  503 => 'server_error',
  'invalid_argument' || 'invalid_request' || 400 => 'invalid_request',
  'not_found' || 404 => 'not_found',
  'safety' ||
  'safety_violation' ||
  'content_blocked' ||
  'content_filtered' ||
  'prohibited_content' ||
  'recitation' ||
  'blocklist' ||
  'spii' => 'refusal',
  _ => null,
};

/// Both REST responses and terminal SSE events carry an Interaction status.
({String status, JsonMap? error}) geminiFinish(JsonMap interaction) {
  if (interaction['error'] case final Map error) {
    final category = geminiErrorCategory(error) ?? 'response_failed';
    return (
      status: category == 'refusal' ? 'refusal' : 'api_error',
      error: {
        'category': category,
        'message': category == 'refusal'
            ? 'Gemini blocked the response.'
            : 'Gemini could not complete the request.',
      },
    );
  }
  return switch (interaction['status']) {
    'completed' => (status: 'completed', error: null),
    'requires_action' => (status: 'requires_action', error: null),
    'incomplete' || 'requires_continuation' => (
      status: 'incomplete',
      error: {
        'category': 'incomplete',
        'message': 'Gemini did not finish the response.',
      },
    ),
    'cancelled' => (
      status: 'cancelled',
      error: {
        'category': 'cancelled',
        'message': 'Gemini cancelled the request.',
      },
    ),
    _ => (
      status: 'failed',
      error: {
        'category': 'response_failed',
        'message': 'Gemini did not finish generating a response.',
      },
    ),
  };
}

Iterable<String> geminiOutputText(JsonMap step) sync* {
  if (step['type'] != 'model_output') return;
  for (final content in (step['content'] as List?) ?? const []) {
    if (content case {'type': 'text', 'text': final String text}) yield text;
  }
}

/// Uses the existing token counters, with thinking counted as output.
/// Tool-use tokens are reported separately from the provider's input total.
JsonMap? geminiUsage(Object? rawUsage) {
  if (rawUsage is! JsonMap) return null;
  int count(String name) => (rawUsage[name] as int?) ?? 0;
  return {
    'input_tokens': count('total_input_tokens'),
    'input_tokens_details': {
      'cached_tokens': count('total_cached_tokens'),
      'tool_use_tokens': count('total_tool_use_tokens'),
    },
    'output_tokens':
        count('total_output_tokens') + count('total_thought_tokens'),
    'output_tokens_details': {
      'reasoning_tokens': count('total_thought_tokens'),
    },
    'total_tokens': count('total_tokens'),
  };
}
