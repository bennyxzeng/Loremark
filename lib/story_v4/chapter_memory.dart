import 'series_model.dart';
import 'story_matching.dart';

const briefingKeys = [
  'macro_situation',
  'core_cast_anchors',
  'active_commitments',
];
String volumeOf(String section) => section.split('.').first;

/// Owners of directly cited facts are known even for one-character names
/// and shared callsigns. Don't promote a whole scene's cast to core actors.
Set<String> anchorOwners(StoryIndex index, List<Json> anchors) => {
  ...index.mentionedNames(anchors.map<String>((item) => item['text'])),
  for (final item in anchors)
    for (final ref in item['supporting_record_ids'] as List)
      if (index.history[ref]?['entity_id'] case String owner) owner,
};

/// A speaker or a related entity isn't necessarily a participant.
bool ownsExperience(StoryIndex index, String who, Json row) {
  if (index.kinds[who] != 'character') return false;
  final members = index.expand([who]);
  return switch (row['type']) {
    'scenes' => (row['participant_ids'] as List).any(members.contains),
    'state_slots' => members.contains(row['entity_id']),
    _ => false,
  };
}

/// A handoff takes effect only after the last paragraph of its source volume.
/// Chapter requests never include the volume currently being read.
class ChapterMemory {
  final briefing = <List<String>>[];
  final effective = <String, List<Json>>{};
  final stale = <String, List<String>>{};
  final experiences = <String, Map<String, Json>>{};
  Json? previous;

  ChapterMemory(
    StoryIndex index,
    List<String> prior,
    String sectionId,
    List<Json> handoffs,
    List<Json> transitions, {
    bool atVolumeEnd = false,
  }) {
    if (handoffs.isEmpty) return;
    final ends = <String, String>{
      for (final section in prior)
        if (atVolumeEnd || volumeOf(section) != volumeOf(sectionId))
          volumeOf(section): section,
    };
    final accepted = <String, Json>{};
    final withdrawn = {
      for (final change in transitions)
        if (change['action'] == 'retract') change['target_record_id'],
    };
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
            withdrawn.contains(ref) ||
            (row['type'] == 'scenes' && !index.records.containsKey(ref)) ||
            !ownsExperience(index, id, row)) {
          continue;
        }
        (experiences[index.canonical(id)] ??= {}).putIfAbsent(
          ref,
          () => {
            ...pointer,
            'visible_from': handoff['visible_from'] ?? at,
            'era_id': row['era_id'],
          },
        );
      }
    }
    // Never fall back to an older briefing if the previous volume has none.
    final at = ends.values.lastOrNull;
    final latest = previous = accepted[at];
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
              row['resolved_by'] != null ||
              later(row) ||
              retired.contains(id) ||
              referencedEntities(row).any(affected.contains);
        }).toList();
        if (invalid.isEmpty) {
          briefing.add([key, textOf(item['text'], 'briefing text')]);
          (effective[key] ??= []).add(item);
        } else {
          stale['$key/$i'] = invalid;
        }
      }
    }
  }
}
