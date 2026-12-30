import 'dart:convert';

import 'answer_schema.dart';
import 'briefing_validation.dart';
import 'compact_codec.dart';
import 'series_model.dart';

/// A local operating budget for the selected provider/model. No advertised
/// context size is assumed to be available to the prompt.
class RequestWindow {
  const RequestWindow({
    this.provider,
    this.model,
    this.tokens = 160000,
    this.draftReserve = 32000,
    this.reviewReserve = 12000,
    this.briefingReserve = 16000,
    this.tokensPerByte = 0.60,
    this.bufferPercent = 15,
    this.maxBytes,
  });

  final String? provider, model;
  final int tokens, draftReserve, reviewReserve, briefingReserve, bufferPercent;
  final double tokensPerByte;
  final int? maxBytes;

  int reserve(String stage) => switch (stage) {
    'draft' => draftReserve,
    'review' => reviewReserve,
    'briefing' => briefingReserve,
    _ => throw ArgumentError(stage),
  };

  int limit(String stage) {
    require(
      tokens > 0 &&
          draftReserve >= 24000 &&
          reviewReserve >= 8000 &&
          briefingReserve >= 12000 &&
          tokensPerByte.isFinite &&
          tokensPerByte > 0 &&
          bufferPercent >= 0 &&
          bufferPercent < 100 &&
          (maxBytes == null || maxBytes! > 0),
      'Invalid window, estimate, buffer or output reserve (minimum 24000/8000/12000)',
    );
    return (tokens - reserve(stage)) * (100 - bufferPercent) ~/ 100;
  }

  // The schema goes out next to the prompt and takes the same input space.
  static final _schemaBytes = {
    for (final e in {
      'draft': chapterSchema,
      'review': reviewSchema,
      'briefing': briefingSchema,
    }.entries)
      e.key: utf8.encode(jsonEncode(e.value)).length,
  };

  int estimate(String stage, int bytes) =>
      ((bytes + _schemaBytes[stage]!) * tokensPerByte).ceil();

  bool fits(String stage, int bytes) =>
      estimate(stage, bytes) <= limit(stage) &&
      (maxBytes == null || bytes <= maxBytes!);

  Json check(
    String stage,
    int bytes, {
    int section = 0,
    int background = 0,
    int questions = 0,
  }) {
    final input = estimate(stage, bytes), safe = limit(stage);
    final warnings = <String>[];
    if (stage == 'draft') {
      if (section > 150000 || input * 10 >= safe * 9) {
        warnings.add('long_section_red');
      } else if (section > 100000) {
        warnings.add('long_section_yellow');
      }
    }
    if (stage == 'review' && (questions > 20 || bytes > 40000)) {
      warnings.add('oversized_review');
    }
    if (!fits(stage, bytes)) {
      throw FormatException(
        'Request exceeds input window ($stage). Suspected oversized input or insufficient output reserve. '
        'section_bytes=$section background_bytes=$background request_bytes=$bytes '
        'questions=$questions estimated_input_tokens=$input safe_input_tokens=$safe '
        'window_tokens=$tokens reserve=${reserve(stage)} max_request_bytes=$maxBytes warnings=$warnings',
      );
    }
    return {
      'provider': ?provider,
      'model': ?model,
      'window_tokens': tokens,
      'reserve': reserve(stage),
      'tokens_per_byte': tokensPerByte,
      'buffer_percent': bufferPercent,
      'estimated_input_tokens': input,
      'safe_input_tokens': safe,
      'max_request_bytes': maxBytes,
      'warnings': warnings,
    };
  }
}
