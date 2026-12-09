@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dinja/dinja.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_bundle_template.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:test/test.dart';

import '../../../support/litert_lm_content_templates.dart';

const _llmMetadata = 5;
const _tokenizer = 6;
const _tfLiteModel = 3;
const _multiPrefillKeys = [
  'prefill_1024',
  'prefill_512',
  'prefill_256',
  'prefill_128',
  'prefill_64',
  'prefill_32',
  'prefill_16',
  'prefill_8',
  'prefill_4',
  'prefill_2',
  'prefill_1',
  'decode',
];

Uint8List _protoField(int field, List<int> value) =>
    Uint8List.fromList([(field << 3) | 2, ..._varint(value.length), ...value]);

List<int> _varint(int value) {
  final bytes = <int>[];
  var rest = value;
  while (rest >= 0x80) {
    bytes.add((rest & 0x7f) | 0x80);
    rest >>= 7;
  }
  return bytes..add(rest);
}

/// The `LlmMetadata` protobuf of a bundle whose template is [template].
Uint8List _metadata(String? template) => Uint8List.fromList([
  // start_token, a nested message, then max_num_tokens, a varint.
  ..._protoField(1, [0x0a, 0x01, 0x41]),
  0x28, 0x80, 0x20,
  if (template != null) ..._protoField(7, utf8.encode(template)),
]);

/// A `.litertlm` file with [sections] laid out after a FlatBuffers header
/// that [headerPadding] unused bytes follow.
Uint8List _bundle(
  List<({int type, Uint8List data})> sections, {
  int headerPadding = 0,
  Map<int, String> modelTypes = const {},
}) {
  const headerStart = 32;
  // Root offset, root vtable and table, section-metadata vtable and table,
  // then the vector of section objects.
  final objectsStart = 44 + 4 * sections.length;
  final sectionStride = modelTypes.isEmpty ? 36 : 40;
  var itemsStart = objectsStart + sectionStride * sections.length;
  final modelTypesSize = modelTypes.values.fold(
    0,
    (size, type) => size + 72 + _stringStorage(type),
  );
  final headerEnd = headerStart + itemsStart + modelTypesSize + headerPadding;
  var dataOffset = headerEnd + 16;

  final header = ByteData(headerEnd - headerStart - headerPadding);
  header.setUint32(0, 12, Endian.little);
  header.setUint16(4, 8, Endian.little);
  header.setUint16(6, 12, Endian.little);
  header.setUint16(10, 8, Endian.little);
  header.setInt32(12, 8, Endian.little);
  header.setUint32(20, 12, Endian.little);
  header.setUint16(24, 6, Endian.little);
  header.setUint16(26, 8, Endian.little);
  header.setUint16(28, 4, Endian.little);
  header.setInt32(32, 8, Endian.little);
  header.setUint32(36, 4, Endian.little);
  header.setUint32(40, sections.length, Endian.little);

  final body = BytesBuilder();
  for (var i = 0; i < sections.length; i++) {
    final vtable = objectsStart + sectionStride * i;
    final table = vtable + 12;
    final slot = 44 + 4 * i;
    header.setUint32(slot, table - slot, Endian.little);
    header.setUint16(vtable, 12, Endian.little);
    header.setUint16(vtable + 2, sectionStride - 12, Endian.little);
    header.setUint16(vtable + 6, 8, Endian.little);
    header.setUint16(vtable + 8, 16, Endian.little);
    header.setUint16(vtable + 10, 4, Endian.little);
    header.setInt32(table, 12, Endian.little);
    header.setUint8(table + 4, sections[i].type);
    header.setUint64(table + 8, dataOffset, Endian.little);
    dataOffset += sections[i].data.length;
    header.setUint64(table + 16, dataOffset, Endian.little);
    if (modelTypes[i] case final modelType?) {
      final items = itemsStart;
      final keyValue = items + 20;
      final value = items + 44;
      final keyString = items + 52;
      final valueString = items + 68;
      header.setUint16(vtable + 4, 24, Endian.little);
      header.setUint32(table + 24, items - (table + 24), Endian.little);
      header.setUint32(items, 1, Endian.little);
      header.setUint32(items + 4, keyValue - (items + 4), Endian.little);
      _writeTable(header, keyValue - 12, keyValue, 16, [4, 8, 12]);
      header.setUint32(keyValue + 4, keyString - (keyValue + 4), Endian.little);
      header.setUint8(keyValue + 8, 9);
      header.setUint32(keyValue + 12, value - (keyValue + 12), Endian.little);
      _writeTable(header, value - 8, value, 8, [4]);
      header.setUint32(value + 4, valueString - (value + 4), Endian.little);
      _writeString(header, keyString, 'model_type');
      _writeString(header, valueString, modelType);
      itemsStart += 72 + _stringStorage(modelType);
    }
    body.add(sections[i].data);
  }

  final prefix = ByteData(headerStart);
  prefix.buffer.asUint8List().setAll(0, ascii.encode('LITERTLM'));
  prefix.setUint32(8, 1, Endian.little);
  prefix.setUint32(12, 7, Endian.little);
  prefix.setUint64(24, headerEnd, Endian.little);
  return (BytesBuilder()
        ..add(prefix.buffer.asUint8List())
        ..add(header.buffer.asUint8List())
        ..add(Uint8List(headerPadding + 16))
        ..add(body.takeBytes()))
      .takeBytes();
}

