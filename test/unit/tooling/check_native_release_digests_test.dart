@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../tool/testing/check_native_release_digests.dart';
import '../../../tool/testing/check_native_release_digests.dart'
    as check_native_release_digests;
import '../../support/android_probe_elf_fixture.dart';
import '../../support/openvino_sidecar_fixture.dart';

String sums(
  Map<String, String> digests, {
  String tag = llamaCppTag,
  String prefix = 'llamadart-native',
}) => [
  for (final MapEntry(key: bundle, value: digest) in digests.entries)
    '$digest  $prefix-$bundle-$tag.tar.gz',
  '${'0' * 64}  $prefix-headers-$tag.tar.gz',
  '',
].join('\n');

String release(
  Map<String, String?> digests, {
  String tag = liteRtLmReleaseTag,
  String prefix = 'litert-lm-native-runtime',
}) => jsonEncode({
  'tag_name': tag,
  'assets': [
    for (final MapEntry(key: bundle, value: digest) in digests.entries)
      {
        'name': '$prefix-$bundle-$tag.tar.gz',
        'digest': digest == null ? null : 'sha256:$digest',
      },
    {'name': 'SHA256SUMS', 'digest': 'sha256:${'0' * 64}'},
  ],
});

final Map<String, String> llamaCppPins = {
  ...llamaCppBundleSha256,
  for (final spec in llamaCppBackendSidecarSpecs) spec.archive: spec.sha256,
};
final Map<String, String> liteRtLmPins = {
  for (final spec in liteRtLmBundleSpecs) spec.bundle: spec.sha256,
};

final Map<String, String> stableDiffusionPins = {
  for (final spec in stableDiffusionBundleSpecs) spec.bundle: spec.sha256,
};

final openVinoLibrary = openVinoFiles.singleWhere(
  (name) => name.startsWith('libopenvino.so.'),
);

String stableDiffusionSums(Map<String, String> digests) => sums(
  digests,
  tag: stableDiffusionReleaseTag,
  prefix: 'stable-diffusion-native-runtime',
);

String manifest({
  String commit = llamaCppNativeCommit,
  Map<String, int> sizes = const {},
  Set<String> without = const {},
}) => jsonEncode({
  'native_commit': commit,
  'artifacts': [
    for (final spec in llamaCppBackendSidecarSpecs)
      if (!without.contains(spec.archive))
        {
          'file': 'llamadart-native-${spec.archive}-$llamaCppTag.tar.gz',
          'size': sizes[spec.archive] ?? spec.size,
        },
  ],
});

const fp8Patch = '''
diff --git a/src/model/model_runtime.cpp b/src/model/model_runtime.cpp
--- a/src/model/model_runtime.cpp
+++ b/src/model/model_runtime.cpp
@@ -21,0 +22,2 @@
+    load_fp8_params_as_f16(component, tensors, compute_backend);
+    tensor->type = GGML_TYPE_F16;
''';

