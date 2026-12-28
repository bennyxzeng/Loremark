import 'draft_quotes.dart';
import 'series_model.dart';

void _check(bool ok, String message) {
  if (!ok) throw FormatException(message);
}

void _keys(V3Json row, Iterable<String> allowed) {
  final extra = row.keys.where((k) => !allowed.contains(k));
  _check(extra.isEmpty, 'Unknown fields: ${extra.join(', ')}');
}

String _text(V3Json row, String key) {
  final value = row[key];
  if (value is! String || value.trim().isEmpty) {
    throw FormatException('$key must be a nonblank string');
  }
  return value;
}

List<String> _strings(V3Json row, String key) {
  final values = row[key];
  if (values is! List || values.any((v) => v is! String || v.trim().isEmpty)) {
    throw FormatException('$key must be an array of nonblank strings');
  }
  _check(values.toSet().length == values.length, 'Duplicate entry in $key');
  return values.cast<String>().toList();
}

void _oneOf(V3Json row, String key, Iterable<String> choices) {
  _check(choices.contains(_text(row, key)), 'Invalid $key: ${row[key]}');
}

/// The allowed keys double as the list of required text fields, except for
/// explicitly checked nullable, numeric, and list fields below.
const _fields = {
  'names': ['entity_id', 'value', 'reveal_paragraph_id'],
  'aliases': ['entity_id', 'value'],
  'disambiguators': ['entity_id', 'value'],
  'identity_links': ['source_id', 'target_id', 'reveal_paragraph_id'],
  'state_slots': ['entity_id', 'slot', 'value', 'related_entity_ids'],
  'core_traits': ['entity_id', 'value'],
  'relationships': [
    'source_id',
    'target_id',
    'category',
    'label',
    'description',
    'related_entity_ids',
  ],
  'scenes': [
    'scene_order',
    'start_paragraph_id',
    'end_paragraph_id',
    'participant_ids',
    'location_id',
    'summary',
    'carryover_status',
    'hooks',
  ],
  'mysteries': ['question', 'related_entity_ids'],
  'transitions': [
    'action',
    'target_record_id',
    'replacement_record_id',
    'description',
  ],
};

final _localId = RegExp(r'^[A-Za-z][A-Za-z0-9_-]*$');
final _reservedId = RegExp(r'^[cglft]\d+$');

/// The V2 nearest-span algorithm can move a citation into another paragraph
/// or change a word. Either can change what a reader knows at the cutoff.
/// Here only quote glyphs and spacing can vary. Return the *source* substring.
String? _exactSpan(String source, String quote) {
  if (source.contains(quote)) return quote;
  String fold(String ch) => switch (ch) {
    '“' || '”' || '「' || '」' || '『' || '』' || '＂' => '"',
    '‘' || '’' || '＇' => "'",
    _ => ch,
  };
  final offsets = <int>[];
  String folded(String s, {bool track = false}) {
    final out = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (s[i].trim().isEmpty) continue;
      if (track) offsets.add(i);
      out.write(fold(s[i]));
    }
    return out.toString();
  }

  final needle = folded(quote);
  final index = folded(source, track: true).indexOf(needle);
  return index < 0
      ? null
      : source.substring(
          offsets[index],
          offsets[index + needle.length - 1] + 1,
        );
}

