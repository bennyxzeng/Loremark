import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_model/story_model.dart';
import 'package:loremark/story_model/story_snapshot.dart';
import 'package:loremark/story_update/story_api_client.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_model_choice.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_updater.dart';

const _usage = '''
dart run tool/story_update/offline.dart <command> --key=value ...
  list    --epub=...
  export  --epub=... --store=... --section=... --bundle=...
          [--previous=... --previous-epub=...]
  apply   (same arguments as export) --answer=...
  inspect --store=... [--at=v1.section-002] [--entity=c001] [--previous=...]
Only specify the previous store and EPUB for the first section of a sequel.
No network requests. Give only request.txt to the external reader.
''';

void main(List<String> args) {
  if (args.isEmpty || args.first == '--help') {
    stdout.write(_usage);
    return;
  }
  try {
    runOffline(args);
  } on Object catch (error) {
    stderr.writeln('Offline update failed: $error');
    exitCode = 1;
  }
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

void runOffline(List<String> args) {
  final command = args.first;
  final allowed = switch (command) {
    'list' => {'epub'},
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
    final book = openBook(need('epub'));
    stdout.writeln('${book.title} [${book.language}]');
    for (final s in book.sections) {
      try {
        final chapter = book.extract(s);
        stdout.writeln(
          '${s.sectionId} ${book.kindOf(s, chapter).name} '
          '${(chapter['paragraphs'] as List).length} paragraphs  ${s.title}',
        );
      } on StoryEpubError catch (error) {
        stdout.writeln('${s.sectionId} ${s.title}  ($error)');
      }
    }
    return;
  }
  final store = StoryStore(Directory(need('store')));
  final previous = options['previous'];
  if (command == 'inspect') {
    final state = store.load(allowSeries: true);
    if (previous != null) {
      final last = state.seed?.volumes.last;
      if (last == null) throw const FormatException('No previous volume.');
      final source = StoryStore(Directory(previous)).load(allowSeries: true);
      if (source.latestSha256 != last['source_sha256']) {
        stderr.writeln(
          'Warning: previous store differs from frozen ${last['key']}. History unchanged.',
        );
      }
    }
    _inspect(state, options['at'], options['entity']);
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
      stderr.writeln(
        'Warning: ${volume['key']} omits possible story sections: ${missing.join(', ')}',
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
    stdout.writeln(
      '${prepared.chapter['title']}  ${text.runes.length} characters '
      'including schema. Send only ${request.path}',
    );
    return;
  }

  // Rebuild from trusted inputs. Never take target paths, prompt, schema or
  // the base model from a response or an exported file.
  if (sha256OfBytes(manifest.readAsBytesSync()) != sha256OfBytes(metadata) ||
      request.readAsStringSync() != text) {
    throw const FormatException('Stale or modified bundle. Export again.');
  }
  final candidate = jsonDecode(File(need('answer')).readAsStringSync());
  final result = finishStoryUpdate(
    prepared,
    StoryCallResult('completed')..candidate = candidate,
  );
  for (final issue in result.issues) {
    stderr.writeln(issue);
  }
  if (!result.committed) {
    throw FormatException(
      '${result.status} ${result.message ?? ''}. Store unchanged.',
    );
  }
  stdout.writeln(
    'Committed ${result.sectionTitle}, revision ${result.revision}.',
  );
}

void _inspect(StoryStoreState state, String? at, String? entity) {
  final model = StoryModel.fromJson(state.model);
  final section = at == null ? model.sections.last : model.sectionById(at);
  if (section == null) throw FormatException('Unknown section $at');
  final snapshot = StorySnapshot(model, section);
  stdout.writeln('Through ${section.id} ${section.title}');
  for (final s in model.sections.where((s) => s.order <= section.order)) {
    stdout.writeln('${s.id} ${s.title}');
  }
  if (entity == null) {
    for (final item in snapshot.knownEntities) {
      stdout.writeln('${item.id} ${snapshot.displayName(item.id)}');
    }
    return;
  }
  if (snapshot.firstSeenOrder(entity) == null) {
    throw FormatException('No such entity at ${section.id}.');
  }
  final members = snapshot.membersOf(entity);
  for (final r in model.allRecords) {
    if (snapshot.isActive(r) && r.payload.entityIds.any(members.contains)) {
      stdout.writeln(
        '${r.id} [${r.learnedInSectionId}] ${snapshot.describe(r.payload)}',
      );
    }
  }
  for (final t in snapshot.transitionsOf(entity)) {
    stdout.writeln(
      '${t.id} [${t.learnedInSectionId}] ${snapshot.describeTransition(t)}',
    );
  }
}
