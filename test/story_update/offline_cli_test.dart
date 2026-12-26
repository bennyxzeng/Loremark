import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_import.dart';
import 'package:loremark/story_update/story_merge.dart';
import 'package:loremark/story_update/story_store.dart';

import '../../tool/story_update/offline.dart';
import 'golden.dart';

const _epub = '$goldenDir/story.epub';

void main() {
  late Directory root;
  late String store;
  late List<String> book;
  final golden = readValidationGolden();
  final first = golden['first']['candidate'];
  final second = (golden['cases'] as List).firstWhere(
    (c) => c['name'] == 'clean',
  )['candidate'];

  setUp(() {
    root = Directory.systemTemp.createTempSync('offline cli ');
    store = '${root.path}/store';
    book = ['--epub=$_epub', '--store=$store'];
  });
  tearDown(() => root.deleteSync(recursive: true));

  JsonMap cli(String command, List<String> args, {bool ok = true}) {
    final response = runOffline([
      command,
      ...args,
      '--json',
    ], captureErrors: true);
    final json = jsonDecode(jsonEncode(response)) as JsonMap;
    expect(json['ok'], ok, reason: json['error']);
    expect(json['command'], command);
    return json;
  }

  JsonMap commit(String id, Object answer) {
    final bundle = '${root.path}/$id';
    final args = [...book, '--section=$id', '--bundle=$bundle'];
    final exported = cli('export', args);
    expect(File(exported['request']).existsSync(), isTrue);
    final file = File('$bundle/answer.json')
      ..writeAsStringSync(jsonEncode(answer));
    return cli('apply', [...args, '--answer=${file.path}']);
  }

  test(
    'new, resumed and skipped sections follow this EPUB, not revision numbers',
    () {
      final initial = cli('status', book);
      expect(initial['story_count'], 5);
      expect(initial['next_section_id'], 'section-001');
      expect(Directory(store).existsSync(), isFalse);
      commit('section-002', first);
      final resumed = cli('status', book);
      expect(resumed['processed_story_count'], 1);
      expect(resumed['sections'][0]['status'], 'skipped');
      expect(resumed['sections'][1]['status'], 'processed');
      expect(resumed['next_section_id'], 'section-003');
      expect(resumed['entity_counts']['character'], greaterThan(0));
      expect(resumed['record_count'], greaterThan(0));
      final applied = commit('section-003', second);
      expect(applied['status'], 'committed');
      expect(applied['revision'], 2);
      expect(applied['issues'].first['severity'], 'warning');
      final seen = cli('inspect', ['--store=$store', '--at=section-002']);
      expect(seen['sections'], hasLength(1));
      final id = seen['entities'].first['id'];
      final details = cli('inspect', ['--store=$store', '--entity=$id']);
      expect(details['records'], isNotEmpty);
      expect(
        cli('status', [
          '--store=$store',
          '--epub=$goldenDir/no_toc.epub',
        ], ok: false)['error'],
        contains('EPUB'),
      );
    },
  );

  test(
    'validation errors carry structured diagnostics and leave the store new',
    () {
      final args = [
        ...book,
        '--section=section-001',
        '--bundle=${root.path}/bundle',
      ];
      cli('export', args);
      final file = File('${root.path}/bad.json')..writeAsStringSync('{}');
      final bad = cli('apply', [...args, '--answer=${file.path}'], ok: false);
      expect(bad['status'], 'schema_invalid');
      expect(bad['issues'].first, containsPair('severity', 'error'));
      expect(
        bad['issues'].first.keys,
        containsAll(['code', 'path', 'message']),
      );
      expect(cli('status', book)['revision'], 0);
      expect(cli('pack', book, ok: false)['error'], contains('--output'));
    },
  );

  test('an unreadable chapter is surfaced before advancing', () {
    book[0] = '--epub=$goldenDir/blocked_later.epub';
    commit('section-001', {
      'new_entities': [],
      'new_records': {for (final name in storyCollections) name: []},
      'transitions': [],
    });
    final status = cli('status', book);
    expect(status['next_section_id'], 'section-002');
    expect(status['next_blocked'], isTrue);
    expect(status['sections'][1]['problem'], isNotEmpty);
  });

  test(
    'bonus chapters keep their original classification and stay selectable',
    () {
      final archive = ZipDecoder().decodeBytes(File(_epub).readAsBytesSync());
      const nav = 'OEBPS/nav.xhtml';
      final toc = utf8
          .decode(archive.findFile(nav)!.content)
          .replaceFirst('Prologue', 'animate特典')
          .replaceFirst('Chapter 3: Aftermath', 'Bonus chapter');
      archive.addFile(ArchiveFile.string(nav, toc));
      final epub = File('${root.path}/特典.epub')
        ..writeAsBytesSync(ZipEncoder().encodeBytes(archive));
      book[0] = '--epub=${epub.path}';
      final sections = cli('list', [book.first])['sections'];
      expect(sections.first['kind'], 'story');
      expect(sections.first['bonus'], isTrue);
      expect(sections.last['main_text'], isFalse);
      final status = cli('status', book);
      expect(status['story_count'], 3);
      expect(status['next_section_id'], 'section-002');
    },
  );

  test('pack produces a resumable archive and protects the original data', () {
    commit('section-002', first);
    final zip = File('${root.path}/out/第一卷 Story Map.zip');
    final args = [...book, '--output=${zip.path}'];
    final before = StoryStore(Directory(store)).load().latestSha256;
    final packed = cli('pack', args);
    expect(packed['verified'], isTrue);
    expect(packed['model_sha256'], before);
    final target = '${root.path}/import';
    final staged = stageStoryImport(
      filePath: zip.path,
      epubPath: _epub,
      storePath: target,
    );
    expect(staged.viewOnly, isFalse);
    commitStoryImport(staged, target);
    expect(StoryStore(Directory(target)).load().latestSha256, before);
    final bytes = zip.readAsBytesSync();
    cli('pack', args, ok: false);
    expect(zip.readAsBytesSync(), bytes);
    cli('pack', [...book, '--output=$store/invalid.zip'], ok: false);
    cli('pack', [...book, '--output=$store.runs/invalid.zip'], ok: false);
    expect(Directory('$store.runs').existsSync(), isFalse);
    final other = '${root.path}/other.zip';
    cli('pack', [
      '--epub=$goldenDir/no_toc.epub',
      '--store=$store',
      '--output=$other',
    ], ok: false);
    expect(File(other).existsSync(), isFalse);
    book[1] = '--store=$target';
    expect(commit('section-003', second)['revision'], 2);
    expect(StoryStore(Directory(store)).load().latestSha256, before);
  });
}
