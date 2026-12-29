@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import 'package:llamadart/src/hook/native_archive_digest.dart';
import 'package:llamadart/src/hook/native_release_manifest.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';

import '../../../hook/build.dart' as build_hook;
import '../../support/android_probe_elf_fixture.dart';
import '../../support/hook_core_version.dart';
import '../../support/native_bundle_cache.dart';
import '../../support/openvino_sidecar_fixture.dart';
import '../../support/runtime_bundle_http_fixture.dart';

const _tag = 'v9.9.8';
const _coreArchive = 'llamadart-native-windows-x64-$_tag.tar.gz';
const _sidecarBundle = 'windows-x64-cuda12';
const _sidecarArchive = 'llamadart-native-$_sidecarBundle-$_tag.tar.gz';

const _coreLibraries = [
  'llamadart.dll',
  'llama.dll',
  'llama-common.dll',
  'mtmd.dll',
  'ggml.dll',
  'ggml-base.dll',
  'ggml-cpu.dll',
  'ggml-vulkan.dll',
];

const _cudaLibraries = [
  'ggml-cuda.dll',
  'cudart64_12.dll',
  'cublas64_12.dll',
  'cublasLt64_12.dll',
];

String _url(String asset) =>
    'https://github.com/leehack/llamadart-native/releases/download/$_tag/'
    '$asset';

final _sumsUrl = _url('SHA256SUMS');
final _manifestUrl = _url('assets.json');
final _coreUrl = _url(_coreArchive);
final _sidecarUrl = _url(_sidecarArchive);

