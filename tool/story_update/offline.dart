import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_model/story_model.dart';
import 'package:loremark/story_model/story_snapshot.dart';
import 'package:loremark/story_update/story_api_client.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_model_choice.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_updater.dart';

import 'offline_store.dart';

const _usage = '''
dart run tool/story_update/offline.dart <command> [--json] --key=value ...
  list    --epub=...
  status  --epub=... --store=...
  pack    --epub=... --store=... --output=...zip
  export  --epub=... --store=... --section=... --bundle=...
          [--previous=... --previous-epub=...]
  apply   (same arguments as export) --answer=...
  inspect --store=... [--at=v1.section-002] [--entity=c001] [--previous=...]
Only specify the previous store and EPUB for the first section of a sequel.
No network requests. Give only request.txt to the external reader.
''';

void main(List<String> args) {
  final json = args.contains('--json');
  final result = runOffline(args, captureErrors: true);
  if (json) {
    stdout.writeln(jsonEncode(result));
  } else {
    for (final warning in result['warnings'] as List) {
      stderr.writeln('Warning: $warning');
    }
    for (final issue in result['issues'] as List) {
      stderr.writeln(
        "${issue['severity']} ${issue['code']} at ${issue['path']}: ${issue['message']}",
      );
    }
    if (result['ok'] == true) {
      _printResult(result);
    } else {
      stderr.writeln("Offline update failed: ${result['error']}");
    }
  }
  if (result['ok'] != true) exitCode = 1;
}

/// Preserve any validation diagnostics even if the command fails.
JsonMap runOffline(List<String> args, {bool captureErrors = false}) {
  final arguments = [...args]..remove('--json');
  final result = <String, dynamic>{
    'command': arguments.firstOrNull ?? '--help',
    'warnings': <String>[],
    'issues': <JsonMap>[],
  };
  try {
    _execute(arguments, result);
    result['ok'] = true;
  } on Object catch (error) {
    if (!captureErrors) rethrow;
    result['ok'] = false;
    result['error'] = error.toString();
  }
  return result;
}

StoryBook openBook(String path) => StoryBook.open(File(path).readAsBytesSync());

/// The provider enum is needed only by the existing request serializer.
/// No provider settings go into the bundle or the offline provenance.
StoryUpdateRequest offlineRequest(
  String epub,
  String store,
  String section, {
  bool checkQuotes = true,
}) => StoryUpdateRequest(
  epubPath: epub,
  storePath: store,
  sectionId: section,
  model: StoryModelChoice.gpt61Sol,
  effort: null,
  checkQuotes: checkQuotes,
  prompt: File('assets/story_update/$updatePromptName').readAsStringSync(),
  schemaText: File('assets/story_update/story_delta.schema.json')
      .readAsStringSync(),
);

