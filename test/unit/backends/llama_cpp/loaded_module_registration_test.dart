@TestOn('vm')
library;

import 'dart:ffi';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/loaded_module_registration.dart';
import 'package:test/test.dart';

import '../../../support/cuda_runtime_fixture.dart';

void main() {
  const module = r'C:\José 홍길동\ggml-cuda.dll';
  late FakeCudaHost host;
  late List<Pointer<ggml_backend_reg>> registered;
  late bool registers;

  setUp(() {
    host = FakeCudaHost();
    registered = [];
    registers = true;
    addTearDown(host.close);
  });

  String? register() => registerLoadedBackendModule(
    module,
    moduleExport: host.moduleExport,
    register: (reg) {
      registered.add(reg);
      return registers;
    },
  );

  test('registers what ggml_backend_init of the loaded module returns', () {
    expect(register(), isNull);
    expect(host.exportsAsked, contains((module, 'ggml_backend_init')));
    expect(registered, [host.registry]);
  });

  test('registers a module that scores this system supported', () {
    host.score = 1;

    expect(register(), isNull);
    expect(registered, [host.registry]);
  });

  for (final (name, broken, says) in [
    (
      'exports no ggml_backend_init',
      (FakeCudaHost host) => host.exportsInit = false,
      'no ggml_backend_init',
    ),
    (
      'returns no backend',
      (FakeCudaHost host) => host.initReturnsNull = true,
      'returned null',
    ),
    (
      'has another backend API version',
      (FakeCudaHost host) => host.apiVersion = 2,
      'API version 2',
    ),
    (
      'scores this system unsupported',
      (FakeCudaHost host) => host.score = 0,
      'not supported',
    ),
  ]) {
    test('does not register a module that $name', () {
      broken(host);

      expect(register(), contains(says));
      expect(registered, isEmpty);
    });
  }

  test('reports a registry that takes no backend', () {
    registers = false;

    expect(register(), contains('ggml_backend_register'));
  });
}
