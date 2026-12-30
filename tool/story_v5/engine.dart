import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_v4/series_files.dart';
import 'package:loremark/story_v4/series_model.dart';
import 'package:loremark/story_v5/ledger.dart';
import 'package:loremark/story_v5/memory.dart';
import 'package:loremark/story_v5/passage.dart';

import 'archive.dart';

/// One NDJSON request/reply at a time. Replay uses the exact same engine.
void main(List<String> args) {
  try {
    final prompt = File('assets/story_v5/read.txt').readAsStringSync().trim();
    require(
      args.length == 1 || args.length == 2,
      'Expected inputs and optional base archive',
    );
    final base = args.length == 2 ? readArchive(File(args[1])) : null;
    final chapters =
        Directory(args.first)
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.json'))
            .map(readObject)
            .toList()
          ..sort(
            (a, b) => compareSeriesSections(a['section_id'], b['section_id']),
          );
    final archive = buildStory(chapters, prompt, (task) {
      stdout.writeln(jsonEncode(task));
      final input = stdin.readLineSync(encoding: utf8);
      if (input == null) throw const FormatException('Missing answer');
      return jsonDecode(input) as Json;
    }, base: base);
    stdout.writeln(jsonEncode({'done': true, 'archive': archive}));
  } on Object catch (e) {
    stdout.writeln(jsonEncode({'error': e.toString()}));
    exitCode = 1;
  }
}

Json buildStory(
  List<Json> chapters,
  String prompt,
  Json Function(Json) ask, {
  Json? base,
}) {
  final log = Ledger(prefix: base == null ? const [] : rowsOf(base, 'entries'));
  final memory = StoryMemory();
  final repairs = <Json>[if (base != null) ...rowsOf(base, 'repairs')];
  for (final entry in log.entries) {
    memory.remember(entry);
  }
  final previous = log.entries.lastOrNull;
  final passages = [
    for (final (i, chapter) in chapters.indexed)
      ...Passage.split(
        chapter,
        firstNumber:
            i == 0 &&
                previous != null &&
                previous['section'] == chapter['section_id']
            ? paragraphNumber(previous['last']) + 1
            : 1,
      ),
  ];
  require(passages.isNotEmpty, 'No passages');
  if (previous != null) {
    require(
      compareSeriesSections(previous['section'], passages.first.section) <= 0,
      'New input overlaps the base archive',
    );
  }
  for (final p in passages) {
    final bg = memory.recall(p);
    final request = '$prompt\n背景 ${bg.text}\n正文 ${p.id}\n${p.body}';
    Json call({String? correction}) {
      final input = correction == null ? request : '$request\n$correction';
      // Conservative for byte-based tokenizers. Includes schema, protocol
      // margin and the full generation allowance (reasoning included).
      final upper =
          bytes(input) +
          bytes(jsonEncode(passageSchema)) +
          4096 +
          outputReserve;
      require(upper <= contextLimit, 'Request exceeds 100K at ${p.id}');
      return ask({
        'id': correction == null ? p.id : '${p.id}.repair',
        'request': input,
        'schema': passageSchema,
        'max_output_tokens': outputReserve,
        'background_bytes': bytes(bg.text),
      });
    }

    final answer = call();
    Json entry;
    try {
      entry = log.append(p, answer, bg.visible);
    } on FormatException catch (error) {
      // Only a known, fully returned answer can initiate a correction.
      // This does not catch transport, refusal, truncation or usage errors.
      final correction = call(
        correction:
            '上次答复未入库。校验报错 ${error.message}\n'
            '请逐项核实段号、连续引文和编号，只更正有错处，保持其余记录不变。返回完整对象。原答如下\n${jsonEncode(answer)}',
      );
      entry = log.append(p, correction, bg.visible);
      repairs.add({'passage': p.id, 'reason': error.message});
    }
    memory.remember(entry);
  }
  return storyArchive(log.entries, repairs);
}
