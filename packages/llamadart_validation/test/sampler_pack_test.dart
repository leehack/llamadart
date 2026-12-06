import 'dart:convert';
import 'dart:io';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/sampler_evidence.dart';
import 'package:test/test.dart';

import 'validation_test.dart' as harness;

const cpuDiagnostics = {
  'backend_name': 'CPU',
  'context_size': 256,
  'reported_gpu_layers': 0,
};
const caseIds = [
  'G01.capability',
  'G02.min_p',
  'G03.repeat_penalty',
  'G04.presence_penalty',
  'G05.thinking_budget',
];
const nativeControlCaseIds = [
  'G06.frequency_penalty',
  'G07.penalty_last_n',
  'G08.logit_bias',
];
const generatedLogprobCaseId = 'G09.token_logprobs';
const extendedCaseControls = {
  'G10.typical_p': SamplerControl.typicalP,
  'G11.top_n_sigma': SamplerControl.topNSigma,
  'G12.xtc': SamplerControl.xtc,
  'G13.dynamic_temperature': SamplerControl.dynamicTemperature,
  'G14.mirostat': SamplerControl.mirostat,
  'G15.dry': SamplerControl.dry,
  'G16.mirostat_v1': SamplerControl.mirostat,
  'G17.dry_sequence_breakers': SamplerControl.dry,
};
const seededExtendedCaseIds = {
  'G11.top_n_sigma',
  'G13.dynamic_temperature',
  'G14.mirostat',
  'G16.mirostat_v1',
};
const catalog19CaseIds = ['G16.mirostat_v1', 'G17.dry_sequence_breakers'];
const greedy = ' Lily saw a ball. Lily saw a dog. Lily saw a cat.';
const free = ', and she was very happy about it today';

ValidationProfile profile([String id = 'sampler-gguf-cpu']) =>
    ValidationProfile.fromJson(
      jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
          as Map<String, dynamic>,
    );

ValidationProfile focused(String id) => ValidationProfile.fromJson(
  profile(id).toJson()
    ..['selection'] = 'focused'
    ..['focus_features'] = ['sampler_controls'],
);

