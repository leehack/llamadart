import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';

final identity = LlamaStateIdentity(
  runtimeBuild: 'native fixture',
  sessionFormatVersion: 43,
  contextConfigDigest: 'fixture layout',
  contextSize: 32,
);
const modelDigest =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const tokens = [42, 91];

Uint8List nativeState([List<int> promptTokens = tokens]) {
  final bytes = Uint8List(13 + 4 * promptTokens.length);
  final header = ByteData.sublistView(bytes);
  header.setUint32(0, 0x6767736e, Endian.little);
  header.setUint32(4, identity.sessionFormatVersion, Endian.little);
  header.setUint32(8, promptTokens.length, Endian.little);
  for (var i = 0; i < promptTokens.length; i++) {
    header.setInt32(12 + i * 4, promptTokens[i], Endian.little);
  }
  bytes.last = 123;
  return bytes;
}

void refreshChecksum(Uint8List bytes) {
  final checksum = sha256.convert(Uint8List.sublistView(bytes, 40)).bytes;
  bytes.setRange(8, 40, checksum);
}
