@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_openvino_resolver.dart';
import 'package:llamadart/src/backends/llama_cpp/openvino_api.dart';
import 'package:llamadart/src/hook/openvino_sidecar_manifest.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  late Directory bundle;

  setUp(() {
    bundle = Directory.systemTemp.createTempSync('openvino-resolver-');
    File(path.join(bundle.path, openVinoModuleFileName)).createSync();
  });
  tearDown(() => bundle.deleteSync(recursive: true));

  LlamaCppOpenVinoResolver resolver({
    int code = 0,
    String detail = '',
    String version = '',
    String description = '',
    bool admitted = true,
    bool teardown = true,
    bool barrier = true,
    bool hasApi = true,
    bool device = true,
  }) {
    int probe(
      Pointer<llama_dart_openvino_request> request,
      Pointer<llama_dart_openvino_info> info,
    ) {
      for (final (field, value) in [
        (info.ref.detail, detail),
        (info.ref.openvino_version, version),
        (info.ref.device_description, description),
      ]) {
        for (final (index, byte) in value.codeUnits.indexed) {
          field[index] = byte;
        }
      }
      return code;
    }

    return LlamaCppOpenVinoResolver(
      operatingSystem: 'linux',
      abi: Abi.linuxX64,
      inspectRuntime: () => (
        admitted: admitted,
        hasExitTeardown: teardown,
        hasBarrier: barrier,
        moduleDirectory: bundle.path,
        api: hasApi
            ? OpenVinoApi(
                probe: probe,
                open: (request, info, out) {
                  if (device) out.value = Pointer.fromAddress(42);
                  return probe(request, info);
                },
              )
            : null,
      ),
    );
  }

  test('off-platform requests never inspect the native core', () {
    for (final (os, abi) in [
      ('android', Abi.androidArm64),
      ('linux', Abi.linuxArm64),
      ('macos', Abi.macosArm64),
      ('windows', Abi.windowsX64),
    ]) {
      final report = LlamaCppOpenVinoResolver(
        operatingSystem: os,
        abi: abi,
        inspectRuntime: () => fail('Unexpected loader access'),
      ).probe();
      expect(report.status, LlamaCppOpenVinoStatus.unsupportedPlatform);
      expect(
        report.unsupportedReason,
        contains(os == 'windows' ? '#2554' : 'Linux x64'),
      );
    }
  });

  test('requires an admitted core, both guards and the exact OpenVINO ABI', () {
    for (final candidate in [
      resolver(admitted: false),
      resolver(teardown: false),
      resolver(barrier: false),
      resolver(hasApi: false),
    ]) {
      final report = candidate.probe();
      expect(report.status, LlamaCppOpenVinoStatus.runtimeUnsupported);
      expect(report.unsupportedReason, contains('v1.1.0-5'));
    }
  });

  test('missing sidecar, symlinked module and invalid cache fail closed', () {
    final candidate = resolver();
    expect(
      candidate.probe(sidecarDir: 'relative').status,
      LlamaCppOpenVinoStatus.sidecarMissing,
    );
    final file = File(path.join(bundle.path, openVinoModuleFileName));
    file.deleteSync();
    expect(candidate.probe().status, LlamaCppOpenVinoStatus.sidecarMissing);
    if (!Platform.isWindows) {
      final target = File(path.join(bundle.path, 'other.so'))..createSync();
      Link(file.path).createSync(target.path);
      expect(candidate.probe().status, LlamaCppOpenVinoStatus.sidecarMissing);
    }
    for (final cacheDir in [
      'token-bearing/relative',
      path.join(bundle.path, 'token-bearing'),
    ]) {
      final report = candidate.probe(cacheDir: cacheDir);
      expect(report.status, LlamaCppOpenVinoStatus.probeFailed);
      expect(report.unsupportedReason, isNot(contains('token-bearing')));
    }
  });

  test('preserves every owner status and fails closed on an unknown code', () {
    const expected = [
      LlamaCppOpenVinoStatus.available,
      LlamaCppOpenVinoStatus.probeFailed,
      LlamaCppOpenVinoStatus.unsupportedPlatform,
      LlamaCppOpenVinoStatus.sidecarMissing,
      LlamaCppOpenVinoStatus.sidecarLoadFailed,
      LlamaCppOpenVinoStatus.versionMismatch,
      LlamaCppOpenVinoStatus.invalidSetting,
      LlamaCppOpenVinoStatus.unsupportedDevice,
      LlamaCppOpenVinoStatus.noDevice,
      LlamaCppOpenVinoStatus.missingDriver,
      LlamaCppOpenVinoStatus.deviceAccessDenied,
      LlamaCppOpenVinoStatus.driverVersionMismatch,
      LlamaCppOpenVinoStatus.deviceConflict,
      LlamaCppOpenVinoStatus.probeFailed,
      LlamaCppOpenVinoStatus.unsafeProcessPolicy,
      LlamaCppOpenVinoStatus.probeCrashed,
      LlamaCppOpenVinoStatus.foreignRuntime,
    ];
    for (final (code, status) in expected.indexed) {
      final result = resolver(code: code).open(cacheDir: bundle.path);
      expect(result.report.status, status, reason: 'owner status $code');
      expect(result.report.isAvailable, code == 0);
      expect(result.device == nullptr, code != 0);
    }
    expect(
      resolver(code: 99).probe().status,
      LlamaCppOpenVinoStatus.probeFailed,
    );
    expect(
      resolver(device: false).open().report.status,
      LlamaCppOpenVinoStatus.probeFailed,
    );
  });

  test('retains SDK releases and device clocks without admitting paths', () {
    const build = '2026.4.1-22982-e213a147257-releases/2026/4';
    const cpu = 'VirtualApple @ 2.50GHz';
    final report = resolver(version: build, description: cpu).probe();
    expect(report.openvinoVersion, build);
    expect(report.deviceDescription, cpu);
    final redacted = resolver(
      version: '2026.4.1-private/secret',
      description: 'CPU /private/secret',
    ).probe();
    expect(redacted.openvinoVersion, isNull);
    expect(redacted.deviceDescription, isNull);
  });

  test('preserves safe details without echoing private paths or values', () {
    final setting = resolver(code: 6, detail: 'GGML_OPENVINO_CUSTOM').probe();
    expect(setting.detail, 'GGML_OPENVINO_CUSTOM');
    expect(setting.unsupportedReason, contains('GGML_OPENVINO_CUSTOM'));
    expect(
      resolver(
        code: 6,
        detail: 'GGML_OPENVINO_CACHE_DIR=/private/abc',
      ).probe().detail,
      isNull,
    );
    expect(
      resolver(code: 4, detail: '/private/abc: loader error').probe().detail,
      isNull,
    );
    final origin = resolver(
      code: 16,
      detail: 'runtime origin: libtbb.so.12',
    ).probe();
    expect(origin.detail, 'runtime origin: libtbb.so.12');
    expect(origin.unsupportedReason, contains('oneTBB'));
    expect(
      resolver(
        code: 16,
        detail: 'foreign runtime object: libopenvino-secret.so',
      ).probe().detail,
      'foreign OpenVINO library',
    );
  });
}
