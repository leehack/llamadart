import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as path;

import 'hexagon_asset_manifest.dart';

/// The OpenVINO owner's schema-1 sidecar manifest.
const openVinoSidecarManifestFileName = 'llamadart-sidecar.json';

/// The private module loaded by the owner API.
const openVinoModuleFileName = 'libllamadart-openvino.so';

/// The owner API requires this configuration beside the module.
const openVinoPluginsXmlFileName = 'plugins.xml';

/// The complete payload installed under these exact filenames.
const openVinoRequiredFileNames = {
  openVinoModuleFileName,
  'libopenvino.so.2650',
  'libopenvino_intel_npu_plugin.so',
  'libopenvino_intel_npu_compiler_loader.so',
  'libopenvino_intel_npu_vm_runtime.so',
  'libtbb.so.12',
  'libOpenCL.so.1',
  openVinoPluginsXmlFileName,
};

/// Destination for redistribution notices, relative to the consumer workspace.
const openVinoNoticesDestinationSegments = [
  '.dart_tool',
  'llamadart',
  'licenses',
  'openvino',
];

const _noticeDirectories = {'licenses', 'licenses/openvino'};
final _sha256Pattern = RegExp(r'^[a-f0-9]{64}$');
final _basenamePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');

/// A rejected OpenVINO sidecar manifest, payload or archive.
final class OpenVinoSidecarManifestException implements Exception {
  /// Describes the failure without including untrusted archive or JSON text.
  const OpenVinoSidecarManifestException(this.message);

  /// The reason the sidecar is unusable.
  final String message;

  @override
  String toString() => message;
}

/// A runtime payload entry with its expected content and redistribution terms.
typedef OpenVinoSidecarFileEntry = ({
  String name,
  String role,
  String sha256,
  int size,
  String license,
});

/// Validated metadata for the bundle's file and notice inventory.
final class OpenVinoSidecarManifest {
  OpenVinoSidecarManifest._(this.files, this.notices);

  /// The exact runtime payload.
  final List<OpenVinoSidecarFileEntry> files;

  /// Notice paths relative to the sidecar root, with optional SHA-256 digests.
  final Map<String, String?> notices;

