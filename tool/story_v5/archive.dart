import 'dart:io';

import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

Json readArchive(File file) {
  final archive = readObject(file);
  final hash = archive.remove('sha256');
  require(
    archive['version'] == 5 && hash == jsonHash(archive),
    'Invalid V5 archive',
  );
  return archive;
}
