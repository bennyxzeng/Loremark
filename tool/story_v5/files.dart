import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:loremark/story_v5/series_model.dart';

String jsonHash(Json value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();

Json readObject(File file) {
  final value = jsonDecode(file.readAsStringSync());
  if (value is Json) return value;
  throw FormatException('Expected JSON object in ${file.path}');
}

/// Serialize competing prefix exports and never replace an existing file.
void writeArchive(File file, Json archive) {
  file.parent.createSync(recursive: true);
  final lock = File('${file.path}.lock').openSync(mode: FileMode.append);
  try {
    lock.lockSync();
    publishArchive(file, archive);
  } finally {
    lock.closeSync();
  }
}

/// Publish a complete JSON file in one rename.
void publishArchive(File file, Json archive) {
  require(!file.existsSync(), 'Archive already exists at ${file.path}');
  final dir = file.parent.createTempSync('.story-');
  try {
    File('${dir.path}/archive')
      ..writeAsStringSync(jsonEncode(archive), flush: true)
      ..renameSync(file.path);
  } finally {
    dir.deleteSync(recursive: true);
  }
}
