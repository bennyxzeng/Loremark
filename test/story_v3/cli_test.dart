import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loremark/story_v3/series_files.dart';
import 'package:loremark/story_v3/series_model.dart';
import 'package:loremark/story_v3/series_store.dart';

import '../../tool/story_v3/cli.dart';

const _story = 'test/fixtures/story_update/story.epub';
const _next = 'test/fixtures/story_update/nav_order.epub';

V3Json _blank() => {for (final table in v3DraftTables) table: <List>[]};

List _tail(
  String quote, {
  String paragraph = 'p0002',
  String assertion = 'explicit',
}) => [
  assertion,
  null,
  'current',
  [
    [paragraph, quote],
  ],
];

V3Json _first() {
  final tail = _tail('Lieutenant Ilse Varga');
  return {
    ..._blank(),
    'new_entities': [
      ['hero', 'character'],
    ],
    'names': [
      ['name', 'hero', 'Ilse Varga', null, ...tail],
    ],
    'disambiguators': [
      ['tag', 'hero', 'Tower guard', ...tail],
    ],
    'state_slots': [
      ['title', 'hero', 'role_or_title', 'Lieutenant', [], ...tail],
    ],
    'scenes': [
      [
        'intro',
        1,
        'p0002',
        'p0006',
        ['hero'],
        null,
        'Ilse kept watch.',
        'closed',
        [],
        ...tail,
      ],
    ],
    'mysteries': [
      [
        'who',
        'Who is the Grey Fox?',
        ['hero'],
        ..._tail('Grey Fox', paragraph: 'p0006'),
      ],
    ],
  };
}

V3Json _second(String mystery) => {
  ..._blank(),
  'transitions': [
    [
      'hint',
      'resolve',
      mystery,
      null,
      'Ilse suspects Petr.',
      ..._tail('Petr Lask', paragraph: 'p0004', assertion: 'inferred'),
    ],
  ],
};

V3Json _briefing(String id) => {
  for (final key in v3BriefingKeys) key: <V3Json>[],
  'macro_situation': [
    {
      'text': 'The watch continues.',
      'supporting_record_ids': [id],
    },
  ],
};

