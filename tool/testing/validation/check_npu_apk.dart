import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart' hide ZLibDecoder;
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const _assets = 'assets/llamadart_npu/';
const _libraries = 'lib/arm64-v8a/';
const _metadataLimit = 1024 * 1024;
const _options = ['--apk', '--profile', '--kit', '--help'];

void main(List<String> args) {
  final paths = _parsePaths(args);
  if (paths == null) return;
  try {
    verifyNpuApk(
      File(paths['apk']!),
      readJsonMap(File(paths['profile']!)),
      readJsonMap(File(paths['kit']!)),
    );
    stdout.writeln('NPU APK model delivery and library hashes verified');
    // Any failure, an Error included, rejects the APK with exit code 1.
    // ignore: avoid_catches_without_on_clauses
  } catch (error) {
    stderr.writeln(error is FormatException ? error.message : error);
    exitCode = 1;
  }
}

/// Reads a UTF-8 JSON object with the grammar Python's `json` module accepts.
Map readJsonMap(File file) {
  final decoded = _JsonReader(_decodeUtf8(file.readAsBytesSync())).read();
  if (decoded is! Map) {
    throw const FormatException('Expected a JSON object');
  }
  return decoded;
}

Map<String, String>? _parsePaths(List<String> args) {
  const usage =
      'usage: check_npu_apk.dart [-h] --apk APK --profile PROFILE --kit KIT';
  Map<String, String>? reject(String message) {
    stderr.writeln('$usage\ncheck_npu_apk.dart: error: $message');
    exitCode = 2;
    return null;
  }

  final result = <String, String>{};
  final unknown = <String>[];
  var positionalOnly = false;
  for (var i = 0; i < args.length; i++) {
    final argument = args[i];
    if (!positionalOnly && argument == '--') {
      positionalOnly = true;
      continue;
    }
    if (positionalOnly || !_looksLikeOption(argument)) {
      unknown.add(argument);
      continue;
    }
    final equal = argument.indexOf('=');
    final option = equal < 0 ? argument : argument.substring(0, equal);
    final matches = option == '-h' ? ['--help'] : _optionMatches(option);
    if (matches.isEmpty) {
      unknown.add(argument);
      continue;
    }
    if (matches.length > 1) {
      return reject(
        'ambiguous option: $option could match ${matches.join(', ')}',
      );
    }
    final flag = matches.single.substring(2);
    if (flag == 'help') {
      stdout.writeln('''$usage

Stream-verify the dispatch kit and the model delivery policy of a validation APK.

options:
  -h, --help         show this help message and exit
  --apk APK
  --profile PROFILE
  --kit KIT''');
      return null;
    }
    if (equal >= 0) {
      result[flag] = argument.substring(equal + 1);
    } else if (i + 1 < args.length && !_looksLikeOption(args[i + 1])) {
      result[flag] = args[++i];
    } else {
      return reject('argument --$flag: expected one argument');
    }
  }
  final missing = const [
    'apk',
    'profile',
    'kit',
  ].where((flag) => !result.containsKey(flag));
  if (missing.isNotEmpty) {
    return reject(
      'the following arguments are required: ${missing.map((flag) => '--$flag').join(', ')}',
    );
  }
  if (unknown.isNotEmpty) {
    return reject('unrecognized arguments: ${unknown.join(' ')}');
  }
  return result;
}

List<String> _optionMatches(String option) => !option.startsWith('--')
    ? const []
    : _options.contains(option)
    ? [option]
    : _options.where((known) => known.startsWith(option)).toList();

// Like argparse, a negative number or an argument with a space is a value.
bool _looksLikeOption(String argument) {
  if (argument.length < 2 || argument[0] != '-') return false;
  final equal = argument.indexOf('=');
  if (argument == '-h' ||
      _optionMatches(
        equal < 0 ? argument : argument.substring(0, equal),
      ).isNotEmpty) {
    return true;
  }
  return !RegExp(r'^-\.?\d').hasMatch(argument) && !argument.contains(' ');
}

