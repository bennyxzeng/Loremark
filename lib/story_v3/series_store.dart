import 'dart:convert';
import 'dart:io';

import '../story_update/story_book.dart' show paragraphsSha256;
import 'series_files.dart';
import 'series_inputs.dart';
import 'series_merge.dart';
import 'series_model.dart';
import 'series_snapshot.dart';
import 'series_validation.dart';

const _format = '3.0';
const _emptyCounters = {'c': 0, 'g': 0, 'l': 0, 'f': 0, 't': 0};
final _sha = RegExp(r'^[0-9a-f]{64}$');
final _section = RegExp(r'^v[1-9]\d*\.section-\d{3,}$');

void _check(bool ok, String message) {
  if (!ok) throw FormatException(message);
}

String _digest(Object? value) {
  _check(value is String && _sha.hasMatch(value), 'Invalid SHA-256');
  return value as String;
}

/// Only the registered volumes in series.json, their atomic volume_model.json
/// heads and completed briefing files are authoritative. An unreferenced
/// revision/provenance directory is harmless (e.g. SIGKILL before rename).
/// Each revision is a snapshot of ONE volume, never of the series.
class SeriesStore {
  SeriesStore(this.root);
  final Directory root;
  static final _busy = <String>{};

  /// All reads that might repair the cache and all writes share one short
  /// synchronous critical section. Never hold the lock during a model call.
  T run<T>(
    T Function(SeriesSession session) operation, {
    bool create = false,
    String? title,
    String? language,
  }) {
    if (create) root.createSync(recursive: true);
    final path = root.resolveSymbolicLinksSync();
    if (!_busy.add(path)) throw StateError('Series already in use');
    RandomAccessFile? lock;
    try {
      lock = File('$path/.series.lock').openSync(mode: FileMode.append);
      lock.lockSync();
      final index = File('$path/series.json');
      if (create) {
        _check(
          !index.existsSync() &&
              root.listSync().every((e) => e.path.endsWith('/.series.lock')),
          'Initialize a new, empty series directory.',
        );
      }
      final session = SeriesSession._(
        path,
        create
            ? {
                'schema_version': _format,
                'title': title,
                'language': language,
                'volumes': <V3Json>[],
              }
            : readObject(index),
      );
      try {
        session._load();
        // Recover a pending head before a second commit can advance it.
        if (session._dirty) session._refresh();
        final result = operation(session);
        if (result is Future) throw StateError('Use a synchronous transaction');
        if (session._dirty) session._refresh();
        return result;
      } finally {
        session._closed = true;
      }
    } finally {
      lock?.closeSync();
      _busy.remove(path);
    }
  }
}

class SeriesSession {
  SeriesSession._(this._root, this._index);
  final String _root;
  final V3Json _index;
  final _heads = <String, V3Json>{};
  final _briefings = <String, V3Json>{};
  final _sections = <V3Json>[];
  final _counters = {..._emptyCounters};
  bool _dirty = false;
  bool _closed = false;
  late String _base;
  V3Json? _next;
  V3Json? _snapshot;
  List<V3Json> get _volumes => (_index['volumes'] as List).cast<V3Json>();
  V3Json get snapshot {
    if (_snapshot case final view?) return view;
    final hash = _index['catalog_sha256'];
    if (!_dirty && hash is String) {
      try {
        final catalog = readObject(File('$_root/catalog.json'), hash);
        if (catalog.remove('base_sha256') == _base) {
          catalog.remove('schema_version');
          return _snapshot = catalog;
        }
      } on FormatException {
        // This cache can always be regenerated from the committed log.
      } on FileSystemException {
        // Missing cache or interrupted regeneration.
      }
      _dirty = true;
    }
    return _snapshot = seriesSnapshot(_sections);
  }

  // Include chapters without records or changes in the display window.
  Set<String> get recentSections => {
    for (final s in _sections.reversed.take(2)) s['section_id'] as String,
  };

