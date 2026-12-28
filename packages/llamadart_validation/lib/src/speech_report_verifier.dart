import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'manifest.dart';
import 'process_memory_sources.dart';
import 'speech_capability_evidence.dart';
import 'speech_catalog.dart';
import 'speech_edge_fixtures.dart';
import 'speech_report_schema.dart';
import 'speech_runner.dart';

typedef _Fields = Map<String, Object?>;

/// Regrades a locked speech report using local evidence only. Empty means the
/// journal satisfies the functional checks and any supplied bundle identity.
/// STT requires the original [fixtureBytes] to regenerate the edge fixtures.
List<String> verifySpeechReport(
  Map<String, Object?> report, {
  required Map<String, Object?> lock,
  Map<String, Object?>? expectedBundle,
  String? expectedProfileId,
  String? expectedBackend,
  String? expectedStagedSource,
  Uint8List? fixtureBytes,
}) {
  final problems = <String>[];
  if (!_jsonValue(report) || !_jsonValue(lock) || !_jsonValue(expectedBundle)) {
    return ['Speech report inputs must contain finite JSON values'];
  }
  try {
    _SpeechReportVerifier(report, lock, problems).verify(
      bundle: expectedBundle,
      profile: expectedProfileId,
      backend: expectedBackend,
      stagedSource: expectedStagedSource,
      fixtureBytes: fixtureBytes,
    );
  } on FormatException {
    problems.add('Speech report has malformed evidence');
  } on TypeError {
    problems.add('Speech report has malformed field types');
  } on ArgumentError {
    problems.add('Speech report has invalid evidence values');
  } on StateError {
    problems.add('Speech report has inconsistent evidence');
  }
  return problems;
}

bool _jsonValue(Object? value, [int depth = 0]) {
  if (depth > 24) return false;
  return switch (value) {
    null || bool() || String() => true,
    num() => value.isFinite,
    List() => value.every((item) => _jsonValue(item, depth + 1)),
    Map() => value.entries.every(
      (item) => item.key is String && _jsonValue(item.value, depth + 1),
    ),
    _ => false,
  };
}

const _speechOs = {'android', 'ios', 'linux', 'macos', 'windows'};

const _memoryIds = {
  'peak_memory_bound',
  'leak_slope_bound',
  'interrupt_memory_bound',
};
const _unmeasured = 'Memory footprint was not measurable';

_Fields _fields(Object? value) =>
    value is Map<String, Object?> ? value : const {};

bool _same(Object? left, Object? right) =>
    left == right || canonicalJson(left) == canonicalJson(right);

bool _nonnegative(Object? value) =>
    value is num && value.isFinite && value >= 0;

bool _nonempty(Object? value) => value is String && value.trim().isNotEmpty;

bool _hex(Object? value, int digits) =>
    value is String && RegExp('^[0-9a-f]{$digits}\$').hasMatch(value);

bool _size(Object? value) => value is int && value > 0;

bool _memorySourceMatches(Object? os, Object? source) =>
    source is String &&
    switch (os) {
      'macos' || 'ios' => source.startsWith('$darwinFootprintPrefix, '),
      'linux' || 'android' => source.startsWith('$linuxFootprintPrefix '),
      'windows' => source.startsWith(windowsFootprintPrefix),
      _ => false,
    };

class _SpeechReportVerifier {
  _SpeechReportVerifier(this.report, this.lock, this.problems);

  final _Fields report;
  final _Fields lock;
  final List<String> problems;

  void require(bool condition, String problem) {
    if (!condition) problems.add(problem);
  }

  bool matches(_Fields actual, _Fields expected) => expected.entries.every(
    (entry) =>
        actual.containsKey(entry.key) && _same(actual[entry.key], entry.value),
  );

  void keys(
    _Fields fields,
    String names,
    String scope, {
    String objects = '',
    String arrays = '',
  }) {
    final allowed = names.split(' ').toSet();
    final objectFields = objects.split(' ').toSet();
    final arrayFields = arrays.split(' ').toSet();
    require(
      fields.entries.every(
        (entry) =>
            allowed.contains(entry.key) &&
            (entry.value is! Map || objectFields.contains(entry.key)) &&
            (entry.value is! List || arrayFields.contains(entry.key)),
      ),
      'Unexpected speech evidence fields at $scope',
    );
  }

