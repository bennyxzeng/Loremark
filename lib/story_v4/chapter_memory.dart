import 'series_model.dart';
import 'story_matching.dart';

const briefingKeys = [
  'macro_situation',
  'core_cast_anchors',
  'active_commitments',
];
String volumeOf(String section) => section.split('.').first;

/// Read side only. A handoff takes effect at the end of its source volume.
/// The writer, validation of model output and permanent storage belong to 10-3.
class ChapterMemory {
  final briefing = <List<String>>[];
  final stale = <String, List<String>>{};
  final experiences = <String, Set<String>>{};

  ChapterMemory(
    StoryIndex index,
    List<String> prior,
    String sectionId,
    List<Json> handoffs,
    List<Json> transitions,
  ) {
    if (handoffs.isEmpty) return;
    final ends = <String, String>{
      for (final section in prior)
        if (volumeOf(section) != volumeOf(sectionId))
          volumeOf(section): section,
    };
    final accepted = <String, Json>{};
    for (final handoff in handoffs) {
      final at = textOf(handoff['section_id'], 'handoff.section_id');
      if (ends[volumeOf(at)] != at) continue;
      require(!accepted.containsKey(at), 'Duplicate handoff at $at');
      accepted[at] = handoff;
      if (!handoff.containsKey('key_experiences')) continue;
      for (final pointer in rowsOf(handoff, 'key_experiences')) {
        final id = textOf(pointer['entity_id'], 'entity_id');
        final ref = textOf(pointer['record_id'], 'record_id');
        final row = index.history[ref];
        if (row == null ||
            compareSeriesSections(row['section_id'], at) > 0 ||
            !referencedEntities(row).contains(id)) {
          continue;
        }
        (experiences[id] ??= {}).add(ref);
      }
    }
    // Never fall back to an older briefing if the previous volume has none.
    final at = ends.values.lastOrNull;
    final latest = accepted[at];
    if (latest == null || at == null) return;
    bool later(Json row) => compareSeriesSections(row['section_id'], at) > 0;
    final retired = <String>{};
    final identities = <String>{};
    for (final row in index.records.values) {
      if (later(row) && SeriesRecord(row).confirmedLink) {
        identities.addAll(referencedEntities(row));
      }
    }
    for (final change in transitions.where(later)) {
      final target = change['target_record_id'] as String;
      retired.add(target);
      final old = index.history[target];
      if (old != null && SeriesRecord(old).confirmedLink) {
        identities.addAll(referencedEntities(old));
      }
    }
    final affected = index.expand(identities);
    for (final key in briefingKeys) {
      if (!latest.containsKey(key)) continue;
      for (final (i, item) in rowsOf(latest, key).indexed) {
        final refs = stringsOf(
          item['supporting_record_ids'],
          'supporting_record_ids',
        );
        require(refs.isNotEmpty, 'Missing support for $key/$i');
        final invalid = refs.where((id) {
          final row = index.records[id];
          return row == null ||
              later(row) ||
              retired.contains(id) ||
              referencedEntities(row).any(affected.contains);
        }).toList();
        if (invalid.isEmpty) {
          briefing.add([key, textOf(item['text'], 'briefing text')]);
        } else {
          stale['$key/$i'] = invalid;
        }
      }
    }
  }
}
