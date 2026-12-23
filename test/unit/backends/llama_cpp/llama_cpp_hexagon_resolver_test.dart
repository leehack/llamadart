@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_hexagon_resolver.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    resetLlamaCppHexagonRegistrationLatchForTesting();
    tempDir = Directory.systemTemp.createTempSync('hexagon-resolver-test-');
  });

  tearDown(() {
    resetLlamaCppHexagonRegistrationLatchForTesting();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('production runtime probe reaches a typed result', () {
    final resolution = LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      locateHostModule: () => (present: false, filePath: null),
    ).resolve();

    expect(
      resolution.report.status,
      anyOf(
        LlamaCppHexagonStatus.missingHostModule,
        LlamaCppHexagonStatus.runtimeUnsupported,
      ),
    );
  });

  const validIdentity =
      'llamadart-native-build/1;owner=1eb8d501d1f20e1a0311c1d1727c42d393b5a6a9;'
      'llama.cpp=7b923e60af99239b876f33c192b736623ab573cf;ggml=10fcd50d;'
      'backends=cpu,hexagon';

  final fakeHtp0 = Pointer<ggml_backend_device>.fromAddress(0xCAFE00);
  final fakeBackend = Pointer<ggml_backend>.fromAddress(0xBEEF00);
  final fakeFreePtr =
      Pointer<NativeFunction<Void Function(Pointer<Void>)>>.fromAddress(
        0xDEAD00,
      );

  ({String assetsDir, String hostLibPath, String primaryLibPath})
  writeFixtureBundle(
    String name, {
    String identity = validIdentity,
    bool writeHostLibs = true,
    bool writeSkeletons = true,
  }) {
    final assetsDir = path.join(tempDir.path, name)..toString();
    Directory(assetsDir).createSync(recursive: true);

    final hostBytes = utf8.encode('fake-libggml-hexagon');
    final primaryBytes = utf8.encode('fake-libllamadart');
    final noticesBytes = utf8.encode('Qualcomm Hexagon Notices');
    final v75Bytes = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 75]);
    final v79Bytes = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 79]);

    final libsDir = path.join(tempDir.path, '$name-libs');
    Directory(libsDir).createSync(recursive: true);
    final hostLibPath = path.join(libsDir, 'libggml-hexagon.so');
    final primaryLibPath = path.join(libsDir, 'libllamadart.so');
    if (writeHostLibs) {
      File(hostLibPath).writeAsBytesSync(hostBytes);
      File(primaryLibPath).writeAsBytesSync(primaryBytes);
    }

    File(
      path.join(assetsDir, 'HEXAGON-NOTICES.txt'),
    ).writeAsBytesSync(noticesBytes);
    if (writeSkeletons) {
      File(
        path.join(assetsDir, 'libggml-htp-v79.so'),
      ).writeAsBytesSync(v79Bytes);
      File(
        path.join(assetsDir, 'libggml-htp-v75.so'),
      ).writeAsBytesSync(v75Bytes);
    }

    File(path.join(assetsDir, 'hexagon-assets.json')).writeAsStringSync(
      jsonEncode({
        'owner_build_identity': [identity],
        'toolchain_image': 'ghcr.io/snapdragon-toolchain/arm64-android',
        'android_ndk': '28.2.13676358',
        'hexagon_sdk': '6.7.0.0',
        'files': {
          'HEXAGON-NOTICES.txt': sha256.convert(noticesBytes).toString(),
          'assets/hexagon/libggml-htp-v75.so': sha256
              .convert(v75Bytes)
              .toString(),
          'assets/hexagon/libggml-htp-v79.so': sha256
              .convert(v79Bytes)
              .toString(),
          'libggml-hexagon.so': sha256.convert(hostBytes).toString(),
          'libllamadart.so': sha256.convert(primaryBytes).toString(),
        },
      }),
    );

    return (
      assetsDir: assetsDir,
      hostLibPath: hostLibPath,
      primaryLibPath: primaryLibPath,
    );
  }

  NativeBarrierApi makeBarrier({
    required List<String> events,
    Pointer<ggml_backend> Function(ggml_backend_dev_t, Pointer<Char>)?
    onDevInit,
    String? errorText,
  }) {
    final errBuf = errorText?.toNativeUtf8() ?? nullptr;
    if (errBuf != nullptr) {
      addTearDown(() => malloc.free(errBuf));
    }
    return NativeBarrierApi(
      lastError: () => errBuf == nullptr ? nullptr : errBuf.cast(),
      clearLastError: () => events.add('clearLastError'),
      samplerAccept: (_, _) => false,
      samplerInitGrammarLazyPatterns: (_, _, _, _, _, _, _) => nullptr,
      tokenize: (_, _, _, _, _, _, _) => 0,
      tokenToPiece: (_, _, _, _, _, _) => 0,
      memoryClear: (_, _) => false,
      mtmdBitmapInitFromAudio: (_, _) => nullptr,
      mtmdBitmapInitFromBuf: (_, _, _) => nullptr,
      mtmdBitmapInitFromFile: (_, _) => nullptr,
      ggmlBackendDevInit: (dev, params) {
        events.add('devInit:${dev.address.toRadixString(16)}');
        if (onDevInit != null) {
          return onDevInit(dev, params);
        }
        return fakeBackend;
      },
      ggmlBackendDevMemory: (_, _, _) => false,
      ggmlBackendDevGetProps: (_, _) => false,
      ggmlBackendAllocCtxTensors: (_, _) => nullptr,
      ggmlBackendTensorSet: (_, _, _, _) => false,
      ggmlBackendTensorGet: (_, _, _, _) => false,
      ggmlBackendSchedAllocGraph: (_, _) => false,
      ggmlBackendSchedSynchronize: (_) => false,
    );
  }

  ExitTeardownApi makeTeardown(List<String> events) {
    return ExitTeardownApi(
      track: (obj, free, stage) {
        events.add('track:${obj.address.toRadixString(16)}:$stage');
        return true;
      },
      untrack: (_) => true,
      free: (obj) {
        events.add('free:${obj.address.toRadixString(16)}');
      },
      freeAddress: fakeFreePtr,
      modelLoadFromFile: (_, _) => nullptr,
      initFromModel: (_, _) => nullptr,
      mtmdInitFromFile: (_, _, _) => nullptr,
      decode: (_, _) => 0,
      encode: (_, _) => 0,
      synchronize: (_) {},
      samplerSample: (_, _, _) => 0,
      stateSaveFile: (_, _, _, _) => false,
      stateLoadFile: (_, _, _, _, _) => false,
      stateSeqGetSizeExt: (_, _, _) => 0,
      stateSeqGetDataExt: (_, _, _, _, _) => 0,
      stateSeqSetDataExt: (_, _, _, _, _) => 0,
      adapterLoraInit: (_, _) => nullptr,
      mtmdTokenize: (_, _, _, _, _) => 0,
      mtmdEncodeChunk: (_, _) => 0,
      mtmdHelperEvalChunks: (_, _, _, _, _, _, _, _) => 0,
      mtmdHelperEvalChunkSingle: (_, _, _, _, _, _, _, _) => 0,
      mtmdHelperDecodeImageChunk: (_, _, _, _, _, _, _, _, _, _) => 0,
      schedGraphCompute: (_, _) => 0,
    );
  }

  test('non-Android-arm64 hosts return unsupportedPlatform with zero native '
      'calls', () {
    var runtimeChecked = false;
    var envSet = false;
    for (final (isAndroid, abi) in [
      (false, Abi.macosArm64),
      (false, Abi.linuxArm64),
      (true, Abi.androidX64),
      (true, Abi.androidArm),
    ]) {
      final resolver = LlamaCppHexagonResolver(
        isAndroid: () => isAndroid,
        currentAbi: () => abi,
        inspectRuntime: () {
          runtimeChecked = true;
          throw StateError('must not open runtime');
        },
        setEnv: (_, _, _) {
          envSet = true;
          return 0;
        },
      );

      final result = resolver.resolve(hexagonAssetsDir: '/secret/hexagon');
      expect(result.report.status, LlamaCppHexagonStatus.unsupportedPlatform);
      expect(result.report.isAvailable, isFalse);
      expect(result.htp0Device, isNull);
      expect(result.report.unsupportedReason, isNot(contains('/secret')));
    }
    expect(runtimeChecked, isFalse);
    expect(envSet, isFalse);
  });

  test('missing NativeBarrierApi, ExitTeardownApi, or unadmitted runtime '
      'returns runtimeUnsupported, closes probe handle, and never calls raw '
      'dev_init', () {
    final events = <String>[];
    for (final (admitted, barrier, teardown) in [
      (false, makeBarrier(events: events), makeTeardown(events)),
      (true, null, makeTeardown(events)),
      (true, makeBarrier(events: events), null),
    ]) {
      var closedRuntime = false;
      final resolver = LlamaCppHexagonResolver(
        isAndroid: () => true,
        currentAbi: () => Abi.androidArm64,
        inspectRuntime: () => (
          libraryLoaded: true,
          admitted: admitted,
          buildIdentity: validIdentity,
          primaryLibraryPath: null,
          barrier: barrier,
          exitTeardown: teardown,
          ggmlBackendFreeAddress: fakeFreePtr,
          close: () => closedRuntime = true,
        ),
        openFastRpc: () {
          fail('must not open FastRPC when runtime is unsupported');
        },
      );

      final result = resolver.resolve(hexagonAssetsDir: '/data/hexagon');
      expect(result.report.status, LlamaCppHexagonStatus.runtimeUnsupported);
      expect(result.report.isAvailable, isFalse);
      expect(closedRuntime, isTrue);
    }
    expect(events, isEmpty);
  });

  test('default locator reports missingHostModule for an extracted primary '
      'library without a sidecar', () {
    final bundle = writeFixtureBundle('missing-host');
    File(bundle.hostLibPath).deleteSync();
    var fastRpcOpened = false;
    final resolver = LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: validIdentity,
        primaryLibraryPath: bundle.primaryLibPath,
        barrier: makeBarrier(events: []),
        exitTeardown: makeTeardown([]),
        ggmlBackendFreeAddress: fakeFreePtr,
        close: () {},
      ),
      openFastRpc: () {
        fastRpcOpened = true;
        return (opened: false, close: () {});
      },
    );

    final result = resolver.resolve(hexagonAssetsDir: bundle.assetsDir);
    expect(result.report.status, LlamaCppHexagonStatus.missingHostModule);
    expect(result.report.hasHostModule, isFalse);
    expect(result.report.hasFastRpc, isNull);
    expect(
      result.report.unsupportedReason,
      contains('llamadart_native_backends'),
    );
    expect(result.report.unsupportedReason, isNot(contains(tempDir.path)));
    expect(fastRpcOpened, isFalse);
  });

  test('missing FastRPC returns missingFastRpc naming manifest requirement and '
      'does not call setenv', () {
    var envSet = false;
    final resolver = LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: validIdentity,
        primaryLibraryPath: null,
        barrier: makeBarrier(events: []),
        exitTeardown: makeTeardown([]),
        ggmlBackendFreeAddress: fakeFreePtr,
        close: () {},
      ),
      locateHostModule: () => (present: true, filePath: null),
      openFastRpc: () => (opened: false, close: () {}),
      setEnv: (_, _, _) {
        envSet = true;
        return 0;
      },
    );

    final result = resolver.resolve(hexagonAssetsDir: '/data/hexagon');
    expect(result.report.status, LlamaCppHexagonStatus.missingFastRpc);
    expect(result.report.hasHostModule, isTrue);
    expect(result.report.hasFastRpc, isFalse);
    expect(
      result.report.unsupportedReason,
      contains('uses-native-library android:name="libcdsprpc.so"'),
    );
    expect(envSet, isFalse);
  });

  test('returns missingSkeletonAssets for null, blank, APK-backed, missing '
      'dir, missing manifest, or empty skeleton dir before setenv', () {
    final bundle = writeFixtureBundle('empty-skeletons', writeSkeletons: false);
    final events = <String>[];
    var fastRpcClosed = false;

    final resolver = LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: validIdentity,
        primaryLibraryPath: bundle.primaryLibPath,
        barrier: makeBarrier(events: events),
        exitTeardown: makeTeardown(events),
        ggmlBackendFreeAddress: fakeFreePtr,
        close: () {},
      ),
      locateHostModule: () => (present: true, filePath: bundle.hostLibPath),
      openFastRpc: () => (opened: true, close: () => fastRpcClosed = true),
      setEnv: (name, value, overwrite) {
        events.add('setenv:$name');
        return 0;
      },
      loadBackendModule: (_) {
        events.add('load');
        return true;
      },
    );

    for (final badDir in [
      null,
      '',
      '  ',
      '/secret/app.apk!/assets/hexagon',
      path.join(tempDir.path, 'does-not-exist'),
      bundle.assetsDir,
    ]) {
      fastRpcClosed = false;
      final res = resolver.resolve(hexagonAssetsDir: badDir);
      expect(
        res.report.status,
        LlamaCppHexagonStatus.missingSkeletonAssets,
        reason: '$badDir',
      );
      expect(fastRpcClosed, isTrue);
      expect(res.report.unsupportedReason, isNot(contains(tempDir.path)));
    }
    expect(events, isEmpty);
  });

  test('returns manifestMismatch on owner_build_identity mismatch or host .so '
      'SHA-256 mismatch before setenv', () {
    final bundle = writeFixtureBundle('mismatch');
    var envCalled = false;
    var loadCalled = false;

    LlamaCppHexagonResolver buildResolver(String identity) =>
        LlamaCppHexagonResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
          inspectRuntime: () => (
            libraryLoaded: true,
            admitted: true,
            buildIdentity: identity,
            primaryLibraryPath: bundle.primaryLibPath,
            barrier: makeBarrier(events: []),
            exitTeardown: makeTeardown([]),
            ggmlBackendFreeAddress: fakeFreePtr,
            close: () {},
          ),
          openFastRpc: () => (opened: true, close: () {}),
          setEnv: (_, _, _) {
            envCalled = true;
            return 0;
          },
          isHtp0Registered: () => false,
          loadBackendModule: (_) {
            loadCalled = true;
            return false;
          },
        );

    final idMismatch = buildResolver(
      'llamadart-native-build/1;owner=other;llama.cpp=deadbeef;',
    ).resolve(hexagonAssetsDir: bundle.assetsDir);
    expect(idMismatch.report.status, LlamaCppHexagonStatus.manifestMismatch);
    expect(envCalled, isFalse);
    expect(loadCalled, isFalse);

    for (final libraryPath in [bundle.hostLibPath, bundle.primaryLibPath]) {
      final library = File(libraryPath);
      final original = library.readAsBytesSync();
      library.writeAsStringSync('tampered-host-lib');
      final mismatch = buildResolver(
        validIdentity,
      ).resolve(hexagonAssetsDir: bundle.assetsDir);
      expect(mismatch.report.status, LlamaCppHexagonStatus.manifestMismatch);
      expect(
        mismatch.report.unsupportedReason,
        contains(path.basename(libraryPath)),
      );
      expect(envCalled, isFalse);
      expect(loadCalled, isFalse);
      library.writeAsBytesSync(original);
    }
  });

  test(
    'default locator refuses unverifiable host paths before loading the sidecar',
    () {
      final bundle = writeFixtureBundle('unresolved-default-host');
      File(bundle.hostLibPath).deleteSync();
      Directory(bundle.hostLibPath).createSync();
      final symlinkedPrimary = Link(path.join(tempDir.path, 'libllamadart.so'))
        ..createSync(bundle.primaryLibPath);
      for (final primaryPath in [
        bundle.primaryLibPath,
        symlinkedPrimary.path,
        path.join(tempDir.path, 'missing', 'libllamadart.so'),
        '/private/app/base.apk!/lib/arm64-v8a/libllamadart.so',
        'libllamadart.so',
        null,
      ]) {
        final events = <String>[];
        final result = LlamaCppHexagonResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
          inspectRuntime: () => (
            libraryLoaded: true,
            admitted: true,
            buildIdentity: validIdentity,
            primaryLibraryPath: primaryPath,
            barrier: makeBarrier(events: events),
            exitTeardown: makeTeardown(events),
            ggmlBackendFreeAddress: fakeFreePtr,
            close: () => events.add('closeRuntime'),
          ),
          openFastRpc: () {
            events.add('openFastRpc');
            return (opened: true, close: null);
          },
          loadBackendModule: (_) {
            events.add('loadBackendModule');
            return true;
          },
        ).resolve(hexagonAssetsDir: bundle.assetsDir);

        expect(result.report.status, LlamaCppHexagonStatus.runtimeUnsupported);
        expect(result.report.unsupportedReason, contains('useLegacyPackaging'));
        expect(result.report.unsupportedReason, contains('libggml-hexagon.so'));
        expect(result.report.unsupportedReason, isNot(contains('/private/')));
        expect(result.report.hasHostModule, isNull);
        expect(result.report.hasFastRpc, isNull);
        expect(events, ['closeRuntime']);
      }
    },
  );

  test(
    'default locator rejects a symlinked sidecar with the expected digest',
    () {
      final bundle = writeFixtureBundle('linked-host');
      final target = File(
        bundle.hostLibPath,
      ).renameSync(path.join(tempDir.path, 'sidecar-target.so'));
      Link(bundle.hostLibPath).createSync(target.path);
      final events = <String>[];

      final result = LlamaCppHexagonResolver(
        isAndroid: () => true,
        currentAbi: () => Abi.androidArm64,
        inspectRuntime: () => (
          libraryLoaded: true,
          admitted: true,
          buildIdentity: validIdentity,
          primaryLibraryPath: bundle.primaryLibPath,
          barrier: makeBarrier(events: events),
          exitTeardown: makeTeardown(events),
          ggmlBackendFreeAddress: fakeFreePtr,
          close: () => events.add('closeRuntime'),
        ),
        openFastRpc: () =>
            (opened: true, close: () => events.add('closeFastRpc')),
        getEnv: (_) => null,
        setEnv: (_, _, _) {
          events.add('setenv');
          return 0;
        },
        isHtp0Registered: () => false,
        loadBackendModule: (_) {
          events.add('loadBackendModule');
          return true;
        },
        findHtp0Device: () => fakeHtp0,
      ).resolve(hexagonAssetsDir: bundle.assetsDir);

      expect(result.report.status, LlamaCppHexagonStatus.manifestMismatch);
      expect(result.report.unsupportedReason, contains('symbolic link'));
      expect(result.report.unsupportedReason, isNot(contains(tempDir.path)));
      expect(events, ['closeFastRpc', 'closeRuntime']);
    },
  );

  for (final libraryName in ['libggml-hexagon.so', 'libllamadart.so']) {
    final isPrimary = libraryName == 'libllamadart.so';
    const privateApk = '/private/app/split_config.arm64_v8a.apk';
    for (final description in ['APK-backed', 'unresolved', 'missing']) {
      test('refuses $description $libraryName before HTP registration', () {
        final bundle = writeFixtureBundle('unverified');
        final unverifiedPath = switch (description) {
          'APK-backed' => '$privateApk!/lib/arm64-v8a/$libraryName',
          'missing' => path.join(tempDir.path, libraryName),
          _ => null,
        };
        final hostPath = isPrimary ? bundle.hostLibPath : unverifiedPath;
        final events = <String>[];
        final result = LlamaCppHexagonResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
          inspectRuntime: () => (
            libraryLoaded: true,
            admitted: true,
            buildIdentity: validIdentity,
            primaryLibraryPath: isPrimary
                ? unverifiedPath
                : bundle.primaryLibPath,
            barrier: makeBarrier(events: events),
            exitTeardown: makeTeardown(events),
            ggmlBackendFreeAddress: fakeFreePtr,
            close: () => events.add('closeRuntime'),
          ),
          locateHostModule: () => (present: true, filePath: hostPath),
          openFastRpc: () =>
              (opened: true, close: () => events.add('closeFastRpc')),
          isHtp0Registered: () => false,
          setEnv: (_, _, _) {
            events.add('setenv');
            return 0;
          },
          loadBackendModule: (_) {
            events.add('register');
            return true;
          },
          findHtp0Device: () => fakeHtp0,
        ).resolve(hexagonAssetsDir: bundle.assetsDir);

        expect(result.report.status, LlamaCppHexagonStatus.runtimeUnsupported);
        expect(result.report.isAvailable, isFalse);
        expect(result.report.hasHostModule, isTrue);
        expect(result.report.hasFastRpc, isTrue);
        expect(
          result.report.unsupportedReason,
          contains('$libraryName SHA-256'),
        );
        expect(
          result.report.unsupportedReason,
          contains('useLegacyPackaging = true'),
        );
        expect(
          result.report.unsupportedReason,
          isNot(anyOf(contains(privateApk), contains(tempDir.path))),
        );
        expect(result.htp0Device, isNull);
        expect(events, ['closeFastRpc', 'closeRuntime']);
      });
    }
  }

  test('returns invalidSkeletonHash on 1-byte skeleton flip, extra skeleton, '
      'or symlinked skeleton before setenv', () {
    var envCalled = false;

    LlamaCppHexagonResolver buildResolver(
      String hostLibPath,
      String primaryLibPath,
    ) => LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: validIdentity,
        primaryLibraryPath: primaryLibPath,
        barrier: makeBarrier(events: []),
        exitTeardown: makeTeardown([]),
        ggmlBackendFreeAddress: fakeFreePtr,
        close: () {},
      ),
      locateHostModule: () => (present: true, filePath: hostLibPath),
      openFastRpc: () => (opened: true, close: () {}),
      setEnv: (_, _, _) {
        envCalled = true;
        return 0;
      },
    );

    final flipped = writeFixtureBundle('flipped');
    final v79 = File(path.join(flipped.assetsDir, 'libggml-htp-v79.so'));
    final bytes = v79.readAsBytesSync();
    bytes[0] = bytes[0] ^ 0xff;
    v79.writeAsBytesSync(bytes);
    expect(
      buildResolver(
        flipped.hostLibPath,
        flipped.primaryLibPath,
      ).resolve(hexagonAssetsDir: flipped.assetsDir).report.status,
      LlamaCppHexagonStatus.invalidSkeletonHash,
    );

    final extra = writeFixtureBundle('extra');
    File(
      path.join(extra.assetsDir, 'libggml-htp-v99.so'),
    ).writeAsBytesSync([1, 2, 3]);
    expect(
      buildResolver(
        extra.hostLibPath,
        extra.primaryLibPath,
      ).resolve(hexagonAssetsDir: extra.assetsDir).report.status,
      LlamaCppHexagonStatus.invalidSkeletonHash,
    );

    final linked = writeFixtureBundle('linked');
    final target = File(path.join(linked.assetsDir, 'libggml-htp-v79.so'));
    final copy = File(path.join(tempDir.path, 'outside.so'))
      ..writeAsBytesSync(target.readAsBytesSync());
    target.deleteSync();
    Link(target.path).createSync(copy.path);
    expect(
      buildResolver(
        linked.hostLibPath,
        linked.primaryLibPath,
      ).resolve(hexagonAssetsDir: linked.assetsDir).report.status,
      LlamaCppHexagonStatus.invalidSkeletonHash,
    );

    expect(envCalled, isFalse);
  });

  test('sets ADSP_LIBRARY_PATH and GGML_HEXAGON_LIBHTP_DIR strictly before '
      'ggml_backend_load, probes via NativeBarrierApi + ExitTeardownApi, closes '
      'handles in finally, and enforces process latch', () {
    final bundleA = writeFixtureBundle('bundleA');
    final bundleB = writeFixtureBundle('bundleB');
    final events = <String>[];
    final processEnv = <String, String>{};
    var htpLoaded = false;

    final resolver = LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: validIdentity,
        primaryLibraryPath: bundleA.primaryLibPath,
        barrier: makeBarrier(events: events),
        exitTeardown: makeTeardown(events),
        ggmlBackendFreeAddress: fakeFreePtr,
        close: () => events.add('closeRuntime'),
      ),
      openFastRpc: () =>
          (opened: true, close: () => events.add('closeFastRpc')),
      setEnv: (name, value, overwrite) {
        events.add('setenv:$name=$overwrite');
        processEnv[name] = value;
        return 0;
      },
      getEnv: (name) => processEnv[name],
      loadBackendModule: (target) {
        expect(target, bundleA.hostLibPath);
        events.add('load:${path.basename(target)}');
        htpLoaded = true;
        return true;
      },
      findHtp0Device: () {
        events.add('findHtp0');
        return htpLoaded ? fakeHtp0 : null;
      },
    );

    final ok = resolver.resolve(hexagonAssetsDir: bundleA.assetsDir);
    expect(ok.report.status, LlamaCppHexagonStatus.available);
    expect(ok.report.isAvailable, isTrue);
    expect(ok.report.deviceName, 'HTP0');
    expect(ok.report.hasFastRpc, isTrue);
    expect(ok.report.hasHostModule, isTrue);
    expect(ok.report.unsupportedReason, isNull);
    expect(ok.report.verifiedSkeletons, [
      'libggml-htp-v75.so',
      'libggml-htp-v79.so',
    ]);
    expect(ok.htp0Device, fakeHtp0);

    final adspIndex = events.indexOf('setenv:ADSP_LIBRARY_PATH=1');
    final libhtpIndex = events.indexOf('setenv:GGML_HEXAGON_LIBHTP_DIR=1');
    final loadIndex = events.indexOf('load:libggml-hexagon.so');
    final devInitIndex = events.indexOf('devInit:cafe00');
    final trackIndex = events.indexOf(
      'track:beef00:${exitStageValue(ShutdownStage.backend)}',
    );
    final freeIndex = events.indexOf('free:beef00');
    expect(adspIndex, greaterThanOrEqualTo(0));
    expect(libhtpIndex, greaterThanOrEqualTo(0));
    expect(loadIndex, greaterThan(adspIndex));
    expect(loadIndex, greaterThan(libhtpIndex));
    expect(devInitIndex, greaterThan(loadIndex));
    expect(trackIndex, greaterThan(devInitIndex));
    expect(freeIndex, greaterThan(trackIndex));
    expect(events, contains('closeFastRpc'));
    expect(events, contains('closeRuntime'));

    // Re-probing with the same directory skips redundant setenv/load.
    events.clear();
    final sameAgain = resolver.resolve(hexagonAssetsDir: bundleA.assetsDir);
    expect(sameAgain.report.status, LlamaCppHexagonStatus.available);
    expect(
      events.where((e) => e.startsWith('setenv:') || e.startsWith('load:')),
      isEmpty,
    );

    // Re-probing with a different directory returns reinitializationRequired.
    events.clear();
    final differentDir = LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: validIdentity,
        primaryLibraryPath: bundleB.primaryLibPath,
        barrier: makeBarrier(events: events),
        exitTeardown: makeTeardown(events),
        ggmlBackendFreeAddress: fakeFreePtr,
        close: () {},
      ),
      locateHostModule: () => (present: true, filePath: bundleB.hostLibPath),
      openFastRpc: () => (opened: true, close: () {}),
      setEnv: (_, _, _) {
        events.add('setenv');
        return 0;
      },
      getEnv: (name) => processEnv[name],
      loadBackendModule: (_) {
        events.add('load');
        return true;
      },
    ).resolve(hexagonAssetsDir: bundleB.assetsDir);
    expect(
      differentDir.report.status,
      LlamaCppHexagonStatus.reinitializationRequired,
    );
    expect(events, isEmpty);
  });

  test('cross-isolate readback allows same dir and rejects different dir '
      'when in-isolate latch is empty', () {
    final bundleA = writeFixtureBundle('crossA');
    final bundleB = writeFixtureBundle('crossB');
    final events = <String>[];
    final processEnv = <String, String>{};
    var htpLoaded = false;

    LlamaCppHexagonResolver buildForBundle(
      ({String assetsDir, String hostLibPath, String primaryLibPath}) bundle,
    ) => LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: validIdentity,
        primaryLibraryPath: bundle.primaryLibPath,
        barrier: makeBarrier(events: events),
        exitTeardown: makeTeardown(events),
        ggmlBackendFreeAddress: fakeFreePtr,
        close: () {},
      ),
      locateHostModule: () => (present: true, filePath: bundle.hostLibPath),
      openFastRpc: () => (opened: true, close: () {}),
      setEnv: (name, value, overwrite) {
        events.add('setenv:$name=$value');
        processEnv[name] = value;
        return 0;
      },
      getEnv: (name) => processEnv[name],
      loadBackendModule: (target) {
        events.add('load:${path.basename(target)}');
        htpLoaded = true;
        return true;
      },
      findHtp0Device: () => htpLoaded ? fakeHtp0 : null,
    );

    // Isolate 1 (probe): registers dir A in shared OS process state.
    final probeResult = buildForBundle(
      bundleA,
    ).resolve(hexagonAssetsDir: bundleA.assetsDir);
    expect(probeResult.report.status, LlamaCppHexagonStatus.available);

    // Another runtime can prepend its own dispatch directory.
    processEnv['ADSP_LIBRARY_PATH'] =
        '${bundleB.assetsDir};${processEnv['ADSP_LIBRARY_PATH']}';

    // Isolate 2 (worker): fresh in-isolate latch, same directory -> succeeds
    // without calling setenv or ggml_backend_load again.
    resetLlamaCppHexagonRegistrationLatchForTesting();
    events.clear();
    final sameDirLoad = buildForBundle(
      bundleA,
    ).resolve(hexagonAssetsDir: bundleA.assetsDir);
    expect(sameDirLoad.report.status, LlamaCppHexagonStatus.available);
    expect(
      events.where((e) => e.startsWith('setenv:') || e.startsWith('load:')),
      isEmpty,
    );
    expect(events, contains('devInit:cafe00'));

    // Isolate 3 (another worker): fresh in-isolate latch, different directory ->
    // reinitializationRequired without touching setenv, load, or devInit.
    resetLlamaCppHexagonRegistrationLatchForTesting();
    events.clear();
    final diffDirLoad = buildForBundle(
      bundleB,
    ).resolve(hexagonAssetsDir: bundleB.assetsDir);
    expect(
      diffDirLoad.report.status,
      LlamaCppHexagonStatus.reinitializationRequired,
    );
    expect(events, isEmpty);
  });

  group('ADSP_LIBRARY_PATH', () {
    late ({String assetsDir, String hostLibPath, String primaryLibPath}) bundle;
    late String canonicalDir;
    late Map<String, String> processEnv;
    late List<String> events;

    setUp(() {
      bundle = writeFixtureBundle('adsp');
      canonicalDir = Directory(bundle.assetsDir).resolveSymbolicLinksSync();
      processEnv = {};
      events = [];
    });

    LlamaCppHexagonResolution resolve({required bool alreadyRegistered}) =>
        LlamaCppHexagonResolver(
          isAndroid: () => true,
          currentAbi: () => Abi.androidArm64,
          inspectRuntime: () => (
            libraryLoaded: true,
            admitted: true,
            buildIdentity: validIdentity,
            primaryLibraryPath: bundle.primaryLibPath,
            barrier: makeBarrier(events: events),
            exitTeardown: makeTeardown(events),
            ggmlBackendFreeAddress: fakeFreePtr,
            close: null,
          ),
          locateHostModule: () => (present: true, filePath: bundle.hostLibPath),
          openFastRpc: () => (opened: true, close: null),
          setEnv: (name, value, _) {
            events.add('setenv:$name');
            processEnv[name] = value;
            return 0;
          },
          getEnv: (name) => processEnv[name],
          loadBackendModule: (_) {
            events.add('load');
            return true;
          },
          findHtp0Device: () => fakeHtp0,
          isHtp0Registered: () => alreadyRegistered,
        ).resolve(hexagonAssetsDir: bundle.assetsDir);

    const otherDirs = '/app/qualcomm;/vendor/dsp;/app/qualcomm';
    for (final variant in ['unset', 'empty', 'existing', 'duplicates']) {
      test('registers with the canonical directory first when $variant', () {
        final previous = switch (variant) {
          'unset' => null,
          'empty' => '',
          'existing' => otherDirs,
          _ =>
            ';;$canonicalDir;/app/qualcomm;$canonicalDir;;/vendor/dsp;'
                '/app/qualcomm;$canonicalDir;',
        };
        if (previous != null) processEnv['ADSP_LIBRARY_PATH'] = previous;

        final result = resolve(alreadyRegistered: false);

        expect(result.report.status, LlamaCppHexagonStatus.available);
        expect(processEnv['GGML_HEXAGON_LIBHTP_DIR'], canonicalDir);
        expect(
          processEnv['ADSP_LIBRARY_PATH'],
          variant == 'unset' || variant == 'empty'
              ? canonicalDir
              : '$canonicalDir;$otherDirs',
        );
      });
    }

    for (final variant in ['unset', 'singleton', 'list']) {
      test('refuses already registered HTP0 with $variant search path and '
          'no recorded skeleton directory', () {
        final previous = switch (variant) {
          'unset' => null,
          'singleton' => canonicalDir,
          _ => '/app/qualcomm;$canonicalDir',
        };
        if (previous != null) processEnv['ADSP_LIBRARY_PATH'] = previous;

        final result = resolve(alreadyRegistered: true);

        expect(
          result.report.status,
          LlamaCppHexagonStatus.reinitializationRequired,
        );
        expect(result.report.unsupportedReason, contains('cannot verify'));
        expect(events, isEmpty);
      });
    }
  });

  test('caught session failure returns sessionFailed with path-free reason', () {
    final bundle = writeFixtureBundle('session-fail');
    final events = <String>[];

    final resolver = LlamaCppHexagonResolver(
      isAndroid: () => true,
      currentAbi: () => Abi.androidArm64,
      inspectRuntime: () => (
        libraryLoaded: true,
        admitted: true,
        buildIdentity: validIdentity,
        primaryLibraryPath: bundle.primaryLibPath,
        barrier: makeBarrier(
          events: events,
          onDevInit: (_, _) => nullptr,
          errorText:
              'Failed to open ${bundle.assetsDir}/libggml-htp-v79.so via FastRPC',
        ),
        exitTeardown: makeTeardown(events),
        ggmlBackendFreeAddress: fakeFreePtr,
        close: () {},
      ),
      locateHostModule: () => (present: true, filePath: bundle.hostLibPath),
      openFastRpc: () => (opened: true, close: () {}),
      setEnv: (_, _, _) => 0,
      getEnv: (_) => null,
      loadBackendModule: (_) => true,
      findHtp0Device: () => fakeHtp0,
      isHtp0Registered: () => false,
    );

    final failed = resolver.resolve(hexagonAssetsDir: bundle.assetsDir);
    expect(failed.report.status, LlamaCppHexagonStatus.sessionFailed);
    expect(failed.report.isAvailable, isFalse);
    expect(failed.report.unsupportedReason, contains('FastRPC'));
    expect(failed.report.unsupportedReason, isNot(contains(tempDir.path)));
    expect(failed.report.unsupportedReason, isNot(contains(bundle.assetsDir)));
  });
}
