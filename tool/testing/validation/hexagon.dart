import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:llamadart/src/hook/hexagon_asset_manifest.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:path/path.dart' as p;

final androidHexagonSidecar = llamaCppBackendSidecarSpecs.singleWhere(
  (spec) => spec.bundle == 'android-arm64' && spec.backend == 'hexagon',
);

String get androidHexagonArchiveName =>
    'llamadart-native-${androidHexagonSidecar.archive}-$llamaCppTag.tar.gz';

void main(List<String> args) {
  final replace = args.length == 3 && args.last == '--replace';
  if (args.length != 2 && !replace) {
    stderr.writeln(
      'Usage: dart run tool/testing/validation/hexagon.dart '
      '<sidecar.tar.gz> <staging-directory> [--replace]',
    );
    exitCode = 64;
    return;
  }
  stageAndroidHexagonArchive(
    File(args[0]),
    Directory(args[1]),
    expectedSha256: androidHexagonSidecar.sha256,
    replace: replace,
  );
  stdout.writeln(
    'Verified $llamaCppTag Hexagon archive ${androidHexagonSidecar.sha256}',
  );
}

void stageAndroidHexagonArchive(
  File archive,
  Directory stage, {
  required String expectedSha256,
  required bool replace,
}) {
  final bytes = archive.readAsBytesSync();
  if (sha256.convert(bytes).toString() != expectedSha256) {
    throw const FormatException(
      'Hexagon archive does not match the release pin',
    );
  }
  final files = <String, List<int>>{};
  for (final entry in TarDecoder().decodeBytes(
    gzip.decode(bytes),
    verify: true,
  )) {
    if (!entry.isFile ||
        entry.isSymbolicLink ||
        files.containsKey(entry.name)) {
      throw FormatException('Unexpected Hexagon archive entry: ${entry.name}');
    }
    files[entry.name] = entry.content;
  }
  final manifestBytes = files[hexagonAssetManifestFileName]!;
  final manifest = HexagonAssetManifest.parse(
    String.fromCharCodes(manifestBytes),
  );
  for (final entry in manifest.files.entries) {
    if (entry.key == hexagonPrimaryLibraryFileName) continue;
    final payload = files[entry.key];
    if (payload == null || sha256.convert(payload).toString() != entry.value) {
      throw FormatException('Hexagon payload digest mismatch: ${entry.key}');
    }
  }
  final stageType = FileSystemEntity.typeSync(stage.path, followLinks: false);
  if (stageType != FileSystemEntityType.notFound) {
    if (!replace || stageType != FileSystemEntityType.directory) {
      throw FileSystemException(
        'Cannot replace the Hexagon staging directory',
        stage.path,
      );
    }
    if (p.isWithin(
      stage.resolveSymbolicLinksSync(),
      archive.resolveSymbolicLinksSync(),
    )) {
      throw FileSystemException(
        'The Hexagon archive must be outside the staging directory',
        stage.path,
      );
    }
    stage.deleteSync(recursive: true);
  }
  final assets = Directory(p.join(stage.path, 'assets', 'llamadart_hexagon'));
  final libraries = Directory(p.join(stage.path, 'jniLibs', 'arm64-v8a'));
  assets.createSync(recursive: true);
  libraries.createSync(recursive: true);
  File(
    p.join(libraries.path, hexagonHostLibraryFileName),
  ).writeAsBytesSync(files[hexagonHostLibraryFileName]!);
  for (final name in [
    hexagonAssetManifestFileName,
    hexagonNoticesFileName,
    for (final skeleton in manifest.skeletonDigests.keys)
      '$hexagonDspAssetSubdirectory/$skeleton',
  ]) {
    File(p.join(assets.path, p.basename(name))).writeAsBytesSync(files[name]!);
  }
}
