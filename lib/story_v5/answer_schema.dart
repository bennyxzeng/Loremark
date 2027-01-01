import 'series_model.dart';

/// Model answers use only the JSON Schema features shared by OpenAI strict
/// outputs, Claude and the subscription CLIs: named objects, arrays, enums
/// and nullable text. Every field is required, even when null or empty.
/// Lengths, counts, uniqueness and rules across fields are checked locally.
///
/// Keep a schema the same for every passage. Providers cache the prompt and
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
