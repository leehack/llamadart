/// Encodes [value] exactly as Python's
/// `json.dumps` does with the given formatting options.
///
/// Separators default to `, ` and `: ` for compact output or `,` and `: `
/// with nonnegative [indent]. Doubles use Python's `repr` (`1.0`, `1e-05`,
/// `1e+16`), and `NaN`, `Infinity` and `-Infinity` are written bare, as
/// `allow_nan=True` does. Map keys must be [String].
///
/// With [ensureAscii], every character outside `0x20..0x7e` is escaped, as
/// `\uXXXX` per UTF-16 code unit unless it has a short escape such as `\n`.
/// Otherwise only `"`, `\` and control characters below `0x20` are escaped.
///
/// On the web, integral doubles are integers, so `1.0` encodes as `1` there.
///
/// Throws [ArgumentError] for any other value or key type.
String pythonJsonDumps(
  Object? value, {
  bool ensureAscii = false,
  int indent = -1,
}) {
  final out = StringBuffer();
  final separator = indent < 0 ? ', ' : ',';

  void lineBreak(int depth) {
    if (indent < 0) return;
    out.write('\n');
    out.write(' ' * (indent * depth));
  }

  void writeItems<T>(
    String open,
    String close,
    Iterable<T> items,
    int depth,
    void Function(T) writeItem,
  ) {
    out.write(open);
    if (items.isNotEmpty) {
      var first = true;
      for (final item in items) {
        if (!first) out.write(separator);
        first = false;
        lineBreak(depth + 1);
        writeItem(item);
      }
      lineBreak(depth);
    }
    out.write(close);
  }

  void writeValue(Object? value, int depth) {
    switch (value) {
      case null:
        out.write('null');
      case bool():
        out.write(value ? 'true' : 'false');
      case int():
        out.write(value);
      case double():
        out.write(_floatRepr(value));
      case String():
        _writeString(out, value, ensureAscii);
      case List():
        writeItems(
          '[',
          ']',
          value,
          depth,
          (item) => writeValue(item, depth + 1),
        );
      case Map():
        writeItems('{', '}', value.entries, depth, (entry) {
          final MapEntry(:key, value: item) = entry;
          if (key is! String) {
            throw ArgumentError.value(key, 'key', 'Map keys must be String');
          }
          _writeString(out, key, ensureAscii);
          out.write(': ');
          writeValue(item, depth + 1);
        });
      default:
        throw ArgumentError.value(
          value,
          'value',
          'Object of type ${value.runtimeType} is not JSON serializable',
        );
    }
  }

  writeValue(value, 0);
  return out.toString();
}

/// Formats LFM3 d1 instructions and descriptions as llama.cpp v1.3.0 does.
///
/// Top-level strings stay literal. Strings inside lists and maps use Python
/// quoting, with the same printable code point ranges as llama.cpp.
/// On Web, integral doubles and integers share the same representation.
String pythonValueText(Object? value) {
  if (value is String) return value;
  final out = StringBuffer();

  void writeValue(Object? item, int depth) {
    if (depth >= 128) throw ArgumentError('JSON is nested too deeply.');
    switch (item) {
      case null:
        out.write('None');
      case bool():
        out.write(item ? 'True' : 'False');
      case double() when item == 0 && item.isNegative:
        out.write('-0.0');
      case int():
        out.write(item);
      case double() when item.isFinite:
        out.write(_floatRepr(item));
      case String():
        _writeReprString(out, item);
      case List():
        out.write('[');
        for (final (index, value) in item.indexed) {
          if (index > 0) out.write(', ');
          writeValue(value, depth + 1);
        }
        out.write(']');
      case Map():
        out.write('{');
        for (final (index, entry) in item.entries.indexed) {
          final MapEntry(:key, :value) = entry;
          if (key is! String) throw ArgumentError('JSON keys must be strings.');
          if (index > 0) out.write(', ');
          _writeReprString(out, key);
          out.write(': ');
          writeValue(value, depth + 1);
        }
        out.write('}');
      default:
        throw ArgumentError('Expected JSON-like data with finite numbers.');
    }
  }

  writeValue(value, 0);
  return out.toString();
}

void _writeReprString(StringBuffer out, String text) {
  final quote = text.contains("'") && !text.contains('"') ? 0x22 : 0x27;
  out.writeCharCode(quote);
  for (final rune in text.runes) {
    switch (rune) {
      case 0x09:
        out.write(r'\t');
      case 0x0a:
        out.write(r'\n');
      case 0x0d:
        out.write(r'\r');
      case _ when rune == quote || rune == 0x5c:
        out.write(r'\');
        out.writeCharCode(rune);
      case _ when rune < 0x20 || rune == 0x7f || !_isReprPrintable(rune):
        final (prefix, digits) = switch (rune) {
          <= 0xff => (r'\x', 2),
          <= 0xffff => (r'\u', 4),
          _ => (r'\U', 8),
        };
        out.write(prefix);
        out.write(rune.toRadixString(16).padLeft(digits, '0'));
      default:
        out.writeCharCode(rune);
    }
  }
  out.writeCharCode(quote);
}

// Upstream's approximation of Python isprintable for non-ASCII characters.
bool _isReprPrintable(int rune) =>
    rune < 0x80 ||
    switch (rune) {
      <= 0xa0 || 0xad || 0x1680 || 0x3000 || 0xfeff || >= 0xf0000 => false,
      >= 0x2000 && <= 0x200f ||
      >= 0x2028 && <= 0x202f ||
      >= 0x205f && <= 0x206f ||
      >= 0xfff9 && <= 0xfffb ||
      >= 0xe000 && <= 0xf8ff => false,
      _ => true,
    };

String _floatRepr(double value) {
  if (value.isNaN) return 'NaN';
  if (value.isInfinite) return value > 0 ? 'Infinity' : '-Infinity';
  if (value == 0) return value.isNegative ? '-0.0' : '0.0';

  final sign = value < 0 ? '-' : '';
  final shortest = value.abs().toStringAsExponential();
  final e = shortest.indexOf('e');
  final mantissa = shortest.substring(0, e);
  final exponent = int.parse(shortest.substring(e + 1));
  if (exponent < -4 || exponent >= 16) {
    final digits = '${exponent.abs()}'.padLeft(2, '0');
    return '$sign${mantissa}e${exponent < 0 ? '-' : '+'}$digits';
  }

  final digits = mantissa.replaceFirst('.', '');
  final point = exponent + 1;
  if (point <= 0) return '${sign}0.${'0' * -point}$digits';
  if (point >= digits.length) {
    return '$sign$digits${'0' * (point - digits.length)}.0';
  }
  return '$sign${digits.substring(0, point)}.${digits.substring(point)}';
}

void _writeString(StringBuffer out, String value, bool ensureAscii) {
  out.write('"');
  for (final unit in value.codeUnits) {
    switch (unit) {
      case 0x22:
        out.write(r'\"');
      case 0x5c:
        out.write(r'\\');
      case 0x0a:
        out.write(r'\n');
      case 0x0d:
        out.write(r'\r');
      case 0x09:
        out.write(r'\t');
      case 0x08:
        out.write(r'\b');
      case 0x0c:
        out.write(r'\f');
      default:
        if (unit < 0x20 || (ensureAscii && unit > 0x7e)) {
          out.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
        } else {
          out.writeCharCode(unit);
        }
    }
  }
  out.write('"');
}
