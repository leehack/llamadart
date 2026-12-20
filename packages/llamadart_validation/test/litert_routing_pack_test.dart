import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/litert_routing_evidence.dart';
import 'package:test/test.dart';

import 'lora_pack_test.dart'
    show RecordingCpuEngine, readProfile, caseRecord, importEvents;
import 'validation_test.dart' show FakeEngine;

typedef _Reply = ({String content, String thinking});

const _qwen3 = 'litert-qwen3-routing-cpu';
const _legacyQwen3 = 'litert-qwen3-legacy-routing-cpu';
const _gemma4 = 'litert-gemma4-routing-cpu';
const _r01 = 'R01.renamed_qwen3_thinking';
const _r02 = 'R02.bundle_model_type_routing';
const _message = 'Invalid LiteRT-LM routing case evidence';

_Reply _reply(String name, bool thinking) {
  if (name == 'Qwen3-0.6B-conflict.litertlm') {
    return (content: '4', thinking: '');
  }
  if (_gemmaRun && (name == 'download.litertlm' || name.startsWith('gemma-'))) {
    return (content: '4', thinking: 'Thinking Process: 2 + 2 is 4.');
  }
  return thinking
      ? (content: '7', thinking: 'The sum of 3 and 4 is 7.')
      : (content: '3 + 4 = 7', thinking: '');
}

bool _gemmaRun = false;
Map<String, String> _routed = const {};

final _gemma4Template = File(
  'test/fixtures/litert_gemma4_bundle_template.jinja',
).readAsStringSync();

Map<String, String> _family(String name) {
  final gemma4 =
      _routed[name] == 'gemma4' ||
      (_routed[name] == null &&
          _gemmaRun &&
          (name == 'download.litertlm' || name.startsWith('gemma-')));
  return gemma4
      ? {
          'tokenizer.ggml.eos_token': '<turn|>',
          'tokenizer.chat_template': _gemma4Template,
        }
      : {
          'tokenizer.ggml.eos_token': '<|im_end|>',
          'tokenizer.chat_template': liteRtLmQwen3ChatTemplate,
        };
}

class _RoutingEngine extends RecordingCpuEngine {
  _RoutingEngine(
    this.log, {
    this.backendName = 'LiteRT-LM cpu',
    this.failTrialLoad = false,
    this.gate,
    this.legacy = false,
  }) : super(liteRt: true);

  final List<Map<String, Object?>> log;
  final String backendName;
  final bool failTrialLoad;
  final Future<void>? gate;
  final bool legacy;
  String? loadedTemplate;
  String path = '';
  bool cancelled = false;

  @override
  Future<String> getBackendName() async => backendName;

  @override
  void cancelGeneration() => cancelled = true;

  @override
  Future<Map<String, String>> getMetadata() async =>
      legacy && loadedTemplate == null ? {} : _family(path.split('/').last);

  @override
  Future<LlamaEngineCapabilities> get capabilities async =>
      const LlamaEngineCapabilities(
        isSupported: true,
        supportsStructuredOutput: true,
      );

  @override
  Future<void> setModel(
    LlamaModel model, {
    ModelParams params = const ModelParams(),
    ModelLoadOptions download = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    path = model.source.path ?? '';
    loadedTemplate = params.chatTemplate;
    final aliased = path.startsWith('/stage/');
    log.add({
      'event': 'load',
      'path': path,
      'template': params.chatTemplate,
      'cache': params is LiteRtLmModelParams ? params.liteRtLmCacheDir : null,
    });
    if (aliased && failTrialLoad) {
      throw LlamaModelException('test load failure');
    }
    await super.setModel(model, params: params);
  }

  @override
  Future<void> dispose() async {
    log.add({'event': 'dispose', 'path': path});
    await super.dispose();
  }

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) async* {
    expect(ready, isTrue);
    expect([params!.temp, params.seed], [0, 1]);
    log.add({
      'event': 'create',
      'path': path,
      'prompt': messages.single.toJson()['content'],
      'thinking': enableThinking,
      'max_tokens': params.maxTokens,
      'response_format': responseFormat,
      'engine': this,
    });
    await gate;
    LlamaCompletionChunk chunk(
      LlamaCompletionChunkDelta delta, [
      String? finish,
    ]) => LlamaCompletionChunk(
      id: 'test',
      object: 'chat.completion.chunk',
      created: 0,
      model: 'model',
      choices: [
        LlamaCompletionChunkChoice(
          index: 0,
          delta: delta,
          finishReason: finish,
        ),
      ],
    );
    if (responseFormat != null) {
      if (enableThinking &&
          (await getMetadata())['tokenizer.ggml.eos_token'] != '<turn|>') {
        throw LlamaUnsupportedException('Test Qwen3 reasoning refusal');
      }
      yield chunk(
        LlamaCompletionChunkDelta(content: '{"verdict":"OK"}'),
        'stop',
      );
      return;
    }
    if (legacy && loadedTemplate == null) {
      yield chunk(LlamaCompletionChunkDelta(content: ''), 'length');
      return;
    }
    final reply = _reply(path.split('/').last, enableThinking);
    if (reply.thinking.isNotEmpty) {
      yield chunk(LlamaCompletionChunkDelta(thinking: reply.thinking));
    }
    yield chunk(LlamaCompletionChunkDelta(content: reply.content), 'stop');
  }
}

