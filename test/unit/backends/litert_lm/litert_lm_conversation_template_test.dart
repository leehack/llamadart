@TestOn('vm && (mac-os || linux)')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:test/test.dart';

import '../../../support/suite_system_temp.dart';

Future<String> _compileFixture(Directory dir, [String? omit]) async {
  final name = omit ?? 'default';
  final library = '${dir.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}';
  final result = await Process.run('cc', [
    '-shared',
    '-fPIC',
    if (omit != null) '-DOMIT_$omit',
    'test/fixtures/litert_lm/conversation_template.c',
    '-o',
    library,
  ]);
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return library;
}

void main() {
  final suite = useSuiteSystemTemp();
  late String fullLibrary;
  late String withoutSetter;
  late String withoutRender;
  late String withoutOpaqueSampler;

  setUpAll(() async {
    final dir = suite();
    fullLibrary = await _compileFixture(dir);
    withoutSetter = await _compileFixture(dir, 'TEMPLATE_SETTER');
    withoutRender = await _compileFixture(dir, 'RENDER');
    withoutOpaqueSampler = await _compileFixture(dir, 'OPAQUE_SAMPLER');
  });

  for (final legacy in [false, true]) {
    test('native conversation template setter, legacy=$legacy', () async {
      final library = legacy ? withoutSetter : fullLibrary;
      final client = LiteRtLmRuntimeClient(libraryPath: library);
      try {
        await client.initialize(modelPath: 'fixture.litertlm', backend: 'cpu');
        if (legacy) {
          expect(
            () => client.createConversation(
              promptTemplate: 'required',
              npuBackend: true,
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                allOf(
                  contains('litert_lm_conversation_config_set_prompt_template'),
                  contains('cannot set a conversation template'),
                  contains('raw prompt generation'),
                  contains('litert-lm-native $liteRtLmReleaseTag'),
                ),
              ),
            ),
          );
          // A runtime without this optional setter still supports requests
          // which preserve its native model template.
          client.createConversation(npuBackend: true);
          expect(
            client.renderMessageToString({'role': 'user', 'content': 'Hi'}),
            '',
          );
        } else {
          const template = '{{ messages }}\n<think>\n\n</think>\n\n';
          const system =
              'Keep literal JSON: {"content":"hello"}\n'
              'and Unicode: 안녕';
          client.createConversation(
            promptTemplate: template,
            systemMessage: system,
            npuBackend: true,
          );
          final readSystem = DynamicLibrary.open(library)
              .lookupFunction<
                Pointer<Utf8> Function(),
                Pointer<Utf8> Function()
              >('fixture_system_message');
          expect(jsonDecode(readSystem().toDartString()), system);
          expect(
            client.renderMessageToString({'role': 'user', 'content': 'Hi'}),
            template,
          );
          client.createConversation(npuBackend: true);
          expect(
            client.renderMessageToString({'role': 'user', 'content': 'Hi'}),
            '',
          );
        }
      } finally {
        client.dispose();
      }
    });

    test(
      'reports whether the runtime renders messages, legacy=$legacy',
      () async {
        final library = legacy ? withoutRender : fullLibrary;
        final client = LiteRtLmRuntimeClient(libraryPath: library);
        try {
          expect(client.supportsMessageRendering, isFalse);
          await client.initialize(
            modelPath: 'fixture.litertlm',
            backend: 'cpu',
          );
          client.createConversation(npuBackend: true);
          expect(client.supportsMessageRendering, !legacy);
          if (legacy) {
            expect(
              () => client.renderMessageToString({'role': 'user'}),
              throwsArgumentError,
            );
          } else {
            expect(client.renderMessageToString({'role': 'user'}), '');
          }
        } finally {
          client.dispose();
        }
      },
    );

    test('zero temperature clamps sampler top-k, legacy=$legacy', () async {
      final library = legacy ? withoutOpaqueSampler : fullLibrary;
      final fixture = DynamicLibrary.open(library);
      final topK = fixture.lookupFunction<Int32 Function(), int Function()>(
        'fixture_top_k',
      );
      final temperature = fixture
          .lookupFunction<Float Function(), double Function()>(
            'fixture_temperature',
          );
      final samplerSets = fixture
          .lookupFunction<Int32 Function(), int Function()>(
            'fixture_sampler_sets',
          );
      final client = LiteRtLmRuntimeClient(libraryPath: library);
      try {
        final initialSamplerSets = samplerSets();
        await client.initialize(modelPath: 'fixture.litertlm', backend: 'cpu');
        client.createConversation(temperature: 0);
        expect(topK(), 1);
        expect(temperature(), 0);
        client.createConversation(temperature: 0, topK: 40);
        expect(topK(), 1);
        client.createConversation(temperature: 0, topK: 1);
        expect(topK(), 1);
        client.createConversation(temperature: 0.8, topK: 40);
        expect(topK(), 40);
        expect(temperature(), closeTo(0.8, 1e-6));
        expect(samplerSets() - initialSamplerSets, 4);
        client.createConversation(temperature: 0, topK: 40, npuBackend: true);
        expect(samplerSets() - initialSamplerSets, 4);
      } finally {
        client.dispose();
      }
    });
  }
}