void main() {
  // Each test builds in its own package root, so the hook's
  // `.dart_tool/llamadart/native_bundles_v2` cache never touches this checkout's.
  late Directory packageRoot;
  late Directory releaseCacheDir;

  setUp(() {
    packageRoot = Directory.systemTemp.createTempSync('sidecar-root-');
    File(path.join(packageRoot.path, 'pubspec.yaml')).writeAsStringSync(
      'name: llamadart\nversion: ${readCheckoutCoreVersion()}\n',
    );
    releaseCacheDir = Directory(_bundlesDir(packageRoot, _tag));
  });

  tearDown(() => packageRoot.deleteSync(recursive: true));

  Future<Map<String, String>> runHook(
    RuntimeBundleHttpFixture fixture, {
    String? tag = _tag,
    List<String>? backends,
    String? nativePath,
  }) => IOOverrides.runZoned(
    () =>
        _runHook(fixture, tag: tag, backends: backends, nativePath: nativePath),
    getCurrentDirectory: () => packageRoot,
  );

  final core = _archive('core', _coreLibraries);
  final sidecar = _archive('sidecar', _cudaLibraries);
  File absentRecord() =>
      File(path.join(releaseCacheDir.path, 'assets.json.absent'));

  Map<String, List<int>> release({
    Object? manifest,
    List<int>? sidecarBody,
    bool listSidecar = true,
  }) => {
    _sumsUrl: sha256SumsFor({
      _coreArchive: core,
      if (listSidecar) _sidecarArchive: sidecar,
    }).codeUnits,
    if (manifest != null) _manifestUrl: utf8.encode(jsonEncode(manifest)),
    _coreUrl: core,
    _sidecarUrl: sidecarBody ?? sidecar,
  };

  for (final hasManifest in [true, false]) {
    final cachedRecord = hasManifest ? 'manifest' : 'absence record';
    test('uses a warm $cachedRecord while the manifest lock is held', () async {
      final original = await runHook(
        RuntimeBundleHttpFixture(
          release(manifest: hasManifest ? _manifest() : null),
        ),
        backends: ['cuda'],
      );
      final lock = await acquireModelCacheEntryLock(
        path.join(releaseCacheDir.path, 'assets.json.lock'),
        throwIfCancelled: () => fail('The fixture lock was unexpectedly held.'),
      );
      expect(lock, isNotNull);
      addTearDown(lock!.release);

      final offline = RuntimeBundleHttpFixture.offline();
      final libraries = await build_hook.withNativeCacheLockTimeoutForTesting(
        const Duration(milliseconds: 100),
        () => runHook(offline, backends: ['cuda']),
      );
      expect(libraries, original);
      expect(offline.requests, isEmpty);
    });
  }

  group('a contract 2 release', () {
    test('adds the CUDA sidecar when cuda is selected', () async {
      final fixture = RuntimeBundleHttpFixture(release(manifest: _manifest()));

      final libraries = await runHook(fixture, backends: ['cpu', 'cuda']);

      expect(fixture.requests, [
        _sumsUrl,
        _manifestUrl,
        _coreUrl,
        _sumsUrl,
        _sidecarUrl,
      ]);
      expect(libraries, containsPair('ggml-cuda.dll', 'sidecar-ggml-cuda.dll'));
      expect(
        libraries,
        containsPair('cublasLt64_12.dll', 'sidecar-cublasLt64_12.dll'),
      );
      expect(libraries, containsPair('ggml-cpu.dll', 'core-ggml-cpu.dll'));
      expect(libraries, isNot(contains('ggml-vulkan.dll')));
    });

    test('reuses the cached sidecar and manifest offline', () async {
      await runHook(
        RuntimeBundleHttpFixture(release(manifest: _manifest())),
        backends: ['cpu', 'cuda'],
      );
      final offline = RuntimeBundleHttpFixture.offline();

      final libraries = await runHook(offline, backends: ['cpu', 'cuda']);

      expect(offline.requests, isEmpty);
      expect(libraries, contains('ggml-cuda.dll'));
    });

    for (final damaged in ['ggml-cuda.dll', 'cudart64_12.dll']) {
      test('re-extracts a cached sidecar missing $damaged offline', () async {
        await runHook(
          RuntimeBundleHttpFixture(release(manifest: _manifest())),
          backends: ['cuda'],
        );
        File(
          path.join(releaseCacheDir.path, _sidecarBundle, 'extracted', damaged),
        ).deleteSync();
        final offline = RuntimeBundleHttpFixture.offline();

        final libraries = await runHook(offline, backends: ['cuda']);

        expect(offline.requests, isEmpty);
        expect(libraries, containsPair(damaged, 'sidecar-$damaged'));
      });
    }

    test('redownloads a cached sidecar missing its CUDA runtime', () async {
      await runHook(
        RuntimeBundleHttpFixture(release(manifest: _manifest())),
        backends: ['cuda'],
      );
      final sidecarCache = path.join(releaseCacheDir.path, _sidecarBundle);
      File(
        path.join(sidecarCache, 'extracted', 'cudart64_12.dll'),
      ).deleteSync();
      File(path.join(sidecarCache, _sidecarArchive)).deleteSync();
      final fixture = RuntimeBundleHttpFixture(release(manifest: _manifest()));

      final libraries = await runHook(fixture, backends: ['cuda']);

      expect(fixture.requests, [_sumsUrl, _sidecarUrl]);
      expect(
        libraries,
        containsPair('cudart64_12.dll', 'sidecar-cudart64_12.dll'),
      );
    });

    test('skips the sidecar unless cuda is selected', () async {
      final fixture = RuntimeBundleHttpFixture(release(manifest: _manifest()));

      final libraries = await runHook(fixture);

      expect(fixture.requests, [_sumsUrl, _manifestUrl, _coreUrl]);
      expect(libraries.keys, containsAll(['ggml-cpu.dll', 'ggml-vulkan.dll']));
      expect(libraries.keys.where((name) => name.contains('cu')), isEmpty);
    });

    test(
      'fails instead of falling back when it lists no CUDA sidecar',
      () async {
        final fixture = RuntimeBundleHttpFixture(
          release(manifest: _manifest(sidecars: false), listSidecar: false),
        );

        await expectLater(
          runHook(fixture, backends: ['cuda']),
          throwsA(
            isA<NativeHookContractException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('selects cuda for windows-x64'),
                contains('leehack/llamadart-native@$_tag (hook contract 2)'),
                contains('only as a sidecar archive'),
              ),
            ),
          ),
        );
        expect(fixture.requests, [_sumsUrl, _manifestUrl, _coreUrl]);
      },
    );

    test('rejects a sidecar that differs from SHA256SUMS', () async {
      final fixture = RuntimeBundleHttpFixture(
        release(
          manifest: _manifest(),
          sidecarBody: _archive('tampered', _cudaLibraries),
        ),
      );

      await expectLater(
        runHook(fixture, backends: ['cuda']),
        throwsA(
          isA<NativeArchiveDigestException>().having(
            (error) => error.message,
            'message',
            allOf(contains(_sidecarArchive), contains('was deleted')),
          ),
        ),
      );
    });

    test('rejects a sidecar without the backend module', () async {
      final missingModule = _archive('sidecar', _cudaLibraries.sublist(1));
      final fixture = RuntimeBundleHttpFixture({
        ...release(manifest: _manifest()),
        _sumsUrl: sha256SumsFor({
          _coreArchive: core,
          _sidecarArchive: missingModule,
        }).codeUnits,
        _sidecarUrl: missingModule,
      });

      await expectLater(
        runHook(fixture, backends: ['cuda']),
        throwsA(
          isA<NativeHookContractException>().having(
            (error) => error.message,
            'message',
            contains('holds no ggml-cuda module'),
          ),
        ),
      );
    });

    test('rejects a sidecar without the CUDA runtime', () async {
      final noRuntime = _archive('sidecar', _cudaLibraries.sublist(0, 1));
      final fixture = RuntimeBundleHttpFixture({
        ...release(manifest: _manifest()),
        _sumsUrl: sha256SumsFor({
          _coreArchive: core,
          _sidecarArchive: noRuntime,
        }).codeUnits,
        _sidecarUrl: noRuntime,
      });

      await expectLater(
        runHook(fixture, backends: ['cuda']),
        throwsA(
          isA<NativeHookContractException>().having(
            (error) => error.message,
            'message',
            contains('missing runtime dependencies'),
          ),
        ),
      );
    });

    test('does not download again a cached sidecar that matches SHA256SUMS '
        'but lacks the CUDA runtime', () async {
      final noRuntime = _archive('sidecar', _cudaLibraries.sublist(0, 1));
      Map<String, List<int>> incompleteRelease() => {
        ...release(manifest: _manifest()),
        _sumsUrl: sha256SumsFor({
          _coreArchive: core,
          _sidecarArchive: noRuntime,
        }).codeUnits,
        _sidecarUrl: noRuntime,
      };
      await expectLater(
        runHook(
          RuntimeBundleHttpFixture(incompleteRelease()),
          backends: ['cuda'],
        ),
        throwsA(isA<NativeHookContractException>()),
      );
      final fixture = RuntimeBundleHttpFixture(incompleteRelease());

      await expectLater(
        runHook(fixture, backends: ['cuda']),
        throwsA(
          isA<NativeHookContractException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('missing runtime dependencies'),
              contains('downloading it again would not help'),
              contains('remove cuda for windows-x64 from hooks.user_defines'),
            ),
          ),
        ),
      );
      // Only a fresh SHA256SUMS, which could list a republished archive.
      expect(fixture.requests, [_sumsUrl]);
    });

    test('downloads again a cached sidecar that a republished SHA256SUMS no '
        'longer lists', () async {
      final noRuntime = _archive('sidecar', _cudaLibraries.sublist(0, 1));
      await expectLater(
        runHook(
          RuntimeBundleHttpFixture({
            ...release(manifest: _manifest()),
            _sumsUrl: sha256SumsFor({
              _coreArchive: core,
              _sidecarArchive: noRuntime,
            }).codeUnits,
            _sidecarUrl: noRuntime,
          }),
          backends: ['cuda'],
        ),
        throwsA(isA<NativeHookContractException>()),
      );
      final fixture = RuntimeBundleHttpFixture(release(manifest: _manifest()));

      final libraries = await runHook(fixture, backends: ['cuda']);

      expect(fixture.requests, [_sumsUrl, _sidecarUrl]);
      expect(
        libraries,
        containsPair('cudart64_12.dll', 'sidecar-cudart64_12.dll'),
      );
    });
  });

  test('a cached core archive that matches SHA256SUMS but lacks runtime '
      'libraries is not downloaded again', () async {
    final incompleteCore = _archive('core', [
      ..._coreLibraries,
      'ggml-cuda.dll',
    ]);
    Map<String, List<int>> incompleteRelease() => {
      ...release(manifest: _manifest()),
      _sumsUrl: sha256SumsFor({
        _coreArchive: incompleteCore,
        _sidecarArchive: sidecar,
      }).codeUnits,
      _coreUrl: incompleteCore,
    };
    await expectLater(
      runHook(RuntimeBundleHttpFixture(incompleteRelease())),
      throwsA(
        isA<Exception>().having(
          (error) => '$error',
          'message',
          contains('missing runtime deps'),
        ),
      ),
    );
    final fixture = RuntimeBundleHttpFixture(incompleteRelease());

    await expectLater(
      runHook(fixture),
      throwsA(
        isA<Exception>().having(
          (error) => '$error',
          'message',
          contains('downloading it again would not help'),
        ),
      ),
    );
    expect(fixture.requests, [_sumsUrl]);
  });

  test(
    'a cached core archive that matches the cached SHA256SUMS but lacks '
    'runtime libraries does not ask to pre-seed SHA256SUMS offline',
    () async {
      final incompleteCore = _archive('core', [
        ..._coreLibraries,
        'ggml-cuda.dll',
      ]);
      final incompleteRelease = {
        ...release(manifest: _manifest()),
        _sumsUrl: sha256SumsFor({
          _coreArchive: incompleteCore,
          _sidecarArchive: sidecar,
        }).codeUnits,
        _coreUrl: incompleteCore,
      };
      await expectLater(
        runHook(RuntimeBundleHttpFixture(incompleteRelease)),
        throwsA(isA<Exception>()),
      );
      final offline = RuntimeBundleHttpFixture.offline();

      await expectLater(
        runHook(offline),
        throwsA(
          isA<NativeArchiveDigestException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('lists the cached archive'),
              isNot(contains('put that release')),
            ),
          ),
        ),
      );
    },
  );

  test('a sidecar may rely on CUDA runtime libraries the core ships', () async {
    final coreWithCudart = _archive('core', [
      ..._coreLibraries,
      'cudart64_12.dll',
    ]);
    final sidecarWithoutCudart = _archive('sidecar', [
      'ggml-cuda.dll',
      'cublas64_12.dll',
    ]);
    final fixture = RuntimeBundleHttpFixture({
      ...release(manifest: _manifest()),
      _sumsUrl: sha256SumsFor({
        _coreArchive: coreWithCudart,
        _sidecarArchive: sidecarWithoutCudart,
      }).codeUnits,
      _coreUrl: coreWithCudart,
      _sidecarUrl: sidecarWithoutCudart,
    });

    final libraries = await runHook(fixture, backends: ['cuda']);

    expect(libraries, containsPair('ggml-cuda.dll', 'sidecar-ggml-cuda.dll'));
    expect(libraries, containsPair('cudart64_12.dll', 'core-cudart64_12.dll'));
  });

  group('an unsupported hook contract', () {
    test('fails before the core archive is downloaded', () async {
      final fixture = RuntimeBundleHttpFixture(
        release(manifest: _manifest(contract: 3)),
      );

      await expectLater(
        runHook(fixture),
        throwsA(
          isA<NativeHookContractException>().having(
            (error) => error.message,
            'message',
            contains('requires native hook contract 3'),
          ),
        ),
      );
      expect(fixture.requests, [_sumsUrl, _manifestUrl]);
    });

    test('an unreachable assets.json fails before the core archive is '
        'downloaded', () async {
      final fixture = RuntimeBundleHttpFixture(
        release(manifest: _manifest()),
        unreachable: {_manifestUrl},
      );

      await expectLater(
        runHook(fixture, backends: ['cuda']),
        throwsA(
          isA<NativeHookContractException>().having(
            (error) => error.message,
            'message',
            contains('Could not download $_manifestUrl'),
          ),
        ),
      );
      expect(fixture.requests, [_sumsUrl, _manifestUrl]);
      expect(absentRecord().existsSync(), isFalse);
    });

    test('fails a CUDA build over a cached core bundle', () async {
      await runHook(RuntimeBundleHttpFixture(release(manifest: _manifest())));
      await File(path.join(releaseCacheDir.path, 'assets.json')).delete();
      final fixture = RuntimeBundleHttpFixture(
        release(manifest: _manifest(contract: 3)),
      );

      await expectLater(
        runHook(fixture, backends: ['cuda']),
        throwsA(isA<NativeHookContractException>()),
      );
      expect(fixture.requests, [_manifestUrl]);
    });
  });

  group('a release without assets.json', () {
    test('keeps CUDA from the core bundle', () async {
      final legacyCore = _archive('legacy', [
        ..._coreLibraries,
        ..._cudaLibraries,
      ]);
      final fixture = RuntimeBundleHttpFixture({
        _sumsUrl: sha256SumsFor({_coreArchive: legacyCore}).codeUnits,
        _coreUrl: legacyCore,
      });

      final libraries = await runHook(fixture, backends: ['cuda']);

      expect(fixture.requests, [_sumsUrl, _manifestUrl, _coreUrl]);
      expect(libraries, containsPair('ggml-cuda.dll', 'legacy-ggml-cuda.dll'));
    });

    test('still warns and falls back when CUDA is missing', () async {
      final fixture = RuntimeBundleHttpFixture({
        _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
        _coreUrl: core,
      });

      final libraries = await runHook(fixture, backends: ['cuda']);

      expect(fixture.requests, [_sumsUrl, _manifestUrl, _coreUrl]);
      expect(libraries, isNot(contains('ggml-cuda.dll')));
      expect(libraries, contains('ggml-vulkan.dll'));

      final offline = RuntimeBundleHttpFixture.offline();
      expect(await runHook(offline, backends: ['cuda']), libraries);
      expect(offline.requests, isEmpty);
    });

    test('loses to an assets.json seeded after it was recorded', () async {
      await runHook(
        RuntimeBundleHttpFixture({
          _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
          _coreUrl: core,
        }),
      );
      expect(absentRecord().existsSync(), isTrue);
      File(
        path.join(releaseCacheDir.path, 'assets.json'),
      ).writeAsStringSync(jsonEncode(_manifest()));
      final fixture = RuntimeBundleHttpFixture(release(manifest: _manifest()));

      final libraries = await runHook(fixture, backends: ['cuda']);

      expect(fixture.requests, [_sumsUrl, _sidecarUrl]);
      expect(libraries, containsPair('ggml-cuda.dll', 'sidecar-ggml-cuda.dll'));
    });

    test('is re-checked once a day old and dropped when the release '
        'publishes assets.json', () async {
      await runHook(
        RuntimeBundleHttpFixture({
          _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
          _coreUrl: core,
        }),
      );
      absentRecord().setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 1, minutes: 1)),
      );
      final fixture = RuntimeBundleHttpFixture(release(manifest: _manifest()));

      final libraries = await runHook(fixture, backends: ['cuda']);

      expect(fixture.requests, [_manifestUrl, _sumsUrl, _sidecarUrl]);
      expect(libraries, containsPair('ggml-cuda.dll', 'sidecar-ggml-cuda.dll'));
      expect(absentRecord().existsSync(), isFalse);
    });

    test('ages by the hook clock, not the machine clock', () async {
      final legacyRelease = {
        _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
        _coreUrl: core,
      };
      await runHook(RuntimeBundleHttpFixture(legacyRelease));
      final recorded = DateTime.now().subtract(const Duration(days: 2));
      absentRecord().setLastModifiedSync(recorded);
      final fixture = RuntimeBundleHttpFixture(legacyRelease);

      await build_hook.withClockForTesting(
        () => recorded.add(const Duration(hours: 1)),
        () => runHook(fixture, backends: ['cuda']),
      );

      expect(fixture.requests, isNot(contains(_manifestUrl)));
    });

    test('is renewed when a re-check finds no assets.json again, and kept '
        'and renewed when the re-check fails', () async {
      final legacyRelease = {
        _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
        _coreUrl: core,
      };
      await runHook(RuntimeBundleHttpFixture(legacyRelease));
      final old = DateTime.now().subtract(const Duration(days: 2));
      absentRecord().setLastModifiedSync(old);

      final renewing = RuntimeBundleHttpFixture(legacyRelease);
      await runHook(renewing, backends: ['cuda']);
      expect(renewing.requests, [_manifestUrl]);
      expect(absentRecord().lastModifiedSync().isAfter(old), isTrue);

      absentRecord().setLastModifiedSync(old);
      final offline = RuntimeBundleHttpFixture.offline();
      final libraries = await runHook(offline, backends: ['cuda']);
      expect(offline.requests, [_manifestUrl]);
      expect(libraries, isNot(contains('ggml-cuda.dll')));
      expect(absentRecord().lastModifiedSync().isAfter(old), isTrue);

      final nextOffline = RuntimeBundleHttpFixture.offline();
      await runHook(nextOffline, backends: ['cuda']);
      expect(nextOffline.requests, isEmpty);
    });

    test('is stamped with the hook clock, not the file system clock, when a '
        'future-dated record is re-checked and the release still has no '
        'assets.json', () async {
      final legacyRelease = {
        _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
        _coreUrl: core,
      };
      await runHook(RuntimeBundleHttpFixture(legacyRelease));
      absentRecord().setLastModifiedSync(
        DateTime.now().add(const Duration(days: 30)),
      );
      final hookNow = DateTime.now().subtract(const Duration(hours: 3));

      await build_hook.withClockForTesting(
        () => hookNow,
        () => runHook(
          RuntimeBundleHttpFixture(legacyRelease),
          backends: ['cuda'],
        ),
      );

      expect(
        absentRecord().lastModifiedSync().difference(hookNow).abs(),
        lessThan(const Duration(seconds: 5)),
      );
    });

    test('is re-checked when dated in the future', () async {
      await runHook(
        RuntimeBundleHttpFixture({
          _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
          _coreUrl: core,
        }),
      );
      absentRecord().setLastModifiedSync(
        DateTime.now().add(const Duration(days: 30)),
      );
      final fixture = RuntimeBundleHttpFixture(release(manifest: _manifest()));

      final libraries = await runHook(fixture, backends: ['cuda']);

      expect(fixture.requests, [_manifestUrl, _sumsUrl, _sidecarUrl]);
      expect(libraries, containsPair('ggml-cuda.dll', 'sidecar-ggml-cuda.dll'));
      expect(absentRecord().existsSync(), isFalse);
    });

    test('is kept and renewed with a warning when the re-check returns a '
        'page that is not JSON', () async {
      final legacyRelease = {
        _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
        _coreUrl: core,
      };
      await runHook(RuntimeBundleHttpFixture(legacyRelease));
      final old = DateTime.now().subtract(const Duration(days: 2));
      absentRecord().setLastModifiedSync(old);
      final fixture = RuntimeBundleHttpFixture({
        ...legacyRelease,
        _manifestUrl: utf8.encode('<html>Blocked by the network</html>'),
      });
      final warnings = _captureWarnings();

      final libraries = await runHook(fixture, backends: ['cuda']);

      expect(fixture.requests, [_manifestUrl]);
      expect(libraries, isNot(contains('ggml-cuda.dll')));
      expect(warnings, contains(contains('is not JSON')));
      expect(absentRecord().lastModifiedSync().isAfter(old), isTrue);
    });

    final undecidableBodies = <String, List<int>>{
      'truncated JSON': utf8.encode('{"hook_contract_version": 2, "artif'),
      'an empty body': const <int>[],
      'bytes that are not UTF-8': const <int>[0xff, 0xfe, 0x7b],
      'JSON that is not a manifest': utf8.encode('{"error":"blocked"}'),
      'a truncated JSON array': utf8.encode('[{"hook_contract_version": 2'),
      'a JSON array that is not a manifest': utf8.encode('[]'),
    };
    undecidableBodies.forEach((name, body) {
      test('fails instead of keeping the record when the re-check returns '
          '$name', () async {
        final legacyRelease = {
          _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
          _coreUrl: core,
        };
        await runHook(RuntimeBundleHttpFixture(legacyRelease));
        final old = DateTime.now().subtract(const Duration(days: 2));
        absentRecord().setLastModifiedSync(old);
        final fixture = RuntimeBundleHttpFixture({
          ...legacyRelease,
          _manifestUrl: body,
        });

        await expectLater(
          runHook(fixture, backends: ['cuda']),
          throwsA(
            isA<NativeHookContractException>().having(
              (error) => error.message,
              'message',
              name.contains('not a manifest')
                  ? anything
                  : allOf(contains('Retry the build'), contains('assets.json')),
            ),
          ),
        );
        expect(
          File(path.join(releaseCacheDir.path, 'assets.json')).existsSync(),
          isFalse,
        );
        expect(absentRecord().lastModifiedSync().isAtSameMomentAs(old), isTrue);
      });
    });

    test('does not hide a body that is not JSON without a record', () async {
      final fixture = RuntimeBundleHttpFixture({
        _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
        _coreUrl: core,
        _manifestUrl: utf8.encode('<html>Blocked by the network</html>'),
      });

      await expectLater(
        runHook(fixture, backends: ['cuda']),
        throwsA(isA<NativeHookContractException>()),
      );
      expect(absentRecord().existsSync(), isFalse);
    });

    test('still lets a core download proceed when its re-check '
        'fails', () async {
      final legacyRelease = {
        _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
        _coreUrl: core,
      };
      await runHook(RuntimeBundleHttpFixture(legacyRelease));
      absentRecord().setLastModifiedSync(
        DateTime.now().subtract(const Duration(days: 2)),
      );
      Directory(
        path.join(releaseCacheDir.path, 'windows-x64'),
      ).deleteSync(recursive: true);
      final fixture = RuntimeBundleHttpFixture(
        legacyRelease,
        unreachable: {_manifestUrl},
      );

      final libraries = await runHook(fixture);

      expect(fixture.requests, [_sumsUrl, _manifestUrl, _coreUrl]);
      expect(libraries, containsPair('ggml-cpu.dll', 'core-ggml-cpu.dll'));
      expect(absentRecord().existsSync(), isTrue);
    });
  });

  test('a CUDA build over a cached core falls back when assets.json is '
      'unreachable', () async {
    await runHook(
      RuntimeBundleHttpFixture({
        ...release(manifest: _manifest(contract: 1, sidecars: false)),
        _sumsUrl: sha256SumsFor({_coreArchive: core}).codeUnits,
      }),
    );
    await File(path.join(releaseCacheDir.path, 'assets.json')).delete();
    final offline = RuntimeBundleHttpFixture.offline();
    final warnings = _captureWarnings();

    final libraries = await runHook(offline, backends: ['cpu', 'cuda']);

    expect(offline.requests, [_manifestUrl]);
    expect(libraries, isNot(contains('ggml-cuda.dll')));
    expect(libraries, containsPair('ggml-cpu.dll', 'core-ggml-cpu.dll'));
    expect(
      warnings,
      contains(
        allOf(
          contains('Could not download $_manifestUrl to find the cuda sidecar'),
          contains('building windows-x64 without it'),
        ),
      ),
    );
    expect(absentRecord().existsSync(), isFalse);
  });

  group('a CUDA build whose assets.json is unreachable', () {
    setUp(() async {
      await runHook(
        RuntimeBundleHttpFixture(release(manifest: _manifest())),
        backends: ['cuda'],
      );
      await File(path.join(releaseCacheDir.path, 'assets.json')).delete();
    });

    test('uses the cached sidecar', () async {
      final offline = RuntimeBundleHttpFixture.offline();

      final libraries = await runHook(offline, backends: ['cuda']);

      expect(offline.requests, [_manifestUrl]);
      expect(libraries, containsPair('ggml-cuda.dll', 'sidecar-ggml-cuda.dll'));
    });

    test('extracts a cached sidecar archive the cached SHA256SUMS '
        'lists', () async {
      Directory(
        path.join(releaseCacheDir.path, _sidecarBundle, 'extracted'),
      ).deleteSync(recursive: true);
      final offline = RuntimeBundleHttpFixture.offline();

      final libraries = await runHook(offline, backends: ['cuda']);

      expect(offline.requests, [_manifestUrl]);
      expect(
        libraries,
        containsPair('cudart64_12.dll', 'sidecar-cudart64_12.dll'),
      );
    });

    test('leaves out a cached sidecar it cannot complete offline', () async {
      final sidecarCache = path.join(releaseCacheDir.path, _sidecarBundle);
      File(
        path.join(sidecarCache, 'extracted', 'cudart64_12.dll'),
      ).deleteSync();
      File(path.join(sidecarCache, _sidecarArchive)).deleteSync();
      final offline = RuntimeBundleHttpFixture.offline();
      final warnings = _captureWarnings();

      final libraries = await runHook(offline, backends: ['cuda']);

      expect(libraries, isNot(contains('ggml-cuda.dll')));
      expect(libraries, containsPair('ggml-cpu.dll', 'core-ggml-cpu.dll'));
      expect(warnings, contains(contains('building windows-x64 without it')));
    });
  });

  group('the pinned release', () {
    late Directory coreDir;
    late Directory sidecarDir;
    final sidecarSpec = llamaCppBackendSidecarSpecs.singleWhere(
      (spec) => spec.bundle == 'windows-x64' && spec.backend == 'cuda',
    );
    final sidecarArchive =
        'llamadart-native-${sidecarSpec.archive}-$llamaCppTag.tar.gz';
    final sidecarUrl =
        'https://github.com/leehack/llamadart-native/releases/download/'
        '$llamaCppTag/$sidecarArchive';

    setUp(() async {
      final bundlesDir = _bundlesDir(packageRoot, llamaCppTag);
      coreDir = Directory(path.join(bundlesDir, 'windows-x64'));
      sidecarDir = Directory(path.join(bundlesDir, sidecarSpec.archive));
      // The pinned core archive cannot be faked, so seed its extraction.
      await _seedExtracted(coreDir, 'pinned', _coreLibraries);
    });

    test('downloads the CUDA sidecar only when cuda is selected', () async {
      final fixture = RuntimeBundleHttpFixture({
        sidecarUrl: _archive('tampered', _cudaLibraries),
      });

      final libraries = await runHook(fixture, tag: null);
      expect(fixture.requests, isEmpty);
      expect(libraries, containsPair('ggml-cpu.dll', 'pinned-ggml-cpu.dll'));

      await expectLater(
        runHook(fixture, tag: null, backends: ['cuda']),
        throwsA(
          isA<NativeArchiveDigestException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains(sidecarArchive),
              contains(sidecarSpec.sha256),
              contains('was deleted and not used'),
            ),
          ),
        ),
      );
      expect(fixture.requests, [sidecarUrl]);
    });

    test('reuses an extracted CUDA sidecar offline', () async {
      await _seedExtracted(sidecarDir, 'pinned', _cudaLibraries);
      final fixture = RuntimeBundleHttpFixture.offline();

      final libraries = await runHook(
        fixture,
        tag: null,
        backends: ['cpu', 'cuda'],
      );

      expect(fixture.requests, isEmpty);
      expect(libraries, containsPair('ggml-cuda.dll', 'pinned-ggml-cuda.dll'));
      expect(libraries, contains('cudart64_12.dll'));
    });

    test('redownloads an extracted CUDA sidecar missing its runtime', () async {
      await _seedExtracted(sidecarDir, 'pinned', _cudaLibraries.sublist(0, 2));
      final fixture = RuntimeBundleHttpFixture({
        sidecarUrl: _archive('tampered', _cudaLibraries),
      });

      await expectLater(
        runHook(fixture, tag: null, backends: ['cuda']),
        throwsA(isA<NativeArchiveDigestException>()),
      );
      expect(fixture.requests, [sidecarUrl]);
    });

    test('does not fetch the OpenVINO sidecar on default linux-x64', () async {
      const linuxCoreLibs = [
        'libllamadart.so',
        'libllama.so',
        'libllama-common.so',
        'libmtmd.so',
        'libggml.so',
        'libggml-base.so',
        'libggml-cpu.so',
        'libggml-vulkan.so',
      ];
      final linuxDir = Directory(
        path.join(_bundlesDir(packageRoot, llamaCppTag), 'linux-x64'),
      );
      await _seedExtracted(linuxDir, 'pinned-linux', linuxCoreLibs);
      final fixture = RuntimeBundleHttpFixture.offline();

      final libraries = await _runHookInRoot(
        packageRoot,
        fixture,
        targetOS: OS.linux,
        targetArchitecture: Architecture.x64,
        tag: null,
      );

      expect(fixture.requests, isEmpty);
      expect(
        libraries,
        containsPair('libggml-cpu.so', 'pinned-linux-libggml-cpu.so'),
      );
      expect(
        libraries,
        containsPair('libggml-vulkan.so', 'pinned-linux-libggml-vulkan.so'),
      );
      expect(libraries, isNot(contains('libggml-openvino.so')));
      expect(libraries, isNot(contains('libllamadart-openvino.so')));
    });
  });

  group('Linux x64 OpenVINO', () {
    const coreArchive = 'llamadart-native-linux-x64-$_tag.tar.gz';
    const sidecarArchive = 'llamadart-native-linux-x64-openvino-$_tag.tar.gz';
    const config = {
      'linux-x64': ['cpu', 'openvino'],
    };
    final coreFiles = {
      for (final name in _coreLibraries)
        'lib${name.replaceFirst('.dll', '.so')}': utf8.encode(name),
      'llamadart-native-build-identity.txt': utf8.encode(
        'core;backends=cpu,vulkan;options=core',
      ),
    };

    RuntimeBundleHttpFixture release({
      List<int>? sidecar,
      Map<String, List<int>>? core,
      bool listSidecar = true,
      String arch = 'x64',
    }) {
      final coreName = arch == 'x64'
          ? coreArchive
          : 'llamadart-native-linux-$arch-$_tag.tar.gz';
      final archive = _archiveFromMap(core ?? coreFiles);
      final sidecarBytes = sidecar ?? openVinoArchive();
      final assets = {
        coreName: archive,
        if (listSidecar) sidecarArchive: sidecarBytes,
      };
      return RuntimeBundleHttpFixture({
        _sumsUrl: utf8.encode(sha256SumsFor(assets)),
        _manifestUrl: utf8.encode(
          jsonEncode({
            'tag': _tag,
            'native_release_tag': _tag,
            'hook_contract_version': 2,
            'artifacts': [
              {
                'module': 'core',
                'platform': 'linux',
                'arch': arch,
                'backend': 'core',
                'file': coreName,
              },
              if (listSidecar)
                {
                  'module': 'backend-openvino',
                  'platform': 'linux',
                  'arch': 'x64',
                  'backend': 'openvino',
                  'file': sidecarArchive,
                },
            ],
          }),
        ),
        for (final entry in assets.entries) _url(entry.key): entry.value,
      });
    }

    Future<Map<String, String>> build(
      RuntimeBundleHttpFixture fixture, {
      Object? requested = config,
      OS os = OS.linux,
      Architecture arch = Architecture.x64,
      String? nativePath,
    }) => _runHookInRoot(
      packageRoot,
      fixture,
      targetOS: os,
      targetArchitecture: arch,
      rawBackendConfig: requested,
      nativePath: nativePath,
    );

    Matcher contractError(String message) => isA<NativeHookContractException>()
        .having((error) => error.message, 'message', contains(message));

    test('installs the published archive layout under exact names', () async {
      final warnings = _captureWarnings();
      final fixture = release();
      final emitted = await build(fixture);

      expect(fixture.requests, [
        _sumsUrl,
        _manifestUrl,
        _url(coreArchive),
        _sumsUrl,
        _url(sidecarArchive),
      ]);
      for (final name in openVinoFiles) {
        expect(emitted, containsPair(name, 'sidecar-$name'));
        expect(emitted, isNot(contains('$name.0')));
      }
      expect(emitted, isNot(contains('libggml-vulkan.so')));
      expect(warnings, isNot(contains(contains('unavailable'))));
      final noticeDir = path.join(
        packageRoot.path,
        '.dart_tool',
        'llamadart',
        'licenses',
        'openvino',
      );
      for (final name in openVinoNotices) {
        expect(
          File(
            path.join(noticeDir, name.substring('licenses/'.length)),
          ).readAsStringSync(),
          name,
        );
      }
    });

    test('does not fetch OpenVINO for the default backend selection', () async {
      final fixture = release();
      final emitted = await build(fixture, requested: null);
      expect(fixture.requests, [_sumsUrl, _manifestUrl, _url(coreArchive)]);
      expect(emitted, contains('libggml-vulkan.so'));
      expect(emitted, isNot(contains('libllamadart-openvino.so')));
    });

    test('reuses identical OpenVINO redistribution notices', () async {
      await build(release());
      final name = openVinoNotices.first;
      final noticeDir = Directory(
        path.join(
          packageRoot.path,
          '.dart_tool',
          'llamadart',
          'licenses',
          'openvino',
        ),
      );
      final notice = File(
        path.join(noticeDir.path, name.substring('licenses/'.length)),
      );
      final earlier = DateTime.utc(2000);
      notice.setLastModifiedSync(earlier);

      final offline = RuntimeBundleHttpFixture.offline();
      await build(offline);
      expect(notice.lastModifiedSync().toUtc(), earlier);

      final stale = File(path.join(noticeDir.path, 'stale.txt'));
      stale.writeAsStringSync('obsolete bytes');
      notice.writeAsStringSync('wrong bytes');
      await build(offline);
      expect(notice.readAsStringSync(), name);
      expect(stale.existsSync(), isFalse);
      expect(offline.requests, isEmpty);
    });

    test('adds the sidecar beside explicitly selected Vulkan', () async {
      final emitted = await build(
        release(),
        requested: const {
          'linux-x64': {
            'backends': ['cpu', 'vulkan', 'openvino'],
          },
        },
      );
      expect(
        emitted.keys,
        containsAll(['libggml-vulkan.so', ...openVinoFiles]),
      );
    });

    test('fails closed when contract 2 lists no OpenVINO sidecar', () async {
      final fixture = release(listSidecar: false);
      await expectLater(
        build(fixture),
        throwsA(contractError('only as a sidecar archive')),
      );
      expect(fixture.requests, [_sumsUrl, _manifestUrl, _url(coreArchive)]);
    });

    for (final (os, arch, bundle, message) in [
      (OS.windows, Architecture.x64, 'windows-x64', 'issues/2554'),
      (OS.linux, Architecture.arm64, 'linux-arm64', 'Remove openvino'),
      (OS.android, Architecture.arm64, 'android-arm64', 'Remove openvino'),
      (OS.macOS, Architecture.arm64, 'macos-arm64', 'Remove openvino'),
    ]) {
      test('rejects exact $bundle requests before downloading', () async {
        final fixture = RuntimeBundleHttpFixture.offline();
        await expectLater(
          build(
            fixture,
            os: os,
            arch: arch,
            requested: {
              bundle: ['cpu', 'openvino'],
            },
          ),
          throwsA(contractError(message)),
        );
        expect(fixture.requests, isEmpty);
      });
    }

    test('warns and drops an OS-scoped request on Linux arm64', () async {
      final warnings = _captureWarnings();
      final fixture = release(arch: 'arm64', listSidecar: false);
      final emitted = await build(
        fixture,
        arch: Architecture.arm64,
        requested: const {
          'linux': ['cpu', 'openvino'],
        },
      );
      expect(emitted, contains('libggml-cpu.so'));
      expect(emitted, isNot(contains('libggml-vulkan.so')));
      expect(warnings, contains(contains('linux-x64')));
      expect(fixture.requests, [
        _sumsUrl,
        _manifestUrl,
        _url('llamadart-native-linux-arm64-$_tag.tar.gz'),
      ]);
    });

    for (final (label, filename, type, message) in [
      ('symlink', 'plugins.xml', TarFile.symbolicLink, 'regular file'),
      ('hardlink', 'plugins.xml', TarFile.hardLink, 'regular file'),
      ('special file', 'plugins.xml', TarFile.fifo, 'regular file'),
      (
        'unlisted file',
        'licenses/openvino/extra.txt',
        TarFile.normalFile,
        'unlisted',
      ),
      ('traversal', 'licenses/../plugins.xml', TarFile.normalFile, 'unsafe'),
      ('absolute path', '/plugins.xml', TarFile.normalFile, 'unsafe'),
      ('duplicate', 'libtbb.so.12', TarFile.normalFile, 'duplicate'),
      (
        'runtime search directory',
        'glibc-hwcaps/',
        TarFile.directory,
        'unlisted',
      ),
    ]) {
      test('rejects an archive with a $label', () async {
        final sidecar = openVinoArchive(
          omit: type != TarFile.normalFile && type != TarFile.directory
              ? filename
              : null,
          extra: TarFile()
            ..filename = filename
            ..typeFlag = type
            ..nameOfLinkedFile =
                type == TarFile.symbolicLink || type == TarFile.hardLink
                ? 'libtbb.so.12'
                : null,
        );
        await expectLater(
          build(release(sidecar: sidecar)),
          throwsA(contractError(message)),
        );
      });
    }

    test('rejects a missing runtime file', () async {
      await expectLater(
        build(release(sidecar: openVinoArchive(omit: 'plugins.xml'))),
        throwsA(contractError('plugins.xml')),
      );
    });

    for (final replacement in ['Sidecar-plugins.xml', 'short']) {
      test('rejects changed plugins.xml: $replacement', () async {
        await expectLater(
          build(release(sidecar: openVinoArchive(replacement: replacement))),
          throwsA(contractError('plugins.xml')),
        );
      });
    }

    test(
      'refreshes an earlier extraction and rehashes cached payloads',
      () async {
        final fixture = release();
        await build(fixture);
        final cache = Directory(
          path.join(releaseCacheDir.path, 'linux-x64-openvino'),
        );
        final validated = cache.listSync().whereType<Directory>().single;
        final stale = Directory(path.join(cache.path, 'extracted'));
        await validated.rename(stale.path);
        final marker = File('${validated.path}.json');
        await marker.rename('${stale.path}.json');
        final staleXml = File(path.join(stale.path, 'plugins.xml'));
        staleXml.writeAsStringSync('Sidecar-plugins.xml');
        final offline = RuntimeBundleHttpFixture.offline();
        expect(
          await build(offline),
          containsPair('plugins.xml', 'sidecar-plugins.xml'),
        );
        expect(staleXml.readAsStringSync(), 'Sidecar-plugins.xml');

        File(
          path.join(validated.path, 'plugins.xml'),
        ).writeAsStringSync('Sidecar-plugins.xml');
        expect(
          await build(offline),
          containsPair('plugins.xml', 'sidecar-plugins.xml'),
        );
        expect(offline.requests, isEmpty);
      },
    );

    test('rejects different bytes for a colliding filename', () async {
      final fixture = release(
        core: {
          ...coreFiles,
          'libtbb.so.12': [0],
        },
      );
      await expectLater(build(fixture), throwsA(contractError('libtbb.so.12')));
    });

    test(
      'detects a core collision even when the core does not select OpenCL',
      () async {
        final fixture = release(
          core: {
            ...coreFiles,
            'libOpenCL.so.1': [0],
          },
        );
        await expectLater(
          build(fixture),
          throwsA(contractError('libOpenCL.so.1')),
        );
      },
    );

    test('detects a core collision with plugins.xml', () async {
      final fixture = release(
        core: {
          ...coreFiles,
          'plugins.xml': [0],
        },
      );
      await expectLater(build(fixture), throwsA(contractError('plugins.xml')));
    });

    test('reports one asset for an identical colliding filename', () async {
      final fixture = release(
        core: {
          ...coreFiles,
          'libtbb.so.12': utf8.encode('sidecar-libtbb.so.12'),
        },
      );
      expect(
        await build(fixture),
        containsPair('libtbb.so.12', 'sidecar-libtbb.so.12'),
      );
    });

    test(
      'verifies the original payload types in a combined local archive',
      () async {
        final archive = File(path.join(packageRoot.path, 'combined.tar.gz'));
        final offline = RuntimeBundleHttpFixture.offline();
        archive.writeAsBytesSync(openVinoArchive(coreFiles: coreFiles));
        expect(
          await build(offline, nativePath: archive.path),
          containsPair('plugins.xml', 'sidecar-plugins.xml'),
        );
        archive.writeAsBytesSync(
          openVinoArchive(
            coreFiles: coreFiles,
            omit: 'plugins.xml',
            extra: TarFile()
              ..filename = 'plugins.xml'
              ..typeFlag = TarFile.symbolicLink
              ..nameOfLinkedFile = 'libtbb.so.12',
          ),
        );
        await expectLater(
          build(offline, nativePath: archive.path),
          throwsA(contractError('regular file')),
        );
        expect(offline.requests, isEmpty);
      },
    );

    test('verifies a local directory and refuses missing manifest', () async {
      final local = packageRoot.createTempSync('openvino-local-');
      for (final entry in {...coreFiles, ...openVinoArchiveFiles()}.entries) {
        File(path.join(local.path, entry.key))
          ..createSync(recursive: true)
          ..writeAsBytesSync(entry.value);
      }
      final offline = RuntimeBundleHttpFixture.offline();
      expect(
        await build(offline, nativePath: local.path),
        containsPair('plugins.xml', 'sidecar-plugins.xml'),
      );
      expect(
        await build(offline, requested: null, nativePath: local.path),
        isNot(contains('libllamadart-openvino.so')),
      );
      File(path.join(local.path, 'llamadart-sidecar.json')).deleteSync();
      await expectLater(
        build(offline, nativePath: local.path),
        throwsA(contractError('llamadart-sidecar.json')),
      );
      expect(offline.requests, isEmpty);
    });
  });

  test('a local native path bundle needs no manifest or sidecar', () async {
    Future<Map<String, String>> build(List<String> libraries) async {
      final local = Directory.systemTemp.createTempSync('sidecar-local-');
      addTearDown(() => local.delete(recursive: true));
      for (final library in libraries) {
        File(
          path.join(local.path, library),
        ).writeAsStringSync('local-$library');
      }
      final fixture = RuntimeBundleHttpFixture.offline();
      final emitted = await runHook(
        fixture,
        backends: ['cuda'],
        nativePath: local.path,
      );
      expect(fixture.requests, isEmpty);
      return emitted;
    }

    expect(
      await build([..._coreLibraries, ..._cudaLibraries]),
      containsPair('ggml-cuda.dll', 'local-ggml-cuda.dll'),
    );
    expect(await build(_coreLibraries), isNot(contains('ggml-cuda.dll')));
  });

  group('android-arm64 hexagon backend sidecar and contract gate', () {
    const androidCoreArchive = 'llamadart-native-android-arm64-$_tag.tar.gz';
    const androidX64Archive = 'llamadart-native-android-x64-$_tag.tar.gz';
    const hexagonSidecarArchive =
        'llamadart-native-android-arm64-hexagon-$_tag.tar.gz';
    const androidCoreLibs = [
      'libllamadart.so',
      'libllama.so',
      'libllama-common.so',
      'libmtmd.so',
      'libggml.so',
      'libggml-base.so',
      'libggml-cpu-android_armv8.0_1.so',
      'libggml-vulkan.so',
    ];

    test('fails closed with NativeHookContractException when release lists no '
        'android-arm64 hexagon sidecar', () async {
      final androidCore = _archive('android-core', androidCoreLibs);
      final fixture = RuntimeBundleHttpFixture({
        _sumsUrl: sha256SumsFor({androidCoreArchive: androidCore}).codeUnits,
        _manifestUrl: utf8.encode(
          jsonEncode({
            'tag': _tag,
            'native_release_tag': _tag,
            'hook_contract_version': 2,
            'artifacts': [
              {
                'module': 'core',
                'platform': 'android',
                'arch': 'arm64',
                'backend': 'core',
                'file': androidCoreArchive,
              },
            ],
          }),
        ),
        _url(androidCoreArchive): androidCore,
      });

      await expectLater(
        _runHookInRoot(
          packageRoot,
          fixture,
          targetOS: OS.android,
          targetArchitecture: Architecture.arm64,
          rawBackendConfig: const {
            'platforms': {
              'android-arm64': ['cpu', 'hexagon'],
            },
          },
        ),
        throwsA(
          isA<NativeHookContractException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('selects hexagon for android-arm64'),
              contains('hook contract 2'),
              contains('only as a sidecar archive'),
              contains('v1.2.0 or later'),
            ),
          ),
        ),
      );
    });

    const pinnedCoreArchive =
        'llamadart-native-android-arm64-$llamaCppTag.tar.gz';
    const pinnedSidecarArchive =
        'llamadart-native-android-arm64-hexagon-$llamaCppTag.tar.gz';
    const pinnedReleaseUrl =
        'https://github.com/leehack/llamadart-native/releases/download/$llamaCppTag';
    const pinnedSidecarUrl = '$pinnedReleaseUrl/$pinnedSidecarArchive';
    const hexagonBackends = {
      'platforms': {
        'android-arm64': ['cpu', 'vulkan', 'hexagon'],
      },
    };

    Future<void> seedPinnedAndroidCore() => _seedExtracted(
      Directory(
        path.join(_bundlesDir(packageRoot, llamaCppTag), 'android-arm64'),
      ),
      'pinned-android-core',
      androidCoreLibs,
      androidElf: true,
    );

    test(
      'default android-arm64 never requests the pinned Hexagon sidecar',
      () async {
        await seedPinnedAndroidCore();
        final fixture = RuntimeBundleHttpFixture.offline();
        final libraries = await _runHookInRoot(
          packageRoot,
          fixture,
          tag: null,
          targetOS: OS.android,
          targetArchitecture: Architecture.arm64,
          readLibrary: (_) => '',
        );

        expect(fixture.requests, isEmpty);
        expect(libraries, contains('libggml-vulkan.so'));
        expect(libraries, isNot(contains('libggml-hexagon.so')));
      },
    );

    test(
      'explicit android-arm64 Hexagon rejects an archive with a wrong pinned digest',
      () async {
        await seedPinnedAndroidCore();
        final fixture = RuntimeBundleHttpFixture({
          pinnedSidecarUrl: _archive('wrong-digest', ['libggml-hexagon.so']),
        });

        await expectLater(
          _runHookInRoot(
            packageRoot,
            fixture,
            tag: null,
            targetOS: OS.android,
            targetArchitecture: Architecture.arm64,
            rawBackendConfig: hexagonBackends,
          ),
          throwsA(
            isA<NativeArchiveDigestException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains(pinnedSidecarArchive),
                contains(
                  'the pinned leehack/llamadart-native@$llamaCppTag digest',
                ),
              ),
            ),
          ),
        );
        expect(fixture.requests, [pinnedSidecarUrl]);
      },
    );

    final releaseFixturePath =
        Platform.environment['LLAMADART_HEXAGON_RELEASE_FIXTURE'];
    test(
      'bundles the published Hexagon sidecar, binds its core and reuses it offline',
      () async {
        final fixture = RuntimeBundleHttpFixture({
          for (final archive in [pinnedCoreArchive, pinnedSidecarArchive])
            '$pinnedReleaseUrl/$archive': File(
              path.join(releaseFixturePath!, archive),
            ).readAsBytesSync(),
        });

        Future<Map<String, String>> build(
          RuntimeBundleHttpFixture source, {
          Object? backends,
        }) => _runHookInRoot(
          packageRoot,
          source,
          tag: null,
          targetOS: OS.android,
          targetArchitecture: Architecture.arm64,
          rawBackendConfig: backends,
          readLibrary: (file) =>
              sha256.convert(file.readAsBytesSync()).toString(),
        );

        final defaults = await build(fixture);
        expect(fixture.requests, ['$pinnedReleaseUrl/$pinnedCoreArchive']);
        expect(defaults, contains('libggml-vulkan.so'));
        expect(defaults, isNot(contains('libggml-hexagon.so')));

        final withHexagon = await build(fixture, backends: hexagonBackends);
        expect(fixture.requests, [
          '$pinnedReleaseUrl/$pinnedCoreArchive',
          pinnedSidecarUrl,
        ]);
        expect(
          withHexagon.keys,
          unorderedEquals([...defaults.keys, 'libggml-hexagon.so']),
        );
        expect(withHexagon['libllamadart.so'], defaults['libllamadart.so']);

        final offline = RuntimeBundleHttpFixture.offline();
        expect(await build(offline, backends: hexagonBackends), withHexagon);
        expect(offline.requests, isEmpty);

        final primary = File(
          path.join(
            _bundlesDir(packageRoot, llamaCppTag),
            'android-arm64',
            'extracted',
            'libllamadart.so',
          ),
        );
        // Keep the cache layout and file size valid so the manifest detects the mismatch.
        final mismatchedCore = primary.readAsBytesSync();
        mismatchedCore[0] ^= 0xff;
        primary.writeAsBytesSync(mismatchedCore);
        await expectLater(
          build(offline, backends: hexagonBackends),
          throwsA(
            isA<NativeHookContractException>().having(
              (error) => error.message,
              'message',
              allOf(contains('libllamadart.so'), contains('SHA-256')),
            ),
          ),
        );
        expect(offline.requests, isEmpty);
      },
      tags: ['local-only'],
      skip: releaseFixturePath == null
          ? 'Set LLAMADART_HEXAGON_RELEASE_FIXTURE to a directory containing the two published Android arm64 archives.'
          : false,
    );

    test(
      'rejects hexagon on non-android-arm64 exact bundle keys, while '
      'OS-scoped android drops hexagon with a warning on android-x64',
      () async {
        final x64Core = _archive('x64-core', [
          'libllamadart.so',
          'libllama.so',
          'libllama-common.so',
          'libmtmd.so',
          'libggml.so',
          'libggml-base.so',
          'libggml-cpu.so',
          'libggml-vulkan.so',
        ]);
        final fixture = RuntimeBundleHttpFixture({
          _sumsUrl: sha256SumsFor({androidX64Archive: x64Core}).codeUnits,
          _manifestUrl: utf8.encode(
            jsonEncode({
              'tag': _tag,
              'native_release_tag': _tag,
              'hook_contract_version': 2,
              'artifacts': const [],
            }),
          ),
          _url(androidX64Archive): x64Core,
        });

        await expectLater(
          _runHookInRoot(
            packageRoot,
            fixture,
            targetOS: OS.android,
            targetArchitecture: Architecture.x64,
            rawBackendConfig: const {
              'platforms': {
                'android-x64': ['cpu', 'hexagon'],
              },
            },
          ),
          throwsA(isA<NativeHookContractException>()),
        );

        final warnings = _captureWarnings();
        final x64Libs = await _runHookInRoot(
          packageRoot,
          fixture,
          targetOS: OS.android,
          targetArchitecture: Architecture.x64,
          rawBackendConfig: const {
            'platforms': {
              'android': ['cpu', 'hexagon'],
            },
          },
        );
        expect(x64Libs.keys, contains('libggml-cpu.so'));
        expect(fixture.requests, [
          _sumsUrl,
          _manifestUrl,
          _url(androidX64Archive),
        ]);
        expect(warnings.join('\n'), contains('hexagon'));
      },
    );

    test('consumes a contract-2 backend-hexagon sidecar without emitting DSP '
        'skeletons as CodeAssets', () async {
      final llamadartBytes = utf8.encode('android-core-libllamadart.so');
      final hexagonBytes = utf8.encode('sidecar-libggml-hexagon');
      final noticesBytes = utf8.encode('Qualcomm Hexagon Notices');
      final skeletonBytes = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 79]);
      final coreFiles = <String, List<int>>{
        for (final lib in androidCoreLibs)
          lib: utf8.encode('android-core-$lib'),
      };
      final coreArchiveBytes = _archiveFromMap(coreFiles);
      final manifestJson = utf8.encode(
        jsonEncode({
          'owner_build_identity': ['llamadart-native-build/1;llama.cpp=abc'],
          'toolchain_image': 'ghcr.io/snapdragon-toolchain/arm64-android',
          'android_ndk': '28.2.13676358',
          'hexagon_sdk': '6.7.0.0',
          'files': {
            'HEXAGON-NOTICES.txt': sha256.convert(noticesBytes).toString(),
            'assets/hexagon/libggml-htp-v79.so': sha256
                .convert(skeletonBytes)
                .toString(),
            'libggml-hexagon.so': sha256.convert(hexagonBytes).toString(),
            'libllamadart.so': sha256.convert(llamadartBytes).toString(),
          },
        }),
      );
      final sidecarArchiveBytes = _archiveFromMap({
        'libggml-hexagon.so': hexagonBytes,
        'assets/hexagon/libggml-htp-v79.so': skeletonBytes,
        'HEXAGON-NOTICES.txt': noticesBytes,
        'hexagon-assets.json': manifestJson,
      });

      final fixture = RuntimeBundleHttpFixture({
        _sumsUrl: sha256SumsFor({
          androidCoreArchive: coreArchiveBytes,
          hexagonSidecarArchive: sidecarArchiveBytes,
        }).codeUnits,
        _manifestUrl: utf8.encode(
          jsonEncode({
            'tag': _tag,
            'native_release_tag': _tag,
            'hook_contract_version': 2,
            'artifacts': [
              {
                'module': 'core',
                'platform': 'android',
                'arch': 'arm64',
                'backend': 'core',
                'file': androidCoreArchive,
              },
              {
                'module': 'backend-hexagon',
                'platform': 'android',
                'arch': 'arm64',
                'backend': 'hexagon',
                'file': hexagonSidecarArchive,
              },
            ],
          }),
        ),
        _url(androidCoreArchive): coreArchiveBytes,
        _url(hexagonSidecarArchive): sidecarArchiveBytes,
      });

      final emitted = await _runHookInRoot(
        packageRoot,
        fixture,
        targetOS: OS.android,
        targetArchitecture: Architecture.arm64,
        rawBackendConfig: const {
          'platforms': {
            'android-arm64': ['cpu', 'hexagon'],
          },
        },
      );

      expect(emitted.keys, contains('libggml-hexagon.so'));
      expect(emitted.keys, isNot(contains('libggml-htp-v79.so')));
      expect(emitted.keys, isNot(contains('libggml-vulkan.so')));
    });
  });
}

