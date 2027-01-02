import 'dart:convert';
import 'dart:io';

import 'package:loremark/ask_v5/lexicon.dart';
import 'package:loremark/ask_v5/snapshot.dart';
import 'package:loremark/ask_v5/turn.dart';
import 'package:loremark/reader/epub_sections.dart';
import 'package:loremark/story_v5/series_model.dart';

import '../story_v5/archive.dart';
import '../story_v5/files.dart';

String _asset(String name) =>
    File.fromUri(Platform.script.resolve('../../assets/ask_v5/$name.txt'))
        .readAsStringSync()
        .trim();

String instructions(String persona, String protocol) {
  require(const {'A', 'B', 'none'}.contains(persona), 'Unknown persona');
  require(
    const {
      'pilot',
      'focused',
      'careful',
      'guided',
      'grounded',
    }.contains(protocol),
    'Unknown Ask protocol',
  );
  final base = _asset('protocol');
  final rules = protocol == 'pilot'
      ? null
      : _asset(protocol == 'guided' ? 'careful' : protocol);
  if (persona == 'none') {
    // Keep the original pinned A/B assets byte-identical for replays. Omit
    // the reference to their wrapper and the old focused voice direction.
    return [
      base.replaceFirst('上面的语气和纯文本规则适用于 answer 字段。', ''),
      if (rules != null) rules.replaceFirst('像在页边说几句话，', ''),
    ].join('\n\n');
  }
  return [
    _asset('reader').replaceFirst('{tone}', _asset(persona)),
    base,
    ?rules,
  ].join('\n\n');
}

/// File selection is confined to the trusted start message. Provider output
/// enters only through AskTurn.accept, never through this loader.
Future<AskTurn> startTurn(Json start) async {
  final archive = start['story'] == null
      ? null
      : readArchive(File(start['story']));
  final chapters = [
    for (final path in (start['chapters'] ?? []) as List)
      readObject(File(path)),
  ];
  final snapshot = AskSnapshot.at(
    sourceId: jsonHash({'story': archive, 'chapters': chapters}),
    entries: archive == null ? [] : rowsOf(archive, 'entries'),
    unannotated: chapters,
    volumes: (start['volumes'] as List).cast<int>().toSet(),
    section: start['section'],
    at: start['at'],
    xhtml: start['epub'] == null
        ? null
        : await readSectionMarkup(
            start['epub'],
            textOf(start['xhtml'], 'xhtml'),
          ),
  );
  final lexicon = start['pinyin'] == null
      ? null
      : VisibleLexicon(
          names: snapshot.names,
          paragraphs: snapshot.text.values,
          pinyin: readObject(File(start['pinyin'])),
        );
  final protocol = start['protocol'] ?? 'grounded';
  return AskTurn(
    snapshot: snapshot,
    question: start['question'],
    lookupInstructions: protocol == 'guided' || protocol == 'grounded'
        ? _asset('guided')
        : null,
    reviewInstructions: start['review'] == true ? _asset('review') : null,
    instructions: instructions(start['persona'] ?? 'A', protocol),
    history: rowsOf({'history': start['history'] ?? []}, 'history'),
    suggest: lexicon?.suggest,
  );
}

Future<void> main() async {
  AskTurn? turn;
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    try {
      final event = jsonDecode(line) as Json;
      require(event.length == 1, 'One operation per line');
      if (event.containsKey('start')) {
        turn = await startTurn(event['start']);
        stdout.writeln(jsonEncode(turn.request));
      } else {
        require(
          turn != null && event.containsKey('reply'),
          'Expected start or reply',
        );
        stdout.writeln(jsonEncode(turn!.accept(event['reply'])));
      }
    } on Object catch (e) {
      turn = null;
      stdout.writeln(jsonEncode({'error': e.toString()}));
    }
  }
}
