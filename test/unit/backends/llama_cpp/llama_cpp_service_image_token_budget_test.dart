@TestOn('vm')
library;

import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/image_token_budget_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';
import '../../../support/fake_native_barrier.dart';
import '../../../support/recording_exit_teardown.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _params = ModelParams(
  gpuLayers: 0,
  contextSize: 64,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);

void main() {
  late Directory dir;
  late RecordingExitTeardown exit;
  late LlamaCppService service;
  late int model;
  late String projector;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('b5-projector-');
    exit = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
    );
    projector = writeSyntheticProjectorGguf(
      '${dir.path}/mmproj.gguf',
      'lfm2',
    ).path;
    addTearDown(() => dir.deleteSync(recursive: true));
  });

  void start({
    ImageTokenBudgetApi? Function()? resolver,
    FakeNativeBarrier? barrier,
  }) {
    service = LlamaCppService(
      objectCalls: LlamaCppObjectCalls.tracked(
        exit.api,
        isWindows: Platform.isWindows,
        barrier: barrier?.api,
        imageTokenBudgetResolver: resolver,
      ),
    )..initializeBackend();
    addTearDown(service.dispose);
    final file = writeSyntheticLlamaGguf('${dir.path}/model.gguf');
    model = service.loadModel(file.path, _params);
  }

  test('an omitted budget keeps mtmd defaults without resolving the probe', () {
    start(resolver: () => throw StateError('budget should not be resolved'));
    service.createMultimodalContext(model, projector);
    expect(exit.projectorImageTokenBounds, [(-1, -1)]);
  });

  test('passes both native int32 bounds and preserves an omitted side', () {
    final calls = <(String, int, int)>[];
    start(
      resolver: () => ImageTokenBudgetApi(
        supports: (path, min, max) {
          calls.add((path.cast<Utf8>().toDartString(), min, max));
          return 1;
        },
      ),
    );
    final both = service.createMultimodalContext(
      model,
      projector,
      imageMinTokens: 32,
      imageMaxTokens: 2147483647,
    );
    service.freeMultimodalContext(both);
    service.createMultimodalContext(model, projector, imageMaxTokens: 256);
    expect(calls, [(projector, 32, 2147483647), (projector, 0, 256)]);
    expect(exit.projectorImageTokenBounds, [(32, 2147483647), (-1, 256)]);
  });

  test('validates both bounds before model lookup or native access', () {
    start(resolver: () => throw StateError('budget should not be resolved'));
    for (final value in [0, -1, 2147483648, 4294967297]) {
      for (final min in [true, false]) {
        expect(
          () => service.createMultimodalContext(
            -1,
            projector,
            imageMinTokens: min ? value : null,
            imageMaxTokens: min ? null : value,
          ),
          throwsA(
            isA<LlamaArgumentException>()
                .having((e) => e.invalidValue, 'value', value)
                .having(
                  (e) => e.name,
                  'name',
                  min ? 'imageMinTokens' : 'imageMaxTokens',
                ),
          ),
        );
      }
    }
    expect(
      () => service.createMultimodalContext(
        -1,
        projector,
        imageMinTokens: 256,
        imageMaxTokens: 128,
      ),
      throwsA(isA<LlamaArgumentException>()),
    );
    expect(exit.projectorImageTokenBounds, isEmpty);
  });

  test('refuses a budget at projector creation on an old native runtime', () {
    start(resolver: () => null);
    expect(
      () => service.createMultimodalContext(
        model,
        projector,
        imageMaxTokens: 256,
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('v1.1.1-4'),
            contains('llama_dart_image_token_budget_api_version'),
            contains('llama_dart_mtmd_supports_image_token_budget'),
          ),
        ),
      ),
    );
    expect(exit.projectorImageTokenBounds, isEmpty);
    service.createMultimodalContext(model, projector);
    expect(exit.projectorImageTokenBounds, [(-1, -1)]);
  });

  for (final (status, detail) in [
    (-1, 'could not read projector GGUF metadata'),
    (-1, null),
    (99, null),
  ]) {
    test(
      'probe status $status with detail $detail leaves the model usable',
      () {
        final barrier = FakeNativeBarrier(
          real: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
        );
        addTearDown(barrier.clear);
        start(
          barrier: barrier,
          resolver: () => ImageTokenBudgetApi(
            supports: (_, _, _) {
              if (detail != null) barrier.catchException(detail);
              return status;
            },
          ),
        );
        expect(
          () => service.createMultimodalContext(
            model,
            projector,
            imageMaxTokens: 256,
          ),
          throwsA(
            isA<LlamaModelException>()
                .having((e) => e.message, 'message', contains('projector GGUF'))
                .having((e) => e.details, 'details', detail),
          ),
        );
        expect(exit.projectorImageTokenBounds, isEmpty);
        expect(service.tokenize(model, 'ab', true), isNotEmpty);
        service.createMultimodalContext(model, projector);
        expect(exit.projectorImageTokenBounds, [(-1, -1)]);
      },
    );
  }

  for (final (family, min, max) in <(String, int?, int?)>[
    ('qwen2.5vl_merger', 32, 256),
    ('pixtral', 32, null),
    ('gemma4v', 70, 1120),
    ('lfm2', 32, 32),
    ('idefics3', null, 256),
  ]) {
    test('the bundled probe accepts $family with $min / $max', () {
      start();
      writeSyntheticProjectorGguf(projector, family);
      service.createMultimodalContext(
        model,
        projector,
        imageMinTokens: min,
        imageMaxTokens: max,
      );
      expect(exit.projectorImageTokenBounds, [(min ?? -1, max ?? -1)]);
    });
  }

  for (final (family, min, max) in <(String, int?, int?)>[
    ('lfm2', null, 32),
    ('gemma4v', null, 1121),
    ('idefics3', 32, null),
  ]) {
    test('the bundled probe refuses $family bounds $min / $max', () {
      start();
      writeSyntheticProjectorGguf(projector, family);
      expect(
        () => service.createMultimodalContext(
          model,
          projector,
          imageMinTokens: min,
          imageMaxTokens: max,
        ),
        throwsA(isA<LlamaArgumentException>()),
      );
      expect(exit.projectorImageTokenBounds, isEmpty);
    });
  }

  test('the bundled probe refuses gemma3, which ignores the bounds', () {
    start();
    writeSyntheticProjectorGguf(projector, 'gemma3');
    expect(
      () => service.createMultimodalContext(
        model,
        projector,
        imageMaxTokens: 256,
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('imageMinTokens=null'),
            contains('imageMaxTokens=256'),
          ),
        ),
      ),
    );
    expect(exit.projectorImageTokenBounds, isEmpty);
  });

  test(
    'projector read failures keep caller paths out of errors and logs',
    () async {
      final canRestrictPermissions =
          !Platform.isWindows &&
          (await Process.run('id', ['-u'])).stdout.toString().trim() != '0';
      final probe = await compileDartScriptWithBundledNativeAssets(
        'test/support/image_token_budget_log_probe.dart',
      );
      for (final level in ['warn', 'debug']) {
        final result = await Process.run(Platform.resolvedExecutable, [
          probe,
          dir.path,
          level,
        ]);
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(
          result.stdout,
          contains('invalid: could not read projector GGUF metadata'),
        );
        expect(
          result.stdout,
          contains('missing: -1 could not read projector GGUF metadata'),
        );
        if (canRestrictPermissions) {
          expect(
            result.stdout,
            contains('unreadable: could not read projector GGUF metadata'),
          );
        }
        for (final kind in ['unreadable', 'invalid', 'missing']) {
          expect(result.stderr, isNot(contains('b5-secret-marker-$kind')));
          expect(result.stdout, isNot(contains('b5-secret-marker-$kind')));
        }
      }
    },
  );
}