  String get baseSha256 => _base;
  String? get volumeId => _next?['volume_id'];
  String? get sectionId => _next == null
      ? null
      : (_next!['targets'] as List).skip(_count(volumeId!)).firstOrNull;
  String get next => _next == null
      ? 'done'
      : sectionId == null
      ? 'briefing'
      : 'chapter';
  V3Json? get priorBriefing => _briefings.values.lastOrNull?['briefing'];
  V3Json get coverage => _next!['coverage'];
  Map<String, dynamic> get partialVolumes => {
    for (final volume in _volumes.take(_briefings.length + 1))
      if (volume['coverage']['partial'])
        volume['volume_id']: volume['coverage']['omitted_main'],
  };
  int _count(String volume) => _heads[volume]?['revision'] ?? 0;
  String _dir(String volume) => '$_root/volumes/$volume';
  File _head(String volume) => File('${_dir(volume)}/volume_model.json');
  File _briefing(String volume) =>
      File('$_root/briefings/${volume}_briefing.json');
  File _revision(String volume, int number, String hash) => File(
    '${_dir(volume)}/revisions/${number.toString().padLeft(6, "0")}-$hash.json',
  );
  File _input(String id, String hash) =>
      File('${_dir(id.split(".").first)}/inputs/$id-$hash.json');

  V3Json status() => {
    'title': _index['title'],
    'language': _index['language'],
    'next': next,
    'volume_id': volumeId,
    'section_id': sectionId,
    'base_sha256': _base,
    'counters': _counters,
    'volumes': [
      for (final v in _volumes)
        {
          ...v,
          'committed': (v['targets'] as List)
              .take(_count(v['volume_id']))
              .toList(),
          'briefing': _briefings.containsKey(v['volume_id']),
        },
    ],
  };

  // The base includes this volume's selection and input hashes and all prior
  // commitments. Registering future volumes cannot change an open request.
  void _load() {
    _check(_index['schema_version'] == _format, 'Not a v3 series');
    _base = jsonHash([_format, _index['title'], _index['language']]);
    final cached = (_index['heads'] as V3Json?) ?? {};
    for (final (i, v) in _volumes.indexed) {
      final id = 'v${i + 1}';
      _check(v['volume_id'] == id, 'Unexpected volume order at $id');
      final targets = (v['targets'] as List).cast<String>();
      _check(
        targets.isNotEmpty &&
            targets.every((s) => _section.hasMatch(s) && s.startsWith('$id.')),
        'Invalid targets in $id',
      );
      _check(
        _index['volume_sha256'][id] == jsonHash(v),
        'Metadata mismatch in $id',
      );
      final cachedHead = cached[id]?['head'];
      final cachedBriefing = cached[id]?['briefing'];
      final hasHead = _head(id).existsSync();
      if (!hasHead) _check(cachedHead == null, 'Missing committed $id head');
      if (_next != null) {
        _check(
          !hasHead && !_briefing(id).existsSync(),
          'Unexpected $id progress before handoff',
        );
        continue;
      }
      _base = jsonHash([_base, v]);
      if (hasHead) {
        final source = _head(id).readAsStringSync();
        final head = parseObject(source, id);
        final hash = textHash(source);
        final revision = head['revision'] as int;
        _check(
          revision > 0 &&
              revision <= targets.length &&
              head['volume_id'] == id &&
              head['volume_base'] == _base,
          'Invalid $id revision or base',
        );
        final previous = (head['previous'] as List).cast<String>();
        _check(
          previous.length == revision - 1 &&
              (cachedHead == hash || cachedHead == previous.lastOrNull),
          'Head rollback or broken chain at $id',
        );
        readObject(_revision(id, revision, hash), hash);
        final local = (head['sections'] as List).cast<V3Json>();
        _check(local.length == revision, 'Incorrect revision length in $id');
        for (final (n, section) in local.indexed) {
          _check(
            section['section_id'] == targets[n],
            'Invalid section order in $id',
          );
          _append(section);
        }
        _heads[id] = head;
        _base = hash;
      }
      if (_briefing(id).existsSync()) {
        final b = readObject(_briefing(id), cachedBriefing);
        _check(
          _count(id) == targets.length &&
              b['volume_id'] == id &&
              b['base_sha256'] == _base &&
              jsonHash(b['coverage']) == jsonHash(v['coverage']),
          'Invalid or premature briefing for $id',
        );
        _briefings[id] = b;
        _base = jsonHash(b);
      } else {
        _check(cachedBriefing == null, 'Missing committed briefing for $id');
        _next = v;
      }
    }
    _dirty =
        _index['base_sha256'] != _base ||
        jsonEncode(_index['counters']) != jsonEncode(_counters) ||
        !File('$_root/catalog.json').existsSync();
  }

  void _append(V3Json section) {
    for (final table in ['entities', 'records', 'transitions']) {
      for (final row in section[table]) {
        final id = row['id'] as String;
        final number = int.parse(id.substring(1));
        _check(number == (_counters[id[0]]! + 1), 'ID sequence broken at $id');
        _counters[id[0]] = number;
      }
    }
    _sections.add(section);
    _snapshot = null;
  }

