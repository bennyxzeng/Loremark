import 'dart:io';

import 'package:loremark/story_model/story_model.dart';
import 'package:loremark/story_update/story_archive.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_import.dart';
import 'package:loremark/story_update/story_run_folder.dart';
import 'package:loremark/story_update/story_section_kind.dart';
import 'package:loremark/story_update/story_store.dart';
import 'package:loremark/story_update/story_updater.dart';

// Preserve the app's classification. Some EPUBs mark even store-exclusive
// bonus stories as chapters. Offer a narrower default for a main-text run.
final _bonusTitle = RegExp(
  r'特典|^\s*(?:番外|bonus\b|extra (?:chapter|story)\b)',
  caseSensitive: false,
);

/// Keep the order and IDs of the EPUB, including unreadable and empty sections.
/// Only this volume's inputs determine progress, even when revision numbers
/// include earlier volumes.
JsonMap describeBook(StoryBook book, {StoryStore? store}) {
  StoryStoreState? state;
  if (store != null) {
    if (store.exists) {
      state = store.load(allowSeries: true);
      checkStoryContinues(
        state.model,
        book,
        inheritedSections: state.seed?.length ?? 0,
      );
    } else {
      if (File(store.root.path).existsSync()) {
        throw const StoryStoreError('Expected a store directory, got a file.');
      }
      store.ensureNew();
    }
  }
  final model = state == null ? null : StoryModel.fromJson(state.model);
  final last = model?.sections.last;
  final sections = <JsonMap>[];
  for (final section in book.sections) {
    JsonMap? chapter;
    String? problem;
    var empty = false;
    try {
      chapter = book.extract(section);
    } on StorySectionEmptyError catch (error) {
      empty = true;
      problem = error.message;
    } on StoryEpubError catch (error) {
      problem = error.message;
    }
    final kind = book.kindOf(section, chapter);
    final bonus = _bonusTitle.hasMatch(section.title);
    String progress;
    if (state?.inputs.containsKey(section.sectionId) ?? false) {
      progress = 'processed';
    } else if (empty) {
      progress = 'empty';
    } else if (last != null && section.order <= last.order) {
      progress = 'skipped';
    } else {
      progress = problem == null ? 'pending' : 'blocked';
    }
    sections.add({
      'section_id': section.sectionId,
      'title': section.title,
      'kind': kind.name,
      'bonus': bonus,
      'main_text': kind == StorySectionKind.story && !bonus && !empty,
      'paragraph_count': (chapter?['paragraphs'] as List?)?.length ?? 0,
      'status': progress,
      'problem': ?problem,
    });
  }
  final story = sections.where((s) => s['main_text'] == true);
  final next = story
      .where((s) => s['status'] == 'pending' || s['status'] == 'blocked')
      .firstOrNull;
  return {
    'title': book.title,
    'language': book.language,
    'epub_sha256': book.sha256Hash,
    'sections': sections,
    if (store != null) ...{
      'store': store.root.path,
      'series': state?.seed != null,
      if (state?.seed?.data['selection_id'] case final String selectionId) ...{
        'selection_id': selectionId,
        'selected_count': state!.seed!.selectedRecordIds!.length,
      },
      'revision': model?.revision ?? 0,
      'processed_count': state?.inputs.length ?? 0,
      'story_count': story.length,
      'processed_story_count': story
          .where((s) => s['status'] == 'processed')
          .length,
      'next_section_id': next?['section_id'],
      'next_blocked': next?['status'] == 'blocked',
      'entity_counts': {
        for (final kind in EntityKind.values)
          kind.name:
              model?.entities.values.where((e) => e.kind == kind).length ?? 0,
      },
      'record_count': model?.allRecords.length ?? 0,
    },
  };
}

/// Resolve existing directory aliases even when the output folder or the
/// sibling runs directory has not been created yet.
Uri _directoryUri(Directory directory) {
  var parent = directory.absolute;
  final missing = <String>[];
  while (!parent.existsSync() && parent.path != parent.parent.path) {
    missing.add(parent.uri.pathSegments.lastWhere((s) => s.isNotEmpty));
    parent = parent.parent;
  }
  final base = Directory(parent.resolveSymbolicLinksSync()).uri;
  return base.resolveUri(Uri(pathSegments: [...missing.reversed, '']));
}

/// Check the exact archive with the app's importer, in an isolated directory.
/// Staging against the source store would delete its .importing directory.
JsonMap packStoryMap(StoryStore store, String epub, File output) {
  final state = store.load(allowSeries: true);
  if (state.seed != null) {
    throw const StoryStoreError(
      'The app cannot import series (2.1) yet. Keep the full store including seed.json.',
    );
  }
  if (!output.path.toLowerCase().endsWith('.zip')) {
    throw const FormatException('Choose a new .zip output file.');
  }
  if (FileSystemEntity.typeSync(output.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw const FileSystemException(
      'Output already exists. Choose a new path.',
    );
  }
  final destination = _directoryUri(output.parent).toString();
  final runs = Directory(storyRunsPath(store.root.path));
  for (final directory in [store.root, runs]) {
    if (destination.startsWith(_directoryUri(directory).toString())) {
      throw const FormatException(
        'Keep the archive outside the store and runs.',
      );
    }
  }

  final bytes = buildStoryArchive(store.root.path)!;
  final temp = Directory.systemTemp.createTempSync('loremark-pack-');
  try {
    final archive = File('${temp.path}/map.zip')..writeAsBytesSync(bytes);
    final staged = stageStoryImport(
      filePath: archive.path,
      epubPath: epub,
      storePath: '${temp.path}/check',
    );
    final restored = File('${staged.path}/store/story_model.json');
    if (staged.viewOnly ||
        sha256OfBytes(restored.readAsBytesSync()) != state.latestSha256) {
      throw const StoryStoreError(
        'Archive does not match the full source store.',
      );
    }
    output.parent.createSync(recursive: true);
    output.createSync(exclusive: true);
    try {
      output.writeAsBytesSync(bytes, flush: true);
    } on FileSystemException {
      output.deleteSync();
      rethrow;
    }
    return {
      'output': output.path,
      'revision': staged.revision,
      'section_count': staged.sectionCount,
      'verified': true,
      'model_sha256': state.latestSha256,
    };
  } finally {
    temp.deleteSync(recursive: true);
  }
}
