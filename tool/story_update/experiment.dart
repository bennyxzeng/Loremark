import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_update/story_api_client.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_seed.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_updater.dart';
import 'package:loremark/story_update/story_validation.dart';
import 'package:path/path.dart' as p;

import 'offline.dart';

const _usage = '''
dart run tool/story_update/experiment.dart <export|apply> [--json]
    --source=VOLUME_WORK --epub=BOOK --section=ID --output=NEW_WORK
    [--attributes=all]
Replay only committed sections before ID. Use a separate new output directory
per section and policy. For apply repeat the same options after writing a fresh
answer to NEW_WORK/bundles/ID/answer.json. No network requests.
''';

void main(List<String> args) {
  final result = runExperiment(args);
  if (args.contains('--json')) {
    stdout.writeln(jsonEncode(result));
  } else {
    stdout.writeln(
      result['usage'] ?? const JsonEncoder.withIndent('  ').convert(result),
    );
  }
  if (result['ok'] != true) exitCode = 1;
}

JsonMap runExperiment(List<String> args) {
  final arguments = [...args]..remove('--json');
  final command = arguments.firstOrNull ?? '--help';
  final result = <String, dynamic>{
    'command': command,
    'warnings': <String>[],
    'issues': <JsonMap>[],
  };
  try {
    if (command == '--help') {
      result['usage'] = _usage;
    } else if (command == 'export' || command == 'apply') {
      final options = offlineOptions(arguments.skip(1), {
        'source',
        'output',
        'epub',
        'section',
        'attributes',
      }, _usage);
      String need(String key) =>
          options[key] ?? (throw FormatException('Missing --$key\n$_usage'));
      _experiment(
        Directory(need('source')),
        Directory(need('output')),
        need('epub'),
        need('section'),
        allAttributes: options['attributes'] == 'all',
        export: command == 'export',
        result: result,
      );
    } else {
      throw const FormatException(_usage);
    }
    result['ok'] = true;
  } on Object catch (error) {
    result['ok'] = false;
    result['error'] = error.toString();
  }
  return result;
}

Directory _selectionDirectory(Directory source) {
  final progress = File('${source.path}/progress.json');
  final path = progress.existsSync()
      ? jsonDecode(progress.readAsStringSync())['selection']
      : null;
  final selection = Directory(
    path is String ? path : '${source.path}/selection',
  );
  if (!p.isWithin(
    source.resolveSymbolicLinksSync(),
    selection.resolveSymbolicLinksSync(),
  )) {
    throw const FormatException('Selection must be in the source volume.');
  }
  return selection;
}

({StorySeed? seed, Set<String> added, String? answerHash}) _opening(
  Directory source,
  StoryBook book,
  StorySeed? original,
  bool allAttributes,
  StoryStore store,
  String firstRun,
) {
  if (original?.selectedRecordIds == null) {
    if (allAttributes) {
      throw const FormatException('--attributes=all needs a selected sequel.');
    }
    return (seed: original, added: <String>{}, answerHash: null);
  }
  final frozen = StorySeed.fromJson(
    {...original!.data}
      ..remove('selection_id')
      ..remove('selected_record_ids'),
  );
  final opening = OfflineSelection(frozen, book, _selectionDirectory(source));
  final selected = opening.apply();
  final expanded = opening.apply(allAttributes: true);
  final commit = _provenance(store, firstRun, 'commit.json');
  final hashes = commit['hashes'] as JsonMap;
  final wasExpanded = hashes.containsKey(selectionAnswerHashKey);
  if (commit['run_id'] != firstRun ||
      hashes['seed_sha256'] != sha256OfBytes(storyJsonBytes(original.data)) ||
      (wasExpanded && hashes[selectionAnswerHashKey] != opening.answerHash) ||
      !jsonEquals((wasExpanded ? expanded : selected).data, original.data)) {
    throw const FormatException('Opening selection differs from the source.');
  }
  final seed = allAttributes ? expanded : selected;
  return (
    seed: seed,
    added: seed.selectedRecordIds!.difference(selected.selectedRecordIds!),
    answerHash: allAttributes ? opening.answerHash : null,
  );
}

/// Follow the verified parent chain, never directory order or section numbers.
/// Retain only the boundary snapshot and the run IDs needed for replay.
(List<String>, JsonMap?, String) _prefix(
  StoryStore store,
  StoryStoreState state,
  int count,
) {
  final runs = <String>[];
  JsonMap? boundary;
  var revision = state.model['revision'] as JsonMap;
  final through = (state.seed?.length ?? 0) + count;
  // Even at the opening itself, verify the original selection against the
  // first local commit. Never replay the target or any subsequent delta.
  while (revision['parent_snapshot_path'] != null) {
    final path = revision['parent_snapshot_path'];
    final bytes = File('${store.root.path}/$path').readAsBytesSync();
    if (sha256OfBytes(bytes) != revision['parent_sha256']) {
      throw const FormatException('Source snapshot changed.');
    }
    final local = jsonDecode(utf8.decode(bytes)) as JsonMap;
    revision = local['revision'] as JsonMap;
    if ((revision['number'] as int) <= through) {
      boundary ??= state.seed?.join(local) ?? local;
      runs.add(revision['source_run_id'] as String);
    }
  }
  return (
    runs.reversed.toList(),
    boundary,
    revision['source_run_id'] as String,
  );
}

