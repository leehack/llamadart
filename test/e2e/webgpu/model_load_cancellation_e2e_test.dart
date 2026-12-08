/// Cancelling an opt-in WasmFS (fetch-backed) GGUF load on the pinned bridge.
///
/// Run the web-model-load-cancel scenario with the chrome-webgpu platform; it
/// fetches the pinned assets into build/web_model_load_cancel/bridge and the
/// v0.1.98 assets into build/web_model_load_cancel/bridge_legacy, and passes a
/// small GGUF in LLAMADART_WEB_LOAD_CANCEL_MODEL. A hybrid-isolate server
/// holds one model response per case so the cancel lands while it is in
/// flight; the server closing the held socket is the proof the bridge stopped
/// the transfer.
@TestOn('browser')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' show window;

const String _assetsPath = '../../../build/web_model_load_cancel/bridge/';
const String _legacyAssetsPath =
    '../../../build/web_model_load_cancel/bridge_legacy/';
const int _chunkBytes = 4 * 1024 * 1024;

void main() {
  late String base;
  late JSFunction constructor;
  late JSFunction legacyConstructor;
  late List<String> warnings;

  Future<JSFunction> importBridge(String path) async {
    final assets = Uri.base.resolve(path);
    final module = await importModule(
      assets.resolve('llama_webgpu_bridge.js').toString().toJS,
    ).toDart;
    return module['LlamaWebGpuBridge']! as JSFunction;
  }

  setUpAll(() async {
    constructor = await importBridge(_assetsPath);
    legacyConstructor = await importBridge(_legacyAssetsPath);
    final server = spawnHybridUri('fixtures/held_model_server.dart');
    addTearDown(() => server.sink.close());
    final port = await server.stream.first as int;
    base = 'http://127.0.0.1:$port';
  });

  setUp(() async {
    await LlamaLogging.configure(level: LlamaLogLevel.warn);
    addTearDown(LlamaLogging.configure);
    final console = globalContext['console'] as JSObject;
    final originalWarn = console['warn'];
    warnings = <String>[];
    console['warn'] = ((JSAny? message) {
      warnings.add(message.dartify().toString());
    }).toJS;
    addTearDown(() => console['warn'] = originalWarn);
    final global = globalContext;
    global['__llamadartBridgeForceRemoteFetchBackend'] = true.toJS;
    global['__llamadartBridgeRemoteFetchChunkBytes'] = _chunkBytes.toJS;
    addTearDown(() {
      global.delete('__llamadartBridgeForceRemoteFetchBackend'.toJS);
      global.delete('__llamadartBridgeRemoteFetchChunkBytes'.toJS);
    });
  });

  for (final (variant, memory64) in [('wasm32', false), ('memory64', true)]) {
    group(variant, () {
      late LlamaEngine engine;
      late ModelDownloadCancelToken token;

      setUp(() {
        token = ModelDownloadCancelToken();
        engine = _engine(constructor, Uri.base.resolve(_assetsPath));
        addTearDown(engine.dispose);
      });

      for (final hold in ['head', 'body', 'second']) {
        test(
          'held $hold response closes on cancel and the engine reloads',
          () async {
            final name = '$variant-$hold';
            final load = _load(
              engine,
              '$base/model.gguf?cancel=$name&hold=$hold',
              memory64,
              token,
            );
            final outcome = expectLater(
              load,
              throwsA(isA<LlamaStateException>()),
            );
            await _waitForEvent(base, name, 'held');
            await _mark(base, name, 'cancel');
            token.cancel();
            await _waitForEvent(base, name, 'held-closed');
            await outcome;
            await _mark(base, name, 'settled');
            await Future<void>.delayed(const Duration(seconds: 2));

            final events = await _events(base, name);
            print('RESULT model_load_cancel $name ${jsonEncode(events)}');
            expect(
              events.map((e) => e['event']),
              isNot(contains('release')),
              reason: 'The bridge must close the held connection itself.',
            );
            final afterCancel = events
                .skipWhile((e) => e['event'] != 'cancel')
                .where((e) => e['event'] == 'request');
            expect(afterCancel, isEmpty);
            expect(warnings.where((w) => w.contains('WasmFS')), isEmpty);

            await _load(
              engine,
              '$base/model.gguf?cancel=$name-after',
              memory64,
              ModelDownloadCancelToken(),
            );
            final metadata = await engine.getMetadata();
            expect(metadata['llamadart.webgpu.model_source'], 'network-fetch');
            expect(
              metadata['llamadart.webgpu.runtime_notes'],
              contains('model_fetch_backend_cancel_armed'),
            );
          },
        );
      }

      test(
        'a token cancelled before the load sends no model request',
        () async {
          final name = '$variant-before';
          token.cancel();
          await expectLater(
            _load(engine, '$base/model.gguf?cancel=$name', memory64, token),
            throwsA(isA<LlamaStateException>()),
          );
          final events = await _events(base, name);
          expect(events.where((e) => e['event'] == 'request'), isEmpty);
          expect(warnings.where((w) => w.contains('WasmFS')), isEmpty);
        },
      );
    });
  }

  test('v0.1.98 assets keep the held transfer open and warn', () async {
    const name = 'legacy-body';
    final engine = _engine(
      legacyConstructor,
      Uri.base.resolve(_legacyAssetsPath),
    );
    addTearDown(engine.dispose);
    final token = ModelDownloadCancelToken();
    final load = _load(
      engine,
      '$base/model.gguf?cancel=$name&hold=body',
      false,
      token,
    );
    var settled = false;
    final outcome = expectLater(load, throwsA(isA<LlamaStateException>()));
    unawaited(load.then((_) => settled = true, onError: (_) => settled = true));
    await _waitForEvent(base, name, 'held');
    await _mark(base, name, 'cancel');
    token.cancel();
    await Future<void>.delayed(const Duration(seconds: 3));

    var events = await _events(base, name);
    expect(events.map((e) => e['event']), isNot(contains('held-closed')));
    expect(settled, isFalse);
    expect(
      warnings.where((w) => w.contains('WasmFS') && w.contains('v0.1.99+')),
      hasLength(1),
    );

    await _release(base, name);
    await outcome;
    events = await _events(base, name);
    print('RESULT model_load_cancel $name ${jsonEncode(events)}');
  }, timeout: const Timeout(Duration(minutes: 5)));
}