/// Normalize into private rows. A rejected draft and the provider's original
/// answer stay intact for diagnostics or replay.
V3Json checkedChapterDraft(
  V3Json draft,
  String sectionId,
  Map<String, String> paragraphs,
  List<V3Json> repairs, {
  QuoteRepairOptions? quoteRepair,
}) {
  _keys(draft, v3DraftTables);
  _check(paragraphs.isNotEmpty, 'Empty chapter');
  for (final id in paragraphs.keys) {
    paragraphNumber(id);
  }
  int paragraph(String id) {
    _check(paragraphs.containsKey(id), 'Unknown paragraph $id');
    return paragraphNumber(id);
  }

  final seen = <String>{};
  final result = <String, dynamic>{};
  var sceneOrder = 0;
  var previousStart = 0;
  for (final table in v3DraftTables) {
    final rows = <V3Json>[];
    result[table] = rows;
    for (final input in v3Rows(draft, table)) {
      final row = V3Json.of(input);
      rows.add(row);
      final id = _text(row, 'local_id');
      _check(
        _localId.hasMatch(id) && !_reservedId.hasMatch(id) && seen.add(id),
        'Invalid, reserved or duplicate local_id $id',
      );
      if (table == 'new_entities') {
        _keys(row, ['local_id', 'kind']);
        _oneOf(row, 'kind', EntityKind.values.map((v) => v.name));
        continue;
      }
      final keys = _fields[table]!;
      _keys(row, [
        'local_id',
        'assertion',
        'attributed_to_id',
        'temporal_context',
        'evidence',
        ...keys,
      ]);
      _oneOf(row, 'assertion', Assertion.values.map((v) => v.name));
      _oneOf(
        row,
        'temporal_context',
        TemporalContext.values.map((v) => v.name),
      );
      final reported = row['assertion'] == 'reported';
      _check(
        reported == (row['attributed_to_id'] != null),
        '$id: only reported facts require a speaker',
      );
      if (reported) _text(row, 'attributed_to_id');
      for (final key in keys) {
        switch (key) {
          case 'scene_order':
            _check(
              row[key] is int && row[key] == ++sceneOrder,
              '$id: scene_order must start at 1 and be consecutive',
            );
          case 'related_entity_ids':
            if (!row.containsKey(key)) row[key] = <String>[];
            row[key] = _strings(row, key);
          case 'participant_ids' || 'hooks':
            row[key] = _strings(row, key);
          case 'replacement_record_id' || 'location_id':
            if (row[key] != null) _text(row, key);
          case 'reveal_paragraph_id':
            if (table != 'names' || row[key] != null) {
              paragraph(_text(row, key));
            }
          default:
            _text(row, key);
        }
      }
      final quotes = v3Rows(row, 'evidence');
      _check(
        quotes.isNotEmpty && quotes.length <= 2,
        '$id: expected 1 or 2 citations',
      );
      final checked = <V3Json>[];
      row['evidence'] = checked;
      var first = 0;
      var last = 0;
      var originalLast = 0;
      for (final quote in quotes) {
        _keys(quote, ['section_id', 'paragraph_id', 'quote']);
        _check(
          quote['section_id'] == sectionId,
          '$id: evidence must cite $sectionId',
        );
        final originalPid = _text(quote, 'paragraph_id');
        final originalNumber = paragraph(originalPid);
        if (originalLast < originalNumber) originalLast = originalNumber;
        final raw = _text(quote, 'quote');
        _check(raw.runes.length <= 300, '$id: quote exceeds 300 characters');
        final exact = _exactSpan(paragraphs[originalPid]!, raw);
        final repair = exact == null && quoteRepair != null
            ? repairDraftQuote(
                quoteRepair,
                draft,
                table,
                row,
                paragraphs,
                originalPid,
                raw,
              )
            : null;
        final pid = repair?.pid ?? originalPid;
        final span = repair?.text ?? exact;
        if (span == null || span.runes.length > 300) {
          throw FormatException(
            '$id: invalid quote at $sectionId/$originalPid',
          );
        }
        final number = paragraph(pid);
        if (first == 0 || first > number) first = number;
        if (last < number) last = number;
        if (span != raw || pid != originalPid) {
          repairs.add({
            if (quoteRepair != null) ...{
              'reason': 'quote_repair',
              'kind': repair == null
                  ? 'normalized'
                  : repair.distance == 0
                  ? 'moved'
                  : 'snapped',
              'distance': repair?.distance ?? 0,
              'moved': pid != originalPid,
              'snapped': repair != null && repair.distance > 0,
              'from_paragraph_id': originalPid,
            },
            'local_id': id,
            'section_id': sectionId,
            'paragraph_id': pid,
            'evidence_index': checked.length,
            'from': raw,
            'to': span,
          });
        }
        checked.add({...quote, 'paragraph_id': pid, 'quote': span});
      }
      _check(last >= originalLast, '$id: quote move would advance visibility');

      if (const [
        'names',
        'aliases',
        'disambiguators',
        'transitions',
      ].contains(table)) {
        _check(
          row['temporal_context'] == 'current',
          '$id: $table must be current',
        );
      }
      switch (table) {
        case 'names':
          _check(
            row['assertion'] == 'explicit',
            '$id: primary name must be explicit',
          );
          row['reveal_paragraph_id'] ??= 'p${last.toString().padLeft(4, "0")}';
        case 'disambiguators':
          _check(
            _text(row, 'value').runes.length <= 28,
            '$id: disambiguator exceeds 28 characters',
          );
        case 'state_slots':
          _oneOf(row, 'slot', SlotKey.values.map((v) => v.key));
        case 'relationships':
          _oneOf(
            row,
            'category',
            RelationshipCategory.values.map((v) => v.key),
          );
        case 'scenes':
          final start = paragraph(row['start_paragraph_id']);
          final end = paragraph(row['end_paragraph_id']);
          _check(
            previousStart <= start && start <= first && last <= end,
            '$id: invalid scene interval or evidence outside scene',
          );
          previousStart = start;
          _oneOf(row, 'carryover_status', ['ongoing', 'closed']);
          _check((row['hooks'] as List).length <= 2, '$id: more than 2 hooks');
        case 'mysteries':
          _check(
            RegExp(r'[?？]').allMatches(row['question']).length <= 1,
            '$id: split independent questions',
          );
        case 'transitions':
          _oneOf(row, 'action', TransitionAction.values.map((v) => v.key));
          _check(
            (row['action'] == 'supersede') ==
                (row['replacement_record_id'] != null),
            '$id: replacement required only for supersede',
          );
          if (row['action'] == 'resolve') {
            _check(
              row['assertion'] == 'explicit',
              '$id: resolve requires explicit evidence, use update_clue for leads',
            );
          }
      }
    }
  }
  return result;
}

