import 'dart:convert';

import 'case_catalog.dart';
import 'manifest.dart';

const _samplerModel =
    '61b50d457809a5194818fd22e6724b456cd7bb9a6264c52c8110684c53f3704a';

/// The reported flags in the order G01 records them.
const samplerCapabilityFlags = [
  'penalty',
  'presence_penalty',
  'min_p',
  'thinking_budget',
];

/// Independent backend oracle; provider capability is never an input. The
/// sealed native CPU profile applies every control. LiteRT-LM rejects Min-P on
/// every bundle, while its penalty and budget support depend on the runtime
/// and bundle, so those flags are recorded but not asserted (null).
Map<String, bool?>? expectedSamplerCapabilities(
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) {
  if (profile.runtime == 'litert') {
    final name = diagnostics['backend_name'];
    return !web && name is String && name.startsWith('LiteRT-LM ')
        ? const {
            'penalty': null,
            'presence_penalty': null,
            'min_p': false,
            'thinking_budget': null,
          }
        : null;
  }
  if (web ||
      profile.runtime != 'gguf' ||
      profile.backend != 'cpu' ||
      profile.model['sha256'] != _samplerModel ||
      profile.model['bytes'] != 98357920 ||
      profile.contextSize != 256 ||
      profile.threads != 2 ||
      !profile.focusFeatures.contains('sampler_controls') ||
      diagnostics['backend_name'] != 'CPU' ||
      diagnostics['context_size'] != 256 ||
      diagnostics['reported_gpu_layers'] != 0) {
    return null;
  }
  return const {
    'penalty': true,
    'presence_penalty': true,
    'min_p': true,
    'thinking_budget': true,
  };
}

/// Occurrences of whitespace-separated word [n]-grams beyond each one's first.
int repeatedWordNgrams(String text, int n) {
  final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  final seen = <String>{};
  var repeats = 0;
  for (var i = 0; i + n <= words.length; i++) {
    if (!seen.add(words.sublist(i, i + n).join(' '))) repeats++;
  }
  return repeats;
}

bool _text(Object? value) => value is String && value.isNotEmpty;

/// Reconstructs the sampler-control proof from raw observations. This detects
/// inconsistent journals; it is not attestation of a producer or native binary.
bool validSamplerCaseEvidence(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
  int catalogVersion = validationCatalogVersion,
}) {
  if (record['web'] != web ||
      canonicalJson(record['diagnostics']) != canonicalJson(diagnostics)) {
    return false;
  }
  try {
    return _valid(id, record, profile, catalogVersion);
  } on Object {
    return false;
  }
}

