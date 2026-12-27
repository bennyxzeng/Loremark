import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_model/story_model.dart';
import 'package:loremark/story_model/story_snapshot.dart';
import 'package:loremark/story_update/story_api_client.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_model_choice.dart';
import 'package:loremark/story_update/story_seed.dart';
import 'package:loremark/story_update/story_selection.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_updater.dart';

import 'offline_store.dart';

const _usage = '''
dart run tool/story_update/offline.dart <command> [--json] --key=value ...
  list    --epub=...
  status  --epub=... --store=...
  pack    --epub=... --store=... --output=...zip
  select  --epub=... --store=... --previous=... --previous-epub=... --bundle=...
  export  --epub=... --store=... --section=... --bundle=...
          [--previous=... --previous-epub=... [--selection=... [--attributes=all]]]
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
  prompt: File('tool/story_update/$offlineUpdatePromptName').readAsStringSync(),
  schemaText: File('assets/story_update/story_delta.schema.json')
      .readAsStringSync(),
);

Map<String, String> offlineOptions(
  Iterable<String> args,
  Set<String> allowed,
  String usage,
) {
  final options = <String, String>{};
  for (final arg in args) {
    final match = RegExp(r'^--([a-z-]+)=(.+)$').firstMatch(arg);
    if (match == null ||
        !allowed.contains(match[1]) ||
        options.containsKey(match[1])) {
      throw FormatException('Unexpected option $arg\n$usage');
    }
    options[match[1]!] = match[2]!;
  }
  if (options.containsKey('attributes') && options['attributes'] != 'all') {
    throw const FormatException('Only --attributes=all is supported.');
  }
  return options;
}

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
    'select' || 'export' || 'apply' => {
      'epub',
      'store',
      if (command != 'select') ...{'section', 'selection', 'attributes'},
      'bundle',
      'previous',
      'previous-epub',
      if (command == 'apply') 'answer',
    },
    'inspect' => {'store', 'at', 'entity', 'previous'},
    _ => throw const FormatException(_usage),
  };
  final options = offlineOptions(args.skip(1), allowed, _usage);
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
  final selectionPath = options['selection'];
  final allAttributes = options['attributes'] == 'all';
  if (allAttributes && selectionPath == null) {
    throw const FormatException('--attributes=all requires --selection.');
  }
  final selecting = command == 'select' || selectionPath != null;
  if (selecting && previous == null) {
    throw const FormatException(
      'Selection requires --previous and --previous-epub.',
    );
  }
  final bundle = Directory(need('bundle'));
  final stores = [store.root, if (previous != null) Directory(previous)];
  String? selectionAnswerHash;
  var seed = previous == null
      ? null
      : freezePreviousVolume(
          StoryStore(Directory(previous)),
          openBook(need('previous-epub')),
        );
  if (selecting) {
    store.ensureNew();
    final book = openBook(need('epub'));
    final opening = OfflineSelection(
      seed!,
      book,
      selectionPath == null ? bundle : Directory(selectionPath),
    );
    final selection = opening.selection;
    result['selection_id'] = selection.id;
    result['candidate_count'] = selection.activeCount;
    if (command == 'select') {
      _warnMissing(seed, warnings);
      opening._bundle.export(stores, result);
      return;
    }
    seed = opening.apply(allAttributes: allAttributes);
    if (allAttributes) selectionAnswerHash = opening.answerHash;
    result['selected_count'] = seed.selectedRecordIds!.length;
  }
  final prepared = prepareStoryUpdate(
    offlineRequest(need('epub'), store.root.path, need('section')),
    offline: true,
    previous: seed,
  );
  if (prepared == null) throw const FormatException('Nothing to update.');
  if (selectionAnswerHash != null) {
    prepared.hashes[selectionAnswerHashKey] = selectionAnswerHash;
  }
  runOfflineChapter(
    prepared,
    bundle,
    result,
    previous: previous,
    answer: command == 'apply' ? File(need('answer')) : null,
    allAttributes: allAttributes,
  );
}

// Expanding all attributes can erase differences between opening answers.
// Bind the original choices in both the request manifest and commit hashes.
const selectionAnswerHashKey = 'selection_answer_sha256';

/// Reconstruct the exact opening request before reusing an answer, including
/// when a local experiment starts from a store's frozen history.
class OfflineSelection {
  OfflineSelection(StorySeed seed, StoryBook book, Directory directory) {
    seed.checkBook(book.sha256Hash, book.language);
    selection = StorySelection(
      seed,
      book.sha256Hash,
      File('assets/story_update/$selectionPromptName').readAsStringSync(),
    );
    _bundle = _Bundle(directory, selection.text, {
      'version': selectionRequestVersion,
      'selection_id': selection.id,
      'request_sha256': sha256OfBytes(utf8.encode(selection.text)),
      'epub_sha256': book.sha256Hash,
      'source_sha256': seed.volumes.last['source_sha256'],
    });
  }

  late final StorySelection selection;
  late final _Bundle _bundle;

  late final Object? _answer = _bundle.readAnswer(
    File('${_bundle.directory.path}/answer.json'),
  );

  String get answerHash => sha256OfJson(_answer);

  StorySeed apply({bool allAttributes = false}) =>
      selection.apply(_answer, allAttributes: allAttributes);
}

/// Export a prepared chapter or, if [answer] is supplied, verify and commit it.
void runOfflineChapter(
  PreparedStoryUpdate prepared,
  Directory bundle,
  JsonMap result, {
  String? previous,
  File? answer,
  bool allAttributes = false,
  String? experimentSourceHash,
}) {
  _warnMissing(prepared.state.seed, result['warnings'] as List<String>);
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
  final chapterBundle = _Bundle(bundle, text, {
    'version': 2,
    'epub_sha256': prepared.chapter['book_sha256'],
    'section_id': prepared.chapter['section_id'],
    'request_sha256': sha256OfBytes(utf8.encode(text)),
    'check_quotes': prepared.request.checkQuotes,
    if (allAttributes) 'attributes': 'all',
    'experiment_source_sha256': ?experimentSourceHash,
    ...prepared.hashes,
  });
  result['section_id'] = prepared.chapter['section_id'];
  result['title'] = prepared.chapter['title'];
  if (answer == null) {
    chapterBundle.export([
      Directory(prepared.request.storePath),
      if (previous != null) Directory(previous),
    ], result);
    return;
  }
  final candidate = chapterBundle.readAnswer(answer);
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

void _warnMissing(StorySeed? seed, List<String> warnings) {
  for (final volume in seed?.volumes ?? const <JsonMap>[]) {
    final missing = volume['missing_story_sections'] as List;
    if (missing.isNotEmpty) {
      warnings.add(
        '${volume['key']} omits possible story sections: ${missing.join(', ')}',
      );
    }
  }
}

/// Both kinds of request are rebuilt from trusted inputs before accepting an
/// answer. Neither paths nor the model come from the external reader.
class _Bundle {
  _Bundle(this.directory, this.text, this.metadata);

  final Directory directory;
  final String text;
  final JsonMap metadata;

  File get request => File('${directory.path}/request.txt');
  File get manifest => File('${directory.path}/manifest.json');
  List<int> get bytes => storyJsonBytes(metadata);

  void export(List<Directory> stores, JsonMap result) {
    for (final store in stores) {
      if (directory.absolute.uri.normalizePath().toString().startsWith(
        store.absolute.uri.normalizePath().toString(),
      )) {
        throw const FormatException('Keep the bundle outside both stores.');
      }
    }
    if (directory.existsSync() && directory.listSync().isNotEmpty) {
      throw const FormatException('Choose a new or empty bundle directory.');
    }
    directory.createSync(recursive: true);
    request.writeAsStringSync(text);
    manifest.writeAsBytesSync(bytes);
    result['request'] = request.path;
    result['manifest'] = manifest.path;
    result['characters'] = text.runes.length;
  }

  Object? readAnswer(File answer) {
    if (sha256OfBytes(manifest.readAsBytesSync()) != sha256OfBytes(bytes) ||
        request.readAsStringSync() != text) {
      throw FormatException(
        'Stale or modified bundle: ${directory.path}. Export again.',
      );
    }
    return jsonDecode(answer.readAsStringSync());
  }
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
        if (r.containsKey('selection_id')) {
          stdout.writeln(
            "Opening selection: ${r['selected_count']} records (${r['selection_id']})",
          );
        }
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
    case 'select':
      stdout.writeln(
        "${r['candidate_count']} active records, ${r['characters']} characters. Send only ${r['request']}",
      );
    case 'export':
      if (r.containsKey('selected_count')) {
        stdout.writeln(
          "Carrying ${r['selected_count']} of ${r['candidate_count']} active records in prompts.",
        );
      }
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