  void verify({
    _Fields? bundle,
    String? profile,
    String? backend,
    String? stagedSource,
    Uint8List? fixtureBytes,
  }) {
    final pack = lock['pack'];
    if (pack is! String ||
        !speechLockedArtifacts.containsKey(pack) ||
        lock['schema_version'] != 1) {
      problems.add('Unknown or malformed speech pack lock');
      return;
    }
    final dedicated = pack == 'litert-asr';
    final tts = pack == 'tts';
    final backendField = dedicated ? 'backend' : 'requested_backend';
    final requested = report[backendField];
    final os = report['os'];
    final selectedProfile = profile ?? bundle?['profile'];
    keys(
      report,
      'schema_version kind functional_pass expected_checks edge_fixture_ids bounds'
          ' qualified qualification_reason checks pack os model_lock model_lock_hash'
          ' preparation environment ${dedicated ? 'backend sample_rate_hz pcm_push_samples fixture_verification edge_fixtures' : 'requested_backend accelerator_execution_verified runtime_observations dart'
                    ' config edge_fixtures ${tts ? '' : 'fixture_verification'}'}',
      'report',
      objects:
          'bounds model_lock preparation environment runtime_observations config fixture_verification',
      arrays: 'edge_fixture_ids checks edge_fixtures',
    );
    require(
      report['schema_version'] is int &&
          report['expected_checks'] is int &&
          matches(report, {
            'schema_version': 1,
            'kind': 'speech_validation',
            'qualified': false,
            'pack': pack,
            'functional_pass': true,
            'qualification_reason': speechQualificationReason,
            if (dedicated) ...{
              'sample_rate_hz': 16000,
              'pcm_push_samples': 1600,
            } else
              'accelerator_execution_verified': false,
          }),
      'Speech report envelope or functional outcome differs',
    );
    require(
      speechCapabilityBackends[pack]!.contains(requested) &&
          (backend == null || requested == backend) &&
          (selectedProfile == null ||
              selectedProfile == 'speech-$pack-$requested') &&
          _speechOs.contains(os),
      'Speech report backend or OS differs',
    );
    if (os == 'android' && tts && requested == 'vulkan') {
      problems.add('Android Vulkan TTS is unavailable (#322)');
    }
    if (!dedicated) {
      final observed = _fields(report['runtime_observations']);
      final layers = observed['resolved_gpu_layers'];
      keys(
        observed,
        'backend_name resolved_gpu_layers',
        'runtime_observations',
      );
      require(
        layers is int && (requested == 'cpu' ? layers == 0 : layers > 0),
        'Speech resolved GPU layers differ from the requested backend',
      );
      final config = _fields(report['config']);
      final threads = config['threads'];
      keys(config, '${speechGgufConfig.keys.join(' ')} threads', 'config');
      require(
        matches(config, speechGgufConfig) &&
            speechGgufConfig.entries.every(
              (entry) => entry.value is! int || config[entry.key] is int,
            ) &&
            (!config.containsKey('threads') || _size(threads)) &&
            _nonempty(report['dart']),
        'Speech GGUF configuration or Dart version differs',
      );
    }
    verifyEnvironment(bundle, profile, os);

