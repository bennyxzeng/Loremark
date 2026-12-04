import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../gemini/gemini_api.dart';
import '../story_update/story_api_client.dart';
import '../story_update/story_book.dart' show JsonMap;

/// How long a reply may go quiet before Ask gives up on it. A model can think
/// for a while before its first word.
const askIdleTimeout = Duration(minutes: 3);
const _geminiIdleTimeout = Duration(minutes: 15);

/// A reply as it streams in.
class AskHttpReply {
  /// [_close] drops the connection.
  AskHttpReply(this.statusCode, this.body, [this._close]);

  final int statusCode;

  /// The body, decoded, as it arrives.
  final Stream<String> body;
  final void Function()? _close;

  /// Drops the connection. Safe to call more than once.
  void close() => _close?.call();
}

/// Sends a request and starts reading its reply; tests replace the network.
typedef AskHttpPost = Future<AskHttpReply> Function(
  Uri url,
  Map<String, String> headers,
  String body,
);

/// Posts over the network. Throws a [TimeoutException] or an [IOException] if
/// there is no reply.
Future<AskHttpReply> postAskRequest(
  Uri url,
  Map<String, String> headers,
  String body, {
  AskCancel? cancel,
}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  final gemini = headers.containsKey(geminiKeyHeader);
  void close() => client.close(force: true);
  cancel?._attach(close);
  try {
    final request = await client.postUrl(url);
    if (gemini) request.followRedirects = false;
    headers.forEach(request.headers.set);
    request.add(utf8.encode(body));
    final response = await request.close().timeout(
      gemini ? _geminiIdleTimeout : askIdleTimeout,
    );
    return AskHttpReply(
      response.statusCode,
      response.transform(utf8.decoder),
      close,
    );
  } on Object {
    close();
    rethrow;
  }
}

/// Stops a question that is under way: the request being read is dropped, and
/// no other is sent.
class AskCancel {
  final _cancelled = Completer<void>();
  void Function()? _close;

  bool get cancelled => _cancelled.isCompleted;

  void cancel() {
    if (cancelled) return;
    _cancelled.complete();
    _close?.call();
  }

  void _attach(void Function()? close) {
    _close = close;
    if (cancelled) close?.call();
  }
}

/// A function the model asked to call.
class AskToolCall {
  const AskToolCall(this.callId, this.name, this.arguments);

  final String callId;
  final String name;

  /// JSON, as the model wrote it.
  final String arguments;
}

/// How one request ended.
class AskRound {
  AskRound(this.status, {this.error});

  /// `completed`, `incomplete`, `failed`, `refusal`, `api_error` or
  /// `cancelled`.
  final String status;

  /// `category` and `message`, never anything from the request's headers.
  final JsonMap? error;

  /// The response's output items, to send back with the tools' answers.
  List<JsonMap> output = const [];

  /// The functions the model asked to call, in order.
  List<AskToolCall> calls = const [];

  /// The final answer's text, if it gave one.
  String text = '';
  JsonMap? usage;
}

/// The data of each server-sent event in [chunks], decoded. An event that
/// isn't a JSON object is skipped.
///
/// A plain transformer rather than a generator, so a reader that stops partway
/// cancels it at once.
Stream<JsonMap> serverSentEvents(Stream<String> chunks) {
  final data = StringBuffer();
  var pending = false;
  void emit(EventSink<JsonMap> sink) {
    final text = data.toString();
    data.clear();
    pending = false;
    try {
      final decoded = jsonDecode(text);
      if (decoded is JsonMap) sink.add(decoded);
    } on FormatException {
      // Skipped: see above.
    }
  }

  return chunks
      .transform(const LineSplitter())
      .transform(
        StreamTransformer<String, JsonMap>.fromHandlers(
          handleData: (line, sink) {
            if (line.isEmpty) {
              if (pending) emit(sink);
              return;
            }
            // `event:` repeats the data's own `type`; `id:`, `retry:` and
            // comments don't matter here.
            if (!line.startsWith('data:')) return;
            var value = line.substring(5);
            if (value.startsWith(' ')) value = value.substring(1);
            if (pending) data.write('\n');
            data.write(value);
            pending = true;
          },
          handleDone: (sink) {
            if (pending) emit(sink);
            sink.close();
          },
        ),
      );
}

