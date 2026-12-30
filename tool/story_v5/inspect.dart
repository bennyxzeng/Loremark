import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/ledger.dart';

void main(List<String> args) {
  try {
    require(
      args.length == 3 || args.length == 4,
      'Usage: inspect.dart STORY.json v1.section-002 p0010 [E1|--source]',
    );
    final archive = readObject(File(args[0]));
    final hash = archive.remove('sha256');
    require(
      archive['version'] == 5 && hash == jsonHash(archive),
      'Invalid V5 archive',
    );
    final entries = rowsOf(archive, 'entries');
    final result = args.last == '--source'
        ? readSource(entries, args[1], args[2])
        : ReadingView.at(
            entries,
            args[1],
            args[2],
          ).snapshot(entity: args.length == 4 ? args.last : null);
    stdout.writeln(jsonEncode(result));
  } on Object catch (e) {
    stderr.writeln(e);
    exitCode = 1;
  }
}
