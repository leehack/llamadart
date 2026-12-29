// Fails when a runtime archive digest in lib/src/hook/native_release_pins.dart
// differs from what its pinned release publishes, so a manual pin edit cannot
// ship digests every consumer build would reject:
//
// - `llamaCppBundleSha256` and `llamaCppBackendSidecarSpecs` against the
//   `llamaCppTag` release's `SHA256SUMS`;
// - `llamaCppNativeCommit` and the sidecar sizes against that release's
//   `assets.json`;
// - `stableDiffusionBundleSpecs` against the `stableDiffusionReleaseTag`
//   release's `SHA256SUMS`;
// - `liteRtLmBundleSpecs` against the GitHub asset digests of the
//   `liteRtLmReleaseTag` release, whose `SHA256SUMS` lists only the
//   extracted libraries, not the runtime archives.
//
// The OpenVINO library name is checked against the digest-verified sidecar.
// The stable_diffusion release must carry the Metal FP8 load patch.
// Pass a local copy of any source instead (see the usage message).
// `GH_TOKEN` or `GITHUB_TOKEN`, when set, authenticates the GitHub API call.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_openvino_resolver.dart';
import 'package:llamadart/src/core/engine/llama_cpp_openvino_report.dart';
import 'package:llamadart/src/hook/android_probe_elf.dart';
import 'package:llamadart/src/hook/native_archive_digest.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:llamadart/src/hook/openvino_sidecar_manifest.dart';

import '../../test/support/openvino_sidecar_fixture.dart';

/// GitHub repository that publishes the pinned llama.cpp runtime archives.
const String nativeReleaseRepository = 'leehack/llamadart-native';

/// GitHub repository that publishes the pinned LiteRT-LM runtime archives.
const String liteRtLmReleaseRepository = 'leehack/litert-lm-native';

/// GitHub repository that publishes the pinned stable_diffusion runtime
/// archives.
const String stableDiffusionReleaseRepository =
    'leehack/stable-diffusion-native';

/// Largest `SHA256SUMS` body the check reads.
const int maxSha256SumsBytes = 64 * 1024;

/// Largest GitHub release API body the check reads.
const int maxGitHubReleaseBytes = 1024 * 1024;

const _maxOpenVinoArchiveBytes = 64 * 1024 * 1024;
const _openVinoArchiveFlag = '--openvino-archive';
const _androidArchivesFlag = '--android-archives';
const _stableDiffusionFp8PatchFlag = '--stable-diffusion-fp8-patch';
const _stableDiffusionFp8PatchPath = 'patches/fp8_metal_f16_load.patch';
final _githubSha256Digest = RegExp(r'^sha256:[0-9a-f]{64}$');
final _openVinoLibraryName = RegExp(r'^libopenvino\.so\.[0-9]+(?:\.[0-9]+)*$');

/// Checks the Android diagnostic load guard against a digest-verified archive.
void verifyAndroidProbeArchive(
  List<int> bytes,
  String expectedSha256,
  String primaryLibrary,
) {
  if (sha256.convert(bytes).toString() != expectedSha256) {
    throw const FormatException(
      'Android archive SHA-256 does not match the pin.',
    );
  }
  final archive = TarDecoder().decodeBytes(gzip.decode(bytes), verify: true);
  final scratch = Directory.systemTemp.createTempSync('android-probe-pin-');
  try {
    final files = <String, String>{};
    for (final entry in archive.files) {
      final name = entry.name.split('/').last;
      if (!entry.isFile ||
          entry.isSymbolicLink ||
          !RegExp(r'^lib[A-Za-z0-9_.+-]+\.so$').hasMatch(name)) {
        continue;
      }
      if (files.containsKey(name)) {
        throw FormatException('Duplicate Android library $name.');
      }
      final file = File.fromUri(scratch.uri.resolve(name))
        ..writeAsBytesSync(entry.content);
      files[name] = file.path;
    }
    if (!files.containsKey(primaryLibrary)) {
      throw FormatException('Android archive lacks $primaryLibrary.');
    }
    verifyAndroidProbeLibraries(files);
  } finally {
    scratch.deleteSync(recursive: true);
  }
}

