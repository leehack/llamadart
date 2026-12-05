import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const _assets = 'assets/llamadart_npu/';
const _libraries = 'lib/arm64-v8a/';

void main(List<String> args) {
  const flags = ['apk', 'profile', 'kit'];
  final paths = _parsePaths(args, flags);
  if (paths == null) return;
  try {
    verifyNpuApk(
      File(paths['apk']!),
      readJsonMap(File(paths['profile']!)),
      readJsonMap(File(paths['kit']!)),
    );
    stdout.writeln('NPU APK model delivery and library hashes verified');
  } on Exception catch (error) {
    stderr.writeln(error is FormatException ? error.message : error);
    exitCode = 1;
  }
}

Map<String, dynamic> readJsonMap(File file) {
  final decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('Expected a JSON object');
  }
  return decoded;
}

Map<String, String>? _parsePaths(List<String> args, List<String> flags) {
  const usage =
      'usage: check_npu_apk.dart [-h] --apk APK --profile PROFILE --kit KIT';
  Map<String, String>? reject(String message) {
    stderr.writeln('$usage\ncheck_npu_apk.dart: error: $message');
    exitCode = 2;
    return null;
  }

  final result = <String, String>{};
  final unknown = <String>[];
  for (var i = 0; i < args.length; i++) {
    final argument = args[i];
    if (argument == '-h' || argument == '--help') {
      stdout.writeln('''$usage

Stream-verify the dispatch kit and the model delivery policy of a validation APK.

options:
  -h, --help         show this help message and exit
  --apk APK
  --profile PROFILE
  --kit KIT''');
      return null;
    }
    final equal = argument.indexOf('=');
    final option = equal < 0 ? argument : argument.substring(0, equal);
    final matches = flags.where(
      (flag) =>
          option.startsWith('--') &&
          option.length > 2 &&
          '--$flag'.startsWith(option),
    );
    if (matches.isEmpty) {
      unknown.add(argument);
      continue;
    }
    final flag = matches.single;
    if (equal >= 0) {
      result[flag] = argument.substring(equal + 1);
    } else if (i + 1 < args.length && !args[i + 1].startsWith('--')) {
      result[flag] = args[++i];
    } else {
      return reject('argument --$flag: expected one argument');
    }
  }
  final missing = flags.where((flag) => !result.containsKey(flag));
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

/// Stream-verifies the installed model and vendor library inputs of one APK.
void verifyNpuApk(File apk, Map profile, Map kit) {
  final input = InputFileStream(apk.path);
  try {
    final directory = ZipDirectory()..read(input, verify: true);
    if (directory.filePosition < 0) {
      throw const FormatException('File is not a zip file');
    }
    final entries = <String, ZipFileHeader>{};
    for (final header in directory.fileHeaders) {
      if (entries.containsKey(header.filename)) {
        throw const FormatException('Duplicate APK entries');
      }
      entries[header.filename] = header;
    }
    final embedded = _readEmbeddedJson(entries, '${_assets}profile.json');
    for (final key in ['id', 'model', 'npu_target']) {
      if (!embedded.containsKey(key) ||
          !profile.containsKey(key) ||
          !_jsonEqual(embedded[key], profile[key])) {
        throw const FormatException('Embedded NPU profile differs');
      }
    }
    if (!_jsonEqual(
      _readEmbeddedJson(entries, '${_assets}npu-kit.json'),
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
    final apkNames = entries.keys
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
    switch (target.containsKey('model_delivery')
        ? target['model_delivery']
        : 'apk_asset') {
      case 'apk_asset':
        _verifyEntry(entries, '${_assets}model.litertlm', profile['model']);
      case 'app_private_stage':
        if (entries.keys.any(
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
      if (key is! String || p.basename(key) != key) {
        throw const FormatException('Unsafe library name');
      }
      final lock = locked[key];
      if (lock is! Map || value is! Map) {
        throw const FormatException('Invalid NPU library record');
      }
      if (lock.containsKey('sha256') && value['sha256'] != lock['sha256']) {
        throw const FormatException('Audited library differs');
      }
      _verifyEntry(entries, '$_libraries$key', value);
    }
  } finally {
    input.closeSync();
  }
}

bool _sameNames(Iterable<Object?> left, Iterable<Object?> right) =>
    left.length == right.length && left.toSet().containsAll(right);

bool _jsonEqual(Object? left, Object? right) {
  if (left is Map && right is Map) {
    return _sameNames(left.keys, right.keys) &&
        left.entries.every(
          (entry) => _jsonEqual(entry.value, right[entry.key]),
        );
  }
  if (left is List && right is List) {
    if (left.length != right.length) return false;
    for (var i = 0; i < left.length; i++) {
      if (!_jsonEqual(left[i], right[i])) return false;
    }
    return true;
  }
  return left == right;
}

ZipFileHeader _entry(Map<String, ZipFileHeader> entries, String name) =>
    entries[name] ?? (throw FormatException('Missing APK entry: $name'));

ZipFile _checkedZipFile(ZipFileHeader header) => header.file!
  ..verify = true
  ..throwOnError = true;

Map _readEmbeddedJson(Map<String, ZipFileHeader> entries, String name) {
  final header = _entry(entries, name);
  if (header.uncompressedSize > 1024 * 1024) {
    throw const FormatException('APK JSON exceeds metadata size bound');
  }
  final decoded = jsonDecode(
    utf8.decode(_checkedZipFile(header).getStream().toUint8List()),
  );
  if (decoded is! Map) {
    throw const FormatException('Expected an embedded APK JSON object');
  }
  return decoded;
}

void _verifyEntry(
  Map<String, ZipFileHeader> entries,
  String name,
  Object? record,
) {
  final header = _entry(entries, name);
  if (record is! Map || header.uncompressedSize != record['bytes']) {
    throw const FormatException('APK entry size differs');
  }
  final digest = _DigestSink();
  final hash = sha256.startChunkedConversion(digest);
  final output = SinkOutputStream(hash);
  _checkedZipFile(header).decompress(output);
  output.flush();
  hash.close();
  if (digest.value.toString() != record['sha256']) {
    throw const FormatException('APK entry hash differs');
  }
}

final class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