  void _refresh() {
    _index.addAll({
      'heads': {
        for (final entry in _heads.entries)
          entry.key: {
            'head': jsonHash(entry.value),
            if (_briefings[entry.key] case final b?) 'briefing': jsonHash(b),
          },
      },
      'counters': _counters,
      'base_sha256': _base,
    });
    // Write the derived catalog first. A crash before updating series.json
    // leaves its old base, forcing recovery on the next successful command.
    final catalog = jsonEncode({
      'schema_version': _format,
      'base_sha256': _base,
      ...snapshot,
    });
    writeSeriesFile(File('$_root/catalog.json'), catalog);
    _index['catalog_sha256'] = textHash(catalog);
    writeSeriesFile(File('$_root/series.json'), jsonEncode(_index));
    _dirty = false;
  }

  void rebuild() => _dirty = true;

  void addVolume(
    SeriesInputs book, {
    List<String>? sections,
    String? through,
    bool includeBonus = false,
  }) {
    _check(!_closed, 'Closed series transaction');
    final id = 'v${_volumes.length + 1}';
    _check(
      !_volumes.any((v) => v['epub_sha256'] == book.description['epub_sha256']),
      'This EPUB is already registered.',
    );
    _check(
      !_head(id).existsSync() && !_briefing(id).existsSync(),
      'Unregistered $id commitment',
    );
    final volume = book.select(
      id,
      sections: sections,
      through: through,
      includeBonus: includeBonus,
    );
    final inputs = <String, String>{};
    for (final entry in book.chapters.entries) {
      final section = '$id.${entry.key}';
      final text = jsonEncode({...entry.value, 'section_id': section});
      inputs[section] = textHash(text);
      writeSeriesFile(_input(section, inputs[section]!), text, immutable: true);
    }
    volume['inputs'] = inputs;
    _volumes.add(volume);
    (_index['volume_sha256'] ??= <String, String>{})[id] = jsonHash(volume);
    if (_next == null) {
      _next = volume;
      _base = jsonHash([_base, volume]);
    }
    _dirty = true;
  }

  String inputHash(String id) => _digest(_volume(id)['inputs'][id]);
  V3Json _volume(String section) => _volumes.firstWhere(
    (v) => v['volume_id'] == section.split('.').first,
    orElse: () => throw FormatException('No such volume for $section'),
  );

  Map<String, String> paragraphs(String id) {
    _check(_section.hasMatch(id), 'Invalid section $id');
    final hash = inputHash(id);
    final input = readObject(_input(id, hash), hash);
    final rows = (input['paragraphs'] as List).cast<V3Json>();
    _check(
      input['section_id'] == id &&
          input['book_sha256'] == _volume(id)['epub_sha256'] &&
          paragraphsSha256(rows) == input['text_sha256'],
      'Input mismatch at $id',
    );
    return {for (final row in rows) row['id']: row['text']};
  }

  /// Provenance includes exactly the bytes consumed at validation time. Keep
  /// file names internal, and bind the full set to the committed head by hash.
  String _archive(Map<String, String> files) {
    _check(!_closed, 'Closed series transaction');
    final checksums = {
      for (final name in files.keys) name: textHash(files[name]!),
    };
    final hash = jsonHash(checksums);
    final dir = '${_dir(volumeId!)}/provenance/$hash';
    for (final entry in files.entries) {
      _check(_artifact.hasMatch(entry.key), 'Invalid provenance filename');
      writeSeriesFile(File('$dir/${entry.key}'), entry.value, immutable: true);
    }
    writeSeriesFile(
      File('$dir/checksums.json'),
      jsonEncode(checksums),
      immutable: true,
    );
    return hash;
  }

  static final _artifact = RegExp(
    r'^(?:reconcile-[0-9]+/)?[a-z_]+\.(?:json|txt)$',
  );