/// Verifies the installed model and vendor library inputs of one APK.
///
/// The archive is read the way Python's `zipfile` reads it, including its
/// consistency checks between the central directory and local headers.
void verifyNpuApk(File apk, Map profile, Map kit) {
  final archive = _ZipReader(apk);
  try {
    final names = [for (final entry in archive.entries) entry.name];
    if (names.length != names.toSet().length) {
      throw const FormatException('Duplicate APK entries');
    }
    final embedded = _readEmbeddedJson(archive, '${_assets}profile.json');
    for (final key in ['id', 'model', 'npu_target']) {
      if (!embedded.containsKey(key) ||
          !profile.containsKey(key) ||
          !_jsonEqual(embedded[key], profile[key])) {
        throw const FormatException('Embedded NPU profile differs');
      }
    }
    if (!_jsonEqual(
      _readEmbeddedJson(archive, '${_assets}npu-kit.json'),
      kit,
    )) {
      throw const FormatException('Embedded kit manifest differs');
    }
    final target = profile['npu_target'];
    final libraries = kit['libraries'];
    if (target is! Map || target['libraries'] is! Map || libraries is! Map) {
      throw const FormatException('Invalid NPU library inventory');
    }
    final locked = target['libraries'] as Map;
    if (!_sameNames(libraries.keys, locked.keys)) {
      throw const FormatException('Kit inventory differs from profile');
    }
    final apkNames = names
        .where(
          (name) => const [
            'libLiteRtDispatch_',
            'libLlamadartVendor_',
            'libQnn',
          ].any((prefix) => name.startsWith('$_libraries$prefix')),
        )
        .map((name) => name.substring(_libraries.length));
    if (!_sameNames(apkNames, libraries.keys)) {
      throw const FormatException('Unexpected NPU libraries in APK');
    }
    final expected = <String, Object?>{};
    switch (target.containsKey('model_delivery')
        ? target['model_delivery']
        : 'apk_asset') {
      case 'apk_asset':
        expected['${_assets}model.litertlm'] = profile['model'];
      case 'app_private_stage':
        if (names.any(
          (name) => name.startsWith(_assets) && name.endsWith('.litertlm'),
        )) {
          throw const FormatException(
            'App-private staged APK contains a model',
          );
        }
      default:
        throw const FormatException('Unknown NPU model delivery');
    }
    for (final MapEntry(:key, :value) in libraries.entries) {
      if (key is! String || p.posix.basename(key) != key) {
        throw const FormatException('Unsafe library name');
      }
      final lock = locked[key];
      if (lock is! Map || value is! Map) {
        throw const FormatException('Invalid NPU library record');
      }
      if (lock.containsKey('sha256') &&
          !_jsonEqual(value['sha256'], lock['sha256'])) {
        throw const FormatException('Audited library differs');
      }
      expected['$_libraries$key'] = value;
    }
    for (final MapEntry(key: name, value: record) in expected.entries) {
      final entry = archive.entry(name);
      if (record is! Map || !_jsonEqual(entry.fileSize, record['bytes'])) {
        throw const FormatException('APK entry size differs');
      }
      final digest = _DigestSink();
      final hash = sha256.startChunkedConversion(digest);
      archive.extract(entry, hash.add);
      hash.close();
      if (digest.value.toString() != record['sha256']) {
        throw const FormatException('APK entry hash differs');
      }
    }
  } finally {
    archive.close();
  }
}

bool _sameNames(Iterable<Object?> left, Iterable<Object?> right) =>
    left.length == right.length && left.toSet().containsAll(right);

/// Python equality of decoded JSON. Inside containers Python compares by
/// identity first, and its decoder returns one shared NaN object, so a nested
/// NaN equals NaN while a top-level one does not.
///
/// Deliberately stricter than Python: a boolean never equals a number, because
/// the app reads these values with Dart types.
bool _jsonEqual(Object? left, Object? right, {bool nested = false}) {
  if (left is Map && right is Map) {
    return _sameNames(left.keys, right.keys) &&
        left.entries.every(
          (entry) => _jsonEqual(entry.value, right[entry.key], nested: true),
        );
  }
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (!_jsonEqual(left[i], right[i], nested: true)) return false;
    }
    return true;
  }
  if (left is double && right is double) {
    return left == right || (nested && left.isNaN && right.isNaN);
  }
  if ((left is num || left is BigInt) && (right is num || right is BigInt)) {
    final exactLeft = _exactInteger(left);
    return exactLeft != null && exactLeft == _exactInteger(right);
  }
  return left == right;
}