bool _valid(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile,
  int catalogVersion,
) {
  final expected = expectedSamplerCapabilities(
    profile,
    web: record['web'] as bool,
    diagnostics: record['diagnostics'] as Map,
  );
  final reported = record['reported'];
  if (expected == null ||
      reported is! Map ||
      reported.length != samplerCapabilityFlags.length ||
      samplerCapabilityFlags.any(
        (flag) =>
            reported[flag] is! bool ||
            (expected[flag] != null && reported[flag] != expected[flag]),
      )) {
    return false;
  }
  if (id == 'G01.capability') {
    final unsupported = [
      for (final flag in samplerCapabilityFlags)
        if (expected[flag] == false) flag,
    ];
    final rejections = record['rejections'];
    if (rejections is! Map ||
        canonicalJson(rejections) !=
            canonicalJson({
              for (final flag in unsupported) flag: 'LlamaUnsupportedException',
            })) {
      return false;
    }
    if (unsupported.isEmpty) return !record.containsKey('recovery');
    final recovery = record['recovery'];
    return recovery is Map &&
        recovery['stream_completed'] == true &&
        _text(recovery['content']);
  }
  if (expected.values.any((flag) => flag != true) ||
      record['model_sha256'] != profile.model['sha256'] ||
      record['config_hash'] != jsonHash(profile.effectiveConfig)) {
    return false;
  }
  if ((catalogVersion >= 22 && isPenaltySamplerTokenCase(id)) ||
      isNativeSamplerTokenCase(id) ||
      isExtendedSamplerCase(id)) {
    return _validSamplerTokenEvidence(id, record, profile, catalogVersion);
  }
  if (!const [
    'G02.min_p',
    'G03.repeat_penalty',
    'G04.presence_penalty',
    'G05.thinking_budget',
  ].contains(id)) {
    return false;
  }
  final fixture = profile.fixtures['sampler_controls'] as Map;
  final discrimination = catalogVersion >= 22
      ? profile.fixtures['sampler_control_discrimination'] as Map
      : null;
  switch (id) {
    case 'G02.min_p':
      final greedy = record['greedy'];
      final filtered = record['filtered'];
      final control = record['control'];
      final seeds = fixture['seeds'] as List;
      if (!_text(greedy) ||
          canonicalJson(record['seeds']) != canonicalJson(seeds) ||
          filtered is! List ||
          control is! List ||
          filtered.length != seeds.length ||
          control.length != seeds.length ||
          !filtered.every((output) => output == greedy) ||
          !control.every(_text) ||
          !control.any((output) => output != greedy)) {
        return false;
      }
      if (discrimination == null) return true;
      final intermediate = record['intermediate'];
      if (intermediate is! List ||
          intermediate.length != seeds.length ||
          !intermediate.every(_text) ||
          canonicalJson(record['intermediate_repeat']) !=
              canonicalJson(intermediate) ||
          !intermediate.indexed.any(
            (sample) => sample.$2 != greedy && sample.$2 != control[sample.$1],
          )) {
        return false;
      }
      if (catalogVersion < 23) return true;
      final stricter = record['stricter'];
      return stricter is List &&
          stricter.length == seeds.length &&
          stricter.every(_text) &&
          intermediate.indexed.any(
            (sample) => sample.$2 != stricter[sample.$1],
          );
    case 'G03.repeat_penalty' || 'G04.presence_penalty':
      final baseline = record['baseline'];
      final penalized = record['penalized'];
      final n = fixture['repeat_ngram_words'] as int;
      return _text(baseline) &&
          _text(penalized) &&
          record['repeat'] == penalized &&
          penalized != baseline &&
          repeatedWordNgrams(penalized as String, n) <
              repeatedWordNgrams(baseline as String, n);
    default:
      final endTag = fixture['end_tag'] as String;
      final separator = discrimination?['forced_separator'] ?? '';
      final forced = '$separator${fixture['forced_message']}$endTag';
      final free = record['free'];
      final trials = record['trials'];
      final budgets = fixture['budgets'] as List;
      final expectedPrefixes = discrimination?['budget_prefixes'] as List?;
      if (!_text(free) ||
          (free as String).contains(endTag) ||
          trials is! List ||
          trials.length != budgets.length) {
        return false;
      }
      for (var i = 0; i < budgets.length; i++) {
        final trial = trials[i];
        if (trial is! Map || trial['budget'] != budgets[i]) return false;
        final prefix = trial['prefix'];
        final output = trial['output'];
        if (prefix is! String ||
            (budgets[i] == 0) != prefix.isEmpty ||
            (expectedPrefixes != null && prefix != expectedPrefixes[i]) ||
            !free.startsWith(prefix) ||
            output is! String ||
            !output.startsWith(prefix)) {
          return false;
        }
        final suffix = output.substring(prefix.length);
        if (!(discrimination == null ? suffix.trimLeft() : suffix).startsWith(
          forced,
        )) {
          return false;
        }
      }
      final rejection = record['untagged_rejection'];
      return (rejection == 'ArgumentError' ||
              rejection == 'LlamaInferenceException') &&
          record['recovery'] == (trials.last as Map)['output'];
  }
}

bool _validSamplerTokenEvidence(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile,
  int catalogVersion,
) {
  if ((!isPenaltySamplerTokenCase(id) && profile.id != 'sampler-gguf-cpu') ||
      record['capability_reported'] != true) {
    return false;
  }
  if (id == 'G09.token_logprobs') {
    return _validGeneratedLogprobs(record['trials'], profile);
  }
  final fixture = profile.fixtures['native_sampler_tokens'] as Map;
  if (isExtendedSamplerCase(id)) {
    return _validExtendedSamplerEvidence(
      id,
      record,
      profile,
      fixture,
      catalogVersion,
    );
  }
  final (control, applied) = switch (id) {
    'G03.repeat_penalty' => ('greedy', 'repeat_tokens'),
    'G04.presence_penalty' => ('greedy', 'presence_tokens'),
    'G06.frequency_penalty' => ('greedy', 'frequency'),
    'G07.penalty_last_n' => ('frequency', 'short_history'),
    'G08.logit_bias' => ('greedy', 'biased'),
    _ => throw StateError('Unknown native sampler case: $id'),
  };
  final appliedFixture = isPenaltySamplerTokenCase(id)
      ? profile.fixtures['sampler_control_discrimination'] as Map
      : fixture;
  final expected = canonicalJson(appliedFixture[applied]);
  return canonicalJson(record['control_tokens']) ==
          canonicalJson(fixture[control]) &&
      canonicalJson(record['applied_tokens']) == expected &&
      canonicalJson(record['repeat_tokens']) == expected;
}

