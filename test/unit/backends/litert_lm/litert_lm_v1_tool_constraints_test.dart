@TestOn('vm && (mac-os || linux)')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_v1_runtime.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime_client_contract.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late DynamicLibrary library;
  late DynamicLibrary callbackSkew;
  late DynamicLibrary reusedEngineAddress;
  late DynamicLibrary noErrorMessage;
  final variants = <String, DynamicLibrary>{};
  const omitFlags = <String, String>{
    'probe_abi': '-DOMIT_TOOL_CONSTRAINT_PROBE_ABI',
    'probe_fn': '-DOMIT_TOOL_CONSTRAINT_PROBE_FN',
    'set_tool_choice': '-DOMIT_OPTIONAL_ARGS_SET_TOOL_CHOICE',
    'args_create': '-DOMIT_TURN_CREATE',
    'args_delete': '-DOMIT_TURN_DELETE',
    'clear_last_error': '-DOMIT_CLEAR_LAST_ERROR',
    'abi_0': '-DTOOL_CONSTRAINT_PROBE_ABI=0',
    'abi_2': '-DTOOL_CONSTRAINT_PROBE_ABI=2',
  };

  int readInt(DynamicLibrary lib, String name) =>
      lib.lookupFunction<Int Function(), int Function()>('fixture_$name')();
  void writeInt(DynamicLibrary lib, String name, int value) =>
      lib.lookupFunction<Void Function(Int), void Function(int)>(
        'fixture_$name',
      )(value);
  String readStr(DynamicLibrary lib, String name) => lib
      .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
        'fixture_$name',
      )()
      .toDartString();

  LiteRtLmV1Runtime loaded([DynamicLibrary? selected]) {
    final runtime = LiteRtLmV1Runtime(selected ?? library);
    runtime.loadConfigured(
      '/secret/model.litertlm',
      const LiteRtLmV1EngineSettings(),
    );
    return runtime;
  }

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('litert_tool_constr_');
    Future<DynamicLibrary> build(String name, [String? flag]) async {
      final path =
          '${directory.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}';
      final result = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-pthread',
        ?flag,
        'test/fixtures/litert_lm/c_api_v1_tool_constraints.c',
        '-o',
        path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return DynamicLibrary.open(path);
    }

    library = await build('full');
    noErrorMessage = await build(
      'no_error_message',
      '-DOMIT_LAST_ERROR_MESSAGE',
    );
    callbackSkew = await build('callback_skew', '-DPROXY_ABI=1');
    reusedEngineAddress = await build(
      'reused_address',
      '-DREUSE_ENGINE_ADDRESS',
    );
    for (final entry in omitFlags.entries) {
      variants[entry.key] = await build(entry.key, entry.value);
    }
  });

  tearDownAll(() => directory.delete(recursive: true));

  setUp(() {
    writeInt(library, 'fail', 0);
    library.lookupFunction<Void Function(), void Function()>(
      'fixture_reset_tool_constraint_probe',
    )();
  });

  tearDown(() {
    expect(readInt(library, 'live'), 0);
    if (library.providesSymbol('fixture_args_live')) {
      expect(readInt(library, 'args_live'), 0);
    }
    expect(readInt(library, 'proxies'), 0);
  });

  const validWrapped =
      '[{"type":"function","function":{"name":"ping","parameters":{"type":"object","properties":{"x":{"type":"string"}}}}}]';
  const validFlat = '[{"name":"ping"}]';

  test('supports probe status 0 with wrapped, flat, and null choice', () {
    final runtime = loaded();
    expect(runtime.supportsToolCallConstraintProbe, isTrue);
    expect(
      runtime.probeToolCallConstraint(validWrapped, toolChoiceJson: '"auto"'),
      LiteRtLmToolConstraintProbeResult.supported,
    );
    expect(readInt(library, 'tool_constraint_probe_count'), 1);
    expect(readStr(library, 'tool_constraint_last_tools'), validWrapped);
    expect(readStr(library, 'tool_constraint_last_tool_choice'), '"auto"');

    expect(
      runtime.probeToolCallConstraint(validFlat, toolChoiceJson: null),
      LiteRtLmToolConstraintProbeResult.supported,
    );
    expect(readInt(library, 'tool_constraint_probe_count'), 2);
    expect(readStr(library, 'tool_constraint_last_tools'), validFlat);
    expect(readStr(library, 'tool_constraint_last_tool_choice'), '(null)');
    runtime.dispose();
  });

  for (final code in [12, 3, 9]) {
    test('probe status $code returns false without leaking paths', () {
      final runtime = loaded();
      writeInt(library, 'set_tool_constraint_probe_status', code);
      expect(
        runtime.probeToolCallConstraint(
          validWrapped,
          toolChoiceJson: '"required"',
        ),
        LiteRtLmToolConstraintProbeResult.rejected,
      );
      expect(readInt(library, 'tool_constraint_probe_count'), 1);
      runtime.dispose();
    });
  }

  test('native cancelled status is a cancellation signal', () {
    final runtime = loaded();
    addTearDown(runtime.dispose);
    writeInt(library, 'set_tool_constraint_probe_status', 1);
    expect(
      () => runtime.probeToolCallConstraint(validWrapped),
      throwsA(isA<NativeToolConstraintProbeCancelled>()),
    );
  });

  for (final status in [4, 13, 14]) {
    test('probe failure status $status is not a constraint refusal', () {
      final runtime = loaded();
      addTearDown(runtime.dispose);
      writeInt(library, 'set_tool_constraint_probe_status', status);
      expect(
        () => runtime.probeToolCallConstraint(validWrapped),
        throwsA(
          isA<LlamaInferenceException>().having(
            (error) => error.message,
            'message',
            'LiteRT-LM native tool-constraint probe failed with status $status.',
          ),
        ),
      );
    });
  }

  test('distinguishes a processor without constraints from other failures', () {
    final runtime = loaded();
    addTearDown(runtime.dispose);
    writeInt(library, 'set_tool_constraint_probe_status', 12);
    writeInt(library, 'set_tool_constraint_processor_unsupported', 1);
    expect(
      runtime.probeToolCallConstraint(validWrapped),
      LiteRtLmToolConstraintProbeResult.modelUnsupported,
    );
    writeInt(library, 'set_tool_constraint_probe_status', 3);
    expect(
      runtime.probeToolCallConstraint(validFlat),
      LiteRtLmToolConstraintProbeResult.rejected,
    );
  });

  test(
    'probe library without an error-message export fails runtime admission',
    () {
      expect(
        () => loaded(noErrorMessage),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains(
              'missing required preparation export litert_lm_get_last_error_message',
            ),
          ),
        ),
      );
      expect(readInt(noErrorMessage, 'tool_constraint_probe_count'), 0);
    },
  );

  test('a failed probe leaves no error for a later native failure', () {
    final runtime = loaded();
    addTearDown(runtime.dispose);
    writeInt(library, 'set_tool_constraint_probe_status', 3);
    expect(
      runtime.probeToolCallConstraint(validWrapped),
      LiteRtLmToolConstraintProbeResult.rejected,
    );

    // Stage 10 fails the response read without writing a native error.
    writeInt(library, 'fail', 10);
    expect(
      () => runtime.generateText('hello'),
      throwsA(
        isA<LlamaModelException>().having(
          (error) => error.message,
          'message',
          'responses_get_response_text_at failed: LiteRT-LM reported INTERNAL (13).',
        ),
      ),
    );
  });

  for (final entry in omitFlags.keys) {
    test('skew variant $entry reports unsupported and never probes', () {
      final skewed = variants[entry]!;
      final runtime = loaded(skewed);
      expect(runtime.supportsToolCallConstraintProbe, isFalse);
      expect(
        runtime.probeToolCallConstraint(validWrapped, toolChoiceJson: '"auto"'),
        LiteRtLmToolConstraintProbeResult.rejected,
      );
      expect(readInt(skewed, 'tool_constraint_probe_count'), 0);
      expect(
        () => runtime.openConfiguredConversation(
          LiteRtLmV1ConversationSettings(toolCallConstraints: true),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      runtime.dispose();
    });
  }

  test('memoizes by tool definitions and choice on a loaded engine', () {
    final runtime = loaded();
    expect(
      runtime.probeToolCallConstraint(validWrapped, toolChoiceJson: '"auto"'),
      LiteRtLmToolConstraintProbeResult.supported,
    );
    expect(
      runtime.probeToolCallConstraint(validWrapped, toolChoiceJson: '"auto"'),
      LiteRtLmToolConstraintProbeResult.supported,
    );
    expect(readInt(library, 'tool_constraint_probe_count'), 1);

    expect(
      runtime.probeToolCallConstraint(
        validWrapped,
        toolChoiceJson: '"required"',
      ),
      LiteRtLmToolConstraintProbeResult.supported,
    );
    expect(readInt(library, 'tool_constraint_probe_count'), 2);

    expect(
      runtime.probeToolCallConstraint(validFlat, toolChoiceJson: '"auto"'),
      LiteRtLmToolConstraintProbeResult.supported,
    );
    expect(readInt(library, 'tool_constraint_probe_count'), 3);

    runtime.dispose();
    expect(
      runtime.probeToolCallConstraint(validWrapped),
      LiteRtLmToolConstraintProbeResult.rejected,
    );
  });

  test('probes again when a replacement engine reuses the old address', () {
    final runtime = loaded(reusedEngineAddress);
    addTearDown(() {
      runtime.dispose();
      expect(readInt(reusedEngineAddress, 'live'), 0);
    });
    final lastEngine = reusedEngineAddress
        .lookupFunction<IntPtr Function(), int Function()>(
          'fixture_tool_constraint_last_engine',
        );
    expect(
      runtime.probeToolCallConstraint(validWrapped),
      LiteRtLmToolConstraintProbeResult.supported,
    );
    final firstAddress = lastEngine();
    expect(firstAddress, isNot(0));

    runtime.loadConfigured(
      '/secret/replacement.litertlm',
      const LiteRtLmV1EngineSettings(),
    );
    writeInt(reusedEngineAddress, 'set_tool_constraint_probe_status', 12);
    expect(
      runtime.probeToolCallConstraint(validWrapped),
      LiteRtLmToolConstraintProbeResult.rejected,
    );
    expect(readInt(reusedEngineAddress, 'tool_constraint_probe_count'), 2);
    expect(lastEngine(), firstAddress);
  });

  test(
    'client refuses the probe when the callback ABI is unsupported',
    () async {
      final runtime = LiteRtLmV1Runtime(callbackSkew);
      addTearDown(runtime.dispose);
      final client = LiteRtLmV1RuntimeClient(callbackSkew);
      addTearDown(client.dispose);
      await client.initialize(
        modelPath: '/secret/model.litertlm',
        backend: 'cpu',
        speculativeDecoding: false,
      );
      expect(readInt(callbackSkew, 'live'), 1);
      expect(runtime.supportsToolCallConstraintProbe, isTrue);
      expect(client.supportsToolCallConstraintProbe, isFalse);
      expect(
        client.probeToolCallConstraint(validWrapped),
        LiteRtLmToolConstraintProbeResult.rejected,
      );
      expect(readInt(callbackSkew, 'tool_constraint_probe_count'), 0);
    },
  );

  for (final invalidTools in <String>[
    '',
    '[]',
    '{}',
    '"x"',
    '{bad',
    '$validFlat\u0000x',
    '[{}]',
    '[{"name":"ok"},{}]',
    '[{"name":""}]',
    '[{"name":123}]',
    '[{"type":"other","function":{"name":"f"}}]',
    '[{"type":"function","function":"f"}]',
    '[{"function":{"name":"f"}}]',
    '[{"type":"function","function":{"name":""}}]',
    '[{"name":"f","type":"function"}]',
    '[{"name":"f","function":{}}]',
    '[{"name":"dup"},{"type":"function","function":{"name":"dup"}}]',
    '[{"name":"dup"},{"name":"dup"}]',
  ]) {
    test('rejects malformed tools before native probe: $invalidTools', () {
      final runtime = loaded();
      expect(
        runtime.probeToolCallConstraint(invalidTools, toolChoiceJson: '"auto"'),
        LiteRtLmToolConstraintProbeResult.rejected,
      );
      expect(readInt(library, 'tool_constraint_probe_count'), 0);
      runtime.dispose();
    });
  }

  for (final invalidChoice in <String>[
    '"none"',
    '{"type":"allowed_tools","mode":"none","tools":[]}',
    '{"allowed_tools":{"mode":"none","tools":[]}}',
    '{bad',
    '"auto"\u0000x',
  ]) {
    test('rejects invalid tool_choice before native probe: $invalidChoice', () {
      final runtime = loaded();
      expect(
        runtime.probeToolCallConstraint(
          validWrapped,
          toolChoiceJson: invalidChoice,
        ),
        LiteRtLmToolConstraintProbeResult.rejected,
      );
      expect(readInt(library, 'tool_constraint_probe_count'), 0);
      runtime.dispose();
    });
  }

  test('conversation rejects combining jsonSchema and toolCallConstraints', () {
    expect(
      () => LiteRtLmV1ConversationSettings(
        jsonSchemaConstraints: true,
        toolCallConstraints: true,
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  test(
    'conversation forwards toolCallConstraints and turn toolChoiceJson',
    () async {
      final runtime = loaded();
      final plain = runtime.openConfiguredConversation(
        LiteRtLmV1ConversationSettings(),
      );
      expect(readInt(library, 'constrained'), 0);
      expect(
        () => plain.sendText(
          'hi',
          settings: const LiteRtLmV1TurnSettings(toolChoiceJson: '"required"'),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      plain.close();

      final constrained = runtime.openConfiguredConversation(
        LiteRtLmV1ConversationSettings(toolCallConstraints: true),
      );
      expect(readInt(library, 'constrained'), 1);
      final turn = constrained.sendText(
        'hi',
        settings: const LiteRtLmV1TurnSettings(toolChoiceJson: '"required"'),
      );
      final chunks = turn.chunks.toList();
      expect(readInt(library, 'set_tool_choice_count'), 1);
      expect(readStr(library, 'last_optional_args_tool_choice'), '"required"');
      writeInt(library, 'emit', 2);
      await turn.done;
      await chunks;

      for (final bad in ['', '{bad', '"auto"\u0000x']) {
        expect(
          () => constrained.sendText(
            'hi',
            settings: LiteRtLmV1TurnSettings(toolChoiceJson: bad),
          ),
          throwsA(isA<LlamaArgumentException>()),
        );
      }
      constrained.close();
      runtime.dispose();
    },
  );

  test(
    'client forwards probe, toolCallConstraints, and toolChoiceJson',
    () async {
      final client = LiteRtLmV1RuntimeClient(library);
      expect(client.supportsToolCallConstraintProbe, isTrue);
      await client.initialize(
        modelPath: '/secret/model.litertlm',
        backend: 'cpu',
        speculativeDecoding: false,
      );
      expect(
        client.probeToolCallConstraint(
          validWrapped,
          toolChoiceJson: '"required"',
        ),
        LiteRtLmToolConstraintProbeResult.supported,
      );
      client.createConversation(toolCallConstraints: true);
      expect(readInt(library, 'constrained'), 1);
      final output = client
          .generateMessageJson(
            '{"role":"user","content":"call ping"}',
            toolChoiceJson: '"required"',
          )
          .toList();
      expect(readStr(library, 'last_optional_args_tool_choice'), '"required"');
      final text =
          '{"role":"assistant","content":[{"type":"text","text":"ok"}]}'
              .toNativeUtf8();
      try {
        library.lookupFunction<
          Void Function(Pointer<Utf8>, Bool, Int),
          void Function(Pointer<Utf8>, bool, int)
        >('fixture_client_emit')(text, true, 1);
      } finally {
        calloc.free(text);
      }
      expect((await output).join(), 'ok');
      client.dispose();
      expect(client.supportsToolCallConstraintProbe, isFalse);
    },
  );
}
