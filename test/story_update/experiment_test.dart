import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_update/story_merge.dart';
import 'package:loremark/story_update/story_store.dart';

import '../../tool/story_update/experiment.dart';
import '../../tool/story_update/offline.dart';
import 'golden.dart';

const _epub = '$goldenDir/story.epub';
const _all = '--attributes=all';

Map<String, String> _files(String directory) => {
  for (final file in Directory(
    directory,
  ).listSync(recursive: true).whereType<File>())
    file.path: sha256OfBytes(file.readAsBytesSync()),
};

void main() {
  final golden = readValidationGolden();
  final first = golden['first']['candidate'];
  final second = (golden['cases'] as List).firstWhere(
    (item) => item['name'] == 'clean',
  )['candidate'];
  final empty = {
    'new_entities': [],
    'new_records': {for (final name in storyCollections) name: []},
    'transitions': [],
  };

  late Directory temp;
  late String source, a, b, epub;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('story experiment ');
    source = '${temp.path}/source';
    a = '${temp.path}/trials/A';
    b = '${temp.path}/trials/B';
    epub = _epub;
  });
  tearDown(() => temp.deleteSync(recursive: true));

  void commit(
    String work,
    String book,
    String id,
    Object candidate, [
    List<String> opening = const [],
  ]) {
    final bundle = '$work/bundles/$id';
    final args = [
      '--epub=$book',
      '--section=$id',
      '--store=$work/store',
      '--bundle=$bundle',
      ...opening,
    ];
    runOffline(['export', ...args]);
    File('$bundle/answer.json').writeAsStringSync(jsonEncode(candidate));
    runOffline(['apply', ...args, '--answer=$bundle/answer.json']);
  }

  JsonMap trial(
    String command,
    String section,
    String output, {
    bool all = false,
    bool ok = true,
  }) {
    final result = runExperiment([
      command,
      '--json',
      '--epub=$epub',
      '--source=$source',
      '--section=$section',
      '--output=$output',
      if (all) _all,
    ]);
    expect(result['ok'], ok, reason: jsonEncode(result));
    return result;
  }

  StoryStoreState load(String work) =>
      StoryStore(Directory('$work/store')).load(allowSeries: true);

  File answer(String work, String id) => File('$work/bundles/$id/answer.json');

  test('a single volume replays exactly up to the target, never its answer or later text', () {
    commit(source, epub, 'section-002', first);
    commit(source, epub, 'section-003', second);
    commit(source, epub, 'section-005', empty);
    final before = _files(source);
    const id = 'section-003';
    final result = trial('export', id, a);
    expect(result['prefix_count'], 1);
    expect(result['added_attributes'], 0);
    expect(load(a).inputs.keys, ['section-002']);
    expect(answer(a, id).existsSync(), isFalse);
    final request = File(result['request']).readAsStringSync();
    expect(request, File('$source/bundles/$id/request.txt').readAsStringSync());
    expect(result['characters'], request.runes.length);
    expect(request, isNot(contains('section-005')));
    expect(load(a).model['transitions'], isEmpty);
    trial('apply', id, a, ok: false);
    answer(a, id).writeAsStringSync('{}');
    expect(trial('apply', id, a, ok: false)['issues'], isNotEmpty);
    answer(a, id).writeAsStringSync(jsonEncode(empty));
    expect(trial('apply', id, a)['status'], 'committed');
    expect(load(a).inputs.keys, ['section-002', id]);
    expect(load(a).model['transitions'], isEmpty);
    trial('apply', id, a, ok: false);
    expect(_files(source), before);
    trial('export', 'section-005', b);
    expect(load(b).inputs.keys, ['section-002', id]);
    expect(load(b).model['transitions'], hasLength(4));
    expect(_files(source), before);
  });

  test('refuses uncommitted targets, overlaps, links, wrong books and stale requests', () {
    const id = 'section-002';
    commit(source, epub, id, first);
    final before = _files(source);
    trial('export', 'section-003', a, ok: false);
    trial('export', id, a, all: true, ok: false);
    trial('export', id, '$source/nested/work', ok: false);
    final link = Link('${temp.path}/link')..createSync(source);
    trial('export', id, '${link.path}/nested/work', ok: false);
    expect(Directory('$source/nested').existsSync(), isFalse);
    epub = '$goldenDir/no_toc.epub';
    trial('export', id, a, ok: false);
    epub = _epub;
    final result = trial('export', id, a);
    expect(result['prefix_count'], 0);
    trial('export', id, a, ok: false);
    final old = Link(answer(a, id).path)..createSync(answer(source, id).path);
    trial('apply', id, a, ok: false);
    old.deleteSync();
    answer(a, id).writeAsStringSync(jsonEncode(empty));
    final request = File(result['request']);
    final text = request.readAsStringSync();
    request.writeAsStringSync('$text ');
    trial('apply', id, a, ok: false);
    expect(Directory('$a/store').existsSync(), isFalse);
    request.writeAsStringSync(text);
    trial('apply', id, a);
    expect(_files(source), before);
  });

  test(
    'a linked source store cannot be used as the experiment destination',
    () {
      const id = 'section-002';
      commit(source, epub, id, first);
      final real = Directory('$source/store')
          .renameSync('${temp.path}/external');
      Link('$source/store').createSync(real.path);
      final before = _files(real.path);
      trial('export', id, '$source/store/nested/trial', ok: false);
      trial('export', id, '${real.path}/trial', ok: false);
      expect(Directory('${real.path}/nested').existsSync(), isFalse);
      trial('export', id, a);
      expect(_files(real.path), before);
    },
  );

  test('even a rehashed valid delta that diverges from the snapshot fails before publication', () {
    commit(source, epub, 'section-002', first);
    commit(source, epub, 'section-003', second);
    final revision = load(source).model['revision'];
    final parent = jsonDecode(
      File('$source/store/${revision['parent_snapshot_path']}')
          .readAsStringSync(),
    );
    final run = parent['revision']['source_run_id'];
    final path = '$source/store/provenance/$run';
    final bytes = storyJsonBytes(empty);
    File('$path/delta.json').writeAsBytesSync(bytes);
    trial('export', 'section-003', a, ok: false);
    final file = File('$path/manifest.json');
    final manifest = jsonDecode(file.readAsStringSync());
    manifest['files']['delta.json'] = sha256OfBytes(bytes);
    file.writeAsBytesSync(storyJsonBytes(manifest));
    final before = _files(source);
    final result = trial('export', 'section-003', a, ok: false);
    expect(result['error'], contains('prefix differs'));
    expect(Directory(a).existsSync(), isFalse);
    expect(_files(source), before);
  });

  test('apply is bound to the same source revision, even at the opening', () {
    const id = 'section-002';
    commit(source, epub, id, first);
    trial('export', id, a);
    answer(a, id).writeAsStringSync(jsonEncode(empty));
    commit(source, epub, 'section-003', second);
    final before = _files(source);
    final result = trial('apply', id, a, ok: false);
    expect(result['error'], contains('Stale or modified bundle'));
    expect(Directory('$a/store').existsSync(), isFalse);
    expect(_files(source), before);
  });

  String volume(int index) {
    final archive = ZipDecoder().decodeBytes(File(_epub).readAsBytesSync());
    const path = 'OEBPS/content.opf';
    final opf = utf8
        .decode(archive.findFile(path)!.content)
        .replaceFirst('Synthetic Story', 'Volume $index');
    archive.addFile(ArchiveFile.string(path, opf));
    return (File(
      '${temp.path}/$index.epub',
    )..writeAsBytesSync(ZipEncoder().encodeBytes(archive))).path;
  }

  void thirdVolume({bool expanded = false}) {
    final one = '${temp.path}/one';
    final two = '${temp.path}/two';
    final v2 = volume(2);
    epub = volume(3);
    commit(one, _epub, 'section-002', first);
    commit(two, v2, 'section-002', empty, [
      '--previous=$one/store',
      '--previous-epub=$_epub',
    ]);
    final previous = ['--previous=$two/store', '--previous-epub=$v2'];
    final selection = '$source/selection';
    final opening = runOffline([
      'select',
      ...previous,
      '--store=$source/store',
      '--epub=$epub',
      '--bundle=$selection',
    ]);
    File('$selection/answer.json').writeAsStringSync(
      jsonEncode({
        'selection_id': opening['selection_id'],
        'core_entity_ids': [],
        'key_attribute_ids': ['f000008'],
        'key_relationship_ids': ['f000013', 'f000015'],
        'key_event_ids': [],
        'key_uncertainty_ids': [],
      }),
    );
    commit(source, epub, 'section-002', empty, [
      ...previous,
      '--selection=$selection',
      if (expanded) _all,
    ]);
    commit(source, epub, 'section-003', second);
    commit(source, epub, 'section-004', empty);
    Directory(one).deleteSync(recursive: true);
    Directory(two).deleteSync(recursive: true);
    File(v2).deleteSync();
  }

  test(
    'V3 reuses its frozen opening, only exposing more still-active attributes',
    () {
      thirdVolume();
      const id = 'section-004';
      final before = _files(source);
      final control = trial('export', id, a);
      final expanded = trial('export', id, b, all: true);
      expect(control['added_attributes'], 0);
      expect(expanded['added_attributes'], 4);
      expect(expanded['prefix_count'], 2);
      final original = File('$source/bundles/$id/request.txt')
          .readAsStringSync();
      expect(File(control['request']).readAsStringSync(), original);
      final text = File(expanded['request']).readAsStringSync();
      expect(text, contains('f000011'));
      expect(original, isNot(contains('f000011')));
      expect(text, isNot(contains('Lieutenant')));
      expect(text, isNot(contains('f000018')));
      final left = load(a);
      final right = load(b);
      expect(left.seed!.volumes, hasLength(2));
      expect(right.model, {...left.model, 'revision': right.model['revision']});
      expect(left.inputs.keys, ['section-002', 'section-003']);
      answer(b, id).writeAsStringSync(jsonEncode(empty));
      trial('apply', id, b, ok: false);
      trial('apply', id, b, all: true);
      expect(load(b).inputs, hasLength(3));
      expect(load(a).inputs, hasLength(2));
      expect(_files(source), before);
    },
  );

  test(
    'expansion cannot conceal edits to the original selection in either arm',
    () {
      thirdVolume(expanded: true);
      const id = 'section-002';
      trial('export', id, b, all: true);
      answer(b, id).writeAsStringSync(jsonEncode(empty));
      final file = File('$source/selection/answer.json');
      final original = file.readAsStringSync();
      final edited = jsonDecode(original)..['key_attribute_ids'] = [];
      file.writeAsStringSync(jsonEncode(edited));
      trial('export', id, a, ok: false);
      trial('export', 'section-003', a, all: true, ok: false);
      trial('apply', id, b, all: true, ok: false);
      expect(Directory(a).existsSync(), isFalse);
      expect(Directory('$b/store').existsSync(), isFalse);
      file.writeAsStringSync(original);
      trial('apply', id, b, all: true);
    },
  );

  test('uses coordinator reselection and checks opening identity even for a first section', () {
    thirdVolume(expanded: true);
    const id = 'section-002';
    final path = '$source/bundles/reselected';
    Directory('$source/selection').renameSync(path);
    File('$source/progress.json')
        .writeAsStringSync(jsonEncode({'selection': path}));
    final file = File('$path/answer.json');
    final raw = file.readAsStringSync();
    final changed = jsonDecode(raw)..['key_event_ids'] = ['f000018'];
    file.writeAsStringSync(jsonEncode(changed));
    trial('export', id, a, ok: false);
    file.writeAsStringSync(raw);
    trial('export', id, a);
    final expanded = trial('export', id, b, all: true);
    expect(expanded['prefix_count'], 0);
    expect(expanded['added_attributes'], 4);
    expect(
      File(expanded['request']).readAsStringSync(),
      File('$source/bundles/$id/request.txt').readAsStringSync(),
    );
    answer(b, id).writeAsStringSync(jsonEncode(empty));
    trial('apply', id, b, all: true);
    expect(load(b).seed!.data, load(source).seed!.data);
  });
}