BigInt? _exactInteger(Object? value) => switch (value) {
  int() => BigInt.from(value),
  BigInt() => value,
  double() when value.isFinite && value == value.truncateToDouble() =>
    BigInt.from(value),
  _ => null,
};

Map _readEmbeddedJson(_ZipReader archive, String name) {
  final entry = archive.entry(name);
  if (entry.fileSize > _metadataLimit) {
    throw const FormatException('APK JSON exceeds metadata size bound');
  }
  final bytes = BytesBuilder(copy: false);
  archive.extract(entry, bytes.add);
  final decoded = _JsonReader(_decodeJsonBytes(bytes.takeBytes())).read();
  if (decoded is! Map) {
    throw const FormatException('Expected an embedded APK JSON object');
  }
  return decoded;
}

/// The encodings Python's `json.loads` detects for bytes input.
String _decodeJsonBytes(Uint8List bytes) {
  bool startsWith(List<int> prefix) =>
      bytes.length >= prefix.length &&
      Iterable.generate(prefix.length).every((i) => bytes[i] == prefix[i]);
  if (startsWith(const [0, 0, 0xfe, 0xff])) {
    return _decodeUtf32(bytes, 4, Endian.big);
  }
  if (startsWith(const [0xff, 0xfe, 0, 0])) {
    return _decodeUtf32(bytes, 4, Endian.little);
  }
  if (startsWith(const [0xfe, 0xff])) return _decodeUtf16(bytes, 2, Endian.big);
  if (startsWith(const [0xff, 0xfe])) {
    return _decodeUtf16(bytes, 2, Endian.little);
  }
  if (startsWith(const [0xef, 0xbb, 0xbf])) {
    return _decodeUtf8(Uint8List.sublistView(bytes, 3));
  }
  if (bytes.length >= 4) {
    if (bytes[0] == 0) {
      return bytes[1] != 0
          ? _decodeUtf16(bytes, 0, Endian.big)
          : _decodeUtf32(bytes, 0, Endian.big);
    }
    if (bytes[1] == 0) {
      return bytes[2] != 0 || bytes[3] != 0
          ? _decodeUtf16(bytes, 0, Endian.little)
          : _decodeUtf32(bytes, 0, Endian.little);
    }
  } else if (bytes.length == 2) {
    if (bytes[0] == 0) return _decodeUtf16(bytes, 0, Endian.big);
    if (bytes[1] == 0) return _decodeUtf16(bytes, 0, Endian.little);
  }
  return _decodeUtf8(bytes);
}

/// UTF-8 that keeps a leading byte order mark, which Dart's decoder drops and
/// Python's JSON parser rejects.
String _decodeUtf8(Uint8List bytes) =>
    bytes.length >= 3 &&
        bytes[0] == 0xef &&
        bytes[1] == 0xbb &&
        bytes[2] == 0xbf
    ? '\ufeff${_decodeUtf8(Uint8List.sublistView(bytes, 3))}'
    : utf8.decode(bytes);

String _decodeUtf16(Uint8List bytes, int start, Endian endian) {
  if ((bytes.length - start).isOdd) {
    throw const FormatException('Truncated UTF-16 data');
  }
  final data = ByteData.sublistView(bytes);
  return String.fromCharCodes([
    for (var i = start; i < bytes.length; i += 2) data.getUint16(i, endian),
  ]);
}

String _decodeUtf32(Uint8List bytes, int start, Endian endian) {
  if ((bytes.length - start) % 4 != 0) {
    throw const FormatException('Truncated UTF-32 data');
  }
  final data = ByteData.sublistView(bytes);
  final buffer = StringBuffer();
  for (var i = start; i < bytes.length; i += 4) {
    final code = data.getUint32(i, endian);
    if (code > 0x10ffff) {
      throw const FormatException('Invalid UTF-32 code point');
    }
    buffer.writeCharCode(code);
  }
  return buffer.toString();
}

/// Python's JSON grammar: NaN and Infinity literals, lone surrogate escapes,
/// exact integers and the last of duplicate keys.
final class _JsonReader {
  _JsonReader(this._text);

  static final _number = RegExp(
    r'-?(?:0|[1-9][0-9]*)(\.[0-9]+)?([eE][-+]?[0-9]+)?',
  );
  static final _hexDigits = RegExp(r'^[0-9a-fA-F]{4}$');
  static const _escapes = {
    '"': '"',
    r'\': r'\',
    '/': '/',
    'b': '\b',
    'f': '\f',
    'n': '\n',
    'r': '\r',
    't': '\t',
  };