/// Returns the OpenVINO library name after checking the archive digest and
/// comparing the listing with the hook, resolver and synthetic fixture.
String verifyOpenVinoArchive(List<int> bytes, String expectedSha256) {
  final actualSha256 = sha256.convert(bytes).toString();
  if (actualSha256 != expectedSha256) {
    throw FormatException(
      'OpenVINO archive SHA-256 is $actualSha256, expected $expectedSha256.',
    );
  }
  final archive = TarDecoder().decodeBytes(
    gzip.decode(bytes),
    verify: true,
    storeData: false,
  );
  final libraryNames = archive.files
      .where((entry) => entry.isFile && !entry.isSymbolicLink)
      .map((entry) => entry.name)
      .where(_openVinoLibraryName.hasMatch)
      .toList();
  if (libraryNames.length != 1) {
    throw FormatException(
      'Expected one versioned OpenVINO library in the sidecar, '
      'found $libraryNames.',
    );
  }
  final libraryName = libraryNames.single;
  for (final (source, names) in [
    ('hook inventory', openVinoRequiredFileNames),
    ('synthetic fixture', openVinoFiles),
  ]) {
    final configured = names.where(_openVinoLibraryName.hasMatch).toList();
    if (configured.length != 1 || configured.single != libraryName) {
      throw FormatException(
        'The OpenVINO $source lists $configured, '
        'but the pinned sidecar contains $libraryName.',
      );
    }
  }
  for (final prefix in ['runtime origin', 'runtime binding']) {
    final detail = '$prefix: $libraryName';
    if (openVinoSafeDetail(LlamaCppOpenVinoStatus.sidecarLoadFailed, detail) !=
        detail) {
      throw FormatException('The OpenVINO resolver drops "$detail".');
    }
  }
  return libraryName;
}

/// URL of the FP8 fit patch at the native release tag.
Uri stableDiffusionFp8PatchUrl([String tag = stableDiffusionReleaseTag]) =>
    Uri.parse(
      'https://raw.githubusercontent.com/$stableDiffusionReleaseRepository/'
      '$tag/$_stableDiffusionFp8PatchPath',
    );

/// Checks for the F16 load implementation in the pinned Metal FP8 patch.
void verifyStableDiffusionFp8Patch(
  String patchText, {
  String source = _stableDiffusionFp8PatchPath,
}) {
  final additions = const LineSplitter()
      .convert(patchText)
      .where((line) => line.startsWith('+') && !line.startsWith('+++ '))
      .join('\n');
  for (final required in ['load_fp8_params_as_f16', 'GGML_TYPE_F16']) {
    if (!additions.contains(required)) {
      throw FormatException(
        '$source ($stableDiffusionReleaseTag) does not add $required.',
      );
    }
  }
}

/// Returns one problem per pinned bundle whose digest is missing from, or
/// differs from, [checksumText] for release [tag].
///
/// Bundle archives are named `<archivePrefix>-<bundle>-<tag>.tar.gz`.
List<String> nativeReleaseDigestProblems({
  required String tag,
  required Map<String, String> pins,
  required String checksumText,
  String source = 'SHA256SUMS',
  String archivePrefix = 'llamadart-native',
}) {
  final problems = <String>[];
  for (final MapEntry(key: bundle, value: pinned) in pins.entries) {
    final archive = '$archivePrefix-$bundle-$tag.tar.gz';
    final String? published;
    try {
      published = sha256SumsEntry(
        checksumText,
        fileName: archive,
        source: source,
      );
    } on NativeArchiveDigestException catch (error) {
      return <String>[error.message];
    }
    final problem = _digestProblem(bundle, pinned, archive, published, source);
    if (problem != null) {
      problems.add(problem);
    }
  }
  return problems;
}