bool _validExtendedSamplerEvidence(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile,
  Map nativeFixture,
  int catalogVersion,
) {
  final caseFixtures = profile.caseFixtures(id, catalogVersion: catalogVersion);
  final fixture = caseFixtures['extended_sampler_controls'] as Map;
  final greedy = canonicalJson(nativeFixture['greedy']);
  final customBreakers = id == 'G17.dry_sequence_breakers';
  final dryBreakers = caseFixtures['dry_breaker_discrimination'] as Map?;
  final exactTokens = customBreakers
      ? (dryBreakers?['custom_tokens'] ?? nativeFixture['greedy'])
      : fixture[id];
  if (exactTokens case final List tokens) {
    final control = customBreakers
        ? canonicalJson(dryBreakers?['default_tokens'] ?? fixture['G15.dry'])
        : greedy;
    final applied = canonicalJson(tokens);
    final dryOff = canonicalJson(dryBreakers?['off_tokens']);
    return canonicalJson(record['control_tokens']) == control &&
        canonicalJson(record['applied_tokens']) == applied &&
        canonicalJson(record['repeat_tokens']) == applied &&
        applied != control &&
        (dryBreakers == null ||
            (canonicalJson(record['dry_off_tokens']) == dryOff &&
                applied != dryOff));
  }

  final sigma = id == 'G11.top_n_sigma';
  final mirostatV1 = id == 'G16.mirostat_v1';
  final mirostatSettings = caseFixtures['mirostat_v1_sampling'] as Map?;
  final minimumNonGreedy =
      mirostatSettings?['minimum_non_greedy_seeds'] as int? ?? 0;
  if ((sigma || mirostatSettings != null) &&
      canonicalJson(record['greedy_tokens']) != greedy) {
    return false;
  }
  final trials = record['trials'];
  final seeds = fixture['seeds'] as List;
  if (trials is! List || trials.length != seeds.length) return false;

  final maxTokens = nativeFixture['max_tokens'] as int;
  bool validTokens(Object? tokens) =>
      tokens is List &&
      tokens.isNotEmpty &&
      tokens.length <= maxTokens &&
      tokens.every((token) => token is int && token >= 0);

  var changed = false;
  var differsFromMirostatV2 = false;
  var nonGreedySeeds = 0;
  for (var i = 0; i < seeds.length; i++) {
    final trial = trials[i];
    if (trial is! Map || trial['seed'] is! int || trial['seed'] != seeds[i]) {
      return false;
    }
    final control = trial['control_tokens'];
    final applied = trial['applied_tokens'];
    final repeat = trial['repeat_tokens'];
    if (!validTokens(control) ||
        !validTokens(applied) ||
        !validTokens(repeat)) {
      return false;
    }
    final appliedJson = canonicalJson(applied);
    if (canonicalJson(repeat) != appliedJson ||
        (sigma && appliedJson != greedy)) {
      return false;
    }
    if (canonicalJson(control) != appliedJson) changed = true;
    if (mirostatV1) {
      if (appliedJson != greedy) nonGreedySeeds++;
      final mirostatV2 = trial['mirostat_v2_tokens'];
      if (!validTokens(mirostatV2)) return false;
      if (canonicalJson(mirostatV2) != appliedJson) {
        differsFromMirostatV2 = true;
      }
    }
  }
  return changed &&
      (!mirostatV1 ||
          (differsFromMirostatV2 && nonGreedySeeds >= minimumNonGreedy));
}

bool _validGeneratedLogprobs(Object? trials, ValidationProfile profile) {
  if (trials is! List || trials.length != 2) return false;
  final fixture = profile.fixtures['generated_token_logprobs'] as Map;
  final positions = (fixture['positions'] as List).cast<List>();
  final tolerance = fixture['tolerance'] as double;

  bool matches(Object? observed, List expected) {
    if (observed is! Map) return false;
    final logprob = observed['logprob'];
    return observed['id'] is int &&
        observed['id'] == expected[0] &&
        observed['token'] == expected[1] &&
        canonicalJson(observed['bytes']) ==
            canonicalJson(utf8.encode(expected[1] as String)) &&
        logprob is num &&
        logprob.isFinite &&
        logprob <= 0 &&
        (logprob - (expected[2] as double)).abs() <= tolerance;
  }

  for (final trial in trials) {
    if (trial is! List || trial.length != positions.length) return false;
    for (var i = 0; i < positions.length; i++) {
      final ranked = positions[i].cast<List>();
      final sampled = trial[i];
      if (sampled is! Map || !matches(sampled, ranked.first)) return false;
      final top = sampled['top_logprobs'];
      if (top is! List || top.length != ranked.length) return false;
      for (var j = 0; j < ranked.length; j++) {
        if (!matches(top[j], ranked[j])) return false;
      }
      if (sampled['logprob'] != (top.first as Map)['logprob']) return false;
    }
  }
  return true;
}

/// Whether passing cases agree on the shared greedy text and token baselines.
/// The runs have different token limits, so compare text and token evidence
/// within their respective groups.
bool samplerBaselinesAgree(Iterable<Map<String, dynamic>> passedRecords) {
  final baselines = {
    for (final record in passedRecords)
      switch (record['case_id']) {
        'G02.min_p' => record['greedy'],
        'G03.repeat_penalty' || 'G04.presence_penalty' => record['baseline'],
        _ => null,
      },
  }..remove(null);
  final tokenBaselines = <String>{};
  for (final record in passedRecords) {
    final tokens = switch (record['case_id']) {
      'G03.repeat_penalty' || 'G04.presence_penalty'
          when record['case_version'] == 2 =>
        record['control_tokens'],
      'G06.frequency_penalty' ||
      'G08.logit_bias' ||
      'G10.typical_p' ||
      'G12.xtc' ||
      'G15.dry' => record['control_tokens'],
      'G11.top_n_sigma' => record['greedy_tokens'],
      _ => null,
    };
    if (tokens is List && tokens.every((token) => token is int)) {
      tokenBaselines.add(tokens.join(','));
    }
  }
  return baselines.length <= 1 && tokenBaselines.length <= 1;
}
