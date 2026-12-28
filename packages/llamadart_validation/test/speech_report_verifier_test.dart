import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/speech_edge_fixtures.dart';
import 'package:llamadart_validation/src/speech_runner.dart';
import 'package:test/test.dart';

import 'speech_runner_test.dart' show FakeInterruptSpeech, FakeSpeech;

typedef Json = Map<String, dynamic>;

class ReportSpeech extends FakeSpeech
    implements
        SpeechCapabilityAdapter,
        SpeechEdgeCaseAdapter,
        SpeechSynthesisInterruptAdapter,
        SpeechTranscriptLimitAdapter {
  ReportSpeech(this.capabilityPack, this.capabilityBackend, this.reference) {
    inFlightReport = {'reference_generation_ms': 150.0};
  }

  @override
  final String capabilityPack;
  @override
  final String capabilityBackend;
  final String reference;

  String? get engine => speechLoadedBackendNames[capabilityBackend];
  Json get speech => capabilityPack == 'tts'
      ? {
          'sample_rate_hz': 24000,
          'channels': 1,
          'samples': 24000,
          'audio_seconds': 1.0,
          'truncated': false,
          'listening_check': 'NOT_RUN',
          'intelligibility': 'UNVERIFIED',
          'predicate_passed': true,
          'elapsed_ms': 150.0,
          'first_playable_audio_ms': 150.0,
          'real_time_factor': 0.15,
          'streaming_audio': false,
        }
      : {
          'transcript': reference,
          'reference': reference,
          'wer': 0.0,
          'elapsed_ms': 150.0,
          'real_time_factor': 0.15,
          'audio_seconds': 1.0,
          'predicate_passed': true,
          'first_partial_ms': null,
          'streaming_input': capabilityPack == 'litert-asr',
          if (capabilityPack == 'litert-asr') ...{
            'backend': 'cpu',
            'partial_events': 2,
          },
        };

  @override
  Future<Json> execute({
    bool cancel = false,
    bool cancelImmediately = false,
    bool invalid = false,
    bool bytesInput = false,
  }) async {
    if (!cancel && !cancelImmediately && !invalid) return speech;
    final result = await super.execute(
      cancel: cancel,
      cancelImmediately: cancelImmediately,
      invalid: invalid,
    );
    result.remove('predicate_passed');
    if (cancelImmediately) result['cancel_after_ms'] = 0.5;
    return result;
  }

  @override
  Future<Json> executeCapabilities() async => {
    if (capabilityPack != 'litert-asr') 'engine_backend_name': engine,
    'snapshots': {
      for (final state in speechCapabilityExpectations[capabilityPack]!.entries)
        state.key: {
          for (final field in state.value.entries)
            field.key: field.value == speechEngineBackendName
                ? engine
                : field.value,
        },
    },
  };

  @override
  Future<Json> executeEdge(SpeechEdgeFixture fixture) async => {
    'fixture_bytes': fixture.bytes.length,
    'rationale': fixture.rationale,
    'contract': fixture.contract.name,
    'elapsed_ms': 100.0,
    'sample_rate_hz': fixture.sampleRateHz,
    'channels': fixture.channelCount,
    'audio_seconds': fixture.seconds,
    'predicate_passed': true,
    if (fixture.id == 'edge_silence') ...{
      'rejected_with': 'LlamaSpeechException',
      'message': fixture.rejectionMessage,
    } else if (fixture.id == 'edge_truncated_riff') ...{
      'rejected_with': 'LlamaAudioFormatException',
    } else ...{
      'transcript': List.filled(fixture.referenceRepeats, reference).join(' '),
      'reference_repeats': fixture.referenceRepeats,
      'wer': 0.0,
    },
  };

  @override
  Future<Json> executeTranscriptLimit(LlamaSpeechTranscriptLimit limit) async {
    final isContext = limit == LlamaSpeechTranscriptLimit.contextSize;
    return {
      'max_output_tokens': isContext ? 512 : 10,
      if (isContext) 'context_size': speechTruncationContextSize,
      if (!isContext) 'reference_tokens': 20,
      if (!isContext) 'transcript_tokens': 20,
      'reference': reference,
      'reference_repeats': isContext ? 3 : 1,
      'completion_state': 'failed',
      'rejected_with': 'LlamaSpeechTranscriptTruncatedException',
      'truncated_limit': limit.name,
      'partial_transcript': 'And so my',
      'elapsed_ms': 100.0,
      'after_truncation': speech,
    };
  }

  @override
  Future<Json> executeDecodeCancel() async =>
      FakeInterruptSpeech.passingDecode();

  @override
  Future<Json> executeTeardown({required bool dispose}) async => {
    ...await FakeInterruptSpeech().executeTeardown(dispose: dispose),
    'after_teardown': speech,
  };
}

Json _copy(Json value) => jsonDecode(jsonEncode(value)) as Json;

Json _row(Json report, String id) => (report['checks'] as List)
    .cast<Json>()
    .singleWhere((row) => row['id'] == id);

final _bundle = <String, Object?>{
  'target': 'ios',
  'profile': 'speech-stt-metal',
  'source_commit': '1' * 40,
  'source_dirty': false,
  'hook_sha256': '2' * 64,
  'native_tag': 'v1.2.0-3',
  'litert_tag': 'v0.21.0-4',
  'bridge_tag': 'v0.7.0',
};