void _execute(List<String> args, JsonMap result) {
  if (args.isEmpty || args.first == '--help') {
    result['usage'] = _usage;
    return;
  }
  final warnings = result['warnings'] as List<String>;
  final command = args.first;
  final allowed = switch (command) {
    'list' => {'epub'},
    'status' => {'epub', 'store'},
    'pack' => {'epub', 'store', 'output'},
    'export' || 'apply' => {
      'epub',
      'store',
      'section',
      'bundle',
      'previous',
      'previous-epub',
      if (command == 'apply') 'answer',
    },
    'inspect' => {'store', 'at', 'entity', 'previous'},
    _ => throw const FormatException(_usage),
  };
  final options = <String, String>{};
  for (final arg in args.skip(1)) {
    final match = RegExp(r'^--([a-z-]+)=(.+)$').firstMatch(arg);
    if (match == null ||
        !allowed.contains(match[1]) ||
        options.containsKey(match[1])) {
      throw FormatException('Unexpected option $arg\n$_usage');
    }
    options[match[1]!] = match[2]!;
  }
  String need(String name) =>
      options[name] ?? (throw FormatException('Missing --$name\n$_usage'));

  if (command == 'list') {
    result.addAll(describeBook(openBook(need('epub'))));
    return;
  }
  final store = StoryStore(Directory(need('store')));
  if (command == 'status') {
    result.addAll(describeBook(openBook(need('epub')), store: store));
    return;
  }
  if (command == 'pack') {
    result.addAll(packStoryMap(store, need('epub'), File(need('output'))));
    return;
  }
  final previous = options['previous'];
  if (command == 'inspect') {
    final state = store.load(allowSeries: true);
    if (previous != null) {
      final last = state.seed?.volumes.last;
      if (last == null) throw const FormatException('No previous volume.');
      final source = StoryStore(Directory(previous)).load(allowSeries: true);
      if (source.latestSha256 != last['source_sha256']) {
        warnings.add(
          'previous store differs from frozen ${last['key']}. History unchanged.',
        );
      }
    }
    result.addAll(_inspect(state, options['at'], options['entity']));
    return;
  }

  if ((previous == null) != (options['previous-epub'] == null)) {
    throw const FormatException('Supply both --previous and --previous-epub.');
  }
  final seed = previous == null
      ? null
      : freezePreviousVolume(
          StoryStore(Directory(previous)),
          openBook(need('previous-epub')),
        );
  final prepared = prepareStoryUpdate(
    offlineRequest(need('epub'), store.root.path, need('section')),
    offline: true,
    previous: seed,
  );
  if (prepared == null) throw const FormatException('Nothing to update.');
  for (final volume in prepared.state.seed?.volumes ?? const <JsonMap>[]) {
    final missing = volume['missing_story_sections'] as List;
    if (missing.isNotEmpty) {
      warnings.add(
        '${volume['key']} omits possible story sections: ${missing.join(', ')}',
      );
    }
  }
  final bundle = Directory(need('bundle'));
  final request = File('${bundle.path}/request.txt');
  final manifest = File('${bundle.path}/manifest.json');
  final body = jsonDecode(prepared.body) as JsonMap;
  final messages = (body['input'] as List).cast<JsonMap>();
  final text = [
    messages.first['content'],
    'OUTPUT FORMAT',
    'Return a single JSON object matching this JSON Schema exactly. '
        'No Markdown or commentary. Save it as answer.json if possible.',
    prepared.request.schemaText,
    messages.last['content'],
  ].join('\n\n');
  final metadata = storyJsonBytes({
    'version': 1,
    'epub_sha256': prepared.chapter['book_sha256'],
    'section_id': prepared.chapter['section_id'],
    'request_sha256': sha256OfBytes(utf8.encode(text)),
    'check_quotes': prepared.request.checkQuotes,
    ...prepared.hashes,
  });
  result['section_id'] = prepared.chapter['section_id'];
  result['title'] = prepared.chapter['title'];
  if (command == 'export') {
    for (final directory in [
      store.root,
      if (previous != null) Directory(previous),
    ]) {
      if (bundle.absolute.uri.normalizePath().toString().startsWith(
        directory.absolute.uri.normalizePath().toString(),
      )) {
        throw const FormatException('Keep the bundle outside both stores.');
      }
    }
    if (bundle.existsSync() && bundle.listSync().isNotEmpty) {
      throw const FormatException('Choose a new or empty bundle directory.');
    }
    bundle.createSync(recursive: true);
    request.writeAsStringSync(text);
    manifest.writeAsBytesSync(metadata);
    result['request'] = request.path;
    result['manifest'] = manifest.path;
    result['characters'] = text.runes.length;
    return;
  }

  // Rebuild from trusted inputs. Never take target paths, prompt, schema or
  // the base model from a response or an exported file.
  if (sha256OfBytes(manifest.readAsBytesSync()) != sha256OfBytes(metadata) ||
      request.readAsStringSync() != text) {
    throw const FormatException('Stale or modified bundle. Export again.');
  }
  final candidate = jsonDecode(File(need('answer')).readAsStringSync());
  final outcome = finishStoryUpdate(
    prepared,
    StoryCallResult('completed')..candidate = candidate,
  );
  result['status'] = outcome.status;
  result['issues'] = [
    for (final issue in outcome.issues)
      {
        'severity': issue.severity,
        'code': issue.code,
        'path': issue.path,
        'message': issue.message,
        if (issue.recordId != null) 'record_id': issue.recordId,
      },
  ];
  if (!outcome.committed) {
    throw FormatException(
      '${outcome.status} ${outcome.message ?? ''}. Store unchanged.',
    );
  }
  result['revision'] = outcome.revision;
}

