@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';

import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

const _single = 'llama_dart_sampler_init_reasoning_budget';
const _multi = 'llama_dart_sampler_init_reasoning_budget_multi';
const _primaryId = 'package:llamadart/llamadart';
const _wrapperId = 'package:llamadart/llamadart_wrapper';

LibraryMirror get _library =>
    reflectClass(LlamaCppService).owner as LibraryMirror;

Symbol _symbol(String name) => MirrorSystem.getSymbol(name, _library);

Object? _load(Pointer<NativeType> Function(String) lookup) =>
    (_library.declarations[_symbol('_ReasoningBudgetApi')]! as ClassMirror)
        .invoke(#tryLoad, [lookup])
        .reflectee;

Object? _resolve(
  LlamaCppService service, {
  required Pointer<NativeType> Function(String) lookup,
  bool requireMultiEnd = false,
  List<String> candidates = const [],
  DynamicLibrary Function(String)? open,
}) => reflect(service).invoke(_symbol('_resolveReasoningBudgetApi'), const [], {
  #assetSymbol: lookup,
  #requireMultiEnd: requireMultiEnd,
  #candidates: candidates,
  #open: ?open,
}).reflectee;

Pointer<NativeType> _missing(String name) =>
    throw ArgumentError.value(name, 'name', 'Missing export');

void main() {
  final singleAddress = Pointer<NativeType>.fromAddress(0x1000);
  final multiAddress = Pointer<NativeType>.fromAddress(0x2000);
  final multiRequired = throwsA(
    isA<LlamaUnsupportedException>().having(
      (error) => error.message,
      'message',
      allOf(contains('v1.0.0-4'), contains(_multi)),
    ),
  );

  test('missing required asset export leaves a lookup diagnostic', () {
    final requested = <String>[];
    expect(
      _load((name) {
        requested.add(name);
        return _missing(name);
      }),
      isNull,
    );
    expect(requested, [_single]);

    final service = LlamaCppService();
    for (var attempt = 0; attempt < 2; attempt++) {
      expect(
        () => _resolve(service, lookup: _missing),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains(
              'loaderDiagnostics=[lookup: required export unavailable (1 attempts)]',
            ),
          ),
        ),
      );
    }
  });

  test('null required address is treated as a missing export', () {
    expect(
      _load((name) {
        expect(name, _single);
        return nullptr;
      }),
      isNull,
    );
  });

  for (final nullMulti in [false, true]) {
    test('single-end asset with null multi address=$nullMulti is cached', () {
      Pointer<NativeType> lookup(String name) => switch (name) {
        _single => singleAddress,
        _multi when nullMulti => nullptr,
        _multi => _missing(name),
        _ => throw StateError('Unexpected symbol $name'),
      };

      final loaded = _load(lookup);
      expect(loaded, isNotNull);
      expect(reflect(loaded).getField(#initMulti).reflectee, isNull);
      expect(
        () =>
            _resolve(LlamaCppService(), lookup: lookup, requireMultiEnd: true),
        multiRequired,
      );

      final service = LlamaCppService();
      final api = _resolve(service, lookup: lookup);
      expect(api, isNotNull);
      expect(reflect(api).getField(#initMulti).reflectee, isNull);
      expect(
        () => _resolve(
          service,
          lookup: (name) => throw StateError('Repeated lookup of $name'),
          requireMultiEnd: true,
        ),
        multiRequired,
      );
    });
  }

  test('complete selected asset is cached without opening a fallback', () {
    final requested = <String>[];
    Pointer<NativeType> lookup(String name) {
      requested.add(name);
      return switch (name) {
        _single => singleAddress,
        _multi => multiAddress,
        _ => throw StateError('Unexpected symbol $name'),
      };
    }

    final service = LlamaCppService();
    final opened = <String>[];
    final api = _resolve(
      service,
      lookup: lookup,
      requireMultiEnd: true,
      candidates: const ['unexpected-fallback'],
      open: (candidate) {
        opened.add(candidate);
        throw StateError('Unexpected fallback $candidate');
      },
    );
    expect(reflect(api).getField(#initMulti).reflectee, isA<Function>());
    expect(_resolve(service, lookup: lookup, requireMultiEnd: true), same(api));
    expect(requested, [_single, _multi]);
    expect(opened, isEmpty);
  });

  test('rejected selected asset retains a compatible file fallback', () {
    final (assetPath, _) = _selectedAsset(_nativeAssets());
    expect(
      _resolve(LlamaCppService(), lookup: _missing, candidates: [assetPath]),
      isNotNull,
    );
  });

  for (final (mode, selectedId, otherId) in [
    ('primary', _primaryId, _wrapperId),
    ('windows-wrapper', _wrapperId, _primaryId),
  ]) {
    test(
      '$mode resolves its real code asset without filesystem fallbacks',
      () async {
        final assets = _nativeAssets();
        final (assetPath, mapping) = _selectedAsset(assets);
        final systemLibrary = switch (Platform.operatingSystem) {
          'macos' => '/usr/lib/libSystem.B.dylib',
          'windows' => 'kernel32.dll',
          _ => 'libc.so.6',
        };
        expect(
          DynamicLibrary.open(systemLibrary).providesSymbol(_single),
          isFalse,
        );
        mapping[selectedId] = ['absolute', assetPath];
        mapping[otherId] = [
          path.isAbsolute(systemLibrary) ? 'absolute' : 'system',
          systemLibrary,
        ];

        final temp = Directory.systemTemp.createTempSync(
          'reasoning-budget-asset-',
        );
        addTearDown(() => temp.deleteSync(recursive: true));
        final nativeAssets = File(path.join(temp.path, 'assets.json'))
          ..writeAsStringSync(jsonEncode(assets));
        final kernel = path.join(temp.path, 'checks.dill');
        final sdk = path.dirname(path.dirname(Platform.resolvedExecutable));
        final compile = await Process.run(
          path.join(
            sdk,
            'bin',
            Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime',
          ),
          [
            path.join(sdk, 'bin', 'snapshots', 'gen_kernel_aot.dart.snapshot'),
            '--platform',
            path.join(sdk, 'lib', '_internal', 'vm_platform_strong.dill'),
            '--packages',
            path.absolute('.dart_tool/package_config.json'),
            '--native-assets',
            nativeAssets.path,
            '--output',
            kernel,
            'test/fixtures/reasoning_budget_asset_checks.dart',
          ],
        );
        expect(
          compile.exitCode,
          0,
          reason: '${compile.stdout}\n${compile.stderr}',
        );

        final scratch = temp.createTempSync('cwd-');
        final result = await Process.run(
          Platform.resolvedExecutable,
          [kernel, mode, assetPath],
          workingDirectory: scratch.path,
          includeParentEnvironment: false,
          environment: Map.of(Platform.environment)
            ..remove('DYLD_LIBRARY_PATH')
            ..remove('LD_LIBRARY_PATH'),
        );
        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        final bundleHasMulti = DynamicLibrary.open(
          assetPath,
        ).providesSymbol(_multi);
        expect(
          result.stdout,
          contains(
            'REASONING_BUDGET_ASSET_DISCOVERY $mode multi=$bundleHasMulti pinned=true',
          ),
        );
      },
    );
  }
}

Map<String, dynamic> _nativeAssets() =>
    jsonDecode(
          jsonEncode(
            loadYaml(File('.dart_tool/native_assets.yaml').readAsStringSync()),
          ),
        )
        as Map<String, dynamic>;

(String, Map<String, dynamic>) _selectedAsset(Map<String, dynamic> assets) {
  final mapping =
      (assets['native-assets'] as Map)[Abi.current().toString()]
          as Map<String, dynamic>;
  final location =
      mapping[Platform.isWindows ? _wrapperId : _primaryId] as List;
  expect(location.first, 'absolute');
  return (location[1] as String, mapping);
}
