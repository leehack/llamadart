@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';

import '../../../support/fake_cross_origin_isolation.dart';
import '../../../support/fake_webgpu_feature_bridge.dart';

@JS('Error')
external JSObject _jsError(String message);

void main() {
  late FakeFeatureBridge fake;
  late LlamaEngine engine;

  setUp(() {
    addTearDown(fakeCrossOriginIsolation());
    fake = FakeFeatureBridge()
      ..modelMetadata = <String, String>{'general.architecture': 'llada'};
    fake.object['scoreNextToken'] = ((String prompt, JSObject options) {
      fake.calls.add('score');
      return null;
    }).toJS;
    engine = LlamaEngine(
      WebGpuLlamaBackend(bridgeFactory: ([_]) => fake.bridge),
    );
    addTearDown(engine.dispose);
  });

  Future<void> load() =>
      engine.loadModelFromUrl('https://example.com/diffusion.gguf');

  Matcher refusal(String capability) => throwsA(
    isA<LlamaUnsupportedException>().having(
      (error) => error.message,
      'message',
      allOf(
        startsWith('$capability is not supported for diffusion language'),
        contains('general.architecture=llada'),
        contains('Embeddings are available'),
      ),
    ),
  );

  test('refuses generation and scoring before the bridge', () async {
    fake.diffusionModel = true;
    await load();
    await expectLater(
      engine.generate('Once').drain<void>(),
      refusal('Text generation'),
    );
    await expectLater(
      engine.scoreNextToken('Once', candidates: <int>[1]),
      refusal('Next-token scoring'),
    );
    expect(fake.completionCalls, 0);
    expect(fake.calls, isNot(contains('score')));
  });

  test('clears the refusal with the model', () async {
    fake.diffusionModel = true;
    await load();
    await engine.unloadModel();
    fake.diffusionModel = false;
    await load();
    await engine.generate('Once').drain<void>();
    expect(fake.completionCalls, 1);
  });

  test('keeps generating when a bridge cannot tell', () async {
    await load();
    await engine.generate('Once').drain<void>();
    expect(fake.completionCalls, 1);
  });

  test('treats a non-boolean probe value as unknown', () async {
    fake.completionCapabilitiesResult = JSObject()
      ..['diffusionModel'] = 'true'.toJS;
    await load();
    await engine.generate('Once').drain<void>();
    expect(fake.completionCalls, 1);
  });

  test('types the bridge refusal after a failed probe', () async {
    fake.completionProbeError = 'probe failed';
    await load();
    fake.completionRejection = _jsError(
      'Failed to start generation: Text generation is not supported for '
      'diffusion language models (general.architecture=llada). Embeddings '
      'are available.',
    );
    await expectLater(
      engine.generate('Once').drain<void>(),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });
}
