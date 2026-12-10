/// Follows one JSON value as its text arrives and reports where it ends, so
/// a frame terminator is searched for only after it: a protocol marker inside
/// one of the value's strings is text.
final class JsonValueScanner {
  var _started = false;
  var _complete = false;
  var _depth = 0;
  var _inString = false;
  var _escaped = false;

  /// Whether a terminator search can begin.
  bool get isComplete => _complete;

  /// Consumes [text] from [from], continuing where earlier calls stopped, and
  /// returns the offset after the value: [text]'s length while it is
  /// unfinished. Syntax is not validated. A value that starts with neither a
  /// string nor a container ends where it starts, since it holds no string.
  int consume(String text, [int from = 0]) {
    var i = from;
    while (i < text.length && !_complete) {
      final unit = text.codeUnitAt(i);
      if (!_started) {
        if (unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D) {
          i++;
          continue;
        }
        _started = true;
        if (unit == 0x22) {
          _inString = true;
        } else if (unit == 0x7B || unit == 0x5B) {
          _depth = 1;
        } else {
          _complete = true;
          break;
        }
        i++;
        continue;
      }
      i++;
      if (_inString) {
        if (_escaped) {
          _escaped = false;
        } else if (unit == 0x5C) {
          _escaped = true;
        } else if (unit == 0x22) {
          _inString = false;
          _complete = _depth == 0;
        }
      } else if (unit == 0x22) {
        _inString = true;
      } else if (unit == 0x7B || unit == 0x5B) {
        _depth++;
      } else if (unit == 0x7D || unit == 0x5D) {
        _complete = --_depth == 0;
      }
    }
    return i;
  }
}