  final String _text;
  var _at = 0;

  Object? read() {
    _space();
    final value = _value();
    _space();
    if (_at != _text.length) _fail('Extra data');
    return value;
  }

  Never _fail(String message) => throw FormatException(message, _text, _at);

  bool _skip(String token) {
    if (!_text.startsWith(token, _at)) return false;
    _at += token.length;
    return true;
  }

  void _space() {
    while (_at < _text.length && ' \t\n\r'.contains(_text[_at])) {
      _at++;
    }
  }

  Object? _value() {
    if (_skip('"')) return _string();
    if (_skip('{')) return _object();
    if (_skip('[')) return _array();
    for (final (literal, value) in const [
      ('null', null),
      ('true', true),
      ('false', false),
      ('NaN', double.nan),
      ('Infinity', double.infinity),
      ('-Infinity', double.negativeInfinity),
    ]) {
      if (_skip(literal)) return value;
    }
    final match = _number.matchAsPrefix(_text, _at);
    if (match == null) _fail('Expecting value');
    _at = match.end;
    final number = match[0]!;
    if (match[1] != null || match[2] != null) return double.parse(number);
    return int.tryParse(number) ?? BigInt.parse(number);
  }

  Map<String, Object?> _object() {
    final result = <String, Object?>{};
    _space();
    if (_skip('}')) return result;
    while (true) {
      if (!_skip('"')) {
        _fail('Expecting property name enclosed in double quotes');
      }
      final key = _string();
      _space();
      if (!_skip(':')) _fail("Expecting ':' delimiter");
      _space();
      result[key] = _value();
      _space();
      if (_skip('}')) return result;
      if (!_skip(',')) _fail("Expecting ',' delimiter");
      _space();
    }
  }

  List<Object?> _array() {
    final result = <Object?>[];
    _space();
    if (_skip(']')) return result;
    while (true) {
      result.add(_value());
      _space();
      if (_skip(']')) return result;
      if (!_skip(',')) _fail("Expecting ',' delimiter");
      _space();
    }
  }

  String _string() {
    final buffer = StringBuffer();
    while (true) {
      if (_at >= _text.length) _fail('Unterminated string');
      final unit = _text.codeUnitAt(_at++);
      if (unit == 0x22) return buffer.toString();
      if (unit < 0x20) _fail('Invalid control character');
      if (unit != 0x5c) {
        buffer.writeCharCode(unit);
        continue;
      }
      if (_at >= _text.length) _fail('Unterminated string');
      final escape = _text[_at++];
      if (_escapes[escape] case final value?) {
        buffer.write(value);
        continue;
      }
      if (escape != 'u') _fail(r'Invalid \escape');
      var code = _hex();
      if (code >= 0xd800 && code <= 0xdbff && _text.startsWith(r'\u', _at)) {
        final high = _at;
        _at += 2;
        final low = _hex();
        if (low >= 0xdc00 && low <= 0xdfff) {
          code = 0x10000 + ((code - 0xd800) << 10) + (low - 0xdc00);
        } else {
          _at = high;
        }
      }
      buffer.writeCharCode(code);
    }
  }

  int _hex() {
    final digits = _at + 4 <= _text.length ? _text.substring(_at, _at + 4) : '';
    if (!_hexDigits.hasMatch(digits)) _fail(r'Invalid \uXXXX escape');
    _at += 4;
    return int.parse(digits, radix: 16);
  }
}

final class _ZipEntry {
  _ZipEntry(this.headerName, this.name, ByteData header)
    : flags = header.getUint16(8, Endian.little),
      method = header.getUint16(10, Endian.little),
      crc = header.getUint32(16, Endian.little),
      compressedSize = header.getUint32(20, Endian.little),
      fileSize = header.getUint32(24, Endian.little),
      headerOffset = header.getUint32(42, Endian.little);

  /// The central name before Python drops anything after a NUL; a local
  /// header has to repeat it exactly.
  final String headerName;
  String name;
  final int flags;
  final int method;
  final int crc;
  int compressedSize;
  int fileSize;
  int headerOffset;
  int end = 0;
}

