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

String _later(String a, String b) {
  final left = a.split(':'), right = b.split(':');
  final order = compareSeriesSections(left.first, right.first);
  if (order != 0) return order > 0 ? a : b;
  // Unpositioned 10-2 fixtures denote the end of their whole section.
  if (left.length == 1 || right.length == 1) return left.first;
  return paragraphNumber(left.last) >= paragraphNumber(right.last) ? a : b;
}

/// The first *still valid* path from the requested card to the tag and
/// from the tag to a real participant. Unrelated later joins do not delay it.
String experienceStart(
  StoryIndex index,
  String viewer,
  String owner,
  Json record,
  String taggedAt,
) {
  String position(Json r) =>
      "${r['section_id']}:${r['visible_from_paragraph_id']}";
  final start = _later(position(record), taggedAt);
  final participants = record['type'] == 'scenes'
      ? (record['participant_ids'] as List).cast<String>()
      : [record['entity_id'] as String];
  final reveal = index.identityBoundary(viewer, owner, participants);
  return reveal == null ? start : _later(start, position(reveal));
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
        final tagged = handoff['visible_from'] ?? at;
        require(
          pointer['tagged_at'] == null || pointer['tagged_at'] == tagged,
          'Key experience outside its handoff',
        );
        final owner = index.canonical(id);
        (experiences[owner] ??= {}).putIfAbsent(
          ref,
          () => {
            'entity_id': id,
            'record_id': ref,
            if (pointer.containsKey('tagged_at')) 'tagged_at': tagged,
            'visible_from': experienceStart(index, owner, id, row, tagged),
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
