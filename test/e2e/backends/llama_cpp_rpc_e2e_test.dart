@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_hexagon_resolver.dart'
    show dladdrNativeSymbolPath;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

typedef _AddServer = ggml_backend_reg_t Function(Pointer<Char>);

void main() {
  test(
    'loopback RPC offload matches local CPU with one and two workers',
    () async {
      final model = _requiredEnvironment('LLAMADART_RPC_MODEL');
      final bin = p.absolute(
        _requiredEnvironment('LLAMADART_RPC_BUILD_DIR'),
        'bin',
      );
      await LlamaLogging.configure(nativeLevel: LlamaLogLevel.info);

      final noWorker = LlamaEngine(LlamaBackend());
      try {
        for (final device in [ComputeDevice.auto, ComputeDevice.gpu]) {
          await expectLater(
            noWorker.loadModel(
              model,
              modelParams: ModelParams(
                preferredBackend: GpuBackend.rpc,
                device: device,
              ),
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('requires a registered RPC device'),
              ),
            ),
          );
        }
      } finally {
        await noWorker.dispose();
      }

      final first = await _Worker.start(bin);
      addTearDown(first.close);
      final second = await _Worker.start(bin);
      addTearDown(second.close);

      final runtime = dladdrNativeSymbolPath(
        Native.addressOf<NativeFunction<Size Function()>>(
          ggml_backend_dev_count,
        ).cast(),
      );
      expect(runtime, isNotNull);
      var module = p.join(bin, 'libggml-rpc.so');
      if (Platform.isMacOS) {
        final temp = await Directory.systemTemp.createTemp(
          'llamadart-rpc-client-',
        );
        addTearDown(() => temp.delete(recursive: true));
        module = (await File(
          module,
        ).copy(p.join(temp.path, 'libggml-rpc.so'))).path;
        await _run('install_name_tool', [
          '-change',
          '@rpath/libggml-base.1.dylib',
          runtime!,
          module,
        ]);
        await _run('codesign', ['--force', '--sign', '-', module]);
      }
      _registerWorkers(module, [first, second]);

      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      Future<List<GpuDeviceInfo>> rpcDevices({bool query = false}) async => [
        for (final device in await engine.listGpuDevices(
          probeBackends: query ? const [GpuBackend.rpc] : const [],
        ))
          if (device.backend == GpuBackend.rpc) device,
      ];

      final baselineListing = await rpcDevices();
      expect(baselineListing.map((device) => device.name), ['RPC0', 'RPC1']);
      expect(baselineListing.map((device) => device.memoryTotalBytes), [0, 0]);
      final probedListing = await rpcDevices(query: true);
      expect(probedListing.map((device) => device.mainGpu), [0, 1]);
      expect(probedListing.map((device) => device.description), [
        first.endpoint,
        second.endpoint,
      ]);
      expect(
        probedListing.map((device) => device.memoryTotalBytes),
        everyElement(greaterThan(0)),
      );

      for (final (params, message) in [
        (
          const ModelParams(
            preferredBackend: GpuBackend.rpc,
            splitMode: ModelSplitMode.row,
          ),
          'row',
        ),
        (
          const ModelParams(
            preferredBackend: GpuBackend.rpc,
            cpuMoeLayers: 1,
            moeCacheBytes: 1 << 20,
          ),
          'moeCacheBytes',
        ),
      ]) {
        await expectLater(
          engine.loadModel(model, modelParams: params),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains(message),
            ),
          ),
        );
      }

      Future<String> generate(
        GpuBackend backend, {
        List<int>? devices,
        List<double>? split,
        ModelSplitMode splitMode = ModelSplitMode.layer,
      }) async {
        await engine.loadModel(
          model,
          modelParams: ModelParams(
            preferredBackend: backend,
            gpuDevices: devices,
            tensorSplit: split,
            splitMode: splitMode,
            gpuLayers: backend == GpuBackend.cpu ? 0 : 99,
            contextSize: 512,
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
          ),
        );
        if (devices != null) {
          final name = await engine.getBackendName();
          expect(name, contains('RPC'));
          for (final device in devices) {
            expect(name, contains('RPC$device'));
          }
          expect(await engine.getResolvedGpuLayers(), greaterThan(0));
        }
        final text = await engine
            .generate(
              'Once upon a time',
              params: const GenerationParams(temp: 0, seed: 1, maxTokens: 24),
            )
            .join();
        expect(text.trim(), isNotEmpty);
        await engine.unloadModel();
        return text;
      }

      final control = await generate(GpuBackend.cpu);
      for (final worker in [first, second]) {
        worker.logs.clear();
      }
      expect(await generate(GpuBackend.rpc, devices: [0]), control);
      await first.expectOffload('single');
      expect(second.logs, isNot(contains(contains('[graph_compute]'))));

      for (final worker in [first, second]) {
        worker.logs.clear();
      }
      expect(
        await generate(GpuBackend.rpc, devices: [0, 1], split: [0.5, 0.5]),
        control,
      );
      await first.expectOffload('split worker 0');
      await second.expectOffload('split worker 1');
      if (Platform.isMacOS && Abi.current() == Abi.macosArm64) {
        first.logs.clear();
        expect(
          await generate(GpuBackend.auto, splitMode: ModelSplitMode.none),
          control,
        );
        await first.expectOffload('macOS auto');
      }
      await engine.dispose();
      print(
        jsonEncode({
          'model_sha256': '${await sha256.bind(File(model).openRead()).first}',
          'runtime': p.basename(runtime!),
          'os': Platform.operatingSystem,
          'cpu_parity': control,
        }),
      );
    },
  );
}