JsonMap _provenance(StoryStore store, String run, String name) {
  final dir = '${store.root.path}/provenance/$run';
  final manifest = jsonDecode(File('$dir/manifest.json').readAsStringSync());
  final bytes = File('$dir/$name').readAsBytesSync();
  if (manifest['source_run_id'] != run ||
      manifest['files'][name] != sha256OfBytes(bytes)) {
    throw FormatException('Unverified history file: $name.');
  }
  return jsonDecode(utf8.decode(bytes)) as JsonMap;
}

void _experiment(
  Directory source,
  Directory output,
  String epub,
  String section, {
  required bool allAttributes,
  required bool export,
  required JsonMap result,
}) {
  final store = StoryStore(Directory('${source.path}/store'));
  final state = store.load(allowSeries: true);
  final book = openBook(epub);
  final inherited = state.seed?.length ?? 0;
  checkStoryContinues(state.model, book, inheritedSections: inherited);
  final local = (state.model['processed_sections'] as List)
      .cast<JsonMap>()
      .skip(inherited)
      .toList();
  final count = local.indexWhere((s) => s['section_id'] == section);
  if (count < 0) {
    throw const FormatException('Expected a committed section of this volume.');
  }

  final (runs, boundary, firstRun) = _prefix(store, state, count);
  final opening = _opening(
    source,
    book,
    state.seed,
    allAttributes,
    store,
    firstRun,
  );
  final work = _workspace(source, store.root, output, export);
  try {
    final path = '${work.path}/store';
    PreparedStoryUpdate prepare(int index) {
      final original = local[index];
      final id = original['section_id'] as String;
      final prepared = prepareStoryUpdate(
        offlineRequest(
          epub,
          path,
          id,
          checkQuotes: index == count || original['quotes_checked'] != false,
        ),
        offline: true,
        previous: index == 0 ? opening.seed : null,
      )!;
      if (index == 0 && opening.answerHash != null) {
        prepared.hashes[selectionAnswerHashKey] = opening.answerHash;
      }
      if (!jsonEquals(prepared.chapter, state.inputs[id])) {
        throw FormatException('Source text changed for $id.');
      }
      return prepared;
    }

    if (export) {
      for (var i = 0; i < count; i++) {
        final outcome = finishStoryUpdate(
          prepare(i),
          StoryCallResult('completed')
            ..candidate = _provenance(store, runs[i], 'delta.json'),
        );
        if (!outcome.committed) {
          throw FormatException(
            'Replay failed at ${local[i]['section_id']}: '
            '${outcome.status} ${outcome.message ?? ''} ${outcome.issues.take(5)}',
          );
        }
      }
    }
    final prepared = prepare(count);
    // Run IDs, timestamps and snapshot hashes are new. All story data,
    // including IDs, evidence and section order, must match the old boundary.
    if (boundary != null &&
        (!jsonEquals({
              ...prepared.state.model,
              'revision': boundary['revision'],
            }, boundary) ||
            !jsonEquals(prepared.state.seed?.data, opening.seed?.data))) {
      throw const FormatException('Experiment prefix differs from the source.');
    }

    final visible = prepared.visibleTargets ?? const <String>{};
    result['prefix_count'] = count;
    result['added_attributes'] = opening.added.intersection(visible).length;
    final relative = 'bundles/$section';
    final bundle = Directory('${work.path}/$relative');
    runOfflineChapter(
      prepared,
      bundle,
      result,
      answer: export ? null : File('${bundle.path}/answer.json'),
      allAttributes: allAttributes,
      experimentSourceHash: state.latestSha256!,
    );
    if (export) {
      _requireAbsent(output);
      work.renameSync(output.path);
      result['request'] = '${output.path}/$relative/request.txt';
      result['manifest'] = '${output.path}/$relative/manifest.json';
    }
  } finally {
    if (export && work.existsSync()) work.deleteSync(recursive: true);
  }
}

void _requireAbsent(Directory directory) {
  if (FileSystemEntity.typeSync(directory.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw const FormatException('Use a new experiment directory.');
  }
}

Directory _workspace(
  Directory source,
  Directory store,
  Directory output,
  bool export,
) {
  final roots = [
    source.resolveSymbolicLinksSync(),
    store.resolveSymbolicLinksSync(),
  ];
  void outside(String path) {
    if (roots.any((root) => p.equals(root, path) || p.isWithin(root, path))) {
      throw const FormatException('Keep the experiment outside its source.');
    }
  }

  if (export) {
    _requireAbsent(output);
    var existing = output.parent;
    while (!existing.existsSync()) {
      if (p.basename(existing.path) == '..') {
        throw const FormatException('Cannot resolve experiment parent.');
      }
      existing = existing.parent;
    }
    outside(existing.resolveSymbolicLinksSync());
    output.parent.createSync(recursive: true);
    outside(output.parent.resolveSymbolicLinksSync());
    return output.parent.createTempSync('.experiment-');
  }
  final path = output.resolveSymbolicLinksSync();
  outside(path);
  if (roots.any((root) => p.isWithin(path, root)) ||
      Link(output.path).existsSync() ||
      output
          .listSync(recursive: true, followLinks: false)
          .any((entry) => entry is Link)) {
    throw const FormatException(
      'Experiment must not contain its source or symbolic links.',
    );
  }
  return output;
}