/// Returns one problem per pinned bundle whose archive is missing from, lacks
/// a SHA-256 digest in, or has a different digest in [releaseJson], a GitHub
/// release API response for release [tag].
///
/// Bundle archives are named `<archivePrefix>-<bundle>-<tag>.tar.gz`.
List<String> releaseAssetDigestProblems({
  required String tag,
  required Map<String, String> pins,
  required String releaseJson,
  required String archivePrefix,
  String source = 'release assets',
}) {
  final Map<String, Object?> digests;
  try {
    digests = _releaseAssetDigests(releaseJson);
  } on FormatException catch (error) {
    return <String>['$source is not a GitHub release: ${error.message}'];
  }
  final problems = <String>[];
  for (final MapEntry(key: bundle, value: pinned) in pins.entries) {
    final archive = '$archivePrefix-$bundle-$tag.tar.gz';
    final digest = digests[archive];
    final String? problem;
    if (!digests.containsKey(archive)) {
      problem = _digestProblem(bundle, pinned, archive, null, source);
    } else if (digest is String && _githubSha256Digest.hasMatch(digest)) {
      problem = _digestProblem(
        bundle,
        pinned,
        archive,
        digest.substring('sha256:'.length),
        source,
      );
    } else {
      problem = '$source has no SHA-256 digest for $archive';
    }
    if (problem != null) {
      problems.add(problem);
    }
  }
  return problems;
}

Map<String, Object?> _releaseAssetDigests(String releaseJson) {
  final release = jsonDecode(releaseJson);
  final assets = release is Map<String, Object?> ? release['assets'] : null;
  if (assets is! List<Object?>) {
    throw const FormatException('no assets list');
  }
  final digests = <String, Object?>{};
  for (final asset in assets) {
    if (asset is! Map<String, Object?> || asset['name'] is! String) {
      throw const FormatException('an asset has no name');
    }
    digests[asset['name']! as String] = asset['digest'];
  }
  return digests;
}

String? _digestProblem(
  String bundle,
  String pinned,
  String archive,
  String? published,
  String source,
) {
  if (published == null) {
    return '$source lists no $archive';
  }
  if (published != pinned) {
    return '$bundle pins $pinned, but $source lists $published for $archive';
  }
  return null;
}

/// Returns one problem when [nativeCommit] differs from, and per sidecar of
/// [sidecars] whose size differs from, [manifestJson], the `assets.json` of
/// release [tag].
List<String> nativeReleaseManifestProblems({
  required String tag,
  required String nativeCommit,
  required Iterable<LlamaCppBackendSidecarSpec> sidecars,
  required String manifestJson,
  String source = 'assets.json',
}) {
  final Object? published;
  final Map<String, Object?> sizes;
  try {
    final manifest = jsonDecode(manifestJson);
    if (manifest case {
      'native_commit': final String commit,
      'artifacts': final List<Object?> artifacts,
    }) {
      published = commit;
      sizes = {};
      for (final artifact in artifacts) {
        if (artifact case {'file': final String file}) {
          sizes[file] = artifact['size'];
        } else {
          throw const FormatException('an artifact has no file');
        }
      }
    } else {
      throw const FormatException('no native_commit and artifacts');
    }
  } on FormatException catch (error) {
    return <String>['$source is not a release manifest: ${error.message}'];
  }
  return <String>[
    if (published != nativeCommit)
      '$source has native_commit $published, but llamaCppNativeCommit pins '
          '$nativeCommit',
    for (final spec in sidecars)
      if ('llamadart-native-${spec.archive}-$tag.tar.gz' case final file)
        if (!sizes.containsKey(file))
          '$source lists no $file'
        else if (sizes[file] != spec.size)
          '${spec.archive} pins size ${spec.size}, but $source lists '
              '${sizes[file]} for $file',
  ];
}

/// Downloads the `SHA256SUMS` body at [url], rejecting a non-200 status or a
/// body over [maxSha256SumsBytes].
Future<String> fetchSha256Sums(
  Uri url, {
  Duration timeout = const Duration(seconds: 30),
}) => _fetchText(url, maxBytes: maxSha256SumsBytes, timeout: timeout);

/// Downloads the GitHub release API body at [url], rejecting a non-200 status
/// (redirects included, so [token] never follows one) or a body over
/// [maxGitHubReleaseBytes].
///
/// [token], when given, is sent only as the `Authorization` header.
Future<String> fetchGitHubRelease(
  Uri url, {
  String? token,
  Duration timeout = const Duration(seconds: 30),
}) => _fetchText(
  url,
  maxBytes: maxGitHubReleaseBytes,
  timeout: timeout,
  followRedirects: false,
  headers: {
    HttpHeaders.acceptHeader: 'application/vnd.github+json',
    if (token != null && token.isNotEmpty)
      HttpHeaders.authorizationHeader: 'Bearer $token',
  },
);

