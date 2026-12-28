import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'series_model.dart';

String textHash(String text) => sha256.convert(utf8.encode(text)).toString();

String jsonHash(Object value) => textHash(jsonEncode(value));

V3Json parseObject(String text, String source) {
  final value = jsonDecode(text);
  if (value is! V3Json) throw FormatException('Expected object in $source');
  return value;
}

V3Json readObject(File file, [String? expectedHash]) {
  final bytes = file.readAsBytesSync();
  if (expectedHash != null &&
      sha256.convert(bytes).toString() != expectedHash) {
    throw FormatException('SHA-256 mismatch in ${file.path}');
  }
  return parseObject(utf8.decode(bytes), file.path);
}

/// Flush the complete file before a same-filesystem rename. The caller holds
/// the series lock. Immutable objects can be reused after an interrupted write.
void writeSeriesFile(File file, String text, {bool immutable = false}) {
  if (immutable && file.existsSync()) {
    if (sha256.convert(file.readAsBytesSync()).toString() != textHash(text)) {
      throw FormatException(
        'Different contents at ${file.path}. Use a fresh bundle.',
      );
    }
    return;
  }
  file.parent.createSync(recursive: true);
  final dir = file.parent.createTempSync('.writing-');
  try {
    File('${dir.path}/new')
      ..writeAsStringSync(text, flush: true)
      ..renameSync(file.path);
  } finally {
    dir.deleteSync(recursive: true);
  }
}