  /// Parses schema 1. The native owner checks build identity when it loads.
  static OpenVinoSidecarManifest parse(String rawJson) {
    final Object? object;
    try {
      object = jsonDecode(rawJson);
    } on FormatException {
      _reject('llamadart-sidecar.json must be valid JSON.');
    }
    if (object is! Map<String, Object?>) {
      _reject('llamadart-sidecar.json must be a JSON object.');
    }
    const expected = {
      'schema': 1,
      'bundle': 'linux-x64',
      'backend': 'openvino',
      'module': openVinoModuleFileName,
      'owner_api_version': 1,
      'shim_abi': 1,
    };
    for (final MapEntry(:key, :value) in expected.entries) {
      if (object[key] != value ||
          object[key].runtimeType != value.runtimeType) {
        _reject('llamadart-sidecar.json expects $key to be $value.');
      }
    }
    for (final field in ['build_identity', 'llama_cpp_commit', 'glibc_floor']) {
      if (!_nonEmpty(object[field])) {
        _reject('llamadart-sidecar.json requires $field.');
      }
    }
    final api = object['ggml_backend_api_version'];
    if (api is! int || api <= 0) {
      _reject(
        'llamadart-sidecar.json requires a positive ggml_backend_api_version.',
      );
    }
    final sdk = object['openvino'];
    if (sdk is! Map<String, Object?> ||
        !_nonEmpty(sdk['version']) ||
        !_validDigest(sdk['archive_sha256'])) {
      _reject(
        'llamadart-sidecar.json requires the OpenVINO SDK version and archive SHA-256.',
      );
    }
    final devices = object['devices'];
    if (devices is! List<Object?> || !devices.contains('NPU')) {
      _reject('llamadart-sidecar.json must list the NPU device.');
    }

    final entries = object['files'];
    if (entries is! List<Object?>) {
      _reject('llamadart-sidecar.json requires a files list.');
    }
    final files = <OpenVinoSidecarFileEntry>[];
    final missing = {...openVinoRequiredFileNames};
    for (final entry in entries) {
      if (entry case {
        'name': final String name,
        'role': final String role,
        'sha256': final String digest,
        'size': final int size,
        'license': final String license,
      } when missing.remove(name)) {
        final expectedRole = switch (name) {
          openVinoModuleFileName => 'module',
          openVinoPluginsXmlFileName => 'config',
          _ => 'runtime',
        };
        if (role != expectedRole ||
            !_validDigest(digest) ||
            size < 0 ||
            !_nonEmpty(license)) {
          _reject('llamadart-sidecar.json has invalid metadata for $name.');
        }
        files.add((
          name: name,
          role: role,
          sha256: digest,
          size: size,
          license: license,
        ));
      } else {
        _reject(
          'llamadart-sidecar.json lists an invalid, unlisted or duplicate runtime file.',
        );
      }
    }
    if (missing.isNotEmpty) {
      _reject('llamadart-sidecar.json does not list ${missing.join(', ')}.');
    }

    final notices = <String, String?>{};
    final noticeKeys = <String>{};
    final noticeEntries = object['notices'];
    if (noticeEntries is! List<Object?> || noticeEntries.isEmpty) {
      _reject('llamadart-sidecar.json requires a non-empty notices list.');
    }
    for (final entry in noticeEntries) {
      final (name, digest) = switch (entry) {
        final String name => (name, null),
        {'path': final String name, 'sha256': final String digest}
            when _validDigest(digest) =>
          (name, digest),
        _ => _reject('llamadart-sidecar.json has invalid notice metadata.'),
      };
      if (!_noticeDirectories.contains(path.posix.dirname(name)) ||
          !_basenamePattern.hasMatch(path.posix.basename(name)) ||
          name != path.posix.normalize(name) ||
          !noticeKeys.add(name.toLowerCase())) {
        _reject(
          'llamadart-sidecar.json lists an unsafe or duplicate notice path.',
        );
      }
      notices[name] = digest;
    }
    return OpenVinoSidecarManifest._(
      List.unmodifiable(files),
      Map.unmodifiable(notices),
    );
  }
}

/// Verified sources for the emitted payload and redistribution notices.
typedef OpenVinoVerifiedSidecar = ({
  OpenVinoSidecarManifest manifest,
  String sidecarDir,
  List<String> verifiedFilePaths,
  Map<String, String> verifiedNoticePaths,
});

/// Checks manifest hashes, physical file types and the installed layout.
///
/// A combined local bundle may have extra core files outside the sidecar's
/// payload and notice tree.
OpenVinoVerifiedSidecar verifyOpenVinoSidecarDirectorySync({
  required String sidecarDir,
  bool includesCore = false,
}) {
  if (FileSystemEntity.typeSync(sidecarDir, followLinks: false) !=
      FileSystemEntityType.directory) {
    _reject('Expected a regular OpenVINO sidecar directory.');
  }

  final manifestFile = _regularFile(
    sidecarDir,
    openVinoSidecarManifestFileName,
  );
  final OpenVinoSidecarManifest manifest;
  try {
    manifest = OpenVinoSidecarManifest.parse(manifestFile.readAsStringSync());
  } on FormatException {
    _reject('llamadart-sidecar.json must contain UTF-8 text.');
  }
  for (final entity in Directory(sidecarDir).listSync(followLinks: false)) {
    final name = path.basename(entity.path);
    if (_forbiddenRuntimeName(name)) {
      _reject('The directory contains a forbidden OpenVINO runtime entry.');
    }
    if (!includesCore &&
        name != 'licenses' &&
        name != openVinoSidecarManifestFileName &&
        !openVinoRequiredFileNames.contains(name)) {
      _reject('The directory contains an unlisted OpenVINO sidecar entry.');
    }
  }
  for (final dir in _noticeDirectories) {
    final fullPath = _localPath(sidecarDir, dir);
    final type = FileSystemEntity.typeSync(fullPath, followLinks: false);
    if (type == FileSystemEntityType.notFound &&
        !manifest.notices.keys.any((name) => name.startsWith('$dir/'))) {
      continue;
    }
    if (type != FileSystemEntityType.directory) {
      _reject('Expected the OpenVINO $dir notice directory.');
    }
    for (final entity in Directory(fullPath).listSync(followLinks: false)) {
      final name = '$dir/${path.basename(entity.path)}';
      if (!_noticeDirectories.contains(name) &&
          !manifest.notices.containsKey(name)) {
        _reject('The directory contains an unlisted OpenVINO notice.');
      }
    }
  }
  final verifiedFiles = <String>[];
  for (final entry in manifest.files) {
    final file = _regularFile(sidecarDir, entry.name);
    if (file.lengthSync() != entry.size) {
      _reject(
        '${entry.name} does not match the size in llamadart-sidecar.json.',
      );
    }
    _verifyDigest(file, entry.sha256, entry.name);
    verifiedFiles.add(file.path);
  }
  final verifiedNotices = <String, String>{};
  for (final MapEntry(:key, :value) in manifest.notices.entries) {
    final file = _regularFile(sidecarDir, key);
    if (value != null) {
      _verifyDigest(file, value, key);
    }
    verifiedNotices[key] = file.path;
  }
  return (
    manifest: manifest,
    sidecarDir: sidecarDir,
    verifiedFilePaths: verifiedFiles,
    verifiedNoticePaths: verifiedNotices,
  );
}

