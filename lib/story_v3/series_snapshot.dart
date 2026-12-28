import 'series_model.dart';
import 'series_validation.dart';

/// Fold the immutable log in reading order. Only the requested prefix is
/// materialized. Never filter a *latest* catalog backwards: an expired fact,
/// earlier clue, or one side of a later identity link would be lost.
V3Json seriesSnapshot(
  List<V3Json> sections, {
  String? sectionId,
  String? paragraphId,
}) {
  if (paragraphId != null && sectionId == null) {
    throw const FormatException('A paragraph cutoff requires a section');
  }
  if (sectionId != null) compareSeriesSections(sectionId, sectionId);
  final cutoff = paragraphId == null ? null : paragraphNumber(paragraphId);
  final projection = SeriesProjection();
  for (final section in sections) {
    final id = section['section_id'] as String;
    if (sectionId != null && compareSeriesSections(id, sectionId) > 0) break;
    projection.append(section, through: id == sectionId ? cutoff : null);
    if (id == sectionId) break;
  }
  return projection.toJson();
}

/// One forward pass for snapshot reads, also used by merge to check every
/// intermediate reading position in just the new chapter.
class SeriesProjection {
  final entities = <String, V3Json>{};
  final records = <String, V3Json>{};
  final history = <V3Json>[];
  final transitions = <V3Json>[];
  String? _last;
  IdentityGroups? _groups;

  IdentityGroups get groups {
    if (_groups case final cached?) return cached;
    final groups = IdentityGroups();
    for (final row in records.values) {
      final fact = SeriesRecord(row);
      if (fact.confirmedLink) groups.link(fact.source, fact.target);
    }
    return _groups = groups;
  }

  void append(V3Json section, {int? through, bool validate = false}) {
    final id = section['section_id'] as String;
    if (compareSeriesSections(id, _last ?? id) <= 0 && _last != null) {
      throw FormatException('Sections out of order at $id');
    }
    _last = id;
    final introductions = {
      for (final e in v3Rows(section, 'entities')) e['id'] as String: e,
    };
    final facts = v3Rows(section, 'records');
    final changes = v3Rows(section, 'transitions');
    // Persisted facts and changes are already in stable chronological order.
    int at(V3Json row) => paragraphNumber(row['visible_from_paragraph_id']);
    var i = 0;
    var j = 0;
    while (i < facts.length || j < changes.length) {
      var point = i < facts.length ? at(facts[i]) : at(changes[j]);
      if (j < changes.length && at(changes[j]) < point) point = at(changes[j]);
      if (through != null && point > through) break;

      // Additions + transitions at the same point are applied atomically.
      while (i < facts.length && at(facts[i]) == point) {
        final fact = SeriesRecord(facts[i++]);
        history.add(fact.json);
        if (fact.type == 'names') {
          if (introductions.remove(fact.subject) case final entity?) {
            entities[fact.subject] = entity;
          }
        }
        if (!fact.historicalOnly) records[fact.id] = fact.json;
        if (fact.confirmedLink) _groups = null;
      }
      while (j < changes.length && at(changes[j]) == point) {
        final change = SeriesTransition(changes[j++]);
        final old = records[change.target];
        if (old == null || old['resolved_by'] != null) {
          throw FormatException('Inactive transition target ${change.target}');
        }
        final target = SeriesRecord(old);
        if (validate) validateTransition(change, target, records, groups);
        switch (change.action) {
          case TransitionAction.retract || TransitionAction.supersede:
            records.remove(target.id);
            if (target.confirmedLink) _groups = null;
          case TransitionAction.resolve:
            if (target.ongoing) {
              records[target.id] = {
                ...old,
                'carryover_status': 'closed',
                'resolved_by': change.json['id'],
              };
            } else {
              records.remove(target.id);
            }
          case TransitionAction.updateClue:
            records[target.id] = {...old, 'latest_clue': change.json};
        }
        transitions.add(change.json);
      }
      if (validate) validateCurrentRecords(records.values, groups);
    }
    if (validate && introductions.isNotEmpty) {
      throw FormatException('Missing primary names for ${introductions.keys}');
    }
  }

  V3Json toJson() => {
    'entities': entities.values.toList(),
    'records': records.values.toList(),
    'history': history,
    'transitions': transitions,
    'identity_groups': groups.toJson(),
  };
}