LlamaEngine _engine(JSFunction bridgeClass, Uri assets) {
  String asset(String file) => assets.resolve(file).toString();
  return LlamaEngine(
    WebGpuLlamaBackend(
      bridgeFactory: ([_]) => bridgeClass.callAsConstructor<LlamaWebGpuBridge>(
        JSObject()
          ..['disableWorker'] = false.toJS
          ..['workerUrl'] = asset('llama_webgpu_bridge_worker.js').toJS
          ..['coreModuleUrl'] = asset('llama_webgpu_core.js').toJS
          ..['wasmUrl'] = asset('llama_webgpu_core.wasm').toJS
          ..['coreModuleUrlMem64'] = asset('llama_webgpu_core_mem64.js').toJS
          ..['wasmUrlMem64'] = asset('llama_webgpu_core_mem64.wasm').toJS,
      ),
    ),
  );
}

Future<void> _load(
  LlamaEngine engine,
  String url,
  bool memory64,
  ModelDownloadCancelToken token,
) => engine.setModel(
  LlamaModel(ModelSource.parse(url)),
  params: ModelParams(
    contextSize: 256,
    gpuLayers: 0,
    preferredBackend: GpuBackend.cpu,
    numberOfThreads: 2,
    numberOfThreadsBatch: 2,
    preferMemory64: memory64,
  ),
  download: ModelLoadOptions(cancelToken: token),
);

Future<List<Map<String, dynamic>>> _control(
  String base,
  String path,
  String name, [
  String? event,
]) async {
  final uri = Uri.parse(
    '$base/$path',
  ).replace(queryParameters: {'name': name, 'event': ?event});
  final response = await window.fetch(uri.toString().toJS).toDart;
  final body = jsonDecode((await response.text().toDart).toDart) as Map;
  return (body['events'] as List)
      .cast<Map<String, dynamic>>()
      .where((e) => e['name'] == name)
      .toList();
}

Future<List<Map<String, dynamic>>> _events(String base, String name) =>
    _control(base, 'hold-events', name);

Future<void> _mark(String base, String name, String event) =>
    _control(base, 'hold-mark', name, event);

Future<void> _release(String base, String name) =>
    _control(base, 'hold-release', name);

Future<void> _waitForEvent(String base, String name, String event) async {
  final deadline = DateTime.now().add(const Duration(seconds: 60));
  while (DateTime.now().isBefore(deadline)) {
    final events = await _events(base, name);
    if (events.any((e) => e['event'] == event)) return;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  fail('Timed out waiting for "$event" on $name.');
}
