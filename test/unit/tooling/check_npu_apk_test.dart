@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../../../tool/testing/validation/check_npu_apk.dart';
import '../../../tool/testing/validation/npu.dart';
import 'support/bounded_process.dart';

const _asset = 'assets/llamadart_npu/';
const _profileEntry = '${_asset}profile.json';
const _kitEntry = '${_asset}npu-kit.json';
const _model = '${_asset}model.litertlm';
const _libName = 'libLiteRtDispatch_Test.so';
const _lib = 'lib/arm64-v8a/$_libName';

void main() {
  late Directory scratch;
  late File apk;
  late Map<String, Object> profile;
  late Map<String, Object> target;
  late Map<String, Object> kit;
  late Map<String, List<int>> files;
  String? embeddedProfile;
  String? embeddedKit;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('npu-apk-');
    addTearDown(() => scratch.delete(recursive: true));
    apk = File.fromUri(scratch.uri.resolve('app.apk'));
    target = {
      'libraries': {_libName: _record('library')},
    };
    profile = {
      'id': 'npu-fixture',
      'model': _record('model'),
      'npu_target': target,
    };
    kit = {
      'libraries': {_libName: _record('library')},
    };
    files = {_model: utf8.encode('model'), _lib: utf8.encode('library')};
    embeddedProfile = null;
    embeddedKit = null;
  });

  Uint8List encode({bool compressed = false}) {
    final archive = Archive();
    for (final MapEntry(:key, :value) in {
      if (!files.containsKey(_profileEntry))
        _profileEntry: utf8.encode(embeddedProfile ?? jsonEncode(profile)),
      _kitEntry: utf8.encode(embeddedKit ?? jsonEncode(kit)),
      ...files,
    }.entries) {
      archive.addFile(
        ArchiveFile.bytes(key, value)
          ..compression = compressed
              ? CompressionType.deflate
              : CompressionType.none,
      );
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  void write({bool compressed = false}) =>
      apk.writeAsBytesSync(encode(compressed: compressed));

  void verify() => verifyNpuApk(apk, profile, kit);

  test('verifies exact stored and compressed NPU APK inputs', () {
    for (final compressed in [false, true]) {
      write(compressed: compressed);
      verify();
    }
  });

  for (final (description, mutate, message)
      in <(String, void Function(), String)>[
        (
          'same-size model mutation',
          () => files[_model] = utf8.encode('Model'),
          'APK entry hash differs',
        ),
        (
          'recorded size mismatch',
          () => (profile['model']! as Map)['bytes'] = 6,
          'APK entry size differs',
        ),
        (
          'missing library',
          () => files.remove(_lib),
          'Unexpected NPU libraries in APK',
        ),
        (
          'stale vendor library',
          () => files['lib/arm64-v8a/libLiteRtDispatch_Other.so'] = [0],
          'Unexpected NPU libraries in APK',
        ),
        (
          'foreign profile',
          () => embeddedProfile = '{"id":"other"}',
          'Embedded NPU profile differs',
        ),
        (
          'foreign kit manifest',
          () => embeddedKit = '{"libraries":{}}',
          'Embedded kit manifest differs',
        ),
        (
          'kit library missing from the profile',
          () {
            (kit['libraries']! as Map)['libQnnExtra.so'] = _record('extra');
            files['lib/arm64-v8a/libQnnExtra.so'] = utf8.encode('extra');
          },
          'Kit inventory differs from profile',
        ),
        (
          'unknown model delivery',
          () => target['model_delivery'] = 'download',
          'Unknown NPU model delivery',
        ),
        (
          'kit library that differs from the audited hash',
          () => (kit['libraries']! as Map)[_libName] = _record('Library'),
          'Audited library differs',
        ),
        (
          'library name with a directory',
          () {
            for (final libraries in [kit['libraries'], target['libraries']]) {
              (libraries! as Map)['libQnn/x.so'] = _record('x');
            }
            files['lib/arm64-v8a/libQnn/x.so'] = utf8.encode('x');
          },
          'Unsafe library name',
        ),
        (
          'embedded metadata over its size bound',
          () => embeddedProfile = '${jsonEncode(profile)}${' ' * (1 << 20)}',
          'APK JSON exceeds metadata size bound',
        ),
        (
          'a boolean in place of a number, unlike Python',
          () {
            target['flag'] = 1;
            embeddedProfile = jsonEncode(
              profile,
            ).replaceFirst('"flag":1', '"flag":true');
          },
          'Embedded NPU profile differs',
        ),
      ]) {
    test('rejects $description', () {
      mutate();
      write();
      expect(verify, _refuses(message));
    });
  }

  for (final (description, patch, message)
      in <(String, void Function(Uint8List), String)>[
        (
          'a file that is no ZIP',
          (bytes) => bytes.fillRange(0, bytes.length, 0x20),
          'File is not a zip file',
        ),
        (
          'a central CRC-32 that differs from the content',
          (bytes) => ByteData.sublistView(
            bytes,
          ).setUint32(_offsets(bytes, _model).central + 16, 0, Endian.little),
          'Bad CRC-32 for file $_model',
        ),
        (
          'a damaged central directory',
          (bytes) => bytes[_offsets(bytes, _lib).central] = 0,
          'Bad magic number for central directory',
        ),
        (
          'a local header name that differs from the central directory',
          (bytes) => bytes[_offsets(bytes, _model).local + 30] = 0x41,
          'File name in directory $_model and header differ',
        ),
      ]) {
    test('rejects $description', () {
      final bytes = encode();
      patch(bytes);
      apk.writeAsBytesSync(bytes);
      expect(verify, _refuses(message));
    });
  }

  test('rejects duplicate APK entries', () {
    const prefix = 'lib/arm64-v8a/libLiteRtDispatch_Tes';
    files['${prefix}u.so'] = utf8.encode('stale');
    final bytes = encode();
    final stale = _offsets(bytes, '${prefix}u.so');
    bytes[stale.local + 30 + prefix.length] = 0x74;
    bytes[stale.central + 46 + prefix.length] = 0x74;
    apk.writeAsBytesSync(bytes);
    expect(verify, _refuses('Duplicate APK entries'));
  });

  test('rejects a directory size that hides a trailing stale library', () {
    const stale = 'lib/arm64-v8a/libQnnStale.so';
    files[stale] = utf8.encode('stale');
    final bytes = encode();
    final view = ByteData.sublistView(bytes);
    final end = bytes.length - 22;
    view.setUint32(
      end + 12,
      _offsets(bytes, stale).central - view.getUint32(end + 16, Endian.little),
      Endian.little,
    );
    apk.writeAsBytesSync(bytes);
    expect(verify, _refuses('Bad magic number for central directory'));
  });

  test('accepts what Python accepts: a local-only CRC-32 mismatch, a nested '
      'NaN and a UTF-16 profile', () {
    final bytes = encode();
    ByteData.sublistView(
      bytes,
    ).setUint32(_offsets(bytes, _model).local + 14, 0, Endian.little);
    apk.writeAsBytesSync(bytes);
    verify();

    target['nan'] = ['NaN'];
    final json = jsonEncode(profile).replaceFirst('["NaN"]', '[NaN]');
    target['nan'] = [double.nan];
    files[_profileEntry] = [
      0xff,
      0xfe,
      for (final unit in json.codeUnits) ...[unit & 0xff, unit >> 8],
    ];
    write();
    verify();
  });

  test(
    'app-private delivery forbids an embedded model and hashes the dispatcher',
    () {
      target['model_delivery'] = 'app_private_stage';
      files.remove(_model);
      write();
      verify();
      files['${_asset}renamed.litertlm'] = utf8.encode('model');
      write();
      expect(verify, _refuses('App-private staged APK contains a model'));
      files.remove('${_asset}renamed.litertlm');
      files[_lib] = utf8.encode('Library');
      write();
      expect(verify, _refuses('APK entry hash differs'));
    },
  );

  test('bundle verification checks both APKs', () async {
    write();
    final valid = apk.readAsBytesSync();
    final qa = File.fromUri(scratch.uri.resolve('qa-app.apk'))
      ..writeAsBytesSync(valid);
    File.fromUri(
      scratch.uri.resolve('profile.json'),
    ).writeAsStringSync(jsonEncode(profile));
    File.fromUri(
      scratch.uri.resolve('npu-kit.json'),
    ).writeAsStringSync(jsonEncode(kit));
    await verifyNpuApks(scratch);
    for (final (broken, intact) in [(qa, apk), (apk, qa)]) {
      broken.writeAsStringSync('not a zip');
      intact.writeAsBytesSync(valid);
      await expectLater(
        verifyNpuApks(scratch),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'NPU APK contents failed verification: '
                '${broken.uri.pathSegments.last}',
          ),
        ),
      );
    }
  });

  test('the command line exits like the Python checker', () async {
    write();
    final profileFile = File.fromUri(scratch.uri.resolve('profile.json'))
      ..writeAsStringSync(jsonEncode(profile));
    final kitFile = File.fromUri(scratch.uri.resolve('npu-kit.json'))
      ..writeAsStringSync(jsonEncode(kit));
    Future<ProcessResult> run(String apkArgument) =>
        runBoundedProcess(Platform.resolvedExecutable, [
          'tool/testing/validation/check_npu_apk.dart',
          '--apk',
          apkArgument,
          '--profile',
          profileFile.path,
          '--kit',
          kitFile.path,
        ], timeout: const Duration(seconds: 60));

    final verified = await run(apk.path);
    expect(verified.exitCode, 0);
    expect(verified.stderr, isEmpty);
    expect(
      verified.stdout,
      'NPU APK model delivery and library hashes verified\n',
    );
    final dashValue = await run('-x');
    expect(dashValue.exitCode, 2);
    expect(
      dashValue.stderr,
      contains('error: argument --apk: expected one argument'),
    );
    apk.writeAsStringSync('not a zip');
    final rejected = await run(apk.path);
    expect(rejected.exitCode, 1);
    expect(rejected.stderr, 'File is not a zip file\n');
  });
}

Map<String, Object> _record(String data) => {
  'bytes': utf8.encode(data).length,
  'sha256': sha256.convert(utf8.encode(data)).toString(),
};

/// The local header and central directory offsets of [name] in a ZIP whose
/// end record has no comment.
({int local, int central}) _offsets(Uint8List bytes, String name) {
  final view = ByteData.sublistView(bytes);
  final end = bytes.length - 22;
  var at = view.getUint32(end + 16, Endian.little);
  while (at < end) {
    final nameLength = view.getUint16(at + 28, Endian.little);
    if (utf8.decode(bytes.sublist(at + 46, at + 46 + nameLength)) == name) {
      return (local: view.getUint32(at + 42, Endian.little), central: at);
    }
    at +=
        46 +
        nameLength +
        view.getUint16(at + 30, Endian.little) +
        view.getUint16(at + 32, Endian.little);
  }
  throw StateError('No central entry for $name');
}

Matcher _refuses(String message) => throwsA(
  isA<FormatException>().having((error) => error.message, 'message', message),
);