/// A ZIP reader with the acceptance rules of CPython 3.15's `zipfile`.
final class _ZipReader {
  _ZipReader(File file) : _file = file.openSync() {
    try {
      _readDirectory();
      // Close on any failure before rethrowing it.
      // ignore: avoid_catches_without_on_clauses
    } catch (_) {
      _file.closeSync();
      rethrow;
    }
  }

  static const _chunkSize = 4 << 20;
  static const _cp437 =
      'ÇüéâäàåçêëèïîìÄÅÉæÆôöòûùÿÖÜ¢£¥₧ƒáíóúñÑªº¿⌐¬½¼¡«»░▒▓│┤╡╢╖╕╣║╗╝╜╛┐└┴┬'
      '├─┼╞╟╚╔╩╦╠═╬╧╨╤╥╙╘╒╓╫╪┘┌█▄▌▐▀αßΓπΣσµτΦΘΩδ∞φε∩≡±≥≤⌠⌡÷≈°∙·√ⁿ²■\u00a0';

  final RandomAccessFile _file;
  final entries = <_ZipEntry>[];

  void close() => _file.closeSync();

  _ZipEntry entry(String name) => entries.lastWhere(
    (entry) => entry.name == name,
    orElse: () => throw FormatException('Missing APK entry: $name'),
  );

  Uint8List _read(int position, int length) {
    if (position < 0 || length < 0) {
      throw const FormatException('Invalid ZIP offset');
    }
    _file.setPositionSync(position);
    return _file.readSync(length);
  }

  static int _uint64(ByteData data, int offset) {
    final value = data.getUint64(offset, Endian.little);
    if (value < 0) throw const FormatException('ZIP64 value out of range');
    return value;
  }

  static int _signature(Uint8List data, [int offset = 0]) =>
      data.length < offset + 4
      ? -1
      : ByteData.sublistView(data).getUint32(offset, Endian.little);

  static String _decodeName(Uint8List bytes, int flags) => flags & 0x800 != 0
      ? utf8.decode(bytes)
      : String.fromCharCodes([
          for (final byte in bytes)
            byte < 0x80 ? byte : _cp437.codeUnitAt(byte - 0x80),
        ]);

  static String _sanitize(String name) {
    final nul = name.indexOf('\u0000');
    return nul < 0 ? name : name.substring(0, nul);
  }

  ({int size, int offset, int location})? _endRecord() {
    final length = _file.lengthSync();
    if (length < 22) return null;
    var data = _read(length - 22, 22);
    var start = 0;
    var location = length - 22;
    if (_signature(data) != 0x06054b50 || data[20] != 0 || data[21] != 0) {
      final windowStart = max(length - 0xffff - 22, 0);
      data = _read(windowStart, length - windowStart);
      start = -1;
      for (var i = data.length - 4; i >= 0; i--) {
        if (_signature(data, i) == 0x06054b50) {
          start = i;
          break;
        }
      }
      if (start < 0 || start + 22 > data.length) return null;
      location = windowStart + start;
    }
    final record = ByteData.sublistView(data, start, start + 22);
    return _zip64EndRecord((
      size: record.getUint32(12, Endian.little),
      offset: record.getUint32(16, Endian.little),
      location: location,
    ));
  }

  ({int size, int offset, int location}) _zip64EndRecord(
    ({int size, int offset, int location}) record,
  ) {
    var offset = record.location - 20;
    if (offset < 0) return record;
    final locator = _read(offset, 20);
    if (_signature(locator) != 0x07064b50) return record;
    final view = ByteData.sublistView(locator);
    if (view.getUint32(4, Endian.little) != 0 ||
        view.getUint32(16, Endian.little) > 1) {
      throw const FormatException(
        'zipfiles that span multiple disks are not supported',
      );
    }
    final relative = _uint64(view, 8);
    offset -= 56;
    if (relative > offset) {
      throw const FormatException(
        'Corrupt zip64 end of central directory locator',
      );
    }
    var extra = offset - relative;
    var data = _read(relative, 56);
    if (_signature(data) != 0x06064b50 && relative != offset) {
      extra = 0;
      data = _read(offset, 56);
    }
    if (data.length != 56 || _signature(data) != 0x06064b50) {
      throw const FormatException(
        'Zip64 end of central directory record not found',
      );
    }
    final zip64 = ByteData.sublistView(data);
    final size = _uint64(zip64, 40);
    final directory = _uint64(zip64, 48);
    if (directory + size != relative || _uint64(zip64, 4) + 12 != 56 + extra) {
      throw const FormatException(
        'Corrupt zip64 end of central directory record',
      );
    }
    return (size: size, offset: directory, location: offset - extra);
  }