Future<String> _fetchText(
  Uri url, {
  required int maxBytes,
  required Duration timeout,
  bool followRedirects = true,
  Map<String, String> headers = const {},
}) async => utf8.decode(
  await _fetchBytes(
    url,
    maxBytes: maxBytes,
    timeout: timeout,
    followRedirects: followRedirects,
    headers: headers,
  ),
);

Future<List<int>> _fetchBytes(
  Uri url, {
  required int maxBytes,
  required Duration timeout,
  bool followRedirects = true,
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url).timeout(timeout);
    request.followRedirects = followRedirects;
    headers.forEach(request.headers.set);
    final response = await request.close().timeout(timeout);
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}', uri: url);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      if (bytes.length + chunk.length > maxBytes) {
        throw HttpException('body exceeds $maxBytes bytes', uri: url);
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  } finally {
    client.close(force: true);
  }
}

enum _SourceKind { sha256Sums, releaseManifest, githubRelease }

final class _DigestCheck {
  const _DigestCheck({
    required this.pinName,
    required this.flag,
    required this.repository,
    required this.tag,
    required this.pins,
    required this.archivePrefix,
    required this.kind,
  });

  final String pinName;
  final String flag;
  final String repository;
  final String tag;
  final Map<String, String> pins;
  final String archivePrefix;
  final _SourceKind kind;

  String get sourceName => switch (kind) {
    _SourceKind.sha256Sums => 'SHA256SUMS',
    _SourceKind.releaseManifest => 'assets.json',
    _SourceKind.githubRelease => 'release asset digests',
  };

  Uri get url => switch (kind) {
    _SourceKind.sha256Sums => Uri.parse(
      'https://github.com/$repository/releases/download/$tag/SHA256SUMS',
    ),
    _SourceKind.releaseManifest => Uri.parse(
      'https://github.com/$repository/releases/download/$tag/assets.json',
    ),
    _SourceKind.githubRelease => Uri.parse(
      'https://api.github.com/repos/$repository/releases/tags/$tag',
    ),
  };

  List<String> problems(String text, String source) => switch (kind) {
    _SourceKind.sha256Sums => nativeReleaseDigestProblems(
      tag: tag,
      pins: pins,
      checksumText: text,
      source: source,
      archivePrefix: archivePrefix,
    ),
    _SourceKind.releaseManifest => nativeReleaseManifestProblems(
      tag: tag,
      nativeCommit: llamaCppNativeCommit,
      sidecars: llamaCppBackendSidecarSpecs,
      manifestJson: text,
      source: source,
    ),
    _SourceKind.githubRelease => releaseAssetDigestProblems(
      tag: tag,
      pins: pins,
      releaseJson: text,
      archivePrefix: archivePrefix,
      source: source,
    ),
  };
}

final List<_DigestCheck> _checks = [
  _DigestCheck(
    pinName: 'llamaCppBundleSha256',
    flag: '--llama-cpp-sums',
    repository: nativeReleaseRepository,
    tag: llamaCppTag,
    pins: {
      ...llamaCppBundleSha256,
      for (final spec in llamaCppBackendSidecarSpecs) spec.archive: spec.sha256,
    },
    archivePrefix: 'llamadart-native',
    kind: _SourceKind.sha256Sums,
  ),
  // A release without assets.json pins no native commit and no sidecar.
  if (llamaCppNativeCommit.isNotEmpty || llamaCppBackendSidecarSpecs.isNotEmpty)
    _DigestCheck(
      pinName: 'llamaCppNativeCommit and the sidecar sizes',
      flag: '--llama-cpp-manifest',
      repository: nativeReleaseRepository,
      tag: llamaCppTag,
      pins: const {},
      archivePrefix: 'llamadart-native',
      kind: _SourceKind.releaseManifest,
    ),
  _DigestCheck(
    pinName: 'stableDiffusionBundleSpecs',
    flag: '--stable-diffusion-sums',
    repository: stableDiffusionReleaseRepository,
    tag: stableDiffusionReleaseTag,
    pins: {
      for (final spec in stableDiffusionBundleSpecs) spec.bundle: spec.sha256,
    },
    archivePrefix: 'stable-diffusion-native-runtime',
    kind: _SourceKind.sha256Sums,
  ),
  _DigestCheck(
    pinName: 'liteRtLmBundleSpecs',
    flag: '--litert-lm-release',
    repository: liteRtLmReleaseRepository,
    tag: liteRtLmReleaseTag,
    pins: {for (final spec in liteRtLmBundleSpecs) spec.bundle: spec.sha256},
    archivePrefix: 'litert-lm-native-runtime',
    kind: _SourceKind.githubRelease,
  ),
];

