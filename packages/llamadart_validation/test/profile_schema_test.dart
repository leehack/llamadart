import 'dart:convert';
import 'dart:io';

import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:test/test.dart';

const _enforcedKeywords = {
  r'$schema',
  'title',
  'type',
  'const',
  'enum',
  'pattern',
  'minimum',
  'maximum',
  'required',
  'properties',
  'additionalProperties',
  'minProperties',
  'items',
  'contains',
  'minItems',
  'uniqueItems',
  'allOf',
  'anyOf',
  'if',
  'then',
  'else',
  'not',
};

Map<String, dynamic> _readJson(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

Set<String> _keywords(Map<String, dynamic> schema) {
  final found = <String>{...schema.keys};
  for (final entry in schema.entries) {
    final value = entry.value;
    if (entry.key == 'properties') {
      for (final child in (value as Map).values) {
        found.addAll(_keywords((child as Map).cast<String, dynamic>()));
      }
    } else if (entry.key == 'allOf' || entry.key == 'anyOf') {
      for (final child in value as List) {
        found.addAll(_keywords((child as Map).cast<String, dynamic>()));
      }
    } else if (value is Map) {
      found.addAll(_keywords(value.cast<String, dynamic>()));
    }
  }
  return found;
}

bool _hasType(Object? value, String type) => switch (type) {
  'object' => value is Map,
  'array' => value is List,
  'string' => value is String,
  'integer' => value is int,
  'number' => value is num,
  'boolean' => value is bool,
  'null' => value == null,
  _ => throw UnsupportedError('type $type'),
};

bool _same(Object? a, Object? b) => canonicalJson(a) == canonicalJson(b);

List<String> _violations(
  Object? value,
  Map<String, dynamic> schema, [
  String path = '',
]) {
  final out = <String>[];
  final type = schema['type'];
  if (type != null) {
    final types = type is List ? type.cast<String>() : [type as String];
    if (!types.any((candidate) => _hasType(value, candidate))) {
      out.add('$path: expected type $types');
    }
  }
  if (schema.containsKey('const') && !_same(value, schema['const'])) {
    out.add('$path: expected const ${schema['const']}');
  }
  if (schema['enum'] case final List options) {
    if (!options.any((option) => _same(option, value))) {
      out.add('$path: expected one of $options');
    }
  }
  if (value is String) {
    if (schema['pattern'] case final String pattern) {
      if (!RegExp(pattern).hasMatch(value)) {
        out.add('$path: does not match $pattern');
      }
    }
  }
  if (value is num) {
    if (schema['minimum'] case final num minimum when value < minimum) {
      out.add('$path: below $minimum');
    }
    if (schema['maximum'] case final num maximum when value > maximum) {
      out.add('$path: above $maximum');
    }
  }
  if (value is Map) {
    for (final key in schema['required'] as List? ?? const []) {
      if (!value.containsKey(key)) out.add('$path: missing $key');
    }
    if (schema['minProperties'] case final int minimum) {
      if (value.length < minimum) out.add('$path: fewer than $minimum keys');
    }
    final properties = schema['properties'] as Map? ?? const {};
    final additional = schema['additionalProperties'];
    for (final entry in value.entries) {
      final child = '$path/${entry.key}';
      if (properties[entry.key] case final Map declared) {
        out.addAll(_violations(entry.value, declared.cast(), child));
      } else if (additional is Map) {
        out.addAll(_violations(entry.value, additional.cast(), child));
      } else if (additional == false) {
        out.add('$child: undeclared property');
      }
    }
  }
  if (value is List) {
    if (schema['contains'] case final Map contains
        when !value.any((item) => _violations(item, contains.cast()).isEmpty)) {
      out.add('$path: no item matches contains');
    }
    if (schema['minItems'] case final int minimum when value.length < minimum) {
      out.add('$path: fewer than $minimum items');
    }
    if (schema['uniqueItems'] == true &&
        value.map(canonicalJson).toSet().length != value.length) {
      out.add('$path: duplicate items');
    }
    if (schema['items'] case final Map items) {
      for (var i = 0; i < value.length; i++) {
        out.addAll(_violations(value[i], items.cast(), '$path/$i'));
      }
    }
  }
  for (final sub in schema['allOf'] as List? ?? const []) {
    out.addAll(_violations(value, (sub as Map).cast(), path));
  }
  if (schema['anyOf'] case final List alternatives
      when !alternatives.any(
        (sub) => _violations(value, (sub as Map).cast(), path).isEmpty,
      )) {
    out.add('$path: no schema matches anyOf');
  }
  if (schema['if'] case final Map condition) {
    final branch = _violations(value, condition.cast(), path).isEmpty
        ? schema['then']
        : schema['else'];
    if (branch is Map) out.addAll(_violations(value, branch.cast(), path));
  }
  if (schema['not'] case final Map forbidden) {
    if (_violations(value, forbidden.cast(), path).isEmpty) {
      out.add('$path: matches a forbidden schema');
    }
  }
  return out;
}

Set<String> _literalKeys(String source, List<String> receivers) => {
  for (final match in RegExp(
    "(?<![.\\w])(${receivers.join('|')})\\['([a-z0-9_]+)'\\]",
  ).allMatches(source))
    match.group(2)!,
  for (final match in RegExp(
    "for \\(final key in \\[([^\\]]*)\\]\\) \\{\\s*if \\("
    "(${receivers.join('|')})\\.containsKey\\(key\\)",
  ).allMatches(source))
    for (final key in RegExp("'([a-z0-9_]+)'").allMatches(match.group(1)!))
      key.group(1)!,
};

/// Image profiles (`assets/image_profiles/`) have their own reader and key
/// allowlist instead of the text-profile schema.
const _imageProfileReader = '../../tool/testing/validation/image_profile.dart';

String _readerSources({required bool image}) =>
    [
          ...Directory('lib/src').listSync().whereType<File>(),
          ...Directory(
            '../../tool/testing/validation',
          ).listSync().whereType<File>(),
        ]
        .where(
          (file) =>
              file.path.endsWith('.dart') &&
              (file.path == _imageProfileReader) == image,
        )
        .map((file) => file.readAsStringSync())
        .join('\n');

void main() {
  final schema = _readJson('schemas/profile.schema.json');
  final properties = schema['properties'] as Map<String, dynamic>;
  final profiles = {
    for (final file in Directory(
      'assets/profiles',
    ).listSync().whereType<File>())
      file.uri.pathSegments.last: _readJson(file.path),
  };

  Map<String, dynamic> patched(String name, Map<String, dynamic> patch) =>
      jsonDecode(jsonEncode(profiles[name]!)) as Map<String, dynamic>
        ..addAll(patch);

  test('schema uses only keywords the structural check enforces', () {
    expect(_keywords(schema).difference(_enforcedKeywords), isEmpty);
  });

  test('every shipped profile satisfies the schema and the manifest', () {
    expect(profiles, isNotEmpty);
    for (final entry in profiles.entries) {
      expect(_violations(entry.value, schema), isEmpty, reason: entry.key);
      expect(() => ValidationProfile.fromJson(entry.value), returnsNormally);
    }
  });

  test('LoRA profiles require the adapter only for GGUF', () {
    final gguf = profiles['lora-gguf-cpu.json'];
    final litert = profiles['lora-litert-cpu.json'];
    expect(gguf, isNotNull);
    expect(litert, isNotNull);
    final adapter = gguf!['lora'];
    expect(adapter, isA<Map>());
    for (final profile in [gguf, litert!]) {
      expect(_violations(profile, schema), isEmpty);
      expect(() => ValidationProfile.fromJson(profile), returnsNormally);
    }
    for (final bad in [
      {...gguf}..remove('lora'),
      {...litert, 'lora': adapter},
    ]) {
      expect(_violations(bad, schema), isNotEmpty);
      expect(() => ValidationProfile.fromJson(bad), throwsFormatException);
    }
  });

  test('LiteRT routing profiles lock a focused two-thread CPU chat model', () {
    final qwen3 = profiles['litert-qwen3-routing-cpu.json'];
    final gemma4 = profiles['litert-gemma4-routing-cpu.json'];
    final legacy = profiles['litert-qwen3-legacy-routing-cpu.json'];
    expect(qwen3, isNotNull);
    expect(gemma4, isNotNull);
    expect(legacy, isNotNull);
    for (final profile in [qwen3!, gemma4!, legacy!]) {
      expect(_violations(profile, schema), isEmpty);
      expect(() => ValidationProfile.fromJson(profile), returnsNormally);
    }
    for (final (name, profile) in [
      ('qwen3', qwen3),
      ('gemma4', gemma4),
      ('legacy', legacy),
    ]) {
      for (final (label, bad) in <(String, Map<String, dynamic>)>[
        ('gpu', {...profile, 'backend': 'gpu'}),
        ('four threads', {...profile, 'threads': 4}),
        ('default threads', {...profile}..remove('threads')),
        ('quick selection', {...profile, 'selection': 'quick'}),
        (
          'raw model',
          {
            ...profile,
            'model': {...profile['model'] as Map, 'kind': 'raw'},
          },
        ),
        (
          'fixture override',
          {
            ...profile,
            'fixtures': {'litert_bundle_routing': {}},
          },
        ),
        ('native C API', {...profile, 'execution_path': 'native_c_api'}),
        ('history controls', {...profile, 'history_controls': true}),
        (
          'extra feature',
          {
            ...profile,
            'focus_features': [...profile['focus_features'] as List, 'unicode'],
          },
        ),
        (
          'duplicate feature',
          {
            ...profile,
            'focus_features': [
              'litert_bundle_routing',
              'litert_bundle_routing',
            ],
          },
        ),
      ]) {
        expect(_violations(bad, schema), isNotEmpty, reason: '$name $label');
        expect(
          () => ValidationProfile.fromJson(bad),
          throwsFormatException,
          reason: '$name $label',
        );
      }
    }
    final onlyGemma = {
      ...gemma4,
      'focus_features': [
        'litert_bundle_routing',
        'litert_qwen3_thinking_switch',
      ],
    };
    expect(_violations(onlyGemma, schema), isEmpty);
    expect(() => ValidationProfile.fromJson(onlyGemma), returnsNormally);
    for (final order in [
      ['litert_bundle_routing', 'litert_qwen3_thinking_switch'],
      ['litert_qwen3_thinking_switch', 'litert_bundle_routing'],
    ]) {
      final reordered = {...qwen3, 'focus_features': order};
      expect(_violations(reordered, schema), isEmpty, reason: '$order');
      expect(ValidationProfile.fromJson(reordered).focusFeatures, [
        'litert_bundle_routing',
        'litert_qwen3_thinking_switch',
      ], reason: '$order');
    }
    final duplicated = {
      ...qwen3,
      'focus_features': ['litert_bundle_routing', 'litert_bundle_routing'],
    };
    expect(_violations(duplicated, schema), isNotEmpty);
    expect(() => ValidationProfile.fromJson(duplicated), throwsFormatException);
    final qwenOnly = {
      ...qwen3,
      'focus_features': ['litert_qwen3_thinking_switch'],
    };
    expect(_violations(qwenOnly, schema), isEmpty);
    expect(() => ValidationProfile.fromJson(qwenOnly), returnsNormally);
  });

  test('text embedding uses a focused CPU GGUF model without a projector', () {
    final text = profiles['text-embedder-gguf-cpu.json'];
    final multimodal = profiles['embedding-gguf-cpu.json']!;
    expect(text, isNotNull);
    expect(text, isNot(contains('embedding')));
    expect(_violations(text, schema), isEmpty);
    expect(() => ValidationProfile.fromJson(text!), returnsNormally);
    for (final bad in [
      {...text!, 'embedding': multimodal['embedding']},
      {...text, 'backend': 'metal'},
      {
        ...text,
        'focus_features': ['text_embedding_profiles', 'unicode'],
      },
      {...multimodal}..remove('embedding'),
    ]) {
      expect(_violations(bad, schema), isNotEmpty);
      expect(() => ValidationProfile.fromJson(bad), throwsFormatException);
    }
  });

  for (final file in [
    'npu-tensor-g6.json',
    'npu-tensor-g5.json',
    'npu-qualcomm-sm8650.json',
    'npu-mediatek-mt6989.json',
  ]) {
    test('$file requires its placement lock and public execution path', () {
      final profile = profiles[file]!;
      expect(_violations(profile, schema), isEmpty);
      expect(() => ValidationProfile.fromJson(profile), returnsNormally);
      final target = profile['npu_target'] as Map;
      for (final bad in [
        patched(file, {
          'npu_target': {...target, 'evidence': 'unknown'},
        }),
        patched(file, {
          'npu_target': {...target, 'model_delivery': 'external_storage'},
        }),
        patched(file, {
          'npu_target': {...target}..remove('kit_lock'),
        }),
        patched(file, {'execution_path': 'native_c_api'}),
      ]) {
        expect(_violations(bad, schema), isNotEmpty);
        expect(() => ValidationProfile.fromJson(bad), throwsFormatException);
      }
    });
  }

  test('the manifest itself refuses native_c_api under placement_abi_1', () {
    // Thinking on clears the later native-thinking refusal, so only the
    // placement_abi_1 check can reject this profile.
    final native = patched('npu-tensor-g6.json', {
      'execution_path': 'native_c_api',
      'enable_thinking': true,
    });
    expect(
      () => ValidationProfile.fromJson(native),
      throwsA(
        isFormatException.having(
          (error) => error.message,
          'message',
          'placement_abi_1 requires public_api',
        ),
      ),
    );
  });

  test('engine create timeout is accepted on LiteRT CPU and GPU', () {
    for (final name in ['chat-litert-cpu.json', 'qwen35-litert-gpu.json']) {
      for (final timeout in [90000, 300000]) {
        final profile = patched(name, {
          'engine_create_case_timeout_ms': timeout,
        });
        expect(_violations(profile, schema), isEmpty, reason: '$name $timeout');
        expect(() => ValidationProfile.fromJson(profile), returnsNormally);
      }
    }
  });

  test('browser GPU profiles accept bounded load deadlines', () {
    for (final name in [
      'gemma4-gguf-webgpu.json',
      'gemma4-litert-web-gpu.json',
    ]) {
      for (final timeout in [59999, 60000, 300000, 300001]) {
        final profile = patched(name, {
          'engine_create_case_timeout_ms': timeout,
        });
        final valid = timeout >= 60000 && timeout <= 300000;
        expect(
          _violations(profile, schema).isEmpty,
          valid,
          reason: '$name $timeout',
        );
        expect(
          () => ValidationProfile.fromJson(profile),
          valid ? returnsNormally : throwsFormatException,
        );
      }
    }
  });

  test('LiteRT Web GPU requires explicit thinking and history/tools only', () {
    const name = 'gemma4-litert-web-gpu.json';
    for (final thinking in [true, false]) {
      final profile = patched(name, {'enable_thinking': thinking});
      expect(_violations(profile, schema), isEmpty);
      expect(ValidationProfile.fromJson(profile).enableThinking, thinking);
    }
    for (final profile in [
      patched(name, {'threads': 2}),
      patched(name, {'history_controls': true}),
      patched(name, {
        'focus_features': ['history'],
      }),
      patched(name, {'selection': 'quick'})..remove('focus_features'),
      patched(name, {'execution_path': 'native_c_api'}),
      patched(name, {})..remove('enable_thinking'),
    ]) {
      expect(_violations(profile, schema), isNotEmpty);
      expect(() => ValidationProfile.fromJson(profile), throwsFormatException);
    }
  });

  test('cleanup timeout is accepted on LiteRT GPU', () {
    for (final timeout in [10000, 30000, 60000]) {
      final profile = patched('qwen35-litert-gpu.json', {
        'cleanup_timeout_ms': timeout,
      });
      expect(_violations(profile, schema), isEmpty, reason: '$timeout');
      expect(() => ValidationProfile.fromJson(profile), returnsNormally);
    }
  });

  test('in-flight timeout is accepted on LiteRT CPU and GGUF Vulkan', () {
    for (final name in ['chat-litert-cpu.json', 'gemma4-gguf-vulkan.json']) {
      for (final timeout in [60000, 180000]) {
        final profile = patched(name, {'inflight_case_timeout_ms': timeout});
        expect(_violations(profile, schema), isEmpty, reason: '$name $timeout');
        expect(() => ValidationProfile.fromJson(profile), returnsNormally);
      }
    }
  });

  final imageProfiles = [
    for (final file in Directory(
      'assets/image_profiles',
    ).listSync().whereType<File>())
      _readJson(file.path),
  ];
  // The bundle builder records `execution_path` in the bundled copy; a
  // device-specific settings profile may add `expected_refusals`, which
  // `validation_image_profile_test.dart` covers.
  final imageKeys = {
    for (final profile in imageProfiles) ...profile.keys,
    'execution_path',
    'expected_refusals',
  };

  Set<String> undeclaredTextKeys(String sources) {
    final topLevel = _literalKeys(sources, [
      'data',
      'profile',
      r'profile\.data',
      'selectedProfile',
    ]);
    final model = _literalKeys(sources, [
      'model',
      r"\(profile\['model'\] as Map\??\)\??",
    ]);
    final target = _literalKeys(sources, [
      'target',
      r"\(profile\['npu_target'\] as Map\??\)\??",
    ]);
    expect(
      topLevel,
      containsAll([
        'enable_thinking',
        'execution_path',
        'fixtures',
        'history_controls',
        'npu_target',
        'selection',
      ]),
    );
    expect(model, containsAll(['access', 'sha256']));
    expect(target, containsAll(['firebase_model', 'libraries']));
    return {
      ...topLevel.difference(properties.keys.toSet()),
      ...model.difference(
        ((properties['model'] as Map)['properties'] as Map).keys.toSet(),
      ),
      ...target.difference(
        ((properties['npu_target'] as Map)['properties'] as Map).keys.toSet(),
      ),
    };
  }

  Set<String> undeclaredImageKeys(String sources) {
    final read = _literalKeys(sources, ['profile']);
    expect(read, containsAll(['suite', 'variants', 'models']));
    return read.difference(imageKeys);
  }

  test('schema declares every profile key lib/src and tool readers index', () {
    expect(undeclaredTextKeys(_readerSources(image: false)), isEmpty);
  });

  test('shipped image profiles declare every key the image reader indexes', () {
    expect(imageProfiles, isNotEmpty);
    expect(undeclaredImageKeys(_readerSources(image: true)), isEmpty);
  });

  test('a key no profile declares fails both reader scans', () {
    expect(
      undeclaredTextKeys(
        "${_readerSources(image: false)}\nprofile['undeclared_key'];",
      ),
      {'undeclared_key'},
    );
    expect(
      undeclaredImageKeys(
        "${_readerSources(image: true)}\nprofile['undeclared_key'];",
      ),
      {'undeclared_key'},
    );
    // Text-profile keys are not image-profile keys: moving a text read into
    // the image reader still fails.
    expect(
      undeclaredImageKeys(
        "${_readerSources(image: true)}\nprofile['enable_thinking'];",
      ),
      {'enable_thinking'},
    );
  });

  test('fixture overrides mirror the string fields of the shared catalog', () {
    final expected = {
      for (final entry in validationFixtures.entries)
        entry.key: {
          for (final field in entry.value.entries)
            if (!const {
                  'native_json_schema_capability',
                  'state_persistence',
                  'next_token_scoring',
                  'sampler_controls',
                  'native_sampler_tokens',
                  'extended_sampler_controls',
                  'sampler_variants',
                  'mirostat_v1_sampling',
                  'dry_breaker_discrimination',
                  'sampler_control_discrimination',
                  'min_p_threshold_discrimination',
                  'generated_token_logprobs',
                  'tool_result_media',
                  'multimodal_chat',
                  'desktop_video',
                  ...catalogTwentyFourFeatures,
                  ...loraAndTextEmbeddingFeatures,
                  ...litertRoutingFeatures,
                  ...litertRoutingV2Fixtures,
                }.contains(entry.key) &&
                field.value is String)
              field.key: const {'type': 'string'},
        },
    };
    final declared = properties['fixtures'] as Map;
    expect(declared['additionalProperties'], isFalse);
    final actual = {
      for (final entry in (declared['properties'] as Map).entries)
        entry.key: (entry.value as Map)['properties'],
    };
    expect(actual, expected);
    for (final fixture in (declared['properties'] as Map).values) {
      expect((fixture as Map)['additionalProperties'], isFalse);
    }
  });

  test('undeclared or mistyped properties violate the schema', () {
    final schemaOnly = <String, Map<String, dynamic>>{
      'top-level key': patched('chat-litert-cpu.json', {'unexpected': 1}),
      'model key': patched('chat-litert-cpu.json', {
        'model': {...profiles['chat-litert-cpu.json']!['model'], 'extra': 'x'},
      }),
      'npu profile without target': patched('npu-tensor-g5.json', {})
        ..remove('npu_target'),
      'npu target key': patched('npu-tensor-g5.json', {
        'npu_target': {
          ...profiles['npu-tensor-g5.json']!['npu_target'],
          'extra': 'x',
        },
      }),
      'library without elf class': patched('npu-tensor-g5.json', {
        'npu_target': {
          ...profiles['npu-tensor-g5.json']!['npu_target'],
          'libraries': {
            'libExtra.so': {'elf_machine': 183},
          },
        },
      }),
    };
    for (final entry in schemaOnly.entries) {
      expect(_violations(entry.value, schema), isNotEmpty, reason: entry.key);
    }
    final schemaAndManifest = <String, Map<String, dynamic>>{
      'immutable native capability identity': patched('chat-litert-cpu.json', {
        'fixtures': {
          'native_json_schema_capability': {'model_sha256': 'a' * 64},
        },
      }),
      'unknown fixture': patched('chat-litert-cpu.json', {
        'fixtures': {'bogus': <String, Object>{}},
      }),
      'unknown fixture field': patched('chat-litert-cpu.json', {
        'fixtures': {
          'hello': {'bogus': 'x'},
        },
      }),
      'non-string fixture field': patched('chat-litert-cpu.json', {
        'fixtures': {
          'cancel': {'max_tokens': 1},
        },
      }),
      'non-boolean history controls': patched('chat-litert-cpu.json', {
        'history_controls': 'yes',
      }),
      'engine create timeout on LiteRT npu': patched('npu-tensor-g5.json', {
        'engine_create_case_timeout_ms': 120000,
      }),
      'engine create timeout on GGUF cpu': patched('chat-gguf-cpu.json', {
        'engine_create_case_timeout_ms': 120000,
      }),
      'engine create timeout above range': patched('qwen35-litert-gpu.json', {
        'engine_create_case_timeout_ms': 300001,
      }),
      'cleanup timeout on LiteRT cpu': patched('chat-litert-cpu.json', {
        'cleanup_timeout_ms': 30000,
      }),
      'cleanup timeout on LiteRT npu': patched('npu-tensor-g5.json', {
        'cleanup_timeout_ms': 30000,
      }),
      'cleanup timeout on GGUF cpu': patched('chat-gguf-cpu.json', {
        'cleanup_timeout_ms': 30000,
      }),
      'cleanup timeout below range': patched('qwen35-litert-gpu.json', {
        'cleanup_timeout_ms': 9999,
      }),
      'cleanup timeout above range': patched('qwen35-litert-gpu.json', {
        'cleanup_timeout_ms': 60001,
      }),
      'cleanup timeout not an integer': patched('qwen35-litert-gpu.json', {
        'cleanup_timeout_ms': '30000',
      }),
      'in-flight timeout on LiteRT gpu': patched('chat-litert-gpu.json', {
        'inflight_case_timeout_ms': 120000,
      }),
      'in-flight timeout on LiteRT npu': patched('npu-tensor-g5.json', {
        'inflight_case_timeout_ms': 120000,
      }),
      'in-flight timeout on GGUF cpu': patched('chat-gguf-cpu.json', {
        'inflight_case_timeout_ms': 120000,
      }),
      'in-flight timeout on GGUF metal': patched('gemma4-gguf-metal.json', {
        'inflight_case_timeout_ms': 120000,
      }),
      'in-flight timeout on GGUF cuda': patched('gemma4-gguf-cuda.json', {
        'inflight_case_timeout_ms': 120000,
      }),
      'in-flight timeout above range': patched('chat-litert-cpu.json', {
        'inflight_case_timeout_ms': 180001,
      }),
      'in-flight timeout below range': patched('chat-litert-cpu.json', {
        'inflight_case_timeout_ms': 59999,
      }),
      'GGUF Vulkan in-flight timeout above range': patched(
        'gemma4-gguf-vulkan.json',
        {'inflight_case_timeout_ms': 180001},
      ),
      'GGUF Vulkan in-flight timeout below range': patched(
        'gemma4-gguf-vulkan.json',
        {'inflight_case_timeout_ms': 59999},
      ),
      'GGUF Vulkan in-flight timeout as a string': patched(
        'gemma4-gguf-vulkan.json',
        {'inflight_case_timeout_ms': '120000'},
      ),
    };
    for (final entry in schemaAndManifest.entries) {
      expect(_violations(entry.value, schema), isNotEmpty, reason: entry.key);
      expect(
        () => ValidationProfile.fromJson(entry.value),
        throwsFormatException,
        reason: entry.key,
      );
    }
  });
}
