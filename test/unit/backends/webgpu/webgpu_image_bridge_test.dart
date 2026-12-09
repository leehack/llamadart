@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:llamadart/src/backends/webgpu/webgpu_image_bridge.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/llama_logger.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' show AbortController;

import '../../../support/fake_webgpu_image_bridge.dart';

const _url = 'https://models.example.com/sdxs.gguf';

Matcher _unsupported(Object text) => throwsA(
  isA<LlamaUnsupportedException>().having(
    (error) => error.message,
    'message',
    text is Matcher ? text : contains(text),
  ),
);

void main() {
  late void Function() restore;

  setUp(() => restore = () {});

  tearDown(() async {
    try {
      await (await WebGpuImageBridge.obtain()).dispose();
    } on LlamaUnsupportedException {
      // No bridge is defined.
    }
    restore();
    globalContext.delete('__llamadartImageBridgeModuleUrl'.toJS);
    globalContext.delete('__llamadartImageBridgeWorkerUrl'.toJS);
  });

  group('obtain', () {
    test('names the assets and the tag that carries them', () async {
      await expectLater(
        WebGpuImageBridge.obtain(),
        _unsupported(
          allOf(contains('web_setup --image'), contains('v0.1.98+')),
        ),
      );
    });

    test('imports the module the bootstrap names', () async {
      globalContext['__llamadartImageBridgeModuleUrl'] =
          ('data:text/javascript,export class LlamaWebGpuImageBridge {'
                  'static imageGenerationApiVersion = 1;'
                  '${_methodStubs.join()}}')
              .toJS;

      final bridge = await WebGpuImageBridge.obtain();

      expect(bridge, isNotNull);
      expect(identical(await WebGpuImageBridge.obtain(), bridge), isTrue);
    });

    test('names a module that does not load', () async {
      globalContext['__llamadartImageBridgeModuleUrl'] =
          'data:text/javascript,throw new Error("boom")'.toJS;

      await expectLater(
        WebGpuImageBridge.obtain(),
        _unsupported(allOf(contains('could not be loaded'), contains('boom'))),
      );
    });

    test('names a module without the class', () async {
      globalContext['__llamadartImageBridgeModuleUrl'] =
          'data:text/javascript,export const other = 1;'.toJS;

      await expectLater(
        WebGpuImageBridge.obtain(),
        _unsupported('does not export LlamaWebGpuImageBridge'),
      );
    });

    test('refuses another API version', () async {
      restore = FakeWebGpuImageBridge(staticVersion: 2).install();

      await expectLater(
        WebGpuImageBridge.obtain(),
        _unsupported('API version 2'),
      );
    });

    test('refuses a missing static version', () async {
      final fake = FakeWebGpuImageBridge();
      restore = fake.install();
      globalContext
          .getProperty<JSObject>('LlamaWebGpuImageBridge'.toJS)
          .delete('imageGenerationApiVersion'.toJS);

      await expectLater(
        WebGpuImageBridge.obtain(),
        _unsupported('API version null'),
      );
    });

    for (final method in const [
      'getImageGenerationCapabilities',
      'prefetchImageModel',
      'imageModelSize',
      'readImageModelRange',
      'loadImageModel',
      'generateImage',
      'cancelImageGeneration',
      'unloadImageModel',
      'dispose',
    ]) {
      test('refuses a bridge without $method', () async {
        restore = FakeWebGpuImageBridge(missingMethods: {method}).install();

        await expectLater(
          WebGpuImageBridge.obtain(),
          _unsupported('lacks $method'),
        );
      });
    }

    test('passes the page URLs and a logger to the bridge', () async {
      final fake = FakeWebGpuImageBridge();
      restore = fake.install();
      globalContext['__llamadartImageBridgeWorkerUrl'] =
          'https://cdn.example.com/worker.js'.toJS;
      final records = <String>[];
      LlamaLogger.instance
        ..setLevel(LlamaLogLevel.debug)
        ..setHandler(
          (record) => records.add(
            '${record.level.name} '
            '${record.message}',
          ),
        );
      addTearDown(() {
        LlamaLogger.instance
          ..setLevel(LlamaLogLevel.none)
          ..setHandler(null);
      });

      await WebGpuImageBridge.obtain();

      final config = fake.configs.single;
      expect(
        config.getProperty<JSString>('workerUrl'.toJS).toDart,
        'https://cdn.example.com/worker.js',
      );
      expect(config.has('coreModuleUrl'), isFalse);
      final logger = config.getProperty<JSFunction>('logger'.toJS);
      logger.callAsFunction(null, 'warn'.toJS, 'careful'.toJS);
      logger.callAsFunction(null, 'error'.toJS, 'broken'.toJS);
      logger.callAsFunction(null, 'log'.toJS, 'plain'.toJS);
      expect(records, ['warn careful', 'error broken', 'debug plain']);
    });

    test('a disposed bridge is replaced', () async {
      restore = FakeWebGpuImageBridge().install();
      final first = await WebGpuImageBridge.obtain();

      await first.dispose();
      await first.dispose();

      expect(identical(await WebGpuImageBridge.obtain(), first), isFalse);
    });
  });

  group('probe', () {
    test('reads the build and the adapter', () async {
      restore = FakeWebGpuImageBridge().install();

      final capabilities = await (await WebGpuImageBridge.obtain()).probe();

      expect(capabilities.upstreamTag, 'master-1104-5dcfa79');
      expect(
        capabilities.upstreamCommit,
        '5dcfa79801213f23e27b3e83617350ebb8ea93aa',
      );
      expect(capabilities.adapter, 'apple metal-3');
      expect(capabilities.supportsFullVaeDecode, isTrue);
    });

    for (final (name, fake) in [
      (
        'both flags omitted',
        FakeWebGpuImageBridge(
          omitStaticFullVaeDecode: true,
          omitCapabilitiesFullVaeDecode: true,
        ),
      ),
      (
        'static flag omitted',
        FakeWebGpuImageBridge(omitStaticFullVaeDecode: true),
      ),
      (
        'probe flag omitted',
        FakeWebGpuImageBridge(omitCapabilitiesFullVaeDecode: true),
      ),
      ('static flag false', FakeWebGpuImageBridge(staticFullVaeDecode: false)),
      (
        'probe flag false',
        FakeWebGpuImageBridge(capabilitiesFullVaeDecode: false),
      ),
      for (final (label, value) in [
        ('string', 'true'.toJS),
        ('number', 1.toJS),
        ('object', JSObject()),
      ]) ...[
        (
          'static flag is a $label',
          FakeWebGpuImageBridge(staticFullVaeDecodeValue: value),
        ),
        (
          'probe flag is a $label',
          FakeWebGpuImageBridge(capabilitiesFullVaeDecodeValue: value),
        ),
        (
          'both flags are a $label',
          FakeWebGpuImageBridge(
            staticFullVaeDecodeValue: value,
            capabilitiesFullVaeDecodeValue: value,
          ),
        ),
      ],
    ]) {
      test('reports no full-VAE decode when $name', () async {
        restore = fake.install();

        final capabilities = await (await WebGpuImageBridge.obtain()).probe();

        expect(capabilities.supportsFullVaeDecode, isFalse);
      });
    }

    test('refuses a capabilities version other than 1', () async {
      restore = FakeWebGpuImageBridge(capabilitiesVersion: 3).install();

      await expectLater(
        (await WebGpuImageBridge.obtain()).probe(),
        _unsupported('API version 3'),
      );
    });

    for (final (name, value, text) in [
      ('a string', 'yes'.toJS, 'supported flag is yes'),
      ('a number', 1.toJS, 'supported flag is 1'),
    ]) {
      test('refuses $name as the supported flag', () async {
        restore = FakeWebGpuImageBridge(supportedValue: value).install();

        await expectLater(
          (await WebGpuImageBridge.obtain()).probe(),
          _unsupported(text),
        );
      });
    }

    test('names every unsupported reason and the unknown ones', () async {
      restore = FakeWebGpuImageBridge(
        supported: false,
        reasons: const ['SHADER_F16_UNAVAILABLE', 'FUTURE_REASON'],
      ).install();

      await expectLater(
        (await WebGpuImageBridge.obtain()).probe(),
        _unsupported(allOf(contains('shader-f16'), contains('FUTURE_REASON'))),
      );
    });

    test('says so when the bridge gives no reason', () async {
      restore = FakeWebGpuImageBridge(supported: false).install();

      await expectLater(
        (await WebGpuImageBridge.obtain()).probe(),
        _unsupported('it reports no reason'),
      );
    });

    test('turns a rejected probe into an unsupported page', () async {
      final fake = FakeWebGpuImageBridge();
      restore = fake.install();
      fake.failWith(
        'getImageGenerationCapabilities',
        'WORKER_FAILED',
        'probe broke',
      );

      await expectLater(
        (await WebGpuImageBridge.obtain()).probe(),
        _unsupported('probe broke'),
      );
    });
  });

  group('calls', () {
    late FakeWebGpuImageBridge fake;
    late WebGpuImageBridge bridge;

    setUp(() async {
      fake = FakeWebGpuImageBridge(
        files: {_url: Uint8List.fromList(List.generate(100, (i) => i))},
      );
      restore = fake.install();
      bridge = await WebGpuImageBridge.obtain();
    });

    test('prefetch reports progress and the stored size', () async {
      final progress = <(int, int?)>[];

      final bytes = await bridge.prefetch(
        _url,
        onProgress: (p) => progress.add((p.loaded, p.total)),
      );

      expect(bytes, 100);
      expect(progress, [(50, 100)]);
    });

    test('prefetch maps an abort to the abort marker', () async {
      fake.abortWith('prefetchImageModel');

      await expectLater(
        bridge.prefetch(_url, signal: AbortController().signal),
        throwsA(isA<WebGpuImageAborted>()),
      );
    });

    final failures = <String, (String, Matcher)>{
      'DOWNLOAD_FAILED': ('http 404', isA<LlamaModelException>()),
      'MODEL_NOT_PREFETCHED': ('missing', isA<LlamaModelException>()),
      'UNSUPPORTED': ('no gpu', isA<LlamaUnsupportedException>()),
      'BUSY': ('busy', isA<LlamaStateException>()),
      'DISPOSED': ('gone', isA<LlamaStateException>()),
      'WORKER_FAILED': ('trap', isA<LlamaModelException>()),
    };
    for (final MapEntry(:key, value: (message, matcher)) in failures.entries) {
      test('prefetch maps $key', () async {
        fake.failWith('prefetchImageModel', key, message);

        await expectLater(
          bridge.prefetch(_url),
          throwsA(
            allOf(
              matcher,
              isA<LlamaException>().having(
                (error) => error.message,
                'message',
                contains(message),
              ),
            ),
          ),
        );
      });
    }

    test('redacts the URL out of a bridge message', () async {
      fake.failWith(
        'prefetchImageModel',
        'DOWNLOAD_FAILED',
        'GET https://models.example.com/sdxs.gguf?token=abcdef0123456789 failed',
      );

      await expectLater(
        bridge.prefetch('$_url?token=abcdef0123456789'),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            isNot(contains('abcdef0123456789')),
          ),
        ),
      );
    });

    test('rejects a prefetch that reports no size', () async {
      fake.files[_url] = Uint8List(0);

      await expectLater(
        bridge.prefetch(_url),
        throwsA(isA<LlamaModelException>()),
      );
    });

    test('reads a range of the stored copy', () async {
      expect(await bridge.readRange(_url, 10, 3), [10, 11, 12]);
      await expectLater(
        bridge.readRange(_url, 99, 10),
        throwsA(isA<LlamaModelException>()),
      );
    });

    test('load maps an already-loaded model to a state error', () async {
      fake.failWith('loadImageModel', 'MODEL_ALREADY_LOADED', 'busy');

      await expectLater(
        bridge.load(model: _url),
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.message,
            'message',
            contains('Dispose the ImageGenerationEngine'),
          ),
        ),
      );
    });

    test('load sends the files and returns the load time', () async {
      final time = await bridge.load(model: _url, taesd: '$_url.taesd');

      expect(time, const Duration(microseconds: 12500));
      expect(fake.loadedFiles?.dartify(), {
        'model': _url,
        'taesd': '$_url.taesd',
      });
    });

    test('generate returns the pixels and reports progress', () async {
      final stages = <(String, int, int)>[];

      final image = await bridge.generate(
        const WebGpuImageRequest(
          prompt: 'p',
          negativePrompt: 'n',
          width: 8,
          height: 4,
          seed: -5,
          steps: 2,
          cfgScale: 1.5,
        ),
        onProgress: (p) => stages.add((p.stage, p.completed, p.total)),
      );

      expect(image.width, 8);
      expect(image.channels, 3);
      expect(image.pixels, hasLength(96));
      expect(stages, [
        ('sampling', 0, 2),
        ('sampling', 1, 2),
        ('sampling', 2, 2),
      ]);
      expect(fake.requests.single, {
        'prompt': 'p',
        'negativePrompt': 'n',
        'width': 8,
        'height': 4,
        'seed': -5,
        'steps': 2,
        'cfgScale': 1.5,
      });
    });

    test('generate maps an abort and a core failure', () async {
      fake.abortWith('generateImage');
      await expectLater(
        bridge.generate(_request),
        throwsA(isA<WebGpuImageAborted>()),
      );

      fake.failWith('generateImage', 'GENERATION_FAILED', 'out of memory');
      await expectLater(
        bridge.generate(_request),
        throwsA(
          isA<LlamaInferenceException>().having(
            (error) => error.message,
            'message',
            contains('out of memory'),
          ),
        ),
      );
    });

    test('generate refuses a malformed image', () async {
      globalContext
          .getProperty<JSObject>('LlamaWebGpuImageBridge'.toJS)
          .getProperty<JSObject>(
            'prototype'.toJS,
          )['generateImage'] = (() => Future<JSAny?>.value(
        JSObject()
          ..['width'] = 2.toJS
          ..['height'] = 2.toJS
          ..['channels'] = 3.toJS
          ..['pixels'] = Uint8List(5).toJS,
      ).toJS).toJS;

      await expectLater(
        bridge.generate(_request),
        throwsA(
          isA<LlamaInferenceException>().having(
            (error) => error.message,
            'message',
            contains('malformed image'),
          ),
        ),
      );
    });

    test('cancel and dispose reach the bridge once', () async {
      bridge.cancel();
      await bridge.dispose();
      bridge.cancel();
      await bridge.dispose();

      expect(
        fake.calls.where((call) => call == 'cancelImageGeneration'),
        hasLength(1),
      );
      expect(fake.disposeCount, 1);
    });
  });
}

const _request = WebGpuImageRequest(
  prompt: 'p',
  negativePrompt: '',
  width: 8,
  height: 8,
  seed: 1,
  steps: 1,
  cfgScale: 1,
);

const _methodStubs = <String>[
  'getImageGenerationCapabilities(){}',
  'prefetchImageModel(){}',
  'imageModelSize(){}',
  'readImageModelRange(){}',
  'loadImageModel(){}',
  'generateImage(){}',
  'cancelImageGeneration(){}',
  'unloadImageModel(){}',
  'dispose(){}',
];