Json _lock(String pack) =>
    jsonDecode(File('assets/speech/$pack.json').readAsStringSync()) as Json;

Future<Json> _report(
  String pack,
  String backend,
  Uint8List fixtureBytes, {
  String os = 'ios',
  bool confirm = false,
  bool unmeasured = false,
}) async {
  final lock = _lock(pack);
  final fixture = lock['fixture'] as Json?;
  final edges = pack == 'stt'
      ? buildSpeechEdgeFixtures(fixtureBytes)
      : <SpeechEdgeFixture>[];
  final adapter = ReportSpeech(
    pack,
    backend,
    fixture?['reference'] as String? ?? '',
  );
  var samples = 0;
  final report = await runSpeechValidation(
    adapter,
    checkBytes: pack == 'stt',
    edgeFixtures: edges,
    checkTranscriptLimits: pack == 'stt',
    checkSynthesisInterrupts: pack == 'tts',
    checkCapabilities: true,
    operatingSystem: os,
    backend: backend,
    footprintBytes: () {
      if (unmeasured) return null;
      if (confirm && samples < 25) samples++;
      return (4 << 30) + samples * (8 << 20);
    },
  );
  final source = os == 'android'
      ? '/proc/self/status RssAnon + RssShmem + VmSwap (malloc_trim unavailable: freed memory the allocator keeps is counted)'
      : 'task_info(TASK_VM_INFO).phys_footprint, MallocLargeCache=0';
  for (final row in (report['checks'] as List).cast<Json>()) {
    if (row.containsKey('measurement')) row['measurement'] = source;
  }
  final bounds = report['bounds'] as Json;
  for (final key in ['peak_footprint_bytes', 'leak_slope']) {
    bounds[key]['measurement'] = source;
  }
  return _copy({
    ...report,
    'pack': pack,
    if (pack == 'litert-asr') ...{
      'backend': backend,
      'sample_rate_hz': 16000,
      'pcm_push_samples': 1600,
    } else ...{
      'requested_backend': backend,
      'dart': '3.13.1',
      'config': speechGgufConfig,
      'accelerator_execution_verified': false,
    },
    'os': os,
    'environment': {
      ..._bundle,
      'profile': 'speech-$pack-$backend',
      'platform': os,
      'os': os,
    }..remove('target'),
    if (pack != 'litert-asr')
      'runtime_observations': {
        'backend_name': adapter.engine,
        'resolved_gpu_layers': backend == 'cpu' ? 0 : 99,
      },
    'model_lock': lock,
    'model_lock_hash': jsonHash(lock),
    'preparation': {
      for (final artifact in speechLockedArtifacts[pack]!)
        artifact: {
          'verified': true,
          for (final key in ['bytes', 'sha256', 'filename'])
            key: lock[artifact][key],
          'source': os == 'ios' ? 'ios_staged' : 'android_staged',
          'download_ms': 0,
        },
    },
    if (fixture != null)
      'fixture_verification': {
        for (final key in ['filename', 'bytes', 'sha256']) key: fixture[key],
        'verified': true,
      },
    'edge_fixtures': [
      for (final edge in edges)
        {
          'id': edge.id,
          'bytes': edge.bytes.length,
          'sha256': sha256.convert(edge.bytes).toString(),
          'contract': edge.contract.name,
          'reference_repeats': edge.referenceRepeats,
          'channels': edge.channelCount,
          'sample_rate_hz': edge.sampleRateHz,
          'audio_seconds': edge.seconds,
          'rationale': edge.rationale,
        },
    ],
  });
}