/// Check the exact four blocks before saving or exposing a volume handoff.
void validateBriefing(
  V3Json briefing,
  V3Json snapshot, {
  Set<String>? visibleIds,
}) {
  _keys(briefing, v3BriefingKeys);
  final active = {
    for (final row in v3Rows(snapshot, 'records')) row['id'] as String,
  };
  var length = 0;
  for (final key in v3BriefingKeys) {
    for (final item in v3Rows(briefing, key)) {
      _keys(item, ['text', 'supporting_record_ids']);
      length += _text(item, 'text').runes.length;
      final ids = _strings(item, 'supporting_record_ids');
      _check(
        ids.isNotEmpty &&
            ids.every(
              (id) =>
                  active.contains(id) &&
                  (visibleIds == null || visibleIds.contains(id)),
            ),
        '$key: supporting_record_ids must be visible active facts',
      );
    }
  }
  _check(length <= 3000, 'Briefing exceeds 3000 characters');
}

/// Validate the *currently visible* projection at each paragraph containing
/// changes. A duplicate during the chapter is a defect even if removed later.
void validateCurrentRecords(Iterable<V3Json> records, IdentityGroups groups) {
  final keys = <Record, String>{};
  final counts = <String, int>{};
  String canon(String id) => groups.canonical(id);
  for (final row in records) {
    final fact = SeriesRecord(row);
    final speaker = fact.speaker == null ? null : canon(fact.speaker!);
    final Record key;
    switch (fact.type) {
      case 'names' || 'disambiguators':
        // Each independently introduced identity keeps its own name and tag.
        key = (fact.type, fact.subject);
      case 'state_slots':
        key = (fact.type, canon(fact.subject), row['slot'], speaker);
      case 'core_traits':
        final owner = canon(fact.subject);
        counts[owner] = (counts[owner] ?? 0) + 1;
        _check(counts[owner]! <= 3, 'More than 3 core_traits for $owner');
        key = (fact.type, owner, row['value'], speaker);
      case 'relationships':
        // A judgement and a promise can share both endpoints and category.
        key = (
          fact.type,
          canon(fact.source),
          canon(fact.target),
          row['category'],
          row['label'],
          speaker,
        );
      default:
        continue;
    }
    _check(
      !keys.containsKey(key),
      'Conflict ${keys[key]} / ${fact.id} on $key: supersede or retract the old fact',
    );
    keys[key] = fact.id;
  }
}