/// Word-level model of the public sampler semantics; [fault] breaks one.
class SamplerEngine extends harness.FakeEngine
    implements SamplerValidationEngine, SamplerTokenValidationEngine {
  String? fault;
  Map<String, bool> flags = {
    'penalty': true,
    'presence_penalty': true,
    'min_p': true,
    'thinking_budget': true,
  };
  Map<String, dynamic> diagnosticsValue = {...cpuDiagnostics};
  var penalizedRuns = 0;

  @override
  Future<List<LlamaGeneratedTokenLogprobs>?> generateSampledTokens(
    String prompt,
    GenerationParams params,
  ) async {
    final fixture = profile().fixtures['native_sampler_tokens'] as Map;
    expect(prompt, fixture['prompt']);
    expect(params.reusePromptPrefix, false);
    expect([params.topK, params.topP, params.minP], [0, 1, 0]);
    final discrimination =
        profile().fixtures['sampler_control_discrimination'] as Map;
    if (params.penalty != 1 || params.presencePenalty != 0) {
      expect([params.temp, params.maxTokens, params.topLogprobs], [0, 12, 0]);
      if (params.penalty != 1) {
        expect([params.penalty, params.presencePenalty], [1.5, 0]);
        penalizedRuns++;
        if (fault == 'penalty_ignored' ||
            fault == 'repeat_as_presence' ||
            (fault == 'penalty_unstable' && penalizedRuns.isEven)) {
          return tokenRecords((fixture['greedy'] as List).cast<int>());
        }
        return tokenRecords(
          (discrimination['repeat_tokens'] as List).cast<int>(),
        );
      }
      expect(params.presencePenalty, 2);
      final tokens = switch (fault) {
        'presence_repeats' => fixture['greedy'],
        'presence_as_frequency' => fixture['frequency'],
        _ => discrimination['presence_tokens'],
      };
      return tokenRecords((tokens as List).cast<int>());
    }
    if (params.topLogprobs == 3) {
      expect(params.temp, 0);
      expect(params.maxTokens, 3);
      if (fault == 'missing_token_records') return null;
      final baseline = profile().fixtures['generated_token_logprobs'] as Map;
      final positions = (baseline['positions'] as List).cast<List>();
      return positions.map((position) {
        final top = [
          for (final row in position.cast<List>())
            LlamaTokenLogprob(
              token: row[0] as int,
              bytes: utf8.encode(row[1] as String),
              logprob: row[2] as double,
            ),
        ];
        return LlamaGeneratedTokenLogprobs(sampled: top.first, top: top);
      }).toList();
    }
    expect(params.topLogprobs, 0);
    if (params.maxTokens == 16) {
      if (fault == 'missing_token_records') return null;
      expect(params.temp, 0);
      final dry = profile().fixtures['dry_breaker_discrimination'] as Map;
      final key = switch (params) {
        GenerationParams(dryMultiplier: 0) => 'off_tokens',
        GenerationParams(
          dryMultiplier: 2,
          dryBase: 1.75,
          dryAllowedLength: 2,
          dryPenaltyLastN: 64,
          drySequenceBreakers: ['to'],
        ) =>
          switch (fault) {
            'dry_disabled_with_custom_breakers' => 'off_tokens',
            'ignore_G17.dry_sequence_breakers' => 'default_tokens',
            _ => 'custom_tokens',
          },
        GenerationParams(
          dryMultiplier: 2,
          dryBase: 1.75,
          dryAllowedLength: 2,
          dryPenaltyLastN: 64,
        ) =>
          'default_tokens',
        _ => throw StateError('Unexpected DRY breaker request'),
      };
      return tokenRecords((dry[key] as List).cast<int>());
    }
    expect(params.maxTokens, 12);
    final extended = switch (params) {
      GenerationParams(typicalP: 0.2) => 'G10.typical_p',
      GenerationParams(topNSigma: 0.001, temp: 1.5) => 'G11.top_n_sigma',
      GenerationParams(xtcProbability: 1, xtcThreshold: 0.15) => 'G12.xtc',
      GenerationParams(dynatempRange: 1.4, dynatempExponent: 100, temp: 1.5) =>
        'G13.dynamic_temperature',
      GenerationParams(
        mirostat: 2,
        mirostatTau: 0.5,
        mirostatEta: 0.1,
        temp: 1.5,
      ) =>
        'G14.mirostat',
      GenerationParams(
        mirostat: 2,
        mirostatTau: 3.0,
        mirostatEta: 0.1,
        temp: 1.5,
      ) =>
        'G16.mirostat_v2_control',
      GenerationParams(
        mirostat: 1,
        mirostatTau: 3.0,
        mirostatEta: 0.1,
        temp: 1.5,
      ) =>
        'G16.mirostat_v1',
      GenerationParams(
        dryMultiplier: 2,
        dryBase: 1.75,
        dryAllowedLength: 2,
        dryPenaltyLastN: 64,
      ) =>
        'G15.dry',
      _ => null,
    };
    if (extended != null && fault == 'missing_token_records') return null;
    final active = extended != null && fault != 'ignore_$extended';
    if (extended == 'G16.mirostat_v1' && fault == 'mirostat_v1_greedy') {
      return tokenRecords((fixture['greedy'] as List).cast<int>());
    }
    if (params.temp == 1.5) {
      expect(params.seed, isIn([1, 2, 3, 4]));
      return tokenRecords(
        !active
            ? [100 + params.seed!, 200]
            : switch (extended) {
                'G11.top_n_sigma' => (fixture['greedy'] as List).cast<int>(),
                'G13.dynamic_temperature' => [300 + params.seed!, 400],
                'G14.mirostat' => [500 + params.seed!, 600],
                'G16.mirostat_v1' => [700 + params.seed!, 800],
                'G16.mirostat_v2_control' => [900 + params.seed!, 1000],
                _ => throw StateError('Unexpected sampled control: $extended'),
              },
      );
    }
    expect(params.temp, 0);
    if (active) {
      final locked = profile().fixtures['extended_sampler_controls'] as Map;
      return tokenRecords((locked[extended] as List).cast<int>());
    }
    final key = switch (params) {
      GenerationParams(logitBias: {2296: 8.0}) when fault != 'ignore_bias' =>
        'biased',
      GenerationParams(frequencyPenalty: 2.0, penaltyLastN: 8)
          when fault != 'ignore_window' && fault != 'ignore_frequency' =>
        'short_history',
      GenerationParams(frequencyPenalty: 2.0)
          when fault != 'ignore_frequency' =>
        'frequency',
      _ => 'greedy',
    };
    return tokenRecords((fixture[key] as List).cast<int>());
  }

  List<LlamaGeneratedTokenLogprobs> tokenRecords(List<int> tokens) => [
    for (final token in tokens)
      LlamaGeneratedTokenLogprobs(
        sampled: LlamaTokenLogprob(token: token, bytes: [], logprob: -1),
        top: [],
      ),
  ];

  @override
  Future<Map<String, dynamic>> diagnostics() async => {...diagnosticsValue};

  @override
  Future<LlamaEngineCapabilities> samplerCapabilities() async =>
      LlamaEngineCapabilities(
        isSupported: true,
        supportsPenalty: flags['penalty']!,
        supportsPresencePenalty: flags['presence_penalty']!,
        supportsMinP: flags['min_p']! || fault == 'reports_min_p',
        supportsThinkingBudget: flags['thinking_budget']!,
        supportsTokenLogprobs: fault != 'missing_logprob_support',
        samplerControls:
            {
              SamplerControl.frequencyPenalty,
              SamplerControl.penaltyLastN,
              SamplerControl.logitBias,
              ...extendedCaseControls.values,
            }..removeAll(
              extendedCaseControls.entries
                  .where((entry) => fault == 'missing_${entry.key}')
                  .map((entry) => entry.value),
            ),
      );

  @override
  Future<String> generateSampled(String prompt, GenerationParams params) async {
    final budget = params.thinkingBudget;
    void reject(String flag, bool requested) {
      if (!requested || flags[flag]! || fault == 'accepts_unsupported') return;
      if (fault == 'unsupported_wrong_type') throw StateError(flag);
      throw LlamaUnsupportedException('$flag unsupported');
    }

    reject('penalty', params.penalty != 1);
    reject('presence_penalty', params.presencePenalty != 0);
    reject('min_p', params.minP != 0);
    reject('thinking_budget', budget != null);
    if (prompt.endsWith('<think>')) {
      final words = free.split(' ');
      String take(int n) => words.take(n).join(' ');
      if (budget == null) {
        return fault == 'free_closes' && params.maxTokens > 4
            ? '$free</think>'
            : take(params.maxTokens);
      }
      if (budget.startTag == null) {
        if (fault == 'untagged_accepted') return free;
        throw ArgumentError('tags required');
      }
      if (fault == 'budget_ignored') return free;
      final prefix = fault == 'budget_late'
          ? take(budget.maxTokens + 1)
          : take(budget.maxTokens);
      final separator = fault == 'budget_extra_space' ? '  ' : ' ';
      return '$prefix$separator${budget.forcedMessage}${budget.endTag}. More text.';
    }
    if (params.temp > 0) {
      if (params.minP >= 1 && fault != 'min_p_ignored') return greedy;
      if (params.minP == 0.4 ||
          (params.minP == 0.2 && fault == 'intermediate_min_p_as_stricter')) {
        return ' stricter seed ${params.seed} story.';
      }
      if (params.minP == 0.2) {
        if (fault == 'intermediate_min_p_greedy') return greedy;
        return ' intermediate seed ${params.seed} story.';
      }
      return fault == 'control_greedy' ? greedy : ' seed ${params.seed} story.';
    }
    return greedy;
  }
}