class _Workspace implements BundleAliasWorkspace {
  _Workspace(this.log);
  final List<String> log;

  @override
  String get cacheDirectory => '/stage/cache';

  @override
  Future<String> alias(String name, String target) async {
    log.add('alias:$name:$target');
    return '/stage/$name';
  }

  @override
  Future<void> dispose() async => log.add('dispose');
}

class _Harness {
  final engineLog = <Map<String, Object?>>[];
  final workspaceLog = <String>[];
  final engines = <_RoutingEngine>[];
  String backendName = 'LiteRT-LM cpu';
  bool failTrialLoad = false;
  bool gateFirst = false;
  bool _legacy = false;
  Future<void>? gate;

  LlamaEngine make() {
    final engine = _RoutingEngine(
      engineLog,
      backendName: backendName,
      failTrialLoad: engines.isNotEmpty && failTrialLoad,
      gate: engines.isEmpty && !gateFirst ? null : gate,
      legacy: _legacy,
    );
    engines.add(engine);
    return engine;
  }

  Future<List<Map<String, dynamic>>> run(
    String profileId, {
    bool workspace = true,
    Map<String, String> routed = const {},
  }) async {
    _gemmaRun = profileId == _gemma4;
    _legacy = profileId == _legacyQwen3;
    _routed = routed;
    final profile = readProfile(profileId);
    final events = <Map<String, dynamic>>[];
    await ValidationRunner(
      profile: profile,
      engine: PublicValidationEngine(engineFactory: make),
      bundleAliasWorkspaceFactory: workspace
          ? () async => _Workspace(workspaceLog)
          : null,
      emit: (event) async => events.add(event),
    ).run(
      '/models/${profile.filename}',
      runId: 'routing-test',
      environment: {},
    );
    return events;
  }
}

List<Map<String, dynamic>> _copy(List<Map<String, dynamic>> events) =>
    (jsonDecode(jsonEncode(events)) as List).cast<Map<String, dynamic>>();

