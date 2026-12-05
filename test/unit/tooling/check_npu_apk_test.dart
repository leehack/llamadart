@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../../../tool/testing/validation/check_npu_apk.dart';
import '../../../tool/testing/validation/npu.dart';
import 'support/bounded_process.dart';

const _asset = 'assets/llamadart_npu/';
const _model = '${_asset}model.litertlm';
const _lib = 'lib/arm64-v8a/libLiteRtDispatch_Test.so';

void main() {
  late Directory scratch;
  late File apk;
  late Map<String, Object> profile;
  late Map<String, Object> target;
  late Map<String, Object> kit;
  late Map<String, String> files;
  setUp(() async {
    scratch = await Directory.systemTemp.createTemp('npu-apk-');
    addTearDown(() => scratch.delete(recursive: true));
    apk = File.fromUri(scratch.uri.resolve('app.apk'));
    final libraries = {'libLiteRtDispatch_Test.so': _record('library')};
    target = {'libraries': libraries};
    profile = {
      'id': 'npu-fixture',
      'model': _record('model'),
      'npu_target': target,
    };
    kit = {'libraries': libraries};
    files = {
      '${_asset}profile.json': jsonEncode(profile),
      '${_asset}npu-kit.json': jsonEncode(kit),
      _model: 'model',
      _lib: 'library',
    };
  });

  void write({bool compressed = false}) {
    final archive = Archive();
    for (final MapEntry(:key, :value) in files.entries) {
      archive.addFile(
        ArchiveFile.string(key, value)
          ..compression = compressed
              ? CompressionType.deflate
              : CompressionType.none,
      );
    }
    apk.writeAsBytesSync(ZipEncoder().encode(archive));
  }

  test('verifies exact stored and compressed NPU APK inputs', () {
    for (final compressed in [false, true]) {
      write(compressed: compressed);
      verifyNpuApk(apk, profile, kit);
    }
  });

  for (final (description, mutation, message) in [
    (
      'same-size model mutation',
      (Map<String, String> f) => f[_model] = 'Model',
      'APK entry hash differs',
    ),
    (
      'missing library',
      (Map<String, String> f) => f.remove(_lib),
      'Unexpected NPU libraries in APK',
    ),
    (
      'stale vendor library',
      (Map<String, String> f) =>
          f['lib/arm64-v8a/libLiteRtDispatch_Other.so'] = 'stale',
      'Unexpected NPU libraries in APK',
    ),
    (
      'foreign profile',
      (Map<String, String> f) => f['${_asset}profile.json'] = '{"id":"other"}',
      'Embedded NPU profile differs',
    ),
  ]) {
    test('rejects $description', () {
      mutation(files);
      write();
      expect(() => verifyNpuApk(apk, profile, kit), _refuses(message));
    });
  }

  test(
    'app-private delivery forbids an embedded model and hashes the dispatcher',
    () {
      target['model_delivery'] = 'app_private_stage';
      files['${_asset}profile.json'] = jsonEncode(profile);
      files.remove(_model);
      write();
      verifyNpuApk(apk, profile, kit);
      files['${_asset}renamed.litertlm'] = 'model';
      write();
      expect(
        () => verifyNpuApk(apk, profile, kit),
        _refuses('App-private staged APK contains a model'),
      );
      files.remove('${_asset}renamed.litertlm');
      files[_lib] = 'Library';
      write();
      expect(
        () => verifyNpuApk(apk, profile, kit),
        _refuses('APK entry hash differs'),
      );
    },
  );

  test(
    'bundle verification rejects a modified QA APK after verifying the app APK',
    () async {
      write();
      final qa = await apk.copy(
        File.fromUri(scratch.uri.resolve('qa-app.apk')).path,
      );
      final profileFile = File.fromUri(scratch.uri.resolve('profile.json'))
        ..writeAsStringSync(jsonEncode(profile));
      final kitFile = File.fromUri(scratch.uri.resolve('npu-kit.json'))
        ..writeAsStringSync(jsonEncode(kit));
      await verifyNpuApks(scratch);
      await qa.writeAsString('not a zip');
      await expectLater(verifyNpuApks(scratch), throwsStateError);
      final result = await runBoundedProcess(Platform.resolvedExecutable, [
        'tool/testing/validation/check_npu_apk.dart',
        '--apk',
        apk.path,
        '--profile',
        profileFile.path,
        '--kit',
        kitFile.path,
      ], timeout: const Duration(seconds: 30));
      expect(result.exitCode, 0);
      expect(result.stderr, isEmpty);
      expect(
        result.stdout,
        'NPU APK model delivery and library hashes verified\n',
      );
    },
  );
}

Map<String, Object> _record(String data) => {
  'bytes': utf8.encode(data).length,
  'sha256': sha256.convert(utf8.encode(data)).toString(),
};

Matcher _refuses(String message) => throwsA(
  isA<FormatException>().having((error) => error.message, 'message', message),
);
