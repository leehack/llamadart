@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/loaded_module_registration.dart';
import 'package:llamadart/src/core/llama_logger.dart';
import 'package:llamadart/src/core/models/config/gpu_backend.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/cuda_runtime_fixture.dart';

void main() {
  late Directory temporary;
  late Directory modules;
  late FakeCudaHost exports;
  late _FakeModules windows;
  late List<Pointer<ggml_backend_reg>> registered;
  late bool registers;
  // What the ggml registry bindings answer with.
  late List<Pointer<ggml_backend_reg>> registry;
  late bool registryReadable;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('llamadart_win_module_');
    modules = Directory(path.join(temporary.path, 'José 홍길동'))..createSync();
    exports = FakeCudaHost();
    windows = _FakeModules(exports);
    registered = [];
    registers = true;
    registry = [];
    registryReadable = true;
    addTearDown(exports.close);
    addTearDown(() => temporary.deleteSync(recursive: true));
  });

  LlamaCppService start({bool isWindows = true}) {
    final service = LlamaCppService(
      isWindows: isWindows,
      windowsModules: windows,
      linuxVulkanProbe: () => null,
      backendModuleRegistrar: (reg) {
        registered.add(reg);
        if (registers && !registry.contains(reg)) registry.add(reg);
        return registers;
      },
    );
    // Windows asks ggml.dll for the registry through these first.
    void replace(String field, Function fallback) => reflect(
      service,
    ).setField(MirrorSystem.getSymbol(field, _library), fallback);
    replace(
      '_ggmlBackendRegCountFallback',
      () => registryReadable ? registry.length : 0,
    );
    replace('_ggmlBackendRegGetFallback', (int index) => registry[index]);
    return service;
  }

  // The service names module files for the host that runs the test.
  String fileName(String module) => Platform.isWindows
      ? 'ggml-$module.dll'
      : 'libggml-$module.${Platform.isMacOS ? 'dylib' : 'so'}';

  String bundle(String module) =>
      (File(path.join(modules.path, fileName(module)))..createSync()).path;

  bool load(LlamaCppService service, String backend) =>
      service.debugTryLoadBackendModuleForTesting(
        backend,
        moduleDirectory: modules.path,
      );

  Matcher notLoaded() => contains(
    'Backend module `vulkan` not loaded from any candidate: '
    '`ggml_backend_load` returned null (${fileName('vulkan')})',
  );

  // ggml would decode the path with the ANSI code page, so none reaches it.
  test('loads a module from a non-ASCII directory and registers it', () {
    final module = bundle('vulkan');

    expect(load(start(), 'vulkan'), isTrue);

    expect(windows.loaded, [module]);
    // By the handle, since GetModuleHandleW does not take every spelling of a
    // path that LoadLibraryW takes.
    expect(windows.symbols, contains((1, 'ggml_backend_init')));
    expect(registered, [exports.registry]);
    expect(windows.freed, isEmpty);
  });

  for (final (name, broken, says) in [
    (
      'Windows cannot load',
      (_FakeModules windows, FakeCudaHost exports) => windows.failing = true,
      'Windows could not load it',
    ),
    (
      'scores this system unsupported',
      (_FakeModules windows, FakeCudaHost exports) => exports.score = 0,
      'not supported',
    ),
    (
      'has another backend API version',
      (_FakeModules windows, FakeCudaHost exports) => exports.apiVersion = 2,
      'API version 2',
    ),
  ]) {
    test('releases and reports a module that $name', () {
      final records = <LlamaLogRecord>[];
      final level = LlamaLogger.instance.level;
      LlamaLogger.instance
        ..setLevel(LlamaLogLevel.info)
        ..setHandler(records.add);
      addTearDown(
        () => LlamaLogger.instance
          ..setLevel(level)
          ..setHandler(null),
      );
      bundle('vulkan');
      broken(windows, exports);
      final service = start();

      expect(load(service, 'vulkan'), isFalse);

      expect(registered, isEmpty);
      expect(windows.freed, hasLength(windows.failing ? 0 : 1));
      expect(service.getStartupDiagnostics().join('\n'), notLoaded());
      expect(
        records.map((record) => record.message).join('\n'),
        contains(says),
      );
    });
  }

  test('releases a module that llama.cpp does not take', () {
    bundle('vulkan');
    registers = false;

    expect(load(start(), 'vulkan'), isFalse);

    expect(windows.freed, hasLength(1));
  });

  test('tries the next candidate after a module it cannot use', () {
    final first = bundle('cpu');
    final second = bundle('cpu-haswell');
    windows.unloadable.add(first);

    expect(load(start(), 'cpu'), isTrue);

    expect(windows.loaded, [first, second]);
    expect(registered, [exports.registry]);
  });

  // load_all decodes the directory as UTF-8, but auto then asks for Vulkan by
  // path.
  test('auto loads its explicit modules by the same route', () {
    final module = bundle('vulkan');
    final service = start();
    load(service, 'nonexistent');
    windows.loaded.clear();

    reflect(service).invoke(
      MirrorSystem.getSymbol('_prepareBackendsForModelLoad', _library),
      [GpuBackend.auto],
      {#operatingSystem: 'windows', #loadAllBackends: (String? _) => true},
    );

    expect(windows.loaded, [module]);
  });

  // ggml releases the reference ggml_backend_load took for a backend it
  // already has, as after load_all or an earlier engine.
  test('releases its reference to a module registered before', () {
    bundle('vulkan');

    expect(load(start(), 'vulkan'), isTrue);
    expect(load(start(), 'vulkan'), isTrue);

    expect(registry, [exports.registry]);
    expect(windows.freed, [Pointer<Void>.fromAddress(2)]);
  });

  test('keeps a new module registered beside other backends', () {
    bundle('vulkan');
    registry.add(Pointer.fromAddress(0x10));

    expect(load(start(), 'vulkan'), isTrue);

    expect(windows.freed, isEmpty);
  });

  // Releasing on a guess could unload a registered backend.
  test('keeps the module when the registry cannot be read', () {
    bundle('vulkan');
    registry.add(exports.registry);
    registryReadable = false;

    expect(load(start(), 'vulkan'), isTrue);

    expect(windows.freed, isEmpty);
  });

  test('leaves a bare module name to the library search path', () {
    final service = start();

    reflect(service).invoke(
      MirrorSystem.getSymbol('_tryLoadBackendModule', _library),
      ['vulkan'],
    );

    expect(windows.loaded, isEmpty);
  });

  test('keeps ggml_backend_load off Windows', () {
    bundle('vulkan');

    load(start(isWindows: false), 'vulkan');

    expect(windows.loaded, isEmpty);
    expect(registered, isEmpty);
  });
}

LibraryMirror get _library =>
    reflectClass(LlamaCppService).owner as LibraryMirror;

final class _FakeModules implements WindowsModuleLoader {
  _FakeModules(this.exports);

  final FakeCudaHost exports;
  final List<String> loaded = [];
  final List<(int, String)> symbols = [];
  final List<Pointer<Void>> freed = [];
  final Set<String> unloadable = {};
  bool failing = false;

  @override
  Pointer<Void> loadModule(String modulePath) {
    loaded.add(modulePath);
    return failing || unloadable.contains(modulePath)
        ? nullptr
        : Pointer.fromAddress(loaded.length);
  }

  @override
  Pointer<Void>? moduleSymbol(Pointer<Void> module, String symbol) {
    symbols.add((module.address, symbol));
    return exports.moduleExport(loaded[module.address - 1], symbol);
  }

  @override
  void freeModule(Pointer<Void> module) => freed.add(module);
}