  void _readDirectory() {
    final record = _endRecord();
    if (record == null) throw const FormatException('File is not a zip file');
    // Python counts bytes between the directory's recorded end and the end
    // record as a prepended prefix, so a directory size too small to cover an
    // entry moves the directory start off a header.
    final concat = record.location - record.size - record.offset;
    final start = record.offset + concat;
    if (start < 0) {
      throw const FormatException('Bad offset for central directory');
    }
    final directory = _read(start, record.size);
    var at = 0;
    Uint8List take(int length) {
      final end = min(at + length, directory.length);
      final bytes = Uint8List.sublistView(directory, at, end);
      at = end;
      return bytes;
    }

    var total = 0;
    while (total < record.size) {
      final fixed = take(46);
      if (fixed.length != 46) {
        throw const FormatException('Truncated central directory');
      }
      if (_signature(fixed) != 0x02014b50) {
        throw const FormatException('Bad magic number for central directory');
      }
      final header = ByteData.sublistView(fixed);
      final nameLength = header.getUint16(28, Endian.little);
      final extraLength = header.getUint16(30, Endian.little);
      final commentLength = header.getUint16(32, Endian.little);
      final rawName = take(nameLength);
      final decoded = _decodeName(rawName, header.getUint16(8, Endian.little));
      final entry = _ZipEntry(decoded, _sanitize(decoded), header);
      final extra = take(extraLength);
      take(commentLength);
      if (fixed[6] > 63) {
        throw FormatException('zip file version ${fixed[6] / 10}');
      }
      _decodeExtra(entry, extra, getCrc32(rawName));
      entry.headerOffset += concat;
      entries.add(entry);
      total += 46 + nameLength + extraLength + commentLength;
    }
    final byOffset = [for (var i = 0; i < entries.length; i++) i]
      ..sort((left, right) {
        final order = entries[left].headerOffset.compareTo(
          entries[right].headerOffset,
        );
        return order != 0 ? order : left.compareTo(right);
      });
    var end = start;
    for (final index in byOffset.reversed) {
      entries[index].end = end;
      end = entries[index].headerOffset;
    }
  }

  static void _decodeExtra(_ZipEntry entry, Uint8List extra, int nameCrc) {
    final view = ByteData.sublistView(extra);
    var at = 0;
    while (extra.length - at >= 4) {
      final type = view.getUint16(at, Endian.little);
      final length = view.getUint16(at + 2, Endian.little);
      if (length + 4 > extra.length - at) {
        throw const FormatException('Corrupt extra field');
      }
      final data = ByteData.sublistView(extra, at + 4, at + 4 + length);
      if (type == 0x0001) {
        var field = 0;
        int next() {
          if (field + 8 > data.lengthInBytes) {
            throw const FormatException('Corrupt zip64 extra field');
          }
          field += 8;
          return _uint64(data, field - 8);
        }

        if (entry.fileSize == 0xffffffff) entry.fileSize = next();
        if (entry.compressedSize == 0xffffffff) {
          entry.compressedSize = next();
        }
        if (entry.headerOffset == 0xffffffff) entry.headerOffset = next();
      } else if (type == 0x7075) {
        if (length < 5) {
          throw const FormatException('Corrupt unicode path extra field');
        }
        if (data.getUint8(0) == 1 &&
            data.getUint32(1, Endian.little) == nameCrc) {
          final name = utf8.decode(
            Uint8List.sublistView(extra, at + 9, at + 4 + length),
          );
          if (name.isNotEmpty) entry.name = _sanitize(name);
        }
      }
      at += 4 + length;
    }
  }

