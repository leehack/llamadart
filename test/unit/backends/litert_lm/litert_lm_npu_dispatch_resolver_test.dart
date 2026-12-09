@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_npu_dispatch_resolver.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const extracted = '/secret/app/lib/arm64';
const apk = '/data/app/random/split_config.arm64_v8a.apk';
const tensor = 'libLiteRtDispatch_GoogleTensor.so';
const mediaTek = 'libLiteRtDispatch_MediaTek.so';
const qualcomm = 'libLiteRtDispatch_Qualcomm.so';

void main() {
  LiteRtLmNpuDispatchResolver resolver({
    bool android = true,
    Abi abi = Abi.androidArm64,
    String? loadedPath = '$extracted/libLiteRtLm.so',
    String? maps,
    String? abiError,
    bool loaded = true,
    bool? hasResolvedSettingsAbi,
    bool exists = true,
    List<String> entries = const [tensor],
    List<String> Function(String)? listDirectoryFileNames,
    bool Function(String)? canReadFile,
    String? Function(String)? readAndroidProperty,
  }) => LiteRtLmNpuDispatchResolver(
    isAndroid: () => android,
    currentAbi: () => abi,
    inspectLoadedRuntime: ({required bool resolvePath}) => (
      dliFname: resolvePath ? loadedPath : null,
      procMaps: resolvePath ? maps : null,
      abiError: abiError,
      libraryLoaded: loaded,
      hasResolvedSettingsAbi: hasResolvedSettingsAbi,
    ),
    directoryExists: (_) => exists,
    listDirectoryFileNames: listDirectoryFileNames ?? (_) => entries,
    canReadFile: canReadFile ?? (_) => true,
    readAndroidProperty: readAndroidProperty,
  );

  test('keeps the optional capability when dispatch is refused', () {
    final reports = [
      resolver(
        abiError: 'runtime has no placement ABI',
        hasResolvedSettingsAbi: true,
      ).resolve(),
      resolver(
        loadedPath: '$apk!/lib/arm64-v8a/libLiteRtLm.so',
        hasResolvedSettingsAbi: true,
      ).resolve(),
      resolver(loadedPath: null, hasResolvedSettingsAbi: true).resolve(),
      resolver(entries: const [], hasResolvedSettingsAbi: true).resolve(),
      resolver(
        entries: const [tensor, mediaTek],
        hasResolvedSettingsAbi: true,
      ).resolve(),
      resolver(
        readAndroidProperty: (_) => '35',
        hasResolvedSettingsAbi: true,
      ).resolve(),
    ];
    expect(reports.map((report) => report.status), [
      LiteRtLmNpuDispatchStatus.runtimeUnsupported,
      LiteRtLmNpuDispatchStatus.extractionDisabled,
      LiteRtLmNpuDispatchStatus.unresolvableDirectory,
      LiteRtLmNpuDispatchStatus.missingDispatcher,
      LiteRtLmNpuDispatchStatus.multipleDispatchers,
      LiteRtLmNpuDispatchStatus.unsupportedTensorFirmware,
    ]);
    expect(
      reports.map((report) => report.hasResolvedSettingsAbi),
      everyElement(isTrue),
    );
    expect(resolver(loaded: false).resolve().hasResolvedSettingsAbi, isNull);
    expect(resolver(android: false).resolve().hasResolvedSettingsAbi, isNull);
  });

  test('uses dladdr ahead of a competing path in proc maps', () {
    final report = resolver(
      maps: '123-456 r-xp 00000000 00:00 0 /wrong/libLiteRtLm.so',
    ).resolve();
    expect(report.status, LiteRtLmNpuDispatchStatus.available);
    expect(report.dispatchLibDir, extracted);
    expect(report.hasPlacementAbi, isTrue);
  });

  for (final suffix in ['', ' (deleted)']) {
    test('falls back to an extracted proc maps path (suffix: "$suffix")', () {
      final report = resolver(
        loadedPath: 'libLiteRtLm.so',
        maps:
            '123-456 r-xp 00000000 00:00 0 $extracted/libLiteRtLm.so.1$suffix',
      ).resolve();
      expect(report.status, LiteRtLmNpuDispatchStatus.available);
      expect(report.dispatchLibDir, extracted);
    });
  }

  test('refuses direct APK-backed loading despite extracted maps', () {
    final report = resolver(
      loadedPath: '$apk!/lib/arm64-v8a/libLiteRtLm.so',
      maps: '123-456 r-xp 00000000 00:00 0 $extracted/libLiteRtLm.so',
    ).resolve();
    expect(report.status, LiteRtLmNpuDispatchStatus.extractionDisabled);
    expect(report.unsupportedReason, contains('useLegacyPackaging = true'));
    expect(report.unsupportedReason, isNot(contains(apk)));
  });

  test('falls back to probable APK-backed loading from proc maps', () {
    expect(
      resolver(
        loadedPath: 'libLiteRtLm.so',
        maps: '123-456 r-xp 00000000 00:00 0 $apk',
      ).resolve().status,
      LiteRtLmNpuDispatchStatus.extractionDisabled,
    );
  });

  test('reports an unresolvable runtime directory', () {
    for (final report in [
      resolver(loadedPath: null).resolve(),
      resolver(exists: false).resolve(),
    ]) {
      expect(report.status, LiteRtLmNpuDispatchStatus.unresolvableDirectory);
      expect(report.dispatchLibDir, isNull);
      expect(report.unsupportedReason, isNot(contains(extracted)));
    }
  });

  test('rejects an explicit APK path before inspecting the runtime', () {
    final report = resolver(
      loaded: false,
    ).resolve(dispatchLibDir: '$apk!/lib/arm64-v8a');
    expect(report.status, LiteRtLmNpuDispatchStatus.extractionDisabled);
    expect(report.hasPlacementAbi, isNull);
    expect(report.dispatchLibDir, isNull);
    expect(report.unsupportedReason, contains('useLegacyPackaging = true'));
    expect(report.unsupportedReason, isNot(contains(apk)));
  });

  test('an explicit extracted directory bypasses dladdr', () {
    final report = resolver(
      loadedPath: '$apk!/lib/arm64-v8a/libLiteRtLm.so',
    ).resolve(dispatchLibDir: '/explicit');
    expect(report.status, LiteRtLmNpuDispatchStatus.available);
    expect(report.dispatchLibDir, '/explicit');
  });

  for (final (basename, vendor) in [
    (mediaTek, LiteRtLmNpuVendor.mediaTek),
    (tensor, LiteRtLmNpuVendor.googleTensor),
  ]) {
    test('uses a separate SplitCompat directory for $vendor', () {
      const featureDir =
          '/data/user/0/app/files/splitcompat/1/native-libraries/npu';
      final dispatch = resolver(
        listDirectoryFileNames: (directory) => switch (directory) {
          extracted => ['libLiteRtLm.so'],
          featureDir => [basename],
          _ => fail('Unexpected directory: $directory'),
        },
        canReadFile: (path) => path == '$featureDir/$basename',
      );

      expect(
        dispatch.resolve().status,
        LiteRtLmNpuDispatchStatus.missingDispatcher,
      );

      final report = dispatch.resolve(dispatchLibDir: featureDir);
      expect(report.status, LiteRtLmNpuDispatchStatus.available);
      expect(report.dispatchLibDir, featureDir);
      expect(report.vendor, vendor);
      expect(report.discoveredLibraries, [basename]);
      expect(report.hasPlacementAbi, isTrue);
    });
  }

  test('reports an absent vendor split in the extracted base directory', () {
    final report = resolver(entries: ['libLiteRtLm.so']).resolve();
    expect(report.status, LiteRtLmNpuDispatchStatus.missingDispatcher);
    expect(report.hasPlacementAbi, isTrue);
    expect(report.dispatchLibDir, isNull);
    expect(report.vendor, isNull);
    expect(report.discoveredLibraries, isEmpty);
    expect(report.unsupportedReason, contains('Play Feature Delivery'));
  });

  test('reports missing dispatch if there are no matching libraries', () {
    for (final report in [
      resolver(exists: false).resolve(dispatchLibDir: extracted),
      resolver(
        entries: [
          'libLiteRtLm.so',
          'libLiteRtCompilerPlugin_google_tensor.so',
          'libQnnHtp.so',
        ],
      ).resolve(),
    ]) {
      expect(report.status, LiteRtLmNpuDispatchStatus.missingDispatcher);
      expect(report.unsupportedReason, isNot(contains(extracted)));
    }
  });

  test('reports a single unreadable dispatcher as missing', () {
    final report = resolver(
      canReadFile: (path) {
        expect(path, '$extracted/$tensor');
        return false;
      },
    ).resolve();
    expect(report.status, LiteRtLmNpuDispatchStatus.missingDispatcher);
    expect(report.dispatchLibDir, isNull);
    expect(report.discoveredLibraries, [tensor]);
  });

  test('distinguishes discovery and override directory listing failures', () {
    final inaccessible = resolver(
      listDirectoryFileNames: (path) =>
          throw FileSystemException('Permission denied', path),
    );
    final discovered = inaccessible.resolve();
    expect(discovered.status, LiteRtLmNpuDispatchStatus.unresolvableDirectory);
    expect(discovered.unsupportedReason, isNot(contains(extracted)));
    final override = inaccessible.resolve(dispatchLibDir: extracted);
    expect(override.status, LiteRtLmNpuDispatchStatus.missingDispatcher);
    expect(override.unsupportedReason, isNot(contains(extracted)));
  });

  test('requires ABI 1 from the loaded v1 runtime', () {
    for (final error in [
      'runtime uses the legacy C API',
      'runtime is missing litert_lm_native_npu_abi_version',
      'runtime reports NPU placement ABI 2',
    ]) {
      final report = resolver(abiError: error).resolve();
      expect(report.status, LiteRtLmNpuDispatchStatus.runtimeUnsupported);
      expect(report.hasPlacementAbi, isFalse);
      expect(report.unsupportedReason, contains('v0.20.0-1'));
    }
    final missing = resolver(loaded: false).resolve();
    expect(missing.status, LiteRtLmNpuDispatchStatus.runtimeUnsupported);
    expect(missing.hasPlacementAbi, isNull);
  });

  test('only Android arm64 is supported', () {
    for (final report in [
      resolver(android: false).resolve(),
      resolver(abi: Abi.androidX64).resolve(),
      resolver(abi: Abi.androidArm).resolve(),
    ]) {
      expect(report.status, LiteRtLmNpuDispatchStatus.unsupportedPlatform);
      expect(report.unsupportedReason, contains('android_arm64'));
      expect(report.hasPlacementAbi, isNull);
    }
  });

  for (final (name, vendor) in [
    ('GoogleTensor', LiteRtLmNpuVendor.googleTensor),
    ('GoogleTest', LiteRtLmNpuVendor.googleTensor),
    ('Qualcomm', LiteRtLmNpuVendor.qualcomm),
    ('MediaTek', LiteRtLmNpuVendor.mediaTek),
    ('Samsung', LiteRtLmNpuVendor.samsung),
    ('FutureVendor', LiteRtLmNpuVendor.unknown),
  ]) {
    test('infers $vendor from $name', () {
      final basename = 'libLiteRtDispatch_$name.so';
      final report = resolver(entries: [basename]).resolve();
      expect(report.vendor, vendor);
      expect(report.status, LiteRtLmNpuDispatchStatus.available);
      expect(report.dispatchLibDir, extracted);
      expect(report.discoveredLibraries, [basename]);
    });
  }

  for (final (sdk, buildId, condition) in [
    ('35', 'BP1A.250505.005', 'API 35'),
    ('36', 'BP2A.250605.031', 'BP2A'),
  ]) {
    test('Tensor refuses Android API $sdk build $buildId', () {
      final report = resolver(
        readAndroidProperty: (name) =>
            {'ro.build.version.sdk': sdk, 'ro.build.id': buildId}[name],
      ).resolve();
      expect(
        report.status,
        LiteRtLmNpuDispatchStatus.unsupportedTensorFirmware,
      );
      expect(report.vendor, LiteRtLmNpuVendor.googleTensor);
      expect(report.discoveredLibraries, [tensor]);
      expect(report.dispatchLibDir, isNull);
      expect(report.unsupportedReason, contains('Android 16 (API 36)'));
      expect(report.unsupportedReason, contains(condition));
      expect(report.unsupportedReason, isNot(contains(extracted)));
    });
  }

  test('Tensor API 36 and later pass the firmware gate', () {
    for (final sdk in ['36', '37']) {
      final report = resolver(
        readAndroidProperty: (name) => {
          'ro.build.version.sdk': sdk,
          'ro.build.id': 'BP4A.260205.001',
        }[name],
      ).resolve();
      expect(report.isAvailable, isTrue);
    }
  });

  test('other dispatchers and hosts skip the Tensor firmware check', () {
    String? unexpectedPropertyRead(String name) => fail('Unexpected: $name');
    for (final library in [
      qualcomm,
      mediaTek,
      'libLiteRtDispatch_GoogleTest.so',
    ]) {
      expect(
        resolver(
          entries: [library],
          readAndroidProperty: unexpectedPropertyRead,
        ).resolve().isAvailable,
        isTrue,
      );
    }
    expect(
      resolver(
        android: false,
        readAndroidProperty: unexpectedPropertyRead,
      ).resolve().status,
      LiteRtLmNpuDispatchStatus.unsupportedPlatform,
    );
  });

  test('refuses multiple vendor dispatch libraries in either directory', () {
    for (final directory in [null, extracted]) {
      final report = resolver(
        entries: [mediaTek, tensor],
      ).resolve(dispatchLibDir: directory);
      expect(report.status, LiteRtLmNpuDispatchStatus.multipleDispatchers);
      expect(report.discoveredLibraries, [tensor, mediaTek]);
      expect(report.unsupportedReason, contains('LiteRT#11250'));
      expect(report.unsupportedReason, contains('$tensor, $mediaTek'));
      expect(report.unsupportedReason, isNot(contains(extracted)));
    }
  });

  test('real dladdr resolves the opened engine symbol', () {
    final workspace = Directory.systemTemp.createTempSync('litert_dladdr_');
    addTearDown(() => workspace.deleteSync(recursive: true));
    final fixture = File(p.join(workspace.path, 'dispatch.c'))
      ..writeAsStringSync('void litert_lm_engine_create(void) {}');
    final libraryPath = p.join(
      workspace.resolveSymbolicLinksSync(),
      'libLiteRtLm.so',
    );
    final result = Process.runSync('cc', [
      '-shared',
      '-fPIC',
      fixture.path,
      '-o',
      libraryPath,
    ]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
    final library = DynamicLibrary.open(libraryPath);
    try {
      expect(liteRtLmLoadedLibraryPath(library), libraryPath);
    } finally {
      library.close();
    }
  }, testOn: 'mac-os || linux');
}
