import '../story_update/story_book.dart';
import '../story_update/story_section_kind.dart';
import 'series_model.dart';

/// Mirror the offline reader's narrower default even for a book whose OPF
/// labels bonus stories as ordinary chapters.
final _bonus = RegExp(
  r'特典|^\s*(?:番外|bonus\b|extra (?:chapter|story)\b)',
  caseSensitive: false,
);

/// Keep the original TOC numbering, including unreadable/empty sections.
/// Never silently advance over a blocked main-text section.
class SeriesInputs {
  SeriesInputs(StoryBook book) {
    final sections = <V3Json>[];
    for (final section in book.sections) {
      V3Json? input;
      String? problem;
      var empty = false;
      try {
        input = book.extract(section);
        chapters[section.sectionId] = input;
      } on StorySectionEmptyError catch (error) {
        problem = error.message;
        empty = true;
      } on StoryEpubError catch (error) {
        problem = error.message;
      }
      final kind = book.kindOf(section, input);
      final bonus = _bonus.hasMatch(section.title);
      sections.add({
        'section_id': section.sectionId,
        'title': section.title,
        'kind': kind.name,
        'bonus': bonus,
        'main_text': kind == StorySectionKind.story && !bonus && !empty,
        'paragraph_count': (input?['paragraphs'] as List?)?.length ?? 0,
        if (empty) 'empty': true,
        'problem': ?problem,
      });
    }
    description = {
      'title': book.title,
      'epub_sha256': book.sha256Hash,
      'language': book.language,
      'warnings': book.warnings,
      'sections': sections,
    };
  }

  late final V3Json description;
  final chapters = <String, V3Json>{};

  V3Json select(
    String volumeId, {
    List<String>? sections,
    String? through,
    bool includeBonus = false,
  }) {
    if (sections != null && (through != null || includeBonus)) {
      throw const FormatException('Use --sections alone for explicit targets.');
    }
    final toc = (description['sections'] as List).cast<V3Json>();
    final available = toc.map((s) => s['section_id'] as String).toList();
    String resolve(String value) {
      final id = value
          .trim()
          .replaceFirst(RegExp(r'^section-'), '')
          .padLeft(3, '0');
      if (!available.contains('section-$id')) {
        throw FormatException('Unknown section "$value" in $volumeId');
      }
      return 'section-$id';
    }

    final exact = sections?.map(resolve).toList();
    final end = through == null ? available.last : resolve(through);
    final targets = <String>[];
    final omittedMain = <String>[];
    final omittedBonus = <String>[];
    for (final section in toc) {
      final id = section['section_id'] as String;
      final main = section['main_text'] == true;
      final bonus = section['bonus'] == true && section['empty'] != true;
      final selected =
          exact?.contains(id) ??
          ((main || (includeBonus && bonus)) &&
              available.indexOf(id) <= available.indexOf(end));
      if (selected) {
        if (!chapters.containsKey(id)) {
          throw FormatException('Cannot read $id: ${section["problem"]}');
        }
        targets.add(id);
      } else if (main) {
        omittedMain.add('$volumeId.$id');
      } else if (bonus) {
        omittedBonus.add('$volumeId.$id');
      }
    }
    if (targets.isEmpty) throw const FormatException('No target sections.');
    if (exact != null && targets.join(',') != exact.join(',')) {
      throw const FormatException('Use unique --sections in reading order.');
    }
    return {
      'volume_id': volumeId,
      ...description,
      'targets': [for (final id in targets) '$volumeId.$id'],
      'coverage': {
        'partial': omittedMain.isNotEmpty,
        'omitted_main': omittedMain,
        'omitted_bonus': omittedBonus,
      },
    };
  }
}