  /// Streams the entry's content after CPython's local header, overlap,
  /// encryption and method checks, then checks its CRC-32.
  void extract(_ZipEntry entry, void Function(List<int> chunk) onData) {
    final local = _read(entry.headerOffset, 30);
    if (local.length != 30) {
      throw const FormatException('Truncated file header');
    }
    if (_signature(local) != 0x04034b50) {
      throw const FormatException('Bad magic number for file header');
    }
    final header = ByteData.sublistView(local);
    final nameLength = header.getUint16(26, Endian.little);
    final dataStart =
        entry.headerOffset +
        30 +
        nameLength +
        header.getUint16(28, Endian.little);
    final localName = _read(entry.headerOffset + 30, nameLength);
    if (entry.flags & 0x20 != 0) {
      throw const FormatException('compressed patched data (flag bit 5)');
    }
    if (entry.flags & 0x40 != 0) {
      throw const FormatException('strong encryption (flag bit 6)');
    }
    if (_decodeName(localName, header.getUint16(6, Endian.little)) !=
        entry.headerName) {
      throw FormatException(
        'File name in directory ${entry.headerName} and header differ',
      );
    }
    if (dataStart + entry.compressedSize > entry.end &&
        entry.end != entry.headerOffset) {
      throw FormatException('Overlapped entries: ${entry.headerName}');
    }
    if (entry.flags & 0x1 != 0) {
      throw FormatException('File ${entry.headerName} is encrypted');
    }
    final output = _EntryOutput(entry.fileSize, onData);
    switch (entry.method) {
      case 0:
        _readCompressed(entry, dataStart, output.add, output);
      case 8:
        final inflater = ZLibDecoder(raw: true).startChunkedConversion(output);
        _readCompressed(entry, dataStart, inflater.add, output);
        if (!output.done) inflater.close();
      case 12 || 14 || 93:
        _decodeWithArchive(entry, dataStart, output);
      default:
        throw const FormatException('That compression method is not supported');
    }
    if (output.crc != entry.crc) {
      throw FormatException('Bad CRC-32 for file ${entry.headerName}');
    }
  }

  /// Reads at most the compressed size until [output] has the file size,
  /// failing only when the file ends first.
  void _readCompressed(
    _ZipEntry entry,
    int dataStart,
    void Function(Uint8List chunk) add,
    _EntryOutput output,
  ) {
    var left = entry.compressedSize;
    _file.setPositionSync(dataStart);
    while (left > 0 && !output.done) {
      final chunk = _file.readSync(min(left, _chunkSize));
      if (chunk.isEmpty) {
        throw FormatException('Truncated data for ${entry.headerName}');
      }
      left -= chunk.length;
      add(chunk);
    }
  }

  // Android installs only stored and deflated entries; the rest are decoded
  // in memory only for parity with Python's `zipfile`.
  void _decodeWithArchive(_ZipEntry entry, int dataStart, _EntryOutput output) {
    final input = InputMemoryStream(_read(dataStart, entry.compressedSize));
    final sink = SinkOutputStream(output);
    switch (entry.method) {
      case 12:
        if (!BZip2Decoder().decodeStream(input, sink, throwOnError: true)) {
          throw const FormatException('Invalid bzip2 data');
        }
      case 14:
        input.skip(2);
        final properties = input.readBytes(input.readUint16()).toUint8List();
        if (properties.length != 5 || properties[0] >= 9 * 5 * 5) {
          throw const FormatException('Invalid LZMA properties');
        }
        final dictionary = ByteData.sublistView(
          properties,
        ).getUint32(1, Endian.little);
        (LzmaDecoder()
              ..dictionaryLimit = max(dictionary, 4096)
              ..reset(
                literalContextBits: properties[0] % 9,
                literalPositionBits: properties[0] ~/ 9 % 5,
                positionBits: properties[0] ~/ 45,
                resetDictionary: true,
              ))
            .decodeToOutput(input, entry.fileSize, sink);
      default:
        ZstdDecoder().decodeStream(input, sink, throwOnError: true);
    }
    sink.flush();
  }
}

/// Keeps the first file-size bytes, as CPython does, and their CRC-32.
final class _EntryOutput implements Sink<List<int>> {
  _EntryOutput(this._left, this._onData);

  int _left;
  final void Function(List<int> chunk) _onData;
  var crc = 0;

  bool get done => _left <= 0;

  @override
  void add(List<int> data) {
    if (done) return;
    final kept = data.length > _left
        ? Uint8List.fromList(data.sublist(0, _left))
        : data;
    _left -= kept.length;
    crc = getCrc32(kept, crc);
    _onData(kept);
  }

  @override
  void close() {}
}

final class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