  V3Json commitChapter({
    required V3Json draft,
    List<V3Json> diagnostics = const [],
    required Set<String> visibleIds,
    required Map<String, String> entityRemap,
    required Map<String, String> artifacts,
    void Function()? onValidated,
  }) {
    _check(next == 'chapter', 'No pending chapter');
    final volume = volumeId!;
    final id = sectionId!;
    final result = mergeChapter(
      sections: _sections,
      sectionId: id,
      paragraphs: paragraphs(id),
      draft: draft,
      visibleIds: visibleIds,
      counters: {..._counters},
      entityRemap: entityRemap,
    );
    onValidated?.call();
    final hash = _archive({
      ...artifacts,
      'merge.json': jsonEncode({
        'merge_version': currentMergeVersion,
        'diagnostics': diagnostics,
        'draft': draft,
        'visible_ids': visibleIds.toList()..sort(),
        'entity_remap': entityRemap,
        'id_map': result.idMap,
        'repairs': result.repairs,
      }),
    });
    final prior = _heads[volume];
    final n = _count(volume) + 1;
    final head = <String, dynamic>{
      'schema_version': _format,
      'volume_id': volume,
      'volume_base': prior?['volume_base'] ?? _base,
      'previous': [
        if (prior != null) ...[...prior['previous'], _base],
      ],
      'revision': n,
      'sections': [...?prior?['sections'], result.section],
      'provenance_sha256': hash,
    };
    final text = jsonEncode(head);
    final digest = textHash(text);
    _append(result.section);
    writeSeriesFile(_revision(volume, n, digest), text, immutable: true);
    writeSeriesFile(_head(volume), text); // Sole chapter commit point.
    _heads[volume] = head;
    _base = digest;
    _dirty = true;
    return {
      'status': 'committed',
      'volume_id': volume,
      'section_id': id,
      'revision': n,
      'id_map': result.idMap,
      'repairs': result.repairs,
      'diagnostics': diagnostics,
      'base_sha256': digest,
    };
  }

  V3Json commitBriefing({
    required V3Json answer,
    required Set<String> visibleIds,
    required Map<String, String> artifacts,
  }) {
    _check(next == 'briefing', 'Briefing requires all target sections');
    validateBriefing(answer, snapshot, visibleIds: visibleIds);
    final volume = volumeId!;
    final briefing = <String, dynamic>{
      'schema_version': _format,
      'volume_id': volume,
      'coverage': coverage,
      'base_sha256': _base,
      'provenance_sha256': _archive(artifacts),
      'briefing': answer,
    };
    writeSeriesFile(_briefing(volume), jsonEncode(briefing), immutable: true);
    _briefings[volume] = briefing;
    _base = jsonHash(briefing);
    _dirty = true;
    final subsequent = _volumes.skip(_briefings.length).firstOrNull;
    _next = subsequent;
    if (subsequent != null) _base = jsonHash([_base, subsequent]);
    return {
      'status': 'committed',
      'volume_id': volume,
      'section_id': null,
      'base_sha256': _base,
    };
  }

  /// Validate every archived byte, then replay from the adjudicated draft,
  /// independent of the current retrieval heuristics, prompts, and assets.
  V3Json replay() {
    final seen = <V3Json>[];
    var inputs = 0;
    var counters = {..._emptyCounters};
    for (final volume in _volumes) {
      final id = volume['volume_id'] as String;
      for (final section in (volume['inputs'] as Map).keys) {
        paragraphs(section);
        inputs++;
      }
      final head = _heads[id];
      if (head == null) continue;
      final hashes = <String>[...head['previous'], jsonHash(head)];
      var base = head['volume_base'] as String;
      for (final (i, hash) in hashes.indexed) {
        final rev = readObject(_revision(id, i + 1, _digest(hash)), hash);
        final section = volume['targets'][i] as String;
        _check(
          rev['revision'] == i + 1 &&
              rev['volume_id'] == id &&
              rev['volume_base'] == head['volume_base'] &&
              jsonHash(rev['previous']) == jsonHash(hashes.take(i).toList()) &&
              jsonHash(rev['sections']) ==
                  jsonHash((head['sections'] as List).take(i + 1).toList()),
          'Broken revision chain at $section',
        );
        final files = _verifyRun(rev, base, section);
        final merge = parseObject(files['merge.json']!, 'merge.json');
        final result = mergeChapter(
          sections: seen,
          mergeVersion: switch (merge['merge_version']) {
            null when !merge.containsKey('merge_version') => 1,
            int v => v,
            _ => throw FormatException('Invalid merge version at $section'),
          },
          sectionId: section,
          paragraphs: paragraphs(section),
          draft: merge['draft'],
          visibleIds: (merge['visible_ids'] as List).cast<String>().toSet(),
          counters: counters,
          entityRemap: (merge['entity_remap'] as Map).cast<String, String>(),
        );
        _check(
          jsonHash(result.section) == jsonHash(head['sections'][i]) &&
              jsonHash(result.idMap) == jsonHash(merge['id_map']) &&
              jsonHash(result.repairs) == jsonHash(merge['repairs']),
          'Replay mismatch at $section',
        );
        seen.add(result.section);
        counters = result.counters;
        base = hash;
      }
      if (_briefings[id] case final b?) {
        final files = _verifyRun(b, base, null);
        final manifest = parseObject(files['manifest.json']!, 'manifest.json');
        final answer = parseObject(files['answer.json']!, 'answer.json');
        _check(
          jsonHash(answer) == jsonHash(b['briefing']),
          'Briefing mismatch at $id',
        );
        validateBriefing(
          answer,
          seriesSnapshot(seen),
          visibleIds: (manifest['visible_ids'] as List).cast<String>().toSet(),
        );
      }
    }
    return {
      'verified_inputs': inputs,
      'replayed_sections': seen.length,
      'verified_briefings': _briefings.length,
      'base_sha256': _base,
    };
  }

