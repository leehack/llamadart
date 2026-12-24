import 'dart:convert';

/// Decodes JSON with unique object keys and a maximum nesting depth of 32.
Object? decodeStrictImageJson(String text) => _decodeImageJson(text);

/// Decodes Diffusers scheduler JSON, including Python's non-finite values.
Object? decodeDiffusersSchedulerJson(String text) {
  final strings = <String>{};
  final nonFinite = <RegExpMatch>[];
  for (final match in _schedulerToken.allMatches(text)) {
    final token = match[0]!;
    if (token.startsWith('"')) {
      strings.add(jsonDecode(token) as String);
    } else if (_nonFiniteValues.containsKey(token)) {
      final next = text.indexOf(_nonWhitespace, match.end);
      if (next >= 0 && text[next] == ':') {
        throw const FormatException('Expected a quoted JSON object key.');
      }
      nonFinite.add(match);
    }
  }
  if (nonFinite.isEmpty) return decodeStrictImageJson(text);

  // Use temporary strings that cannot match any decoded input string, even
  // when the input uses escapes to spell a marker.
  final markers = <String, String>{};
  final values = <String, double>{};
  var sequence = 0;
  for (final MapEntry(key: token, value: value) in _nonFiniteValues.entries) {
    String marker;
    do {
      marker = '#diffusers-nonfinite-${sequence++}';
    } while (strings.contains(marker));
    markers[token] = marker;
    values[marker] = value;
  }

  final normalized = StringBuffer();
  var start = 0;
  for (final match in nonFinite) {
    normalized
      ..write(text.substring(start, match.start))
      ..write(jsonEncode(markers[match[0]]));
    start = match.end;
  }
  normalized.write(text.substring(start));
  return _decodeImageJson(
    normalized.toString(),
    reviver: (_, value) => value is String ? values[value] ?? value : value,
  );
}

final _schedulerToken = RegExp(
  r'"(?:[^"\\]|\\[\s\S])*"|"|[^" \t\r\n{}\[\],:]+',
);
final _nonWhitespace = RegExp(r'[^ \t\r\n]');
const _nonFiniteValues = {
  'NaN': double.nan,
  'Infinity': double.infinity,
  '-Infinity': double.negativeInfinity,
};

Object? _decodeImageJson(
  String text, {
  Object? Function(Object?, Object?)? reviver,
}) {
  final value = jsonDecode(text, reviver: reviver);
  var i = 0;
  void space() {
    while (i < text.length && ' \t\r\n'.contains(text[i])) {
      i++;
    }
  }

  String string() {
    final start = i++;
    while (i < text.length) {
      if (text[i] == '\\') {
        i += 2;
      } else if (text[i++] == '"') {
        return jsonDecode(text.substring(start, i)) as String;
      }
    }
    throw const FormatException('Unterminated JSON string.');
  }

  void scan(int depth) {
    if (depth > 32) {
      throw const FormatException('JSON nesting exceeds supported depth.');
    }
    space();
    final c = text[i];
    if (c == '{') {
      i++;
      space();
      final keys = <String>{};
      if (text[i] == '}') {
        i++;
        return;
      }
      while (true) {
        space();
        final key = string();
        if (!keys.add(key)) {
          throw const FormatException('Duplicate JSON object key.');
        }
        space();
        i++;
        scan(depth + 1);
        space();
        if (text[i++] == '}') return;
      }
    } else if (c == '[') {
      i++;
      space();
      if (text[i] == ']') {
        i++;
        return;
      }
      while (true) {
        scan(depth + 1);
        space();
        if (text[i++] == ']') return;
      }
    } else if (c == '"') {
      string();
    } else {
      while (i < text.length && !',]} \t\r\n'.contains(text[i])) {
        i++;
      }
    }
  }

  scan(0);
  return value;
}