void main() {
  late Directory temp;
  late String root;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('v3 cli ');
    root = '${temp.path}/series';
  });
  tearDown(() => temp.deleteSync(recursive: true));
  String bundle(String name) => '${temp.path}/$name';
  File file(String name) => File('${temp.path}/$name');
  V3Json cli(
    String command, {
    String? name,
    List<String> args = const [],
    bool fails = false,
  }) {
    final result = runStoryV3([
      command,
      '--json',
      '--root=$root',
      if (name != null) '--bundle=${bundle(name)}',
      ...args,
    ], captureErrors: fails);
    expect(result['ok'], !fails, reason: command);
    return jsonDecode(jsonEncode(result));
  }

  void write(String name, V3Json data) =>
      file(name).writeAsStringSync(jsonEncode(data));
  void start() {
    cli('init', args: ['--epub=$_story', '--sections=002,003']);
    cli('export-chapter', name: 'one');
    write('one/draft_answer.json', _first());
    expect(cli('audit-draft', name: 'one')['packets'], isEmpty);
  }

  test('CLI pins independent quote options and replays the corrected draft without a second repair', () {
    cli('init', args: ['--epub=$_story', '--sections=002']);
    final data = _first();
    data['state_slots'].single[8] = _tail('Lieutenant Ilse Vargx').last;
    cli(
      'export-chapter',
      name: 'bad',
      args: ['--quote-snapped=yes'],
      fails: true,
    );
    final strict = cli(
      'export-chapter',
      name: 'strict',
      args: ['--quote-snapped=off'],
    );
    expect(strict['quote_repair'], {'moved': true, 'snapped': false});
    write('strict/draft_answer.json', data);
    cli('audit-draft', name: 'strict', fails: true);
    cli('export-chapter', name: 'one', args: ['--quote-moved=off']);
    write('one/draft_answer.json', data);
    final audit = cli('audit-draft', name: 'one');
    expect(audit['diagnostics'].single['kind'], 'snapped');
    expect(audit['diagnostics'].single['to'], 'Lieutenant Ilse Varga');
    final result = cli('apply-chapter', name: 'one');
    expect(result['diagnostics'], audit['diagnostics']);
    expect(result['repairs'], isEmpty);
    expect(readObject(file('one/draft_answer.json')), data);
    expect(cli('replay')['replayed_sections'], 1);
  });

  test('two volumes, disputed chapter, offline replay and position-limited inspection', () {
    start();
    final queued = cli('add-volume', args: ['--epub=$_next', '--through=002']);
    expect(queued['volumes'].last['targets'], ['v2.section-002']);
    expect(queued['volumes'].first['coverage']['partial'], isTrue);
    cli('apply-briefing', name: 'one', fails: true);
    final first = cli('apply-chapter', name: 'one');
    expect(first['revision'], 1);
    final id = first['id_map']['who'] as String;
    final request = cli(
      'export-chapter',
      name: 'two',
      args: ['--budget-bytes=99999'],
    );
    expect(request['visible_ids'], contains(id));
    expect(
      request['metrics']['request_bytes'],
      file('two/request.txt').lengthSync(),
    );
    write('two/draft_answer.json', _second(id));
    final audit = cli('audit-draft', name: 'two');
    expect(audit['reconcile_count'], 1);
    final p = audit['packets'].single;
    expect(p['request'], 'reconcile-001/request.txt');
    expect(
      p['request_sha256'],
      textHash(file('two/${p["request"]}').readAsStringSync()),
    );
    cli('apply-chapter', name: 'two', fails: true);
    expect(cli('status')['section_id'], 'v1.section-003');
    final item = p['issues'].single['id'];
    write('two/${p["answer"]}', {
      'decisions': [
        [item, 'keep', null],
      ],
    });
    cli('apply-chapter', name: 'two', fails: true);
    write('two/${p["answer"]}', {
      'decisions': [
        [item, 'downgrade', null],
      ],
    });
    expect(cli('apply-chapter', name: 'two')['revision'], 2);
    expect(cli('status')['next'], 'briefing');
    final b = cli('export-briefing', name: 'brief');
    expect(b['coverage']['partial'], isTrue);
    write('brief/answer.json', _briefing('f999999'));
    cli('apply-briefing', name: 'brief', fails: true);
    write('brief/answer.json', _briefing(id));
    cli('apply-briefing', name: 'brief');
    expect(cli('status')['section_id'], 'v2.section-002');
    final before = cli('inspect', args: ['--at=v1.section-003:p0003']);
    expect(before['briefings'], isEmpty);
    expect(before['open_mysteries'].single.containsKey('latest_clue'), isFalse);
    expect(
      cli(
        'inspect',
        args: ['--at=v1.section-003:p0004'],
      )['open_mysteries'].single['latest_clue']['action'],
      'update_clue',
    );
    expect(
      cli(
        'inspect',
        args: ['--at=v1.section-002:p0001', '--entity=c001'],
      )['entities'],
      isEmpty,
    );
    cli('inspect', args: ['--at=v1.section-002:p9999'], fails: true);
    cli('export-chapter', name: 'three');
    expect(
      file('three/request.txt').readAsStringSync(),
      contains('The watch continues.'),
    );
    final tail = _tail('It began.');
    write('three/draft_answer.json', {
      ..._blank(),
      'new_entities': [
        ['reader', 'character'],
      ],
      'names': [
        ['name', 'reader', 'Alex', null, ...tail],
      ],
      'disambiguators': [
        ['tag', 'reader', 'New arrival', ...tail],
      ],
      'scenes': [
        [
          'begin',
          1,
          'p0002',
          'p0002',
          ['reader'],
          null,
          'It began.',
          'closed',
          [],
          ...tail,
        ],
      ],
    });
    expect(cli('audit-draft', name: 'three')['reconcile_count'], 0);
    final three = cli('apply-chapter', name: 'three');
    expect(three['id_map']['reader'], 'c002');
    expect(three['revision'], 1);
    final head = readObject(file('series/volumes/v2/volume_model.json'));
    expect(head['sections'], hasLength(1));
    expect(jsonEncode(head), isNot(contains('Lieutenant Ilse')));
    cli('export-briefing', name: 'last');
    write('last/answer.json', _briefing(three['id_map']['begin']));
    cli('apply-briefing', name: 'last');
    expect(cli('status')['next'], 'done');
    expect(
      cli('inspect', args: ['--at=v1.section-003'])['briefings'],
      hasLength(1),
    );
    final replay = cli('replay');
    expect(replay['replayed_sections'], 3);
    expect(replay['verified_briefings'], 2);
    expect(replay['verified_inputs'], 9);
    final path = file(
      'series/volumes/v1/provenance/${readObject(file("series/volumes/v1/volume_model.json"))["provenance_sha256"]}/draft_answer.json',
    );
    path.writeAsStringSync('{}');
    expect(
      cli('replay', fails: true)['error'],
      contains('Provenance mismatch'),
    );
  });

  test('weak slot repair is deterministic and archived alongside the original draft', () {
    start();
    final first = cli('apply-chapter', name: 'one');
    cli('export-chapter', name: 'two');
    final old = first['id_map']['title'];
    final tail = _tail('Petr Lask', paragraph: 'p0004', assertion: 'inferred');
    final data = {
      ..._blank(),
      'state_slots': [
        ['s', 'c001', 'role_or_title', 'Captain', [], ...tail],
      ],
      'transitions': [
        ['x', 'supersede', old, 's', 'Possible advancement', ...tail],
        ..._second(first['id_map']['who'])['transitions'],
      ],
    };
    write('two/draft_answer.json', data);
    final audit = cli('audit-draft', name: 'two');
    final packet = audit['packets'].single;
    final original = file('two/audit.json').readAsStringSync();
    final decisions = [
      for (final issue in packet['issues'])
        [
          issue['id'],
          issue['kind'] == 'weak_replacement' ? 'keep' : 'downgrade',
          null,
        ],
    ];
    write('two/${packet["answer"]}', {'decisions': decisions});
    packet['issues'].first['paragraph_ids'].add('p9999');
    audit.remove('ok');
    write('two/audit.json', audit);
    cli('apply-chapter', name: 'two', fails: true);
    file('two/audit.json').writeAsStringSync(original);
    final committed = cli('apply-chapter', name: 'two');
    expect(committed['diagnostics'].first['transition_id'], 'x');
    expect(committed['diagnostics'].last['reason'], 'premature_resolve');
    final head = readObject(file('series/volumes/v1/volume_model.json'));
    final base = 'series/volumes/v1/provenance/${head["provenance_sha256"]}';
    expect(readObject(file('$base/draft_answer.json')), data);
    final merge = readObject(file('$base/merge.json'));
    expect(merge['merge_version'], 2);
    expect(merge['diagnostics'], committed['diagnostics']);
    expect(merge['draft']['state_slots'], isEmpty);
    expect(merge['draft']['transitions'].single['action'], 'update_clue');
    expect(cli('replay')['replayed_sections'], 2);
  });

  test('cross-target relationship supersede requires review through CLI and replay', () {
    start();
    cli('apply-chapter', name: 'one');
    cli('export-chapter', name: 'two');
    final tail = _tail('Petr Lask', paragraph: 'p0004');
    final data = {
      ..._blank(),
      'new_entities': [
        ['org1', 'organization'],
        ['org2', 'organization'],
      ],
      'names': [
        ['n1', 'org1', 'First Watch', null, ...tail],
        ['n2', 'org2', 'Third Watch', null, ...tail],
      ],
      'disambiguators': [
        ['d1', 'org1', 'Old post', ...tail],
        ['d2', 'org2', 'New post', ...tail],
      ],
      'relationships': [
        ['r1', 'c001', 'org1', 'hierarchy', 'Guard', 'Old unit', [], ...tail],
        ['r2', 'c001', 'org2', 'hierarchy', 'Guard', 'New unit', [], ...tail],
      ],
      'transitions': [
        ['x1', 'supersede', 'r1', 'r2', 'Reassigned to new unit', ...tail],
      ],
    };
    write('two/draft_answer.json', data);
    final audit = cli('audit-draft', name: 'two');
    expect(audit['reconcile_count'], 1);
    expect(
      audit['diagnostics'].single['reason'],
      'cross_target_relationship_supersede',
    );
    cli('apply-chapter', name: 'two', fails: true);
    write('two/reconcile-001/answer.json', {
      'decisions': [
        ['i1', 'keep', null],
      ],
    });
    final committed = cli('apply-chapter', name: 'two');
    expect(committed['diagnostics'].first, audit['diagnostics'].single);
    expect(committed['diagnostics'].last['outcome'], 'keep');
    final head = readObject(file('series/volumes/v1/volume_model.json'));
    final base = 'series/volumes/v1/provenance/${head["provenance_sha256"]}';
    expect(readObject(file('$base/draft_answer.json')), data);
    final merge = readObject(file('$base/merge.json'));
    expect(merge['draft']['transitions'], isEmpty);
    expect(merge['draft']['relationships'], hasLength(2));
    final stats = readObject(file('two/topical.json'));
    expect(stats['issues'].single['outcome'], 'keep');
    expect(readObject(file('$base/topical.json')), stats);
    expect(cli('replay')['replayed_sections'], 2);
  });

  test(
    'replay reads a historical unversioned provenance without rewriting it',
    () {
      start();
      cli('apply-chapter', name: 'one');
      // Recreate the historical one-section archive and bind all checksums,
      // without exposing a legacy writer in the production commit path.
      const volume = 'series/volumes/v1';
      final head = readObject(file('$volume/volume_model.json'));
      final dir = '$volume/provenance/${head['provenance_sha256']}';
      final merge = readObject(file('$dir/merge.json'))
        ..remove('merge_version')
        ..remove('diagnostics');
      final checksums = readObject(file('$dir/checksums.json'))
        ..['merge.json'] = jsonHash(merge);
      final hash = jsonHash(checksums);
      final legacy = '$volume/provenance/$hash';
      Directory(bundle(legacy)).createSync();
      for (final name in checksums.keys) {
        if (name != 'merge.json') {
          file('$dir/$name').copySync(bundle('$legacy/$name'));
        }
      }
      write('$legacy/merge.json', merge);
      write('$legacy/checksums.json', checksums);
      head['provenance_sha256'] = hash;
      final sha = jsonHash(head);
      write('$volume/revisions/000001-$sha.json', head);
      write('$volume/volume_model.json', head);
      final index = readObject(file('series/series.json'));
      index['heads']['v1']['head'] = sha;
      write('series/series.json', index);
      expect(cli('replay')['replayed_sections'], 1);
      expect(readObject(file('$legacy/merge.json')), merge);
      expect(readObject(file('$volume/volume_model.json')), head);
    },
  );

  test('binding rejects edited draft, request, visible IDs and stale base', () {
    start();
    final manifest = file('one/manifest.json');
    final original = manifest.readAsStringSync();
    write('one/manifest.json', {
      ...readObject(manifest),
      'visible_ids': ['c999'],
    });
    cli('apply-chapter', name: 'one', fails: true);
    manifest.writeAsStringSync(original);
    final request = file('one/request.txt');
    final text = request.readAsStringSync();
    request.writeAsStringSync('wrong request');
    cli('apply-chapter', name: 'one', fails: true);
    request.writeAsStringSync(text);
    write('one/draft_answer.json', _blank());
    cli('apply-chapter', name: 'one', fails: true);
    write('one/draft_answer.json', _first());
    expect(cli('status')['counters']['f'], 0);
    expect(cli('export-chapter', name: 'one')['visible_ids'], isEmpty);
    expect(cli('audit-draft', name: 'one')['packets'], isEmpty);
    cli('apply-chapter', name: 'one');
    expect(
      cli('apply-chapter', name: 'one', fails: true)['error'],
      contains('Stale base'),
    );
  });

  test(
    'orphan revision ignored, stale counters recovered from atomic commit',
    () {
      start();
      final index = file('series/series.json');
      final previous = index.readAsStringSync();
      cli('apply-chapter', name: 'one');
      final head = file('series/volumes/v1/volume_model.json');
      final text = head.readAsStringSync();
      head.deleteSync();
      index.writeAsStringSync(previous);
      expect(cli('status')['section_id'], 'v1.section-002');
      head.writeAsStringSync(text);
      expect(cli('status')['section_id'], 'v1.section-003');
      expect(readObject(index)['counters']['f'], 5);
      final catalog = file('series/catalog.json');
      final cached = catalog.readAsStringSync();
      catalog.writeAsStringSync('{}');
      cli('rebuild');
      expect(catalog.readAsStringSync(), cached);
      catalog.deleteSync();
      cli('status');
      expect(catalog.readAsStringSync(), cached);
      final stale = readObject(index);
      stale['counters']['c'] = 999;
      write('series/series.json', stale);
      expect(cli('status')['counters']['c'], 1);
      head.deleteSync();
      expect(
        cli('status', fails: true)['error'],
        contains('Missing committed'),
      );
    },
  );

  test('corrupted paragraph file fails before commit', () {
    start();
    final input = Directory(
      '$root/volumes/v1/inputs',
    ).listSync().singleWhere((f) => f.path.contains('v1.section-002-')) as File;
    input.writeAsStringSync('{}');
    expect(
      cli('apply-chapter', name: 'one', fails: true)['error'],
      contains('SHA-256'),
    );
    cli('replay', fails: true);
    expect(cli('status')['section_id'], 'v1.section-002');
  });

  test('series cannot reopen for writing while lock is held', () {
    cli('init');
    final store = SeriesStore(Directory(root));
    store.run((session) {
      expect(() => store.run((s) => s.status()), throwsStateError);
    });
    expect(cli('status')['next'], 'done');
  });
}