void main() {
  test(
    'the archive check rejects a pinned image library that cannot unload',
    () {
      const name = 'libstable-diffusion.so';
      List<int> archive(int flags) => gzip.encode(
        TarEncoder().encode(
          Archive()..addFile(
            ArchiveFile.bytes(name, androidProbeElfFixture(flags1: flags)),
          ),
        ),
      );
      final safe = archive(0);
      verifyAndroidProbeArchive(safe, sha256.convert(safe).toString(), name);
      final unsafe = archive(2);
      expect(
        () => verifyAndroidProbeArchive(
          unsafe,
          sha256.convert(unsafe).toString(),
          name,
        ),
        throwsStateError,
      );
      expect(
        () => verifyAndroidProbeArchive(
          unsafe,
          sha256.convert(safe).toString(),
          name,
        ),
        throwsFormatException,
      );
    },
  );

  final linux = 'a' * 64;
  final mac = 'b' * 64;
  final pinned = {'linux-x64': linux, 'macos-arm64': mac};

  group('nativeReleaseDigestProblems', () {
    test('accepts pins equal to the release SHA256SUMS', () {
      expect(
        nativeReleaseDigestProblems(
          tag: 'v1.2.3',
          pins: pinned,
          checksumText: sums(pinned, tag: 'v1.2.3'),
        ),
        isEmpty,
      );
    });

    test('reports a stale digest by bundle and archive', () {
      expect(
        nativeReleaseDigestProblems(
          tag: 'v1.2.3',
          pins: pinned,
          checksumText: sums({
            ...pinned,
            'macos-arm64': 'c' * 64,
          }, tag: 'v1.2.3'),
        ),
        [
          'macos-arm64 pins $mac, but SHA256SUMS lists ${'c' * 64} for '
              'llamadart-native-macos-arm64-v1.2.3.tar.gz',
        ],
      );
    });

    test('reports a pinned bundle the release does not list', () {
      expect(
        nativeReleaseDigestProblems(
          tag: 'v1.2.3',
          pins: pinned,
          checksumText: sums({'linux-x64': linux}, tag: 'v1.2.3'),
        ),
        ['SHA256SUMS lists no llamadart-native-macos-arm64-v1.2.3.tar.gz'],
      );
    });

    test('compares archives of the pinned tag only', () {
      expect(
        nativeReleaseDigestProblems(
          tag: 'v1.2.3',
          pins: pinned,
          checksumText: sums(pinned, tag: 'v1.2.2'),
        ),
        hasLength(2),
      );
    });

    test('compares archives with the given prefix only', () {
      final problems = nativeReleaseDigestProblems(
        tag: 'v1.2.3',
        pins: pinned,
        archivePrefix: 'stable-diffusion-native-runtime',
        checksumText: sums(pinned, tag: 'v1.2.3'),
      );
      expect(problems, [
        'SHA256SUMS lists no '
            'stable-diffusion-native-runtime-linux-x64-v1.2.3.tar.gz',
        'SHA256SUMS lists no '
            'stable-diffusion-native-runtime-macos-arm64-v1.2.3.tar.gz',
      ]);
    });

    test('rejects a malformed SHA256SUMS', () {
      expect(
        nativeReleaseDigestProblems(
          tag: 'v1.2.3',
          pins: pinned,
          checksumText: 'not a checksum line\n',
        ),
        [contains('malformed line 1')],
      );
    });
  });

  group('releaseAssetDigestProblems', () {
    List<String> problems(String releaseJson) => releaseAssetDigestProblems(
      tag: 'v1.2.3',
      pins: pinned,
      archivePrefix: 'litert-lm-native-runtime',
      releaseJson: releaseJson,
    );

    test('accepts pins equal to the release asset digests', () {
      expect(problems(release(pinned, tag: 'v1.2.3')), isEmpty);
    });

    test('reports a stale digest by bundle and archive', () {
      expect(
        problems(release({...pinned, 'linux-x64': 'c' * 64}, tag: 'v1.2.3')),
        [
          'linux-x64 pins $linux, but release assets lists ${'c' * 64} for '
              'litert-lm-native-runtime-linux-x64-v1.2.3.tar.gz',
        ],
      );
    });

    test('reports a pinned bundle the release does not publish', () {
      expect(problems(release({'linux-x64': linux}, tag: 'v1.2.3')), [
        'release assets lists no '
            'litert-lm-native-runtime-macos-arm64-v1.2.3.tar.gz',
      ]);
    });

    test('compares assets of the pinned tag only', () {
      expect(problems(release(pinned, tag: 'v1.2.2')), hasLength(2));
    });

    test('reports an asset without a SHA-256 digest', () {
      expect(problems(release({...pinned, 'linux-x64': null}, tag: 'v1.2.3')), [
        'release assets has no SHA-256 digest for '
            'litert-lm-native-runtime-linux-x64-v1.2.3.tar.gz',
      ]);
    });

    test('reports a non-SHA-256 or malformed digest', () {
      for (final Object digest in [
        'md5:${'a' * 32}',
        'sha256:${'A' * 64}',
        'sha256:${'a' * 63}',
        'xsha256:$linux',
        'sha256:${linux}a',
        7,
      ]) {
        final json = jsonEncode({
          'assets': [
            {
              'name': 'litert-lm-native-runtime-linux-x64-v1.2.3.tar.gz',
              'digest': digest,
            },
            {
              'name': 'litert-lm-native-runtime-macos-arm64-v1.2.3.tar.gz',
              'digest': 'sha256:$mac',
            },
          ],
        });
        expect(problems(json), [
          contains('has no SHA-256 digest for'),
        ], reason: '$digest');
      }
    });

    test('rejects a body that is not a GitHub release', () {
      for (final body in [
        'not json',
        '[]',
        '{}',
        '{"assets": 1}',
        '{"assets": [1]}',
        '{"assets": [{"name": 1}]}',
      ]) {
        expect(problems(body), [
          contains('release assets is not a GitHub release'),
        ], reason: body);
      }
    });
  });

  group('nativeReleaseManifestProblems', () {
    List<String> problems(String manifestJson) => nativeReleaseManifestProblems(
      tag: llamaCppTag,
      nativeCommit: llamaCppNativeCommit,
      sidecars: llamaCppBackendSidecarSpecs,
      manifestJson: manifestJson,
    );

    final spec = llamaCppBackendSidecarSpecs.first;
    final file = 'llamadart-native-${spec.archive}-$llamaCppTag.tar.gz';

    test('accepts the pinned commit and sidecar sizes', () {
      expect(problems(manifest()), isEmpty);
    });

    test('reports another native commit', () {
      expect(problems(manifest(commit: 'b' * 40)), [
        'assets.json has native_commit ${'b' * 40}, but '
            'llamaCppNativeCommit pins $llamaCppNativeCommit',
      ]);
    });

    test('reports another sidecar size', () {
      expect(problems(manifest(sizes: {spec.archive: 1})), [
        '${spec.archive} pins size ${spec.size}, but assets.json lists 1 for '
            '$file',
      ]);
    });

    test('reports a pinned sidecar the manifest does not list', () {
      expect(problems(manifest(without: {spec.archive})), [
        'assets.json lists no $file',
      ]);
    });

    test('rejects a body that is not a release manifest', () {
      for (final body in ['[]', '{}', 'not json', '{"artifacts": [1]}']) {
        expect(
          problems(body).single,
          startsWith('assets.json is not a release manifest'),
          reason: body,
        );
      }
    });
  });

  group('CLI', () {
    late Directory scratch;
    late StringBuffer out;
    late StringBuffer err;
    late Map<String, String> bodies;
    late List<Uri> fetched;
    late Map<String, String?> tokens;
    late List<(Uri, String)> checkedOpenVinoDownloads;
    late List<(String, String)> checkedAndroidDownloads;
    Object? androidGuardFailure;

    const llamaCppSumsUrl =
        'https://github.com/leehack/llamadart-native/releases/download/'
        '$llamaCppTag/SHA256SUMS';
    const llamaCppManifestUrl =
        'https://github.com/leehack/llamadart-native/releases/download/'
        '$llamaCppTag/assets.json';
    const stableDiffusionSumsUrl =
        'https://github.com/leehack/stable-diffusion-native/releases/download/'
        '$stableDiffusionReleaseTag/SHA256SUMS';
    const liteRtLmReleaseUrl =
        'https://api.github.com/repos/leehack/litert-lm-native/releases/tags/'
        '$liteRtLmReleaseTag';
    const fp8PatchUrl =
        'https://raw.githubusercontent.com/leehack/stable-diffusion-native/'
        '$stableDiffusionReleaseTag/patches/fp8_metal_f16_load.patch';

    Future<String> fetch(Uri url, {String? token}) async {
      fetched.add(url);
      tokens['$url'] = token;
      final body = bodies['$url'];
      if (body == null) {
        throw HttpException('HTTP 404', uri: url);
      }
      return body;
    }

    Future<String> checkOpenVinoDownload(Uri url, String expectedSha256) async {
      checkedOpenVinoDownloads.add((url, expectedSha256));
      return openVinoLibrary;
    }

    Future<void> checkAndroidDownload(
      Uri url,
      String digest,
      String primary,
    ) async {
      checkedAndroidDownloads.add((url.pathSegments.last, primary));
      expect(digest, matches(RegExp(r'^[0-9a-f]{64}$')));
      if (androidGuardFailure case final failure?) throw failure;
    }

    Future<int> runCli([List<String> args = const []]) => run(
      args,
      out: out,
      err: err,
      fetch: fetch,
      checkOpenVinoDownload: checkOpenVinoDownload,
      checkAndroidDownload: checkAndroidDownload,
      environment: const {},
    );

    setUp(() {
      scratch = Directory.systemTemp.createTempSync('native-digests-');
      out = StringBuffer();
      err = StringBuffer();
      fetched = [];
      tokens = {};
      checkedOpenVinoDownloads = [];
      checkedAndroidDownloads = [];
      androidGuardFailure = null;
      bodies = {
        llamaCppSumsUrl: sums(llamaCppPins),
        llamaCppManifestUrl: manifest(),
        stableDiffusionSumsUrl: stableDiffusionSums(stableDiffusionPins),
        liteRtLmReleaseUrl: release(liteRtLmPins),
        fp8PatchUrl: fp8Patch,
      };
    });

    tearDown(() => scratch.deleteSync(recursive: true));

    String write(String name, String body) =>
        (File(p.join(scratch.path, name))..writeAsStringSync(body)).path;

    for (final failure in [
      const FormatException('unsafe ELF dependency'),
      StateError('unsafe ELF dependency'),
    ]) {
      test(
        'aborts release verification after an Android ${failure.runtimeType}',
        () async {
          androidGuardFailure = failure;
          expect(await runCli(), 1);
          expect(err.toString(), contains('unsafe ELF dependency'));
          expect(checkedAndroidDownloads, hasLength(1));
          expect(checkedOpenVinoDownloads, isEmpty);
          expect(
            out.toString(),
            isNot(contains('passed the Android diagnostic ELF guard')),
          );
        },
      );
    }

    test('passes for the committed pins of every runtime', () async {
      expect(await runCli(), 0, reason: '$err');
      expect(
        checkedAndroidDownloads,
        unorderedEquals([
          (
            'llamadart-native-android-arm64-$llamaCppTag.tar.gz',
            'libllamadart.so',
          ),
          (
            'llamadart-native-android-x64-$llamaCppTag.tar.gz',
            'libllamadart.so',
          ),
          (
            'stable-diffusion-native-runtime-android-arm64-$stableDiffusionReleaseTag.tar.gz',
            'libstable-diffusion.so',
          ),
        ]),
      );
      expect(err.toString(), isEmpty);
      expect(
        out.toString(),
        allOf(
          contains('llamaCppBundleSha256 matches $llamaCppTag SHA256SUMS'),
          contains(
            'stableDiffusionBundleSpecs matches $stableDiffusionReleaseTag '
            'SHA256SUMS',
          ),
          contains(
            'liteRtLmBundleSpecs matches $liteRtLmReleaseTag release asset '
            'digests',
          ),
          contains(
            '$stableDiffusionReleaseTag carries patches/fp8_metal_f16_load.patch',
          ),
        ),
      );
      expect(fetched.map((url) => '$url'), [
        llamaCppSumsUrl,
        llamaCppManifestUrl,
        stableDiffusionSumsUrl,
        liteRtLmReleaseUrl,
        fp8PatchUrl,
      ]);
      const archive = 'linux-x64-openvino';
      expect(checkedOpenVinoDownloads, [
        (
          Uri.parse(
            'https://github.com/leehack/llamadart-native/releases/download/'
            '$llamaCppTag/llamadart-native-$archive-$llamaCppTag.tar.gz',
          ),
          llamaCppPins[archive],
        ),
      ]);
    });

    test('fails and names a drifted llama.cpp bundle', () async {
      final bundle = llamaCppPins.keys.first;
      bodies[llamaCppSumsUrl] = sums({...llamaCppPins, bundle: 'f' * 64});
      expect(await runCli(), 1);
      expect(err.toString(), contains('$bundle pins'));
      expect(err.toString(), contains('sync_native_release_pins.py'));
    });

    test('fails and names a drifted LiteRT-LM bundle', () async {
      final bundle = liteRtLmBundleSpecs.last.bundle;
      bodies[liteRtLmReleaseUrl] = release({...liteRtLmPins, bundle: 'f' * 64});
      expect(await runCli(), 1);
      expect(
        err.toString(),
        allOf(
          contains(
            'liteRtLmBundleSpecs does not match $liteRtLmReleaseTag '
            'release asset digests',
          ),
          contains('$bundle pins ${liteRtLmPins[bundle]}'),
          contains(
            'litert-lm-native-runtime-$bundle-$liteRtLmReleaseTag.tar.gz',
          ),
          contains('sync_native_release_pins.py'),
        ),
      );
      expect(out.toString(), contains('llamaCppBundleSha256 matches'));
    });

    test('fails and names a drifted stable_diffusion archive', () async {
      final bundle = stableDiffusionBundleSpecs.first.bundle;
      bodies[stableDiffusionSumsUrl] = stableDiffusionSums({
        ...stableDiffusionPins,
        bundle: 'f' * 64,
      });
      expect(await runCli(), 1);
      expect(
        err.toString(),
        allOf(
          contains(
            'stableDiffusionBundleSpecs does not match '
            '$stableDiffusionReleaseTag SHA256SUMS',
          ),
          contains('$bundle pins ${stableDiffusionPins[bundle]}'),
          contains(
            'stable-diffusion-native-runtime-$bundle-'
            '$stableDiffusionReleaseTag.tar.gz',
          ),
        ),
      );
    });

    test('fails on a drifted native commit', () async {
      bodies[llamaCppManifestUrl] = manifest(commit: 'b' * 40);
      expect(await runCli(), 1);
      expect(err.toString(), contains('llamaCppNativeCommit pins'));
      expect(err.toString(), contains('Regenerate'));
    });

    test('fails when a release no longer publishes a pinned asset', () async {
      final bundle = liteRtLmBundleSpecs.first.bundle;
      bodies[liteRtLmReleaseUrl] = release({...liteRtLmPins}..remove(bundle));
      expect(await runCli(), 1);
      expect(
        err.toString(),
        contains(
          'lists no litert-lm-native-runtime-$bundle-'
          '$liteRtLmReleaseTag.tar.gz',
        ),
      );
    });

    test('fails when a release cannot be read, and still checks the '
        'others', () async {
      bodies.remove(liteRtLmReleaseUrl);
      bodies.remove(stableDiffusionSumsUrl);
      expect(await runCli(), 1);
      expect(
        err.toString(),
        allOf(
          contains(
            'Could not read leehack/litert-lm-native '
            '$liteRtLmReleaseTag release asset digests: '
            'HttpException: HTTP 404',
          ),
          contains(
            'Could not read leehack/stable-diffusion-native '
            '$stableDiffusionReleaseTag SHA256SUMS',
          ),
        ),
      );
      expect(out.toString(), contains('llamaCppBundleSha256 matches'));
      expect(err.toString(), isNot(contains('Regenerate')));
    });

    test('checks every pinned bundle of every runtime', () async {
      final sources = <String, String Function(String bundle)>{
        for (final bundle in llamaCppPins.keys)
          'llama.cpp $bundle': (bundle) => bodies[llamaCppSumsUrl] = sums({
            ...llamaCppPins,
            bundle: 'f' * 64,
          }),
        for (final bundle in stableDiffusionPins.keys)
          'stable_diffusion $bundle': (bundle) =>
              bodies[stableDiffusionSumsUrl] = stableDiffusionSums({
                ...stableDiffusionPins,
                bundle: 'f' * 64,
              }),
        for (final bundle in liteRtLmPins.keys)
          'LiteRT-LM $bundle': (bundle) => bodies[liteRtLmReleaseUrl] = release(
            {...liteRtLmPins, bundle: 'f' * 64},
          ),
      };
      expect(
        sources,
        hasLength(
          llamaCppPins.length +
              stableDiffusionBundleSpecs.length +
              liteRtLmBundleSpecs.length,
        ),
      );
      final original = Map.of(bodies);
      for (final MapEntry(key: name, value: flip) in sources.entries) {
        bodies = Map.of(original);
        err.clear();
        final bundle = name.split(' ').last;
        flip(bundle);
        expect(await runCli(), 1, reason: name);
        expect(err.toString(), contains('$bundle pins'), reason: name);
      }
    });

    test(
      'passes the first non-empty GitHub token to the API read only',
      () async {
        for (final (environment, expected) in [
          (<String, String>{}, null),
          ({'GH_TOKEN': 'gh'}, 'gh'),
          ({'GITHUB_TOKEN': 'github'}, 'github'),
          ({'GH_TOKEN': 'gh', 'GITHUB_TOKEN': 'github'}, 'gh'),
          ({'GH_TOKEN': '', 'GITHUB_TOKEN': 'github'}, 'github'),
          ({'GH_TOKEN': '', 'GITHUB_TOKEN': ''}, null),
        ]) {
          tokens.clear();
          final code = await run(
            const [],
            out: out,
            err: err,
            fetch: fetch,
            checkOpenVinoDownload: checkOpenVinoDownload,
            checkAndroidDownload: checkAndroidDownload,
            environment: environment,
          );
          expect(code, 0, reason: '$environment');
          expect(tokens, {
            llamaCppSumsUrl: null,
            llamaCppManifestUrl: null,
            stableDiffusionSumsUrl: null,
            liteRtLmReleaseUrl: expected,
            fp8PatchUrl: null,
          }, reason: '$environment');
        }
      },
    );

    test('reads local copies instead of fetching them', () async {
      final code = await runCli([
        '--llama-cpp-sums',
        write('llama', sums(llamaCppPins)),
        '--llama-cpp-manifest',
        write('assets.json', manifest()),
        '--stable-diffusion-sums',
        write('sd', stableDiffusionSums(stableDiffusionPins)),
        '--litert-lm-release',
        write('litert', release(liteRtLmPins)),
        '--stable-diffusion-fp8-patch',
        write('fp8.patch', fp8Patch),
      ]);
      expect(code, 0, reason: '$err');
      expect(fetched, isEmpty);
    });

    test('checks a local copy against the pins', () async {
      final bundle = liteRtLmBundleSpecs.first.bundle;
      final code = await runCli([
        '--litert-lm-release',
        write('litert', release({...liteRtLmPins, bundle: 'f' * 64})),
      ]);
      expect(code, 1);
      expect(err.toString(), contains('$bundle pins'));
      expect(fetched, hasLength(3));
    });

    test('rejects an OpenVINO archive with the wrong pinned digest', () async {
      final archive = File(p.join(scratch.path, 'openvino.tar.gz'))
        ..writeAsBytesSync(openVinoArchive());
      expect(await runCli(['--openvino-archive', archive.path]), 1);
      expect(err.toString(), contains('OpenVINO archive SHA-256'));
      expect(checkedOpenVinoDownloads, isEmpty);
    });

    test('rejects drift in a local FP8 patch', () async {
      final patch = fp8Patch.replaceFirst(
        '+    load_fp8_params_as_f16',
        '-    load_fp8_params_as_f16',
      );
      final local = write('fp8.patch', patch);
      expect(await runCli(['--stable-diffusion-fp8-patch', local]), 1);
      expect(
        err.toString(),
        allOf(
          contains(
            'Could not verify leehack/stable-diffusion-native '
            '$stableDiffusionReleaseTag patches/fp8_metal_f16_load.patch',
          ),
          contains('does not add load_fp8_params_as_f16'),
        ),
      );
      expect(fetched, isNot(contains(Uri.parse(fp8PatchUrl))));
    });

    test('fails when the local FP8 patch cannot be read', () async {
      final local = p.join(scratch.path, 'missing-fp8.patch');
      expect(await runCli(['--stable-diffusion-fp8-patch', local]), 1);
      expect(
        err.toString(),
        allOf(
          contains(
            'Could not verify leehack/stable-diffusion-native '
            '$stableDiffusionReleaseTag patches/fp8_metal_f16_load.patch',
          ),
          contains('missing-fp8.patch'),
        ),
      );
      expect(fetched, isNot(contains(Uri.parse(fp8PatchUrl))));
    });

    test('fails when a local copy cannot be read', () async {
      final code = await runCli([
        '--llama-cpp-sums',
        p.join(scratch.path, 'missing'),
      ]);
      expect(code, 1);
      expect(
        err.toString(),
        contains('Could not read leehack/llamadart-native $llamaCppTag'),
      );
    });

    test('rejects unknown arguments with a usage error', () async {
      for (final args in [
        ['--bogus'],
        ['--bogus', 'x'],
        ['--sums-file', 'x'],
        ['--llama-cpp-sums'],
        ['--llama-cpp-sums', 'a', 'b'],
        ['--llama-cpp-sums', 'a', '--llama-cpp-sums', 'b'],
      ]) {
        err.clear();
        expect(await runCli(args), 64, reason: '$args');
        expect(err.toString(), contains('Usage:'), reason: '$args');
      }
      expect(fetched, isEmpty);
    });

    test('main sets the process exit code', () async {
      final bundle = llamaCppPins.keys.first;
      addTearDown(() => exitCode = 0);
      await check_native_release_digests.main([
        '--llama-cpp-sums',
        write('llama', sums({...llamaCppPins, bundle: 'f' * 64})),
        '--stable-diffusion-sums',
        write('sd', stableDiffusionSums(stableDiffusionPins)),
        '--litert-lm-release',
        write('litert', release(liteRtLmPins)),
      ]);
      expect(exitCode, 1);
    });
  });

  group('stable-diffusion Metal FP8 patch', () {
    test('accepts an added F16 load implementation', () {
      expect(() => verifyStableDiffusionFp8Patch(fp8Patch), returnsNormally);
    });

    for (final required in ['load_fp8_params_as_f16', 'GGML_TYPE_F16']) {
      test('rejects a removed $required line', () {
        final patch = fp8Patch.replaceFirstMapped(
          RegExp(r'^\+    .*' + required + r'.*$', multiLine: true),
          (match) => '-${match[0]!.substring(1)}',
        );
        expect(
          () => verifyStableDiffusionFp8Patch(patch),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('does not add $required'),
            ),
          ),
        );
      });
    }
  });

  group('OpenVINO archive inventory', () {
    test('matches the library name in the archive to all three consumers', () {
      final archive = openVinoArchive();
      expect(
        verifyOpenVinoArchive(archive, sha256.convert(archive).toString()),
        openVinoLibrary,
      );
    });

    test('rejects a different library even with a matching archive digest', () {
      final archive = openVinoArchive(
        omit: openVinoLibrary,
        extra: TarFile()
          ..filename = 'libopenvino.so.2641'
          ..fileSize = 0,
      );
      expect(
        () =>
            verifyOpenVinoArchive(archive, sha256.convert(archive).toString()),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            allOf(contains('hook inventory'), contains('libopenvino.so.2641')),
          ),
        ),
      );
    });
  });

  group('fetchers', () {
    late HttpServer server;
    late Uri url;
    var status = HttpStatus.ok;
    var body = '';
    HttpHeaders? headers;

    setUp(() async {
      status = HttpStatus.ok;
      body = '';
      headers = null;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      url = Uri.parse('http://${server.address.host}:${server.port}/file');
      server.listen((request) {
        headers = request.headers;
        request.response.statusCode = status;
        if (status == HttpStatus.found) {
          request.response.headers.set('location', '/elsewhere');
        }
        request.response
          ..write(body)
          ..close();
      });
    });

    tearDown(() => server.close(force: true));

    test('fetchSha256Sums returns a body of exactly the size limit', () async {
      body = 'a' * maxSha256SumsBytes;
      expect(await fetchSha256Sums(url), body);
    });

    test('fetchSha256Sums rejects a body over the size limit', () async {
      body = 'a' * (maxSha256SumsBytes + 1);
      await expectLater(
        fetchSha256Sums(url),
        throwsA(
          isA<HttpException>().having(
            (error) => error.message,
            'message',
            contains('body exceeds'),
          ),
        ),
      );
    });

    test('fetchSha256Sums rejects a non-200 response', () async {
      status = HttpStatus.notFound;
      await expectLater(
        fetchSha256Sums(url),
        throwsA(
          isA<HttpException>().having(
            (error) => error.message,
            'message',
            'HTTP 404',
          ),
        ),
      );
    });

    test('fetchGitHubRelease sends the token only as a header', () async {
      body = '{}';
      expect(await fetchGitHubRelease(url, token: 'secret-token'), '{}');
      expect(headers?.value('authorization'), 'Bearer secret-token');
      expect(headers?.value('accept'), 'application/vnd.github+json');
    });

    test('fetchGitHubRelease sends no authorization without a token', () async {
      body = '{}';
      for (final token in [null, '']) {
        headers = null;
        await fetchGitHubRelease(url, token: token);
        expect(headers?.value('authorization'), isNull, reason: '$token');
      }
    });

    test('fetchGitHubRelease does not follow redirects', () async {
      status = HttpStatus.found;
      await expectLater(
        fetchGitHubRelease(url, token: 'secret-token'),
        throwsA(
          isA<HttpException>()
              .having((error) => error.message, 'message', 'HTTP 302')
              .having(
                (error) => '$error',
                'toString',
                isNot(contains('secret-token')),
              ),
        ),
      );
    });

    test('fetchGitHubRelease reads a release body of up to 1 MiB', () async {
      for (final size in [64 * 1024 + 1, 512 * 1024, 1024 * 1024]) {
        body = 'a' * size;
        expect(await fetchGitHubRelease(url), hasLength(size));
      }
    });

    test('fetchGitHubRelease rejects a body over its size limit', () async {
      body = 'a' * (1024 * 1024 + 1);
      await expectLater(
        fetchGitHubRelease(url),
        throwsA(
          isA<HttpException>().having(
            (error) => error.message,
            'message',
            contains('body exceeds'),
          ),
        ),
      );
    });
  });
}