/// Sends one streamed request to the API at [url] and reads it to
/// the end. Words of the final answer go to [onText] as they arrive.
///
/// Never retries and never throws: every way it can end is an [AskRound].
Future<AskRound> streamAskRound({
  required String url,
  required String apiKey,
  required String body,
  bool gemini = false,
  AskHttpPost post = postAskRequest,
  void Function(String delta)? onText,
  AskCancel? cancel,
}) async {
  if (cancel?.cancelled ?? false) return AskRound('cancelled');
  final AskHttpReply? received;
  try {
    final uri = Uri.parse(url);
    final headers = {
      if (gemini)
        geminiKeyHeader: apiKey
      else
        HttpHeaders.authorizationHeader: 'Bearer $apiKey',
      HttpHeaders.contentTypeHeader: 'application/json',
      HttpHeaders.acceptHeader: 'text/event-stream',
    };
    final pending = identical(post, postAskRequest)
        ? postAskRequest(uri, headers, body, cancel: cancel)
        : post(uri, headers, body);
    received = await Future.any<AskHttpReply?>([
      pending.then((reply) {
        if (!(cancel?.cancelled ?? false)) return reply;
        reply.close();
        return null;
      }),
      if (cancel != null) cancel._cancelled.future.then((_) => null),
    ]);
  } on TimeoutException {
    if (cancel?.cancelled ?? false) return AskRound('cancelled');
    return _failure('timeout', 'The request timed out');
  } on IOException catch (error) {
    if (cancel?.cancelled ?? false) return AskRound('cancelled');
    return _failure('network', '${error.runtimeType}');
  } on FormatException {
    // The error's message can quote a header's value, which is the key.
    return _failure(
      'invalid_request',
      'The request or its reply was not valid',
    );
  } finally {
    cancel?._attach(null);
  }
  final reply = received;
  if (reply == null) return AskRound('cancelled');
  if (cancel?.cancelled ?? false) {
    reply.close();
    return AskRound('cancelled');
  }
  // Ends the round once, however it ends, and lets go of the connection. The
  // stream's cancel isn't awaited: nothing more is wanted from it.
  final done = Completer<AskRound>();
  final geminiRound = gemini ? _GeminiAskRound(apiKey, onText) : null;
  StreamSubscription<Object?>? subscription;
  Timer? idle;
  void end(AskRound round) {
    if (done.isCompleted) return;
    done.complete(round);
    idle?.cancel();
    unawaited(subscription?.cancel());
    cancel?._attach(null);
    reply.close();
  }

  // Gives up if the reply goes quiet for too long. Restarted by every event,
  // so a long answer that keeps coming is never cut off.
  void stillTalking() {
    idle?.cancel();
    idle = Timer(
      gemini ? _geminiIdleTimeout : askIdleTimeout,
      () => end(
        _failure('timeout', 'The reply went quiet')..usage = geminiRound?.usage,
      ),
    );
  }

  cancel?._attach(() => end(AskRound('cancelled')..usage = geminiRound?.usage));
  if (done.isCompleted) return done.future;
  stillTalking();

  void failed(Object error) => end(
    (switch (error) {
      IOException() => _failure('network', '${error.runtimeType}'),
      FormatException() => _failure(
        'invalid_response_body',
        'The reply is not text',
      ),
      _ => _failure('network', '${error.runtimeType}'),
    })..usage = geminiRound?.usage,
  );

  if (reply.statusCode < 200 || reply.statusCode >= 300) {
    final text = StringBuffer();
    subscription = reply.body.listen(
      (chunk) {
        stillTalking();
        text.write(chunk);
      },
      onError: failed,
      onDone: () {
        final failure = storyApiError(
          reply.statusCode,
          redactStoryKey(text.toString(), apiKey),
          gemini: gemini,
          apiKey: apiKey,
        );
        end(AskRound(failure.status, error: failure.error));
      },
      cancelOnError: true,
    );
    return done.future;
  }

  if (geminiRound != null) {
    subscription = serverSentEvents(reply.body).listen(
      (event) {
        stillTalking();
        final result = geminiRound.add(event);
        if (result != null) end(result);
      },
      onError: failed,
      onDone: () => end(
        _failure('network', 'The reply stopped before it finished')
          ..usage = geminiRound.usage,
      ),
      cancelOnError: true,
    );
    return done.future;
  }

  final hidden = <Object?>{};
  subscription = serverSentEvents(reply.body).listen(
    (event) {
      stillTalking();
      switch (event['type']) {
        case 'response.output_item.added':
          // Commentary before a tool call isn't the answer.
          final item = event['item'];
          if (item is Map &&
              item['type'] == 'message' &&
              item['phase'] != null &&
              item['phase'] != 'final_answer') {
            hidden.add(item['id']);
          }
        case 'response.output_text.delta':
          final delta = event['delta'];
          if (delta is String && !hidden.contains(event['item_id'])) {
            onText?.call(delta);
          }
        case 'response.completed' || 'response.incomplete' || 'response.failed':
          final response = event['response'];
          end(
            response is JsonMap
                ? _finish(response, apiKey)
                : _failure(
                    'invalid_response_body',
                    'The last event has no response',
                  ),
          );
        case 'error':
          end(
            AskRound(
              'failed',
              error: {
                'category': 'stream_error',
                'message': redactStoryKey(
                  '${event['message'] ?? event['code'] ?? 'The reply failed'}',
                  apiKey,
                ),
              },
            ),
          );
      }
    },
    onError: failed,
    onDone: () =>
        end(_failure('network', 'The reply stopped before it finished')),
    cancelOnError: true,
  );
  return done.future;
}

