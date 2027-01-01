@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/image_catalog.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_catalog.dart';
import '../../../tool/testing/test_matrix.dart';
import '../../../tool/testing/validation/bundle.dart';
import 'support/validation_coverage.dart';

const registryPath =
    'packages/llamadart_validation/assets/capability_coverage.json';

Map<String, dynamic> registry() =>
    jsonDecode(File(registryPath).readAsStringSync()) as Map<String, dynamic>;

String? packFor(String surface) =>
    (registry()['mappings'] as List).cast<Map>().singleWhere(
          (entry) => (entry['surfaces'] as List).contains(surface),
        )['pack']
        as String?;

Map exemptionFor(String surface) {
  final mapping = (registry()['mappings'] as List).cast<Map>().singleWhere(
    (entry) => (entry['surfaces'] as List).contains(surface),
  );
  return mapping['exemption'] as Map;
}

void main() {
  test('tracks custom image sigmas under #1070 and records local parity', () {
    final exemption = exemptionFor(
      'capability:ImageGenerationCapabilities.supportsCustomSigmas',
    );
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/1070',
    );
    expect(exemption['id'], 'image-custom-sigmas');
    expect(testMatrixRows.map((row) => row.id), contains(exemption['id']));
  });

  test('tracks image sampling selector capabilities under #1232', () {
    for (final name in ['supportedSamplers', 'supportedSchedulers']) {
      expect(
        exemptionFor('capability:ImageGenerationCapabilities.$name')['issue'],
        'https://github.com/leehack/llamadart/issues/1232',
      );
    }
  });

  test('tracks local Diffusers qualification under #1219', () {
    final exemption = exemptionFor(
      'capability:ImageGenerationCapabilities.supportsLocalDiffusersDirectories',
    );
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/1219',
    );
    expect(exemption['id'], 'image-local-diffusers');
    expect(testMatrixRows.map((row) => row.id), contains(exemption['id']));
  });

  final root = Directory.current;

  test('LoRA and text embedding profiles have executable pack mappings', () {
    final packs = (registry()['packs'] as List).cast<Map>();
    final lora = packs.singleWhere((pack) => pack['id'] == 'lora');
    expect(lora['cases'], [
      'L01.apply_and_scale',
      'L02.remove_and_clear',
      'L03.guards',
    ]);
    expect(lora['profiles'], [
      'assets/profiles/lora-gguf-cpu.json',
      'assets/profiles/lora-litert-cpu.json',
    ]);
    for (final surface in [
      'api:LlamaEngine.clearLoras',
      'api:LlamaEngine.removeLora',
      'api:LlamaEngine.removeLoraSource',
      'api:LlamaEngine.setLora',
      'api:LlamaEngine.setLoraSource',
      'matrix:LoRA',
    ]) {
      expect(packFor(surface), 'lora', reason: surface);
    }

    final textEmbedding = packs.singleWhere(
      (pack) => pack['id'] == 'text_embedding_profiles',
    );
    expect(textEmbedding['cases'], [
      'X01.raw_and_profile',
      'X02.matryoshka',
      'X03.guards',
    ]);
    expect(textEmbedding['profiles'], [
      'assets/profiles/text-embedder-gguf-cpu.json',
    ]);
    for (final surface in [
      'api:LlamaTextEmbedder.new',
      'api:LlamaTextEmbedder.engine',
      'api:LlamaTextEmbedder.profile',
      'api:LlamaTextEmbedder.dimensions',
      'api:LlamaTextEmbedder.normalize',
      'api:LlamaTextEmbedder.embed',
      'api:LlamaTextEmbedder.embedBatch',
      'matrix:Text task helpers and Matryoshka',
    ]) {
      expect(packFor(surface), 'text_embedding_profiles', reason: surface);
    }
  });

  test('GPU placement evidence identifies the measured PowerVR devices', () {
    final mappings = (registry()['mappings'] as List).cast<Map>();
    final mapping = mappings.singleWhere(
      (entry) => (entry['exemption'] as Map?)?['id'] == 'gpu-device-placement',
    );
    final reason = (mapping['exemption'] as Map)['reason'] as String;
    expect(
      reason,
      allOf(
        contains(
          'Pixel 11 (Tensor G6) measurements: https://github.com/leehack/llamadart/pull/2384.',
        ),
        contains(
          'Separate Tensor G5 report: https://github.com/ggml-org/llama.cpp/issues/28502.',
        ),
      ),
    );
  });

  test('both focused LiteRT profiles are registered for exact Unicode', () {
    final pack = (registry()['packs'] as List).cast<Map>().singleWhere(
      (entry) => entry['id'] == 'unicode',
    );
    expect(pack['cases'], ['C02.unicode', 'C02.generate']);
    expect(
      pack['profiles'],
      unorderedEquals([
        'assets/profiles/chat-litert-cpu-unicode.json',
        'assets/profiles/chat-litert-gpu-unicode.json',
      ]),
    );
  });

  test('multimodal chat maps both modalities and projector lifecycle', () {
    final data = registry();
    final pack = (data['packs'] as List).cast<Map>().singleWhere(
      (entry) => entry['id'] == 'multimodal_chat',
    );
    expect(pack['cases'], ['V01.image', 'V02.audio', 'V03.projector']);
    expect(pack['profiles'], [
      'assets/profiles/multimodal-chat-gemma4-cpu.json',
    ]);
    final mappings = (data['mappings'] as List).cast<Map>();
    final mapping = mappings.singleWhere(
      (entry) => (entry['surfaces'] as List).contains('matrix:Multimodal'),
    );
    expect(mapping['pack'], 'multimodal_chat');
    expect(mapping['exemption'], isNull);
  });

  test('tool-result image coverage binds native profiles and WebGPU', () {
    final data = registry();
    final tools = (data['packs'] as List).cast<Map>().singleWhere(
      (entry) => entry['id'] == 'tools',
    );
    expect(tools['cases'], contains('M01.tool_result_image'));
    expect(
      tools['profiles'],
      containsAll([
        'assets/profiles/qwen3vl-gguf-cpu.json',
        'assets/profiles/qwen3vl-gguf-metal.json',
        'assets/profiles/qwen3vl-gguf-webgpu.json',
      ]),
    );
    final mappings = (data['mappings'] as List).cast<Map>();
    Map mappingFor(String surface) => mappings.singleWhere(
      (entry) => (entry['surfaces'] as List).contains(surface),
    );
    final capability = mappingFor(
      'capability:LlamaEngineCapabilities.toolResultMedia',
    );
    expect(capability['pack'], 'tools');
    final audioRow = testMatrixRows.singleWhere(
      (row) => row.id == 'tool-result-audio-smoke',
    );
    expect(capability['notes'], contains(audioRow.id));
    final media = mappingFor('matrix:Tool-result media');
    expect(media['pack'], 'tools');
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'web-tool-result-image',
    );
    expect(media['notes'], contains(row.id));
  });

  test('video input binds both desktop video cases', () {
    expect(packFor('matrix:Video'), 'desktop_video');
    expect(packFor('api:LlamaEngine.supportsVideo'), 'desktop_video');
    final packs = (registry()['packs'] as List).cast<Map>();
    final pack = packs.singleWhere((entry) => entry['id'] == 'desktop_video');
    expect(pack['cases'], ['Y01.video_parity', 'Y02.video_sampling']);
    expect(pack['profiles'], ['assets/profiles/video-gemma4-cpu.json']);
  });

  for (final target in ['android', 'ios', 'web']) {
    test(
      'desktop video rejects a $target bundle before provider work',
      () async {
        final scratch = Directory.systemTemp.createTempSync(
          'video-bundle-gate-',
        );
        addTearDown(() => scratch.deleteSync(recursive: true));
        await expectLater(
          buildValidationBundle(
            root.path,
            target,
            p.join(scratch.path, 'bundle'),
            profile: 'video-gemma4-cpu',
            execute: (_, _, {directory, timeout, environment}) =>
                throw StateError('Desktop video reached the bundle executor'),
          ),
          throwsA(
            isA<UnsupportedError>().having(
              (error) => error.message,
              'message',
              'The video profile requires a supported desktop ABI.',
            ),
          ),
        );
      },
    );
  }

  test('the LiteRT-LM Web thinking exemption names its local scenario', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'litert-lm-web-thinking',
    );
    expect(row.command, contains('--scenario ${row.id}'));
    final exemption = exemptionFor('matrix:LiteRT-LM Web thinking switch');
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/3233',
    );
    expect(exemption['reason'], contains(row.id));
  });

  test('LiteRT-LM Web history and tool rows bind the Web CPU profile', () {
    final data = registry();
    final packs = (data['packs'] as List).cast<Map>();
    for (final id in ['history', 'tools']) {
      expect(
        packs.singleWhere((pack) => pack['id'] == id)['profiles'],
        contains('assets/profiles/chat-litert-web-cpu.json'),
        reason: id,
      );
    }
    expect(
      packFor('capability:LlamaEngineCapabilities.supportsMultiTurnChat'),
      'history',
    );
    expect(packFor('matrix:Multi-turn ChatSession'), 'history');
    expect(packFor('matrix:Tool calling'), 'tools');
    final exemptions = {
      for (final mapping in (data['mappings'] as List).cast<Map>())
        if (mapping['exemption'] case final Map exemption)
          exemption['id'] as String,
    };
    expect(
      exemptions,
      isNot(
        anyOf(
          contains('litert-web-text-history-profile'),
          contains('litert-web-tool-calling-profile'),
          contains('web-tool-result-image-profile'),
        ),
      ),
    );
  });

  test('Web rows need a profile on their backend in the bound pack', () {
    for (final (pack, profile, surface) in [
      (
        'history',
        'assets/profiles/chat-litert-web-cpu.json',
        'matrix:Multi-turn ChatSession',
      ),
      (
        'history',
        'assets/profiles/chat-litert-web-cpu.json',
        'capability:LlamaEngineCapabilities.supportsMultiTurnChat',
      ),
      (
        'tools',
        'assets/profiles/chat-litert-web-cpu.json',
        'matrix:Tool calling',
      ),
      (
        'tools',
        'assets/profiles/qwen3vl-gguf-webgpu.json',
        'matrix:Tool-result media',
      ),
    ]) {
      final data = registry();
      final entry = (data['packs'] as List).cast<Map>().singleWhere(
        (entry) => entry['id'] == pack,
      );
      entry['profiles'] = [
        for (final listed in entry['profiles'] as List)
          if (listed != profile) listed,
      ];
      expect(
        coverageErrors(root, data, validationSurfaces(root)),
        contains(startsWith(surface)),
        reason: '$pack without $profile',
      );
    }
    final data = registry();
    final mapping = (data['mappings'] as List).cast<Map>().singleWhere(
      (entry) => (entry['surfaces'] as List).contains('matrix:Tool calling'),
    );
    mapping['pack'] = 'history';
    expect(
      coverageErrors(root, data, validationSurfaces(root)),
      contains('matrix:Tool calling needs a web_cpu profile in tools'),
    );
  });

  test('a pack lists each profile once', () {
    final data = registry();
    final tools = (data['packs'] as List).cast<Map>().singleWhere(
      (entry) => entry['id'] == 'tools',
    );
    tools['profiles'] = [
      ...tools['profiles'] as List,
      'assets/profiles/chat-litert-web-cpu.json',
    ];
    expect(
      coverageErrors(root, data, validationSurfaces(root)),
      contains('tools: duplicate profile'),
    );
  });

  test('extended native samplers and DRY map to the locked CPU pack', () {
    final data = registry();
    final pack = (data['packs'] as List).cast<Map>().singleWhere(
      (entry) => entry['id'] == 'sampler_controls',
    );
    expect(
      pack['cases'],
      containsAll([
        'G10.typical_p',
        'G11.top_n_sigma',
        'G12.xtc',
        'G13.dynamic_temperature',
        'G14.mirostat',
        'G15.dry',
      ]),
    );
    for (final surface in [
      'matrix:typicalP, topNSigma, xtcProbability/xtcThreshold, '
          'dynatempRange/dynatempExponent, mirostat/mirostatTau/mirostatEta',
      'matrix:dryMultiplier, dryBase, dryAllowedLength, dryPenaltyLastN, '
          'drySequenceBreakers',
    ]) {
      final mapping = (data['mappings'] as List).cast<Map>().singleWhere(
        (entry) => (entry['surfaces'] as List).contains(surface),
      );
      expect(mapping['pack'], 'sampler_controls', reason: surface);
      expect(mapping['exemption'], isNull, reason: surface);
    }
    final dry = (data['mappings'] as List).cast<Map>().singleWhere(
      (entry) => (entry['surfaces'] as List).any(
        (surface) => (surface as String).startsWith('matrix:dryMultiplier'),
      ),
    );
    expect(
      dry['notes'],
      allOf(contains('gemma4-grammar-sampling'), contains('thinking budget')),
    );
    expect(
      testMatrixRows.map((row) => row.id),
      contains('gemma4-grammar-sampling'),
    );
  });

  test('the registry note names the models and backends the native JSON '
      'Schema scenario qualifies', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'litert-lm-json-schema',
    );
    List<String> listed(String label) => RegExp(
      '$label \\(([^)]*)\\)',
    ).firstMatch(row.useWhen)!.group(1)!.split(', ');
    final description = registry()['description'] as String;
    expect(description, contains(row.id));
    for (final model in listed('per fixed model')) {
      expect(description, contains(model));
    }
    for (final backend in listed('per qualified backend')) {
      expect(description, contains(backend.toUpperCase()));
    }
  });

  test('the Web MTP scenario is recorded on the speculative decoding pack', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'litert-lm-web-speculative',
    );
    final data = registry();
    for (final surface in [
      'capability:LlamaEngineCapabilities.speculativeDecodingStrategies',
      'matrix:Speculative decoding',
    ]) {
      expect(packFor(surface), 'speculative_decoding', reason: surface);
    }
    final pack = (data['packs'] as List).cast<Map>().singleWhere(
      (pack) => pack['id'] == 'speculative_decoding',
    );
    expect(
      pack['notes'],
      allOf(
        contains(row.id),
        contains('https://github.com/leehack/llamadart/issues/1156'),
        contains('https://github.com/leehack/llamadart/issues/948'),
      ),
    );
    expect(pack['profiles'], [
      'assets/profiles/speculative-gguf-cpu.json',
      'assets/profiles/speculative-litert-cpu.json',
    ]);
    final embeddings = (data['packs'] as List).cast<Map>().singleWhere(
      (pack) => pack['id'] == 'embeddings',
    );
    expect(embeddings['notes'], isNot(contains(row.id)));
  });

  test('catalog 24 packs bind every case of their feature', () {
    final cases = validationCases(root);
    final packs = (registry()['packs'] as List).cast<Map>();
    for (final feature in [
      'diagnostics',
      'session_clock',
      'speculative_decoding',
    ]) {
      final pack = packs.singleWhere((pack) => pack['id'] == feature);
      expect((pack['cases'] as List).toSet(), {
        for (final entry in cases.entries)
          if (entry.value.contains(feature)) entry.key,
      }, reason: feature);
    }
  });

  test('runtime diagnostics, template clock and helpers are bound', () {
    const administrative = {
      'api:LlamaEngine.backend',
      'api:LlamaEngine.configureLogging',
      'api:LlamaEngine.dartLogLevel',
      'api:LlamaEngine.modelDownloadManager',
      'api:LlamaEngine.modelResolver',
      'api:LlamaEngine.nativeLogLevel',
      'api:LlamaEngine.setDartLogLevel',
      'api:LlamaEngine.setLogLevel',
      'api:LlamaEngine.setNativeLogLevel',
      'api:hasPersistentCacheSensitiveUrlParts',
      'api:resolveModelContextBatchSizes',
    };
    final mappings = (registry()['mappings'] as List).cast<Map>();
    final helpers = mappings.singleWhere(
      (mapping) =>
          (mapping['exemption'] as Map?)?['id'] ==
          'administrative-and-pure-helpers',
    );
    expect((helpers['surfaces'] as List).toSet(), administrative);
    expect(
      (helpers['exemption'] as Map)['issue'],
      'https://github.com/leehack/llamadart/issues/124',
    );
    final diagnostics = {
      for (final mapping in mappings)
        if (mapping['pack'] == 'diagnostics')
          ...(mapping['surfaces'] as List).cast<String>(),
    };
    expect(diagnostics, hasLength(26));
    expect(
      diagnostics,
      containsAll([
        'api:LlamaEngine.getLoadReport',
        'api:LlamaEngine.observers',
        'api:rawGenerationUsage',
        'capability:EngineCapabilities.isSupported',
        'matrix:Per-request usage',
      ]),
    );
    expect(
      packFor('matrix:Deterministic session template time'),
      'session_clock',
    );
    final ids = {
      for (final mapping in mappings)
        if (mapping['exemption'] != null) (mapping['exemption'] as Map)['id'],
    };
    expect(
      ids.intersection({
        'configuration-and-diagnostics',
        'session-template-clock',
        'speculative-decoding',
      }),
      isEmpty,
    );
    expect(
      exemptionFor('api:collectLlamaRuntimeSetupReport')['reason'],
      isNot(contains('#1196')),
    );
  });

  test(
    'every exported API, capability report and runtime row is accounted for',
    () {
      final inventory = validationSurfaces(root);
      final data = registry();
      expect(coverageErrors(root, data, inventory), isEmpty);
      final mappings = (data['mappings'] as List).cast<Map>();
      final gaps = mappings.where((mapping) => mapping['exemption'] != null);
      // Keep the gap inventory visible without asserting execution/qualification.
      for (final gap in gaps) {
        final exemption = gap['exemption'] as Map;
        print(
          '${exemption['id']}: ${(gap['surfaces'] as List).length} '
          'inventoried gaps — ${exemption['issue']}',
        );
      }
      print(
        '${inventory.length} public surfaces inventoried; '
        '${gaps.length} explicit exemption groups. No device qualification implied.',
      );
    },
  );

  test('tracks Hexagon Android arm64 NPU opt-in exemption against #2553', () {
    final data = registry();
    final mappings = (data['mappings'] as List).cast<Map>();
    final hexagon = mappings.firstWhere(
      (entry) => (entry['exemption'] as Map?)?['id'] == 'llama-cpp-hexagon-npu',
    );
    expect(
      hexagon['surfaces'],
      containsAll([
        'matrix:llama.cpp Hexagon NPU (Android arm64, opt-in)',
        'api:probeLlamaCppHexagon',
      ]),
    );
    expect(
      (hexagon['exemption'] as Map)['issue'],
      'https://github.com/leehack/llamadart/issues/2553',
    );
    expect(
      (hexagon['exemption'] as Map)['reason'],
      allOf([
        contains('published v1.2.0-8 Hexagon sidecar'),
        contains('android-llama-cpp-hexagon'),
        contains('verified the installed v1.2.0 host libraries'),
        contains('Qwen3-0.6B Q4_0 on Galaxy S24 SM8650/v75'),
        contains('missingFastRpc and LlamaUnsupportedException (#2753)'),
        contains('Earlier v1.1.0-6 release APKs'),
        contains('Galaxy S25 Ultra SM8750/v79'),
        contains('a versioned validation pack, and crash-free teardown'),
        contains('SHA-256'),
        contains('libllamadart.so'),
        contains('libggml-hexagon.so'),
        contains('#2626'),
        contains('missingHostModule'),
      ]),
    );
  });

  test('tracks the experimental OpenVINO NPU row against #2554', () {
    final mappings = (registry()['mappings'] as List).cast<Map>();
    final entry = mappings.singleWhere(
      (entry) => (entry['surfaces'] as List).contains(
        'matrix:llama.cpp OpenVINO NPU (Linux x64, opt-in)',
      ),
    );
    final exemption = entry['exemption'] as Map;
    expect(entry['surfaces'], contains('api:probeLlamaCppOpenVino'));
    expect(exemption['id'], 'llama-cpp-openvino-npu');
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/2554',
    );
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'openvino-npu-smoke',
    );
    expect(exemption['reason'], contains(row.id));
  });

  test('tracks LiteRT-LM NPU placement and settings failure recovery', () {
    final exemption = exemptionFor('matrix:LiteRT-LM NPU placement evidence');
    expect(exemptionFor('api:probeLiteRtLmNpuDispatch'), exemption);
    expect(exemptionFor('api:generationLiteRtLmNpuPlacement'), exemption);
    expect(exemption['id'], 'litert-lm-npu-placement');
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/2549',
    );
    expect(
      exemption['reason'],
      allOf(
        contains('clears the attempt marker'),
        contains('settings validation fails before engine creation'),
        contains('#2625'),
        contains('#2659'),
      ),
    );
  });

  test('tracks large-vocabulary strict grammar shortlist against #2444', () {
    final row = testMatrixRows.singleWhere(
      (row) => row.id == 'gemma4-grammar-sampling',
    );
    final exemption = exemptionFor(
      'matrix:Large-vocabulary strict grammar shortlist',
    );
    expect(exemption['id'], 'native-large-vocab-strict-grammar-shortlist');
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/2444',
    );
    expect(
      exemption['reason'],
      allOf(
        contains(row.id),
        contains('thinkingBudget'),
        contains('topLogprobs'),
        contains('below the former vocabulary floor'),
        contains('Gemma 4 and Qwen3 lazy tool calls'),
        contains('Pixel 11 Pro XL 5-pair A/B qualification remains open'),
      ),
    );
  });

  test('Catalog 30 routing packs cover both #1196 surfaces', () {
    final data = registry();
    final packs = (data['packs'] as List).cast<Map>();
    final mappings = (data['mappings'] as List).cast<Map>();
    final qwen3 = packs.singleWhere(
      (pack) => pack['id'] == 'litert_qwen3_thinking_switch',
    );
    final routing = packs.singleWhere(
      (pack) => pack['id'] == 'litert_bundle_routing',
    );
    expect(qwen3['cases'], ['R01.renamed_qwen3_thinking']);
    expect(qwen3['profiles'], [
      'assets/profiles/litert-qwen3-legacy-routing-cpu.json',
      'assets/profiles/litert-qwen3-routing-cpu.json',
    ]);
    expect(routing['cases'], ['R02.bundle_model_type_routing']);
    expect(routing['profiles'], [
      'assets/profiles/litert-gemma4-routing-cpu.json',
      'assets/profiles/litert-qwen3-routing-cpu.json',
    ]);
    for (final (surface, pack) in [
      ('matrix:Renamed legacy Qwen3 thinking switch', qwen3),
      ('matrix:LiteRT-LM bundle model-type routing', routing),
    ]) {
      final mapping = mappings.singleWhere(
        (mapping) => (mapping['surfaces'] as List).contains(surface),
      );
      expect(mapping['pack'], pack['id']);
      expect(mapping, isNot(contains('exemption')));
      expect(pack['notes'], contains('Catalog 30'));
      expect(pack['notes'], contains('is not qualification'));
    }
    expect(
      qwen3['notes'],
      allOf(
        contains('undeclared legacy'),
        contains('litert_lm_renamed_qwen3_e2e_test.dart'),
        contains('rejects the override'),
      ),
    );
    expect(
      routing['notes'],
      allOf(
        contains('Gemma 2, 3 and 3n'),
        contains('strict responseFormat'),
        contains('LiteRT-LM Web uses filename matching only'),
        contains('is refused by these profiles'),
        contains('litert_lm_renamed_gemma4_e2e_test.dart'),
      ),
    );
    expect(
      mappings.map((mapping) => (mapping['exemption'] as Map?)?['issue']),
      isNot(contains('https://github.com/leehack/llamadart/issues/1196')),
    );
  });

  test('speech and image capability packs bind every recorded member', () {
    final data = registry();
    final packs = (data['packs'] as List).cast<Map>();
    final speech = packs.singleWhere(
      (pack) => pack['id'] == 'speech_capabilities',
    );
    final image = packs.singleWhere(
      (pack) => pack['id'] == 'image_capabilities',
    );
    expect(speech['cases'], ['A01.stt_capabilities', 'A02.tts_capabilities']);
    expect(speech['profiles'], [
      'assets/speech/granite-speech-stt.json',
      'assets/speech/litert-asr.json',
      'assets/speech/nemotron-omni-stt.json',
      'assets/speech/stt.json',
      'assets/speech/tts.json',
      'assets/speech/voxtral-stt.json',
    ]);
    expect(image['cases'], ['I01.capabilities', 'I02.generate']);
    expect(image['profiles'], [
      'assets/image_profiles/image-sdxs-cpu.json',
      'assets/image_profiles/image-sdxs-metal.json',
    ]);
    final inventory = validationSurfaces(root);
    List<String> members(String owner) => [
      for (final key in inventory.keys)
        if (key.startsWith('capability:$owner.'))
          key.substring('capability:$owner.'.length),
    ];
    expect(
      members('SpeechToTextCapabilities'),
      unorderedEquals(sttCapabilityFields),
    );
    expect(
      members('TextToSpeechCapabilities'),
      unorderedEquals(ttsCapabilityFields),
    );
    for (final (owner, fields) in [
      ('SpeechToTextCapabilities', sttCapabilityFields),
      ('TextToSpeechCapabilities', ttsCapabilityFields),
    ]) {
      for (final field in fields) {
        expect(
          packFor('capability:$owner.$field'),
          'speech_capabilities',
          reason: field,
        );
      }
    }
    for (final field in members('ImageGenerationCapabilities')) {
      expect(
        packFor('capability:ImageGenerationCapabilities.$field'),
        imageCapabilityFields.contains(field) ? 'image_capabilities' : isNull,
        reason: field,
      );
    }
    for (final key in inventory.keys.where(
      (key) =>
          key.startsWith('capability:ImageUpscalerCapabilities.') ||
          key.startsWith('api:ImageUpscalerEngine.'),
    )) {
      expect(
        exemptionFor(key)['issue'],
        'https://github.com/leehack/llamadart/issues/1069',
        reason: key,
      );
    }
    final exemptions = {
      for (final mapping in (data['mappings'] as List).cast<Map>())
        if (mapping['exemption'] case final Map exemption)
          exemption['id'] as String,
    };
    expect(exemptions, isNot(contains('speech-capabilities')));
    expect(exemptions, isNot(contains('image-capabilities')));
    for (final issue in [1371, 1615, 2036, 327]) {
      expect(
        speech['notes'],
        contains('https://github.com/leehack/llamadart/issues/$issue'),
      );
    }
    expect(
      speech['notes'],
      allOf(
        contains('Qwen3WindowedAsrAdapter'),
        contains('only with their pinned false, empty or null values'),
        contains('is not qualification'),
      ),
    );
    for (final issue in [1446, 1231, 1234, 1233, 1047, 806]) {
      expect(
        image['notes'],
        contains('https://github.com/leehack/llamadart/issues/$issue'),
      );
    }
    expect(
      image['notes'],
      allOf(
        contains('another host fails I01.capabilities'),
        contains('does not judge image quality'),
        contains('is not qualification'),
      ),
    );
  });

  test('speech and image packs accept only their locked profile families', () {
    List<String> errorsWith(String packId, List<String> profiles) {
      final data = registry();
      (data['packs'] as List).cast<Map>().singleWhere(
        (pack) => pack['id'] == packId,
      )['profiles'] = profiles;
      return coverageErrors(root, data, validationSurfaces(root));
    }

    expect(
      errorsWith('image_capabilities', [
        'assets/profiles/tiny-gguf-cpu.json',
        'assets/image_profiles/image-sdxs-metal.json',
      ]),
      contains(
        'image_capabilities: invalid profile assets/profiles/tiny-gguf-cpu.json',
      ),
    );
    expect(
      errorsWith('image_capabilities', [
        'assets/image_profiles/image-settings-cpu.json',
      ]),
      containsAll([
        'image_capabilities: invalid image profile contract '
            'assets/image_profiles/image-settings-cpu.json',
        'image_capabilities: no declared profile selects I01.capabilities',
        'image_capabilities: no declared profile selects I02.generate',
      ]),
    );
    expect(
      errorsWith('image_capabilities', ['assets/speech/stt.json']),
      contains('image_capabilities: invalid profile assets/speech/stt.json'),
    );
    expect(
      errorsWith('speech_capabilities', [
        'assets/speech/litert-asr.json',
        'assets/speech/stt.json',
      ]),
      contains(
        'speech_capabilities: no declared profile selects A02.tts_capabilities',
      ),
    );
    expect(
      errorsWith('speech_capabilities', ['assets/speech/tts.json']),
      contains(
        'speech_capabilities: no declared profile selects A01.stt_capabilities',
      ),
    );
    for (final profile in [
      'assets/image_profiles/image-sdxs-cpu.json',
      'assets/profiles/chat-gguf-cpu.json',
      'assets/speech/README.md',
      'assets/speech/../profiles/tiny-gguf-cpu.json',
      'assets/speech/missing.json',
    ]) {
      expect(
        errorsWith('speech_capabilities', [
          'assets/speech/litert-asr.json',
          'assets/speech/tts.json',
          profile,
        ]),
        anyOf(
          contains('speech_capabilities: invalid profile $profile'),
          contains('speech_capabilities: missing profile $profile'),
        ),
        reason: profile,
      );
    }
    // Each pinned family member must be listed once; a duplicate cannot
    // stand in for another backend or recognizer.
    const imageFamily =
        'image_capabilities: profiles must be exactly '
        'assets/image_profiles/image-sdxs-cpu.json, '
        'assets/image_profiles/image-sdxs-metal.json';
    const speechFamily =
        'speech_capabilities: profiles must be exactly '
        'assets/speech/granite-speech-stt.json, '
        'assets/speech/litert-asr.json, assets/speech/nemotron-omni-stt.json, '
        'assets/speech/stt.json, '
        'assets/speech/tts.json, assets/speech/voxtral-stt.json';
    expect(
      errorsWith('image_capabilities', [
        'assets/image_profiles/image-sdxs-cpu.json',
        'assets/image_profiles/image-sdxs-cpu.json',
      ]),
      [imageFamily],
    );
    expect(
      errorsWith('image_capabilities', [
        'assets/image_profiles/image-sdxs-cpu.json',
      ]),
      [imageFamily],
    );
    expect(
      errorsWith('speech_capabilities', [
        'assets/speech/stt.json',
        'assets/speech/stt.json',
        'assets/speech/tts.json',
      ]),
      [speechFamily],
    );
    expect(
      errorsWith('speech_capabilities', [
        'assets/speech/stt.json',
        'assets/speech/tts.json',
      ]),
      [speechFamily],
    );
    expect(imageCapabilityProfileBackends.keys, [
      'image-sdxs-cpu',
      'image-sdxs-metal',
    ]);
    expect(
      errorsWith('lora', [
        'assets/profiles/lora-gguf-cpu.json',
        'assets/speech/stt.json',
      ]),
      contains('lora: invalid profile assets/speech/stt.json'),
    );
    final misplaced = registry();
    (misplaced['packs'] as List).cast<Map>().singleWhere(
      (pack) => pack['id'] == 'text',
    )['cases'] = [
      'A01.stt_capabilities',
    ];
    expect(
      coverageErrors(root, misplaced, validationSurfaces(root)),
      contains(
        'text: unknown, unimplemented or mismatched case '
        'A01.stt_capabilities',
      ),
    );
  });

  test('speech and image profile contents must name their pack', () {
    final copy = Directory.systemTemp.createTempSync('capability-profiles-');
    addTearDown(() => copy.deleteSync(recursive: true));
    const package = 'packages/llamadart_validation';
    for (final directory in ['lib/src', 'assets']) {
      for (final entity in Directory(
        p.join(package, directory),
      ).listSync(recursive: true).whereType<File>()) {
        final target = File(p.join(copy.path, entity.path));
        target.parent.createSync(recursive: true);
        entity.copySync(target.path);
      }
    }
    expect(coverageErrors(copy, registry(), validationSurfaces(root)), isEmpty);
    void edit(String path, void Function(Map<String, dynamic>) change) {
      final file = File(p.join(copy.path, package, path));
      final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      change(data);
      file.writeAsStringSync(jsonEncode(data));
    }

    for (final (path, change)
        in <(String, void Function(Map<String, dynamic>))>[
          ('assets/speech/tts.json', (data) => data['pack'] = 'stt'),
          ('assets/speech/tts.json', (data) => data['pack'] = 'voice'),
          ('assets/speech/tts.json', (data) => data['schema_version'] = 2),
          ('assets/speech/tts.json', (data) => data['model']['sha256'] = 'abc'),
          ('assets/speech/tts.json', (data) => data['model']['bytes'] = 0),
          ('assets/speech/tts.json', (data) => data.remove('model')),
          (
            'assets/image_profiles/image-sdxs-metal.json',
            (data) => data['model']['sha256'] = '0' * 64,
          ),
          (
            'assets/image_profiles/image-sdxs-metal.json',
            (data) => data['model']['kind'] = 'raw',
          ),
          (
            'assets/image_profiles/image-sdxs-metal.json',
            (data) => data['backend'] = 'vulkan',
          ),
          (
            'assets/image_profiles/image-sdxs-metal.json',
            (data) => data['runtime'] = 'gguf',
          ),
          (
            'assets/image_profiles/image-sdxs-metal.json',
            (data) => data['suite'] = 'settings-comparison',
          ),
          (
            'assets/image_profiles/image-sdxs-metal.json',
            (data) => data['id'] = 'image-sdxs-cpu',
          ),
          (
            'assets/image_profiles/image-sdxs-metal.json',
            (data) => data['backend'] = 'cpu',
          ),
          (
            'assets/image_profiles/image-sdxs-cpu.json',
            (data) => data['backend'] = 'metal',
          ),
        ]) {
      final original = File(
        p.join(copy.path, package, path),
      ).readAsStringSync();
      edit(path, change);
      expect(
        coverageErrors(copy, registry(), validationSurfaces(root)),
        contains(
          contains(
            'invalid ${path.contains('speech') ? 'speech' : 'image'} profile contract $path',
          ),
        ),
        reason: path,
      );
      File(p.join(copy.path, package, path)).writeAsStringSync(original);
    }
  });

  test('speech and image capability members bind only the recording case', () {
    List<String> errors(
      void Function(Map<String, dynamic>) change, {
      Map<String, String> extra = const {},
    }) {
      final data = registry();
      change(data);
      return coverageErrors(root, data, {
        ...validationSurfaces(root),
        ...extra,
      });
    }

    Map mappingOf(Map<String, dynamic> data, String surface) =>
        (data['mappings'] as List).cast<Map>().singleWhere(
          (entry) => (entry['surfaces'] as List).contains(surface),
        );
    const tts = 'capability:TextToSpeechCapabilities.supportsIncrementalAudio';
    expect(
      errors((data) {
        final mapping = mappingOf(data, tts);
        (mapping['surfaces'] as List).remove(tts);
        (data['mappings'] as List).add({
          'surfaces': [tts],
          'pack': 'text',
        });
      }),
      contains('$tts is not recorded by text'),
    );
    expect(
      errors((data) {
        (data['packs'] as List).cast<Map>().singleWhere(
          (pack) => pack['id'] == 'speech_capabilities',
        )['cases'] = [
          'A01.stt_capabilities',
        ];
      }),
      contains('$tts is not recorded by speech_capabilities'),
    );
    const hires = 'capability:ImageGenerationCapabilities.supportsHiresFix';
    expect(
      errors((data) {
        final mapping = mappingOf(data, hires);
        (mapping['surfaces'] as List).remove(hires);
        (data['mappings'] as List).add({
          'surfaces': [hires],
          'pack': 'image_capabilities',
        });
      }),
      contains('$hires is not recorded by image_capabilities'),
    );
    const added = 'capability:SpeechToTextCapabilities.supportsNewFlag';
    expect(
      errors((data) {
        (mappingOf(
                  data,
                  'capability:SpeechToTextCapabilities.isSupported',
                )['surfaces']
                as List)
            .add(added);
      }, extra: {added: 'changed source'}),
      contains('$added is not recorded by speech_capabilities'),
    );
  });

  test('LFM3-Audio Web coverage cites its model-backed scenario', () {
    final exemption = exemptionFor('matrix:LFM3-Audio encoded WAV chat');
    expect(exemption['id'], 'web-lfm3-audio-chat');
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/1672',
    );
    expect(testMatrixRows.map((row) => row.id), contains(exemption['id']));
  });

  test('IP-Adapter capability cites its bounded local qualification', () {
    final exemption = exemptionFor(
      'capability:ImageGenerationCapabilities.supportsIpAdapter',
    );
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/1225',
    );
    expect(exemption['reason'], contains('image-ip-adapter'));
  });

  test('tracks image memory estimator and typed refusal', () {
    final exemption = exemptionFor('api:estimateImageGenerationMemoryBytes');
    expect(exemption['id'], 'image-memory-estimation');
    expect(
      exemption['issue'],
      'https://github.com/leehack/llamadart/issues/1024',
    );
    expect(
      exemption['reason'],
      allOf(contains('LlamaImageMemoryException'), contains('#2547')),
    );
  });

  test('new APIs, capability flags and runtime rows fail without mappings', () {
    final inventory = validationSurfaces(root);
    for (final key in [
      'api:LlamaEngine.newMethod',
      'api:newTopLevelProbe',
      'capability:LlamaEngineCapabilities.supportsNewFeature',
      'matrix:New runtime feature',
    ]) {
      expect(
        coverageErrors(root, registry(), {...inventory, key: 'changed source'}),
        contains(contains('Unmapped public surface: $key')),
      );
    }
  });

  test('removed APIs and duplicate mappings cannot silently remain', () {
    final inventory = validationSurfaces(root)
      ..remove('api:LlamaEngine.create');
    expect(
      coverageErrors(root, registry(), inventory),
      contains(contains('Stale mapping: api:LlamaEngine.create')),
    );
    final data = registry();
    (data['mappings'] as List).add((data['mappings'] as List).first);
    expect(
      coverageErrors(root, data, validationSurfaces(root)),
      contains(contains('Duplicate mapping:')),
    );
  });

  test('an exemption requires a reason and an actual issue URL', () {
    for (final field in ['id', 'reason', 'issue']) {
      final data = registry();
      final mapping = (data['mappings'] as List).cast<Map>().firstWhere(
        (entry) => entry['exemption'] != null,
      );
      (mapping['exemption'] as Map)[field] = '';
      expect(
        coverageErrors(root, data, validationSurfaces(root)),
        contains(contains('Exemption requires')),
        reason: field,
      );
    }
    final data = registry();
    final mapping = (data['mappings'] as List).cast<Map>().firstWhere(
      (entry) => entry['exemption'] != null,
    );
    (mapping['exemption'] as Map)['issue'] = 'https://example.com/';
    expect(
      coverageErrors(root, data, validationSurfaces(root)),
      contains(contains('Exemption requires')),
    );
  });

  test('exemption ids are unique', () {
    final data = registry();
    final exemptions = (data['mappings'] as List)
        .cast<Map>()
        .where((entry) => entry['exemption'] != null)
        .map((entry) => entry['exemption'] as Map)
        .toList();
    exemptions[1]['id'] = exemptions[0]['id'];
    expect(
      coverageErrors(root, data, validationSurfaces(root)),
      contains('Duplicate exemption id: ${exemptions[0]['id']}'),
    );
  });

  test('a pack and exemption cannot both claim the same mapping', () {
    final data = registry();
    final mapping = (data['mappings'] as List).cast<Map>().firstWhere(
      (entry) => entry['exemption'] != null,
    );
    mapping['pack'] = 'text';
    expect(
      coverageErrors(root, data, validationSurfaces(root)),
      contains('Mapping must have exactly one pack or exemption'),
    );
  });

  test(
    'invented, mismatched and unselected cases cannot masquerade as coverage',
    () {
      for (final id in ['not-a-case', 'E02.text', 'C10.stop']) {
        final data = registry();
        final pack = (data['packs'] as List).cast<Map>().firstWhere(
          (entry) => entry['id'] == 'text',
        );
        pack['cases'] = [id];
        expect(
          coverageErrors(root, data, validationSurfaces(root)),
          isNotEmpty,
        );
      }
      final data = registry();
      (data['mappings'] as List).cast<Map>().firstWhere(
        (entry) => entry['pack'] != null,
      )['pack'] = 'invented-feature';
      expect(
        coverageErrors(root, data, validationSurfaces(root)),
        contains('Unknown pack: invented-feature'),
      );
      final unselected = registry();
      (unselected['packs'] as List).cast<Map>().firstWhere(
        (entry) => entry['id'] == 'streaming',
      )['cases'] = [
        'C10.stop',
      ];
      expect(
        coverageErrors(root, unselected, validationSurfaces(root)),
        contains('streaming: no declared profile selects C10.stop'),
      );
    },
  );

  test('a missing or wrong-family profile cannot establish a pack binding', () {
    for (final profile in [
      'assets/profiles/nonexistent.json',
      'assets/profiles/decision-gguf-cpu.json',
      '../outside.json',
    ]) {
      final data = registry();
      final pack = (data['packs'] as List).cast<Map>().firstWhere(
        (entry) => entry['id'] == 'embeddings',
      );
      pack['profiles'] = [profile];
      expect(coverageErrors(root, data, validationSurfaces(root)), isNotEmpty);
    }
  });

  group('discovery follows actual Dart declarations', () {
    late Directory fixture;
    void write(String path, String text) {
      final file = File(p.join(fixture.path, path));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(text);
    }

    setUp(() {
      fixture = Directory.systemTemp.createTempSync('capability-inventory-');
      write(
        'lib/llamadart.dart',
        "export 'engine.dart';\nexport 'reports.dart';\n",
      );
      write('lib/engine.dart', '''
void _privateHelper() {}
int get exportedGetter => 1;
class LlamaEngine {
  void create() {}
  void _privateMethod() {}
  bool get isReady => true;
}
extension LlamaEngineCompletionExtension on LlamaEngine {
  void complete() {}
}
''');
      write('lib/reports.dart', '''
export 'capabilities.dart' show LlamaEngineCapabilities, ExtraCapabilities, exportedHelper;
''');
      write('lib/capabilities.dart', '''
class LlamaEngineCapabilities { final bool supportsVision = false; }
class ExtraCapabilities { bool get supported => false; }
class HiddenCapabilities { final bool ignored = false; }
int exportedHelper() => 1;
void hiddenHelper() {}
''');
      write('website/docs/platforms/support-matrix.md', '''
## Features by runtime

| Feature | Native llama.cpp | WebGPU | Native LiteRT-LM | LiteRT-LM Web |
| --- | --- | --- | --- | --- |
| Embeddings | Yes | Yes | CPU | No |
''');
    });
    tearDown(() => fixture.deleteSync(recursive: true));

    test(
      'includes public members and functions through filtered re-exports',
      () {
        final inventory = validationSurfaces(fixture);
        expect(
          inventory.keys,
          unorderedEquals([
            'api:LlamaEngine.create',
            'api:LlamaEngine.isReady',
            'api:LlamaEngine.complete',
            'api:exportedHelper',
            'capability:LlamaEngineCapabilities.supportsVision',
            'capability:ExtraCapabilities.supported',
            'matrix:Embeddings',
          ]),
        );
      },
    );

    test('discovers newly declared flags, members and functions', () {
      final engine = File(p.join(fixture.path, 'lib/engine.dart'));
      final source = engine.readAsStringSync().replaceFirst(
        'void create() {}',
        'void create() {}\n  int newApi() => 1;',
      );
      engine.writeAsStringSync('$source\nvoid probeNewBackend() {}\n');
      final capabilities = File(p.join(fixture.path, 'lib/capabilities.dart'));
      capabilities.writeAsStringSync(
        capabilities.readAsStringSync().replaceFirst(
          'final bool supportsVision = false;',
          'final bool supportsVision = false; final bool newFlag = true;',
        ),
      );
      expect(
        validationSurfaces(fixture).keys,
        containsAll([
          'api:LlamaEngine.newApi',
          'api:probeNewBackend',
          'capability:LlamaEngineCapabilities.newFlag',
        ]),
      );
      final matrix = File(
        p.join(fixture.path, 'website/docs/platforms/support-matrix.md'),
      );
      matrix.writeAsStringSync(
        '${matrix.readAsStringSync()}'
        '| New capability | Yes | No | No | No |\n',
      );
      expect(validationSurfaces(fixture), contains('matrix:New capability'));
    });

    test('new exported engine extensions require coverage mappings', () {
      write('lib/llamadart.dart', '''
export 'engine.dart';
export 'reports.dart';
export 'extensions.dart' show EngineCache, OtherExtension;
''');
      write('lib/extensions.dart', '''
import 'engine.dart' as engine;
extension EngineCache on engine.LlamaEngine {
  void resetCache() {}
  void _privateCacheMethod() {}
}
extension HiddenEngineExtension on engine.LlamaEngine {
  void hiddenMethod() {}
}
extension OtherExtension on String {
  void unrelatedMethod() {}
}
''');
      final inventory = validationSurfaces(fixture);
      expect(inventory, contains('api:LlamaEngine.resetCache'));
      expect(
        inventory.keys,
        everyElement(isNot(contains('_privateCacheMethod'))),
      );
      expect(inventory.keys, everyElement(isNot(contains('hiddenMethod'))));
      expect(inventory.keys, everyElement(isNot(contains('unrelatedMethod'))));
      expect(
        coverageErrors(root, registry(), inventory),
        contains(
          contains('Unmapped public surface: api:LlamaEngine.resetCache'),
        ),
      );
    });

    test('runtime matrix discovery is identical with LF and CRLF', () {
      final matrix = File(
        p.join(fixture.path, 'website/docs/platforms/support-matrix.md'),
      );
      final content =
          '${matrix.readAsStringSync()}'
          '\n## Other section\n'
          '| Not a runtime feature | No | No | No | No |\n';
      matrix.writeAsStringSync(content);
      final expected = validationSurfaces(fixture);
      matrix.writeAsStringSync(content.replaceAll('\n', '\r\n'));
      expect(validationSurfaces(fixture), expected);
      expect(expected, isNot(contains('matrix:Not a runtime feature')));
    });

    test('comments and nested local functions cannot create public APIs', () {
      write('lib/engine.dart', '''
// class FakeCapabilities { final bool invented = true; }
class LlamaEngine {
  void create() { void notAnApi() {} notAnApi(); }
}
''');
      final inventory = validationSurfaces(fixture);
      expect(
        inventory.keys.where((key) => key.startsWith('api:')),
        unorderedEquals(['api:LlamaEngine.create', 'api:exportedHelper']),
      );
      expect(inventory.keys, isNot(contains(contains('invented'))));
    });

    test('metadata strings cannot rename or hide exported declarations', () {
      final reports = File(p.join(fixture.path, 'lib/capabilities.dart'));
      reports.writeAsStringSync(
        reports.readAsStringSync().replaceFirst(
          'class ExtraCapabilities',
          "@Deprecated('class Misleading')\nclass ExtraCapabilities",
        ),
      );
      final engine = File(p.join(fixture.path, 'lib/engine.dart'));
      engine.writeAsStringSync(
        engine.readAsStringSync().replaceFirst(
          'extension LlamaEngineCompletionExtension',
          "@Deprecated('extension Misleading')\n"
              'extension LlamaEngineCompletionExtension',
        ),
      );
      expect(
        validationSurfaces(fixture).keys,
        containsAll([
          'capability:ExtraCapabilities.supported',
          'api:LlamaEngine.complete',
        ]),
      );
    });

    test('removing the matrix or public export fails discovery', () {
      write('lib/llamadart.dart', "export 'engine.dart';\n");
      expect(() => validationSurfaces(fixture), throwsFormatException);
      write(
        'lib/llamadart.dart',
        "export 'engine.dart';\nexport 'reports.dart';\n",
      );
      write('website/docs/platforms/support-matrix.md', '# Empty matrix\n');
      expect(() => validationSurfaces(fixture), throwsFormatException);
    });
  });
}