/// Reads the original tar headers before the shared extractor can collapse
/// duplicate entries or materialize symlinks. Returns only permitted files.
Map<String, List<int>> readOpenVinoSidecarTar({
  required List<int> tarBytes,
  bool includesCore = false,
}) {
  final input = InputMemoryStream(tarBytes);
  final files = <String, List<int>>{};
  final seen = <String>{};
  while (input.length >= 512) {
    final header = input.subset(length: 512).toUint8List();
    if (header.every((byte) => byte == 0)) {
      if (input.length < 1024 || input.toUint8List().any((byte) => byte != 0)) {
        _reject('The OpenVINO archive has an invalid tar terminator.');
      }
      break;
    }
    const permittedTypes = {
      '\u0000',
      TarFile.normalFile,
      TarFile.hardLink,
      TarFile.symbolicLink,
      TarFile.charSpec,
      TarFile.blockSpec,
      TarFile.directory,
      TarFile.fifo,
    };
    if (!permittedTypes.contains(String.fromCharCode(header[156]))) {
      _reject('Unsupported tar entry type in the OpenVINO archive.');
    }
    final entryStart = input.position;
    final TarFile entry;
    final String originalName;
    try {
      final filename = _tarHeaderText(header, 0, 100);
      final prefix = _tarHeaderText(header, 257, 6) == 'ustar'
          ? _tarHeaderText(header, 345, 155)
          : '';
      originalName = prefix.isEmpty ? filename : '$prefix/$filename';
      entry = TarFile.read(input, encoding: utf8);
    } on Exception {
      _reject('The OpenVINO archive has an invalid tar entry.');
    } on RangeError {
      _reject('The OpenVINO archive has an invalid tar entry.');
    }
    final paddedSize = ((entry.fileSize + 511) ~/ 512) * 512;
    var checksum = 0;
    for (var i = 0; i < header.length; i++) {
      checksum += i >= 148 && i < 156 ? 32 : header[i];
    }
    if (checksum != entry.checksum ||
        originalName != entry.filename ||
        entry.fileSize < 0 ||
        input.position != entryStart + 512 + paddedSize) {
      _reject('The OpenVINO archive has a corrupt or truncated tar entry.');
    }

    final directory = entry.typeFlag == TarFile.directory;
    final regular =
        entry.typeFlag == TarFile.normalFile || entry.typeFlag.isEmpty;
    final name = directory && originalName.endsWith('/')
        ? originalName.substring(0, originalName.length - 1)
        : originalName;
    if (name.isEmpty ||
        name.startsWith('/') ||
        name.contains(r'\') ||
        name.contains('\u0000') ||
        name.contains(':') ||
        name.split('/').contains('..')) {
      _reject('The OpenVINO archive contains an unsafe tar path.');
    }
    final normalized = path.posix.normalize(name);
    final sidecarPath =
        normalized == openVinoSidecarManifestFileName ||
        openVinoRequiredFileNames.contains(normalized) ||
        normalized == 'licenses' ||
        normalized.startsWith('licenses/');
    if (includesCore && !sidecarPath) {
      if (_forbiddenRuntimeName(normalized.split('/').first) ||
          !(regular ||
              directory ||
              entry.typeFlag == TarFile.symbolicLink ||
              entry.typeFlag == TarFile.hardLink)) {
        _reject(
          'The local archive contains a forbidden OpenVINO layout or tar entry.',
        );
      }
      continue;
    }
    if (name != normalized) {
      _reject('The OpenVINO archive contains an unsafe tar path.');
    }
    if (!seen.add(name.toLowerCase())) {
      _reject('The OpenVINO archive contains a duplicate tar path.');
    }
    if (_noticeDirectories.contains(name)) {
      if (!directory || entry.fileSize != 0) {
        _reject('Expected a directory entry for OpenVINO notices.');
      }
      continue;
    }
    if (!sidecarPath) {
      _reject('The OpenVINO archive contains an unlisted tar entry.');
    }
    if (!regular) {
      _reject('Expected a regular file in the OpenVINO archive.');
    }
    files[name] = entry.contentBytes ?? const [];
  }
  if (input.length < 1024) {
    _reject('The OpenVINO archive has no complete tar terminator.');
  }

  final manifestBytes = files[openVinoSidecarManifestFileName];
  if (manifestBytes == null) {
    _reject('The OpenVINO archive is missing llamadart-sidecar.json.');
  }
  final OpenVinoSidecarManifest manifest;
  try {
    manifest = OpenVinoSidecarManifest.parse(utf8.decode(manifestBytes));
  } on FormatException {
    _reject('llamadart-sidecar.json must contain UTF-8 text.');
  }
  final allowed = {
    openVinoSidecarManifestFileName,
    ...openVinoRequiredFileNames,
    ...manifest.notices.keys,
  };
  if (files.keys.any((name) => !allowed.contains(name))) {
    _reject('The OpenVINO archive contains an unlisted notice.');
  }
  if (allowed.any((name) => !files.containsKey(name))) {
    _reject(
      'The OpenVINO archive is missing ${allowed.where((name) => !files.containsKey(name)).join(', ')}.',
    );
  }
  return files;
}

String _tarHeaderText(List<int> header, int start, int length) {
  final bytes = header.sublist(start, start + length);
  final end = bytes.indexOf(0);
  if (end < 0) return utf8.decode(bytes);
  if (bytes.skip(end).any((byte) => byte != 0)) {
    _reject('The OpenVINO archive has a malformed tar name.');
  }
  return utf8.decode(bytes.sublist(0, end));
}

String _localPath(String root, String name) =>
    path.joinAll([root, ...name.split('/')]);

File _regularFile(String root, String name) {
  final fullPath = _localPath(root, name);
  if (FileSystemEntity.typeSync(fullPath, followLinks: false) !=
      FileSystemEntityType.file) {
    _reject('Expected a regular file for OpenVINO $name.');
  }
  return File(fullPath);
}

void _verifyDigest(File file, String digest, String name) {
  if (fileSha256Sync(file) != digest) {
    _reject('$name does not match the SHA-256 in llamadart-sidecar.json.');
  }
}

bool _forbiddenRuntimeName(String name) {
  final lower = name.toLowerCase();
  return lower.startsWith('openvino-') ||
      lower == 'glibc-hwcaps' ||
      lower.startsWith('libggml-openvino') ||
      ((lower.startsWith('libllamadart-openvino') ||
              lower.startsWith('libopenvino')) &&
          !openVinoRequiredFileNames.contains(name));
}

bool _nonEmpty(Object? text) => text is String && text.trim().isNotEmpty;
bool _validDigest(Object? text) =>
    text is String && _sha256Pattern.hasMatch(text);

Never _reject(String message) =>
    throw OpenVinoSidecarManifestException(message);