void validateTransition(
  SeriesTransition change,
  SeriesRecord target,
  Map<String, V3Json> records,
  IdentityGroups groups,
) {
  _check(
    transitionStrengthSufficient(change, target, records, groups),
    "${change.json['id']}: weaker evidence cannot displace an explicit record",
  );
}

/// Structural errors always throw, even if the change will be discarded.
/// Only the auditor may defer a false result for local repair.
bool transitionStrengthSufficient(
  SeriesTransition change,
  SeriesRecord target,
  Map<String, V3Json> records,
  IdentityGroups groups,
) {
  final id = change.json['id'];
  switch (change.action) {
    case TransitionAction.updateClue:
      _check(target.type == 'mysteries', '$id: only a mystery accepts clues');
    case TransitionAction.resolve:
      _check(
        target.type == 'mysteries' || target.ongoing,
        '$id: expected mystery or ongoing scene',
      );
    case TransitionAction.retract:
      _check(target.type != 'names', '$id: replace the primary name instead');
    case TransitionAction.supersede:
      final row = records[change.replacement];
      if (row == null ||
          row['section_id'] != change.json['section_id'] ||
          row['resolved_by'] != null ||
          change.target == change.replacement) {
        throw FormatException('$id: expected a new, active replacement');
      }
      final next = SeriesRecord(row);
      String? canon(String? value) =>
          value == null ? null : groups.canonical(value);
      bool same(String key) => canon(row[key]) == canon(target.json[key]);
      _check(
        next.type == target.type &&
            (!target.current || next.current) &&
            same('attributed_to_id') &&
            switch (next.type) {
              'names' ||
              'aliases' ||
              'disambiguators' => target.subject == next.subject,
              'state_slots' =>
                same('entity_id') && target.json['slot'] == row['slot'],
              'core_traits' => same('entity_id'),
              'relationships' =>
                same('source_id') &&
                    same('target_id') &&
                    row['category'] == target.json['category'],
              'identity_links' => {
                target.source,
                target.target,
              }.containsAll([next.source, next.target]),
              'scenes' =>
                target.json['temporal_context'] == row['temporal_context'],
              _ => false,
            },
        '$id: incompatible replacement for ${target.id}',
      );
  }
  return !target.explicit ||
      change.action == TransitionAction.updateClue ||
      (change.json['assertion'] == 'explicit' &&
          (change.replacement == null ||
              records[change.replacement]!['assertion'] == 'explicit'));
}

void validateEntityKinds(SeriesRecord fact, Map<String, String> kinds) {
  final row = fact.json;
  switch (fact.type) {
    case 'state_slots':
      final slot = SlotKey.values.firstWhere((k) => k.key == row['slot']);
      _check(
        kinds[fact.subject] == slot.owner.name,
        'Invalid ${slot.key} owner ${fact.subject}',
      );
    case 'scenes':
      if (row['location_id'] case String id) {
        _check(kinds[id] == 'location', 'Invalid scene location $id');
      }
      for (final id in row['participant_ids'] as List) {
        _check(kinds[id] != 'location', 'Location $id cannot be a participant');
      }
    case 'relationships' || 'identity_links':
      _check(fact.source != fact.target, 'Self-reference in ${fact.type}');
      if (fact.type == 'identity_links') {
        _check(
          kinds[fact.source] == kinds[fact.target],
          'Linked entities must have the same kind',
        );
      }
  }
}