String _requiredEnvironment(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) throw StateError('Set $name');
  return value;
}

Future<void> _run(String executable, List<String> args) async {
  final result = await Process.run(executable, args);
  expect(result.exitCode, 0, reason: '$executable: ${result.stderr}');
}

void _registerWorkers(String module, List<_Worker> workers) {
  using((arena) {
    final loaded = ggml_backend_load(
      module.toNativeUtf8(allocator: arena).cast(),
    );
    expect(loaded, isNot(nullptr));
    final rpc = ggml_backend_reg_by_name(
      'RPC'.toNativeUtf8(allocator: arena).cast(),
    );
    expect(rpc, isNot(nullptr));
    expect(ggml_backend_reg_dev_count(rpc), 0);
    final pointer = ggml_backend_reg_get_proc_address(
      rpc,
      'ggml_backend_rpc_add_server'.toNativeUtf8(allocator: arena).cast(),
    );
    expect(pointer, isNot(nullptr));
    final add = pointer
        .cast<NativeFunction<_AddServer>>()
        .asFunction<_AddServer>();
    for (final worker in workers) {
      final reg = add(worker.endpoint.toNativeUtf8(allocator: arena).cast());
      expect(reg, isNot(nullptr));
      ggml_backend_register(reg);
    }
  });
}

class _Worker {
  _Worker(this.process, int port) : endpoint = '127.0.0.1:$port' {
    for (final stream in [process.stdout, process.stderr]) {
      _subscriptions.add(
        stream
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen(logs.add),
      );
    }
  }

  final Process process;
  final String endpoint;
  final logs = <String>[];
  final _subscriptions = <StreamSubscription<String>>[];

  static Future<_Worker> start(String bin) async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    final process = await Process.start(
      p.join(bin, 'ggml-rpc-server'),
      ['-H', '127.0.0.1', '-p', '$port', '-d', 'CPU', '-t', '2'],
      environment: {'GGML_RPC_DEBUG': '2'},
    );
    final worker = _Worker(process, port);
    try {
      await worker._waitFor('listening on ${worker.endpoint}');
      return worker;
    } catch (_) {
      await worker.close();
      rethrow;
    }
  }

  Future<String> _waitFor(String marker) async {
    final watch = Stopwatch()..start();
    while (watch.elapsed < const Duration(seconds: 10)) {
      final line = logs.where((line) => line.contains(marker)).firstOrNull;
      if (line != null) return line;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    fail('Worker $endpoint never logged $marker.\n${logs.join('\n')}');
  }

  Future<void> expectOffload(String phase) async {
    final allocation = await _waitFor('[alloc_buffer]');
    expect(
      allocation,
      matches(RegExp(r'remote_size: [1-9]\d*(?:\.\d+)? [KMG]?i?B')),
    );
    final tensor = await _waitFor('[set_tensor]');
    expect(tensor, matches(RegExp(r'size: [1-9]\d*(?:\.\d+)? [KMG]?i?B')));
    final graph = await _waitFor('[graph_compute]');
    await _waitFor('[free_buffer]');
    print('$phase: $allocation\n$tensor\n$graph');
  }

  Future<void> close() async {
    process.kill();
    await process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return process.exitCode;
      },
    );
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
  }
}
