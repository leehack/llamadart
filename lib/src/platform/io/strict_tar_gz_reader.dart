import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

/// Size and SHA-256 of one file [extractFlatTarGz] wrote.
typedef ExtractedFile = ({int size, String sha256});

/// Most bytes of file content [extractFlatTarGz] writes by default.
const int maxTarContentBytes = 4 * 1024 * 1024 * 1024;

const int _blockBytes = 512;
// Tar pads to its record size, 10 KiB by default.
const int _maxEndBytes = 64 * 1024;
const int _gzipFrameBytes = 18;

/// Streams the gzipped tar [archive] into the existing directory
/// [destination], which must hold none of [expectedNames].
///
/// The archive must be a single gzip member with its trailer, and hold each of [expectedNames] once as a regular file at its
/// top level, optionally after a `./`, and nothing else but the `./` directory
/// entry. Links, long-name and extended headers, name prefixes and a missing
/// end marker are refused with a [FormatException], as is content over
/// [maxBytes]. Files written before a failure stay for the caller to delete.
///
/// [onBytes] receives the compressed bytes read so far. An exception from
/// [throwIfCancelled] stops the extraction and propagates.
Future<Map<String, ExtractedFile>> extractFlatTarGz({
  required File archive,
  required Directory destination,
  required Set<String> expectedNames,
  void Function(int compressedBytes)? onBytes,
  void Function()? throwIfCancelled,
  int maxBytes = maxTarContentBytes,
}) async {
  final reader = _TarReader(destination, expectedNames, maxBytes);
  final trailer = await _readGzipTrailer(archive);
  var crc = 0;
  var tarBytes = 0;
  var compressedBytes = 0;
  final tar = archive
      .openRead()
      .map((chunk) {
        compressedBytes += chunk.length;
        onBytes?.call(compressedBytes);
        return chunk;
      })
      .transform(gzip.decoder);
  try {
    await for (final chunk in tar) {
      throwIfCancelled?.call();
      // The decoder also accepts further members and a cut-off trailer, so
      // the last bytes of the file must describe everything it produced.
      crc = getCrc32(chunk, crc);
      tarBytes += chunk.length;
      await reader.add(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
    }
    final files = reader.finish();
    if (trailer.getUint32(0, Endian.little) != crc ||
        trailer.getUint32(4, Endian.little) != tarBytes % 0x100000000) {
      throw const FormatException('The archive is not one complete gzip.');
    }
    return files;
  } finally {
    await reader.close();
  }
}

/// The CRC and size that end the gzip [archive].
Future<ByteData> _readGzipTrailer(File archive) async {
  final input = await archive.open();
  try {
    final magic = await input.read(2);
    final length = await input.length();
    if (length < _gzipFrameBytes || magic[0] != 0x1f || magic[1] != 0x8b) {
      throw const FormatException('The archive is not a gzip file.');
    }
    await input.setPosition(length - 8);
    return ByteData.sublistView(await input.read(8));
  } finally {
    await input.close();
  }
}

final class _TarReader {
  _TarReader(this._destination, this._expectedNames, this._maxBytes);

  final Directory _destination;
  final Set<String> _expectedNames;
  final int _maxBytes;

  final Uint8List _header = Uint8List(_blockBytes);
  final Map<String, ExtractedFile> _files = <String, ExtractedFile>{};
  int _headerBytes = 0;
  int _endBlocks = 0;
  int _contentBytes = 0;
  int _remaining = 0;
  int _padding = 0;
  _OpenEntry? _entry;

  Future<void> add(Uint8List chunk) async {
    var offset = 0;
    while (offset < chunk.length) {
      final available = chunk.length - offset;
      if (_remaining > 0) {
        final count = math.min(_remaining, available);
        await _entry!.add(Uint8List.sublistView(chunk, offset, offset + count));
        offset += count;
        _remaining -= count;
        if (_remaining == 0) await _finishEntry();
      } else if (_padding > 0) {
        final count = math.min(_padding, available);
        _requireZeros(chunk, offset, offset + count);
        offset += count;
        _padding -= count;
      } else {
        final count = math.min(_blockBytes - _headerBytes, available);
        _header.setRange(_headerBytes, _headerBytes + count, chunk, offset);
        offset += count;
        _headerBytes += count;
        if (_headerBytes == _blockBytes) {
          _headerBytes = 0;
          await _readHeader();
        }
      }
    }
  }

  Map<String, ExtractedFile> finish() {
    if (_endBlocks < 2 || _headerBytes != 0) {
      throw const FormatException('The archive is truncated.');
    }
    if (_files.length != _expectedNames.length) {
      throw const FormatException('The archive lacks an expected file.');
    }
    return _files;
  }

  Future<void> close() async {
    final entry = _entry;
    _entry = null;
    await entry?.abort();
  }

  void _requireZeros(Uint8List bytes, int start, int end) {
    for (var i = start; i < end; i += 1) {
      if (bytes[i] != 0) {
        throw const FormatException('The archive holds data between entries.');
      }
    }
  }

  Future<void> _readHeader() async {
    if (_header.every((byte) => byte == 0)) {
      _endBlocks += 1;
      if (_endBlocks * _blockBytes > _maxEndBytes) {
        throw const FormatException('The archive is padded past its end.');
      }
      return;
    }
    if (_endBlocks > 0) {
      throw const FormatException('The archive holds data after its end.');
    }
    _verifyChecksum();
    final name = _text(0, 100);
    if (_text(345, 500).isNotEmpty) {
      throw const FormatException('The archive holds a prefixed name.');
    }
    final size = _octal(124, 136);
    final type = _header[156];
    if (type == 0x35) {
      if (name != './' || size != 0) {
        throw const FormatException('The archive holds a subdirectory.');
      }
      return;
    }
    if (type != 0x30 && type != 0) {
      throw const FormatException(
        'The archive holds an entry that is not a regular file.',
      );
    }
    final fileName = name.startsWith('./') ? name.substring(2) : name;
    if (!_expectedNames.contains(fileName)) {
      throw const FormatException('The archive holds an unexpected file.');
    }
    if (_files.containsKey(fileName) || _entry != null) {
      throw const FormatException('The archive holds a file twice.');
    }
    _contentBytes += size;
    if (_contentBytes > _maxBytes) {
      throw const FormatException('The archive content is too large.');
    }
    _remaining = size;
    _padding = (_blockBytes - size % _blockBytes) % _blockBytes;
    _entry = await _OpenEntry.open(
      fileName,
      File('${_destination.path}${Platform.pathSeparator}$fileName'),
    );
    if (size == 0) await _finishEntry();
  }

  Future<void> _finishEntry() async {
    final entry = _entry!;
    _files[entry.name] = await entry.finish();
    _entry = null;
  }

  void _verifyChecksum() {
    final expected = _octal(148, 156);
    var actual = 0;
    for (var i = 0; i < _blockBytes; i += 1) {
      actual += i >= 148 && i < 156 ? 0x20 : _header[i];
    }
    if (actual != expected) {
      throw const FormatException('The archive holds a corrupt header.');
    }
  }

  String _text(int start, int end) {
    var stop = start;
    while (stop < end && _header[stop] != 0) {
      stop += 1;
    }
    return ascii.decode(Uint8List.sublistView(_header, start, stop));
  }

  int _octal(int start, int end) {
    final text = _text(start, end).trim();
    if (!RegExp(r'^[0-7]+$').hasMatch(text)) {
      throw const FormatException('The archive holds an invalid number.');
    }
    return int.parse(text, radix: 8);
  }
}

final class _OpenEntry {
  _OpenEntry._(this.name, this._file);

  static Future<_OpenEntry> open(String name, File file) async =>
      _OpenEntry._(name, await file.open(mode: FileMode.writeOnly));

  final String name;
  final RandomAccessFile _file;
  final _DigestSink _digest = _DigestSink();
  late final ByteConversionSink _hash = sha256.startChunkedConversion(_digest);
  int _size = 0;

  Future<void> add(Uint8List bytes) async {
    await _file.writeFrom(bytes);
    _hash.add(bytes);
    _size += bytes.length;
  }

  Future<ExtractedFile> finish() async {
    await _file.flush();
    await _file.close();
    _hash.close();
    return (size: _size, sha256: _digest.value.toString());
  }

  Future<void> abort() async {
    try {
      await _file.close();
    } on FileSystemException {
      // The failure that stopped the extraction is the one to report.
    }
  }
}

final class _DigestSink implements Sink<Digest> {
  late final Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
