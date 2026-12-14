import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'image_evidence.dart';
import 'image_settings_evidence.dart';

const _marker = 'LLAMADART_IMAGE_V1 ';
const _chunkSize = 480;
const _maxReceiptBytes = 128 * 1024;
const _fileName = 'ddp-image-evidence.log';

List<Object?> _imageDigests(Map<String, dynamic> receipt) {
  if (receipt['scenario'] == imageSettingsScenario) {
    return [
      for (final load in (receipt['loads'] as List).cast<Map>())
        if (load['status'] == 'ok')
          for (final image in (load['generations'] as List).cast<Map>())
            image['sha256'],
    ];
  }
  final artifacts = receipt['artifacts'] as Map;
  return [
    for (final name in [
      'image_generation_e2e.png',
      'image_generation_screen.png',
    ])
      (artifacts[name] as Map)['sha256'],
  ];
}

/// Writes the already-verified receipt for XCTest to forward through NSLog.
/// Small chunks keep the provider's unified log from truncating a receipt.
Future<void> writeImageLogEvidence(
  Directory directory,
  Map<String, dynamic> receipt,
) async {
  final bytes = utf8.encode(jsonEncode(receipt));
  if (bytes.length > _maxReceiptBytes) {
    throw const FormatException('Image log receipt exceeds size limit');
  }
  final encoded = base64Encode(bytes);
  final digests = _imageDigests(receipt);
  final records = [
    '${_marker}BEGIN',
    for (var i = 0; i < encoded.length; i += _chunkSize)
      '${_marker}RECEIPT ${i ~/ _chunkSize} '
          '${encoded.substring(i, (i + _chunkSize).clamp(0, encoded.length))}',
    for (final (index, digest) in digests.indexed)
      '${_marker}IMAGE $index $digest',
    '${_marker}ALL_STEPS_DONE ${sha256.convert(bytes)}',
  ];
  await File(
    p.join(directory.path, _fileName),
  ).writeAsString('${records.join('\n')}\n', flush: true);
}

/// Checks one complete transcript, including its ordered per-image SHA-256
/// records and process-footprint samples. The caller binds it to the bundle.
Map<String, dynamic> readImageLogEvidence(Iterable<String> lines) {
  final receipt = StringBuffer();
  final digests = <String>[];
  var chunks = 0;
  var started = false;
  String? receiptHash;
  for (final line in lines) {
    final marker = line.indexOf(_marker);
    if (marker < 0) continue;
    final fields = line.substring(marker + _marker.length).split(' ');
    if (receiptHash != null || (fields.first != 'BEGIN' && !started)) {
      throw const FormatException('Unexpected image log record');
    }
    switch (fields) {
      case ['BEGIN'] when !started:
        started = true;
      case ['RECEIPT', final index, final encoded]
          when digests.isEmpty &&
              index == '$chunks' &&
              encoded.isNotEmpty &&
              encoded.length <= _chunkSize &&
              receipt.length + encoded.length <=
                  (_maxReceiptBytes + 2) ~/ 3 * 4:
        receipt.write(encoded);
        chunks++;
      case ['IMAGE', final index, final digest] when chunks != 0:
        if (index != '${digests.length}' ||
            !isImageSha256(digest) ||
            digests.length >= 128) {
          throw const FormatException('Invalid logged image digest');
        }
        digests.add(digest);
      case ['ALL_STEPS_DONE', final hash] when isImageSha256(hash):
        receiptHash = hash;
      default:
        throw const FormatException('Malformed image log record');
    }
  }
  if (receiptHash == null) {
    throw const FormatException('Image log missing ALL_STEPS_DONE');
  }
  final bytes = base64Decode(receipt.toString());
  if (bytes.isEmpty ||
      bytes.length > _maxReceiptBytes ||
      sha256.convert(bytes).toString() != receiptHash) {
    throw const FormatException('Image log receipt digest mismatch');
  }
  final manifest = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  if (manifest['os'] != 'ios') {
    throw const FormatException('Image log lacks iOS identity');
  }
  final expected = _imageDigests(manifest);
  if (expected.isEmpty || digests.length != expected.length) {
    throw const FormatException('Logged image count mismatch');
  }
  for (final (index, digest) in digests.indexed) {
    if (digest != expected[index]) {
      throw const FormatException('Logged image digest mismatch');
    }
  }
  final readings = manifest['scenario'] == imageSettingsScenario
      ? [
          for (final load in (manifest['loads'] as List).cast<Map>())
            load['memory'],
        ]
      : [manifest['memory']];
  if (readings.any(
    (memory) =>
        memory is! Map ||
        memory['source'] is! String ||
        !(memory['source'] as String).contains('phys_footprint') ||
        [
          'baseline_bytes',
          'sampled_peak_bytes',
          'peak_bytes',
          'end_bytes',
          'samples',
        ].any((field) => memory[field] is! int || (memory[field] as int) <= 0),
  )) {
    throw const FormatException('Image log lacks process memory samples');
  }
  return manifest;
}
