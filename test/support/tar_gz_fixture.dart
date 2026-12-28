import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// One tar entry, with header fields a test can falsify.
List<int> tarEntry(
  String name,
  List<int> content, {
  String type = '0',
  int? declaredSize,
  List<int>? sizeField,
  String prefix = '',
}) {
  final header = Uint8List(512);
  void put(int offset, List<int> bytes) => header.setAll(offset, bytes);
  String octal(int value, int width) =>
      value.toRadixString(8).padLeft(width, '0');

  put(0, utf8.encode(name));
  put(100, ascii.encode('${octal(420, 7)}\u0000'));
  put(
    124,
    sizeField ??
        ascii.encode('${octal(declaredSize ?? content.length, 11)}\u0000'),
  );
  put(136, ascii.encode('${octal(0, 11)}\u0000'));
  put(148, ascii.encode('        '));
  header[156] = type.codeUnitAt(0);
  put(257, ascii.encode('ustar\u000000'));
  put(345, utf8.encode(prefix));
  final checksum = header.fold<int>(0, (sum, byte) => sum + byte);
  put(148, ascii.encode('${octal(checksum, 6)}\u0000 '));
  return [
    ...header,
    ...content,
    ...Uint8List((512 - content.length % 512) % 512),
  ];
}

/// A gzipped tar of [entries], closed by [endBlocks] zero blocks.
List<int> tarGz(List<List<int>> entries, {int endBlocks = 2}) => gzip.encode([
  for (final entry in entries) ...entry,
  ...Uint8List(512 * endBlocks),
]);
