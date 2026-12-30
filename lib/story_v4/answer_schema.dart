import 'series_model.dart';

/// Model answers use only the JSON Schema features shared by OpenAI strict
/// outputs, Claude and the subscription CLIs: named objects, arrays, enums
/// and nullable text. Every field is required, even when null or empty.
/// Lengths, counts, uniqueness and rules across fields are checked locally.
///
/// Keep a schema the same for every chapter. Providers cache the prompt and
/// the compiled schema by its exact text.
const textSchema = {'type': 'string'};
const nullableText = {
  'anyOf': [
    {'type': 'string'},
    {'type': 'null'},
  ],
};

Json choiceSchema(Iterable<String> values) => {
  'type': 'string',
  'enum': values.toList(),
};

Json listSchema(Json items) => {'type': 'array', 'items': items};

Json objectSchema(Map<String, Json> fields) => {
  'type': 'object',
  'additionalProperties': false,
  'required': fields.keys.toList(),
  'properties': fields,
};

const _citation = ['paragraph_id', 'quote'];
final citationSchema = listSchema(
  objectSchema({for (final key in _citation) key: textSchema}),
);

/// Not every provider enforces a schema, so a missing field is an error here
/// too. It never becomes a silent default.
Json answerObject(dynamic value, Iterable<String> fields, String at) {
  if (value is! Json) throw FormatException('Expected an object at $at');
  final missing = fields.where((k) => !value.containsKey(k));
  require(missing.isEmpty, 'Missing fields $missing at $at');
  final unknown = value.keys.where((k) => !fields.contains(k));
  require(unknown.isEmpty, 'Unknown fields $unknown at $at');
  return value;
}

/// The timeline log stores each citation as [paragraph_id, quote].
List<List<String>> decodeCitations(dynamic value, String at) {
  if (value is! List) throw FormatException('Expected citations at $at');
  return [
    for (final item in value)
      if (answerObject(item, _citation, at) case final cite)
        [for (final key in _citation) textOf(cite[key], '$at.$key')],
  ];
}

const reviewActions = [
  'keep',
  'drop_edge',
  'drop_change',
  'rewrite_neutral',
  'drop',
  'link',
  'remap',
  'retract',
  'resolve',
  'associate',
  'confirm',
  'update_vital',
];

/// [text] is a neutral phrase or a new vital status. Which operands an action
/// takes, and which actions a question allows, is checked against the plan.
final reviewSchema = objectSchema({
  'decisions': listSchema(
    objectSchema({
      'id': textSchema,
      'action': choiceSchema(reviewActions),
      'text': nullableText,
      'evidence': citationSchema,
    }),
  ),
});

typedef Decision = ({String action, String? text, List<List<String>> evidence});

Map<String, Decision> decodeReview(Json answer) {
  final rows = answerObject(answer, ['decisions'], 'review')['decisions'];
  if (rows is! List) throw const FormatException('Expected review decisions');
  final result = <String, Decision>{};
  for (final row in rows) {
    final item = answerObject(row, [
      'id',
      'action',
      'text',
      'evidence',
    ], 'decisions');
    final id = textOf(item['id'], 'decision id');
    require(!result.containsKey(id), 'Repeated review decision $id');
    result[id] = (
      action: textOf(item['action'], '$id.action'),
      text: item['text'] == null ? null : textOf(item['text'], '$id.text'),
      evidence: decodeCitations(item['evidence'], '$id.evidence'),
    );
  }
  return result;
}
