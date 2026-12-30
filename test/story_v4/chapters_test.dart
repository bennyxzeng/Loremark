import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';

import '../../tool/story_v4/chapters.dart';
import '../../tool/story_v4/series_bundle.dart' show runBundle;

void main() {
  const epub = '--epub=test/fixtures/story_update/story.epub';
  late Directory temp;
  late String out;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('chapters ');
    out = '${temp.path}/inputs';
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('list, export and feed a book chapter to the V4 request', () {
    final toc = rowsOf(exportChapters([epub]), 'sections');
    expect(temp.listSync(), isEmpty);
    final main = [
      for (final s in toc)
        if (s['main_text']) 'v2.${s['section_id']}',
    ];
    final args = [epub, '--volume=v2', '--out=$out'];
    final all = rowsOf(exportChapters(args), 'chapters');
    expect(all.map((c) => c['section_id']), main);
    final path = all.first['path'] as String;
    final chapter = readObject(File(path));
    expect(chapter.keys, ['schema_version', 'section_id', 'paragraphs']);
    expect(chapter['paragraphs'], hasLength(all.first['paragraphs']));
    expect(
      runBundle(['export', '--chapter=$path', '--out=${temp.path}/bundle']),
      containsPair('ok', true),
    );
  });

  test('exact sections, repeatable export and no replacement of an input', () {
    final args = [epub, '--volume=v1', '--out=$out', '--sections=003'];
    final path =
        rowsOf(exportChapters(args), 'chapters').single['path'] as String;
    expect(path, '$out/v1.section-003.json');
    exportChapters(args);
    expect(Directory(out).listSync(), hasLength(1));
    File(path).writeAsStringSync('{}');
    expect(
      () => exportChapters([...args.take(3), '--sections=002,003']),
      throwsFormatException,
    );
    expect(File(path).readAsStringSync(), '{}');
    expect(Directory(out).listSync(), hasLength(1));
    for (final bad in [
      [epub, '--volume=v1'],
      [epub, '--out=$out'],
      [epub, '--volume=first', '--out=$out'],
      [epub, '--volume=v1', '--out=$out', '--sections=999'],
      [epub, '--unknown=1'],
    ]) {
      expect(() => exportChapters(bad), throwsFormatException);
    }
  });
}
