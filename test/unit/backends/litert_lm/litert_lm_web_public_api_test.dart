@TestOn('browser')
// ignore_for_file: deprecated_member_use_from_same_package
library;

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  for (final device in [ComputeDevice.auto, ComputeDevice.gpu]) {
    test('LiteRT-LM Web rejects RPC with device ${device.name}', () async {
      final backend = LiteRtLmBackend();
      addTearDown(backend.dispose);
      final engine = LlamaEngine(LlamaBackend.withTextHistory());
      addTearDown(engine.dispose);
      final model = LlamaModel(
        ModelSource.parse('https://example.invalid/model.litertlm'),
      );
      final params = ModelParams(
        device: device,
        preferredBackend: GpuBackend.rpc,
      );
      final unsupported = isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        contains('GpuBackend.rpc'),
      );
      final report = await engine.checkLoad(model, params: params);
      expect(report.status, LlamaLoadCheckStatus.unsupported);
      expect(report.error, unsupported);
      await expectLater(
        engine.setModel(model, params: params),
        throwsA(unsupported),
      );
      await expectLater(
        backend.modelLoadFromUrl(
          'https://example.invalid/model.litertlm',
          params,
        ),
        throwsA(unsupported),
      );
    });
  }

  test('the model-free NPU dispatch probe is safe on web', () async {
    final report = await probeLiteRtLmNpuDispatch();
    expect(report.status, LiteRtLmNpuDispatchStatus.unsupportedPlatform);
    expect(report.vendor, isNull);
    expect(report.dispatchLibDir, isNull);
  });

  test(
    'Web CPU load check reports the MTP refusal through the public API',
    () async {
      final engine = LlamaEngine(LlamaBackend.withTextHistory());
      addTearDown(engine.dispose);
      final report = await engine.checkLoad(
        LlamaModel(ModelSource.path('model.litertlm')),
        params: const LiteRtLmModelParams(
          device: ComputeDevice.cpu,
          loadMtp: true,
        ),
      );
      expect(report.status, LlamaLoadCheckStatus.unsupported);
      expect(
        report.error?.message,
        allOf(contains('loadMtp'), contains('Web CPU')),
      );
    },
  );

  test('exports LiteRT-LM web backend constructor on web', () async {
    final backend = LiteRtLmBackend(
      initialSendPort: null,
      preferredBackend: 'cpu',
    );

    expect(backend.supportsUrlLoading, isTrue);
    expect(
      (backend as BackendGrammarConstraintsSupport).supportsGrammarConstraints,
      isFalse,
    );
    expect(await backend.getBackendName(), 'LiteRT-LM web cpu');
  });
}