  Map<String, String> _verifyRun(
    V3Json revision,
    String base,
    String? section,
  ) {
    final id = revision['volume_id'];
    final hash = _digest(revision['provenance_sha256']);
    final dir = '${_dir(id)}/provenance/$hash';
    final checksums = readObject(File('$dir/checksums.json'), hash);
    final files = <String, String>{};
    for (final entry in checksums.entries) {
      _check(_artifact.hasMatch(entry.key), 'Invalid provenance filename');
      final text = File('$dir/${entry.key}').readAsStringSync();
      _check(
        textHash(text) == entry.value,
        'Provenance mismatch in $dir/${entry.key}',
      );
      files[entry.key] = text;
    }
    final m = parseObject(files['manifest.json']!, 'manifest.json');
    _check(
      m['volume_id'] == id &&
          m['section_id'] == section &&
          m['base_sha256'] == base &&
          m['request_sha256'] == checksums['request.txt'] &&
          (section == null || m['input_sha256'] == inputHash(section)),
      'Stale provenance at $id ($section)',
    );
    return files;
  }

  V3Json inspect({String? at, String? entity}) {
    final pos = at?.split(':');
    final id = pos?.first;
    final paragraph = pos?.length == 2 ? pos!.last : null;
    final index = id == null
        ? _sections.length - 1
        : _sections.indexWhere((s) => s['section_id'] == id);
    _check(
      at == null || (index >= 0 && pos!.length <= 2),
      'Unknown committed position $at',
    );
    if (paragraph != null) {
      _check(
        paragraphs(id!).containsKey(paragraph),
        'Unknown paragraph at $at',
      );
    }
    final prefix = _sections.take(index + 1).toList();
    final view = seriesSnapshot(prefix, sectionId: id, paragraphId: paragraph);
    final ids = <String>{?entity};
    if (entity != null) {
      for (final group in view['identity_groups']) {
        if (group.contains(entity)) ids.addAll((group as List).cast<String>());
      }
    }
    bool related(V3Json row) =>
        entity == null || referencedEntities(row).any(ids.contains);
    final records = (view['records'] as List)
        .cast<V3Json>()
        .where(related)
        .toList();
    final history = (view['history'] as List)
        .cast<V3Json>()
        .where(related)
        .toList();
    final facts = history.map((r) => r['id']).toSet();
    final briefings = <V3Json>[];
    for (final b in _briefings.values) {
      final v = _heads[b['volume_id']]!;
      final last = v['sections'].last['section_id'];
      if (!prefix.any((s) => s['section_id'] == last)) break;
      if (id == last &&
          paragraph != null &&
          paragraph != paragraphs(id!).keys.last) {
        break;
      }
      briefings.add(b);
    }
    return {
      'at': at ?? prefix.lastOrNull?['section_id'],
      'entities': [
        for (final e in view['entities'])
          if (entity == null || ids.contains(e['id'])) e,
      ],
      'identity_groups': [
        for (final g in view['identity_groups'])
          if (entity == null || g.contains(entity)) g,
      ],
      'records': records,
      'history': history,
      'transitions': [
        for (final t in view['transitions'])
          if (entity == null || facts.contains(t['target_record_id'])) t,
      ],
      'scenes': records.where((r) => r['type'] == 'scenes').toList(),
      'open_mysteries': records.where((r) => r['type'] == 'mysteries').toList(),
      'briefings': briefings,
    };
  }
}
