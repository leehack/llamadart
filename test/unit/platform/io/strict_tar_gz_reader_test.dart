@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/platform/io/strict_tar_gz_reader.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/tar_gz_fixture.dart';

void main() {
  const names = {'a.dll', 'b.dll'};
  final a = List<int>.generate(1300, (i) => i % 251);
  final b = List<int>.generate(512, (i) => i % 13);

  late Directory root;
  late Directory destination;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('llamadart_tar_');
    destination = await Directory(path.join(root.path, 'out')).create();
    addTearDown(() => root.delete(recursive: true));
  });

  Future<Map<String, ExtractedFile>> extract(
    List<int> bytes, {
    int maxBytes = maxTarContentBytes,
    void Function(int)? onBytes,
    void Function()? throwIfCancelled,
  }) async {
    final archive = File(path.join(root.path, 'a.tar.gz'));
    await archive.writeAsBytes(bytes);
    return extractFlatTarGz(
      archive: archive,
      destination: destination,
      expectedNames: names,
      maxBytes: maxBytes,
      onBytes: onBytes,
      throwIfCancelled: throwIfCancelled,
    );
  }

  List<String> written() =>
      [for (final entity in destination.listSync()) path.basename(entity.path)]
        ..sort();

  Future<void> expectRejected(List<int> bytes, [int? maxBytes]) => expectLater(
    extract(bytes, maxBytes: maxBytes ?? maxTarContentBytes),
    throwsFormatException,
  );

  test('writes each entry and returns its size and digest', () async {
    var consumed = 0;
    final bytes = tarGz([
      tarEntry('./', const [], type: '5'),
      tarEntry('./a.dll', a),
      tarEntry('b.dll', b, type: '\u0000'),
    ], endBlocks: 20);

    final files = await extract(bytes, onBytes: (count) => consumed = count);

    expect(files, {
      'a.dll': (size: a.length, sha256: sha256.convert(a).toString()),
      'b.dll': (size: b.length, sha256: sha256.convert(b).toString()),
    });
    expect(File(path.join(destination.path, 'a.dll')).readAsBytesSync(), a);
    expect(File(path.join(destination.path, 'b.dll')).readAsBytesSync(), b);
    expect(consumed, bytes.length);
  });

  test(
    'an entry named ../evil.dll is rejected before anything is written',
    () async {
      await expectRejected(
        tarGz([
          tarEntry('../evil.dll', a),
          tarEntry('a.dll', a),
          tarEntry('b.dll', b),
        ]),
      );

      expect(written(), isEmpty);
      expect(File(path.join(root.path, 'evil.dll')).existsSync(), isFalse);
    },
  );

  final rejected = <String, List<int>>{
    'an absolute path': tarEntry('/a.dll', a),
    'a subdirectory path': tarEntry('x/a.dll', a),
    'a backslash path': tarEntry(r'..\a.dll', a),
    'an extra file': tarEntry('c.dll', a),
    'a name differing only in case': tarEntry('A.DLL', a),
    'a name prefix': tarEntry('a.dll', a, prefix: 'x'),
    'a pax header': tarEntry('a.dll', a, type: 'x'),
    'a global pax header': tarEntry('a.dll', a, type: 'g'),
    'a GNU long name': tarEntry('a.dll', a, type: 'L'),
    'a hard link': tarEntry('a.dll', const [], type: '1'),
    'a symbolic link': tarEntry('a.dll', const [], type: '2'),
    'a subdirectory': tarEntry('./sub/', const [], type: '5'),
    'a base-256 size': tarEntry(
      'a.dll',
      a,
      sizeField: [0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 20],
    ),
    'a size that is not octal': tarEntry(
      'a.dll',
      a,
      sizeField: '00000000 9x\u0000'.codeUnits,
    ),
  };
  for (final MapEntry(key: reason, value: entry) in rejected.entries) {
    test('rejects $reason', () async {
      await expectRejected(tarGz([entry, tarEntry('b.dll', b)]));
    });
  }

  test('rejects a duplicate entry', () async {
    await expectRejected(
      tarGz([
        tarEntry('a.dll', a),
        tarEntry('./a.dll', a),
        tarEntry('b.dll', b),
      ]),
    );
  });

  test('rejects a missing entry', () async {
    await expectRejected(tarGz([tarEntry('a.dll', a)]));
  });

  test('rejects a header with a wrong checksum', () async {
    final entry = tarEntry('a.dll', a)..[100] = 0x37;
    await expectRejected(tarGz([entry, tarEntry('b.dll', b)]));
  });

  test('rejects an entry that declares more than the archive holds', () async {
    await expectRejected(
      tarGz([tarEntry('b.dll', b), tarEntry('a.dll', a, declaredSize: 90000)]),
    );
  });

  test('rejects an entry that declares less than its content', () async {
    await expectRejected(
      tarGz([tarEntry('a.dll', a, declaredSize: 512), tarEntry('b.dll', b)]),
    );
    await expectRejected(
      tarGz([tarEntry('a.dll', a, declaredSize: 1200), tarEntry('b.dll', b)]),
    );
  });

  test('rejects content over the limit before writing it', () async {
    await expectRejected(
      tarGz([tarEntry('a.dll', a), tarEntry('b.dll', b)]),
      a.length - 1,
    );
    expect(written(), isEmpty);
  });

  test('rejects data after the end marker', () async {
    await expectRejected(
      tarGz([
        tarEntry('a.dll', a),
        List<int>.filled(1024, 0),
        tarEntry('b.dll', b),
      ]),
    );
  });

  test('rejects more padding after the end marker than tar writes', () async {
    await expectRejected(
      tarGz([tarEntry('a.dll', a), tarEntry('b.dll', b)], endBlocks: 200),
    );
  });

  test('rejects a second gzip member', () async {
    final entries = [tarEntry('a.dll', a), tarEntry('b.dll', b)];
    final whole = tarGz(entries);
    await expectRejected([
      ...gzip.encode(entries.first),
      ...gzip.encode([...entries.last, ...List<int>.filled(1024, 0)]),
    ]);
    await expectRejected([...whole, ...gzip.encode(const [])]);
    await expectRejected([...whole, ...whole]);
  });

  test('rejects a zlib stream', () async {
    await expectRejected(
      zlib.encode([
        ...tarEntry('a.dll', a),
        ...tarEntry('b.dll', b),
        ...List<int>.filled(1024, 0),
      ]),
    );
  });

  test('rejects a gzip with a missing or wrong trailer', () async {
    final bytes = tarGz([tarEntry('a.dll', a), tarEntry('b.dll', b)]);
    await expectRejected(bytes.sublist(0, bytes.length - 8));
    await expectRejected(bytes.sublist(0, bytes.length - 4));
    await expectRejected([...bytes]..[bytes.length - 8] ^= 1);
    await expectRejected([...bytes]..[bytes.length - 1] ^= 1);
    await expectRejected([...bytes, 0]);
  });

  test('flushes each file before closing it', () async {
    final calls = <String>[];
    final archive = File(path.join(root.path, 'a.tar.gz'));
    await archive.writeAsBytes(
      tarGz([tarEntry('a.dll', a), tarEntry('b.dll', b)]),
    );

    await IOOverrides.runZoned(
      () => extractFlatTarGz(
        archive: archive,
        destination: destination,
        expectedNames: names,
      ),
      createFile: (file) {
        final real = Zone.root.run(() => File(file));
        return file.endsWith('.dll') ? _RecordingFile(real, calls) : real;
      },
    );

    expect(calls.where((call) => !call.startsWith('write')), [
      'flush a.dll',
      'close a.dll',
      'flush b.dll',
      'close b.dll',
    ]);
    expect(File(path.join(destination.path, 'a.dll')).readAsBytesSync(), a);
  });

  test('rejects a tar cut before its end marker', () async {
    await expectRejected(
      tarGz([tarEntry('a.dll', a), tarEntry('b.dll', b)], endBlocks: 0),
    );
    await expectRejected(
      tarGz([tarEntry('a.dll', a), tarEntry('b.dll', b)], endBlocks: 1),
    );
  });

  test('rejects a truncated or corrupt gzip stream', () async {
    final bytes = tarGz([tarEntry('a.dll', a), tarEntry('b.dll', b)]);
    await expectRejected(bytes.sublist(0, bytes.length ~/ 2));
    await expectRejected(List<int>.filled(2048, 7));
  });

  test('stops on cancellation and leaves no file open', () async {
    var cancelled = false;
    await expectLater(
      extract(
        tarGz([tarEntry('a.dll', a), tarEntry('b.dll', b)]),
        onBytes: (_) => cancelled = true,
        throwIfCancelled: () {
          if (cancelled) throw StateError('cancelled');
        },
      ),
      throwsStateError,
    );
    await destination.delete(recursive: true);
    await destination.create();
  });
}

class _RecordingFile implements File {
  _RecordingFile(this._file, this._calls);

  final File _file;
  final List<String> _calls;

  @override
  String get path => _file.path;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _RecordingOutput(await _file.open(mode: mode), _calls);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingOutput implements RandomAccessFile {
  _RecordingOutput(this._output, this._calls);

  final RandomAccessFile _output;
  final List<String> _calls;

  String get _name => _output.path.split(Platform.pathSeparator).last;

  @override
  Future<RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) {
    _calls.add('write $_name');
    return _output.writeFrom(buffer, start, end);
  }

  @override
  Future<RandomAccessFile> flush() {
    _calls.add('flush $_name');
    return _output.flush();
  }

  @override
  Future<void> close() {
    _calls.add('close $_name');
    return _output.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
