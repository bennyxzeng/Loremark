import 'dart:io';

import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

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
  final limit = paragraphNumber(at);
  final entries = <Json>[];
  final ids = <String>{};
  for (final entry in rowsOf(story, 'entries')) {
    final order = compareSeriesSections(entry['section'], section);
    if (order > 0) break;
    final source = (entry['paragraphs'] as Map).cast<String, String>();
    final here = order == 0 && source.containsKey(at);
    final complete = order < 0 || paragraphNumber(entry['last']) <= limit;
    if (complete) {
      entries.add(entry);
      ids.add('${entry['section']}.${entry['first']}-${entry['last']}');
    }
    if (!here) continue;
    final repairs = rowsOf(
      story,
      'repairs',
    ).where((row) => ids.contains(row['passage'])).toList();
    return (
      base: storyArchive(entries, repairs),
      pending: complete
          ? null
          : {
              'section_id': section,
              'paragraphs': {
                for (final row in source.entries)
                  if (paragraphNumber(row.key) <= limit) row.key: row.value,
              },
            },
    );
  }
  throw FormatException('Unprocessed reading position $section/$at');
}