/// Messages the hook logs at warning level from now until the test ends.
List<String> _captureWarnings() {
  final warnings = <String>[];
  final subscription = Logger.root.onRecord
      .where((record) => record.level == Level.WARNING)
      .listen((record) => warnings.add(record.message));
  addTearDown(subscription.cancel);
  return warnings;
}

Map<String, Object?> _manifest({int contract = 2, bool sidecars = true}) => {
  'tag': _tag,
  'native_release_tag': _tag,
  'hook_contract_version': contract,
  'artifacts': [
    {
      'module': 'core',
      'platform': 'windows',
      'arch': 'x64',
      'backend': 'core',
      'file': _coreArchive,
    },
    if (sidecars)
      {
        'module': 'backend-cuda12',
        'platform': 'windows',
        'arch': 'x64',
        'backend': 'cuda',
        'file': _sidecarArchive,
      },
  ],
};

/// Runs the hook for Windows x64 against release [tag], or the pinned release
/// when it is `null`, with every download
/// served by [fixture], and returns the emitted libraries' contents by file
/// name.
Future<Map<String, String>> _runHook(
  RuntimeBundleHttpFixture fixture, {
  String? tag = _tag,
  List<String>? backends,
  String? nativePath,
}) async {
  final libraries = <String, String>{};
  await build_hook.withRuntimeBundleHttpClientForTesting(
    fixture.createClient,
    () => testCodeBuildHook(
      mainMethod: build_hook.main,
      targetOS: OS.windows,
      targetArchitecture: Architecture.x64,
      userDefines: PackageUserDefines(
        workspacePubspec: PackageUserDefinesSource(
          defines: {
            'llamadart_native_runtimes': ['llama_cpp'],
            'llamadart_native_tag': ?tag,
            if (backends != null)
              'llamadart_native_backends': {
                'platforms': {'windows-x64': backends},
              },
            'llamadart_native_path': ?nativePath,
          },
          basePath: Directory.current.uri,
        ),
      ),
      check: (_, output) {
        for (final asset
            in output.assets.encodedAssets
                .where((asset) => asset.isCodeAsset)
                .map((asset) => asset.asCodeAsset)) {
          final file = File.fromUri(asset.file!);
          libraries[path.basename(file.path)] = file.readAsStringSync();
        }
      },
    ),
  );
  return libraries;
}