Future<List<Map<String, dynamic>>> runSampler({
  String? fault,
  ValidationProfile? selected,
  bool adapter = true,
  Map<String, bool>? flags,
  Map<String, dynamic>? diagnostics,
}) async {
  final target = selected ?? profile();
  final engine = SamplerEngine()..fault = fault;
  if (flags != null) engine.flags = flags;
  if (target.runtime == 'litert') {
    engine.diagnosticsValue = {'backend_name': 'LiteRT-LM CPU'};
  }
  if (diagnostics != null) engine.diagnosticsValue = diagnostics;
  final events = <Map<String, dynamic>>[];
  await ValidationRunner(
    profile: target,
    engine: adapter ? engine : harness.FakeEngine(),
    emit: (event) async => events.add(event),
  ).run(
    'model.gguf',
    runId: 'sampler-test',
    environment: {
      'source_commit': 'a' * 40,
      'source_dirty': false,
      'hook_sha256': 'b' * 64,
      'native_tag': 'v0.7.0-2',
    },
    preparation: {
      'verified': true,
      'sha256': target.modelHash,
      'bytes': target.model['bytes'],
    },
  );
  return events;
}

Map<String, dynamic> record(List<Map<String, dynamic>> events, String id) =>
    events.firstWhere((e) => e['case_id'] == id && e['type'] == 'case');
List<Map<String, dynamic>> copy(List<Map<String, dynamic>> events) =>
    (jsonDecode(jsonEncode(events)) as List).cast<Map<String, dynamic>>();
ValidationReport report(List<Map<String, dynamic>> events) =>
    ValidationReport.parse(events.map(jsonEncode).join('\n'));

List<Map<String, dynamic>> historicalSampler(
  List<Map<String, dynamic>> events,
  int version,
) {
  final selected = profile();
  final historical = copy(events);
  harness.dropUndeclared(historical, selected, version);
  final minP = record(historical, 'G02.min_p')..remove('stricter');
  final catalog = selected.catalogForVersion(version);
  historical.first['catalog'] = catalog;
  historical.first['catalog_hash'] = jsonHash(catalog);
  if (version >= 22) return historical;
  minP
    ..remove('intermediate')
    ..remove('intermediate_repeat');
  for (final (id, applied) in [
    ('G03.repeat_penalty', ' Lily saw a ball. Then a dog ran.'),
    ('G04.presence_penalty', ' Lily saw a ball. A dog ran away.'),
  ]) {
    record(historical, id)
      ..remove('capability_reported')
      ..remove('control_tokens')
      ..remove('applied_tokens')
      ..remove('repeat_tokens')
      ..addAll({'baseline': greedy, 'penalized': applied, 'repeat': applied});
  }
  return historical;
}

const liteRtFlags = {
  'penalty': true,
  'presence_penalty': false,
  'min_p': false,
  'thinking_budget': false,
};

