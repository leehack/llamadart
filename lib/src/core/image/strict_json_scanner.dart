import 'dart:convert';

/// Decodes JSON with unique object keys and a maximum nesting depth of 32.
Object? decodeStrictImageJson(String text) {
  final value = jsonDecode(text);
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
