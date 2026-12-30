import 'series_model.dart';

/// Four disjoint counts. Reasoning is part of output. Unknown usage stays
/// null at the call site rather than being estimated from prompt bytes.
class Tokens {
  const Tokens(this.input, this.write, this.read, this.output);
  const Tokens.zero() : this(0, 0, 0, 0);

  final int input, write, read, output;
  int get total => input + write + read + output;

  factory Tokens.parse(Json data) {
    int count(String key) {
      final n = data[key];
      if (n is int && n >= 0) return n;
      throw FormatException('Invalid token count for $key');
    }

    final bill = Tokens(
      count('uncached_input_tokens'),
      count('cache_write_tokens'),
      count('cache_read_tokens'),
      count('output_tokens'),
    );
    require(
      !data.containsKey('total_tokens') || data['total_tokens'] == bill.total,
      'Token total mismatch',
    );
    return bill;
  }

  Tokens operator +(Tokens other) => Tokens(
    input + other.input,
    write + other.write,
    read + other.read,
    output + other.output,
  );

  Json get counts => {
    'uncached_input_tokens': input,
    'cache_write_tokens': write,
    'cache_read_tokens': read,
    'output_tokens': output,
    'total_tokens': total,
  };

  /// Explanatory heuristic only. Neither estimation nor billing uses it.
  Json observed({int section = 0, int background = 0, int review = 0}) {
    return {
      ...counts,
      if (total > 100000) ...{
        'token_observation_exceeded': true,
        'main_cause': output >= 20000
            ? 'high_output'
            : review > 40000 || review > section && review > background
            ? 'large_review'
            : background > 45000 || background > section
            ? 'large_background'
            : 'long_section',
      },
    };
  }
}