String _bundlesDir(Directory packageRoot, String tag) => path.join(
  packageRoot.path,
  '.dart_tool',
  'llamadart',
  'native_bundles_v2',
  tag,
);

/// Seeds the `extracted/` cache of [bundleDir] with libraries holding
/// `<label>-<library>`, beside the archive and marker the hook would leave.
Future<void> _seedExtracted(
  Directory bundleDir,
  String label,
  List<String> libraries, {
  bool androidElf = false,
}) async {
  final extracted = Directory(path.join(bundleDir.path, 'extracted'))
    ..createSync(recursive: true);
  for (final library in libraries) {
    File(path.join(extracted.path, library)).writeAsBytesSync(
      androidElf ? androidProbeElfFixture() : utf8.encode('$label-$library'),
    );
  }
  await markExtractedBundle(extracted);
}

Future<Map<String, String>> _runHookInRoot(
  Directory packageRoot,
  RuntimeBundleHttpFixture fixture, {
  required OS targetOS,
  required Architecture targetArchitecture,
  String? tag = _tag,
  Object? rawBackendConfig,
  String? nativePath,
  String Function(File)? readLibrary,
}) => IOOverrides.runZoned(() async {
  final libraries = <String, String>{};
  await build_hook.withRuntimeBundleHttpClientForTesting(
    fixture.createClient,
    () => testCodeBuildHook(
      mainMethod: build_hook.main,
      targetOS: targetOS,
      targetArchitecture: targetArchitecture,
      userDefines: PackageUserDefines(
        workspacePubspec: PackageUserDefinesSource(
          defines: {
            'llamadart_native_runtimes': ['llama_cpp'],
            'llamadart_native_tag': ?tag,
            'llamadart_native_backends': ?rawBackendConfig,
            'llamadart_native_path': ?nativePath,
          },
          basePath: packageRoot.uri.resolve('pubspec.yaml'),
        ),
      ),
      check: (_, output) {
        Directory? openVinoReportDir;
        for (final asset
            in output.assets.encodedAssets
                .where((asset) => asset.isCodeAsset)
                .map((asset) => asset.asCodeAsset)) {
          final file = File.fromUri(asset.file!);
          final name = path.basename(file.path);
          expect(libraries, isNot(contains(name)));
          libraries[name] = readLibrary?.call(file) ?? file.readAsStringSync();
          if (name == 'plugins.xml') openVinoReportDir = file.parent;
        }
        if (openVinoReportDir != null) {
          final reportFiles = openVinoReportDir.listSync(followLinks: false);
          expect(reportFiles, everyElement(isA<File>()));
          expect(
            reportFiles.map((file) => path.basename(file.path)),
            unorderedEquals(libraries.keys),
          );
        }
      },
    ),
  );
  return libraries;
}, getCurrentDirectory: () => packageRoot);

/// A `.tar.gz` bundle whose libraries hold `<label>-<library>`.
List<int> _archive(String label, List<String> libraries) => _archiveFromMap({
  for (final library in libraries) library: '$label-$library'.codeUnits,
});

List<int> _archiveFromMap(Map<String, List<int>> files) {
  final archive = Archive();
  for (final MapEntry(:key, :value) in files.entries) {
    archive.addFile(ArchiveFile(key, value.length, value));
  }
  return GZipEncoder().encode(TarEncoder().encode(archive));
}