void _writeTable(
  ByteData data,
  int vtable,
  int table,
  int size,
  List<int> fields,
) {
  data.setUint16(vtable, 4 + fields.length * 2, Endian.little);
  data.setUint16(vtable + 2, size, Endian.little);
  for (var i = 0; i < fields.length; i++) {
    data.setUint16(vtable + 4 + 2 * i, fields[i], Endian.little);
  }
  data.setInt32(table, table - vtable, Endian.little);
}

void _writeString(ByteData data, int offset, String value) {
  final bytes = utf8.encode(value);
  data.setUint32(offset, bytes.length, Endian.little);
  data.buffer.asUint8List().setAll(offset + 4, bytes);
}

int _stringStorage(String value) => (utf8.encode(value).length + 4) & ~3;

Uint8List _tfliteSignatures(List<String> keys) {
  const model = 28;
  const vector = 36;
  final data = ByteData(
    vector +
        4 +
        keys.length * 4 +
        keys.fold(0, (size, key) => size + 24 + _stringStorage(key)),
  );
  data.setUint32(0, model, Endian.little);
  data.buffer.asUint8List().setAll(4, ascii.encode('TFL3'));
  _writeTable(data, 8, model, 8, [0, 0, 0, 0, 0, 0, 0, 4]);
  data.setUint32(model + 4, vector - (model + 4), Endian.little);
  data.setUint32(vector, keys.length, Endian.little);
  var vtable = vector + 4 + keys.length * 4;
  for (var index = 0; index < keys.length; index++) {
    final slot = vector + 4 + index * 4;
    final table = vtable + 12;
    final signature = table + 8;
    data.setUint32(slot, table - slot, Endian.little);
    _writeTable(data, vtable, table, 8, [0, 0, 4]);
    data.setUint32(table + 4, signature - (table + 4), Endian.little);
    _writeString(data, signature, keys[index]);
    vtable = signature + 4 + _stringStorage(keys[index]);
  }
  return data.buffer.asUint8List();
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp(
      'llamadart_litert_bundle_template_test_',
    );
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  String write(List<int> bytes) {
    final file = File('${tempDir.path}/model.litertlm')
      ..writeAsBytesSync(bytes);
    return file.path;
  }

  group('bundle text signatures', () {
    final text = (
      type: _tfLiteModel,
      data: _tfliteSignatures(_multiPrefillKeys),
    );
    final vision = (type: _tfLiteModel, data: _tfliteSignatures(['encode']));

    test(
      'reads the uniquely tagged text section and preserves signature order',
      () {
        final path = write(
          _bundle(
            [vision, (type: _llmMetadata, data: _metadata(null)), text],
            modelTypes: {
              0: 'tf_lite_vision_encoder',
              2: 'tf_lite_prefill_decode',
            },
          ),
        );
        final keys = readLiteRtLmBundleTextSignatures(path);
        expect(keys, _multiPrefillKeys);
        expect(() => keys!.add('other'), throwsUnsupportedError);
      },
    );

    test('reads a sole untagged model section', () {
      expect(
        readLiteRtLmBundleTextSignatures(write(_bundle([text]))),
        _multiPrefillKeys,
      );
    });

    test('prefers the tagged text model over an untagged TFLite section', () {
      final path = write(
        _bundle([vision, text], modelTypes: {1: 'tf_lite_prefill_decode'}),
      );
      expect(readLiteRtLmBundleTextSignatures(path), _multiPrefillKeys);
    });

    test('rejects a signature without its string terminator', () {
      final data = _tfliteSignatures(['decode']);
      data[data.lastIndexOf('e'.codeUnitAt(0)) + 1] = 0x21;
      final path = write(_bundle([(type: _tfLiteModel, data: data)]));
      expect(readLiteRtLmBundleTextSignatures(path), isNull);
    });

    test('declines unknown, truncated and ambiguous sections', () {
      final corrupt = _tfliteSignatures(_multiPrefillKeys);
      ByteData.sublistView(corrupt).setUint32(40, 0xffffffff, Endian.little);
      for (final bytes in [
        ascii.encode('not a bundle'),
        _bundle([text, vision]),
        _bundle(
          [text, text],
          modelTypes: {
            0: 'tf_lite_prefill_decode',
            1: 'tf_lite_prefill_decode',
          },
        ),
        _bundle([vision], modelTypes: {0: 'tf_lite_vision_encoder'}),
        _bundle([(type: _tfLiteModel, data: Uint8List(64))]),
        _bundle([(type: _tfLiteModel, data: corrupt)]),
        _bundle([text]).sublist(0, 140),
      ]) {
        expect(readLiteRtLmBundleTextSignatures(write(bytes)), isNull);
      }
    });

    test('rejects invalid signature counts and keys', () {
      for (final keys in [
        <String>[],
        ['decode', 'decode'],
        ['decode', 'other\u0000'],
        ['decode', ' '],
        ['decode', 'k' * 257],
        List.generate(257, (i) => 'signature_$i'),
      ]) {
        final path = write(
          _bundle([(type: _tfLiteModel, data: _tfliteSignatures(keys))]),
        );
        expect(
          readLiteRtLmBundleTextSignatures(path),
          isNull,
          reason: '${keys.length} keys',
        );
      }
    });
  });

  group('compact iOS GPU signatures', () {
    test('selects the smallest numbered prefill and keeps decode', () {
      expect(selectCompactLiteRtLmIosGpuSignatures(_multiPrefillKeys), [
        'prefill_1',
        'decode',
      ]);
    });

    test(
      'compares prefill sizes numerically and preserves other keys in order',
      () {
        final keys = selectCompactLiteRtLmIosGpuSignatures([
          'embedder',
          'prefill_100',
          'prefill_20',
          'prefill_aux',
          'prefill_512',
          'decode',
        ]);
        expect(keys, ['prefill_20', 'embedder', 'prefill_aux', 'decode']);
        expect(() => keys!.add('other'), throwsUnsupportedError);
      },
    );

    test('requires decode and at least three numbered prefill steps', () {
      for (final keys in [
        ['prefill_128', 'decode'],
        ['prefill_128', 'prefill_1', 'decode'],
        ['prefill_128', 'prefill_64', 'prefill_1'],
        ['prefill_128', 'prefill_0', 'prefill_01', 'decode'],
      ]) {
        expect(
          selectCompactLiteRtLmIosGpuSignatures(keys),
          isNull,
          reason: '$keys',
        );
      }
    });
  });

  group('chat template and model type bundle metadata', () {
    // LlmMetadata.llm_model_type (6) wraps the Qwen3 (5) and Gemma 4 (8) oneof.
    // https://github.com/google-ai-edge/LiteRT-LM/blob/v0.18.0/runtime/proto/llm_model_type.proto
    for (final (name, modelType, qwen3, gemma4)
        in <(String, List<int>?, bool, bool)>[
          ('absent', null, false, false),
          ('empty', [], false, false),
          ('Qwen3', [0x2a, 0], true, false),
          ('Gemma 4', [0x42, 0], false, true),
          ('generic', [0x0a, 0], false, false),
          ('Gemma 3n', [0x12, 0], false, false),
          ('FunctionGemma', [0x1a, 0], false, false),
          ('Gemma 3', [0x22, 0], false, false),
          ('Qwen2.5', [0x3a, 0], false, false),
          ('oneof field 9', [0x4a, 0], false, false),
          ('future family', [0x72, 0], false, false),
          ('Qwen3 replaced by generic', [0x2a, 0, 0x0a, 0], false, false),
          ('generic replaced by Qwen3', [0x0a, 0, 0x2a, 0], true, false),
          ('Gemma 4 replaced by Qwen3', [0x42, 0, 0x2a, 0], true, false),
          ('Qwen3 replaced by Gemma 4', [0x2a, 0, 0x42, 0], false, true),
          (
            'nested Gemma 4 field in generic config',
            [0x0a, 2, 0x42, 0],
            false,
            false,
          ),
          (
            'nested Qwen3 field in generic config',
            [0x0a, 2, 0x2a, 0],
            false,
            false,
          ),
        ]) {
      test(name, () {
        const template = '{{ messages }}';
        final metadata = Uint8List.fromList([
          ..._metadata(template),
          if (modelType != null) ..._protoField(6, modelType),
        ]);
        final path = write(_bundle([(type: _llmMetadata, data: metadata)]));
        expect(readLiteRtLmBundleMetadata(path), (
          chatTemplate: template,
          isQwen3: qwen3,
          isGemma4: gemma4,
        ));
        expect(readLiteRtLmBundleChatTemplate(path), template);
      });
    }

    for (final badType in [
      [0x2a, 0x7f],
      [0x42, 0x7f],
      [0x42, 0, 0x80],
      [0x80],
      [0x2f],
    ]) {
      test('retains template with malformed model type $badType', () {
        const template = '{{ messages[0].content }}';
        final path = write(
          _bundle([
            (
              type: _llmMetadata,
              data: Uint8List.fromList([
                ..._metadata(template),
                ..._protoField(6, badType),
              ]),
            ),
          ]),
        );
        expect(readLiteRtLmBundleChatTemplate(path), template);
        expect(readLiteRtLmBundleMetadata(path), (
          chatTemplate: template,
          isQwen3: false,
          isGemma4: false,
        ));
      });
    }

    test('malformed model type is not classified', () {
      final path = write(
        _bundle([
          (type: _llmMetadata, data: _protoField(6, [0x42, 0x7f])),
        ]),
      );
      expect(readLiteRtLmBundleMetadata(path), isNull);
    });
  });

  group('readLiteRtLmBundleFirstChannel', () {
    // LlmMetadata.channels is field 8; Channel holds channel_name (1), start
    // (2), end (3) and the optional is_reasoning_channel varint (4).
    // https://github.com/google-ai-edge/LiteRT-LM/blob/v0.18.0/runtime/proto/llm_metadata.proto
    Uint8List channel(String name, {bool? reasoning}) => _protoField(8, [
      ..._protoField(1, utf8.encode(name)),
      ..._protoField(2, utf8.encode('<|channel>$name')),
      ..._protoField(3, utf8.encode('<channel|>')),
      if (reasoning != null) ...[0x20, reasoning ? 1 : 0],
    ]);

    String bundleWith(List<int> channels) => write(
      _bundle([
        (
          type: _llmMetadata,
          data: Uint8List.fromList([
            ..._metadata('{{ messages }}'),
            ...channels,
          ]),
        ),
      ]),
    );

    test('reads the first declared channel', () {
      final path = bundleWith([
        ...channel('thought'),
        ...channel('tool', reasoning: false),
      ]);

      expect(readLiteRtLmBundleFirstChannel(path), (
        name: 'thought',
        isReasoning: null,
      ));
      expect(readLiteRtLmBundleChatTemplate(path), '{{ messages }}');
    });

    test('reads the reasoning flag', () {
      expect(
        readLiteRtLmBundleFirstChannel(
          bundleWith(channel('analysis', reasoning: true)),
        ),
        (name: 'analysis', isReasoning: true),
      );
      expect(
        readLiteRtLmBundleFirstChannel(
          bundleWith(channel('thought', reasoning: false)),
        ),
        (name: 'thought', isReasoning: false),
      );
    });

    test('is null without a named channel or readable metadata', () {
      expect(readLiteRtLmBundleFirstChannel(bundleWith(const [])), isNull);
      expect(readLiteRtLmBundleFirstChannel(bundleWith(channel(''))), isNull);
      expect(
        readLiteRtLmBundleFirstChannel(
          bundleWith(_protoField(8, [0x0a, 0x7f])),
        ),
        isNull,
      );
      expect(
        readLiteRtLmBundleFirstChannel(write(utf8.encode('not a bundle'))),
        isNull,
      );
    });
  });

  group('readLiteRtLmBundleChatTemplate', () {
    test('reads the template of the LlmMetadata section', () {
      const template = '{{ messages[0].content }} 안녕';
      final path = write(
        _bundle([
          (type: _tokenizer, data: Uint8List.fromList([1, 2, 3])),
          (type: _llmMetadata, data: _metadata(template)),
        ]),
      );

      expect(readLiteRtLmBundleChatTemplate(path), template);
    });

    test('is null for a bundle that declares no template', () {
      expect(
        readLiteRtLmBundleChatTemplate(
          write(_bundle([(type: _llmMetadata, data: _metadata(null))])),
        ),
        isNull,
      );
      expect(
        readLiteRtLmBundleChatTemplate(
          write(
            _bundle([
              (type: _tokenizer, data: Uint8List.fromList([1, 2, 3])),
            ]),
          ),
        ),
        isNull,
      );
    });

    test('reads no header or metadata above its size bound', () {
      const template = '{{ messages[0].content }}';
      const bound = 16 * 1024 * 1024;
      // The header of a bundle with one section is 84 bytes without padding.
      const headerAtBound = bound - 84;
      final metadata = _metadata(template);
      Uint8List metadataOf(int length) =>
          // An unknown length-delimited field after the template.
          (BytesBuilder()
                ..add(metadata)
                ..add([0x7a, ..._varint(length - metadata.length - 5)])
                ..add(Uint8List(length - metadata.length - 5)))
              .takeBytes();
      String? read(Uint8List data, {int headerPadding = 0}) =>
          readLiteRtLmBundleChatTemplate(
            write(
              _bundle([
                (type: _llmMetadata, data: data),
              ], headerPadding: headerPadding),
            ),
          );

      expect(read(metadata, headerPadding: headerAtBound), template);
      expect(read(metadata, headerPadding: headerAtBound + 1), isNull);
      expect(metadataOf(bound), hasLength(bound));
      expect(read(metadataOf(bound)), template);
      expect(read(metadataOf(bound + 1)), isNull);
    });

    test('is null for a truncated or malformed bundle', () {
      final bundle = _bundle([
        (type: _llmMetadata, data: _metadata('{{ messages }}')),
      ]);
      Uint8List patched(void Function(ByteData data) patch) {
        final copy = Uint8List.fromList(bundle);
        patch(ByteData.sublistView(copy));
        return copy;
      }

      // The only section object: its table starts 60 bytes into the header.
      const beginOffset = 32 + 60 + 8;
      const endOffset = 32 + 60 + 16;
      final begin = ByteData.sublistView(
        bundle,
      ).getUint64(beginOffset, Endian.little);

      for (final (name, bytes) in <(String, List<int>)>[
        ('truncated metadata', bundle.sublist(0, bundle.length - 4)),
        ('truncated header', bundle.sublist(0, 48)),
        ('truncated prefix', bundle.sublist(0, 16)),
        ('another magic', patched((data) => data.setUint8(0, 0x4d))),
        (
          'a header that ends inside the prefix',
          patched((data) => data.setUint64(24, 16, Endian.little)),
        ),
        (
          'a header above the size bound',
          patched((data) => data.setUint64(24, 1 << 40, Endian.little)),
        ),
        (
          'a table outside the header',
          patched((data) => data.setInt32(32 + 12, 1 << 20, Endian.little)),
        ),
        (
          'metadata above the size bound',
          patched(
            (data) =>
                data.setUint64(endOffset, begin + (1 << 40), Endian.little),
          ),
        ),
        (
          'metadata that ends before it begins',
          patched(
            (data) => data.setUint64(endOffset, begin - 1, Endian.little),
          ),
        ),
        (
          'metadata at a negative offset',
          patched((data) {
            data.setInt64(beginOffset, -4096, Endian.little);
            data.setInt64(endOffset, -4000, Endian.little);
          }),
        ),
        (
          'malformed metadata',
          _bundle([
            (type: _llmMetadata, data: Uint8List.fromList([0x3a, 0x7f, 0x41])),
          ]),
        ),
        ('another file', utf8.encode('fake model')),
      ]) {
        expect(
          readLiteRtLmBundleChatTemplate(write(bytes)),
          isNull,
          reason: name,
        );
      }
      expect(
        readLiteRtLmBundleChatTemplate('${tempDir.path}/missing.litertlm'),
        isNull,
      );
    });
  });

  group('liteRtLmRendersProbeText', () {
    const text = liteRtLmContentShapeProbeText;

    test('accepts the text itself', () {
      expect(
        liteRtLmRendersProbeText(
          '<|im_start|>user\n$text<|im_end|>\n<|im_start|>assistant\n',
        ),
        isTrue,
      );
    });

    test('rejects a serialized text part in either key order', () {
      for (final rendered in [
        '<|im_start|>user\n[{"text": "$text", "type": "text"}]<|im_end|>',
        '<|im_start|>user\n[{"type": "text", "text": "$text"}]<|im_end|>',
        "[{'type': 'text', 'text': '$text'}]",
      ]) {
        expect(liteRtLmRendersProbeText(rendered), isFalse);
      }
    });

    test('rejects a prompt without the text', () {
      expect(liteRtLmRendersProbeText(''), isFalse);
      expect(
        liteRtLmRendersProbeText('<|im_start|>user\n<|im_end|>\n'),
        isFalse,
      );
    });
  });

  group('liteRtLmRawPromptTemplate', () {
    const prompts = [
      'hi',
      '\n  The capital of France is',
      '<|im_start|>user\nhi<|im_end|>\n<|im_start|>assistant\n',
      '{{ messages }} {% if x %}literal{% endif %}\n\n',
      '안녕 \t trailing whitespace  \n',
    ];

    for (final prompt in prompts) {
      test('renders ${jsonEncode(prompt)} unchanged', () {
        expect(
          renderLiteRtLmContent(liteRtLmRawPromptTemplate, [
            {'type': 'text', 'text': prompt},
          ]),
          prompt,
        );
        expect(
          renderLiteRtLmContent(liteRtLmRawPromptTemplate, prompt),
          prompt,
        );
      });
    }

    test('renders only the text parts of a message', () {
      expect(
        renderLiteRtLmContent(liteRtLmRawPromptTemplate, [
          {'type': 'text', 'text': 'a'},
          {'type': 'image'},
          {'type': 'text', 'text': 'b'},
        ]),
        'ab',
      );
    });
  });

  group('liteRtLmTextContentAdapter', () {
    const probeParts = [
      {'type': 'text', 'text': liteRtLmContentShapeProbeText},
    ];

    bool rendersProbeText(String template) {
      try {
        return liteRtLmRendersProbeText(
          renderLiteRtLmContent(template, probeParts),
        );
      } on LlamaModelException {
        return false;
      }
    }

    for (final MapEntry(key: shape, value: template)
        in liteRtLmStringContentTemplates.entries) {
      final adapted = liteRtLmTextContentAdapter(template);

      test('gives a template $shape content the text of one text part', () {
        expect(rendersProbeText(template), isFalse);
        expect(rendersProbeText(adapted), isTrue);
        expect(
          renderLiteRtLmContent(adapted, const [
            {'type': 'text', 'text': 'Hello "there"'},
          ]),
          '<|im_start|>\nHello "there"<|im_end|>\n',
        );
        expect(
          renderLiteRtLmContent(adapted, 'Hello "there"'),
          renderLiteRtLmContent(template, 'Hello "there"'),
        );
      });
    }

    test('leaves a template that reads content parts as it renders', () {
      final adapted = liteRtLmTextContentAdapter(liteRtLmPartsContentTemplate);
      for (final content in <Object?>[
        probeParts,
        'Hello',
        const [
          {'type': 'text', 'text': 'one'},
          {'type': 'text', 'text': 'two'},
        ],
      ]) {
        expect(
          renderLiteRtLmContent(adapted, content),
          renderLiteRtLmContent(liteRtLmPartsContentTemplate, content),
        );
      }
      expect(rendersProbeText(liteRtLmPartsContentTemplate), isTrue);
    });

    test('leaves content that is not one text part as the runtime passed '
        'it', () {
      final template = liteRtLmStringContentTemplates['interpolating']!;
      final adapted = liteRtLmTextContentAdapter(template);
      for (final content in <Object?>[
        const [
          {'type': 'text', 'text': 'one'},
          {'type': 'text', 'text': 'two'},
        ],
        const [
          {'type': 'tool_response', 'name': 'weather', 'text': 'sunny'},
        ],
        const [
          {'type': 'image'},
        ],
        const [
          {'type': 'text', 'text': 123},
        ],
        const [
          {'type': 'text'},
        ],
        const [
          {'text': 'untyped'},
        ],
        const ['bare'],
        const <Object?>[],
      ]) {
        expect(
          renderLiteRtLmContent(adapted, content),
          renderLiteRtLmContent(template, content),
          reason: '$content',
        );
      }
      const withoutContent = {
        'messages': [
          {'role': 'assistant'},
        ],
      };
      expect(
        Template(adapted).render(withoutContent),
        Template(template).render(withoutContent),
      );
    });

    test('keeps how a template handles the whitespace it starts with', () {
      for (final template in [
        '\n  start',
        '  start',
        '  {% if true %}X{% endif %}',
        '  {%- if true %}X{% endif %}',
        "  {{ 'X' }}",
        '\n{% if true %}\nX{% endif %}',
      ]) {
        expect(
          Template(
            liteRtLmTextContentAdapter(template),
          ).render({'messages': const <Object?>[]}),
          Template(template).render({'messages': const <Object?>[]}),
          reason: template,
        );
      }
    });
  });
}
