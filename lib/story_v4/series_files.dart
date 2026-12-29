import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'series_model.dart';

String storyPrompt(String stage) {
  for (final root in [
    Directory.current,
    File.fromUri(Platform.script).parent.parent.parent,
  ]) {
    final asset = File('${root.path}/assets/story_v4/update_${stage}_v4.txt');
    if (asset.existsSync()) return asset.readAsStringSync().trim();
  }
  throw FormatException('Missing V4 $stage prompt');
}

String jsonHash(Json value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

Json readObject(File file) {
  final value = jsonDecode(file.readAsStringSync());
  if (value is Json) return value;
  throw FormatException('Expected JSON object in ${file.path}');
}

/// Publish only complete archives. No mutation of existing source or log.
void writeArchive(File file, Json archive) {
  file.parent.createSync(recursive: true);
  final lock = File('${file.path}.lock').openSync(mode: FileMode.append);
  try {
    lock.lockSync();
    require(!file.existsSync(), 'Archive already exists at ${file.path}');
    final dir = file.parent.createTempSync('.timeline-');
    try {
      File('${dir.path}/archive')
        ..writeAsStringSync(jsonEncode(archive), flush: true)
        ..renameSync(file.path);
    } finally {
      dir.deleteSync(recursive: true);
    }
  } finally {
    lock.closeSync();
  }
}

/// Verify before projecting any part of an archive, including old requests.
List<Json> checkedSections(Json file) {
  require(file['schema_version'] == timelineVersion, 'Expected a V4 timeline');
  final content = {...file};
  final hash = content.remove('sha256');
  require(hash == jsonHash(content), 'Timeline checksum mismatch');
  return rowsOf(content, 'sections');
}
