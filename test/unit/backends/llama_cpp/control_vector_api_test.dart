@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/control_vector_api.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:test/test.dart';

const _version = 'llama_dart_control_vector_api_version';
const _set = 'llama_dart_set_control_vectors';

typedef _SetNative =
    Int32 Function(
      Pointer<llama_context>,
      Pointer<llama_dart_control_vector>,
      Size,
      Int32,
      Int32,
    );

// A runtime whose version function returns [version] and which lacks the
// names in [missing]. `v1.1.1-3` lacks the version function alone.
Pointer<NativeType> Function(String) _exports({
  int version = 1,
  Set<String> missing = const {},
  int Function(
    Pointer<llama_context>,
    Pointer<llama_dart_control_vector>,
    int,
    int,
    int,
  )?
  set,
}) {
  final versionCallable = NativeCallable<Uint32 Function()>.isolateLocal(
    () => version,
    exceptionalReturn: 0,
  );
  final setCallable = NativeCallable<_SetNative>.isolateLocal(
    set ?? (_, _, _, _, _) => 0,
    exceptionalReturn: -2,
  );
  addTearDown(versionCallable.close);
  addTearDown(setCallable.close);
  return (name) {
    if (missing.contains(name)) throw ArgumentError('Missing $name');
    return switch (name) {
      _version => versionCallable.nativeFunction,
      _set => setCallable.nativeFunction,
      _ => ExitTeardownApi.symbolAddress(name, isWindows: Platform.isWindows),
    };
  };
}

void main() {
  group('tryResolve', () {
    for (final version in [1, 2]) {
      test('resolves a runtime at version $version', () {
        expect(
          ControlVectorApi.tryResolve(symbol: _exports(version: version)),
          isNotNull,
        );
      });
    }

    test('a version below 1 resolves to nothing', () {
      expect(ControlVectorApi.tryResolve(symbol: _exports(version: 0)), isNull);
    });

    for (final missing in [_version, _set]) {
      test('a runtime missing $missing resolves to nothing', () {
        expect(
          ControlVectorApi.tryResolve(symbol: _exports(missing: {missing})),
          isNull,
        );
      });
    }

    test('binds the generated declarations of the bundled runtime', () {
      final api = ControlVectorApi.tryResolve(isWindows: Platform.isWindows);

      expect(api, isNotNull);
      expect(
        api!.set(nullptr, nullptr, 0, 0, 0),
        ControlVectorStatus.rejected.value,
      );
    });
  });

  test('set forwards its arguments and returns the native status', () {
    final seen = <List<int>>[];
    final api = ControlVectorApi.tryResolve(
      symbol: _exports(
        set: (context, vectors, count, start, end) {
          seen.add([context.address, vectors.address, count, start, end]);
          return -1;
        },
      ),
    )!;

    final status = api.set(
      Pointer.fromAddress(0x2000),
      Pointer.fromAddress(0x3000),
      2,
      3,
      0x7fffffff,
    );

    expect(status, -1);
    expect(seen, [
      [0x2000, 0x3000, 2, 3, 0x7fffffff],
    ]);
  });

  test('reads the wire values, and an unknown one as unusable', () {
    expect(ControlVectorStatus.fromValue(0), ControlVectorStatus.ok);
    expect(ControlVectorStatus.fromValue(-1), ControlVectorStatus.rejected);
    expect(
      ControlVectorStatus.fromValue(-2),
      ControlVectorStatus.contextUnusable,
    );
    expect(
      ControlVectorStatus.fromValue(-7),
      ControlVectorStatus.contextUnusable,
    );
  });

  group('LlamaCppObjectCalls.resolve', () {
    LlamaCppObjectCalls resolve(Pointer<NativeType> Function(String) symbol) =>
        LlamaCppObjectCalls.resolve(
          isWindows: Platform.isWindows,
          symbol: symbol,
        );

    test('uses the injected lookup', () {
      expect(resolve(_exports()).requireControlVectors(), isNotNull);
    });

    test('refuses a runtime that lacks the version function', () {
      expect(
        () => resolve(_exports(missing: {_version})).requireControlVectors(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(contains(_version), contains(_set), contains('v1.1.1-4')),
          ),
        ),
      );
    });

    test('the upstream calls have no control vectors', () {
      expect(LlamaCppObjectCalls.upstream.controlVectors, isNull);
    });
  });
}