void main() {
  final fixture = File('assets/speech/jfk.wav').readAsBytesSync();
  late Json stt, tts, asr, confirmation, android, unmeasured;
  setUpAll(() async {
    stt = await _report('stt', 'metal', fixture);
    tts = await _report('tts', 'metal', fixture);
    asr = await _report('litert-asr', 'cpu', fixture);
    confirmation = await _report('stt', 'metal', fixture, confirm: true);
    android = await _report('tts', 'cpu', fixture, os: 'android');
    unmeasured = await _report('litert-asr', 'cpu', fixture, unmeasured: true);
  });

  List<String> verify(
    Json report, {
    String pack = 'stt',
    Map<String, Object?>? bundle,
  }) => verifySpeechReport(
    report,
    lock: _lock(pack),
    expectedBundle: bundle,
    expectedBackend: pack == 'stt' ? 'metal' : null,
    expectedProfileId: bundle?['profile'] as String?,
    expectedStagedSource: bundle == null ? null : 'ios_staged',
    fixtureBytes: fixture,
  );

  void rejectedFor(
    String name,
    Json Function() original,
    void Function(Json) edit,
    String problem,
  ) {
    test('audit: $name', () {
      final copy = _copy(original());
      edit(copy);
      expect(
        verify(copy, pack: copy['pack'] as String),
        contains(contains(problem)),
      );
    });
  }

  for (final (key, value) in <(String, Object?)>[
    ('accelerator_execution_verified', true),
    ('qualification_reason', 'qualified'),
    ('qualification', 'QUALIFIED'),
    ('os', 'Android'),
    ('config', {'context_size': 1}),
    ('dart', null),
  ]) {
    rejectedFor(key, () => stt, (r) => r[key] = value, switch (key) {
      'qualification' => 'Unexpected speech',
      'os' => 'backend or OS',
      _ => 'Speech',
    });
  }
  rejectedFor(
    'ASR accelerator verdict',
    () => asr,
    (r) => r['accelerator_execution_verified'] = false,
    'Unexpected speech evidence fields',
  );
  rejectedFor(
    'GPU layers',
    () => stt,
    (r) => r['runtime_observations']['resolved_gpu_layers'] = 0,
    'resolved GPU layers',
  );
  rejectedFor(
    'GPU layers absent',
    () => stt,
    (r) => r['runtime_observations'].remove('resolved_gpu_layers'),
    'resolved GPU layers',
  );
  rejectedFor(
    'GPU configuration TTS text',
    () => tts,
    (r) => r['config']['tts_text'] = 'different prompt',
    'GGUF configuration',
  );
  rejectedFor(
    'unsupported backend',
    () => tts,
    (r) => r['requested_backend'] = 'auto',
    'backend or OS',
  );
  for (final key in [
    'qualified',
    'error_type',
    'not_run_reason',
    'message',
    'failure_reason',
  ]) {
    rejectedFor(
      'extra PASS field $key',
      () => stt,
      (r) => _row(r, 'load')[key] = true,
      'Unexpected speech evidence fields',
    );
  }
  rejectedFor(
    'false generation predicate',
    () => stt,
    (r) => _row(r, 'load')['predicate_passed'] = false,
    'Speech check load did not pass',
  );
  rejectedFor(
    'non-memory skip',
    () => stt,
    (r) => _row(
      r,
      'load',
    ).addAll({'status': 'SKIP', 'skipped': true, 'skip_reason': 'unavailable'}),
    'Speech check load did not pass',
  );
  rejectedFor(
    'missing invalid-input rejection',
    () => stt,
    (r) => _row(r, 'invalid_input').remove('rejected'),
    'was not rejected',
  );
  rejectedFor(
    'nested failed truncation recovery',
    () => stt,
    (r) => _row(
      r,
      'context_size_truncation',
    )['after_truncation']['predicate_passed'] = false,
    'truncation or recovery',
  );
  rejectedFor(
    'nested teardown error',
    () => tts,
    (r) => _row(r, 'unload_during_synthesis')['after_teardown']['error_type'] =
        'failure',
    'Unexpected speech evidence fields',
  );
  rejectedFor(
    'nested decode probe verdict',
    () => tts,
    (r) => _row(r, 'decode_cancel')['references'][0]['qualified'] = true,
    'Unexpected speech evidence fields',
  );
  rejectedFor(
    'editor changed reference',
    () => stt,
    (r) => _row(r, 'generate')['reference'] = 'different',
    'generation evidence',
  );
  rejectedFor('impossible samples and matching duration', () => tts, (r) {
    final row = _row(r, 'generate');
    row['samples'] = (speechTtsMaxFrames + 1) * 1920;
    row['audio_seconds'] = row['samples'] / 24000;
    row['real_time_factor'] = 0.15 / row['audio_seconds'];
  }, 'generation evidence');
  for (final field in ['config', 'model_lock', 'edge_fixture_ids', 'bounds']) {
    rejectedFor(
      'infinite value at $field',
      () => stt,
      (r) => r[field] = jsonDecode('1e999'),
      'finite JSON',
    );
  }

  test(
    'audit: profile binds CPU/Metal even without expected backend',
    () async {
      final copy = await _report('stt', 'cpu', fixture);
      copy['environment']['profile'] = 'speech-stt-metal';
      for (final expected in [null, _bundle]) {
        expect(
          verifySpeechReport(
            copy,
            lock: _lock('stt'),
            fixtureBytes: fixture,
            expectedProfileId: expected == null ? 'speech-stt-metal' : null,
            expectedBundle: expected,
          ),
          contains(contains('backend or OS')),
        );
      }
    },
  );

  void cancelEdit(Json r, {required bool immediate, num? latency, num? lead}) {
    final id = immediate ? 'immediate_cancel_latency' : 'cancel_latency';
    final row = _row(r, immediate ? 'cancel_immediate' : 'cancel');
    final boundRow = _row(r, '${id}_bound');
    final summary = r['bounds']['${id}_ms'] as Json;
    if (latency != null) {
      row['cancel_latency_ms'] = latency;
      boundRow['samples_ms'][0] = latency;
      summary['samples'][0] = latency;
      final worst = (summary['samples'] as List).cast<num>().reduce(
        (a, b) => a >= b ? a : b,
      );
      boundRow['worst_ms'] = worst;
      summary['worst'] = worst;
    }
    if (lead != null) {
      row['cancel_after_ms'] = lead;
      boundRow['lead_ms'][0] = lead;
      summary['lead'][0] = lead;
    }
  }

  for (final (pack, backend, latency, budget, passes) in [
    ('tts', 'cpu', 950.0, 1500.0, true),
    ('tts', 'cpu', 1500.0, 1500.0, true),
    ('tts', 'cpu', 1500.001, 1500.0, false),
    ('tts', 'cpu', 2266.769, 1500.0, false),
    ('tts', 'metal', 600.0, 500.0, false),
    ('stt', 'cpu', 500.0, 500.0, true),
    ('stt', 'cpu', 500.001, 500.0, false),
    ('stt', 'metal', 500.0, 500.0, true),
    ('stt', 'metal', 500.001, 500.0, false),
    ('litert-asr', 'cpu', 500.0, 500.0, true),
    ('litert-asr', 'cpu', 500.001, 500.0, false),
  ]) {
    test(
      'verifies $pack/$backend in-flight latency $latency against $budget',
      () async {
        final report = _copy(switch ((pack, backend)) {
          ('tts', 'cpu') => android,
          ('tts', _) => tts,
          ('stt', 'cpu') => await _report('stt', 'cpu', fixture, os: 'android'),
          ('stt', _) => stt,
          _ => asr,
        });
        cancelEdit(report, immediate: false, latency: latency);
        _row(report, 'cancel_latency_bound')['budget_ms'] = budget;
        report['bounds']['cancel_latency_ms']['budget'] = budget;
        final problems = verifySpeechReport(
          report,
          lock: _lock(pack),
          expectedBackend: backend,
          fixtureBytes: fixture,
        );
        expect(
          problems,
          passes ? isEmpty : contains(contains('worst time or budget differs')),
        );
      },
    );
  }

  for (final latency in [500.0, 500.001]) {
    test('verifies tts/cpu immediate and teardown latency $latency', () {
      final report = _copy(android);
      cancelEdit(report, immediate: true, latency: latency);
      for (final id in [
        'unload_during_synthesis',
        'dispose_during_synthesis',
      ]) {
        _row(report, id)['teardown_latency_ms'] = latency;
      }
      final problems = verify(report, pack: 'tts');
      if (latency == 500) {
        expect(problems, isEmpty);
      } else {
        expect(problems, contains(contains('worst time or budget differs')));
        for (final id in [
          'unload_during_synthesis',
          'dispose_during_synthesis',
        ]) {
          expect(
            problems,
            contains(contains('TTS teardown evidence differs at $id')),
          );
        }
      }
    });
  }

  for (final immediate in [true, false]) {
    rejectedFor(
      'consistent ${immediate ? 'immediate' : 'in-flight'} over-budget latency',
      () => stt,
      (r) => cancelEdit(r, immediate: immediate, latency: 501),
      'worst time or budget differs',
    );
  }
  rejectedFor(
    'consistent negative latency',
    () => stt,
    (r) => cancelEdit(r, immediate: false, latency: -1),
    'samples or leads are missing or invalid',
  );
  rejectedFor(
    'consistent zero in-flight lead on ASR',
    () => asr,
    (r) => cancelEdit(r, immediate: false, lead: 0),
    'samples or leads are missing or invalid',
  );
  rejectedFor(
    'consistent short lead',
    () => stt,
    (r) => cancelEdit(r, immediate: false, lead: 1),
    'cancellation lead or reference generation',
  );
  rejectedFor(
    'cancellation lead row stale',
    () => stt,
    (r) => _row(r, 'cancel_latency_bound')['lead_ms'][0] = 1,
    'worst time or budget differs',
  );
  rejectedFor(
    'cancellation lead summary stale',
    () => stt,
    (r) => r['bounds']['cancel_latency_ms']['lead'][0] = 1,
    'worst time or budget differs',
  );
  rejectedFor(
    'cancellation progress summary stale',
    () => stt,
    (r) =>
        r['bounds']['cancel_latency_ms']['progress_events_before_cancel'][0] =
            1,
    'worst time or budget differs',
  );

  List<Json> memorySamples(Json r, String id) =>
      (_row(r, id)['samples'] as List).cast<Json>();
  void adjustRatio(Json r, String id) {
    final row = _row(r, id);
    final samples = memorySamples(r, id);
    final start = samples.indexWhere(
      (sample) => sample['id'] == row['baseline_check'],
    );
    final baseline = samples[start]['footprint_bytes'] as int;
    final peak = samples
        .skip(start + 1)
        .map((sample) => sample['footprint_bytes'] as int)
        .reduce((a, b) => a >= b ? a : b);
    row['peak_footprint_bytes'] = peak;
    row['peak_footprint_growth'] = peak / baseline;
    if (id == 'peak_memory_bound') {
      r['bounds']['peak_footprint_bytes']['peak'] = peak;
      r['bounds']['peak_footprint_bytes']['growth'] = peak / baseline;
    }
  }

  rejectedFor('consistent peak ratio over budget', () => stt, (r) {
    memorySamples(r, 'peak_memory_bound').last['footprint_bytes'] = 5 << 30;
    adjustRatio(r, 'peak_memory_bound');
  }, 'footprint ratio or evidence');
  rejectedFor('consistent interrupt ratio over budget', () => tts, (r) {
    memorySamples(r, 'interrupt_memory_bound').last['footprint_bytes'] =
        5 << 30;
    adjustRatio(r, 'interrupt_memory_bound');
  }, 'footprint ratio or evidence');
  rejectedFor('consistent but conflicting interrupt prefix', () => tts, (r) {
    memorySamples(r, 'interrupt_memory_bound').first['footprint_bytes'] += 1;
  }, 'lifecycle memory samples disagree');
  rejectedFor('peak sample ID ordering', () => stt, (r) {
    final samples = memorySamples(r, 'peak_memory_bound');
    final first = samples.removeAt(0);
    samples.insert(1, first);
  }, 'footprint sample inventory');
  rejectedFor(
    'peak summary only',
    () => stt,
    (r) => r['bounds']['peak_footprint_bytes']['peak'] += 1,
    'Peak memory summary',
  );
  rejectedFor(
    'leak summary only',
    () => stt,
    (r) => r['bounds']['leak_slope']['slope_bytes_per_cycle'] += 1,
    'leak slope summary',
  );

  void replaceWindow(Json r, {required bool second, required int step}) {
    final peak = memorySamples(r, 'peak_memory_bound');
    final leak = _row(r, 'leak_slope_bound');
    final window = second ? leak['confirmation'] as Json : leak;
    final first = second ? 9 : 1;
    final baseline = 4 << 30;
    final samples = List.generate(8, (i) => baseline + i * step);
    for (var i = 0; i < samples.length; i++) {
      peak.singleWhere(
        (s) => s['id'] == 'cleanup_cycle_${first + i}',
      )['footprint_bytes'] = samples[i];
    }
    window.addAll({
      'window_footprint_bytes': samples,
      'cycle_growth_bytes': List.filled(7, step),
      'slope_bytes_per_cycle': leastSquaresSlope(samples),
    });
    final summary = r['bounds']['leak_slope'] as Json;
    if (second) {
      summary['confirmation'] = _copy(window);
    } else {
      summary['cycle_growth_bytes'] = List.filled(7, step);
      summary['slope_bytes_per_cycle'] = leastSquaresSlope(samples);
    }
    adjustRatio(r, 'peak_memory_bound');
  }

  rejectedFor(
    'consistent confirmation window over budget',
    () => confirmation,
    (r) => replaceWindow(r, second: true, step: 8 << 20),
    'confirmation exceeded',
  );
  rejectedFor(
    'consistent confirmation without trigger',
    () => confirmation,
    (r) => replaceWindow(r, second: false, step: 0),
    'confirmation must match',
  );
  rejectedFor(
    'consistent first window over budget without confirmation',
    () => stt,
    (r) => replaceWindow(r, second: false, step: 8 << 20),
    'confirmation must match',
  );

  void unmeasure(Json r, String id, String summary, List<String> cleared) {
    final row = _row(r, id);
    final source = row['measurement'];
    row
      ..clear()
      ..addAll({
        'id': id,
        'status': 'SKIP',
        'measurement': source,
        'skipped': true,
        'skip_reason': 'Memory footprint was not measurable',
      });
    (r['bounds'][summary] as Json).addAll({
      'measured': false,
      'skip_reason': row['skip_reason'],
      for (final key in cleared) key: null,
    });
  }

  rejectedFor('leak hidden behind SKIP', () => stt, (r) {
    replaceWindow(r, second: false, step: 8 << 20);
    unmeasure(r, 'leak_slope_bound', 'leak_slope', [
      'cycle_growth_bytes',
      'slope_bytes_per_cycle',
      'confirmation',
      'within_budget',
    ]);
  }, 'memory measurement source or availability');
  rejectedFor('memory source disagreement', () => stt, (r) {
    _row(r, 'peak_memory_bound')['measurement'] = 'other counter';
    r['bounds']['peak_footprint_bytes']['measurement'] = 'other counter';
  }, 'memory measurement source or availability');
  rejectedFor(
    'unmeasured peak contains samples',
    () => unmeasured,
    (r) => _row(r, 'peak_memory_bound')['samples'] = [],
    'unmeasured peak_memory_bound',
  );

  rejectedFor('consistently wrong edge transcript and WER', () => stt, (r) {
    final row = _row(r, 'edge_stereo_44100');
    final reference = _lock('stt')['fixture']['reference'] as String;
    row['transcript'] = 'wrong';
    row['wer'] = speechWordErrorRate(reference, 'wrong');
  }, 'edge check');
  rejectedFor(
    'edge WER claim disagrees',
    () => stt,
    (r) => _row(r, 'edge_stereo_44100')['wer'] = 1.0,
    'edge check',
  );
  rejectedFor(
    'edge audio duration differs',
    () => stt,
    (r) => _row(r, 'edge_stereo_44100')['audio_seconds'] = 1.0,
    'edge check',
  );
  for (final (id, field, value) in <(String, String, Object)>[
    ('max_output_tokens_truncation', 'transcript_tokens', 10),
    ('max_output_tokens_truncation', 'reference_tokens', 30),
    ('context_size_truncation', 'context_size', 256),
    ('context_size_truncation', 'rejected_with', 'OtherException'),
  ]) {
    rejectedFor(
      '$id $field',
      () => stt,
      (r) => _row(r, id)[field] = value,
      'truncation or recovery',
    );
  }
  rejectedFor('consistently failed decode predicate', () => tts, (r) {
    final row = _row(r, 'decode_cancel');
    final measured = FakeInterruptSpeech.passingDecode()
      ..['cancel_latency_ms'] = 330.0;
    row.addAll(speechDecodeCancelOutcome(measured));
    row['predicate_passed'] = true;
  }, 'decode cancellation timing or margin');
  rejectedFor(
    'extra artifact preparation role',
    () => stt,
    (r) => r['preparation']['other'] = {},
    'preparation inventory differs',
  );

  rejectedFor(
    'preparation nested scalar',
    () => stt,
    (r) => r['preparation']['model']['source'] = {'qualified': true},
    'Unexpected speech evidence fields',
  );
  rejectedFor(
    'environment nested scalar',
    () => stt,
    (r) => r['environment']['run_id'] = {'qualified': true},
    'Unexpected speech evidence fields',
  );
  rejectedFor(
    'peak sample nested verdict',
    () => stt,
    (r) => memorySamples(r, 'peak_memory_bound').first['qualified'] = true,
    'Unexpected speech evidence fields',
  );

  rejectedFor('unrecognized memory source', () => stt, (r) {
    _row(r, 'peak_memory_bound')['measurement'] = 'fabricated';
    _row(r, 'leak_slope_bound')['measurement'] = 'fabricated';
    r['bounds']['peak_footprint_bytes']['measurement'] = 'fabricated';
    r['bounds']['leak_slope']['measurement'] = 'fabricated';
  }, 'memory measurement source or availability');

  rejectedFor('16 unmeasured cycles', () => confirmation, (r) {
    unmeasure(r, 'peak_memory_bound', 'peak_footprint_bytes', [
      'baseline',
      'peak',
      'growth',
      'within_budget',
    ]);
    unmeasure(r, 'leak_slope_bound', 'leak_slope', [
      'cycle_growth_bytes',
      'slope_bytes_per_cycle',
      'confirmation',
      'within_budget',
    ]);
  }, 'leak slope skip evidence');

  test('audit: staged source cannot disagree with operating system', () {
    final copy = _copy(android);
    for (final role in ['model', 'projector']) {
      copy['preparation'][role]['source'] = 'ios_staged';
    }
    expect(
      verifySpeechReport(
        copy,
        lock: _lock('tts'),
        expectedStagedSource: 'ios_staged',
      ),
      contains(contains('Expected staged source differs')),
    );
  });

  test('audit: a consistently dirty bundle is refused', () {
    final copy = _copy(stt);
    copy['environment']['source_dirty'] = true;
    expect(
      verifySpeechReport(
        copy,
        lock: _lock('stt'),
        fixtureBytes: fixture,
        expectedBundle: {..._bundle, 'source_dirty': true},
      ),
      contains(contains('bundle or environment provenance differs')),
    );
  });

  test('audit: bundle target must equal the recorded OS', () {
    final copy = _copy(stt)..['os'] = 'macos';
    expect(
      verifySpeechReport(
        copy,
        lock: _lock('stt'),
        fixtureBytes: fixture,
        expectedBundle: _bundle,
      ),
      contains(contains('bundle or environment provenance differs')),
    );
  });

  rejectedFor(
    'teardown kind does not match the requested operation',
    () => tts,
    (r) => _row(r, 'unload_during_synthesis')['teardown'] = 'dispose',
    'TTS teardown evidence differs at unload_during_synthesis',
  );

  test('audit: a retry links its stale time to the preceding generation', () {
    final copy = _copy(stt);
    final cancel = _row(copy, 'cancel');
    final generation = _row(copy, 'bytes_input')['elapsed_ms'] as num;
    cancel
      ..['reference_generation_ms'] = 100.0
      ..['stale_reference_generation_ms'] = [generation];
    expect(verify(copy), isEmpty);
    cancel['stale_reference_generation_ms'] = [generation - 1];
    expect(
      verify(copy),
      contains(
        'Speech cancellation lead or reference generation differs at cancel',
      ),
    );
  });

  rejectedFor(
    'extra keys in truncation recovery',
    () => stt,
    (r) => _row(r, 'context_size_truncation')['after_truncation']['qualified'] =
        true,
    'Unexpected speech evidence fields at after_truncation',
  );

  rejectedFor(
    'per-cycle reference must match the preceding generation',
    () => stt,
    (r) => _row(r, 'cleanup_cycle_1')['reference_generation_ms'] = 120.0,
    'Speech cancellation lead or reference generation differs at cleanup_cycle_1',
  );

  test('valid pack, backend, measured and skipped memory combinations', () {
    expect(verify(stt, bundle: _bundle), isEmpty);
    expect(verify(tts, pack: 'tts'), isEmpty);
    expect(verify(asr, pack: 'litert-asr'), isEmpty);
    expect(verify(android, pack: 'tts'), isEmpty);
    expect(verify(unmeasured, pack: 'litert-asr'), isEmpty);
    expect(confirmation['bounds']['cleanup_cycles'], 16);
    expect(verify(confirmation, bundle: _bundle), isEmpty);
  });

  test('lock identity is canonical across JSON member order', () {
    final copy = _copy(stt);
    copy['model_lock'] = Json.fromEntries(
      (copy['model_lock'] as Json).entries.toList().reversed,
    );
    expect(verify(copy, bundle: _bundle), isEmpty);
  });

  void rejected(String name, void Function(Json) edit, {String pack = 'stt'}) {
    test('rejects $name', () {
      final copy = _copy(switch (pack) {
        'tts' => tts,
        'litert-asr' => asr,
        _ => stt,
      });
      edit(copy);
      expect(
        verify(copy, pack: pack, bundle: pack == 'stt' ? _bundle : null),
        isNotEmpty,
      );
    });
  }

  for (final (field, badValue) in <(String, Object?)>[
    ('schema_version', 2),
    ('kind', 'other'),
    ('qualified', true),
    ('pack', 'tts'),
    ('requested_backend', 'cpu'),
    ('os', 'android'),
    ('model_lock', <String, Object?>{}),
    ('model_lock_hash', 'bad'),
    ('expected_checks', 28),
    ('functional_pass', false),
    ('edge_fixture_ids', ['edge_silence']),
    ('checks', 0),
  ]) {
    rejected(field, (r) => r[field] = badValue);
  }

  for (final role in ['model', 'projector']) {
    for (final (key, value) in <(String, Object?)>[
      ('sha256', 'wrong'),
      ('bytes', 1),
      ('verified', false),
      ('source', 'android_staged'),
      ('filename', 'wrong'),
      ('download_ms', 1),
    ]) {
      rejected('$role $key', (r) => r['preparation'][role][key] = value);
    }
  }
  rejected(
    'tokenizer tamper',
    (r) => r['preparation']['tokenizer']['sha256'] = '',
    pack: 'litert-asr',
  );

  for (final (key, value) in <(String, Object?)>[
    ('filename', 'wrong'),
    ('bytes', 1),
    ('sha256', ''),
    ('verified', false),
  ]) {
    rejected('fixture $key', (r) => r['fixture_verification'][key] = value);
  }
  for (final (key, value) in <(String, Object?)>[
    ('id', 'wrong'),
    ('bytes', 1),
    ('sha256', ''),
    ('contract', 'wrong'),
    ('reference_repeats', 1),
  ]) {
    rejected('edge fixture $key', (r) => r['edge_fixtures'][0][key] = value);
  }
  rejected(
    'capability snapshot',
    (r) =>
        _row(r, 'A01.stt_capabilities')['snapshots']['loaded']['isSupported'] =
            false,
  );

  test('rejects each missing check, a duplicate, an extra, or a reorder', () {
    final original = (stt['checks'] as List).cast<Json>();
    for (var i = 0; i < original.length; i++) {
      final copy = _copy(stt);
      (copy['checks'] as List).removeAt(i);
      expect(verify(copy), isNotEmpty, reason: original[i]['id'] as String);
    }
    final duplicate = _copy(stt);
    duplicate['checks'][1] = duplicate['checks'][0];
    expect(verify(duplicate), isNotEmpty);
    final extra = _copy(stt);
    (extra['checks'] as List).add({'id': 'extra', 'status': 'PASS'});
    expect(verify(extra), isNotEmpty);
    final reordered = _copy(stt);
    (reordered['checks'] as List).insert(
      0,
      (reordered['checks'] as List).removeAt(1),
    );
    expect(verify(reordered), isNotEmpty);
  });

  for (final status in ['FAIL', 'NOT_RUN', 'SKIP']) {
    rejected(
      'generate status $status',
      (r) => _row(r, 'generate')['status'] = status,
    );
  }
  rejected(
    'memory skip without reason',
    (r) => _row(r, 'peak_memory_bound')['status'] = 'SKIP',
  );
  rejected('forged confirmation', (r) => r['bounds']['cleanup_cycles'] = 16);
  test('rejects full confirmation run without a triggering slope', () {
    final copy = _copy(confirmation);
    final row = _row(copy, 'leak_slope_bound');
    row['window_footprint_bytes'] = List.filled(speechCleanupCycles, 4 << 30);
    row['slope_bytes_per_cycle'] = 0;
    row['cycle_growth_bytes'] = List.filled(speechLeakWindowCycles, 0);
    copy['bounds']['leak_slope']['slope_bytes_per_cycle'] = 0;
    copy['bounds']['leak_slope']['cycle_growth_bytes'] = List.filled(
      speechLeakWindowCycles,
      0,
    );
    expect(verify(copy), isNotEmpty);
  });
  for (final id in [
    'generate',
    'bytes_input',
    'after_cancel',
    'after_invalid',
    'reload',
    'cleanup_cycle_1',
    'edge_stereo_44100',
    'edge_long_boundary',
  ]) {
    rejected(
      'wrong transcript in $id with zero WER',
      (r) => _row(r, id)['transcript'] = 'wrong',
    );
  }
  rejected('forged WER', (r) => _row(r, 'generate')['wer'] = 1);
  rejected(
    'silence rejection message',
    (r) => _row(r, 'edge_silence')['message'] = 'other',
  );
  rejected(
    'truncated RIFF rejection type',
    (r) => _row(r, 'edge_truncated_riff')['rejected_with'] = 'StateError',
  );
  for (final id in [
    'max_output_tokens_truncation',
    'context_size_truncation',
  ]) {
    rejected('$id limit', (r) => _row(r, id)['truncated_limit'] = 'runtime');
    rejected('$id prefix', (r) => _row(r, id)['partial_transcript'] = 'wrong');
    rejected(
      '$id recovery',
      (r) => _row(r, id)['after_truncation']['transcript'] = 'wrong',
    );
  }
  for (final (key, value) in <(String, Object?)>[
    ('sample_rate_hz', 8000),
    ('channels', 2),
    ('samples', 0),
    ('audio_seconds', 0),
    ('truncated', true),
    ('listening_check', 'PASS'),
    ('intelligibility', 'VERIFIED'),
  ]) {
    rejected('TTS $key', (r) => _row(r, 'generate')[key] = value, pack: 'tts');
  }
  for (final (key, value) in <(String, Object?)>[
    ('in_flight', false),
    ('frames_before_teardown', 0),
    ('completion_state', 'completed'),
    ('final_events', 1),
    ('teardown_latency_ms', 501),
  ]) {
    rejected(
      'TTS unload $key',
      (r) => _row(r, 'unload_during_synthesis')[key] = value,
      pack: 'tts',
    );
  }
  rejected(
    'TTS dispose recovery',
    (r) => _row(r, 'dispose_during_synthesis')['after_teardown']['truncated'] =
        true,
    pack: 'tts',
  );
  rejected(
    'TTS decode latency',
    (r) => _row(r, 'decode_cancel')['cancel_latency_ms'] = 400,
    pack: 'tts',
  );
  rejected(
    'TTS decode saved time',
    (r) => _row(r, 'decode_cancel')['saved_ms'] = 0,
    pack: 'tts',
  );

  for (final (id, field, value) in <(String, String, Object?)>[
    ('cancel', 'cancelled', false),
    ('cancel', 'cancel_in_flight', false),
    ('cancel_immediate', 'cancel_immediate', false),
    ('cleanup_cycle_1', 'cancel_immediate', null),
    ('cleanup_cycle_1', 'immediate_cancelled', false),
    ('cleanup_cycle_1', 'cancelled', false),
    ('cleanup_cycle_1', 'cancel_in_flight', false),
    ('cleanup_cycle_1', 'cancel_latency_ms', -1),
    ('cleanup_cycle_1', 'immediate_cancel_latency_ms', 501),
    ('cancel_latency_bound', 'worst_ms', 501),
    ('peak_memory_bound', 'peak_footprint_growth', 1.11),
    ('leak_slope_bound', 'slope_bytes_per_cycle', 8 << 20),
  ]) {
    rejected('$id $field', (r) => _row(r, id)[field] = value);
  }
  rejected(
    'stale report evidence',
    (r) => _row(r, 'cleanup_cycle_1').remove('immediate_cancelled'),
  );
  rejected(
    'missing cancellation sample',
    (r) => (r['bounds']['cancel_latency_ms']['samples'] as List).removeLast(),
  );
  rejected(
    'mismatched cancellation sample',
    (r) => r['bounds']['immediate_cancel_latency_ms']['samples'][0] = 0,
  );
  rejected(
    'peak raw sample',
    (r) =>
        _row(r, 'peak_memory_bound')['samples'][8]['footprint_bytes'] = 8 << 30,
  );
  rejected(
    'leak raw sample',
    (r) => _row(r, 'leak_slope_bound')['window_footprint_bytes'][6] = 8 << 30,
  );
  rejected(
    'interrupt raw sample',
    (r) =>
        (_row(r, 'interrupt_memory_bound')['samples'] as List)
                .last['footprint_bytes'] =
            8 << 30,
    pack: 'tts',
  );

  for (final key in [
    'source_commit',
    'source_dirty',
    'hook_sha256',
    'native_tag',
    'litert_tag',
    'bridge_tag',
    'profile',
    'platform',
    'os',
  ]) {
    rejected(
      'environment $key',
      (r) => r['environment'][key] = key == 'source_dirty' ? true : 'wrong',
    );
  }
  test('rejects dirty and incomplete expected bundle', () {
    expect(verify(stt, bundle: {..._bundle, 'source_dirty': true}), isNotEmpty);
    expect(verify(stt, bundle: {..._bundle}..remove('native_tag')), isNotEmpty);
  });

  test('rejects coherent peak growth summary with mismatching samples', () {
    final copy = _copy(stt);
    _row(copy, 'peak_memory_bound')['peak_footprint_growth'] = 1.09;
    copy['bounds']['peak_footprint_bytes']['growth'] = 1.09;
    expect(verify(copy), contains(contains('footprint ratio')));
  });

  test('binds an otherwise valid report to the expected backend', () {
    expect(
      verifySpeechReport(
        stt,
        lock: _lock('stt'),
        expectedBackend: 'cpu',
        fixtureBytes: fixture,
      ),
      contains(contains('backend or OS')),
    );
  });

  test('rejects absent or altered host fixture', () {
    expect(
      verifySpeechReport(stt, lock: _lock('stt')),
      contains(contains('Host speech fixture')),
    );
    final corrupted = Uint8List.fromList(fixture)..[100] ^= 1;
    expect(
      verifySpeechReport(stt, lock: _lock('stt'), fixtureBytes: corrupted),
      contains(contains('Host speech fixture')),
    );
  });

  test(
    'old capability evidence stays readable but whole report requires rerun',
    () {
      final copy = _copy(stt);
      _row(copy, 'cleanup_cycle_1').remove('immediate_cancelled');
      expect(verifySpeechCapabilityJournal(copy, lock: _lock('stt')), isEmpty);
      expect(verify(copy), contains(contains('must be rerun')));
    },
  );

  test('accepts Android staged model and projector with zero download', () {
    expect(
      verifySpeechReport(
        android,
        lock: _lock('tts'),
        expectedBackend: 'cpu',
        expectedStagedSource: 'android_staged',
      ),
      isEmpty,
    );
    final copy = _copy(android);
    copy['preparation']['projector']['download_ms'] = 10;
    expect(
      verifySpeechReport(
        copy,
        lock: _lock('tts'),
        expectedBackend: 'cpu',
        expectedStagedSource: 'android_staged',
      ),
      contains(contains('Prepared projector')),
    );
  });

  test('refuses Android Vulkan TTS (#322)', () {
    final copy = _copy(android);
    copy['requested_backend'] = 'vulkan';
    final capability = _row(copy, 'A02.tts_capabilities');
    capability['backend'] = 'vulkan';
    capability['engine_backend_name'] = 'Vulkan';
    capability['snapshots']['loaded']['backendName'] = 'Vulkan';
    copy['runtime_observations']['backend_name'] = 'Vulkan';
    copy['runtime_observations']['resolved_gpu_layers'] = 99;
    expect(verify(copy, pack: 'tts'), contains(contains('#322')));
  });
}
