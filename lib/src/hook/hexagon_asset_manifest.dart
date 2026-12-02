import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

/// File name of the signed/hashed Hexagon DSP asset manifest.
const String hexagonAssetManifestFileName = 'hexagon-assets.json';

/// File name of the Hexagon notices file required beside the manifest.
const String hexagonNoticesFileName = 'HEXAGON-NOTICES.txt';

/// Host AArch64 ggml backend shared library for Qualcomm Hexagon HTP.
const String hexagonHostLibraryFileName = 'libggml-hexagon.so';

/// Primary runtime library whose identity and hash bind the Hexagon bundle.
const String hexagonPrimaryLibraryFileName = 'libllamadart.so';

/// Bundle-relative POSIX directory holding Hexagon ELF32 DSP skeletons.
const String hexagonDspAssetSubdirectory = 'assets/hexagon';

final RegExp _hexagonSkeletonPattern = RegExp(
  r'^libggml-htp-v\d+\.so$',
  caseSensitive: false,
);
final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');

/// Whether [baseName] names a Hexagon ELF32 DSP skeleton (`libggml-htp-v*.so`).
bool isHexagonDspSkeletonName(String baseName) =>
    _hexagonSkeletonPattern.hasMatch(baseName);

/// Whether [filePath] under [rootDir] belongs to Hexagon DSP assets rather than
/// AArch64 host dynamic libraries emitted as `CodeAsset`s.
bool isHexagonDspAssetPath(String rootDir, String filePath) {
  final baseName = path.basename(filePath);
  if (isHexagonDspSkeletonName(baseName)) {
    return true;
  }
  final relative = path.relative(
    path.absolute(filePath),
    from: path.absolute(rootDir),
  );
  final posixRelative = relative.replaceAll('\\', '/');
  return posixRelative == hexagonDspAssetSubdirectory ||
      posixRelative.startsWith('$hexagonDspAssetSubdirectory/');
}

/// Thrown when `hexagon-assets.json` or its referenced files fail validation.
final class HexagonAssetManifestException implements Exception {
  /// Creates a manifest validation exception with an actionable [message].
  const HexagonAssetManifestException(this.message);

  /// Safe, actionable failure description.
  final String message;

  @override
  String toString() => 'HexagonAssetManifestException: $message';
}

/// Parsed and schema-validated `hexagon-assets.json` manifest.
final class HexagonAssetManifest {
  /// Creates an immutable Hexagon asset manifest.
  HexagonAssetManifest({
    required List<String> ownerBuildIdentity,
    required this.toolchainImage,
    required this.androidNdk,
    required this.hexagonSdk,
    required Map<String, String> files,
  }) : ownerBuildIdentity = List.unmodifiable(ownerBuildIdentity),
       files = Map.unmodifiable(files);

  /// Admissible `llama_dart_build_identity()` strings for this bundle.
  final List<String> ownerBuildIdentity;

  /// Toolchain container digest recorded by the owner build.
  final String toolchainImage;

  /// Android NDK version recorded by the owner build.
  final String androidNdk;

  /// Qualcomm Hexagon SDK version recorded by the owner build.
  final String hexagonSdk;

  /// Normalized relative POSIX file paths mapped to lowercase 64-hex SHA-256.
  final Map<String, String> files;

  /// Verified skeleton basenames (`libggml-htp-v<arch>.so`) mapped to SHA-256.
  Map<String, String> get skeletonDigests {
    final prefix = '$hexagonDspAssetSubdirectory/';
    final result = <String, String>{};
    for (final MapEntry(:key, :value) in files.entries) {
      if (!key.startsWith(prefix)) continue;
      final rest = key.substring(prefix.length);
      if (rest.contains('/') || !isHexagonDspSkeletonName(rest)) continue;
      result[rest] = value;
    }
    return Map.unmodifiable(result);
  }

