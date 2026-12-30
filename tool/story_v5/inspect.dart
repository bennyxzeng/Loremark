import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/ledger.dart';

import 'archive.dart';

void main(List<String> args) {
  try {
    require(
      args.length == 3 || args.length == 4,
      'Usage: inspect.dart STORY.json v1.section-002 p0010 [E1|--source|--prefix=NEW_DIR]',
    );
    final archive = readArchive(File(args[0]));
    if (args.length == 4 && args.last.startsWith('--prefix=')) {
      final dir = Directory(args.last.substring('--prefix='.length));
      require(
        dir.path.isNotEmpty &&
            FileSystemEntity.typeSync(dir.path, followLinks: false) ==
                FileSystemEntityType.notFound,
        'Prefix destination must be a new directory',
      );
      final fork = readerPrefix(archive, args[1], args[2]);
      dir.createSync(recursive: true);
      final root = dir.path;
      if (fork.pending case final input?) {
        writeArchive(File('$root/base.json'), fork.base);
        writeArchive(File('$root/inputs/${input['section_id']}.json'), input);
        stdout.writeln('Partial passage · base.json and inputs ready');
      } else {
        writeArchive(File('$root/story.json'), fork.base);
        stdout.writeln(
          'At passage end · story.json ready without a model call',
        );
      }
      return;
    }
    require(
      args.length == 3 ||
          args.last == '--source' ||
          RegExp(r'^E[1-9][0-9]*$').hasMatch(args.last),
      'Expected an entity ID or reading option',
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
