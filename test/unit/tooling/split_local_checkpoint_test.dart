@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../../../tool/testing/split_local_checkpoint.dart';
import 'support/bounded_process.dart';

const _expected = {
  'model-00001-of-00002.safetensors':
      'eb608960036f6cca82b76cb62aa373a60fad7cfae545d077e97b45fab407ee60',
  'model-00002-of-00002.safetensors':
      '88ed25c4e03ca292083f42134cc66aaf453b9df4de7e731b913f088c0c6edb50',
  'model.safetensors.index.json':
      '06f36421a1fc6e46fc722b9237fb994a1889c460c1a0c63fef2520f8dfd5907d',
};

void main() {
  late Directory scratch;
  late Directory output;
  late File source;
  setUp(() {
    scratch = Directory.systemTemp.createTempSync('checkpoint-split-');
    addTearDown(() => scratch.delete(recursive: true));
    output = Directory.fromUri(scratch.uri.resolve('output/'));
    source = File.fromUri(scratch.uri.resolve('source.safetensors'));
  });

  Future<Map<String, Object?>> split() => splitLocalCheckpoint(
    source,
    output,
    sourceSha256: sha256.convert(source.readAsBytesSync()).toString(),
    expected: _expected,
  );

  test(
    'matches the Python shard, index and receipt bytes and verifies reuse',
    () async {
      source.writeAsBytesSync(_sourceBytes());
      expect((await split())['reused'], isFalse);
      expect((await split())['reused'], isTrue);
      final receipt = File.fromUri(output.uri.resolve('fixture.json'));
      expect(
        sha256.convert(await receipt.readAsBytes()).toString(),
        '43eaad31ec0e4be4e6734c3638c8c6cc8d2ba9e574ec4fdf4042ce62caf7c410',
      );
      for (final MapEntry(:key, :value) in _expected.entries) {
        final file = File.fromUri(output.uri.resolve(key));
        expect(sha256.convert(await file.readAsBytes()).toString(), value);
      }
      final shard = File.fromUri(output.uri.resolve(_expected.keys.first));
      await shard.writeAsString('tampered');
      await expectLater(split(), _refuses('Existing fixture bytes differ'));
    },
  );

  test('refuses a malformed header and a truncated tensor payload', () async {
    source.writeAsBytesSync(
      (ByteData(
        8,
      )..setUint64(0, 1024 * 1024 + 1, Endian.little)).buffer.asUint8List(),
    );
    await expectLater(split(), _refuses('Header exceeds fixture bound'));
    output.deleteSync(recursive: true);
    source.writeAsBytesSync(_sourceBytes(payloadLength: 10));
    await expectLater(split(), _refuses('Truncated fixture source'));
    expect(
      File.fromUri(output.uri.resolve('fixture.json')).existsSync(),
      isFalse,
    );
  });

  test(
    'refuses caller data with the wrong source identity through the CLI',
    () async {
      source.writeAsStringSync('wrong checkpoint');
      final result = await runBoundedProcess(Platform.resolvedExecutable, [
        'tool/testing/split_local_checkpoint.dart',
        source.path,
        output.path,
      ], timeout: const Duration(seconds: 30));
      expect(result.exitCode, 1);
      expect(result.stdout, isEmpty);
      expect(
        result.stderr,
        'Qualification fixture requires the documented complete SD-Turbo F16/F32 checkpoint identity.\n',
      );
      expect(output.existsSync(), isFalse);
    },
  );
}

Matcher _refuses(String text) => throwsA(
  isA<FormatException>().having(
    (error) => error.message,
    'message',
    startsWith(text),
  ),
);

List<int> _sourceBytes({int payloadLength = 256 * 11}) {
  final entries = {
    '__metadata__': {'format': 'pt'},
    for (var i = 1322; i >= 0; i--)
      if (i == 0)
        'tensor-0000-😀': _tensor(i)
      else
        'tensor-${i.toString().padLeft(4, '0')}': _tensor(i),
  };
  final header = utf8.encode(
    jsonEncode(entries).replaceAll('😀', r'\ud83d\ude00'),
  );
  return [
    ...(ByteData(
      8,
    )..setUint64(0, header.length, Endian.little)).buffer.asUint8List(),
    ...header,
    for (var i = 0; i < payloadLength; i++) i % 256,
  ];
}

Map<String, Object> _tensor(int index) => {
  'dtype': 'F16',
  'shape': [1],
  'data_offsets': [index * 2, index * 2 + 2],
};
