import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/core/decision/python_json.dart';

const _sourceSha256 =
    '69f877d397530ba1b20316f136aa6a483233b3b3abbb552821a7b01530d0ff88';
const _marker = 'llamadart-local-checkpoint-fixture-v1';
const _expected = {
  'model-00001-of-00002.safetensors':
      'd55f55be8c6df2a841679767aa4f006c8eeedf10e6e45fc4baa7b2e7083ec753',
  'model-00002-of-00002.safetensors':
      'b9f7a2dd7131635d61deaaade48d16436fdffd2c53314b99663f459973f6e7ef',
  'model.safetensors.index.json':
      '5267b5194a98f732136cf957a5a7e97dcff66c6a3188ccc73d851d12143668e5',
};
const _tensorCount = 1323;
const _chunkSize = 1024 * 1024;

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln(
      'usage: split_local_checkpoint.dart COMPLETE_SAFE OUTPUT_DIRECTORY',
    );
    exitCode = 1;
    return;
  }
  try {
    final result = await splitLocalCheckpoint(
      File(args[0]),
      Directory(args[1]),
    );
    stdout.writeln(pythonJsonDumps(result, ensureAscii: true));
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  } on FileSystemException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}

/// Builds or verifies the owned two-shard fixture for one pinned checkpoint.
Future<Map<String, Object?>> splitLocalCheckpoint(
  File source,
  Directory output, {
  String sourceSha256 = _sourceSha256,
  Map<String, String> expected = _expected,
}) async {
  if (await _digest(source) != sourceSha256) {
    throw const FormatException(
      'Qualification fixture requires the documented complete SD-Turbo F16/F32 checkpoint identity.',
    );
  }
  final receiptFile = _outputFile(output, 'fixture.json');
  if (await output.exists()) {
    final receipt = jsonDecode(await receiptFile.readAsString()) as Map;
    if (receipt['marker'] != _marker ||
        receipt['sourceSha256'] != sourceSha256) {
      throw const FormatException(
        'Refusing an existing output without the matching owned-fixture receipt.',
      );
    }
    final records = (receipt['files'] as List).cast<Map>();
    if (!_matches(records, expected)) {
      throw const FormatException(
        'Existing fixture receipt differs from the fixed qualified shard identities.',
      );
    }
    for (final record in records) {
      if (await _digest(_outputFile(output, record['name'] as String)) !=
          record['sha256']) {
        throw const FormatException(
          'Existing fixture bytes differ; choose a new output directory.',
        );
      }
    }
    return {'reused': true, 'files': records};
  }

  await output.create(recursive: true);
  final input = await source.open();
  final records = <Map<String, Object>>[];
  final payloads = <Map<String, String>>[];
  final mapping = SplayTreeMap<String, String>();
  final int total;
  try {
    final prefix = await input.read(8);
    if (prefix.length != 8) {
      throw const FormatException('Truncated fixture source.');
    }
    final length = ByteData.sublistView(prefix).getUint64(0, Endian.little);
    if (length < 0 || length > _chunkSize) {
      throw const FormatException('Header exceeds fixture bound.');
    }
    final header = jsonDecode(utf8.decode(await input.read(length))) as Map;
    final tensors = [
      for (final MapEntry(:key, :value) in header.entries)
        if (key != '__metadata__') _Tensor(key as String, value as Map),
    ];
    if (tensors.length != _tensorCount) {
      throw const FormatException('Unexpected tensor count.');
    }
    total = tensors.fold(0, (sum, tensor) => sum + tensor.length);
    var consumed = 0;
    var cut = 0;
    while (consumed < total ~/ 2) {
      consumed += tensors[cut++].length;
    }
    final groups = [tensors.take(cut), tensors.skip(cut)];
    for (var shard = 0; shard < groups.length; shard++) {
      final name = 'model-0000${shard + 1}-of-00002.safetensors';
      final file = _outputFile(output, name);
      final newHeader = <String, Object>{};
      var offset = 0;
      for (final tensor in groups[shard]) {
        newHeader[tensor.name] = {
          'dtype': tensor.spec['dtype'],
          'shape': tensor.spec['shape'],
          'data_offsets': [offset, offset + tensor.length],
        };
        offset += tensor.length;
        mapping[tensor.name] = name;
      }
      final raw = _asciiJson(jsonEncode(newHeader));
      final aligned = raw.padRight((raw.length + 7) ~/ 8 * 8);
      final target = await file.open(mode: FileMode.write);
      try {
        await target.writeFrom(
          (ByteData(
            8,
          )..setUint64(0, aligned.length, Endian.little)).buffer.asUint8List(),
        );
        await target.writeString(aligned);
        for (final tensor in groups[shard]) {
          await input.setPosition(8 + length + tensor.start);
          var left = tensor.length;
          final digest = _DigestSink();
          final hasher = sha256.startChunkedConversion(digest);
          while (left > 0) {
            final chunk = await input.read(min(left, _chunkSize));
            if (chunk.isEmpty) {
              throw const FormatException('Truncated fixture source.');
            }
            await target.writeFrom(chunk);
            hasher.add(chunk);
            left -= chunk.length;
          }
          hasher.close();
          payloads.add({
            'name': tensor.name,
            'sha256': digest.value.toString(),
            'shard': name,
          });
        }
      } finally {
        await target.close();
      }
      records.add(await _record(file, name));
    }
  } finally {
    await input.close();
  }
  const indexName = 'model.safetensors.index.json';
  final index = _outputFile(output, indexName);
  await _writeJson(index, {
    'metadata': {'total_size': total},
    'weight_map': mapping,
  });
  records.add(await _record(index, indexName));
  if (!_matches(records, expected)) {
    throw const FormatException(
      'Generated shard identities differ from the fixed qualification recipe.',
    );
  }
  await _writeJson(receiptFile, {
    'marker': _marker,
    'sourceSha256': sourceSha256,
    'tensorCount': _tensorCount,
    'tensorBytes': total,
    'files': records,
    'tensors': payloads,
  });
  return {'reused': false, 'files': records};
}

File _outputFile(Directory directory, String name) =>
    File.fromUri(directory.absolute.uri.resolve(name));

bool _matches(List<Map> records, Map<String, String> expected) =>
    records.length == expected.length &&
    records.map((record) => record['name']).toSet().length == expected.length &&
    records.every((record) => expected[record['name']] == record['sha256']);

Future<String> _digest(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

Future<Map<String, Object>> _record(File file, String name) async => {
  'name': name,
  'bytes': await file.length(),
  'sha256': await _digest(file),
};

String _asciiJson(String value) => value.replaceAllMapped(
  RegExp(r'[\u007f-\uffff]'),
  (match) => '\\u${match[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
);

Future<File> _writeJson(File file, Object value) => file.writeAsString(
  '${_asciiJson(const JsonEncoder.withIndent('  ').convert(value))}\n',
);

final class _Tensor {
  _Tensor(this.name, this.spec);

  final String name;
  final Map spec;
  int get start => (spec['data_offsets'] as List)[0] as int;
  int get length => ((spec['data_offsets'] as List)[1] as int) - start;
}

final class _DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}
