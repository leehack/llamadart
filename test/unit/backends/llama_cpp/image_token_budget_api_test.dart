@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/image_token_budget_api.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:test/test.dart';

const _version = 'llama_dart_image_token_budget_api_version';
const _probe = 'llama_dart_mtmd_supports_image_token_budget';

typedef _Probe = Int32 Function(Pointer<Char>, Int32, Int32);

void main() {
  late Map<String, Pointer<NativeType>> exports;
  late List<(int, int, int)> calls;
  late int apiVersion;

  setUp(() {
    apiVersion = 1;
    calls = [];
    final version = NativeCallable<Uint32 Function()>.isolateLocal(
      () => apiVersion,
      exceptionalReturn: 0,
    );
    final probe = NativeCallable<_Probe>.isolateLocal((
      Pointer<Char> path,
      int min,
      int max,
    ) {
      calls.add((path.address, min, max));
      return 2;
    }, exceptionalReturn: -1);
    addTearDown(version.close);
    addTearDown(probe.close);
    exports = {_version: version.nativeFunction, _probe: probe.nativeFunction};
  });

  Pointer<NativeType> resolve(String name) =>
      exports[name] ?? (throw ArgumentError.value(name, 'name', 'missing'));

  test('does not resolve v1.1.1-3 even when it exports the budget probe', () {
    exports.remove(_version);
    expect(ImageTokenBudgetApi.tryResolve(symbol: resolve), isNull);
    expect(calls, isEmpty);
  });

  test('refuses version 0 even when both exports exist', () {
    apiVersion = 0;
    expect(ImageTokenBudgetApi.tryResolve(symbol: resolve), isNull);
    expect(calls, isEmpty);
  });

  test('refuses an exported version without the probe', () {
    exports.remove(_probe);
    expect(ImageTokenBudgetApi.tryResolve(symbol: resolve), isNull);
  });

  test('accepts a later version and forwards path and bounds to the probe', () {
    apiVersion = 2;
    final api = ImageTokenBudgetApi.tryResolve(symbol: resolve)!;
    final path = Pointer<Char>.fromAddress(0x1000);
    expect(api.supports(path, 32, 256), 2);
    expect(calls, [(path.address, 32, 256)]);
  });

  test('resolves both functions in the bundled runtime', () {
    final api = ImageTokenBudgetApi.tryResolve(isWindows: Platform.isWindows);
    expect(api, isNotNull);
    expect(api!.supports(nullptr, 0, 256), -1);
  });

  test('guarded calls use the provided symbol resolver for both exports', () {
    final isWindows = Platform.isWindows;
    Pointer<NativeType> symbol(String name) {
      if (name == _version || name == _probe) return resolve(name);
      try {
        return ExitTeardownApi.symbolAddress(name, isWindows: isWindows);
      } on ArgumentError {
        return NativeBarrierApi.symbolAddress(name, isWindows: isWindows);
      }
    }

    final guarded = LlamaCppObjectCalls.resolve(
      isWindows: isWindows,
      symbol: symbol,
    );
    expect(guarded.requireImageTokenBudget().supports(nullptr, 0, 64), 2);
    expect(calls, [(0, 0, 64)]);

    exports.remove(_version);
    final old = LlamaCppObjectCalls.resolve(
      isWindows: isWindows,
      symbol: symbol,
    );
    expect(
      old.requireImageTokenBudget,
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(calls, hasLength(1));
  });

  test('decodes the wire statuses and treats unknown values as errors', () {
    expect(ImageTokenBudgetStatus.fromValue(-1), ImageTokenBudgetStatus.error);
    expect(
      ImageTokenBudgetStatus.fromValue(0),
      ImageTokenBudgetStatus.unsupported,
    );
    expect(
      ImageTokenBudgetStatus.fromValue(1),
      ImageTokenBudgetStatus.supported,
    );
    expect(
      ImageTokenBudgetStatus.fromValue(2),
      ImageTokenBudgetStatus.outOfRange,
    );
    expect(ImageTokenBudgetStatus.fromValue(99), ImageTokenBudgetStatus.error);
  });
}
