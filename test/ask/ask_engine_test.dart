import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/ask/ask_boundary.dart';
import 'package:loremark/ask/ask_engine.dart';
import 'package:loremark/ask/ask_stream.dart';
import 'package:loremark/reading/text_position.dart';
import 'package:loremark/story_model/story_snapshot.dart';
import 'package:loremark/story_update/story_book.dart' show JsonMap;
import 'package:loremark/story_update/story_model_choice.dart';

import '../acceptance/synthetic_story_model.dart';
import '../story_model/story_model_fixture.dart';
import 'ask_test_support.dart';

void main() {
  final model = storyModelFixture();
  final all = paragraphsOf(
    model.sections,
    count: 3,
    firstId: 1,
    textOf: (section, number) => 'Text of ${section.id} paragraph $number.',
  );
  const page = AskPage('Mara looked out at the water.', TextPosition(2, 0.5));
  final boundary = boundaryAt(
    model,
    all,
    finished: 1,
    page: page,
    limit: const TextPosition(2, 0.5),
  );

  Future<AskAnswer> ask(
    FakeAskProvider provider, {
    AskBoundary? at,
    List<AskTurn> history = const [],
    StoryModelChoice choice = StoryModelChoice.gpt61Terra,
    int maxRounds = maxAskRounds,
    AskCancel? cancel,
    List<String>? text,
    List<List<String>>? lookups,
    void Function()? onRound,
  }) => askStory(
    boundary: at ?? boundary,
    question: 'Who is Mara?',
    prompt: 'PROMPT',
    model: choice,
    effort: StoryEffort.high,
    apiKey: 'sk-secret',
    history: history,
    post: provider.post,
    maxRounds: maxRounds,
    cancel: cancel,
    onText: text?.add,
    onLookup: lookups?.add,
    onRound: onRound,
  );

  group('Gemini Ask', () {
    const hydrogen = StoryModelChoice.gemini4Hydrogen;
    const neon = StoryModelChoice.gemini4Neon;
    const key = 'AQ.test.secret';
    const usage = {
      'total_input_tokens': 10,
      'total_cached_tokens': 2,
      'total_tool_use_tokens': 1,
      'total_output_tokens': 3,
      'total_thought_tokens': 4,
      'total_tokens': 17,
    };

    JsonMap start(int index, JsonMap step) => {
      'event_type': 'step.start',
      'index': index,
      'step': step,
    };
    JsonMap delta(int index, JsonMap data) => {
      'event_type': 'step.delta',
      'index': index,
      'delta': data,
    };
    JsonMap stop(int index) => {'event_type': 'step.stop', 'index': index};
    JsonMap output(int index, String text) =>
        delta(index, {'type': 'text', 'text': text});
    JsonMap terminal(String status) => {
      'event_type': 'interaction.completed',
      'interaction': {'status': status, 'usage': usage},
    };

    String events(List<JsonMap> frames, {bool done = false}) => [
      for (final frame in frames)
        'event: ${frame['event_type']}\ndata: ${jsonEncode(frame)}\n\n',
      if (done) 'event: done\ndata: [DONE]\n\n',
    ].join();

    Future<AskAnswer> askGemini(
      AskHttpPost post, {
      StoryModelChoice choice = hydrogen,
      int rounds = 3,
      AskCancel? cancel,
      void Function(String)? onText,
      void Function(List<String>)? onLookup,
      List<AskTurn> history = const [],
    }) => askStory(
      boundary: boundary,
      question: 'Who is Mara?',
      prompt: 'PROMPT',
      model: choice,
      effort: StoryEffort.xhigh,
      apiKey: key,
      post: post,
      maxRounds: rounds,
      cancel: cancel,
      onText: onText,
      onLookup: onLookup,
      history: history,
    );

    test(
      'replays signed steps, bounds lookups and forces the final answer',
      () async {
        const thought = {'type': 'thought'};
        const modelOutput = {'type': 'model_output'};
        const summary = {'type': 'text', 'text': 'Hidden summary'};
        const first = {
          'type': 'function_call',
          'id': 'call-1',
          'name': 'read_paragraphs',
        };
        const parallel = {
          'type': 'function_call',
          'id': 'call-parallel',
          'name': 'get_entity',
        };
        const second = {
          'type': 'function_call',
          'id': 'call-2',
          'name': 'find_facts',
        };
        final provider = FakeAskProvider([
          (
            200,
            events([
              {
                'event_type': 'interaction.created',
                'interaction': {'id': 'unused'},
              },
              start(0, thought),
              delta(0, {'type': 'thought_summary', 'content': summary}),
              delta(0, {
                'type': 'thought_signature',
                'signature': 'signature-1',
              }),
              stop(0),
              start(1, {...first, 'arguments': {}}),
              delta(1, {
                'type': 'arguments_delta',
                'arguments': '{"refs":["s1/p0001",',
              }),
              start(2, parallel),
              delta(2, {
                'type': 'arguments_delta',
                'arguments': '{"entity_id":"c001"}',
              }),
              stop(2),
              delta(1, {
                'type': 'arguments_delta',
                'arguments': '"s2/p0001"]}',
              }),
              stop(1),
              terminal('requires_action'),
            ]),
          ),
          (
            200,
            events([
              start(0, thought),
              delta(0, {
                'type': 'thought_signature',
                'signature': 'signature-2',
              }),
              stop(0),
              start(1, {
                ...second,
                'arguments': {'query': 'Mara'},
              }),
              stop(1),
              terminal('requires_action'),
            ]),
          ),
          (
            200,
            events([
              start(0, thought),
              delta(0, {
                'type': 'thought_signature',
                'signature': 'signature-3',
              }),
              stop(0),
              start(1, modelOutput),
              output(1, 'Mara [s1/p0001] '),
              output(1, '[s2/p0001] [page/1] [page/99].'),
              stop(1),
              terminal('completed'),
            ], done: true),
          ),
        ]);

        final text = <String>[];
        final lookups = <List<String>>[];
        final answer = await askGemini(
          provider.post,
          choice: neon,
          history: const [
            AskTurn(question: 'Earlier?', answer: 'Earlier answer.'),
          ],
          onText: text.add,
          onLookup: lookups.add,
        );
        expect(answer.status, 'answered');
        expect(answer.rounds, 3);
        expect(
          answer.text,
          allOf(contains('[s1/p0001]'), contains('[page/1]')),
        );
        expect(
          answer.text,
          isNot(anyOf(contains('[s2/p0001]'), contains('[page/99]'))),
        );
        expect(text, ['Mara [s1/p0001] ', '[s2/p0001] [page/1] [page/99].']);
        expect(lookups, [
          ['read_paragraphs', 'get_entity'],
          ['find_facts'],
        ]);
        expect(askUsageSummary(answer.usage), {
          'input_tokens': 30,
          'cached_tokens': 6,
          'output_tokens': 21,
          'rounds': [
            [10, 2, 7],
            [10, 2, 7],
            [10, 2, 7],
          ],
        });
        expect(answer.usage.last['input_tokens_details']['tool_use_tokens'], 1);
        expect(
          answer.usage.last['output_tokens_details']['reasoning_tokens'],
          4,
        );
        expect(answer.usage.last['total_tokens'], 17);

        for (final url in provider.urls) {
          expect(
            url.toString(),
            'https://generativelanguage.googleapis.com/v1/interactions',
          );
        }
        expect(provider.headers.first['x-goog-api-key'], key);
        expect(provider.headers.first['authorization'], isNull);
        final [initial, followUp, last] = provider.bodies;
        for (final request in provider.bodies) {
          expect(request['model'], 'gemini-4-neon');
          expect(request['store'], false);
          expect(request['stream'], true);
          expect(request['background'], false);
          expect(request, isNot(contains('previous_interaction_id')));
        }
        expect(initial['system_instruction'], startsWith('PROMPT'));
        expect(initial['generation_config'], {
          'thinking_level': 'xhigh',
          'tool_choice': 'auto',
        });
        expect(
          initial['tools'].first,
          allOf(containsPair('type', 'function'), contains('parameters')),
        );
        final base = initial['input'] as List;
        expect(base[0], {'type': 'user_input', 'content': 'Earlier?'});
        expect(base[1], {
          'type': 'model_output',
          'content': [
            {'type': 'text', 'text': 'Earlier answer.'},
          ],
        });
        expect(
          base[2]['content'],
          contains('[1] Mara looked out at the water.'),
        );
        final next = followUp['input'] as List;
        expect(next.take(3), base);
        expect(next[3], {
          ...thought,
          'signature': 'signature-1',
          'summary': [summary],
        });
        expect(next[4], {
          ...first,
          'arguments': {
            'refs': ['s1/p0001', 's2/p0001'],
          },
        });
        expect(next[5], {
          ...parallel,
          'arguments': {'entity_id': 'c001'},
        });
        expect(
          next[6],
          allOf(
            containsPair('type', 'function_result'),
            containsPair('call_id', 'call-1'),
            containsPair('name', 'read_paragraphs'),
          ),
        );
        expect(
          jsonDecode(next[6]['result'].single['text'])['result'],
          allOf(
            contains('Text of s1 paragraph 1.'),
            isNot(contains('Text of s2')),
          ),
        );
        expect(next[7]['call_id'], 'call-parallel');

        expect(last['generation_config'], {
          'thinking_level': 'xhigh',
          'tool_choice': 'none',
        });
        expect(last['tools'], initial['tools']);
        final finalInput = last['input'] as List;
        expect(finalInput.take(next.length), next);
        expect(finalInput[8], {...thought, 'signature': 'signature-2'});
        expect(finalInput[9], {
          ...second,
          'arguments': {'query': 'Mara'},
        });
        expect(finalInput[10]['call_id'], 'call-2');
        expect(jsonEncode(provider.bodies), isNot(contains(key)));
      },
    );

    test(
      'streams immediately, redacts across deltas and stops at completion',
      () async {
        final chunks = StreamController<String>();
        final first = Completer<String>();
        final deltas = <String>[];
        var closed = false;
        final pending = askGemini(
          (_, _, _) async =>
              AskHttpReply(200, chunks.stream, () => closed = true),
          onText: (text) {
            deltas.add(text);
            if (!first.isCompleted) first.complete(text);
          },
        );
        chunks.add(
          events([
            start(0, {'type': 'model_output'}),
            output(0, 'Answer AQ.test.'),
          ]),
        );
        expect(await first.future, 'Answer ');
        chunks.add(
          events([output(0, 'secret.'), stop(0), terminal('completed')]),
        );
        final answer = await pending;
        await chunks.close();

        expect(closed, isTrue);
        expect(deltas, ['Answer ', '[API key removed].']);
        expect(answer.text, 'Answer [API key removed].');
        expect(answer.usage.single['output_tokens'], 7);
      },
    );

    test('cancels even while waiting for HTTP headers', () async {
      final cancel = AskCancel();
      final lateReply = Completer<AskHttpReply>();
      final closed = Completer<void>();
      final pending = askGemini((_, _, _) => lateReply.future, cancel: cancel);
      cancel.cancel();
      expect((await pending).status, 'cancelled');
      lateReply.complete(
        AskHttpReply(200, const Stream.empty(), closed.complete),
      );
      await closed.future;
    });

    test('cancels during streaming and keeps available usage', () async {
      final cancel = AskCancel();
      final chunks = StreamController<String>();
      var closed = false;
      final pending = askGemini(
        (_, _, _) async =>
            AskHttpReply(200, chunks.stream, () => closed = true),
        cancel: cancel,
        onText: (_) => cancel.cancel(),
      );
      chunks.add(
        events([
          start(0, {'type': 'thought'}),
          {...stop(0), 'usage': usage},
          start(1, {'type': 'model_output'}),
          output(1, 'Partial answer'),
        ]),
      );
      final answer = await pending;
      await chunks.close();
      expect(answer.status, 'cancelled');
      expect(answer.usage.single['output_tokens'], 7);
      expect(closed, isTrue);
    });

    test('keeps text and usage when the interaction is incomplete', () async {
      final provider = FakeAskProvider([
        (
          200,
          events([
            start(0, {'type': 'model_output'}),
            output(0, 'Partial answer'),
            terminal('incomplete'),
          ]),
        ),
      ]);
      final answer = await askGemini(provider.post);
      expect(answer.status, 'incomplete');
      expect(answer.error?['category'], 'incomplete');
      expect(answer.text, 'Partial answer');
      expect(answer.usage.single['output_tokens'], 7);
    });

    test(
      'terminates malformed or unexpected tool calls without using the tool',
      () async {
        final tool = start(0, {
          'type': 'function_call',
          'id': 'call',
          'name': 'get_entity',
        });
        for (final (arguments, expected) in [
          ('{"bad', 'api_error'),
          ('{}', 'no_answer'),
        ]) {
          final provider = FakeAskProvider([
            (
              200,
              events([
                tool,
                delta(0, {'type': 'arguments_delta', 'arguments': arguments}),
                stop(0),
                terminal('requires_action'),
              ]),
            ),
          ]);
          final answer = await askGemini(
            provider.post,
            rounds: 1,
            onLookup: (_) => fail('Unexpected tool call'),
          );
          expect(answer.status, expected);
          expect(
            provider.bodies.single['generation_config']['tool_choice'],
            'none',
          );
        }
      },
    );

    test('classifies HTTP, SSE and interrupted-stream errors', () async {
      for (final (status, category, post) in <(String, String, AskHttpPost)>[
        (
          'api_error',
          'network',
          (_, _, _) async => throw const SocketException(key),
        ),
        (
          'api_error',
          'timeout',
          (_, _, _) async => throw TimeoutException(key),
        ),
        for (final (code, rpc, label) in [
          (403, 'PERMISSION_DENIED', 'permission_denied'),
          (429, 'RESOURCE_EXHAUSTED', 'rate_limit'),
        ])
          (
            'api_error',
            label,
            FakeAskProvider([
              (
                code,
                jsonEncode({
                  'error': {'status': rpc, 'message': 'Error $key'},
                }),
              ),
            ]).post,
          ),
        for (final (code, status, category) in [
          ('content_blocked', 'refusal', 'refusal'),
          ('gateway_timeout', 'api_error', 'timeout'),
          ('resource_exhausted', 'api_error', 'rate_limit'),
        ])
          (
            status,
            category,
            FakeAskProvider([
              (
                200,
                events([
                  {
                    'event_type': 'error',
                    'error': {'code': code, 'message': key},
                  },
                ]),
              ),
            ]).post,
          ),
        (
          'api_error',
          'network',
          FakeAskProvider([
            (
              200,
              events([
                start(0, {'type': 'model_output'}),
                output(0, 'Interrupted'),
                stop(0),
              ]),
            ),
          ]).post,
        ),
      ]) {
        final answer = await askGemini(post);
        expect(answer.status, status);
        expect(answer.error?['category'], category);
        expect('${answer.error}', isNot(contains(key)));
      }
    });
  });

  group('a question', () {
    test('looks things up, then answers with what it found', () async {
      final provider = FakeAskProvider([
        (
          200,
          sse([
            completed([
              {'type': 'reasoning', 'id': 'rs_1', 'encrypted_content': 'x'},
              functionCall('get_entity', {'entity_id': 'c001'}),
            ]),
          ]),
        ),
        (
          200,
          sse([
            {
              'type': 'response.output_item.added',
              'item': {'type': 'message', 'id': 'msg_1'},
            },
            {
              'type': 'response.output_text.delta',
              'item_id': 'msg_1',
              'delta': 'Mara is a dock clerk ',
            },
            {
              'type': 'response.output_text.delta',
              'item_id': 'msg_1',
              'delta': '[s1/p0001].',
            },
            completed([message('Mara is a dock clerk [s1/p0001].')]),
          ]),
        ),
      ]);
      final text = <String>[];
      final lookups = <List<String>>[];
      final answer = await ask(provider, text: text, lookups: lookups);

      expect(answer.status, 'answered');
      expect(answer.text, 'Mara is a dock clerk [s1/p0001].');
      expect(answer.rounds, 2);
      expect(answer.usage, hasLength(2));
      expect(text.join(), 'Mara is a dock clerk [s1/p0001].');
      expect(lookups, [
        ['get_entity'],
      ]);

      final first = provider.bodies[0];
      expect(first['model'], 'gpt-6.1-terra');
      expect(first['stream'], isTrue);
      expect(first['tool_choice'], 'auto');
      expect(first['reasoning'], {'effort': 'high'});
      final input = first['input'] as List;
      expect((input[0] as Map)['role'], 'system');
      expect((input[0] as Map)['content'], startsWith('PROMPT\n\nSTORY MAP'));
      expect((input.last as Map)['content'], contains(page.text));
      expect(
        (input.last as Map)['content'],
        endsWith('QUESTION:\nWho is Mara?'),
      );

      // The second carries the first's output back, and the lookup's answer.
      final second = provider.bodies[1]['input'] as List;
      expect(second.length, input.length + 3);
      expect((second[input.length] as Map)['type'], 'reasoning');
      expect((second[input.length + 1] as Map)['type'], 'function_call');
      final output = second.last as Map;
      expect(output['type'], 'function_call_output');
      expect(output['call_id'], 'call_1');
      expect(output['output'], contains('dock clerk'));
    });

    test('drops a citation of a paragraph it wasn\'t given', () async {
      final provider = FakeAskProvider([
        (
          200,
          sse([
            completed([
              message(
                'Mara works there [s1/p0001, s2/p0001]. Later [s9/p0003].',
              ),
            ]),
          ]),
        ),
      ]);
      final answer = await ask(provider);
      expect(answer.text, 'Mara works there [s1/p0001]. Later.');
    });

    test('words said before a lookup aren\'t shown as the answer', () async {
      final provider = FakeAskProvider([
        (
          200,
          sse([
            {
              'type': 'response.output_item.added',
              'item': {'type': 'message', 'id': 'c', 'phase': 'commentary'},
            },
            {
              'type': 'response.output_text.delta',
              'item_id': 'c',
              'delta': 'Let me check.',
            },
            completed([
              functionCall('find_facts', {'query': 'Mara'}),
            ]),
          ]),
        ),
        (
          200,
          sse([
            completed([message('Done.')]),
          ]),
        ),
      ]);
      final text = <String>[];
      var rounds = 0;
      await ask(provider, text: text, onRound: () => rounds++);
      expect(text, isNot(contains('Let me check.')));
      expect(rounds, 2);
    });

    test('the last request must answer', () async {
      final call = sse([
        completed([
          functionCall('find_facts', {'query': 'Mara'}),
        ]),
      ]);
      final provider = FakeAskProvider([(200, call), (200, call)]);
      final answer = await ask(provider, maxRounds: 2);
      expect(provider.bodies[0]['tool_choice'], 'auto');
      expect(provider.bodies[1]['tool_choice'], 'none');
      // Still sent, so the start of the request stays the same.
      expect(provider.bodies[1]['tools'], provider.bodies[0]['tools']);
      expect(answer.status, 'no_answer');
    });

    test('with nothing in the map, it answers from the page alone', () async {
      final provider = FakeAskProvider([
        (
          200,
          sse([
            completed([message('From the page [page].')]),
          ]),
        ),
      ]);
      final answer = await ask(
        provider,
        at: AskBoundary(
          reach: const AskReach(
            progress: StoryReadingProgress(0),
            limit: TextPosition(2, 0.5),
            page: page,
          ),
        ),
      );
      expect(answer.text, 'From the page [page].');
      expect(provider.bodies.single.containsKey('tools'), isFalse);
    });

    test('OpenAI is told to store nothing; DeepSeek isn\'t sent it', () async {
      Future<Map<String, dynamic>> bodyFor(StoryModelChoice choice) async {
        final provider = FakeAskProvider([
          (
            200,
            sse([
              completed([message('Hi.')]),
            ]),
          ),
        ]);
        await ask(provider, choice: choice);
        return provider.bodies.single;
      }

      final openai = await bodyFor(StoryModelChoice.gpt61Sol);
      expect(openai['store'], isFalse);
      expect(openai['include'], ['reasoning.encrypted_content']);
      final deepseek = await bodyFor(StoryModelChoice.deepseekFlash);
      expect(deepseek.containsKey('store'), isFalse);
      expect(deepseek.containsKey('include'), isFalse);
    });

    test('goes to the provider\'s Responses API with the key', () async {
      final provider = FakeAskProvider([
        (
          200,
          sse([
            completed([message('Hi.')]),
          ]),
        ),
      ]);
      await ask(provider, choice: StoryModelChoice.deepseekFlash);
      expect(
        provider.urls.single.toString(),
        'https://api.deepseek.com/responses',
      );
      expect(provider.headers.single['authorization'], 'Bearer sk-secret');
    });
  });

  group('ends', () {
    Future<AskAnswer> one(int status, String body) =>
        ask(FakeAskProvider([(status, body)]));

    test('with the provider\'s refusal, without the key', () async {
      final answer = await one(
        401,
        jsonEncode({
          'error': {'message': 'Incorrect API key sk-secret'},
        }),
      );
      expect(answer.status, 'api_error');
      expect(answer.error!['category'], 'authentication');
      expect('${answer.error}', isNot(contains('sk-secret')));
    });

    test('when the reply stops before its last event', () async {
      final answer = await one(
        200,
        sse([
          {
            'type': 'response.output_text.delta',
            'item_id': 'm',
            'delta': 'Mara',
          },
        ]),
      );
      expect(answer.status, 'api_error');
      expect(answer.error!['category'], 'network');
    });

    test('cut off, keeping what it said', () async {
      final answer = await one(
        200,
        sse([
          completed([message('Mara is')], status: 'incomplete'),
        ]),
      );
      expect(answer.status, 'incomplete');
      expect(answer.text, 'Mara is');
    });

    test('failed, or refused', () async {
      expect(
        (await one(200, sse([completed([], status: 'failed')]))).status,
        'failed',
      );
      final refused = await one(
        200,
        sse([
          completed([
            {
              'type': 'message',
              'content': [
                {'type': 'refusal', 'refusal': 'No.'},
              ],
            },
          ]),
        ]),
      );
      expect(refused.status, 'refusal');
      expect(
        (await one(
          200,
          sse([
            {'type': 'error', 'message': 'bad sk-secret'},
          ]),
        )).error!['message'],
        'bad [API key removed]',
      );
    });

    test('with nothing said', () async {
      expect((await one(200, sse([completed([])]))).status, 'empty_output');
    });

    test('when the reader stops it', () async {
      final cancel = AskCancel();
      final controller = StreamController<String>();
      final answer = askStory(
        boundary: boundary,
        question: 'Who?',
        prompt: 'P',
        model: StoryModelChoice.gpt61Terra,
        effort: null,
        apiKey: 'k',
        cancel: cancel,
        post: (url, headers, body) async =>
            AskHttpReply(200, controller.stream, () => controller.close()),
      );
      controller.add(
        sse([
          {'type': 'response.output_text.delta', 'item_id': 'm', 'delta': 'M'},
        ]),
      );
      await Future<void>.delayed(Duration.zero);
      cancel.cancel();
      expect((await answer).status, 'cancelled');
    });
  });

  testWidgets('gives up on a reply that goes quiet', (tester) async {
    final body = StreamController<String>();
    var closed = false;
    AskAnswer? answer;
    unawaited(
      askStory(
        boundary: boundary,
        question: 'Who?',
        prompt: 'P',
        model: StoryModelChoice.gpt61Terra,
        effort: null,
        apiKey: 'k',
        post: (url, headers, sent) async => AskHttpReply(200, body.stream, () {
          if (closed) return;
          closed = true;
          unawaited(body.close());
        }),
      ).then((value) => answer = value),
    );
    await tester.pump();
    body.add(
      sse([
        {'type': 'response.output_text.delta', 'item_id': 'm', 'delta': 'M'},
      ]),
    );
    // Words keep it going...
    await tester.pump(askIdleTimeout - const Duration(seconds: 1));
    expect(answer, isNull);
    body.add(
      sse([
        {'type': 'response.output_text.delta', 'item_id': 'm', 'delta': 'a'},
      ]),
    );
    await tester.pump(askIdleTimeout - const Duration(seconds: 1));
    expect(answer, isNull);
    // ...and silence ends it.
    await tester.pump(const Duration(seconds: 2));
    expect(answer!.status, 'api_error');
    expect(answer!.error!['category'], 'timeout');
  });

  group('recent pages', () {
    test('go numbered a line at a time, for citing as [page/N]', () async {
      final provider = FakeAskProvider([
        (
          200,
          sse([
            completed([message('At the water [page/1] [page/2].')]),
          ]),
        ),
      ]);
      const twoLines = AskPage(
        'Mara looked out at the water.\n\n  The tide was in.',
        TextPosition(2, 0.5),
      );
      final answer = await ask(
        provider,
        at: boundaryAt(
          model,
          all,
          finished: 1,
          page: twoLines,
          limit: const TextPosition(2, 0.5),
        ),
      );
      final input = provider.bodies.single['input'] as List;
      final sent = (input.last as Map)['content'] as String;
      expect(
        sent,
        contains('[1] Mara looked out at the water.\n[2] The tide was in.\n'),
      );
      expect(sent, contains('[page/N]'));
      expect(answer.text, 'At the water [page/1] [page/2].');
    });

    test('a line that wasn\'t sent is taken out of the answer', () async {
      final provider = FakeAskProvider([
        (
          200,
          sse([
            completed([message('At the water [page/1] [page/2].')]),
          ]),
        ),
      ]);
      final answer = await ask(provider);
      expect(answer.text, 'At the water [page/1].');
    });
  });

  group('history', () {
    AskTurn turn(String question) =>
        AskTurn(question: question, answer: 'A to $question');

    test(
      'the whole conversation goes before the new question, in order',
      () async {
        final provider = FakeAskProvider([
          (
            200,
            sse([
              completed([message('Hi.')]),
            ]),
          ),
        ]);
        // More than any old limit, and asked wherever the reader was then.
        await ask(
          provider,
          history: [for (var i = 0; i < 15; i++) turn('q$i')],
        );
        final input = provider.bodies.single['input'] as List;
        final turns = input.skip(1).toList();
        expect(turns, hasLength(31));
        expect((turns.first as Map)['content'], 'q0');
        expect((turns[1] as Map)['content'], 'A to q0');
        expect((turns[29] as Map)['content'], 'A to q14');
        expect((turns.last as Map)['role'], 'user');
        expect((turns.last as Map)['content'], contains('QUESTION:'));
      },
    );
  });

  group('usage', () {
    test('adds up the requests, counting what is missing as 0', () {
      expect(
        askUsageSummary([
          {
            'input_tokens': 1200,
            'input_tokens_details': {'cached_tokens': 0},
            'output_tokens': 40,
          },
          {
            'input_tokens': 1500,
            'input_tokens_details': {'cached_tokens': 1152},
            'output_tokens': 300,
          },
          {'input_tokens': 10},
        ]),
        {
          'input_tokens': 2710,
          'cached_tokens': 1152,
          'output_tokens': 340,
          'rounds': [
            [1200, 0, 40],
            [1500, 1152, 300],
            [10, 0, 0],
          ],
        },
      );
    });

    test('nothing used is all 0', () {
      expect(askUsageSummary(const []), {
        'input_tokens': 0,
        'cached_tokens': 0,
        'output_tokens': 0,
        'rounds': <Object>[],
      });
    });
  });

  // A model that asks for everything there is, with every id in the book,
  // must still be sent nothing the reader hasn't read.
  test('no request holds anything past the reader', () async {
    final synthetic = generateSyntheticStoryModel(
      const SyntheticStoryModelSpec(
        seed: 5,
        sections: 10,
        characters: 40,
        records: 400,
      ),
    ).model;
    final everything = paragraphsOf(
      synthetic.sections,
      textOf: (section, number) => 'Quote ${syntheticTag(section.order)}',
    );
    for (final (finished, read) in [(0, 30), (3, 0), (4, 120), (9, 299)]) {
      final at = boundaryAt(
        synthetic,
        everything,
        finished: finished,
        paragraphsRead: read,
      );
      var call = 0;
      Map<String, dynamic> next(String name, Map<String, dynamic> args) =>
          functionCall(name, args, callId: 'call_${call++}');
      final provider = FakeAskProvider([
        (
          200,
          sse([
            completed([
              for (final id in synthetic.entities.keys)
                next('get_entity', {'entity_id': id}),
              for (final section in synthetic.sections) ...[
                next('get_chapter', {'section_id': section.id}),
                next('find_facts', {
                  'query': '${syntheticTag(section.order)} quote',
                }),
                next('read_paragraphs', {
                  'refs': [
                    for (final n in [0, 29, 30, 119, 120, 299])
                      '${section.id}/p${'$n'.padLeft(4, '0')}',
                  ],
                  'context': 3,
                }),
              ],
            ]),
          ]),
        ),
        (
          200,
          sse([
            completed([message('Done.')]),
          ]),
        ),
      ]);
      await ask(provider, at: at);
      // What the app put in: messages and lookups' answers. The model's own
      // calls go back as it wrote them, and it asked about later sections.
      final sent = [
        for (final body in provider.bodies)
          for (final item in (body['input'] as List).cast<Map>())
            if (item['type'] != 'function_call') ...stringsIn(item),
      ].expand(sectionTagsIn).toList();
      expect(sent, isNotEmpty);
      for (final order in sent) {
        expect(
          order,
          lessThanOrEqualTo(at.progress.shown),
          reason: 'at $finished+$read',
        );
      }
    }
  });
}