JsonMap _inspect(StoryStoreState state, String? at, String? entity) {
  final model = StoryModel.fromJson(state.model);
  final section = at == null ? model.sections.last : model.sectionById(at);
  if (section == null) throw FormatException('Unknown section $at');
  final snapshot = StorySnapshot(model, section);
  final through = {
    'at': section.id,
    'title': section.title,
    'sections': [
      for (final s in model.sections.where((s) => s.order <= section.order))
        {'section_id': s.id, 'title': s.title},
    ],
  };
  if (entity == null) {
    return {
      ...through,
      'entities': [
        for (final item in snapshot.knownEntities)
          {'id': item.id, 'name': snapshot.displayName(item.id)},
      ],
    };
  }
  if (snapshot.firstSeenOrder(entity) == null) {
    throw FormatException('No such entity at ${section.id}.');
  }
  final members = snapshot.membersOf(entity);
  return {
    ...through,
    'entity': entity,
    'records': [
      for (final r in model.allRecords)
        if (snapshot.isActive(r) && r.payload.entityIds.any(members.contains))
          {
            'id': r.id,
            'section_id': r.learnedInSectionId,
            'description': snapshot.describe(r.payload),
          },
    ],
    'transitions': [
      for (final t in snapshot.transitionsOf(entity))
        {
          'id': t.id,
          'section_id': t.learnedInSectionId,
          'description': snapshot.describeTransition(t),
        },
    ],
  };
}

void _printResult(JsonMap r) {
  switch (r['command']) {
    case 'list':
    case 'status':
      stdout.writeln("${r['title']} [${r['language']}]");
      final status = r['command'] == 'status';
      if (status) {
        stdout.writeln(
          "Revision ${r['revision']}, ${r['processed_count']} sections in this volume. "
          "Main text: ${r['processed_story_count']}/${r['story_count']}. "
          "Next: ${r['next_section_id'] ?? 'none'}${r['next_blocked'] ? ' (blocked)' : ''}",
        );
        stdout.writeln(
          "Entities: ${r['entity_counts']}, records: ${r['record_count']}",
        );
      }
      for (final s in r['sections']) {
        final progress = status ? "${s['status']} " : '';
        final bonus = s['bonus'] ? ' (bonus)' : '';
        final detail = s['problem'] ?? "${s['paragraph_count']} paragraphs";
        stdout.writeln(
          "${s['section_id']} $progress${s['kind']}$bonus $detail  ${s['title']}",
        );
      }
    case 'pack':
      stdout.writeln(
        "Verified ${r['output']} (${r['section_count']} sections, revision ${r['revision']}).",
      );
    case 'export':
      stdout.writeln(
        "${r['title']}  ${r['characters']} characters including schema. Send only ${r['request']}",
      );
    case 'apply':
      stdout.writeln("Committed ${r['title']}, revision ${r['revision']}.");
    case 'inspect':
      stdout.writeln("Through ${r['at']} ${r['title']}");
      for (final s in r['sections']) {
        stdout.writeln("${s['section_id']} ${s['title']}");
      }
      for (final e in r['entities'] ?? []) {
        stdout.writeln("${e['id']} ${e['name']}");
      }
      for (final key in ['records', 'transitions']) {
        for (final item in r[key] ?? []) {
          stdout.writeln(
            "${item['id']} [${item['section_id']}] ${item['description']}",
          );
        }
      }
    default:
      stdout.write(_usage);
  }
}