/// Reassembles the steps the Interactions API expects in stateless history.
class _GeminiAskRound {
  _GeminiAskRound(this._apiKey, this._onText);

  final String _apiKey;
  final void Function(String)? _onText;
  final _steps = <int, _GeminiStep>{};
  final _text = StringBuffer();
  String _pendingText = '';
  JsonMap? usage;

  AskRound? add(JsonMap event) {
    try {
      usage = geminiUsage(event['usage']) ?? usage;
      switch (event['event_type']) {
        case 'step.start':
          final index = event['index'] as int;
          if (_steps.containsKey(index)) throw const FormatException();
          final step = event['step'] as JsonMap;
          _steps[index] = _GeminiStep(step);
          for (final text in geminiOutputText(step)) {
            _emit(text);
          }
        case 'step.delta':
          final step = _steps[event['index']];
          if (step == null || step.stopped) throw const FormatException();
          if (step.add(event['delta'] as JsonMap) case final String text) {
            _emit(text);
          }
        case 'step.stop':
          final step = _steps[event['index']];
          if (step == null || step.stopped) throw const FormatException();
          step.stopped = true;
        case 'interaction.completed':
          final interaction = event['interaction'] as JsonMap;
          usage = geminiUsage(interaction['usage']) ?? usage;
          return _finishInteraction(interaction);
        case 'error':
          final error = event['error'] as JsonMap;
          final finish = geminiFinish({'error': error});
          return AskRound(finish.status, error: finish.error)..usage = usage;
      }
    } on TypeError {
      return _invalidReply();
    } on FormatException {
      return _invalidReply();
    }
    return null;
  }

  AskRound _invalidReply() => _failure(
    'invalid_response_body',
    'The Gemini reply is not in the expected form.',
  )..usage = usage;

  void _emit(String delta, {bool finished = false}) {
    var text = redactStoryKey(_pendingText + delta, _apiKey);
    _pendingText = '';
    // Keep only a possible prefix of the key until the next delta arrives.
    if (!finished) {
      for (var length = _apiKey.length - 1; length > 0; length--) {
        final prefix = _apiKey.substring(0, length);
        if (!text.endsWith(prefix)) continue;
        _pendingText = prefix;
        text = text.substring(0, text.length - length);
        break;
      }
    }
    if (text.isEmpty) return;
    _text.write(text);
    _onText?.call(text);
  }

