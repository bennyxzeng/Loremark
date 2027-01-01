import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v5/passage.dart';
import 'package:loremark/story_v5/series_model.dart';

import '../../tool/story_v5/chapters.dart';
import '../../tool/story_v5/files.dart';

void main() {
  const epub = '--epub=test/fixtures/story_update/story.epub';
  late Directory temp;
  late String out;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('chapters ');
    out = '${temp.path}/inputs';
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('list and export byte-compatible chapter inputs for V5', () {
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
    // Resuming a batch compares the exact input bytes, including key order.
    expect(
      File(path).readAsStringSync(),
      '{"schema_version":"4.0","section_id":"v2.section-001","paragraphs":'
      '{"p0001":"Prologue","p0002":"PROLOGUE-SENTINEL The river was quiet."}}',
    );
    final passage = Passage.split(chapter).single;
    expect(passage.id, 'v2.section-001.p0001-p0002');
    expect(passage.source, chapter['paragraphs']);
  });

  test('bonus chapters keep TOC numbers and omitted coverage', () {
    final archive = ZipDecoder().decodeBytes(
      File('test/fixtures/story_update/story.epub').readAsBytesSync(),
    );
    const nav = 'OEBPS/nav.xhtml';
    final toc = utf8
        .decode(archive.findFile(nav)!.content)
        .replaceFirst('Prologue', '书店特典')
        .replaceFirst('Chapter 3: Aftermath', 'Bonus chapter');
    archive.addFile(ArchiveFile.string(nav, toc));
    final book = File('${temp.path}/bonus.epub')
      ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    final args = ['--epub=${book.path}', '--volume=v2', '--out=$out'];
    final main = exportChapters(args);
    final bonus = exportChapters([...args, '--sections=1,section-005']);
    const included = ['v2.section-002', 'v2.section-003', 'v2.section-004'];
    const extras = ['v2.section-001', 'v2.section-005'];
    expect(rowsOf(main, 'chapters').map((c) => c['section_id']), included);
    expect(main['coverage']['partial'], isFalse);
    expect(main['coverage']['omitted_bonus'], extras);
    expect(rowsOf(bonus, 'chapters').map((c) => c['section_id']), extras);
    expect(bonus['coverage']['partial'], isTrue);
    expect(bonus['coverage']['omitted_main'], included);
  });

  test('a blocked main section prevents a partial export by default', () {
    final args = [
      '--epub=test/fixtures/story_update/blocked_later.epub',
      '--volume=v1',
      '--out=$out',
    ];
    expect(() => exportChapters(args), throwsFormatException);
    expect(Directory(out).existsSync(), isFalse);
    final partial = exportChapters([...args, '--sections=001']);
    expect(partial['coverage']['partial'], isTrue);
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
      [epub, '--volume=v1', '--out=$out', '--sections=002,002'],
      [epub, '--volume=v1', '--out=$out', '--sections=003,002'],
      [epub, '--unknown=1'],
    ]) {
      expect(() => exportChapters(bad), throwsFormatException);
    }
  });
}