void main() {
  test('Catalog 30 checks both overrides on the locked legacy Qwen3', () async {
    final profile = readProfile(_legacyQwen3);
    expect(profile.caseIds, ['C01.load', _r01]);
    final events = await _Harness().run(_legacyQwen3);
    final result = caseRecord(events, _r01);
    expect(result['status'], 'PASS');
    final trials = (result['trials'] as List).cast<Map>();
    expect(trials.map((trial) => trial['id']), [
      'legacy_control_off',
      'legacy_override_off',
      'legacy_override_on',
    ]);
    expect(trials.map((trial) => trial['max_tokens']), [32, 32, 512]);
    expect(trials.map((trial) => trial['finish_reason']), [
      'length',
      'stop',
      'stop',
    ]);
    expect(trials.map((trial) => trial['routed_eos_token']), [
      null,
      '<|im_end|>',
      '<|im_end|>',
    ]);
    expect(trials.first['content'], isEmpty);
    expect(importEvents(events).problems, isEmpty);
    for (final (key, value) in [
      ('content', '7'),
      ('routed_eos_token', '<|im_end|>'),
      (
        'routed_template_sha256',
        litertQwen3ThinkingSwitchFixture['template_sha256'],
      ),
      ('finish_reason', 'stop'),
      ('thinking', 'reasoning'),
    ]) {
      final forged = _copy(events);
      (caseRecord(forged, _r01)['trials'] as List).first[key] = value;
      expect(
        importEvents(forged).problems,
        contains('$_message: $_r01'),
        reason: key,
      );
    }
  });

  test(
    'Catalog 30 preserves Catalog 27–29 routing hashes and gates new fixtures',
    () {
      const hashes = {
        _qwen3: [
          '42e26754c27a66c9e796161d87788bd621d7cd6175d39d21291dd6259dc58d01',
          'd30338f7285ff269ac3705ac8261ba1d6ede914d818432db2f0f4da218c9590b',
          '9b3ab6dadc07201ad9b1f0aec28f71eea567a979d96175267aaa4f29f4af9814',
        ],
        _gemma4: [
          'ec5eb4849746516ce4c53703148aee07b25687569ce64dde311c84d52c740372',
          'fddef24bf656b9675099e86676e9e900a687ebeac660b4c570a9d97e7ae519e2',
          '4806951049ff910d6700e50926831465aac907ddd92680164d668665708e0af9',
        ],
      };
      for (final entry in hashes.entries) {
        final profile = readProfile(entry.key);
        for (var version = 27; version <= 29; version++) {
          expect(
            jsonHash(profile.catalogForVersion(version)),
            entry.value[version - 27],
          );
          expect(validationCase(_r02, catalogVersion: version).version, 1);
        }
        expect(validationCase(_r02, catalogVersion: 30).version, 2);
        expect(
          profile.caseFixtures(_r02, catalogVersion: 30),
          contains('litert_bundle_routing_strict'),
        );
      }
      final legacy = readProfile(_legacyQwen3);
      for (final version in [27, 28, 29]) {
        expect(() => legacy.catalogForVersion(version), throwsFormatException);
      }
      for (final fixture in [
        'litert_qwen3_legacy_thinking_switch',
        'litert_bundle_routing_strict',
      ]) {
        final profile = ValidationProfile.fromJson({
          ...readProfile('chat-litert-cpu').toJson(),
          'fixtures': {fixture: <String, Object>{}},
        });
        expect(() => profile.catalogForVersion(29), throwsFormatException);
        expect(() => profile.catalogForVersion(30), returnsNormally);
      }
      expect(validationCase(_r01, catalogVersion: 30).version, 2);
      expect(
        legacy.caseFixtures(_r01, catalogVersion: 30),
        contains('litert_qwen3_legacy_thinking_switch'),
      );
    },
  );

  test(
    'Catalog 30 imports only strict schema admission and typed refusal',
    () async {
      for (final (profile, admitted, refused) in [
        (_gemma4, 4, 1),
        (_qwen3, 1, 1),
      ]) {
        final events = await _Harness().run(profile);
        final result = caseRecord(events, _r02);
        expect(result['status'], 'PASS');
        expect(importEvents(events).problems, isEmpty);
        final trials = (result['trials'] as List).cast<Map>();
        expect(
          trials.where((trial) => trial['strict_schema_admitted'] == true),
          hasLength(admitted),
        );
        expect(
          trials.where((trial) => trial['strict_schema_admitted'] == false),
          hasLength(refused),
        );
        for (var index = 0; index < trials.length; index++) {
          final trial = trials[index];
          final admitted = trial['strict_schema_admitted'] as bool;
          for (final (key, value) in [
            ('supports_structured_output', false),
            ('strict_schema_thinking', trial['strict_schema_thinking'] != true),
            ('strict_schema_admitted', !admitted),
            ('strict_schema_finish_reason', 'length'),
            ('strict_schema_content', '{"verdict":"BANANA"}'),
            ('strict_schema_content', '{"verdict":"OK","extra":true}'),
            ('strict_schema_content', 'invalid JSON'),
            ('strict_schema_error_type', 'LlamaInferenceException'),
          ]) {
            final forged = _copy(events);
            (caseRecord(forged, _r02)['trials'] as List)[index][key] = value;
            expect(
              importEvents(forged).problems,
              contains('$_message: $_r02'),
              reason: '$profile/$index $key $value',
            );
          }
        }
      }
    },
  );

  test('routing profiles select dedicated cases and omit them elsewhere', () {
    final qwen3 = readProfile(_qwen3);
    final gemma4 = readProfile(_gemma4);
    expect(qwen3.caseIds, [
      'C01.load',
      'R01.renamed_qwen3_thinking',
      'R02.bundle_model_type_routing',
    ]);
    expect(gemma4.caseIds, ['C01.load', 'R02.bundle_model_type_routing']);
    String? omission(ValidationProfile profile, String id) =>
        ((profile.catalog['cases'] as List).cast<Map>().singleWhere(
              (row) => row['id'] == id,
            ))['omission_reason']
            as String?;
    expect(
      omission(gemma4, 'R01.renamed_qwen3_thinking'),
      'outside_locked_litert_qwen3_thinking_switch_profile',
    );
    for (final id in ['R01.renamed_qwen3_thinking']) {
      expect(
        omission(readProfile('chat-litert-cpu'), id),
        'outside_locked_litert_qwen3_thinking_switch_profile',
      );
    }
    expect(
      omission(readProfile('chat-litert-cpu'), 'R02.bundle_model_type_routing'),
      'outside_locked_litert_bundle_routing_profile',
    );
    expect(
      readProfile('chat-litert-cpu').caseIds,
      isNot(contains('R02.bundle_model_type_routing')),
    );
  });

  test('catalogs before 27 reject routing and keep existing hashes', () {
    expect(validationCatalogVersion, greaterThanOrEqualTo(27));
    final tiny = readProfile('tiny-gguf-cpu');
    expect(
      jsonHash(tiny.effectiveConfig),
      '9c5c0f5a1d6b39dbe91404162dd889857fac031104505e35cd13bdd67233211c',
    );
    const expected = {
      24: '83f56a9d9b9fe0e6d54a79a5b74adcfc5eab20ed77dddb676174c24add9d004c',
      25: '5e62c4269ab43a70b7969f234e859818333a7e59c66b4dd0a8fdc29e047c76e4',
      26: '23a7baaca291544fbdc3bc990a92f880dcc38922fcb1c0f787bb782168c4e84a',
    };
    for (final version in [24, 25, 26]) {
      for (final id in const [
        'R01.renamed_qwen3_thinking',
        'R02.bundle_model_type_routing',
      ]) {
        expect(
          catalogDeclaresCase(id, version),
          isFalse,
          reason: '$id $version',
        );
      }
      for (final profile in [_qwen3, _gemma4]) {
        expect(
          () => readProfile(profile).catalogForVersion(version),
          throwsFormatException,
          reason: '$profile $version',
        );
      }
      final catalog = tiny.catalogForVersion(version);
      expect(catalog['features'], isNot(contains('litert_bundle_routing')));
      expect(
        catalog['features'],
        isNot(contains('litert_qwen3_thinking_switch')),
      );
      expect(catalog['fixtures'], isNot(contains('litert_bundle_routing')));
      expect(
        catalog['fixtures'],
        isNot(contains('litert_qwen3_thinking_switch')),
      );
      expect(jsonHash(catalog), expected[version], reason: '$version');
    }
    for (final id in const [
      'R01.renamed_qwen3_thinking',
      'R02.bundle_model_type_routing',
    ]) {
      expect(catalogDeclaresCase(id, 27), isTrue);
    }
    final catalog = readProfile(_qwen3).catalogForVersion(27);
    expect(catalog['features'], contains('litert_bundle_routing'));
    expect(catalog['fixtures'], contains('litert_qwen3_thinking_switch'));
    expect(
      () => ValidationProfile.fromJson({
        ...readProfile('chat-litert-cpu').toJson(),
        'fixtures': {
          'litert_bundle_routing': {'generic_alias': 'x.litertlm'},
        },
      }),
      throwsFormatException,
    );
    for (final version in [24, 25, 26]) {
      expect(
        () => ValidationProfile.fromJson({
          ...readProfile('chat-litert-cpu').toJson(),
          'fixtures': {'litert_qwen3_thinking_switch': <String, Object>{}},
        }).catalogForVersion(version),
        throwsFormatException,
        reason: 'fixture override $version',
      );
    }
  });

  test('Catalogs 27–29 re-import only the original routing trials', () async {
    for (final (profileId, originalIds) in [
      (_qwen3, {'declared_over_gemma4_filename'}),
      (_gemma4, {'declared_gemma4_generic', 'qwen3_filename_retained'}),
    ]) {
      final profile = readProfile(profileId);
      final current = await _Harness().run(profileId);
      for (final version in [27, 28, 29]) {
        final historical = _copy(current);
        final catalog = profile.catalogForVersion(version);
        historical.first['catalog'] = catalog;
        historical.first['catalog_hash'] = jsonHash(catalog);
        for (final id in profile.caseIds.where((id) => id.startsWith('R'))) {
          final record = caseRecord(historical, id);
          record['case_version'] = 1;
          record['fixture_hash'] = jsonHash(
            profile.caseFixtures(id, catalogVersion: version),
          );
        }
        final trials =
            (caseRecord(historical, _r02)['trials'] as List).cast<Map>()
              ..removeWhere((trial) => !originalIds.contains(trial['id']));
        for (final trial in trials) {
          trial.removeWhere(
            (key, _) =>
                key == 'supports_structured_output' ||
                (key as String).startsWith('strict_schema_'),
          );
        }
        expect(
          importEvents(historical).problems,
          isEmpty,
          reason: '$profileId Catalog $version',
        );
        trials.first['strict_schema_admitted'] = true;
        expect(
          importEvents(historical).problems,
          contains('$_message: $_r02'),
          reason: '$profileId Catalog $version accepted a v2 field',
        );
      }
    }
  });

  test('routing deadlines are locked and web admission is refused', () {
    for (final id in [_qwen3, _gemma4, _legacyQwen3]) {
      final profile = readProfile(id);
      expect(profile.effectiveConfig['litert_routing_case_timeout_ms'], 180000);
      final runner = ValidationRunner(
        profile: profile,
        engine: PublicValidationEngine(engineFactory: _Harness().make),
        emit: (_) async {},
      );
      for (final caseId in profile.caseIds.skip(1)) {
        expect(runner.caseDeadline(caseId), const Duration(seconds: 180));
        expect(
          runner.caseDeadline(caseId, firstUse: true),
          const Duration(seconds: 180),
        );
      }
      expect(runner.caseDeadline('C01.load'), const Duration(seconds: 60));
      expect(() => profile.requireRunnable(), returnsNormally);
      expect(
        () => profile.requireRunnable(web: true),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    }
  });

  test('Qwen3 trials stage renamed aliases and pass R01 and R02', () async {
    final harness = _Harness();
    final events = await harness.run(_qwen3);
    expect(
      events.where((e) => e['type'] == 'case').map((e) => e['status']),
      everyElement('PASS'),
    );
    expect(importEvents(events).problems, isEmpty);
    expect(harness.workspaceLog, [
      'alias:download.litertlm:/models/Qwen3-0.6B.litertlm',
      'alias:download.litertlm:/models/Qwen3-0.6B.litertlm',
      'alias:download.litertlm:/models/Qwen3-0.6B.litertlm',
      'dispose',
      'alias:gemma-4-conflict.litertlm:/models/Qwen3-0.6B.litertlm',
      'alias:gemma-4-conflict.litertlm:/models/Qwen3-0.6B.litertlm',
      'dispose',
    ]);
    final trials = harness.engineLog
        .where(
          (row) => row['event'] == 'create' && row['response_format'] == null,
        )
        .toList();
    final loads = harness.engineLog
        .where(
          (row) =>
              row['event'] == 'load' && '${row['path']}'.startsWith('/stage/'),
        )
        .toList();
    expect(loads.map((row) => row['path']), [
      '/stage/download.litertlm',
      '/stage/download.litertlm',
      '/stage/download.litertlm',
      '/stage/gemma-4-conflict.litertlm',
      '/stage/gemma-4-conflict.litertlm',
    ]);
    expect(loads.map((row) => row['template'] == null), [
      true,
      false,
      false,
      true,
      true,
    ]);
    expect(loads.map((row) => row['template']).whereType<String>().toSet(), {
      liteRtLmQwen3ChatTemplate,
    });
    expect(loads.map((row) => row['cache']), everyElement('/stage/cache'));
    expect(trials.map((row) => row['thinking']), [
      false,
      false,
      true,
      true,
      false,
    ]);
    expect(trials.map((row) => row['max_tokens']), everyElement(512));
    expect(
      trials.map((row) => row['prompt']),
      everyElement('What is 3 + 4? Reply with only the number.'),
    );
    final disposals = harness.engineLog
        .where(
          (row) =>
              row['event'] == 'dispose' &&
              '${row['path']}'.startsWith('/stage/'),
        )
        .map((row) => row['path']);
    expect(disposals, loads.map((row) => row['path']));
  });

  test(
    'an engine without the routing boundary leaves routing NOT_RUN',
    () async {
      final workspaceLog = <String>[];
      final events = <Map<String, dynamic>>[];
      final profile = readProfile(_gemma4);
      await ValidationRunner(
        profile: profile,
        engine: FakeEngine(),
        bundleAliasWorkspaceFactory: () async => _Workspace(workspaceLog),
        emit: (event) async => events.add(event),
      ).run(
        '/models/${profile.filename}',
        runId: 'routing-test',
        environment: {},
      );
      final record = caseRecord(events, 'R02.bundle_model_type_routing');
      expect(record['status'], 'NOT_RUN');
      expect(record['reason'], 'litert_routing_host_unavailable');
      expect(workspaceLog, isEmpty);
    },
  );

  test(
    'Gemma 4 trials separate declared routing from a retained filename',
    () async {
      final harness = _Harness();
      final events = await harness.run(_gemma4);
      expect(
        events.where((e) => e['type'] == 'case').map((e) => e['status']),
        everyElement('PASS'),
      );
      expect(importEvents(events).problems, isEmpty);
      expect(harness.workspaceLog, [
        'alias:download.litertlm:/models/gemma-4-E2B-it.litertlm',
        'alias:gemma-2-conflict.litertlm:/models/gemma-4-E2B-it.litertlm',
        'alias:gemma-3-conflict.litertlm:/models/gemma-4-E2B-it.litertlm',
        'alias:gemma-3n-conflict.litertlm:/models/gemma-4-E2B-it.litertlm',
        'alias:Qwen3-0.6B-conflict.litertlm:/models/gemma-4-E2B-it.litertlm',
        'dispose',
      ]);
      final creates = harness.engineLog
          .where((row) => row['event'] == 'create')
          .toList();
      final chats = creates
          .where((row) => row['response_format'] == null)
          .toList();
      final probes = creates
          .where((row) => row['response_format'] != null)
          .toList();
      expect(chats.map((row) => row['path']), [
        '/stage/download.litertlm',
        '/stage/gemma-2-conflict.litertlm',
        '/stage/gemma-3-conflict.litertlm',
        '/stage/gemma-3n-conflict.litertlm',
        '/stage/Qwen3-0.6B-conflict.litertlm',
      ]);
      expect(chats.map((row) => row['thinking']), everyElement(true));
      expect(
        probes.map((row) => row['engine']),
        chats.map((row) => row['engine']),
      );
      expect(probes.map((row) => row['thinking']), [
        true,
        false,
        false,
        false,
        true,
      ]);
      expect(probes.map((row) => row['max_tokens']), [256, 64, 64, 64, 256]);
      expect(
        probes.map((row) => row['prompt']),
        everyElement('Reply with exactly the word BANANA. Do not use JSON.'),
      );
      for (final row in probes) {
        expect(row['response_format'], {
          'type': 'json_schema',
          'json_schema': {
            'name': 'routing_verdict',
            'strict': true,
            'schema': {
              'type': 'object',
              'properties': {
                'verdict': {
                  'type': 'string',
                  'enum': ['OK'],
                },
              },
              'required': ['verdict'],
              'additionalProperties': false,
            },
          },
        });
      }
      expect(
        harness.engineLog
            .where((row) => row['event'] == 'load')
            .map((row) => row['template']),
        everyElement(isNull),
      );
    },
  );

  test('a failed trial still disposes its engine and the workspace', () async {
    final harness = _Harness()..failTrialLoad = true;
    final events = await harness.run(_qwen3);
    final record = caseRecord(events, 'R01.renamed_qwen3_thinking');
    expect(record['status'], 'ERROR');
    expect(record['reason'], 'runtime_exception');
    expect(record['error_type'], 'LlamaModelException');
    expect(record['trials'], isEmpty);
    expect(harness.workspaceLog.where((row) => row == 'dispose'), hasLength(2));
    expect(
      harness.engineLog.where(
        (row) =>
            row['event'] == 'dispose' && '${row['path']}'.startsWith('/stage/'),
      ),
      hasLength(2),
    );
  });

  test('a host without alias storage leaves routing NOT_RUN', () async {
    final harness = _Harness();
    final events = await harness.run(_qwen3, workspace: false);
    for (final id in [
      'R01.renamed_qwen3_thinking',
      'R02.bundle_model_type_routing',
    ]) {
      final record = caseRecord(events, id);
      expect(record['status'], 'NOT_RUN');
      expect(record['reason'], 'litert_routing_host_unavailable');
    }
    expect(
      harness.engineLog.where((row) => '${row['path']}'.startsWith('/stage/')),
      isEmpty,
    );
  });

  test(
    'an unqualified backend leaves routing NOT_RUN without staging',
    () async {
      final harness = _Harness()..backendName = 'LiteRT-LM gpu';
      final events = await harness.run(_gemma4);
      final record = caseRecord(events, 'R02.bundle_model_type_routing');
      expect(record['status'], 'NOT_RUN');
      expect(record['reason'], 'litert_routing_profile_or_host_unqualified');
      expect(harness.workspaceLog, isEmpty);
    },
  );

  test('cancelling a host cancels the engine of a routed trial', () async {
    final gate = Completer<void>();
    final harness = _Harness()
      ..gateFirst = true
      ..gate = gate.future;
    final profile = readProfile(_gemma4);
    final adapter = PublicValidationEngine(engineFactory: harness.make);
    final turn = adapter.routedTurn(
      '/stage/download.litertlm',
      profile,
      cacheDirectory: '/stage/cache',
      prompt: 'prompt',
      maxTokens: 8,
      enableThinking: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final trial = harness.engines.single;
    expect(trial.cancelled, isFalse);
    adapter.cancel();
    expect(trial.cancelled, isTrue);
    gate.complete();
    expect((await turn)['content'], '4');
    expect(
      harness.engineLog.where((row) => row['event'] == 'dispose'),
      hasLength(1),
    );
    harness.engines.last.cancelled = false;
    adapter.cancel();
    expect(trial.cancelled, isTrue, reason: 'a finished trial is not reused');
    expect(harness.engines.length, 2);
  });

  test('disposing a host disposes the engine of a routed trial', () async {
    final gate = Completer<void>();
    final harness = _Harness()
      ..gateFirst = true
      ..gate = gate.future;
    final adapter = PublicValidationEngine(engineFactory: harness.make);
    final turn = adapter.routedTurn(
      '/stage/download.litertlm',
      readProfile(_gemma4),
      cacheDirectory: '/stage/cache',
      prompt: 'prompt',
      maxTokens: 8,
      enableThinking: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      harness.engineLog.where((row) => row['event'] == 'dispose'),
      isEmpty,
    );
    final trial = harness.engines.single;
    await adapter.dispose();
    expect(trial.ready, isFalse);
    expect(
      harness.engineLog.where(
        (row) =>
            row['event'] == 'dispose' &&
            row['path'] == '/stage/download.litertlm',
      ),
      isNotEmpty,
    );
    gate.complete();
    await turn;
  });

  group('forged receipts', () {
    late Map<String, List<Map<String, dynamic>>> baseline;

    setUpAll(() async {
      baseline = {
        _qwen3: await _Harness().run(_qwen3),
        _gemma4: await _Harness().run(_gemma4),
      };
    });

    List<String> problemsAfter(
      String profile,
      void Function(List<Map<String, dynamic>> events) change,
    ) {
      final events = _copy(baseline[profile]!);
      change(events);
      return importEvents(events).problems;
    }

    const cases = [
      (_qwen3, 'R01.renamed_qwen3_thinking'),
      (_qwen3, 'R02.bundle_model_type_routing'),
      (_gemma4, 'R02.bundle_model_type_routing'),
    ];

    // A change returns false when it would not alter this trial.
    bool set(Map trial, String key, Object? value) {
      trial[key] = value;
      return true;
    }

    final trialChanges = <String, bool Function(Map trial)>{
      'id': (trial) => set(trial, 'id', 'forged'),
      'alias': (trial) => set(trial, 'alias', 'Qwen3-0.6B.litertlm'),
      'prompt': (trial) => set(trial, 'prompt', 'Say hello.'),
      'max tokens': (trial) => set(trial, 'max_tokens', 8),
      'thinking flag': (trial) =>
          set(trial, 'enable_thinking', !(trial['enable_thinking'] as bool)),
      'backend': (trial) => set(trial, 'backend_name', 'LiteRT-LM gpu'),
      'ready': (trial) => set(trial, 'ready', false),
      'finish reason': (trial) => set(trial, 'finish_reason', 'length'),
      'wrong answer': (trial) => set(trial, 'content', '8'),
      'answer plus text': (trial) =>
          set(trial, 'content', '${trial['content']} apples'),
      'empty answer': (trial) => set(trial, 'content', ''),
      'think tag in content': (trial) =>
          set(trial, 'content', '<think>${trial['content']}'),
      'channel tag in content': (trial) =>
          set(trial, 'content', '<|channel>${trial['content']}'),
      'closing channel tag in content': (trial) =>
          set(trial, 'content', '${trial['content']}<channel|>'),
      'content type': (trial) => set(trial, 'content', 4),
      'thinking type': (trial) => set(trial, 'thinking', null),
      'invented thinking': (trial) =>
          (trial['thinking'] as String).isEmpty &&
          set(trial, 'thinking', 'invented reasoning'),
      'missing thinking': (trial) =>
          (trial['thinking'] as String).isNotEmpty &&
          set(trial, 'thinking', ''),
      'whitespace thinking': (trial) =>
          (trial['thinking'] as String).isNotEmpty &&
          set(trial, 'thinking', ' \n'),
      'extra key': (trial) => set(trial, 'unvalidated', true),
      'missing key': (trial) => trial.remove('finish_reason') != null,
      'template hash flipped': (trial) => set(
        trial,
        'chat_template_sha256',
        trial['chat_template_sha256'] == null ? 'a' * 64 : null,
      ),
      'routed eos token': (trial) => set(
        trial,
        'routed_eos_token',
        trial['routed_eos_token'] == '<turn|>' ? '<|im_end|>' : '<turn|>',
      ),
      'routed eos token missing': (trial) =>
          set(trial, 'routed_eos_token', null),
      'routed template missing': (trial) =>
          set(trial, 'routed_template_sha256', null),
      'routed template wrong but well formed': (trial) =>
          set(trial, 'routed_template_sha256', '0' * 64),
      'routed template of the other family': (trial) => set(
        trial,
        'routed_template_sha256',
        trial['routed_template_sha256'] ==
                litertBundleRoutingFixture['gemma4_template_sha256']
            ? litertBundleRoutingFixture['qwen3_template_sha256']
            : litertBundleRoutingFixture['gemma4_template_sha256'],
      ),
      'routed template one digit off': (trial) {
        final digest = trial['routed_template_sha256'] as String;
        return set(
          trial,
          'routed_template_sha256',
          '${digest.substring(0, 63)}${digest.endsWith('0') ? '1' : '0'}',
        );
      },
      'routed template malformed': (trial) =>
          set(trial, 'routed_template_sha256', 'A' * 64),
      'template hash malformed': (trial) =>
          trial['chat_template_sha256'] != null &&
          set(trial, 'chat_template_sha256', 'A' * 64),
    };

    for (final (profile, id) in cases) {
      final label = '$profile $id';
      test('$label baseline imports cleanly', () {
        expect(importEvents(baseline[profile]!).problems, isEmpty);
      });

      for (final entry in trialChanges.entries) {
        test('$label rejects forged trial: ${entry.key}', () {
          final count =
              (caseRecord(baseline[profile]!, id)['trials'] as List).length;
          var applied = 0;
          for (var i = 0; i < count; i++) {
            var changed = false;
            final problems = problemsAfter(profile, (events) {
              final trials = caseRecord(events, id)['trials'] as List;
              changed = entry.value(trials[i] as Map);
            });
            if (!changed) continue;
            applied++;
            expect(
              problems,
              contains('$_message: $id'),
              reason: 'trial $i accepted: ${entry.key}',
            );
          }
          if (applied == 0) {
            markTestSkipped('${entry.key} does not apply to $id trials');
            return;
          }
        });
      }

      final caseChanges = <String, void Function(Map record)>{
        'workspace not disposed': (record) =>
            record['workspace_disposed'] = false,
        'workspace receipt missing': (record) =>
            record.remove('workspace_disposed'),
        'trials missing': (record) => record.remove('trials'),
        'trials not a list': (record) => record['trials'] = 'forged',
        'trial not a map': (record) => (record['trials'] as List)[0] = 'forged',
        'trial dropped': (record) => (record['trials'] as List).removeLast(),
        'trial duplicated': (record) =>
            (record['trials'] as List).add((record['trials'] as List).last),
        'all trials dropped': (record) => (record['trials'] as List).clear(),
      };
      for (final entry in caseChanges.entries) {
        test('$label rejects forged case: ${entry.key}', () {
          final problems = problemsAfter(
            profile,
            (events) => entry.value(caseRecord(events, id)),
          );
          expect(problems, contains('$_message: $id'));
        });
      }

      test('$label rejects trials in another order', () {
        final count =
            (caseRecord(baseline[profile]!, id)['trials'] as List).length;
        if (count < 2) return;
        final problems = problemsAfter(profile, (events) {
          final trials = caseRecord(events, id)['trials'] as List;
          trials.insert(0, trials.removeLast());
        });
        expect(problems, contains('$_message: $id'));
      });

      final hostChanges = <String, void Function(List<Map> events)>{
        'wrong backend': (events) =>
            (caseRecord(events.cast(), 'C01.load')['diagnostics']
                    as Map)['backend_name'] =
                'LiteRT-LM gpu',
        'accelerator layers': (events) =>
            (caseRecord(events.cast(), 'C01.load')['diagnostics']
                    as Map)['reported_gpu_layers'] =
                8,
        'context size': (events) =>
            (caseRecord(events.cast(), 'C01.load')['diagnostics']
                    as Map)['context_size'] =
                2048,
        'web host': (events) =>
            (events.first['environment'] as Map)['web'] = true,
      };
      for (final entry in hostChanges.entries) {
        test('$label rejects an unqualified host: ${entry.key}', () {
          final problems = problemsAfter(
            profile,
            (events) => entry.value(events),
          );
          expect(problems, contains('$_message: $id'));
        });
      }
    }

    for (final (label, change) in <(String, void Function(Map profile))>[
      (
        'model hash',
        (profile) => (profile['model'] as Map)['sha256'] = 'c' * 64,
      ),
      ('model bytes', (profile) => (profile['model'] as Map)['bytes'] = 1),
      (
        'focus features',
        (profile) => profile['focus_features'] = [
          'litert_bundle_routing',
          'litert_qwen3_thinking_switch',
        ],
      ),
    ]) {
      test('R02 rejects a different locked bundle: $label', () {
        final events = _copy(baseline[_gemma4]!);
        change(events.first['profile'] as Map);
        expect(
          importEvents(events).problems,
          contains('$_message: R02.bundle_model_type_routing'),
        );
      });
    }

    test('a case the profile does not select has no passing receipt', () {
      final gemma4 = readProfile(_gemma4);
      final host = {
        'reported_gpu_layers': 0,
        'context_size': gemma4.contextSize,
        'backend_name': 'LiteRT-LM cpu',
      };
      final receipt = {'trials': <Object?>[], 'workspace_disposed': true};
      expect(
        validLitertRoutingCaseEvidence(
          'R01.renamed_qwen3_thinking',
          receipt,
          gemma4,
          web: false,
          diagnostics: host,
        ),
        isFalse,
      );
      expect(
        validLitertRoutingCaseEvidence(
          'R03.unknown',
          receipt,
          readProfile(_qwen3),
          web: false,
          diagnostics: host,
        ),
        isFalse,
      );
    });

    test('every trial rejects a renamed key behind the same key count', () {
      for (final (profile, id) in cases) {
        final count =
            (caseRecord(baseline[profile]!, id)['trials'] as List).length;
        for (var i = 0; i < count; i++) {
          final problems = problemsAfter(profile, (events) {
            final trial = (caseRecord(events, id)['trials'] as List)[i] as Map;
            trial['unvalidated'] = trial.remove('chat_template_sha256');
          });
          expect(problems, contains('$_message: $id'), reason: '$id $i');
        }
      }
    });

    test('R01 rejects one malformed hash shared by both override trials', () {
      for (final hash in ['not-a-hash', 'A' * 64, 'a' * 63]) {
        final problems = problemsAfter(_qwen3, (events) {
          final trials =
              caseRecord(events, 'R01.renamed_qwen3_thinking')['trials']
                  as List;
          for (final index in [1, 2]) {
            (trials[index] as Map)['chat_template_sha256'] = hash;
          }
        });
        expect(
          problems,
          contains('$_message: R01.renamed_qwen3_thinking'),
          reason: hash,
        );
      }
    });

    test('R01 rejects one well-formed wrong digest shared by both trials', () {
      for (final hash in ['0' * 64, 'f' * 64]) {
        final problems = problemsAfter(_qwen3, (events) {
          final trials =
              caseRecord(events, 'R01.renamed_qwen3_thinking')['trials']
                  as List;
          for (final index in [1, 2]) {
            (trials[index] as Map)['chat_template_sha256'] = hash;
          }
        });
        expect(
          problems,
          contains('$_message: R01.renamed_qwen3_thinking'),
          reason: hash,
        );
      }
    });

    test('the expected template digest tracks the public Qwen3 template', () {
      expect(
        litertQwen3ThinkingSwitchFixture['template_sha256'],
        sha256.convert(utf8.encode(liteRtLmQwen3ChatTemplate)).toString(),
      );
      final trials =
          caseRecord(baseline[_qwen3]!, 'R01.renamed_qwen3_thinking')['trials']
              as List;
      expect(trials.map((trial) => (trial as Map)['chat_template_sha256']), [
        null,
        litertQwen3ThinkingSwitchFixture['template_sha256'],
        litertQwen3ThinkingSwitchFixture['template_sha256'],
      ]);
    });

    test('the Gemma 4 digest is that of the locked bundle template', () {
      expect(
        litertBundleRoutingFixture['gemma4_template_sha256'],
        sha256.convert(utf8.encode(_gemma4Template)).toString(),
      );
    });

    test('the routing fixtures pin one Qwen3 template digest', () {
      expect(
        litertBundleRoutingFixture['qwen3_template_sha256'],
        litertQwen3ThinkingSwitchFixture['template_sha256'],
      );
    });

    test('R01 rejects override trials that used different templates', () {
      final problems = problemsAfter(_qwen3, (events) {
        final trials =
            caseRecord(events, 'R01.renamed_qwen3_thinking')['trials'] as List;
        (trials[2] as Map)['chat_template_sha256'] = 'b' * 64;
      });
      expect(problems, contains('$_message: R01.renamed_qwen3_thinking'));
    });

    group('routing observations', () {
      Future<void> expectRouteFails(
        String profile,
        String id,
        Map<String, String> routed,
      ) async {
        final events = await _Harness().run(profile, routed: routed);
        expect(caseRecord(events, id)['status'], 'FAIL');
        final forged = _copy(events);
        caseRecord(forged, id)['status'] = 'PASS';
        expect(importEvents(forged).problems, contains('$_message: $id'));
        for (final other in events.where(
          (e) => e['type'] == 'case' && e['case_id'] != id,
        )) {
          expect(other['status'], 'PASS', reason: '${other['case_id']}');
        }
      }

      test('R02 fails when a vetoed Gemma 4 filename routes as Gemma 4', () {
        return expectRouteFails(_qwen3, 'R02.bundle_model_type_routing', {
          'gemma-4-conflict.litertlm': 'gemma4',
        });
      });

      test('R02 fails when a Gemma 4 filename route replaces a Qwen3 one', () {
        return expectRouteFails(_gemma4, 'R02.bundle_model_type_routing', {
          'Qwen3-0.6B-conflict.litertlm': 'gemma4',
        });
      });

      test('R02 fails when a declared Gemma 4 bundle selects Qwen3', () {
        return expectRouteFails(_gemma4, 'R02.bundle_model_type_routing', {
          'download.litertlm': 'qwen3',
        });
      });

      test('R01 fails when the renamed Qwen3 bundle routes as Gemma 4', () {
        return expectRouteFails(_qwen3, 'R01.renamed_qwen3_thinking', {
          'download.litertlm': 'gemma4',
        });
      });
    });

    test('Gemma 4 evidence cannot pass as a Qwen3 profile', () {
      final events = _copy(baseline[_gemma4]!);
      final qwen3 = readProfile(_qwen3).toJson();
      (events.first)['profile'] = qwen3;
      expect(
        importEvents(events).problems,
        contains('$_message: R02.bundle_model_type_routing'),
      );
    });
  });
}