  /// Parses [rawJson] as a `hexagon-assets.json` object and checks invariants.
  static HexagonAssetManifest parse(
    String rawJson, {
    String source = hexagonAssetManifestFileName,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(rawJson);
    } on FormatException {
      throw HexagonAssetManifestException(
        '$source is not valid JSON for a Hexagon asset manifest.',
      );
    }
    if (decoded is! Map<Object?, Object?>) {
      throw HexagonAssetManifestException(
        '$source must decode to a JSON object.',
      );
    }
    final map = decoded;

    final rawIdentities = map['owner_build_identity'];
    if (rawIdentities is! List<Object?> || rawIdentities.isEmpty) {
      throw HexagonAssetManifestException(
        '$source requires a non-empty owner_build_identity string array.',
      );
    }
    final identities = <String>[];
    for (final entry in rawIdentities) {
      if (entry is! String || entry.trim().isEmpty) {
        throw HexagonAssetManifestException(
          '$source contains an invalid empty owner_build_identity entry.',
        );
      }
      identities.add(entry);
    }

    String requireNonEmptyString(String key) {
      final value = map[key];
      if (value is! String || value.trim().isEmpty) {
        throw HexagonAssetManifestException(
          '$source requires a non-empty string field "$key".',
        );
      }
      return value;
    }

    final toolchainImage = requireNonEmptyString('toolchain_image');
    final androidNdk = requireNonEmptyString('android_ndk');
    final hexagonSdk = requireNonEmptyString('hexagon_sdk');

    final rawFiles = map['files'];
    if (rawFiles is! Map<Object?, Object?> || rawFiles.isEmpty) {
      throw HexagonAssetManifestException(
        '$source requires a non-empty files digest map.',
      );
    }

    final files = <String, String>{};
    for (final MapEntry(:key, :value) in rawFiles.entries) {
      if (key is! String || !_isSafeRelativePosixPath(key)) {
        throw HexagonAssetManifestException(
          '$source contains an unsafe or non-relative file path key.',
        );
      }
      if (value is! String || !_sha256HexPattern.hasMatch(value)) {
        throw HexagonAssetManifestException(
          '$source must list a lowercase 64-hex SHA-256 digest for $key.',
        );
      }
      files[key] = value;
    }

    for (final requiredKey in const [
      hexagonHostLibraryFileName,
      hexagonPrimaryLibraryFileName,
      hexagonNoticesFileName,
    ]) {
      if (!files.containsKey(requiredKey)) {
        throw HexagonAssetManifestException(
          '$source is missing required Hexagon bundle entry "$requiredKey".',
        );
      }
    }

    final parsed = HexagonAssetManifest(
      ownerBuildIdentity: identities,
      toolchainImage: toolchainImage,
      androidNdk: androidNdk,
      hexagonSdk: hexagonSdk,
      files: files,
    );
    if (parsed.skeletonDigests.isEmpty) {
      throw HexagonAssetManifestException(
        '$source lists no DSP skeleton under '
        '$hexagonDspAssetSubdirectory/libggml-htp-v*.so.',
      );
    }
    return parsed;
  }
}

/// Verified Hexagon bundle contents produced by
/// [verifyHexagonBundleDirectorySync].
final class HexagonVerifiedBundle {
  /// Creates a verified Hexagon bundle summary.
  HexagonVerifiedBundle({
    required this.manifest,
    required this.dspAssetDirectory,
    required List<String> verifiedSkeletons,
  }) : verifiedSkeletons = List.unmodifiable(verifiedSkeletons);

  /// Parsed and verified `hexagon-assets.json`.
  final HexagonAssetManifest manifest;

  /// Verified `assets/hexagon` directory inside the bundle.
  final String dspAssetDirectory;

  /// Sorted verified DSP skeleton basenames (`libggml-htp-v*.so`).
  final List<String> verifiedSkeletons;
}

/// Computes lowercase SHA-256 synchronously by streaming 64 KiB chunks.
String fileSha256Sync(File file) {
  final output = _SingleDigestSink();
  final input = sha256.startChunkedConversion(output);
  final handle = file.openSync();
  try {
    final buffer = List<int>.filled(64 * 1024, 0);
    while (true) {
      final read = handle.readIntoSync(buffer);
      if (read <= 0) break;
      input.add(read == buffer.length ? buffer : buffer.sublist(0, read));
    }
    input.close();
  } finally {
    handle.closeSync();
  }
  return output.digest.toString();
}

