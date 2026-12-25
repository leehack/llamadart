import 'dart:convert';
import 'dart:typed_data';

import 'package:genkit_llamadart/src/core/runtime/prompt_cache_envelope.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/prompt_cache_fixture.dart';

Uint8List encoded({Uint8List? state}) => PromptCacheEnvelope.encode(
  modelSha256: modelDigest,
  identity: identity,
  tokens: tokens,
  stateBytes: state ?? nativeState(),
);

final invalid = throwsA(
  isA<LlamaStateException>().having(
    (error) => error.toString(),
    'redacted error',
    isNot(contains('SECRET')),
  ),
);

void main() {
  test('round trips a non-zero-offset view with detached output', () {
    final state = nativeState();
    final bytes = encoded(state: state);
    final backing = Uint8List(bytes.length + 6)
      ..setRange(3, bytes.length + 3, bytes);
    final decoded = PromptCacheEnvelope.decode(
      Uint8List.sublistView(backing, 3, bytes.length + 3),
      maxStateBytes: state.length,
    );
    expect(decoded.modelSha256, modelDigest);
    expect(decoded.identity, identity);
    expect(decoded.tokens, tokens);
    expect(decoded.stateBytes, state);
    state.fillRange(0, state.length, 0);
    backing.fillRange(0, backing.length, 0);
    expect(decoded.stateBytes, nativeState());
  });

  test('rejects truncated and oversized envelopes and invalid framing', () {
    final bytes = encoded();
    for (var end = 0; end < bytes.length; end++) {
      expect(
        () => PromptCacheEnvelope.decode(
          Uint8List.sublistView(bytes, 0, end),
          maxStateBytes: 256,
        ),
        invalid,
        reason: 'length $end',
      );
    }
    for (final offset in [0, 5, 7, bytes.length - 1]) {
      final changed = Uint8List.fromList(bytes)..[offset] ^= 1;
      expect(
        () => PromptCacheEnvelope.decode(changed, maxStateBytes: 256),
        invalid,
      );
    }
    expect(
      () => PromptCacheEnvelope.decode(
        bytes,
        maxStateBytes: nativeState().length - 1,
      ),
      invalid,
    );
    final trailing = Uint8List(bytes.length + 1)..setAll(0, bytes);
    refreshChecksum(trailing);
    expect(
      () => PromptCacheEnvelope.decode(trailing, maxStateBytes: 256),
      invalid,
    );
  });

  test('rejects malformed metadata even with a matching checksum', () {
    final original = encoded();
    final originalMetaLength = ByteData.sublistView(original).getUint32(40);
    final metaEnd = 44 + originalMetaLength;
    final metadata =
        (jsonDecode(utf8.decode(original.sublist(44, metaEnd))) as Map)
            .cast<String, Object?>();
    final variants = [
      [0xff],
      utf8.encode('SECRET'),
      utf8.encode('[]'),
      for (final change in <Map<String, Object?>>[
        {'version': 2},
        {'version': 1.5},
        // JavaScript represents 1 and 1.0 as the same number. Only native
        // owners can invoke the decoder.
        if (!const bool.fromEnvironment('dart.library.js_interop'))
          {'version': 1.0},
        {'modelSha256': 'SECRET'},
        {'runtimeBuild': ' '},
        {'contextConfigDigest': ''},
        {'sessionFormatVersion': 0},
        {'contextSize': -1},
        {'tokenCount': identity.contextSize},
        {'tokenCount': '2'},
        {'tokenCount': 0},
        {'extra': 'SECRET'},
      ])
        utf8.encode(jsonEncode({...metadata, ...change})),
      utf8.encode(jsonEncode({...metadata}..remove('tokenCount'))),
      List<int>.filled(16385, 0),
    ];
    for (final bad in variants) {
      final bytes = Uint8List(
        original.length - originalMetaLength + bad.length,
      );
      bytes.setRange(0, 44, original);
      ByteData.sublistView(bytes).setUint32(40, bad.length);
      bytes.setAll(44, bad);
      bytes.setRange(44 + bad.length, bytes.length, original, metaEnd);
      refreshChecksum(bytes);
      expect(
        () => PromptCacheEnvelope.decode(bytes, maxStateBytes: 256),
        invalid,
      );
    }
  });

  test(
    'bounds actual overhead independently of the available state budget',
    () {
      final oversized = List<int>.filled(262144, 1);
      final largeContext = LlamaStateIdentity(
        runtimeBuild: identity.runtimeBuild,
        sessionFormatVersion: identity.sessionFormatVersion,
        contextConfigDigest: identity.contextConfigDigest,
        contextSize: oversized.length + 1,
      );
      expect(
        () => PromptCacheEnvelope.encode(
          modelSha256: modelDigest,
          identity: largeContext,
          tokens: oversized,
          stateBytes: nativeState(oversized),
        ),
        invalid,
      );
    },
  );

  test('validates native header and tokens at export and import', () {
    final original = encoded();
    final stateOffset = original.length - nativeState().length;
    final cases = [
      for (final (offset, value) in [
        (0, 0),
        (4, 44),
        (8, 0xffffffff),
        (8, 1),
        (12, 33),
      ])
        nativeState()
          ..buffer.asByteData().setUint32(offset, value, Endian.little),
      for (final length in [1, 8, 12, 16, 20])
        Uint8List.sublistView(nativeState(), 0, length),
    ];
    for (final bad in cases) {
      expect(
        () => encoded(state: bad),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      final bytes = Uint8List(stateOffset + bad.length)
        ..setRange(0, stateOffset, original);
      ByteData.sublistView(bytes).setUint32(stateOffset - 4, bad.length);
      bytes.setAll(stateOffset, bad);
      refreshChecksum(bytes);
      expect(
        () => PromptCacheEnvelope.decode(bytes, maxStateBytes: 256),
        invalid,
      );
    }
  });
}
