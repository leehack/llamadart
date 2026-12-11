@TestOn('vm')
library;

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_backend.dart'
    as native;
import 'package:test/test.dart';

import 'engine_test.dart' show MockLlamaBackend;

final _source = ModelSource.parse('https://example.com/model.gguf');
final _projector = ModelSource.parse('https://example.com/mmproj.gguf');

void main() {
  test('forwards budgets through every projector load entry point', () async {
    final backend = _BudgetBackend();
    final engine = await LlamaEngine.load(
      LlamaModel(
        _source,
        projector: _projector,
        projectorImageMinTokens: 32,
        projectorImageMaxTokens: 256,
      ),
      backend: backend,
    );
    addTearDown(engine.dispose);

    await engine.setModel(
      LlamaModel(
        _source,
        projector: _projector,
        projectorImageMaxTokens: 2147483647,
      ),
    );
    await engine.loadMultimodalProjectorSource(_projector, imageMinTokens: 64);
    // ignore: deprecated_member_use
    await engine.loadMultimodalProjector('mmproj.gguf', imageMaxTokens: 128);
    await engine.loadMultimodalProjectorSource(_projector);

    expect(backend.budgets, [
      (32, 256),
      (null, 2147483647),
      (64, null),
      (null, 128),
    ]);
    expect(backend.multimodalContextCreateCalls, 1);
  });

  test('a custom backend rejects budgets before source resolution', () async {
    final backend = MockLlamaBackend(urlLoadingSupported: true);
    final resolver = _RecordingResolver();
    final engine = LlamaEngine(backend, modelResolver: resolver);
    addTearDown(engine.dispose);
    await engine.setModel(LlamaModel(_source));
    resolver.calls.clear();
    final model = LlamaModel(
      _source,
      projector: _projector,
      projectorImageMaxTokens: 256,
    );
    final unsupported = isA<LlamaUnsupportedException>().having(
      (error) => error.message,
      'message',
      contains('image-token budgets'),
    );

    final check = await engine.checkLoad(model);
    expect(check.status, LlamaLoadCheckStatus.unsupported);
    expect(check.error, unsupported);
    await expectLater(engine.setModel(model), throwsA(unsupported));
    await expectLater(
      LlamaEngine.load(
        model,
        backend: MockLlamaBackend(urlLoadingSupported: true),
        store: ModelFileStore(resolver: resolver),
      ),
      throwsA(unsupported),
    );
    await expectLater(
      engine.loadMultimodalProjectorSource(_projector, imageMaxTokens: 256),
      throwsA(unsupported),
    );
    expect(resolver.calls, isEmpty);
    expect(backend.multimodalContextCreateCalls, 0);
  });

  test(
    'LiteRT-LM rejects an external projector before source resolution',
    () async {
      final resolver = _RecordingResolver();
      final engine = LlamaEngine(
        native.LiteRtLmBackend(),
        modelResolver: resolver,
      );
      addTearDown(engine.dispose);
      final model = LlamaModel(
        ModelSource.parse('https://example.com/model.litertlm'),
        projector: _projector,
        projectorImageMaxTokens: 256,
      );
      final check = await engine.checkLoad(model);
      expect(check.status, LlamaLoadCheckStatus.unsupported);
      expect(check.error, isA<LlamaUnsupportedException>());
      await expectLater(
        engine.setModel(model),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(resolver.calls, isEmpty);
    },
  );

  test(
    'rejects invalid, inverted and projectorless budgets before I/O',
    () async {
      final backend = _BudgetBackend();
      final resolver = _RecordingResolver();
      final engine = LlamaEngine(backend, modelResolver: resolver);
      addTearDown(engine.dispose);
      await engine.setModel(LlamaModel(_source));
      resolver.calls.clear();

      for (final value in [0, -1, 2147483648, 4294967297]) {
        final model = LlamaModel(
          _source,
          projector: _projector,
          projectorImageMinTokens: value,
        );
        final invalid = throwsA(
          isA<LlamaArgumentException>()
              .having((error) => error.invalidValue, 'value', value)
              .having((error) => error.name, 'name', 'projectorImageMinTokens'),
        );
        await expectLater(engine.checkLoad(model), invalid);
        await expectLater(engine.setModel(model), invalid);
        await expectLater(
          engine.loadMultimodalProjectorSource(
            _projector,
            imageMaxTokens: value,
          ),
          throwsA(
            isA<LlamaArgumentException>()
                .having((error) => error.invalidValue, 'value', value)
                .having((error) => error.name, 'name', 'imageMaxTokens'),
          ),
        );
      }

      final invalid = throwsA(isA<LlamaArgumentException>());
      await expectLater(
        engine.checkLoad(LlamaModel(_source, projectorImageMaxTokens: 256)),
        invalid,
      );
      await expectLater(
        engine.setModel(
          LlamaModel(
            _source,
            projector: _projector,
            projectorImageMinTokens: 256,
            projectorImageMaxTokens: 128,
          ),
        ),
        invalid,
      );
      await expectLater(
        // ignore: deprecated_member_use
        engine.loadMultimodalProjector(
          'mmproj.gguf',
          imageMinTokens: 256,
          imageMaxTokens: 128,
        ),
        invalid,
      );
      expect(resolver.calls, isEmpty);
      expect(backend.budgets, isEmpty);
      expect(backend.modelLoadFromUrlCalls, 1);
    },
  );
}

class _BudgetBackend extends MockLlamaBackend
    implements BackendMultimodalImageTokenBudgetSupport {
  _BudgetBackend() : super(urlLoadingSupported: true);

  final budgets = <(int?, int?)>[];

  @override
  Future<int?> multimodalContextCreateWithImageTokenBudget(
    int modelHandle,
    String mmProjPath, {
    int? imageMinTokens,
    int? imageMaxTokens,
  }) async {
    budgets.add((imageMinTokens, imageMaxTokens));
    return 2;
  }
}

class _RecordingResolver extends DefaultModelResolver {
  final calls = <ModelSource>[];

  @override
  Future<ModelLoadTarget> resolve(
    ModelSource source,
    ModelResolveRequest request,
  ) {
    calls.add(source);
    return super.resolve(source, request);
  }
}