/// Verifies a local or extracted sidecar Hexagon bundle directory against
/// `hexagon-assets.json`.
HexagonVerifiedBundle verifyHexagonBundleDirectorySync({
  required String bundleDir,
  String? primaryLibraryPath,
  String? manifestPath,
}) {
  final dirType = FileSystemEntity.typeSync(bundleDir, followLinks: false);
  if (dirType != FileSystemEntityType.directory) {
    throw HexagonAssetManifestException(
      'Hexagon bundle directory is missing or not a regular directory.',
    );
  }

  final resolvedManifestPath =
      manifestPath ?? path.join(bundleDir, hexagonAssetManifestFileName);
  _requireRegularNonSymlinkFile(
    resolvedManifestPath,
    label: hexagonAssetManifestFileName,
  );
  final manifest = HexagonAssetManifest.parse(
    File(resolvedManifestPath).readAsStringSync(),
  );

  _verifyFileDigest(
    filePath: path.join(bundleDir, hexagonHostLibraryFileName),
    expectedDigest: manifest.files[hexagonHostLibraryFileName]!,
    label: hexagonHostLibraryFileName,
  );
  _verifyFileDigest(
    filePath: path.join(bundleDir, hexagonNoticesFileName),
    expectedDigest: manifest.files[hexagonNoticesFileName]!,
    label: hexagonNoticesFileName,
  );
  _verifyFileDigest(
    filePath:
        primaryLibraryPath ??
        path.join(bundleDir, hexagonPrimaryLibraryFileName),
    expectedDigest: manifest.files[hexagonPrimaryLibraryFileName]!,
    label: hexagonPrimaryLibraryFileName,
  );

  final dspDirPath = path.join(bundleDir, 'assets', 'hexagon');
  final dspDirType = FileSystemEntity.typeSync(dspDirPath, followLinks: false);
  if (dspDirType != FileSystemEntityType.directory) {
    throw HexagonAssetManifestException(
      'Hexagon DSP directory $hexagonDspAssetSubdirectory is missing or invalid.',
    );
  }

  final expectedSkeletons = manifest.skeletonDigests;
  final actualFiles = <String, File>{};
  for (final entity in Directory(dspDirPath).listSync(followLinks: false)) {
    final baseName = path.basename(entity.path);
    final entityType = FileSystemEntity.typeSync(
      entity.path,
      followLinks: false,
    );
    if (entityType != FileSystemEntityType.file || entity is! File) {
      throw HexagonAssetManifestException(
        'Hexagon DSP entry $baseName must be a regular non-symlink file.',
      );
    }
    if (!expectedSkeletons.containsKey(baseName)) {
      throw HexagonAssetManifestException(
        'Hexagon DSP directory contains unlisted file "$baseName".',
      );
    }
    actualFiles[baseName] = entity;
  }

  for (final MapEntry(:key, :value) in expectedSkeletons.entries) {
    final file = actualFiles[key];
    if (file == null) {
      throw HexagonAssetManifestException(
        'Hexagon DSP directory is missing manifest skeleton "$key".',
      );
    }
    _verifyFileDigest(filePath: file.path, expectedDigest: value, label: key);
  }

  final verifiedNames = actualFiles.keys.toList()..sort();
  return HexagonVerifiedBundle(
    manifest: manifest,
    dspAssetDirectory: dspDirPath,
    verifiedSkeletons: verifiedNames,
  );
}

void _verifyFileDigest({
  required String filePath,
  required String expectedDigest,
  required String label,
}) {
  _requireRegularNonSymlinkFile(filePath, label: label);
  final actualDigest = fileSha256Sync(File(filePath));
  if (actualDigest != expectedDigest) {
    throw HexagonAssetManifestException(
      'SHA-256 mismatch for Hexagon bundle file "$label".',
    );
  }
}

void _requireRegularNonSymlinkFile(String filePath, {required String label}) {
  final type = FileSystemEntity.typeSync(filePath, followLinks: false);
  if (type != FileSystemEntityType.file) {
    throw HexagonAssetManifestException(
      'Required Hexagon file "$label" is missing or not a regular file.',
    );
  }
}

bool _isSafeRelativePosixPath(String key) {
  if (key.isEmpty ||
      key.startsWith('/') ||
      key.endsWith('/') ||
      key.contains('\\') ||
      key.contains('\x00')) {
    return false;
  }
  final segments = key.split('/');
  for (final segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      return false;
    }
  }
  return true;
}

final class _SingleDigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest =>
      _digest ??
      (throw StateError('SHA-256 conversion closed without digest.'));

  @override
  void add(Digest data) => _digest = data;

  @override
  void close() {}
}
