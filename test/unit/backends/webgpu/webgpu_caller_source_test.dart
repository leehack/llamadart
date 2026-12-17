@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/web/web_backend.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';
import 'package:web/web.dart';

import '../../../support/fake_cross_origin_isolation.dart';
import '../../../support/fake_webgpu_feature_bridge.dart';

@JS('Promise.reject')
external JSPromise<JSAny?> _reject(JSAny error);

@JS('Error')
external JSObject _error(String message);

void main() {
  const params = ModelParams(device: ComputeDevice.cpu);
  late FakeFeatureBridge fake;
  late LlamaEngine engine;
  late List<JSObject> loads;
  late List<JSObject> projectors;
  late List<JSObject> drafts;
  late JSObject flags;
  late bool draftLoaded;

  Matcher unsupported(String capability) =>
      isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        allOf(
          contains(capability),
          contains('bridge worker'),
          contains('v0.1.106+'),
        ),
      );

  setUp(() {
    addTearDown(fakeCrossOriginIsolation(isolated: true));
    fake = FakeFeatureBridge();
    loads = [];
    projectors = [];
    drafts = [];
    draftLoaded = false;
    flags = JSObject()
      ..['callerModelSource'] = true.toJS
      ..['callerModelSourceListsAndCompanions'] = true.toJS;
    final originalUrlLoad = fake.object['loadModelFromUrl']! as JSFunction;
    final originalCaps =
        fake.object['getCompletionCapabilities']! as JSFunction;
    fake.object
      ..['preflightCore'] = (() => Future.value(flags).toJS).toJS
      ..['loadModelFromSource'] = ((JSObject source, JSObject options) {
        loads.add(source);
        expect(options['useCache']?.dartify(), isFalse);
        expect(options['forceRemoteFetchBackend'], isNull);
        final onProgress = options['progressCallback'];
        if (onProgress.isA<JSFunction>()) {
          (onProgress as JSFunction).callAsFunction(
            null,
            JSObject()
              ..['loaded'] = 12.toJS
              ..['total'] = 12.toJS,
          );
        }
        return originalUrlLoad.callAsFunction(
              fake.object,
              'fixture.gguf'.toJS,
              options,
            )!
            as JSPromise<JSAny?>;
      }).toJS
      ..['loadMultimodalProjector'] = ((JSObject source) {
        projectors.add(source);
        return Future<JSNumber>.value(1.toJS).toJS;
      }).toJS
      ..['unloadMultimodalProjector'] = (() => Future<void>.value().toJS).toJS
      ..['loadDraftModel'] = ((JSObject source, JSObject options) {
        drafts.add(source);
        expect(options['useCache']?.dartify(), isFalse);
        expect(options['signal'], isNotNull);
        draftLoaded = true;
        return Future.value(JSObject()..['architecture'] = 'llama'.toJS).toJS;
      }).toJS
      ..['getCompletionCapabilities'] = (() {
        return (originalCaps.callAsFunction(fake.object)!
                as JSPromise<JSObject>)
            .toDart
            .then((caps) {
              if (draftLoaded) {
                (caps['speculativeDecoding'] as JSObject)['draft-simple'] =
                    true.toJS;
              }
              return caps;
            })
            .toJS;
      }).toJS;
    engine = LlamaEngine(
      WebAutoBackend(
        webGpuFactory: () =>
            WebGpuLlamaBackend(bridgeFactory: ([_]) => fake.bridge),
      ),
    );
    addTearDown(engine.dispose);
  });

  test('dispatches the original file and reports load progress', () async {
    final blob = Blob();
    final progress = <double?>[];
    await engine.setModel(
      LlamaModel(WebModelSource.file(blob)),
      params: params,
      onProgress: (event) => progress.add(event.fraction),
    );
    expect(loads.single.strictEquals(blob).toDart, isTrue);
    expect(progress, [1]);
  });

  test(
    'target cancellation reaches the bridge signal and discards the model',
    () async {
      final cancel = ModelDownloadCancelToken();
      await expectLater(
        engine.setModel(
          LlamaModel(WebModelSource.file(Blob())),
          params: params,
          download: ModelLoadOptions(cancelToken: cancel),
          onProgress: (_) => cancel.cancel(),
        ),
        throwsA(isA<LlamaStateException>()),
      );
      final signal = fake.lastLoadOptions!['signal'] as AbortSignal;
      expect(signal.aborted, isTrue);
      expect(fake.calls, contains('dispose'));
    },
  );

  test(
    'refuses download checksums and explicit URL staging before dispatch',
    () async {
      final model = LlamaModel(WebModelSource.file(Blob()));
      await expectLater(
        engine.setModel(
          model,
          params: params,
          download: ModelLoadOptions(sha256: 'a' * 64),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      await expectLater(
        engine.setModel(
          model,
          params: params.copyWith(jsBackedModelStaging: true),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(loads, isEmpty);
    },
  );

  test(
    'an older facade without a preflight probe refuses caller files',
    () async {
      fake.object.delete('preflightCore'.toJS);
      await expectLater(
        engine.setModel(
          LlamaModel(WebModelSource.file(Blob())),
          params: params,
        ),
        throwsA(unsupported('callerModelSource)')),
      );
      expect(loads, isEmpty);
    },
  );

  test('dispatches ordered shards and the original projector', () async {
    final first = Blob();
    final second = Blob();
    final projector = Blob();
    flags.delete('callerModelSource'.toJS);
    await engine.setModel(
      LlamaModel(
        WebModelSource.shards([first, second]),
        projector: WebModelSource.file(projector),
      ),
      params: params,
    );
    final ordered = (loads.single as JSArray<JSObject>).toDart;
    expect(ordered.length, 2);
    expect(ordered.first.strictEquals(first).toDart, isTrue);
    expect(ordered.last.strictEquals(second).toDart, isTrue);
    expect(projectors.single.strictEquals(projector).toDart, isTrue);
  });

  for (final (label, flag) in [
    ('absent', null),
    ('false', false.toJS),
    ('string true', 'true'.toJS),
    ('number one', 1.toJS),
  ]) {
    test('refuses single-file loading when its flag is $label', () async {
      flags['callerModelSource'] = flag;
      await expectLater(
        engine.setModel(
          LlamaModel(WebModelSource.file(Blob())),
          params: params,
        ),
        throwsA(unsupported('callerModelSource)')),
      );
      expect(loads, isEmpty);
    });
  }

  test(
    'refuses shard-only loading before dispatch if only single-file is reported',
    () async {
      flags['callerModelSourceListsAndCompanions'] = false.toJS;
      await expectLater(
        engine.setModel(
          LlamaModel(WebModelSource.shards([Blob(), Blob()])),
          params: params,
        ),
        throwsA(unsupported('callerModelSourceListsAndCompanions')),
      );
      expect(loads, isEmpty);
      expect(engine.isReady, isFalse);
    },
  );

  test(
    'refuses a combined load before dispatch if only single-file is reported',
    () async {
      flags['callerModelSourceListsAndCompanions'] = false.toJS;
      final blob = WebModelSource.file(Blob());
      await expectLater(
        engine.setModel(LlamaModel(blob, projector: blob), params: params),
        throwsA(unsupported('callerModelSourceListsAndCompanions')),
      );
      expect(loads, isEmpty);
      expect(projectors, isEmpty);
    },
  );

  test(
    'refuses projector replacement before changing the current projector',
    () async {
      final projector = WebModelSource.file(Blob());
      await engine.setModel(
        LlamaModel(ModelSource.path('model.gguf'), projector: projector),
        params: params,
      );
      final unloads = <int>[];
      fake.object['unloadMultimodalProjector'] = (() {
        unloads.add(1);
        return Future<void>.value().toJS;
      }).toJS;
      flags['callerModelSourceListsAndCompanions'] = 'true'.toJS;
      await expectLater(
        engine.loadMultimodalProjectorSource(WebModelSource.file(Blob())),
        throwsA(unsupported('callerModelSourceListsAndCompanions')),
      );
      expect(projectors, hasLength(1));
      expect(unloads, isEmpty);
    },
  );

  test('gates draft dispatch and reuses the prepared file', () async {
    final file = Blob();
    final draftParams = GenerationParams(
      speculativeDecodingConfig: SpeculativeDecodingConfig.draftSimple(
        draftModel: WebModelSource.file(file),
      ),
    );
    await engine.setModel(
      LlamaModel(ModelSource.path('model.gguf')),
      params: params,
    );
    flags.delete('callerModelSourceListsAndCompanions'.toJS);
    await expectLater(
      engine.generate('prompt', params: draftParams).join(),
      throwsA(unsupported('callerModelSourceListsAndCompanions')),
    );
    expect(drafts, isEmpty);
    expect(fake.completionCalls, 0);
    flags['callerModelSourceListsAndCompanions'] = true.toJS;
    await engine.generate('prompt', params: draftParams).join();
    await engine.generate('prompt', params: draftParams).join();
    expect(drafts.single.strictEquals(file).toDart, isTrue);
    expect(fake.completionCalls, 2);
  });

  test(
    'post-probe caller-source refusal stays typed without leaking filenames',
    () async {
      fake.object['loadModelFromSource'] = ((JSObject _, JSObject options) {
        return _reject(
          _error('private-file.gguf')
            ..['code'] = 'MODEL_SOURCE_UNSUPPORTED'.toJS,
        );
      }).toJS;
      await expectLater(
        engine.setModel(
          LlamaModel(WebModelSource.file(Blob())),
          params: params,
        ),
        throwsA(
          allOf(
            unsupported('callerModelSource'),
            predicate<Object>(
              (error) => !error.toString().contains('private-file.gguf'),
            ),
          ),
        ),
      );
    },
  );
}
