import 'dart:async';
import 'dart:typed_data';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'engine_test.dart' show MockLlamaBackend;

class _BytesBackend extends MockLlamaBackend
    implements BackendStateBytesPersistence {
  _BytesBackend({super.backendName, this.supportsStateBytesPersistence = true});

  @override
  final bool supportsStateBytesPersistence;
  int loads = 0;
  int? capacity;
  Object? saveError;
  Completer<Uint8List>? save;
  Completer<StateLoadResult>? load;

  @override
  Future<Uint8List> stateSaveBytes(int contextHandle, List<int> tokens) async {
    if (saveError case final error?) throw error;
    return save?.future ?? Uint8List.fromList(tokens);
  }

  @override
  Future<StateLoadResult> stateLoadBytes(
    int contextHandle,
    Uint8List bytes,
    int? tokenCapacity,
  ) async {
    loads++;
    capacity = tokenCapacity;
    return load?.future ?? StateLoadResult(tokens: bytes.toList());
  }
}

void main() {
  test('reports support and forwards the selected state bytes', () async {
    final backend = _BytesBackend();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel('model.gguf');

    expect(engine.supportsStateBytesPersistence, isTrue);
    expect((await engine.capabilities).supportsStateBytesPersistence, isTrue);
    final saved = await engine.stateSaveBytes(tokens: [41, 42]);
    expect(saved, [41, 42]);
    final buffer = Uint8List.fromList([11, ...saved, 12]);
    final view = Uint8List.sublistView(buffer, 1, 3);
    expect((await engine.stateLoadBytes(view)).tokens, [41, 42]);
    expect(buffer, [11, 41, 42, 12]);
    await engine.stateLoadBytes(view, tokenCapacity: 23);
    expect(backend.capacity, 23);
  });

  test('validates bytes and explicit lower bounds before dispatch', () async {
    final backend = _BytesBackend();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel('model.gguf');
    await expectLater(engine.stateLoadBytes(Uint8List(0)), _argument('bytes'));
    await expectLater(
      engine.stateLoadBytes(Uint8List(1), tokenCapacity: 0),
      _argument('tokenCapacity'),
    );
    expect(backend.loads, 0);
  });

  test('requires a live loaded model', () async {
    final engine = LlamaEngine(_BytesBackend());
    await expectLater(
      engine.stateSaveBytes(tokens: []),
      throwsA(isA<LlamaContextException>()),
    );
    await engine.dispose();
    await expectLater(
      engine.stateLoadBytes(Uint8List(1)),
      throwsA(isA<LlamaStateException>()),
    );
  });

  test('rejects a save result from an earlier model epoch', () async {
    final backend = _BytesBackend()..save = Completer<Uint8List>();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel('first.gguf');
    final result = expectLater(
      engine.stateSaveBytes(tokens: [1]),
      throwsA(isA<LlamaStateException>()),
    );
    await engine.unloadModel();
    await engine.loadModel('second.gguf');
    backend.save!.complete(Uint8List(1));
    await result;
  });

  test('rejects a load result from an earlier model epoch', () async {
    final backend = _BytesBackend()..load = Completer<StateLoadResult>();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    await engine.loadModel('first.gguf');
    final result = expectLater(
      engine.stateLoadBytes(Uint8List(1)),
      throwsA(isA<LlamaStateException>()),
    );
    await engine.unloadModel();
    await engine.loadModel('second.gguf');
    backend.load!.complete(const StateLoadResult(tokens: []));
    await result;
  });

  for (final (backend, message) in [
    (MockLlamaBackend(), 'active backend'),
    (
      _BytesBackend(
        backendName: 'LiteRT-LM',
        supportsStateBytesPersistence: false,
      ),
      'LiteRT-LM',
    ),
    (
      _BytesBackend(
        backendName: 'WebGPU',
        supportsStateBytesPersistence: false,
      ),
      'v0.1.15',
    ),
  ]) {
    test('reports missing byte support with $message guidance', () async {
      final engine = LlamaEngine(backend);
      addTearDown(engine.dispose);
      await engine.loadModel('model.gguf');
      expect(engine.supportsStateBytesPersistence, isFalse);
      expect(
        (await engine.capabilities).supportsStateBytesPersistence,
        isFalse,
      );
      await expectLater(
        engine.stateSaveBytes(tokens: []),
        _unsupported(message),
      );
      await expectLater(
        engine.stateLoadBytes(Uint8List(1)),
        _unsupported(message),
      );
    });
  }

  test('maps UnsupportedError from custom backends', () async {
    final engine = LlamaEngine(
      _BytesBackend()..saveError = UnsupportedError('custom reason'),
    );
    addTearDown(engine.dispose);
    await engine.loadModel('model.gguf');
    await expectLater(
      engine.stateSaveBytes(tokens: []),
      _unsupported('custom reason'),
    );
  });
}

Matcher _argument(String name) =>
    throwsA(isA<LlamaArgumentException>().having((e) => e.name, 'name', name));

Matcher _unsupported(String message) => throwsA(
  isA<LlamaUnsupportedException>().having(
    (e) => e.message,
    'message',
    contains(message),
  ),
);