    verifyPreparation(pack, stagedSource, os);
    final edges = verifyFixtures(pack, fixtureBytes);
    if (edges == null) return;
    verifyChecks(pack, requested, os, edges);
  }

  void verifyPreparation(String pack, String? stagedSource, Object? os) {
    require(
      _same(report['model_lock'], lock) &&
          report['model_lock_hash'] == jsonHash(lock),
      'Speech report lock or lock hash differs',
    );
    final preparation = _fields(report['preparation']);
    require(
      preparation.length == speechLockedArtifacts[pack]!.length,
      'Speech preparation inventory differs',
    );
    require(
      stagedSource == null ||
          (const ['android_staged', 'ios_staged'].contains(stagedSource) &&
              stagedSource == '${os}_staged'),
      'Expected staged source differs from the speech target',
    );
    for (final role in speechLockedArtifacts[pack]!) {
      final artifact = _fields(lock[role]);
      final prepared = _fields(preparation[role]);
      keys(
        prepared,
        'verified sha256 bytes source filename cache_hit download_timeout_ms download_ms checksum_ms total_ms',
        'preparation.$role',
      );
      for (final timing in [
        'download_timeout_ms',
        'download_ms',
        'checksum_ms',
        'total_ms',
      ]) {
        if (prepared.containsKey(timing)) {
          require(
            prepared[timing] is int && _nonnegative(prepared[timing]),
            'Speech preparation timing differs at $role.$timing',
          );
        }
      }
      if (prepared.containsKey('cache_hit')) {
        require(
          prepared['cache_hit'] is bool,
          'Speech preparation cache evidence differs',
        );
      }
      require(
        _hex(artifact['sha256'], 64) &&
            _nonempty(artifact['filename']) &&
            _size(artifact['bytes']) &&
            matches(prepared, {
              'verified': true,
              'sha256': artifact['sha256'],
              'bytes': artifact['bytes'],
              if (stagedSource != null) ...{
                'source': stagedSource,
                'download_ms': 0,
              },
              if (stagedSource == 'ios_staged')
                'filename': artifact['filename'],
            }),
        'Prepared $role differs from the speech lock or staging requirement',
      );
    }
    // The capability verifier predates canonical report comparisons.
    problems.addAll(
      verifySpeechCapabilityJournal({
        ...report,
        'model_lock': lock,
      }, lock: lock),
    );
  }

  List<SpeechEdgeFixture>? verifyFixtures(
    String pack,
    Uint8List? fixtureBytes,
  ) {
    final stt = pack == 'stt';
    final fixture = _fields(lock['fixture']);
    final reference = fixture['reference'];
    if (pack != 'tts') {
      keys(
        _fields(report['fixture_verification']),
        'filename bytes sha256 verified',
        'fixture_verification',
      );
      require(
        _nonempty(reference) &&
            _nonempty(fixture['filename']) &&
            _hex(fixture['sha256'], 64) &&
            _size(fixture['bytes']) &&
            matches(_fields(report['fixture_verification']), {
              'filename': fixture['filename'],
              'sha256': fixture['sha256'],
              'bytes': fixture['bytes'],
              'verified': true,
            }),
        'Speech fixture verification differs from the lock',
      );
    }
    final fixtureMatches =
        fixtureBytes != null &&
        fixtureBytes.length == fixture['bytes'] &&
        fixtureBytes.length <= speechFixtureByteCap &&
        sha256.convert(fixtureBytes).toString() == fixture['sha256'];
    if (stt || (pack != 'tts' && fixtureBytes != null)) {
      require(
        fixtureMatches,
        'Host speech fixture is missing or differs from the lock',
      );
    }
    if (stt && !fixtureMatches) return null;
    final edges = stt
        ? buildSpeechEdgeFixtures(fixtureBytes!)
        : <SpeechEdgeFixture>[];
    require(
      _same(report['edge_fixture_ids'], [for (final edge in edges) edge.id]),
      'Speech edge fixture IDs differ',
    );
    final recordedEdges = report['edge_fixtures'];
    if (stt) {
      if (recordedEdges is List) {
        for (final edge in recordedEdges) {
          keys(
            _fields(edge),
            'id bytes sha256 contract reference_repeats sample_rate_hz channels audio_seconds rationale',
            'edge_fixtures',
          );
        }
      }
      require(
        recordedEdges is List &&
            recordedEdges.length == edges.length &&
            [
              for (var i = 0; i < edges.length; i++)
                matches(_fields(recordedEdges[i]), {
                  'id': edges[i].id,
                  'bytes': edges[i].bytes.length,
                  'sha256': sha256.convert(edges[i].bytes).toString(),
                  'contract': edges[i].contract.name,
                  'reference_repeats': edges[i].referenceRepeats,
                  'sample_rate_hz': edges[i].sampleRateHz,
                  'channels': edges[i].channelCount,
                  'audio_seconds': edges[i].seconds,
                  'rationale': edges[i].rationale,
                }),
            ].every((matches) => matches),
        'Speech edge fixture evidence differs',
      );
    } else {
      require(
        (recordedEdges == null && pack == 'litert-asr') ||
            _same(recordedEdges, const []),
        'Unexpected speech edge fixture evidence',
      );
    }

    return edges;
  }

  void verifyChecks(
    String pack,
    Object? requested,
    Object? os,
    List<SpeechEdgeFixture> edges,
  ) {
    final dedicated = pack == 'litert-asr';
    final tts = pack == 'tts';
    final stt = pack == 'stt';
    final reference = _fields(lock['fixture'])['reference'];
    final bounds = _fields(report['bounds']);
    final cycles = bounds['cleanup_cycles'];
    if (cycles is! int ||
        (cycles != speechCleanupCycles &&
            cycles != speechCleanupCycles + speechLeakConfirmationCycles)) {
      problems.add('Speech cleanup cycle count differs');
      return;
    }
    final cleanupIds = [for (var i = 1; i <= cycles; i++) 'cleanup_cycle_$i'];
    final checkIds = [
      'load',
      speechCapabilityCaseForPack[pack]!,
      'generate',
      if (!tts && !dedicated) 'bytes_input',
      'cancel_immediate',
      'cancel',
      'after_cancel',
      'invalid_input',
      'after_invalid',
      for (final edge in edges) edge.id,
      if (stt) ...['max_output_tokens_truncation', 'context_size_truncation'],
      'reload',
      ...cleanupIds,
      'cancel_latency_bound',
      'immediate_cancel_latency_bound',
      'peak_memory_bound',
      'leak_slope_bound',
      if (tts) ...[
        'unload_during_synthesis',
        'dispose_during_synthesis',
        'decode_cancel',
        'interrupt_memory_bound',
      ],
      'dispose',
    ];
    final checks = report['checks'];
    if (checks is! List ||
        !_same(checkIds, [for (final check in checks) _fields(check)['id']]) ||
        report['expected_checks'] != checkIds.length) {
      problems.add('Speech check inventory or order differs');
      return;
    }
    final rows = {
      for (final check in checks)
        _fields(check)['id'] as String: _fields(check),
    };
    keys(
      bounds,
      'cleanup_cycles cancel_latency_ms immediate_cancel_latency_ms peak_footprint_bytes leak_slope',
      'bounds',
      objects:
          'cancel_latency_ms immediate_cancel_latency_ms peak_footprint_bytes leak_slope',
    );
    keys(
      _fields(bounds['peak_footprint_bytes']),
      'measurement measured skip_reason baseline peak growth growth_budget applies within_budget',
      'peak_footprint_bytes',
    );
    keys(
      _fields(bounds['leak_slope']),
      'measurement measured skip_reason warmup_cycles window_cycles growth_threshold_bytes'
          ' cycle_growth_bytes slope_bytes_per_cycle confirmation within_budget',
      'leak_slope',
      objects: 'confirmation',
      arrays: 'cycle_growth_bytes',
    );
    final generation = speechGenerationFields(pack);
    for (final id in checkIds) {
      final row = rows[id]!;
      final status = row['status'];
      final fields =
          speechCheckFields[id] ??
          (id.startsWith('edge_')
              ? speechEdgeFields
              : '$generation ${id.startsWith('cleanup_cycle_') ? speechCleanupFields : ''}');
      keys(
        row,
        'id status $fields',
        id,
        objects:
            'snapshots confirmation after_teardown after_truncation warm_up',
        arrays:
            'fields problems stale_reference_generation_ms samples_ms lead_ms'
            ' samples window_footprint_bytes cycle_growth_bytes overhead_probes references',
      );
      require(
        !row.containsKey('error_type') &&
            !row.containsKey('not_run_reason') &&
            (status == 'PASS' &&
                    row['skipped'] != true &&
                    (!row.containsKey('predicate_passed') ||
                        row['predicate_passed'] == true) ||
                status == 'SKIP' &&
                    _memoryIds.contains(id) &&
                    row['skipped'] == true &&
                    _nonempty(row['skip_reason'])),
        'Speech check $id did not pass or has an invalid skip',
      );
    }
    require(
      rows['invalid_input']!['rejected'] == true,
      'Invalid speech input was not rejected',
    );
    for (final id in [
      'generate',
      if (!tts && !dedicated) 'bytes_input',
      'after_cancel',
      'after_invalid',
      'reload',
      ...cleanupIds,
    ]) {
      require(
        tts
            ? validSynthesis(rows[id]!)
            : validTranscript(rows[id]!, reference, pack),
        'Speech generation evidence differs at $id',
      );
    }

    for (final edge in edges) {
      final row = rows[edge.id]!;
      final transcript = row['transcript'];
      final rejected = row['rejected_with'];
      final expected = List.filled(
        math.max(1, edge.referenceRepeats),
        reference,
      ).join(' ');
      final wer = _nonempty(transcript)
          ? speechWordErrorRate(expected, transcript as String)
          : null;
      final valid = rejected == null
          ? wer != null &&
                row['reference_repeats'] == edge.referenceRepeats &&
                row['wer'] == wer &&
                speechEdgeTranscriptHolds(edge, wer)
          : transcript == null &&
                (edge.contract == SpeechEdgeContract.typedRejection
                    ? rejected == 'LlamaSpeechException' &&
                          row['message'] == edge.rejectionMessage
                    : rejected == 'LlamaAudioFormatException' &&
                          speechEdgeRejectionHolds(
                            edge,
                            message: '',
                            isAudioFormat: true,
                          ));
      require(
        valid &&
            (rejected != null || !row.containsKey('message')) &&
            row['predicate_passed'] == true &&
            _nonnegative(row['elapsed_ms']) &&
            matches(row, {
              'rationale': edge.rationale,
              'contract': edge.contract.name,
              'fixture_bytes': edge.bytes.length,
              'sample_rate_hz': edge.sampleRateHz,
              'channels': edge.channelCount,
              'audio_seconds': edge.seconds,
            }),
        'Speech edge check ${edge.id} differs',
      );
    }
    if (stt) {
      verifyTruncation(
        rows['max_output_tokens_truncation']!,
        reference,
        1,
        context: false,
      );
      verifyTruncation(
        rows['context_size_truncation']!,
        reference,
        edges
            .singleWhere((edge) => edge.id == 'edge_long_boundary')
            .referenceRepeats,
        context: true,
      );
    }
    if (!dedicated) verifyCancellationReference(rows, cleanupIds);
    final cancelBudget = speechCancelLatencyBudgetFor(
      pack: pack,
      backend: requested is String ? requested : null,
    );
    verifyLatency(
      rows,
      cleanupIds,
      bounds,
      immediate: false,
      budget: cancelBudget,
    );
    verifyLatency(
      rows,
      cleanupIds,
      bounds,
      immediate: true,
      budget: speechImmediateCancelLatencyBudgetMs,
    );

    final exemption = speechPeakRatioExemption(
      operatingSystem: os is String ? os : null,
      backend: requested is String ? requested : null,
    );
    final memory = [for (final id in _memoryIds) ?rows[id]];
    final source = memory.first['measurement'];
    final skipped = memory.first['skip_reason'] == _unmeasured;
    require(
      _memorySourceMatches(os, source) &&
          memory.every(
            (row) =>
                row['measurement'] == source &&
                (row['skip_reason'] == _unmeasured) == skipped,
          ),
      'Speech memory measurement source or availability differs',
    );
    final peak = verifyPeak(
      rows,
      checkIds,
      'peak_memory_bound',
      'generate',
      exemption,
    );
    final peakRow = rows['peak_memory_bound']!;
    final measured = peak != null;
    require(
      matches(_fields(bounds['peak_footprint_bytes']), {
        'measurement': peakRow['measurement'],
        'measured': measured,
        'skip_reason': peakRow['skip_reason'],
        'baseline': peakRow['baseline_footprint_bytes'],
        'peak': peakRow['peak_footprint_bytes'],
        'growth': peakRow['peak_footprint_growth'],
        'growth_budget': speechPeakFootprintGrowthBudget,
        'applies': exemption == null,
        'within_budget': measured && exemption == null ? true : null,
      }),
      'Peak memory summary differs',
    );
    verifyLeak(
      rows['leak_slope_bound']!,
      _fields(bounds['leak_slope']),
      cleanupIds,
      peak,
    );
    if (tts) {
      for (final id in [
        'unload_during_synthesis',
        'dispose_during_synthesis',
      ]) {
        final row = rows[id]!;
        final latency = row['teardown_latency_ms'];
        final after = _fields(row['after_teardown']);
        keys(after, generation, 'after_teardown');
        require(
          row['predicate_passed'] == true &&
              row['in_flight'] == true &&
              row['teardown'] ==
                  (id.startsWith('unload') ? 'unload' : 'dispose') &&
              _nonnegative(row['teardown_call_ms']) &&
              _size(row['frames_before_teardown']) &&
              (row['frames_before_teardown'] as int) <= speechTtsMaxFrames &&
              row['completion_state'] == 'cancelled' &&
              row['final_events'] == 0 &&
              _nonnegative(latency) &&
              (latency as num) <= speechCancelLatencyBudgetMs &&
              row['budget_ms'] == speechCancelLatencyBudgetMs &&
              validSynthesis(after),
          'TTS teardown evidence differs at $id',
        );
      }
      verifyDecode(rows['decode_cancel']!);
      final interrupt = verifyPeak(
        rows,
        checkIds,
        'interrupt_memory_bound',
        'leak_slope_bound',
        exemption,
      );
      if (interrupt != null) {
        require(
          peak != null && matches(interrupt, peak),
          'Interrupt and lifecycle memory samples disagree',
        );
      }
    }
  }

  void verifyEnvironment(_Fields? bundle, String? profile, Object? os) {
    final environment = _fields(report['environment']);
    if (report.containsKey('environment')) {
      require(report['environment'] is Map, 'Speech environment is malformed');
      keys(
        environment,
        'platform os build_mode profile run_id started_at source_commit source_dirty'
            ' hook_sha256 native_tag litert_tag bridge_tag',
        'environment',
      );
    }
    if (profile != null) {
      require(
        environment['profile'] == profile,
        'Speech report profile differs',
      );
    }
    if (bundle == null) return;
    final target = bundle['target'];
    require(
      _nonempty(target) &&
          target == os &&
          _nonempty(bundle['profile']) &&
          (profile == null || bundle['profile'] == profile) &&
          _hex(bundle['source_commit'], 40) &&
          _hex(bundle['hook_sha256'], 64) &&
          bundle['source_dirty'] == false &&
          [
            'native_tag',
            'litert_tag',
            'bridge_tag',
          ].every((field) => _nonempty(bundle[field])) &&
          matches(environment, {
            for (final field in [
              'source_commit',
              'source_dirty',
              'hook_sha256',
              'native_tag',
              'litert_tag',
              'bridge_tag',
              'profile',
            ])
              field: bundle[field],
            'os': target,
            'platform': bundle['platform'] ?? target,
          }),
      'Speech bundle or environment provenance differs',
    );
  }

  bool validGenerationTiming(_Fields row) {
    final elapsed = row['elapsed_ms'];
    final seconds = row['audio_seconds'];
    final factor = row['real_time_factor'];
    if (!_nonnegative(elapsed) ||
        seconds is! num ||
        seconds <= 0 ||
        !_nonnegative(factor) ||
        row['predicate_passed'] != true) {
      return false;
    }
    final expected = (elapsed as num) / 1000 / seconds;
    // The adapter can read its stopwatch again when it computes the factor.
    return (factor as num) + 1e-12 * math.max(1, expected) >= expected;
  }

  bool validTranscript(_Fields row, Object? reference, String pack) =>
      validGenerationTiming(row) &&
      _nonempty(reference) &&
      row['reference'] == reference &&
      _nonempty(row['transcript']) &&
      row['streaming_input'] == (pack == 'litert-asr') &&
      (pack == 'litert-asr'
          ? row['backend'] == 'cpu' &&
                _nonnegative(row['partial_events']) &&
                (row['first_partial_ms'] == null ||
                    _nonnegative(row['first_partial_ms']))
          : row.containsKey('first_partial_ms') &&
                row['first_partial_ms'] == null) &&
      speechWordErrorRate(reference as String, row['transcript'] as String) ==
          0 &&
      row['wer'] == 0;

  bool validSynthesis(_Fields row) {
    final samples = row['samples'];
    // The locked Qwen3-TTS codec decodes 12.5 frames/s at 24 kHz.
    const samplesPerCodecFrame = 1920;
    return validGenerationTiming(row) &&
        samples is int &&
        samples > 0 &&
        samples <= speechTtsMaxFrames * samplesPerCodecFrame &&
        row['streaming_audio'] == false &&
        _nonnegative(row['first_playable_audio_ms']) &&
        matches(row, {
          'sample_rate_hz': 24000,
          'channels': 1,
          'audio_seconds': samples / 24000,
          'truncated': false,
          'listening_check': 'NOT_RUN',
          'intelligibility': 'UNVERIFIED',
        });
  }

  void verifyCancellationReference(
    Map<String, _Fields> rows,
    List<String> cleanupIds,
  ) {
    var generation = rows['bytes_input'] ?? rows['generate']!;
    for (final id in ['cancel', ...cleanupIds]) {
      final row = rows[id]!;
      final previous = generation['elapsed_ms'];
      final recorded = row['reference_generation_ms'];
      final reference = recorded ?? previous;
      final stale = row['stale_reference_generation_ms'];
      final lead = row['cancel_after_ms'];
      require(
        _nonnegative(reference) &&
            reference != 0 &&
            _nonnegative(lead) &&
            (lead as num) >=
                (reference as num) * speechCancelInFlightLeadFraction &&
            (stale == null
                ? reference == previous
                : stale is List &&
                      stale.length == 1 &&
                      stale.single == previous &&
                      recorded != null &&
                      _nonnegative(previous)),
        'Speech cancellation lead or reference generation differs at $id',
      );
      generation = id == 'cancel' ? rows['reload']! : row;
    }
  }

  void verifyTruncation(
    _Fields row,
    Object? reference,
    int repeats, {
    required bool context,
  }) {
    final maxTokens = row['max_output_tokens'];
    final measuredTokens = row['transcript_tokens'];
    final referenceTokens = row['reference_tokens'];
    final partial = row['partial_transcript'];
    final after = _fields(row['after_truncation']);
    keys(after, speechGenerationFields('stt'), 'after_truncation');
    require(
      row['predicate_passed'] == true &&
          maxTokens is int &&
          maxTokens > 0 &&
          (context
              ? row['context_size'] == speechTruncationContextSize &&
                    maxTokens >= speechTruncationContextSize
              : measuredTokens is int &&
                    measuredTokens > maxTokens &&
                    referenceTokens is int &&
                    (referenceTokens * speechTruncationTokenFraction).floor() ==
                        maxTokens) &&
          _nonempty(reference) &&
          matches(row, {
            'reference': reference,
            'reference_repeats': repeats,
            'truncated_limit': context ? 'contextSize' : 'maxOutputTokens',
            'completion_state': 'failed',
            'rejected_with': 'LlamaSpeechTranscriptTruncatedException',
          }) &&
          partial is String &&
          speechTranscriptPrefixHolds(
            List.filled(repeats, reference).join(' '),
            partial,
          ) &&
          _nonnegative(row['elapsed_ms']) &&
          validTranscript(after, reference, 'stt'),
      'Speech transcript truncation or recovery differs at ${row['id']}',
    );
  }

  void verifyLatency(
    Map<String, _Fields> rows,
    List<String> cleanupIds,
    _Fields bounds, {
    required bool immediate,
    required double budget,
  }) {
    final id = immediate ? 'immediate_cancel_latency' : 'cancel_latency';
    final single = rows[immediate ? 'cancel_immediate' : 'cancel']!;
    final flag = immediate ? 'cancel_immediate' : 'cancel_in_flight';
    keys(
      _fields(bounds['${id}_ms']),
      'budget samples lead worst within_budget ${immediate ? '' : 'progress_events_before_cancel after_reference_last_progress lead_fraction'}',
      '${id}_ms',
      arrays:
          'samples lead progress_events_before_cancel after_reference_last_progress',
    );
    final samples = [single['cancel_latency_ms']];
    final leads = [single['cancel_after_ms']];
    require(
      single['cancelled'] == true && single[flag] == true,
      'Speech $id was not confirmed',
    );
    for (final cycle in cleanupIds) {
      final row = rows[cycle]!;
      final cancelled = immediate ? 'immediate_cancelled' : 'cancelled';
      final lead = immediate ? 'immediate_cancel_after_ms' : 'cancel_after_ms';
      if (!row.containsKey(flag) ||
          !row.containsKey(cancelled) ||
          !row.containsKey(lead)) {
        problems.add(
          'Speech report predates complete cancellation evidence at $cycle and must be rerun',
        );
      } else {
        require(
          row[cancelled] == true && row[flag] == true,
          'Speech $id was not confirmed at $cycle',
        );
      }
      samples.add(row['${id}_ms']);
      leads.add(row[lead]);
    }
    if (!samples.every(_nonnegative) ||
        !leads.every(
          (lead) => _nonnegative(lead) && (immediate || lead != 0),
        )) {
      problems.add('Speech $id samples or leads are missing or invalid');
      return;
    }
    final worst = samples.cast<num>().reduce(math.max);
    require(
      worst <= budget &&
          matches(rows['${id}_bound']!, {
            'samples_ms': samples,
            'lead_ms': leads,
            'worst_ms': worst,
            'budget_ms': budget,
            'predicate_passed': true,
            if (!immediate) 'lead_fraction': speechCancelInFlightLeadFraction,
          }) &&
          matches(_fields(bounds['${id}_ms']), {
            'samples': samples,
            'lead': leads,
            'worst': worst,
            'budget': budget,
            'within_budget': true,
            if (!immediate) ...{
              'lead_fraction': speechCancelInFlightLeadFraction,
              'progress_events_before_cancel': [
                single['progress_events_before_cancel'],
                for (final cycle in cleanupIds)
                  rows[cycle]!['progress_events_before_cancel'],
              ],
              'after_reference_last_progress': [
                single['cancel_after_reference_last_progress'],
                for (final cycle in cleanupIds)
                  rows[cycle]!['cancel_after_reference_last_progress'],
              ],
            },
          }),
      'Speech $id samples, worst time or budget differs',
    );
  }

  Map<String, int>? verifyPeak(
    Map<String, _Fields> rows,
    List<String> checkIds,
    String id,
    String baselineId,
    String? exemption,
  ) {
    final row = rows[id]!;
    require(
      _nonempty(row['measurement']),
      'Memory measurement source is missing at $id',
    );
    if (row['status'] == 'SKIP' && row['skip_reason'] == _unmeasured) {
      keys(row, 'id status measurement skipped skip_reason', 'unmeasured $id');
      return null;
    }
    final recorded = row['samples'];
    final expectedIds = checkIds.take(checkIds.indexOf(id)).toList();
    if (recorded is List) {
      for (final sample in recorded) {
        keys(_fields(sample), 'id footprint_bytes', '$id.samples');
      }
    }
    if (recorded is! List ||
        !_same(expectedIds, [
          for (final sample in recorded) _fields(sample)['id'],
        ]) ||
        !recorded.every(
          (sample) => _size(_fields(sample)['footprint_bytes']),
        )) {
      problems.add('Speech footprint sample inventory differs at $id');
      return null;
    }
    final samples = {
      for (final sample in recorded)
        _fields(sample)['id'] as String:
            _fields(sample)['footprint_bytes'] as int,
    };
    final baseline = samples[baselineId]!;
    final peak = expectedIds
        .skip(expectedIds.indexOf(baselineId) + 1)
        .map((id) => samples[id]!)
        .reduce(math.max);
    final growth = peak / baseline;
    require(
      matches(row, {
            'baseline_check': baselineId,
            'baseline_footprint_bytes': baseline,
            'peak_footprint_bytes': peak,
            'peak_footprint_growth': growth,
            'growth_budget': speechPeakFootprintGrowthBudget,
            if (exemption != null) ...{
              'status': 'SKIP',
              'skip_reason': exemption,
            } else ...{
              'status': 'PASS',
              'predicate_passed': true,
            },
          }) &&
          (exemption != null || growth <= speechPeakFootprintGrowthBudget),
      'Speech footprint ratio or evidence differs at $id',
    );
    return samples;
  }

  void verifyLeak(
    _Fields row,
    _Fields summary,
    List<String> cleanupIds,
    Map<String, int>? peak,
  ) {
    final confirmation = cleanupIds.length > speechCleanupCycles;
    final measured = row['status'] != 'SKIP';
    require(
      _nonempty(row['measurement']) &&
          matches(summary, {
            'measurement': row['measurement'],
            'measured': measured,
            'skip_reason': row['skip_reason'],
            'warmup_cycles': speechLeakWarmupCycles,
            'window_cycles': speechLeakWindowCycles,
            'growth_threshold_bytes': speechLeakCycleGrowthBytes,
            'cycle_growth_bytes': row['cycle_growth_bytes'],
            'slope_bytes_per_cycle': row['slope_bytes_per_cycle'],
            'confirmation': row['confirmation'],
            'within_budget': measured ? true : null,
          }),
      'Speech leak slope summary differs',
    );
    if (!measured) {
      keys(
        row,
        'id status measurement skipped skip_reason',
        'unmeasured leak_slope_bound',
      );
      require(
        peak == null &&
            !confirmation &&
            row['skip_reason'] == _unmeasured &&
            !row.containsKey('window_footprint_bytes') &&
            !row.containsKey('confirmation'),
        'Speech leak slope skip evidence differs',
      );
      if (peak == null) return;
    }
    if (peak == null) {
      problems.add('Speech leak slope lacks matching lifecycle samples');
      return;
    }
    double recompute(_Fields window, Iterable<String> ids) {
      final raw = [for (final id in ids) peak[id]!];
      final slope = leastSquaresSlope(raw);
      require(
        matches(window, {
          'window_footprint_bytes': raw,
          'cycle_growth_bytes': [
            for (var i = 1; i < raw.length; i++) raw[i] - raw[i - 1],
          ],
          'slope_bytes_per_cycle': slope,
        }),
        'Speech leak slope samples or fitting differ',
      );
      return slope;
    }

    final first = recompute(
      row,
      cleanupIds.take(speechCleanupCycles).skip(speechLeakWarmupCycles - 1),
    );
    require(
      matches(row, {
            'warmup_cycles': speechLeakWarmupCycles,
            'growth_threshold_bytes': speechLeakCycleGrowthBytes,
            'predicate_passed': true,
          }) &&
          (first > speechLeakCycleGrowthBytes) == confirmation &&
          row.containsKey('confirmation') == confirmation,
      'Speech leak confirmation must match the first window budget',
    );
    if (confirmation) {
      final window = _fields(row['confirmation']);
      keys(
        window,
        'window_footprint_bytes cycle_growth_bytes slope_bytes_per_cycle',
        'leak confirmation',
        arrays: 'window_footprint_bytes cycle_growth_bytes',
      );
      final second = recompute(window, cleanupIds.skip(speechCleanupCycles));
      require(
        second <= speechLeakCycleGrowthBytes,
        'Speech leak confirmation exceeded the growth budget',
      );
    }
  }

  void verifyDecode(_Fields row) {
    keys(
      _fields(row['warm_up']),
      'frames truncated decode_ms',
      'decode warm-up',
    );
    for (final (field, names) in [
      ('references', 'frames truncated decode_ms'),
      ('overhead_probes', 'completion_state final_events cancel_latency_ms'),
    ]) {
      if (row[field] case final List items) {
        for (final item in items) {
          keys(_fields(item), names, 'decode $field');
        }
      }
    }
    const measuredFields = [
      'frame_cap',
      'uncapped_frames',
      'overhead_probes',
      'warm_up',
      'references',
      'references_before_cancel',
      'frames_before_cancel',
      'cancel_after_decode_start_ms',
      'cancel_in_flight',
      'completion_state',
      'final_events',
      'cancel_latency_ms',
    ];
    final recomputed = speechDecodeCancelOutcome({
      for (final field in measuredFields) field: row[field],
    });
    final passed = recomputed.remove('predicate_passed') == true;
    require(
      passed && row['predicate_passed'] == true && matches(row, recomputed),
      'TTS decode cancellation timing or margin differs',
    );
  }
}
