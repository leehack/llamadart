@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:test/test.dart';

import '../../../support/fake_mtmd.dart';
import '../../../support/fake_native_barrier.dart';
import '../../../support/recording_exit_teardown.dart';
import '../../../support/synthetic_embedding_gguf.dart';

void main() {
  const params = ModelParams(
    gpuLayers: 0,
    contextSize: 64,
    numberOfThreads: 2,
    numberOfThreadsBatch: 2,
  );
  late Directory folder;
  late DynamicLibrary library;
  late RecordingExitTeardown recorder;
  late FakeMtmd mtmd;
  late LlamaCppService service;
  late int mmHandle;
  late int model;
  late int context;
  late int freesAtBitmap;

  setUpAll(() async {
    library = await openVideoSessionFixture();
    folder = Directory.systemTemp.createTempSync('llamadart_video_model_');
    addTearDown(() => folder.deleteSync(recursive: true));
    writeSyntheticLlamaGguf('${folder.path}/model.gguf');
    File('${folder.path}/proj.gguf').writeAsStringSync('GGUF');
  });

  int observe(int index) =>
      library.lookupFunction<Int Function(Int), int Function(int)>(
        'video_observation',
      )(index);

  void attach({
    int version = 1,
    int outcome = 0,
    int tools = 7,
    bool vision = true,
    Abi? abi,
    NativeBarrierApi? barrier,
  }) {
    library.lookupFunction<
      Void Function(Int, Int, Int),
      void Function(int, int, int)
    >('configure_video')(version, outcome, tools);
    recorder = RecordingExitTeardown(
      ExitTeardownApi.tryResolve(isWindows: Platform.isWindows)!,
      evalMedia: (_, _, _, _) => 17,
    );
    service = LlamaCppService(
      abi: abi,
      videoSymbolLookup: library.lookup,
      objectCalls: LlamaCppObjectCalls.tracked(
        recorder.api,
        barrier:
            barrier ??
            NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
      ),
    )..initializeBackend();
    model = service.loadModel('${folder.path}/model.gguf', params);
    mtmd = FakeMtmd.install(
      service,
      tokens: [],
      vision: vision,
      onBitmapFree: () => freesAtBitmap = observe(2),
      library: library,
    );
    addTearDown(mtmd.dispose);
    addTearDown(service.dispose);
    context = service.createContext(model, params);
    mmHandle = service.createMultimodalContext(
      model,
      '${folder.path}/proj.gguf',
    );
    freesAtBitmap = -1;
  }

  Matcher unsupported(String message) => throwsA(
    isA<LlamaUnsupportedException>().having(
      (error) => error.message,
      'message',
      contains(message),
    ),
  );

  Future<void> runVideo(LlamaVideoContent video) async {
    final cancel = calloc<Int8>();
    try {
      await service
          .generate(
            context,
            '<__media__>',
            const GenerationParams(maxTokens: 1),
            cancel.address,
            parts: [video],
          )
          .drain<void>();
    } finally {
      calloc.free(cancel);
    }
  }

  test('requires vision, a desktop build, and both native PATH tools', () {
    for (final (version, tools, vision, abi, message) in [
      (1, 7, true, Abi.androidArm, 'unavailable on Android'),
      (1, 7, true, Abi.androidArm64, 'unavailable on Android'),
      (1, 7, true, Abi.androidIA32, 'unavailable on Android'),
      (1, 7, true, Abi.androidX64, 'unavailable on Android'),
      (1, 7, true, Abi.androidRiscv64, 'unavailable on Android'),
      (1, 7, true, Abi.iosArm64, 'unavailable on iOS'),
      (1, 7, true, Abi.iosX64, 'unavailable on iOS'),
      (0, 7, true, null, 'v1.2.0-3'),
      (1, 7, false, null, 'vision encoder'),
      (1, 0, true, null, 'LLAMADART_VIDEO_SUBPROCESS'),
      (1, 5, true, null, 'find ffmpeg on PATH'),
      (1, 3, true, null, 'find ffprobe on PATH'),
    ]) {
      attach(version: version, tools: tools, vision: vision, abi: abi);
      expect(() => service.requireVideoSupport(mmHandle), unsupported(message));
      expect(observe(0), 0);
    }
  });

  test('session video is available with the built-in decoder compiled out', () {
    attach();
    final capabilities = library
        .lookupFunction<
          mtmd_helper_cap Function(Pointer<llama_model>, Pointer<mtmd_context>),
          mtmd_helper_cap Function(Pointer<llama_model>, Pointer<mtmd_context>)
        >('mtmd_helper_get_capabilities')(nullptr, FakeMtmd.projector);
    expect(capabilities.vision, isTrue);
    expect(capabilities.video, isFalse);
    expect(() => service.requireVideoSupport(mmHandle), returnsNormally);
    expect(observe(0), 0);
  });

  test(
    'passes sampling controls and frees the bitmap before the session',
    () async {
      attach();
      service.requireVideoSupport(mmHandle);
      final heldBefore =
          IsolateShutdownReleases.current.debugHeldForTesting.length;
      recorder.onCall = (name) {
        if (name == 'llama_dart_mtmd_tokenize') {
          expect(
            IsolateShutdownReleases.current.debugHeldForTesting
                .skip(heldBefore)
                .map((hold) => hold.stage),
            containsAll([ShutdownStage.session, ShutdownStage.videoBitmap]),
          );
          expect(observe(3), 1);
          expect(observe(2), 0);
        }
      };
      await expectLater(
        runVideo(
          LlamaVideoContent(
            bytes: Uint8List.fromList([1, 2, 3]),
            fps: 2.5,
            maxFrames: 4,
          ),
        ),
        throwsA(
          isA<Exception>().having(
            (error) => error.toString(),
            'message',
            contains('Multimodal prompt evaluation failed: 17'),
          ),
        ),
      );
      expect(
        [for (var i = 0; i < 10; i++) observe(i)],
        [1, 2, 1, 1, 3, 4, 250, 1, 0, 0],
      );
      expect(freesAtBitmap, 0);
      expect(mtmd.freedBitmaps, hasLength(1));
      expect(
        IsolateShutdownReleases.current.debugHeldForTesting,
        hasLength(heldBefore),
      );
    },
  );

  for (final (status, message) in [
    (-10, 'could not launch ffmpeg or ffprobe'),
    (-12, 'incomplete video stream'),
    (-13, 'no progress for 10 seconds'),
    (
      -14,
      'The 256 MiB decoded-data limit was exceeded. '
          'Selected video is 1920×1080 at 4.00 fps, estimated 120 frames. '
          'Retained 43 frames and 267494400 decoded bytes before the next item '
          'exceeded the limit. Trim to about 10.5 seconds at 4.00 fps, '
          'or try fps: 1.4 if the model honors it. These estimates are for RGB '
          'frames. A soundtrack also uses the decoded-data budget.',
    ),
    (2, 'prepare video part 0 for tokenization'),
  ]) {
    test('cleans up on video status $status', () async {
      attach(outcome: status);
      await expectLater(
        runVideo(LlamaVideoContent(path: 'clip.mp4')),
        status == -10
            ? unsupported(message)
            : throwsA(
                isA<LlamaInferenceException>().having(
                  (error) => error.message,
                  'message',
                  contains(message),
                ),
              ),
      );
      expect(observe(2), status == -10 ? 0 : 1);
      expect(mtmd.freedBitmaps, isEmpty);
      expect(recorder.calls, isNot(contains('llama_dart_mtmd_tokenize')));
    });
  }

  test('cancel during step ends generation and frees the session', () async {
    attach(outcome: -6);
    await runVideo(LlamaVideoContent(path: 'clip.mp4'));
    expect([observe(0), observe(1), observe(2), observe(3)], [1, 2, 1, 0]);
    expect(recorder.calls, isNot(contains('llama_dart_mtmd_tokenize')));
  });

  test('rejects a NUL in a path before entering the native session', () async {
    attach();
    await expectLater(
      runVideo(LlamaVideoContent(path: 'clip.mp4\u0000suffix')),
      throwsA(
        isA<LlamaArgumentException>().having(
          (error) => error.message,
          'message',
          contains('NUL character'),
        ),
      ),
    );
    expect(observe(0), 0);
  });

  test('cancellation after bitmap transfer skips mtmd tokenization', () async {
    attach(outcome: 3);
    await runVideo(LlamaVideoContent(path: 'clip.mp4'));
    expect(observe(3), 1);
    expect(mtmd.freedBitmaps, hasLength(1));
    expect(observe(2), 1);
    expect(recorder.calls, isNot(contains('llama_dart_mtmd_tokenize')));
  });

  test('surfaces a caught native step exception and frees the session', () {
    final barrier = FakeNativeBarrier(
      real: NativeBarrierApi.tryResolve(isWindows: Platform.isWindows),
    );
    addTearDown(barrier.dispose);
    attach(outcome: -5, barrier: barrier.api);
    barrier.catchException('fixture video step exception');

    expect(
      () => service.countMultimodalPromptTokens(
        model,
        '<__media__>',
        '<__media__>',
        [LlamaVideoContent(path: 'clip.mp4')],
      ),
      throwsA(
        isA<LlamaInferenceException>().having(
          (error) => error.message,
          'message',
          contains('llama_dart_video_step'),
        ),
      ),
    );
    expect(observe(2), 1);
  });

  test(
    'suggests changing an explicit sampling rate when no frame was decoded',
    () async {
      attach(outcome: -12);
      await expectLater(
        runVideo(LlamaVideoContent(path: 'clip.mp4', fps: 0.001)),
        throwsA(
          isA<LlamaInferenceException>().having(
            (error) => error.message,
            'message',
            contains(
              'FFmpeg returned no complete video frames. Try increasing fps',
            ),
          ),
        ),
      );
      expect(observe(2), 1);
    },
  );

  test('cancelling an explicit token count releases the session', () {
    attach(outcome: -6);
    final flag = calloc<Int8>();
    addTearDown(() => calloc.free(flag));
    expect(
      () => service.countMultimodalPromptTokens(
        model,
        '<__media__>',
        '<__media__>',
        [LlamaVideoContent(path: 'clip.mp4')],
        cancelFlagAddress: flag.address,
      ),
      throwsA(
        isA<LlamaStateException>().having(
          (error) => error.message,
          'message',
          'Video prompt token count was cancelled.',
        ),
      ),
    );
    expect([observe(2), observe(3)], [1, 0]);
  });
}
