@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/context_threadpool_api.dart';
import 'package:test/test.dart';

const _symbols = [
  'llama_dart_threadpool_api_version',
  'llama_dart_context_attach_threadpool',
];

final _context = Pointer<llama_context>.fromAddress(0x2000);

// Stands for a runtime whose version function returns [version]. The attach
// export is a different function, which only has to exist: the probe never
// calls it.
Pointer<NativeType> Function(String) _exports(
  NativeCallable<Uint32 Function()> version,
  NativeCallable<Int32 Function(Pointer<llama_context>, Uint32)> attach, {
  Set<String> missing = const {},
  List<String>? requested,
}) {
  return (name) {
    requested?.add(name);
    if (missing.contains(name)) throw ArgumentError('Missing $name');
    return name == 'llama_dart_threadpool_api_version'
        ? version.nativeFunction
        : attach.nativeFunction;
  };
}

NativeCallable<Uint32 Function()> _version(int value) {
  final version = NativeCallable<Uint32 Function()>.isolateLocal(
    () => value,
    exceptionalReturn: 0,
  );
  addTearDown(version.close);
  return version;
}

NativeCallable<Int32 Function(Pointer<llama_context>, Uint32)> _attach(
  int Function(Pointer<llama_context>, int) body,
) {
  final attach =
      NativeCallable<
        Int32 Function(Pointer<llama_context>, Uint32)
      >.isolateLocal(body, exceptionalReturn: -1);
  addTearDown(attach.close);
  return attach;
}

void main() {
  group('tryResolve', () {
    test('resolves a runtime that exports both functions at version 1', () {
      expect(
        ContextThreadpoolApi.tryResolve(
          symbol: _exports(_version(1), _attach((_, _) => 1)),
        ),
        isNotNull,
      );
    });

    test('accepts a later version', () {
      expect(
        ContextThreadpoolApi.tryResolve(
          symbol: _exports(_version(2), _attach((_, _) => 1)),
        ),
        isNotNull,
      );
    });

    test('a version below 1 resolves to nothing', () {
      expect(
        ContextThreadpoolApi.tryResolve(
          symbol: _exports(_version(0), _attach((_, _) => 1)),
        ),
        isNull,
      );
    });

    test('a runtime that predates the pools resolves to nothing', () {
      final requested = <String>[];
      expect(
        ContextThreadpoolApi.tryResolve(
          symbol: _exports(
            _version(1),
            _attach((_, _) => 1),
            missing: {..._symbols},
            requested: requested,
          ),
        ),
        isNull,
      );
      expect(requested, ['llama_dart_threadpool_api_version']);
    });

    for (final missing in _symbols) {
      test('a runtime missing $missing resolves to nothing', () {
        expect(
          ContextThreadpoolApi.tryResolve(
            symbol: _exports(
              _version(1),
              _attach((_, _) => 1),
              missing: {missing},
            ),
          ),
          isNull,
        );
      });
    }

    test('binds the generated declarations of the bundled runtime', () {
      final api = ContextThreadpoolApi.tryResolve(
        isWindows: Platform.isWindows,
      );

      expect(api, isNotNull);
      expect(api!.attachThreadpool(nullptr, ContextThreadpoolApi.poll), -1);
    });
  });

  group('attachThreadpool', () {
    test('passes the context and the poll level to the native function', () {
      final seen = <(int, int)>[];
      final api = ContextThreadpoolApi.tryResolve(
        symbol: _exports(
          _version(1),
          _attach((context, poll) {
            seen.add((context.address, poll));
            return 1;
          }),
        ),
      )!;

      expect(api.attachThreadpool(_context, ContextThreadpoolApi.poll), 1);

      expect(seen, [(_context.address, ContextThreadpoolApi.poll)]);
    });
  });

  group('ContextThreadpoolStatus', () {
    test('keeps the wire values of the wrapper', () {
      expect(ContextThreadpoolStatus.attached.value, 1);
      expect(ContextThreadpoolStatus.unavailable.value, 0);
      expect(ContextThreadpoolStatus.failed.value, -1);
    });

    test('reads a value a later release adds as a failure', () {
      expect(
        ContextThreadpoolStatus.fromValue(1),
        ContextThreadpoolStatus.attached,
      );
      expect(
        ContextThreadpoolStatus.fromValue(0),
        ContextThreadpoolStatus.unavailable,
      );
      expect(
        ContextThreadpoolStatus.fromValue(-1),
        ContextThreadpoolStatus.failed,
      );
      expect(
        ContextThreadpoolStatus.fromValue(7),
        ContextThreadpoolStatus.failed,
      );
    });
  });
}