class _SamplerBackend
    implements
        LlamaBackend,
        BackendGenerationCapabilitiesSupport,
        BackendTokenLogprobsReporting {
  final _tokenReports = Expando<List<LlamaGeneratedTokenLogprobs>>();
  bool minP = true;
  GenerationParams? params;
  @override
  bool get supportsUrlLoading => false;
  @override
  Future<void> setLogLevel(LlamaLogLevel level) async {}
  @override
  Future<int> modelLoad(String path, ModelParams params) async => 1;
  @override
  Future<int> contextCreate(int modelHandle, ModelParams params) async => 1;
  @override
  Future<void> contextFree(int handle) async {}
  @override
  Future<void> modelFree(int handle) async {}
  @override
  Future<void> dispose() async {}
  @override
  void cancelGeneration() {}
  @override
  Future<int> getContextSize(int handle) async => 256;
  @override
  Future<String> getBackendName() async => 'CPU';
  @override
  Future<Map<String, String>> modelMetadata(int handle) async => {};
  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      BackendGenerationCapabilities(
        penalty: true,
        presencePenalty: true,
        minP: minP,
        thinkingBudget: true,
        tokenLogprobs: true,
      );
  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) {
    this.params = params;
    final bytes = utf8.encode(' sampled');
    final stream = Stream<List<int>>.value(bytes);
    if (params.topLogprobs != null) {
      final token = LlamaTokenLogprob(token: 9, bytes: bytes, logprob: -0.2);
      _tokenReports[stream] = [
        LlamaGeneratedTokenLogprobs(sampled: token, top: [token]),
      ];
    }
    return stream;
  }

  @override
  List<LlamaGeneratedTokenLogprobs> takeTokenLogprobs(
    Stream<List<int>> generation,
  ) {
    final result = _tokenReports[generation];
    _tokenReports[generation] = null;
    return result ?? [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('catalog 15 selects the pack and earlier catalogs omit it', () {
    final selected = profile();
    expect(selected.caseIds, containsAll(caseIds));
    expect(() => selected.catalogForVersion(14), throwsFormatException);
    final tiny = profile('tiny-gguf-cpu');
    for (var version = 1; version <= 14; version++) {
      final catalog = tiny.catalogForVersion(version);
      expect(catalog['features'], isNot(contains('sampler_controls')));
      expect(catalog['fixtures'], isNot(contains('sampler_controls')));
      expect(
        tiny.caseIdsForCatalog(version).any((id) => id.startsWith('G')),
        false,
      );
      expect(catalogDeclaresCase('G01.capability', version), false);
    }
    expect(catalogDeclaresCase('G01.capability', 15), true);
  });

  test('new native sampler cases are absent from catalog 15', () {
    final selected = profile();
    const added = [...nativeControlCaseIds, generatedLogprobCaseId];
    expect(selected.caseIds, containsAll(added));
    expect(selected.caseIdsForCatalog(15), containsAll(caseIds));
    final oldFixtures = selected.catalogForVersion(15)['fixtures'];
    for (final fixture in [
      'native_sampler_tokens',
      'generated_token_logprobs',
    ]) {
      expect(oldFixtures, isNot(contains(fixture)));
    }
    for (final id in added) {
      expect(catalogDeclaresCase(id, 15), false);
      expect(selected.caseIdsForCatalog(15), isNot(contains(id)));
    }
  });

  test('extended sampler controls run only on the locked sampler profile', () {
    final selected = profile();
    expect(selected.caseIds.where((id) => id.startsWith('G')), [
      ...caseIds,
      ...nativeControlCaseIds,
      generatedLogprobCaseId,
      ...extendedCaseControls.keys,
    ]);
    for (final id in extendedCaseControls.keys) {
      expect(catalogDeclaresCase(id, 18), !catalog19CaseIds.contains(id));
      expect(catalogDeclaresCase(id, 19), isTrue);
      for (final name in [
        'tiny-gguf-cpu',
        'chat-gguf-metal',
        'chat-litert-cpu',
      ]) {
        final other = focused(name);
        expect(other.caseIds, isNot(contains(id)), reason: name);
        final omitted = (other.catalog['cases'] as List)
            .cast<Map>()
            .singleWhere((definition) => definition['id'] == id);
        expect(
          omitted['omission_reason'],
          'outside_locked_sampler_token_profile',
        );
      }
    }
  });

  test('catalog 19 sampler gaps have passing cases in the registry', () async {
    final selected = profile();
    final registry =
        jsonDecode(File('assets/capability_coverage.json').readAsStringSync())
            as Map;
    final pack = (registry['packs'] as List).cast<Map>().singleWhere(
      (entry) => entry['id'] == 'sampler_controls',
    );
    expect(pack['cases'], containsAll(catalog19CaseIds));

    final events = await runSampler();
    for (final id in catalog19CaseIds) {
      expect(selected.caseIdsForCatalog(18), isNot(contains(id)));
      expect(selected.caseIds, contains(id));
      expect(record(events, id)['status'], 'PASS', reason: id);
    }
    expect(report(events).problems, isEmpty);

    final aliasesV2 = copy(events);
    final v1 = record(aliasesV2, 'G16.mirostat_v1');
    for (final trial in (v1['trials'] as List).cast<Map>()) {
      trial['mirostat_v2_tokens'] = trial['applied_tokens'];
    }
    expect(
      report(aliasesV2).problems,
      contains('Invalid sampler-control case evidence: G16.mirostat_v1'),
    );
  });

  test('G16 rejects greedy fallback in the runner and importer', () async {
    const id = 'G16.mirostat_v1';
    final fallback = await runSampler(fault: 'mirostat_v1_greedy');
    expect(record(fallback, id)['status'], 'FAIL');

    final forged = copy(await runSampler());
    final row = record(forged, id);
    final fixture = profile().fixtures['native_sampler_tokens'] as Map;
    expect(row['greedy_tokens'], fixture['greedy']);
    final trials = (row['trials'] as List).cast<Map>();
    for (final trial in trials.skip(1)) {
      trial['applied_tokens'] = trial['repeat_tokens'] = fixture['greedy'];
    }
    expect(
      report(forged).problems,
      contains('Invalid sampler-control case evidence: $id'),
      reason: 'One non-greedy seed is insufficient',
    );

    final missingGreedy = copy(await runSampler());
    record(missingGreedy, id).remove('greedy_tokens');
    expect(
      report(missingGreedy).problems,
      contains('Invalid sampler-control case evidence: $id'),
    );
  });

  test('G17 rejects DRY disabled with custom breakers', () async {
    const id = 'G17.dry_sequence_breakers';
    final fallback = await runSampler(
      fault: 'dry_disabled_with_custom_breakers',
    );
    expect(record(fallback, id)['status'], 'FAIL');

    final events = await runSampler();
    final row = record(events, id);
    expect(row['applied_tokens'], isNot(row['control_tokens']));
    expect(row['applied_tokens'], isNot(row['dry_off_tokens']));
    expect(row['dry_off_tokens'], isNot(row['control_tokens']));
    final forged = copy(events);
    final disabled = record(forged, id);
    disabled['applied_tokens'] = disabled['repeat_tokens'] =
        disabled['dry_off_tokens'];
    expect(
      report(forged).problems,
      contains('Invalid sampler-control case evidence: $id'),
    );

    final missingOff = copy(events);
    record(missingOff, id).remove('dry_off_tokens');
    expect(
      report(missingOff).problems,
      contains('Invalid sampler-control case evidence: $id'),
    );
  });

  test(
    'catalogs 15 through 22 preserve their sampler inventories and hashes',
    () async {
      const hashes = {
        15: 'a5d9f4367ecd93dda96016e9edb98f783676a54cc17105d038b519dea4c16b10',
        16: '59b5683d79d261906b95da5836f967e260c5e13d5d912d55b32c696618f84e42',
        17: '9db51d7e5b6b0bb93a49b5fb5a1065d913fba97c97e08714455f3f956621bdcb',
        18: '79008d2ee7fdb456c0a4aeb8f1438e59575b56dcbf1ff9e33fb0fee7803c2e4d',
        19: '702c3553ce4e5e42ce1e27b9ef9c50f250b2993b5044c974fc67c1201c806bb0',
        20: 'dd2a2d98e2873a8a35ffd0a3b7c30fe35900d7ced1f98ba8b82297bf9e100ba5',
        21: 'c192f5fc117c046625dd15b5d76e024c2216757594ba4d9c4ab2ddf1c6544849',
        22: '71223288d4e0b1805fcfb6b2bd068834e6638355fe8b65c506dc1ba7cb09eb4d',
      };
      final selected = profile();
      final events = await runSampler();
      for (final entry in hashes.entries) {
        final version = entry.key;
        final catalog = selected.catalogForVersion(version);
        expect(jsonHash(catalog), entry.value);
        expect(
          catalog['fixtures'],
          isNot(contains('min_p_threshold_discrimination')),
        );
        if (version < 22) {
          expect(
            catalog['fixtures'],
            isNot(contains('sampler_control_discrimination')),
          );
        }
        if (version < 21) {
          expect(
            catalog['fixtures'],
            isNot(contains('dry_breaker_discrimination')),
          );
        }
        if (version < 20) {
          expect(catalog['fixtures'], isNot(contains('mirostat_v1_sampling')));
        }
        if (version < 19) {
          expect(catalog['fixtures'], isNot(contains('sampler_variants')));
        }
        if (version < 18) {
          expect(
            catalog['fixtures'],
            isNot(contains('extended_sampler_controls')),
          );
        }
        for (final id in extendedCaseControls.keys) {
          expect(
            catalogDeclaresCase(id, version),
            version >= 19 || (version == 18 && !catalog19CaseIds.contains(id)),
          );
        }
        final historical = historicalSampler(events, version);
        for (final id in caseIds) {
          expect(
            record(historical, id)['case_version'],
            version < 22 || id == 'G01.capability' ? 1 : 2,
          );
        }
        if (version == 19) {
          final mirostat = record(historical, 'G16.mirostat_v1')
            ..remove('greedy_tokens');
          final greedy =
              (selected.fixtures['native_sampler_tokens'] as Map)['greedy'];
          for (final trial in (mirostat['trials'] as List).cast<Map>()) {
            trial['applied_tokens'] = trial['repeat_tokens'] = greedy;
          }
        }
        if (version >= 19 && version < 21) {
          final dry = record(historical, 'G17.dry_sequence_breakers')
            ..remove('dry_off_tokens');
          final native = selected.fixtures['native_sampler_tokens'] as Map;
          final extended =
              selected.fixtures['extended_sampler_controls'] as Map;
          dry['control_tokens'] = extended['G15.dry'];
          dry['applied_tokens'] = dry['repeat_tokens'] = native['greedy'];
        }
        expect(
          report(historical).problems,
          isEmpty,
          reason: 'catalog $version',
        );
      }
    },
  );

  test('catalog 14 keeps its original hashes', () {
    const hashes = {
      'tiny-gguf-cpu':
          'aaaf748c266a7f3b5e0c80877bca14a455261f2347ccf2f08e9c24634db55d44',
      'state-gguf-cpu':
          '1e58fbdfb80677c7aeff848c1706510ec2ea834c812a503c3664bb5a07eaa607',
      'scoring-gguf-cpu':
          '3eb7afb4ac3809b2c38d1ec501e5d7da86e61e2f77b169ed7c80c6692cb3cd0a',
      'chat-litert-cpu':
          'c6ed22c003634eea5ea686daa89289ecb1b421268f2c4c1ccbd2c646cbb76d20',
    };
    for (final entry in hashes.entries) {
      expect(
        jsonHash(profile(entry.key).catalogForVersion(14)),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('only the CPU native profile runs more than the capability case', () {
    for (final name in ['chat-gguf-metal', 'chat-litert-cpu']) {
      final selected = focused(name);
      expect(selected.caseIds.where((id) => id.startsWith('G')), [
        'G01.capability',
      ]);
      final omitted = (selected.catalog['cases'] as List)
          .cast<Map>()
          .singleWhere((c) => c['id'] == 'G02.min_p');
      expect(
        omitted['omission_reason'],
        'outside_initial_native_cpu_sampler_scope',
      );
    }
  });

  test('a profile cannot override the shared sampler fixture', () {
    final data = profile().toJson();
    for (final key in [
      'sampler_controls',
      'native_sampler_tokens',
      'generated_token_logprobs',
      'extended_sampler_controls',
      'sampler_variants',
      'mirostat_v1_sampling',
      'dry_breaker_discrimination',
      'sampler_control_discrimination',
      'min_p_threshold_discrimination',
    ]) {
      (data['fixtures'] as Map)[key] = {'prompt': 'other'};
      expect(() => ValidationProfile.fromJson(data), throwsFormatException);
      (data['fixtures'] as Map).remove(key);
    }
  });

  test(
    'complete model-free proof passes and the importer rechecks it',
    () async {
      final events = await runSampler();
      for (final id in [
        ...caseIds,
        ...nativeControlCaseIds,
        generatedLogprobCaseId,
        ...extendedCaseControls.keys,
      ]) {
        expect(
          record(events, id)['status'],
          'PASS',
          reason: jsonEncode(record(events, id)),
        );
      }
      expect(record(events, 'G01.capability')['rejections'], isEmpty);
      expect(report(events).problems, isEmpty);
    },
  );

  test('each extended sampler control must be applied and reported', () async {
    for (final id in extendedCaseControls.keys) {
      final ignored = record(await runSampler(fault: 'ignore_$id'), id);
      expect(ignored['status'], 'FAIL', reason: id);
      final missing = record(await runSampler(fault: 'missing_$id'), id);
      expect(missing['status'], 'FAIL', reason: id);
      expect(missing['capability_reported'], isFalse, reason: id);
      expect(missing['reason'], 'required_sampler_token_capability_missing');
    }
    for (final fault in ['missing_token_records', 'missing_logprob_support']) {
      final events = await runSampler(fault: fault);
      for (final id in extendedCaseControls.keys) {
        expect(record(events, id)['status'], 'FAIL', reason: '$id $fault');
      }
    }
  });

  test('sampler importer rejects corrupt extended token trials', () async {
    final events = await runSampler();
    final faults = <String, void Function(Map)>{
      'repeat drift': (trial) => trial['repeat_tokens'] = [42],
      'missing records': (trial) => trial.remove('applied_tokens'),
      'no effect': (trial) => trial['applied_tokens'] = trial['repeat_tokens'] =
          trial['control_tokens'],
    };
    for (final id in extendedCaseControls.keys) {
      for (final fault in faults.entries) {
        final forged = copy(events);
        final row = record(forged, id);
        if (seededExtendedCaseIds.contains(id)) {
          for (final trial in (row['trials'] as List).cast<Map>()) {
            fault.value(trial);
          }
        } else {
          fault.value(row);
        }
        expect(
          report(forged).problems,
          contains(contains(id)),
          reason: fault.key,
        );
      }
    }

    for (final id in seededExtendedCaseIds) {
      final forged = copy(events);
      (record(forged, id)['trials'] as List).removeLast();
      expect(report(forged).problems, contains(contains(id)));
    }
  });

  test('catalog 18 importer rejects forged sampler evidence', () async {
    final events = await runSampler();
    final forgeries = <(String, String, void Function(Map<String, dynamic>))>[
      (
        'G11.top_n_sigma',
        'matching applied and repeat tokens differ from greedy',
        (row) {
          final trial = (row['trials'] as List).first as Map;
          trial['applied_tokens'] = trial['repeat_tokens'] = [42];
        },
      ),
      (
        'G11.top_n_sigma',
        'missing greedy record',
        (row) => row.remove('greedy_tokens'),
      ),
      (
        'G13.dynamic_temperature',
        'reordered seeds',
        (row) {
          final trials = row['trials'] as List;
          final first = trials.removeAt(0);
          trials.insert(1, first);
        },
      ),
      (
        'G10.typical_p',
        'missing greedy control',
        (row) => row.remove('control_tokens'),
      ),
      (
        'G14.mirostat',
        'empty control tokens',
        (row) {
          final trial = (row['trials'] as List).first as Map;
          trial['control_tokens'] = <int>[];
        },
      ),
    ];
    for (final (id, reason, forge) in forgeries) {
      final forged = copy(events);
      forge(record(forged, id));
      expect(
        report(forged).problems,
        contains('Invalid sampler-control case evidence: $id'),
        reason: reason,
      );
    }
  });

  test('each broken sampler contract fails its own case', () async {
    const expected = {
      'min_p_ignored': 'G02.min_p',
      'control_greedy': 'G02.min_p',
      'penalty_ignored': 'G03.repeat_penalty',
      'penalty_unstable': 'G03.repeat_penalty',
      'presence_repeats': 'G04.presence_penalty',
      'budget_ignored': 'G05.thinking_budget',
      'budget_late': 'G05.thinking_budget',
      'free_closes': 'G05.thinking_budget',
      'untagged_accepted': 'G05.thinking_budget',
    };
    for (final entry in expected.entries) {
      final events = await runSampler(fault: entry.key);
      final failed = [
        for (final id in caseIds)
          if (record(events, id)['status'] != 'PASS') id,
      ];
      expect(failed, contains(entry.value), reason: entry.key);
      expect(report(events).qualified, false, reason: entry.key);
    }
  });

  for (final (fault, id) in [
    ('budget_extra_space', 'G05.thinking_budget'),
    ('intermediate_min_p_greedy', 'G02.min_p'),
    ('repeat_as_presence', 'G03.repeat_penalty'),
    ('presence_as_frequency', 'G04.presence_penalty'),
  ]) {
    test('catalog 22 rejects $fault in $id', () async {
      final evidence = record(await runSampler(fault: fault), id);
      expect(evidence['case_version'], id == 'G02.min_p' ? 3 : 2);
      expect(evidence['status'], 'FAIL');
    });
  }

  test('catalog 23 rejects intermediate Min-P applied as 0.4', () async {
    final evidence = record(
      await runSampler(fault: 'intermediate_min_p_as_stricter'),
      'G02.min_p',
    );
    expect(evidence['case_version'], 3);
    expect(evidence['intermediate'], evidence['stricter']);
    expect(evidence['status'], 'FAIL');
  });

  test(
    'token baselines fail when a native sampler option has no effect',
    () async {
      const failures = {
        'ignore_frequency': ['G06.frequency_penalty', 'G07.penalty_last_n'],
        'ignore_window': ['G07.penalty_last_n'],
        'ignore_bias': ['G08.logit_bias'],
        'missing_logprob_support': nativeControlCaseIds,
      };
      for (final entry in failures.entries) {
        final events = await runSampler(fault: entry.key);
        expect(
          nativeControlCaseIds.where(
            (id) => record(events, id)['status'] == 'FAIL',
          ),
          entry.value,
          reason: entry.key,
        );
      }
    },
  );

  test('generated token log-probabilities require both full trials', () async {
    final events = await runSampler();
    final evidence = record(events, generatedLogprobCaseId);
    expect(evidence['status'], 'PASS');
    final trials = evidence['trials'] as List;
    expect(trials, hasLength(2));
    expect(trials, everyElement(hasLength(3)));
    expect(trials.first.first['id'], 3118);
    expect(trials.first.first['top_logprobs'], hasLength(3));
    expect(
      record(
        await runSampler(fault: 'missing_token_records'),
        generatedLogprobCaseId,
      )['status'],
      'FAIL',
    );
  });

  test('LiteRT must reject Min-P typed and recover', () async {
    final litert = focused('chat-litert-cpu');
    final events = await runSampler(selected: litert, flags: liteRtFlags);
    final capability = record(events, 'G01.capability');
    expect(capability['status'], 'PASS', reason: jsonEncode(capability));
    expect(capability['rejections'], {'min_p': 'LlamaUnsupportedException'});
    expect((capability['recovery'] as Map)['content'], isNotEmpty);
    expect(report(events).problems, isEmpty);
    for (final (key, value) in [('stream_completed', false), ('content', '')]) {
      final forged = copy(events);
      record(forged, 'G01.capability')['recovery'][key] = value;
      expect(
        report(forged).problems,
        contains('Invalid sampler-control case evidence: G01.capability'),
        reason: key,
      );
    }
    for (final fault in [
      'accepts_unsupported',
      'unsupported_wrong_type',
      'reports_min_p',
    ]) {
      final broken = await runSampler(
        selected: litert,
        flags: liteRtFlags,
        fault: fault,
      );
      expect(record(broken, 'G01.capability')['status'], 'FAIL', reason: fault);
    }
  });

  test(
    'missing adapter, unqualified host and false support stay honest',
    () async {
      expect(
        record(await runSampler(adapter: false), 'G02.min_p')['reason'],
        'sampler_adapter_unavailable',
      );
      final metal = await runSampler(
        diagnostics: {...cpuDiagnostics, 'backend_name': 'Metal'},
      );
      expect(record(metal, 'G02.min_p')['status'], 'NOT_RUN');
      expect(
        record(metal, 'G02.min_p')['reason'],
        'sampler_profile_or_host_unqualified',
      );
      final unsupported = await runSampler(
        flags: {
          'penalty': true,
          'presence_penalty': true,
          'min_p': false,
          'thinking_budget': true,
        },
      );
      expect(record(unsupported, 'G01.capability')['status'], 'FAIL');
      expect(
        record(unsupported, 'G02.min_p')['reason'],
        'required_sampler_capability_missing',
      );
    },
  );

  test('importer rejects forged sampler evidence', () async {
    final events = await runSampler();
    final mutations = <String, (String, void Function(Map<String, dynamic>))>{
      'forged capability': (
        'G01.capability',
        (e) => e['reported']['min_p'] = false,
      ),
      'invented recovery': ('G01.capability', (e) => e['recovery'] = {}),
      'other model': ('G02.min_p', (e) => e['model_sha256'] = 'f' * 64),
      'other config': ('G02.min_p', (e) => e['config_hash'] = 'f' * 64),
      'filtered drift': ('G02.min_p', (e) => e['filtered'][1] = ' other'),
      'missing seed': ('G02.min_p', (e) => (e['seeds'] as List).removeLast()),
      'intermediate always greedy': (
        'G02.min_p',
        (e) => e['intermediate'] = e['intermediate_repeat'] = List.filled(
          (e['seeds'] as List).length,
          e['greedy'],
        ),
      ),
      'intermediate always unfiltered': (
        'G02.min_p',
        (e) => e['intermediate'] = e['intermediate_repeat'] = e['control'],
      ),
      'intermediate always stricter': (
        'G02.min_p',
        (e) => e['intermediate'] = e['intermediate_repeat'] = e['stricter'],
      ),
      'missing stricter control': ('G02.min_p', (e) => e.remove('stricter')),
      'intermediate drifts between trials': (
        'G02.min_p',
        (e) => e['intermediate_repeat'][0] = ' other',
      ),
      'unchanged penalty': (
        'G03.repeat_penalty',
        (e) => e['applied_tokens'] = e['repeat_tokens'] = e['control_tokens'],
      ),
      'unstable presence': (
        'G04.presence_penalty',
        (e) => e['repeat_tokens'] = e['control_tokens'],
      ),
      'missing budget trial': (
        'G05.thinking_budget',
        (e) => (e['trials'] as List).removeLast(),
      ),
      'forced text missing': (
        'G05.thinking_budget',
        (e) => e['trials'][1]['output'] = free,
      ),
      'extra whitespace before forced text': (
        'G05.thinking_budget',
        (e) => e['trials'][0]['output'] = ' ${e['trials'][0]['output']}',
      ),
      'prefix does not match free generation': (
        'G05.thinking_budget',
        (e) => e['free'] = ' independent continuation',
      ),
      'shortened budget prefix': (
        'G05.thinking_budget',
        (e) {
          final trial = e['trials'][1] as Map;
          final output = trial['output'] as String;
          const shortened = ', and she';
          trial['output'] = e['recovery'] =
              '$shortened${output.substring((trial['prefix'] as String).length)}';
          trial['prefix'] = shortened;
        },
      ),
      'recovery drift': ('G05.thinking_budget', (e) => e['recovery'] = free),
      'untagged accepted': (
        'G05.thinking_budget',
        (e) => e['untagged_rejection'] = 'accepted',
      ),
      'web host': ('G03.repeat_penalty', (e) => e['web'] = true),
      'wrong frequency control': (
        'G06.frequency_penalty',
        (e) => e['control_tokens'] = e['applied_tokens'],
      ),
      'unchanged history window': (
        'G07.penalty_last_n',
        (e) => e['applied_tokens'] = e['repeat_tokens'] = e['control_tokens'],
      ),
      'unstable bias': (
        'G08.logit_bias',
        (e) => e['repeat_tokens'] = e['control_tokens'],
      ),
      'missing logprob position': (
        generatedLogprobCaseId,
        (e) => (e['trials'][0] as List).removeLast(),
      ),
      'reordered alternatives': (
        generatedLogprobCaseId,
        (e) {
          final top = e['trials'][0][0]['top_logprobs'] as List;
          final second = top[1];
          top[1] = top[2];
          top[2] = second;
        },
      ),
      'alternative logprob drift': (
        generatedLogprobCaseId,
        (e) => e['trials'][0][0]['top_logprobs'][1]['logprob'] = -2.4,
      ),
      'sampled bytes mismatch': (
        generatedLogprobCaseId,
        (e) => e['trials'][1][2]['bytes'] = [45],
      ),
      'sampled logprob drift': (
        generatedLogprobCaseId,
        (e) {
          final sampled = e['trials'][1][0];
          sampled['top_logprobs'][0]['logprob'] = sampled['logprob'] = -0.3;
        },
      ),
    };
    for (final entry in mutations.entries) {
      final forged = copy(events);
      entry.value.$2(record(forged, entry.value.$1));
      expect(
        report(forged).problems,
        contains(contains(entry.value.$1)),
        reason: entry.key,
      );
    }
  });

  test('importer binds sampler diagnostics to the passing load', () async {
    final forged = copy(await runSampler());
    record(forged, 'C01.load')['diagnostics']['reported_gpu_layers'] = 1;
    final problems = report(forged).problems;
    for (final id in caseIds) {
      expect(problems, contains('Invalid sampler-control case evidence: $id'));
    }
  });

  test('importer rejects interchanged repeat and presence baselines', () async {
    final forged = copy(await runSampler());
    final repeat = record(forged, 'G03.repeat_penalty');
    final presence = record(forged, 'G04.presence_penalty');
    final repeatTokens = repeat['applied_tokens'];
    repeat['applied_tokens'] = repeat['repeat_tokens'] =
        presence['applied_tokens'];
    presence['applied_tokens'] = presence['repeat_tokens'] = repeatTokens;
    final problems = report(forged).problems;
    for (final id in ['G03.repeat_penalty', 'G04.presence_penalty']) {
      expect(problems, contains('Invalid sampler-control case evidence: $id'));
    }
  });

  test(
    'a fabricated historical greedy baseline is caught across cases',
    () async {
      final forged = historicalSampler(await runSampler(), 21);
      final g04 = record(forged, 'G04.presence_penalty');
      g04['baseline'] = '${g04['baseline']} Lily saw a ball.';
      expect(
        validSamplerCaseEvidence(
          'G04.presence_penalty',
          g04,
          profile(),
          web: false,
          diagnostics: cpuDiagnostics,
          catalogVersion: 21,
        ),
        true,
      );
      expect(
        report(forged).problems,
        contains('Sampler-control cases disagree on the greedy baseline'),
      );
    },
  );

  test(
    'the public adapter reports and forwards every sampler control',
    () async {
      final directory = await Directory.systemTemp.createTemp('sampler-pack-');
      final model = File('${directory.path}/model.gguf')..writeAsBytesSync([1]);
      final backend = _SamplerBackend();
      final adapter = PublicValidationEngine(
        engineFactory: () => LlamaEngine(backend),
      );
      try {
        await adapter.load(model.path, profile());
        final capabilities = await adapter.samplerCapabilities();
        expect(capabilities.supportsPenalty, true);
        expect(capabilities.supportsPresencePenalty, true);
        expect(capabilities.supportsMinP, true);
        expect(capabilities.supportsThinkingBudget, true);
        const budget = ThinkingBudget(
          maxTokens: 4,
          startTag: '<think>',
          endTag: '</think>',
          forcedMessage: 'Time is up.',
        );
        final text = await adapter.generateSampled(
          'prompt',
          const GenerationParams(
            maxTokens: 7,
            temp: 1.5,
            seed: 3,
            topK: 0,
            topP: 1,
            minP: 1,
            penalty: 1.5,
            presencePenalty: 2,
            thinkingBudget: budget,
          ),
        );
        expect(text, ' sampled');
        final sent = backend.params!;
        expect(
          [sent.maxTokens, sent.temp, sent.seed, sent.topK, sent.topP],
          [7, 1.5, 3, 0, 1],
        );
        expect([sent.minP, sent.penalty, sent.presencePenalty], [1, 1.5, 2]);
        expect(sent.thinkingBudget?.maxTokens, 4);
        expect(sent.thinkingBudget?.endTag, '</think>');

        final sampled = await adapter.generateSampledTokens(
          'prompt',
          const GenerationParams(topLogprobs: 1),
        );
        expect(backend.params?.topLogprobs, 1);
        expect(sampled!.single.sampled.token, 9);
        expect(sampled.single.top.single.logprob, -0.2);
        expect(
          await adapter.generateSampledTokens(
            'prompt',
            const GenerationParams(),
          ),
          isNull,
        );

        backend.minP = false;
        expect((await adapter.samplerCapabilities()).supportsMinP, false);
      } finally {
        await adapter.dispose();
        await directory.delete(recursive: true);
      }
    },
  );

  group('oracle gates', () {
    test('only the sealed native CPU profile expects every control', () {
      expect(
        expectedSamplerCapabilities(
          profile(),
          web: false,
          diagnostics: cpuDiagnostics,
        )!.values,
        everyElement(isTrue),
      );
      expect(
        expectedSamplerCapabilities(
          profile(),
          web: true,
          diagnostics: cpuDiagnostics,
        ),
        isNull,
      );
      for (final diagnostics in [
        {...cpuDiagnostics, 'backend_name': 'Metal'},
        {...cpuDiagnostics, 'context_size': 512},
        {...cpuDiagnostics, 'reported_gpu_layers': 1},
      ]) {
        expect(
          expectedSamplerCapabilities(
            profile(),
            web: false,
            diagnostics: diagnostics,
          ),
          isNull,
        );
      }
      for (final change in <void Function(Map<String, dynamic>)>[
        (data) => data['threads'] = 4,
        (data) => data['context_size'] = 512,
        (data) => data['focus_features'] = ['tokenization'],
        (data) => data['model']['bytes'] = 1,
      ]) {
        final data = profile().toJson();
        change(data);
        expect(
          expectedSamplerCapabilities(
            ValidationProfile.fromJson(data),
            web: false,
            diagnostics: cpuDiagnostics,
          ),
          isNull,
        );
      }
    });

    test('LiteRT asserts only Min-P, and only under its own backend', () {
      final litert = focused('chat-litert-cpu');
      expect(
        expectedSamplerCapabilities(
          litert,
          web: false,
          diagnostics: {'backend_name': 'LiteRT-LM CPU'},
        ),
        {
          'penalty': null,
          'presence_penalty': null,
          'min_p': false,
          'thinking_budget': null,
        },
      );
      expect(
        expectedSamplerCapabilities(
          litert,
          web: false,
          diagnostics: {'backend_name': 'CPU'},
        ),
        isNull,
      );
      expect(
        expectedSamplerCapabilities(
          litert,
          web: true,
          diagnostics: {'backend_name': 'LiteRT-LM CPU'},
        ),
        isNull,
      );
    });

    test('repeated word n-grams count each occurrence after the first', () {
      expect(repeatedWordNgrams(greedy, 3), 2);
      expect(repeatedWordNgrams(' a b c d', 3), 0);
      expect(repeatedWordNgrams('a b', 3), 0);
    });
  });
}
