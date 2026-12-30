import 'dart:io';

import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/ledger.dart';

Json storyArchive(List<Json> entries, List<Json> repairs) {
  final content = <String, dynamic>{
    'version': 5,
    'entries': entries,
    'repairs': repairs,
  };
  return {...content, 'sha256': jsonHash(content)};
}

Json readArchive(File file) {
  final archive = readObject(file);
  final hash = archive.remove('sha256');
  require(
    archive['version'] == 5 && hash == jsonHash(archive),
    'Invalid V5 archive',
  );
  return archive;
}

/// Fork at a reader's exact position. Discard *every* annotation made with
/// access to later paragraphs, including names, IDs and correction messages.
/// The only remaining input is a prefix of at most one original passage.
({Json base, Json? pending}) readerPrefix(
  Json story,
  String section,
  String at,
) {
  final cut = readingCut(rowsOf(story, 'entries'), section, at);
  final ids = {
    for (final entry in cut.completed)
      '${entry['section']}.${entry['first']}-${entry['last']}',
  };
  final repairs = rowsOf(
    story,
    'repairs',
  ).where((row) => ids.contains(row['passage'])).toList();
  return (
    base: storyArchive(cut.completed, repairs),
    pending: cut.atEnd
        ? null
        : {'section_id': section, 'paragraphs': cut.current.source},
  );
}
