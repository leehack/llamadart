@TestOn('vm && (mac-os || linux)')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/backend.dart' as backend;
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  final libraries = <String, String>{};
  late DynamicLibrary native;
  late backend.LiteRtLmRuntimeClient client;

  int count(String name) =>
      native.lookupFunction<Int Function(), int Function()>('fixture_$name')();

  void preflight(int compatibility, int engine, {int status = 0}) =>
      native.lookupFunction<
        Void Function(Int32, Int32, Int),
        void Function(int, int, int)
      >('fixture_npu_preflight')(compatibility, engine, status);

  void turnResult(int value) =>
      native.lookupFunction<Void Function(Int32), void Function(int)>(
        'fixture_npu_turn_result',
      )(value);

  void emit({String? text, bool done = false, int reason = 1}) {
    final pointer = text?.toNativeUtf8(allocator: calloc) ?? nullptr;
    try {
      native.lookupFunction<
        Void Function(Pointer<Utf8>, Bool, Int),
        void Function(Pointer<Utf8>, bool, int)
      >('fixture_client_emit')(pointer, done, reason);
    } finally {
      if (pointer != nullptr) calloc.free(pointer);
    }
  }

  backend.LiteRtLmRuntimeClient open(String fixture) {
    final path = libraries[fixture]!;
    native = DynamicLibrary.open(path);
    final client = backend.LiteRtLmRuntimeClient(libraryPath: path);
    addTearDown(() {
      client.dispose();
      expect(count('live'), 0);
    });
    return client;
  }

  Future<void> initialize({String device = 'npu'}) => client.initialize(
    modelPath: '/secret/models/m.litertlm',
    backend: device,
    speculativeDecoding: false,
  );

  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp('litert_npu_');
    addTearDown(() => directory.delete(recursive: true));
    for (final (name, source, define) in [
      ('v1', 'npu_placement', null),
      ('skew', 'npu_placement', 'NPU_ABI=2'),
      ('partial', 'npu_placement', 'OMIT_NPU_READ'),
      ('missing', 'client', null),
    ]) {
      final path =
          '${directory.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}';
      final result = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-pthread',
        if (define != null) '-D$define',
        'test/fixtures/litert_lm/c_api_v1_$source.c',
        '-o',
        path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      libraries[name] = path;
    }
  });

  test('missing, incomplete and skewed ABI keep placement unknown', () async {
    for (final (fixture, reason) in [
      ('missing', 'missing litert_lm_native_npu_abi_version'),
      ('skew', 'reports NPU placement ABI 2'),
      ('partial', 'missing litert_lm_native_npu_turn_read'),
    ]) {
      final path = libraries[fixture]!;
      final native = DynamicLibrary.open(path);
      client = backend.LiteRtLmRuntimeClient(libraryPath: path);
      addTearDown(client.dispose);
      expect(client.npuPlacement, isNull);
      await expectLater(
        initialize(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains(reason),
          ),
        ),
      );
      expect(client.npuPlacement!.engine, LiteRtLmNpuEnginePlacement.unknown);
      expect(
        client.npuPlacement!.compatibility,
        LiteRtLmNpuCompatibility.unknown,
      );
      final calls = native.lookupFunction<Int Function(Int), int Function(int)>(
        'fixture_calls',
      );
      expect(calls(3), 0);
      await initialize(device: 'cpu');
      expect(client.npuPlacement, isNull);
      expect(calls(3), 1);
    }
  });

  test(
    'preflight maps evidence and releases fallback and failing owners',
    () async {
      client = open('v1');
      final before = count('npu_preflights');
      for (final (compatibility, engine, status, expected, expectedEngine) in [
        (
          0,
          0,
          0,
          LiteRtLmNpuCompatibility.unavailable,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          1,
          0,
          0,
          LiteRtLmNpuCompatibility.compatible,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          1,
          2,
          0,
          LiteRtLmNpuCompatibility.compatible,
          LiteRtLmNpuEnginePlacement.resolvedElsewhere,
        ),
        (
          2,
          0,
          0,
          LiteRtLmNpuCompatibility.unsupportedProtocol,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          3,
          0,
          0,
          LiteRtLmNpuCompatibility.incompatible,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          100,
          100,
          0,
          LiteRtLmNpuCompatibility.unknown,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
        (
          1,
          1,
          13,
          LiteRtLmNpuCompatibility.compatible,
          LiteRtLmNpuEnginePlacement.unknown,
        ),
      ]) {
        preflight(compatibility, engine, status: status);
        await expectLater(
          initialize(),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(client.npuPlacement!.compatibility, expected);
        expect(client.npuPlacement!.engine, expectedEngine);
        expect(count('live'), 0);
      }
      expect(count('npu_preflights') - before, 7);
    },
  );

  test(
    'an admitted NPU engine requires fresh participation for every send',
    () async {
      client = open('v1');
      preflight(1, 1);
      await initialize();
      expect(client.npuPlacement!.engine, LiteRtLmNpuEnginePlacement.admitted);
      expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.none);
      expect(count('live'), 1);
      final before = count('npu_observations');
      for (final (wire, expected) in [
        (1, LiteRtLmNpuTurnPlacement.participated),
        (2, LiteRtLmNpuTurnPlacement.cpuFallback),
        (0, LiteRtLmNpuTurnPlacement.none),
        (3, LiteRtLmNpuTurnPlacement.pending),
        (4, LiteRtLmNpuTurnPlacement.aborted),
        (5, LiteRtLmNpuTurnPlacement.released),
        (99, LiteRtLmNpuTurnPlacement.none),
      ]) {
        client.createConversation();
        turnResult(wire);
        final chunks = <String>[];
        final completion = client.generate('hi').forEach(chunks.add);
        final eligible = wire == 1
            ? expectLater(completion, completes)
            : expectLater(
                completion,
                throwsA(isA<LlamaUnsupportedException>()),
              );
        expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.pending);
        expect(count('npu_live_turns'), 1);
        emit(
          text:
              '{"role":"assistant","content":[{"type":"text","text":"answer"}]}',
        );
        await Future<void>.delayed(Duration.zero);
        expect(chunks, isEmpty);
        emit(done: true);
        await eligible.timeout(const Duration(seconds: 5));
        expect(chunks, wire == 1 ? ['answer'] : isEmpty);
        expect(client.npuPlacement!.turn, expected);
        expect(count('npu_live_turns'), 0);
      }
      expect(count('npu_observations') - before, 7);
    },
  );

  test(
    'cancellation releases the turn and discards unconfirmed output',
    () async {
      client = open('v1');
      preflight(1, 1);
      await initialize();
      client.createConversation();
      turnResult(4);
      final chunks = client.generate('hi').toList();
      emit(
        text:
            '{"role":"assistant","content":[{"type":"text","text":"partial"}]}',
      );
      client.cancel();
      emit(done: true, reason: 4);
      expect(await chunks.timeout(const Duration(seconds: 5)), isEmpty);
      expect(client.npuPlacement!.turn, LiteRtLmNpuTurnPlacement.aborted);
      expect(count('npu_live_turns'), 0);
    },
  );
}