  AskRound _finishInteraction(JsonMap interaction) {
    final finish = geminiFinish(interaction);
    if (finish.status == 'incomplete') {
      final calledTool = _steps.values.any(
        (step) => step.type == 'function_call',
      );
      if (!calledTool) _emit('', finished: true);
      return AskRound(finish.status, error: finish.error)
        ..text = calledTool ? '' : _text.toString()
        ..usage = usage;
    }
    if (finish.status != 'completed' && finish.status != 'requires_action') {
      return AskRound(finish.status, error: finish.error)..usage = usage;
    }

    final indices = _steps.keys.toList()..sort();
    final output = [for (final index in indices) _steps[index]!.assemble()];
    final calls = [
      for (final step in output)
        if (step['type'] == 'function_call')
          AskToolCall(
            step['id'] as String,
            step['name'] as String,
            jsonEncode(step['arguments'] as JsonMap),
          ),
    ];
    if (finish.status == 'requires_action' && calls.isEmpty) {
      return _invalidReply();
    }
    _emit('', finished: true);
    return AskRound('completed')
      ..output = output
      ..calls = calls
      ..text = _text.toString()
      ..usage = usage;
  }
}

class _GeminiStep {
  _GeminiStep(JsonMap step) : _step = Map.of(step);
  final JsonMap _step;
  final _text = StringBuffer();
  final _arguments = StringBuffer();
  bool stopped = false;

  Object? get type => _step['type'];

  String? add(JsonMap delta) {
    switch ((type, delta['type'])) {
      case ('model_output', 'text'):
        final text = delta['text'] as String;
        _text.write(text);
        return text;
      case ('thought', 'thought_signature'):
        _step['signature'] = delta['signature'] as String;
      case ('thought', 'thought_summary'):
        _step['summary'] = [
          ...?(_step['summary'] as List?),
          delta['content'] as JsonMap,
        ];
      case ('function_call', 'arguments_delta'):
        _arguments.write(delta['arguments'] as String);
    }
    return null;
  }

  JsonMap assemble() {
    if (!stopped) throw const FormatException();
    switch (type) {
      case 'model_output':
        _step['content'] = [
          ...?(_step['content'] as List?),
          if (_text.isNotEmpty) geminiText(_text.toString()),
        ];
      case 'function_call':
        _step['arguments'] = _arguments.isEmpty
            ? (_step['arguments'] ?? <String, dynamic>{}) as JsonMap
            : jsonDecode(_arguments.toString()) as JsonMap;
    }
    return _step;
  }
}

AskRound _failure(String category, String message) =>
    AskRound('api_error', error: {'category': category, 'message': message});

/// Reads the full response the last event carries.
AskRound _finish(JsonMap response, String apiKey) {
  try {
    final status = response['status'];
    final output = [
      for (final item in (response['output'] as List?) ?? const [])
        item as JsonMap,
    ];
    final (texts, refusals) = finalMessageParts(response);
    final AskRound round;
    if (response['error'] != null || status == 'failed') {
      round = AskRound(
        'failed',
        error: {
          'category': 'response_failed',
          'message': redactStoryKey(
            '${response['error'] ?? 'The response failed'}',
            apiKey,
          ),
        },
      );
    } else if (refusals.isNotEmpty) {
      round = AskRound(
        'refusal',
        error: {'category': 'refusal', 'message': refusals.join('\n')},
      );
    } else if (status == 'incomplete') {
      round = AskRound(
        'incomplete',
        error: {
          'category': 'incomplete',
          'message': '${response['incomplete_details']}',
        },
      );
    } else {
      round = AskRound('completed');
    }
    return round
      ..output = output
      ..calls = [
        for (final item in output)
          if (item['type'] == 'function_call')
            AskToolCall(
              item['call_id'] as String,
              item['name'] as String,
              (item['arguments'] as String?) ?? '{}',
            ),
      ]
      ..text = texts.join()
      ..usage = response['usage'] as JsonMap?;
  } on TypeError {
    return _failure(
      'invalid_response_body',
      'The response is not in the expected form',
    );
  }
}
