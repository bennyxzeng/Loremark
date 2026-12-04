import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:loremark/story_update/story_api_client.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_model_choice.dart';
import 'package:loremark/story_update/story_run_folder.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_updater.dart';

import 'golden.dart';

const _apiKey = 'sk-secret-test-key';

String _responseBody(Object? output) => jsonEncode({
  'id': 'resp_1',
  'model': 'test-model',
  'status': 'completed',
  'output': [
    {
      'type': 'message',
      'content': [
        {'type': 'output_text', 'text': jsonEncode(output)},
      ],
    },
  ],
  'usage': {'input_tokens': 10, 'output_tokens': 20},
});

void main() {
  final golden = readValidationGolden();
  final chapter1Delta = (golden['first'] as JsonMap)['candidate'] as JsonMap;
  final chapter2Delta =
      (golden['cases'] as List).cast<JsonMap>().firstWhere(
            (item) => item['name'] == 'clean',
          )['candidate']
          as JsonMap;
  final prompt = File('assets/story_update/$updatePromptName')
      .readAsStringSync();
  final schemaText = File('assets/story_update/story_delta.schema.json')
      .readAsStringSync();

  late Directory temp;
  late String storePath;
  late String runsPath;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('story_runs_');
    storePath = '${temp.path}/store';
    runsPath = storyRunsPath(storePath);
  });
  tearDown(() => temp.deleteSync(recursive: true));

  StoryUpdateRequest request({
    String? section = 'section-002',
    bool checkQuotes = false,
    StoryModelChoice model = StoryModelChoice.deepseekFlash,
    StoryEffort effort = StoryEffort.high,
  }) => StoryUpdateRequest(
    epubPath: '$goldenDir/story.epub',
    storePath: storePath,
    runsPath: runsPath,
    model: model,
    effort: effort,
    checkQuotes: checkQuotes,
    prompt: prompt,
    schemaText: schemaText,
    sectionId: section,
  );

  Future<StoryUpdateOutcome> update(
    StoryUpdateRequest request,
    StoryHttpPost post,
  ) => StoryUpdater.run(request, bookId: 'book', apiKey: _apiKey, post: post);

  StoryHttpPost answering(Object? output) =>
      (url, headers, body) async =>
          StoryHttpResponse(200, _responseBody(output), requestId: 'req_1');

  List<Directory> runs() =>
      Directory(runsPath).listSync().whereType<Directory>().toList();

  /// The files under [folder], named with `/` on every platform.
  Set<String> filesIn(Directory folder) => {
    for (final file in folder.listSync(recursive: true).whereType<File>())
      p.split(p.relative(file.path, from: folder.path)).join('/'),
  };

  JsonMap readJson(Directory folder, String name) =>
      jsonDecode(File('${folder.path}/$name').readAsStringSync()) as JsonMap;

  /// The run of [sectionId]. Runs in the same second can't be told apart by age.
  Directory runOf(String sectionId) => runs().singleWhere(
    (run) =>
        (readJson(run, 'run.json')['source'] as JsonMap)['section_id'] ==
        sectionId,
  );

  group('Gemini update', () {
    const hydrogen = StoryModelChoice.gemini4Hydrogen;
    const neon = StoryModelChoice.gemini4Neon;

    test('each effort resolves to the REST enum for both Gemini models', () {
      for (final model in [hydrogen, neon]) {
        for (final (effort, expected) in [
          (StoryEffort.low, 'low'),
          (StoryEffort.medium, 'medium'),
          (StoryEffort.high, 'high'),
          (StoryEffort.xhigh, 'xhigh'),
          (StoryEffort.none, 'high'),
        ]) {
          final prepared = prepareStoryUpdate(
            request(model: model, effort: effort),
          )!;
          final config = jsonDecode(prepared.body)['generation_config'];
          expect(config, {'thinking_level': expected});
        }
      }
    });

    StoryHttpResponse response(
      Object delta, {
      StoryModelChoice model = hydrogen,
    }) {
      final json = jsonEncode(delta);
      return StoryHttpResponse(
        200,
        jsonEncode({
          'id': 'gemini-response',
          'object': 'interaction',
          'model': model.id,
          'status': 'completed',
          'steps': [
            {'type': 'thought', 'signature': 'internal $_apiKey'},
            {
              'type': 'model_output',
              'content': [
                {'type': 'text', 'text': json.substring(0, 12)},
                {'type': 'text', 'text': json.substring(12)},
              ],
            },
          ],
          'usage': {
            'total_input_tokens': 10,
            'total_cached_tokens': 2,
            'total_output_tokens': 20,
            'total_thought_tokens': 5,
            'total_tokens': 35,
          },
        }),
        requestId: 'request-$_apiKey',
      );
    }

    test('validates, checks quotes, merges and archives both models', () async {
      final start = await update(request(model: hydrogen, checkQuotes: true), (
        url,
        headers,
        body,
      ) async {
        expect(
          url.toString(),
          'https://generativelanguage.googleapis.com/v1/interactions',
        );
        expect(headers['x-goog-api-key'], _apiKey);
        expect(headers['authorization'], isNull);
        expect(body, isNot(contains(_apiKey)));
        final payload = jsonDecode(body) as JsonMap;
        expect(payload['model'], hydrogen.id);
        expect(payload['system_instruction'], prompt);
        expect(payload['store'], false);
        expect(payload['background'], false);
        expect(payload['stream'], false);
        expect(payload, isNot(contains('previous_interaction_id')));
        expect(payload['input'].single['type'], 'user_input');
        expect(payload['generation_config'], {'thinking_level': 'high'});
        expect(payload['response_format'], {
          'type': 'text',
          'mime_type': 'application/json',
          'schema': jsonDecode(schemaText),
        });
        return response(chapter1Delta);
      });
      expect(start.committed, isTrue, reason: '${start.issues}');
      final next = await update(
        request(section: null, model: neon, effort: StoryEffort.xhigh),
        (url, _, body) async {
          expect(url.path, '/v1/interactions');
          final payload = jsonDecode(body) as JsonMap;
          expect(payload['model'], neon.id);
          expect(payload['store'], false);
          expect(payload['generation_config'], {'thinking_level': 'xhigh'});
          expect(body, contains('PRIOR_STORY_MODEL (revision 1;'));
          expect(body, contains('Section ID: section-003'));
          return response(chapter2Delta, model: neon);
        },
      );
      expect(next.revision, 2, reason: '${next.issues}');
      expect(next.usage, containsPair('output_tokens', 25));
      expect(next.usage, containsPair('total_tokens', 35));
      expect(next.usage?['input_tokens_details']['cached_tokens'], 2);
      expect(next.usage?['output_tokens_details']['reasoning_tokens'], 5);
      final run = runOf('section-003');
      final sent = readJson(run, 'request.json');
      expect(sent['endpoint'], 'POST /interactions');
      expect(sent['base_url'], 'https://generativelanguage.googleapis.com/v1');
      expect(sent['store'], false);
      expect(readJson(run, 'delta.candidate.json'), chapter2Delta);
      expect(readJson(run, 'run.json')['response']['api_status'], 'completed');
      expect(
        readJson(run, 'run.json')['response']['request_id'],
        'request-[API key removed]',
      );
      for (final folder in runs()) {
        for (final file in folder.listSync(recursive: true).whereType<File>()) {
          expect(
            file.readAsStringSync(),
            isNot(contains(_apiKey)),
            reason: file.path,
          );
        }
      }
    });

    test('cancels before the reply and archives the cancellation', () async {
      final sent = Completer<void>();
      final reply = Completer<StoryHttpResponse>();
      final pending = update(request(model: hydrogen), (_, _, _) {
        sent.complete();
        return reply.future;
      });
      await sent.future;
      StoryUpdater.cancel('book');
      expect((await pending).status, 'cancelled');
      reply.complete(response(chapter1Delta));
      expect(readStoryModel(storePath), isNull);
      expect(readJson(runs().single, 'run.json')['status'], 'cancelled');
    });

    final failures = <(String, String, String, StoryHttpPost)>[
      (
        'network',
        'api_error',
        'network',
        (_, _, _) async => throw const SocketException(_apiKey),
      ),
      (
        'timeout',
        'api_error',
        'timeout',
        (_, _, _) async => throw TimeoutException(_apiKey),
      ),
      for (final (code, category) in [
        (400, 'authentication'),
        (403, 'permission_denied'),
        (429, 'rate_limit'),
        (504, 'timeout'),
      ])
        (
          'HTTP $code',
          'api_error',
          category,
          (_, _, _) async => StoryHttpResponse(
            code,
            jsonEncode({
              'error': {
                'message': 'Rejected $_apiKey',
                if (code == 400)
                  'details': [
                    {'reason': 'API_KEY_INVALID'},
                  ],
                if (code == 504) 'code': 'gateway_timeout',
              },
            }),
          ),
        ),
      for (final status in ['incomplete', 'requires_continuation'])
        (
          status,
          'incomplete',
          'incomplete',
          (_, _, _) async => StoryHttpResponse(
            200,
            jsonEncode({'status': status, 'steps': []}),
          ),
        ),
      (
        'blocked prompt',
        'refusal',
        'refusal',
        (_, _, _) async => StoryHttpResponse(
          400,
          jsonEncode({
            'error': {
              'code': 'https://example.test/errors/content-filtered',
              'status': 'INVALID_ARGUMENT',
              'message': _apiKey,
            },
          }).replaceFirst(_apiKey, r'\u0073' + _apiKey.substring(1)),
        ),
      ),
      (
        'unexpected function call',
        'failed',
        'response_failed',
        (_, _, _) async => const StoryHttpResponse(
          200,
          '{"status":"requires_action","steps":[]}',
        ),
      ),
      (
        'invalid delta',
        'schema_invalid',
        'schema',
        (_, _, _) async => response({'unexpected': true}),
      ),
    ];
    for (final (name, status, category, post) in failures) {
      test('classifies $name and keeps the store unchanged', () async {
        final result = await update(request(model: hydrogen), post);
        expect(result.status, status);
        if (status != 'schema_invalid') expect(result.category, category);
        expect(result.message, isNot(contains(_apiKey)));
        expect(readStoryModel(storePath), isNull);
        for (final file
            in runs().single.listSync(recursive: true).whereType<File>()) {
          expect(
            file.readAsStringSync(),
            isNot(contains(_apiKey)),
            reason: file.path,
          );
        }
        if (name == 'blocked prompt') {
          expect(
            readJson(runs().single, 'response.json')['error']['message'],
            '[API key removed]',
          );
        }
      });
    }
  });

  group('a successful update', () {
    test('keeps what the lab keeps', () async {
      final outcome = await update(request(), answering(chapter1Delta));
      expect(outcome.status, 'committed', reason: '${outcome.issues}');

      final run = runs().single;
      expect(filesIn(run), {
        'base_story_model.json',
        'chapter.json',
        'chapter.txt',
        'context.json',
        'delta.candidate.json',
        'delta.json',
        'id_map.json',
        'prompt.txt',
        'request.json',
        'response.json',
        'run.json',
        'schema.json',
        'story_model.after.json',
        'validation.json',
      });

      final record = readJson(run, 'run.json');
      expect(record['command'], 'update');
      expect(record['status'], 'committed');
      expect(record['exit_code'], 0);
      expect(record['commit_status'], 'committed');
      expect(record['finished_at'], isNotNull);
      expect(record['elapsed_seconds'], isA<num>());
      expect(record['quotes_checked'], isFalse);
      expect(record['base_revision'], isNull);
      expect(record['committed_revision'], containsPair('number', 1));
      final source = record['source'] as JsonMap;
      expect(source['section_id'], 'section-002');
      expect(source['section_order'], 2);
      expect(source['paragraph_count'], greaterThan(0));
      final requested = record['request'] as JsonMap;
      expect(requested['provider'], 'deepseek');
      expect(requested['base_url'], 'https://api.deepseek.com');
      expect(requested['reasoning_effort'], 'high');
      final response = record['response'] as JsonMap;
      expect(response['status'], 'completed');
      expect(response['api_status'], 'completed');
      expect(response['response_id'], 'resp_1');
      expect(response['request_id'], 'req_1');
      expect(response['http_status'], 200);
      expect(response['api_elapsed_seconds'], isA<num>());
      expect(response['usage'], {'input_tokens': 10, 'output_tokens': 20});
      final checked = record['validation'] as JsonMap;
      expect(checked['passed'], isTrue);
      expect(checked['validator_version'], isNotEmpty);

      // The reply, exactly as it came.
      expect(
        File('${run.path}/response.json').readAsStringSync(),
        _responseBody(chapter1Delta),
      );
      expect(readJson(run, 'delta.candidate.json'), chapter1Delta);
      expect(
        File('${run.path}/story_model.after.json').readAsBytesSync(),
        File('$storePath/story_model.json').readAsBytesSync(),
      );
      expect(File('${run.path}/prompt.txt').readAsStringSync(), prompt);

      // The same run the store says the revision came from.
      final name = run.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
      expect(record['run_id'], name);
      expect(Directory('$storePath/provenance/$name').existsSync(), isTrue);
    });

    test('keeps the text that was sent', () async {
      await update(request(), answering(chapter1Delta));
      final run = runs().single;
      final chapter = readJson(run, 'chapter.json');
      final paragraphs = (chapter['paragraphs'] as List).cast<JsonMap>();
      expect(
        File('${run.path}/chapter.txt').readAsStringSync(),
        paragraphs.map((p) => '[${p['id']}] ${p['text']}\n').join(),
      );
      // The same file the store keeps.
      final inputs = Directory('$storePath/inputs')
          .listSync()
          .whereType<File>();
      expect(
        File('${run.path}/chapter.json').readAsBytesSync(),
        inputs.single.readAsBytesSync(),
      );
    });

    test('keeps the request, with the schema in its own file', () async {
      await update(request(), answering(chapter1Delta));
      final run = runs().single;
      final record = readJson(run, 'request.json');
      expect(record['provider'], 'deepseek');
      expect(record['model'], StoryModelChoice.deepseekFlash.id);
      expect(record['reasoning'], {'effort': 'high'});
      expect((record['input'] as List).length, 2);
      final format = (record['text'] as JsonMap)['format'] as JsonMap;
      expect(format['schema_file'], 'schema.json');
      expect(format.containsKey('schema'), isFalse);
      expect(
        format['schema_sha256'],
        sha256OfJson(readJson(run, 'schema.json')),
      );
    });

    test('a later one keeps its exact base', () async {
      await update(request(), answering(chapter1Delta));
      final base = File('$storePath/story_model.json').readAsBytesSync();
      final model = jsonDecode(utf8.decode(base)) as JsonMap;
      final section = (model['processed_sections'] as List).single as JsonMap;

      final outcome = await update(
        request(section: null),
        answering(chapter2Delta),
      );
      expect(outcome.status, 'committed', reason: '${outcome.issues}');

      final run = runOf('section-003');
      expect(File('${run.path}/base_story_model.json').readAsBytesSync(), base);
      final record = readJson(run, 'run.json');
      final hashes = record['hashes'] as JsonMap;
      expect(hashes['base_sha256'], sha256OfBytes(base));
      expect(
        (record['base_revision'] as JsonMap)['sha256'],
        sha256OfBytes(base),
      );
      final name = (section['input_relative_path'] as String).split('/').last;
      expect(
        sha256OfBytes(File('${run.path}/base_inputs/$name').readAsBytesSync()),
        section['input_file_sha256'],
      );
    });

    test('keeps the quotes it put back to the book’s text', () async {
      await update(request(checkQuotes: true), answering(chapter1Delta));
      final slipped = jsonDecode(jsonEncode(chapter2Delta)) as JsonMap;
      final names = (slipped['new_records'] as JsonMap)['names'] as List;
      final evidence = (names[0] as JsonMap)['evidence'] as List;
      // The quote is in p0006.
      (evidence[0] as JsonMap)['paragraph_id'] = 'p0007';

      final outcome = await update(
        request(section: null, checkQuotes: true),
        answering(slipped),
      );
      expect(outcome.status, 'committed', reason: '${outcome.issues}');

      final run = runOf('section-003');
      expect(readJson(run, 'delta.candidate.json'), slipped);
      final kept = (readJson(run, 'delta.json')['new_records'] as JsonMap);
      expect(
        (((kept['names'] as List)[0] as JsonMap)['evidence'] as List)[0],
        containsPair('paragraph_id', 'p0006'),
      );
      final repairs = jsonDecode(
        File('${run.path}/quote_repairs.json').readAsStringSync(),
      ) as List;
      expect(repairs.single, {
        'path': 'new_records.names[0].evidence[0].paragraph_id',
        'from': 'p0007',
        'to': 'p0006',
        'reason': isA<String>(),
        'corrected_by': 'loremark-quote-repair',
        'corrected_at': isA<String>(),
      });
      final validation = readJson(run, 'run.json')['validation'] as JsonMap;
      expect(validation['quote_repair_count'], 1);
      expect(validation['quote_repair_version'], isNotEmpty);
      final issues = (readJson(run, 'validation.json')['issues'] as List)
          .cast<JsonMap>();
      expect(
        issues.where((i) => i['code'] == 'quote_repaired').single['severity'],
        'warning',
      );

      final runId = p.basename(run.path);
      final commit = jsonDecode(
        File('$storePath/provenance/$runId/commit.json').readAsStringSync(),
      ) as JsonMap;
      expect(commit['quote_repairs'], hasLength(1));
      expect(commit['manual_corrections'], isEmpty);
    });

    test('keeps no repairs when no quote needed one', () async {
      await update(request(), answering(chapter1Delta));
      final run = runs().single;
      expect(filesIn(run), isNot(contains('quote_repairs.json')));
      final validation = readJson(run, 'run.json')['validation'] as JsonMap;
      expect(validation['quote_repair_count'], 0);
    });
  });

  group('a failed update keeps what happened:', () {
    test('an answer of the wrong shape', () async {
      final bad = {
        ...chapter1Delta,
        'transitions': [
          {'nonsense': true},
        ],
      };
      final outcome = await update(request(), answering(bad));
      expect(outcome.status, 'schema_invalid');

      final run = runs().single;
      expect(filesIn(run), containsAll(['response.json', 'failure.json']));
      expect(filesIn(run), isNot(contains('delta.json')));
      expect(readJson(run, 'delta.candidate.json'), bad);
      final checks = readJson(run, 'validation.json');
      expect(checks['structure_valid'], isFalse);
      expect(checks['error_count'], greaterThan(0));
      expect(readJson(run, 'run.json')['status'], 'schema_invalid');
      expect(readJson(run, 'run.json')['exit_code'], 4);
      expect(readJson(run, 'run.json')['commit_status'], 'not_attempted');
      expect(Directory(storePath).existsSync(), isFalse);
    });

    test('an answer that fails its checks', () async {
      await update(request(checkQuotes: true), answering(chapter1Delta));
      final bad = jsonDecode(jsonEncode(chapter2Delta)) as JsonMap;
      final names = (bad['new_records'] as JsonMap)['names'] as List;
      final evidence = (names[0] as JsonMap)['evidence'] as List;
      (evidence[0] as JsonMap)['quote'] = 'Words that are not in the book';

      final outcome = await update(
        request(section: null, checkQuotes: true),
        answering(bad),
      );
      expect(outcome.status, 'validation_failed');

      final run = runOf('section-003');
      final issues = (readJson(run, 'validation.json')['issues'] as List)
          .cast<JsonMap>();
      final error = issues.singleWhere((i) => i['severity'] == 'error');
      expect(error['code'], 'quote_not_found');
      expect(error['path'], isNotEmpty);
      final failure = readJson(run, 'failure.json');
      expect(failure['status'], 'validation_failed');
      expect(failure['error'], {
        'category': 'validation',
        'message': '1 errors; see validation.json',
      });
      expect(failure['request_id'], 'req_1');
      expect(filesIn(run), isNot(contains('delta.json')));
      expect(filesIn(run), isNot(contains('story_model.after.json')));
    });

    test('an answer that isn’t JSON', () async {
      final outcome = await update(
        request(),
        (u, h, b) async => StoryHttpResponse(
          200,
          jsonEncode({
            'status': 'completed',
            'output': [
              {
                'type': 'message',
                'content': [
                  {'type': 'output_text', 'text': 'Not JSON at all'},
                ],
              },
            ],
          }),
        ),
      );
      expect(outcome.status, 'schema_invalid');
      final failure = readJson(runs().single, 'failure.json');
      expect(failure['output_text'], 'Not JSON at all');
      expect(filesIn(runs().single), isNot(contains('delta.candidate.json')));
    });

    test('a provider’s error page', () async {
      final outcome = await update(
        request(),
        (u, h, b) async => const StoryHttpResponse(503, '<html>Sorry</html>'),
      );
      expect(outcome.status, 'api_error');
      final run = runs().single;
      expect(
        File('${run.path}/response.txt').readAsStringSync(),
        contains('Sorry'),
      );
      expect(filesIn(run), isNot(contains('response.json')));
      final record = readJson(run, 'run.json');
      expect(record['status'], 'api_error');
      expect(record['exit_code'], 3);
      expect((record['response'] as JsonMap)['http_status'], 503);
      final error = readJson(run, 'failure.json')['error'] as JsonMap;
      expect(error['category'], 'server_error');
    });

    test('no reply at all', () async {
      await update(
        request(),
        (u, h, b) async => throw const SocketException('gone'),
      );
      final run = runs().single;
      expect(
        filesIn(run).where((name) => name.startsWith('response')),
        isEmpty,
      );
      expect(
        (readJson(run, 'failure.json')['error'] as JsonMap)['category'],
        'network',
      );
      final response = readJson(run, 'run.json')['response'] as JsonMap;
      expect(response['api_elapsed_seconds'], isA<num>());
      expect(response['http_status'], isNull);
    });

    test('cancelled while waiting for the provider', () async {
      final sent = Completer<void>();
      final outcome = update(request(), (url, headers, body) {
        sent.complete();
        return Completer<StoryHttpResponse>().future;
      });
      await sent.future;
      StoryUpdater.cancel('book');
      expect((await outcome).status, 'cancelled');

      final run = runs().single;
      expect(
        filesIn(run).where((name) => name.startsWith('response')),
        isEmpty,
      );
      final record = readJson(run, 'run.json');
      expect(record['status'], 'cancelled');
      expect(record['exit_code'], 130);
      expect(record['commit_status'], 'not_attempted');
      expect(
        (readJson(run, 'failure.json')['error'] as JsonMap)['category'],
        'cancelled',
      );
      expect(Directory(storePath).existsSync(), isFalse);
    });

    test('something unexpected', () async {
      final outcome = await update(
        request(),
        (u, h, b) async => throw StateError('Boom with $_apiKey in it'),
      );
      expect(outcome.status, 'input_error');
      expect(outcome.message, isNot(contains(_apiKey)));
      final run = runs().single;
      final record = readJson(run, 'run.json');
      expect(record['status'], 'internal_error');
      expect((record['error'] as JsonMap)['type'], 'StateError');
      expect(readJson(run, 'failure.json')['status'], 'internal_error');
      expect(
        File('${run.path}/run.json').readAsStringSync(),
        isNot(contains(_apiKey)),
      );
    });

    test('each try gets its own folder', () async {
      for (var i = 0; i < 2; i++) {
        await update(
          request(),
          (u, h, b) async => const StoryHttpResponse(503, ''),
        );
      }
      expect(runs(), hasLength(2));
    });
  });

  test(
    'a failed first update doesn’t stop a new store from starting',
    () async {
      final failed = await update(
        request(),
        (u, h, b) async => const StoryHttpResponse(503, ''),
      );
      expect(failed.committed, isFalse);
      expect(Directory(storePath).existsSync(), isFalse);

      final outcome = await update(request(), answering(chapter1Delta));
      expect(outcome.status, 'committed', reason: '${outcome.issues}');
      StoryStore(Directory(storePath)).load();
      expect(runs(), hasLength(2));
    },
  );

  group('the key', () {
    test('is never kept, even if a provider repeats it', () async {
      final outcome = await update(
        request(),
        (u, h, b) async => const StoryHttpResponse(
          401,
          '{"error":{"message":"Incorrect API key: $_apiKey"}}',
        ),
      );
      expect(outcome.category, 'authentication');
      expect(outcome.message, isNot(contains(_apiKey)));
      for (final file in Directory(
        runsPath,
      ).listSync(recursive: true).whereType<File>()) {
        expect(
          file.readAsStringSync(),
          isNot(contains(_apiKey)),
          reason: file.path,
        );
      }
    });

    test('is in no file after a success either', () async {
      await update(request(), answering(chapter1Delta));
      final files = [
        ...Directory(runsPath).listSync(recursive: true).whereType<File>(),
        ...Directory(storePath).listSync(recursive: true).whereType<File>(),
      ];
      expect(files, isNotEmpty);
      for (final file in files) {
        expect(
          file.readAsStringSync(),
          isNot(contains(_apiKey)),
          reason: file.path,
        );
      }
    });
  });

  group('when the folder can’t be written', () {
    test('before sending, nothing is sent', () async {
      File(runsPath).writeAsStringSync('In the way');
      var requests = 0;
      final outcome = await update(request(), (u, h, b) async {
        requests++;
        return StoryHttpResponse(200, _responseBody(chapter1Delta));
      });
      expect(outcome.status, 'input_error');
      expect(requests, 0);
    });

    test('after sending, the update still counts', () async {
      final outcome = await update(request(), (u, h, b) async {
        Directory(runsPath).deleteSync(recursive: true);
        File(runsPath).writeAsStringSync('In the way');
        return StoryHttpResponse(200, _responseBody(chapter1Delta));
      });
      expect(outcome.status, 'committed', reason: '${outcome.issues}');
      StoryStore(Directory(storePath)).load();
    });

    test('after a failed answer, the failure is still reported', () async {
      final outcome = await update(request(), (u, h, b) async {
        Directory(runsPath).deleteSync(recursive: true);
        File(runsPath).writeAsStringSync('In the way');
        return const StoryHttpResponse(503, '');
      });
      expect(outcome.status, 'api_error');
    });
  });

  test('a dry run is recorded as one', () {
    final prepared = prepareStoryUpdate(request())!;
    prepared.run!.finish('dry_run');
    final run = runs().single;
    // The same folder, whichever separator each path was written with.
    expect(p.normalize(run.path), p.normalize(prepared.run!.path));
    final record = readJson(run, 'run.json');
    expect(record['status'], 'dry_run');
    expect((record['request'] as JsonMap)['dry_run'], isTrue);
    expect(record['response'], isNull);
    expect(filesIn(run), contains('request.json'));
    expect(Directory(storePath).existsSync(), isFalse);
  });

  test('without a folder to keep it in, nothing is kept', () async {
    final outcome = await update(
      StoryUpdateRequest(
        epubPath: '$goldenDir/story.epub',
        storePath: storePath,
        model: StoryModelChoice.deepseekFlash,
        effort: StoryEffort.high,
        checkQuotes: false,
        prompt: prompt,
        schemaText: schemaText,
        sectionId: 'section-002',
      ),
      answering(chapter1Delta),
    );
    expect(outcome.status, 'committed', reason: '${outcome.issues}');
    expect(Directory(runsPath).existsSync(), isFalse);
  });
}
