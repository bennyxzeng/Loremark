import 'dart:convert';
import 'dart:io';

import 'package:loremark/story_update/story_book.dart';
import 'package:loremark/story_v3/draft_quotes.dart';
import 'package:loremark/story_v3/series_inputs.dart';
import 'package:loremark/story_v3/series_model.dart';
import 'package:loremark/story_v3/series_store.dart';

import 'series_bundle.dart';

const _usage = '''
dart tool/story_v3/cli.dart COMMAND --root=SERIES_DIR [--json]
  list --epub=FILE  (no --root)
  init [--title=NAME] [--language=zh] [--epub=FILE ...]
  add-volume --epub=FILE [--sections=002,003 | [--include-bonus] [--through=004]]
  status | replay | rebuild
  export-chapter --bundle=DIR [--budget-bytes=N] [--quote-moved=on|off] [--quote-snapped=on|off]
  audit-draft --bundle=DIR
  apply-chapter --bundle=DIR
  export-briefing --bundle=DIR
  apply-briefing --bundle=DIR
  inspect [--at=v1.section-002[:p0020]] [--entity=c001]
Targets are frozen at registration. Stop between actions to resume later.
Give only request.txt to the model. Write draft_answer.json for chapters,
answer.json for each reconciliation packet and briefing. Audit before apply.
''';

void main(List<String> args) {
  final result = runStoryV3(args, captureErrors: true);
  if (result['ok'] != true) exitCode = 1;
  if (result['usage'] != null && !args.contains('--json')) {
    stdout.write(result['usage']);
  } else {
    stdout.writeln(
      args.contains('--json')
          ? jsonEncode(result)
          : const JsonEncoder.withIndent('  ').convert(result),
    );
  }
}

V3Json runStoryV3(List<String> args, {bool captureErrors = false}) {
  final rest = [...args]..remove('--json');
  final command = rest.isEmpty ? '--help' : rest.removeAt(0);
  try {
    return {'command': command, 'ok': true, ..._run(command, rest)};
  } on Object catch (error) {
    if (!captureErrors) rethrow;
    return {'command': command, 'ok': false, 'error': error.toString()};
  }
}

V3Json _run(String command, List<String> args) {
  if (command == '--help' || command == 'help') return {'usage': _usage};
  final allowed = switch (command) {
    'list' => {'epub'},
    'init' || 'add-volume' => {
      'root',
      'epub',
      'sections',
      'through',
      'include-bonus',
      if (command == 'init') ...{'title', 'language'},
    },
    'status' || 'replay' || 'rebuild' => {'root'},
    'inspect' => {'root', 'at', 'entity'},
    'export-chapter' ||
    'apply-chapter' ||
    'audit-draft' ||
    'export-briefing' ||
    'apply-briefing' => {
      'root',
      'bundle',
      if (command == 'export-chapter') ...{
        'budget-bytes',
        'quote-moved',
        'quote-snapped',
      },
    },
    _ => throw const FormatException(_usage),
  };
  final options = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final m = RegExp(r'^--([a-z-]+)(?:=(.+))?$').firstMatch(args[i]);
    if (m == null || !allowed.contains(m[1]) || options.containsKey(m[1])) {
      throw FormatException('Unexpected argument ${args[i]}\n$_usage');
    }
    final key = m[1]!;
    if (key == 'include-bonus' && m[2] != null) {
      throw const FormatException('--include-bonus takes no value');
    }
    final value =
        m[2] ??
        (key == 'include-bonus'
            ? 'true'
            : (++i < args.length && !args[i].startsWith('--')
                  ? args[i]
                  : null));
    if (value == null || value.trim().isEmpty) {
      throw FormatException('Missing value for --$key');
    }
    options[key] = value;
  }
  String need(String key) =>
      options[key] ?? (throw FormatException('Missing --$key'));
  bool enabled(String key) => switch (options[key]) {
    null || 'on' => true,
    'off' => false,
    _ => throw FormatException('Expected --$key=on|off'),
  };
  final book =
      command == 'list' ||
          command == 'add-volume' ||
          options.containsKey('epub')
      ? SeriesInputs(StoryBook.open(File(need('epub')).readAsBytesSync()))
      : null;
  if (command == 'list') return book!.description;
  if (book == null &&
      options.keys.any({'sections', 'through', 'include-bonus'}.contains)) {
    throw const FormatException('Section selection requires --epub');
  }
  return SeriesStore(Directory(need('root'))).run(
    (session) {
      switch (command) {
        case 'init' || 'add-volume':
          if (book != null) {
            session.addVolume(
              book,
              sections: options['sections']?.split(','),
              through: options['through'],
              includeBonus: options.containsKey('include-bonus'),
            );
          }
          return session.status();
        case 'status':
          return session.status();
        case 'inspect':
          return session.inspect(at: options['at'], entity: options['entity']);
        case 'replay':
          return session.replay();
        case 'rebuild':
          session.rebuild();
          return session.status();
        default:
          return SeriesBundle(session, Directory(need('bundle'))).execute(
            command,
            quoteRepair: QuoteRepairOptions(
              moved: enabled('quote-moved'),
              snapped: enabled('quote-snapped'),
            ),
            budgetBytes: options['budget-bytes'] == null
                ? null
                : int.parse(need('budget-bytes')),
          );
      }
    },
    create: command == 'init',
    title: options['title'],
    language: options['language'],
  );
}