Map<String, String>? _parseLocalSources(List<String> args) {
  final flags = {
    for (final check in _checks) check.flag,
    _openVinoArchiveFlag,
    _androidArchivesFlag,
    _stableDiffusionFp8PatchFlag,
  };
  final paths = <String, String>{};
  for (var index = 0; index < args.length; index += 2) {
    final flag = args[index];
    if (!flags.contains(flag) ||
        index + 1 >= args.length ||
        paths.containsKey(flag)) {
      return null;
    }
    paths[flag] = args[index + 1];
  }
  return paths;
}

/// Runs the check and returns its exit code, writing to [out] and [err]
/// (stdout and stderr by default).
///
/// [fetch] replaces digest metadata and patch reads. It receives the GitHub API token,
/// the first non-empty `GH_TOKEN` or `GITHUB_TOKEN` in [environment] (the
/// process environment by default), for the GitHub API read only.
/// [checkOpenVinoDownload] replaces the remote archive check in offline tests.
/// [checkAndroidDownload] replaces the Android archive check in offline tests.
///
/// Tests call this in-process: a child `dart run` re-bundles native assets
/// that the test VM holds open, which Windows refuses to overwrite.
Future<int> run(
  List<String> args, {
  StringSink? out,
  StringSink? err,
  Future<String> Function(Uri url, {String? token})? fetch,
  Future<String> Function(Uri url, String expectedSha256)?
  checkOpenVinoDownload,
  Future<void> Function(Uri url, String expectedSha256, String primaryLibrary)?
  checkAndroidDownload,
  Map<String, String>? environment,
}) async {
  out ??= stdout;
  err ??= stderr;
  final localSources = _parseLocalSources(args);
  if (localSources == null) {
    err.writeln(
      'Usage: dart run tool/testing/check_native_release_digests.dart '
      '${_checks.map((check) => '[${check.flag} <path>]').join(' ')} '
      '[$_openVinoArchiveFlag <path>] [$_androidArchivesFlag <directory>] '
      '[$_stableDiffusionFp8PatchFlag <path>]',
    );
    return 64;
  }
  environment ??= Platform.environment;
  final token = [environment['GH_TOKEN'], environment['GITHUB_TOKEN']]
      .firstWhere(
        (value) => value != null && value.isNotEmpty,
        orElse: () => null,
      );
  var readFailed = false;
  var mismatched = false;
  for (final check in _checks) {
    final label = '${check.repository} ${check.tag} ${check.sourceName}';
    final localPath = localSources[check.flag];
    final String text;
    final String source;
    try {
      if (localPath != null) {
        source = localPath;
        text = File(localPath).readAsStringSync();
      } else {
        final url = check.url;
        source = url.toString();
        text = await switch (check.kind) {
          _SourceKind.sha256Sums || _SourceKind.releaseManifest =>
            fetch?.call(url) ?? fetchSha256Sums(url),
          _SourceKind.githubRelease =>
            fetch?.call(url, token: token) ??
                fetchGitHubRelease(url, token: token),
        };
      }
    } on Exception catch (error) {
      err.writeln('Could not read $label: $error');
      readFailed = true;
      continue;
    }
    final problems = check.problems(text, source);
    if (problems.isEmpty) {
      final count = check.pins.isEmpty ? '' : ' (${check.pins.length} bundles)';
      out.writeln(
        '${check.pinName} matches ${check.tag} ${check.sourceName}$count.',
      );
      continue;
    }
    mismatched = true;
    err
      ..writeln(
        '${check.pinName} does not match ${check.tag} ${check.sourceName}:',
      )
      ..writeAll(problems.map((problem) => '  $problem\n'));
  }
  if (mismatched) {
    err.writeln(
      'Regenerate the pins with tool/native/sync_native_release_pins.py '
      'instead of editing them.',
    );
  }
  if (readFailed || mismatched) return 1;

  final androidArchivesPath = localSources[_androidArchivesFlag];
  for (final (check, primary) in [
    (_checks.first, 'libllamadart.so'),
    (
      _checks.firstWhere(
        (check) => check.repository == stableDiffusionReleaseRepository,
      ),
      'libstable-diffusion.so',
    ),
  ]) {
    for (final entry in check.pins.entries.where(
      (entry) => const {'android-arm64', 'android-x64'}.contains(entry.key),
    )) {
      final filename =
          '${check.archivePrefix}-${entry.key}-${check.tag}.tar.gz';
      final url = Uri.parse(
        'https://github.com/${check.repository}/releases/download/${check.tag}/$filename',
      );
      try {
        if (androidArchivesPath == null) {
          await (checkAndroidDownload ?? _checkAndroidDownload)(
            url,
            entry.value,
            primary,
          );
        } else {
          final bytes = await File.fromUri(
            Directory(androidArchivesPath).absolute.uri.resolve(filename),
          ).readAsBytes();
          verifyAndroidProbeArchive(bytes, entry.value, primary);
        }
        out.writeln('$filename passed the Android diagnostic ELF guard.');
      } on Exception catch (error) {
        err.writeln('Could not verify $filename: $error');
        return 1;
      } on StateError catch (error) {
        err.writeln('Could not verify $filename: ${error.message}');
        return 1;
      }
    }
  }

  for (final spec in llamaCppBackendSidecarSpecs) {
    if (spec.backend != 'openvino' || spec.bundle != 'linux-x64') continue;
    final filename = 'llamadart-native-${spec.archive}-$llamaCppTag.tar.gz';
    final url = Uri.parse(
      'https://github.com/$nativeReleaseRepository/releases/download/'
      '$llamaCppTag/$filename',
    );
    final localPath = localSources[_openVinoArchiveFlag];
    try {
      final libraryName = localPath == null
          ? await (checkOpenVinoDownload ?? _checkOpenVinoDownload)(
              url,
              spec.sha256,
            )
          : verifyOpenVinoArchive(
              await File(localPath).readAsBytes(),
              spec.sha256,
            );
      out.writeln(
        '$filename contains $libraryName, matching the OpenVINO inventory and diagnostics.',
      );
    } on Exception catch (error) {
      err.writeln('Could not verify $filename: $error');
      return 1;
    }
  }
  final fp8PatchUrl = stableDiffusionFp8PatchUrl();
  final fp8PatchPath = localSources[_stableDiffusionFp8PatchFlag];
  try {
    final patchText = fp8PatchPath == null
        ? await (fetch?.call(fp8PatchUrl) ?? fetchSha256Sums(fp8PatchUrl))
        : File(fp8PatchPath).readAsStringSync();
    verifyStableDiffusionFp8Patch(
      patchText,
      source: fp8PatchPath ?? fp8PatchUrl.toString(),
    );
    out.writeln(
      '$stableDiffusionReleaseTag carries $_stableDiffusionFp8PatchPath.',
    );
  } on Exception catch (error) {
    err.writeln(
      'Could not verify $stableDiffusionReleaseRepository '
      '$stableDiffusionReleaseTag $_stableDiffusionFp8PatchPath: $error',
    );
    return 1;
  }
  return 0;
}

Future<void> _checkAndroidDownload(
  Uri url,
  String expectedSha256,
  String primary,
) async {
  final bytes = await _fetchBytes(
    url,
    maxBytes: 256 * 1024 * 1024,
    timeout: const Duration(minutes: 2),
  );
  verifyAndroidProbeArchive(bytes, expectedSha256, primary);
}

Future<String> _checkOpenVinoDownload(Uri url, String expectedSha256) async =>
    verifyOpenVinoArchive(
      await _fetchBytes(
        url,
        maxBytes: _maxOpenVinoArchiveBytes,
        timeout: const Duration(seconds: 60),
      ),
      expectedSha256,
    );

Future<void> main(List<String> args) async {
  exitCode = await run(args);
}
