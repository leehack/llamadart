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

class _Speech extends FakeSpeech
    implements
        SpeechCapabilityAdapter,
        SpeechEdgeCaseAdapter,
        SpeechSynthesisInterruptAdapter,
        SpeechTranscriptLimitAdapter {
  _Speech(this.capabilityPack, this.capabilityBackend, this.reference);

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
        }
      : {'transcript': reference, 'wer': 0.0, 'predicate_passed': true};

  @override
  Future<Json> execute({
    bool cancel = false,
    bool cancelImmediately = false,
    bool invalid = false,
    bool bytesInput = false,
  }) async => cancel || cancelImmediately || invalid
      ? super.execute(
          cancel: cancel,
          cancelImmediately: cancelImmediately,
          invalid: invalid,
        )
      : speech;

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
  final adapter = _Speech(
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
  return _copy({
    ...report,
    'pack': pack,
    if (pack == 'litert-asr')
      'backend': backend
    else
      'requested_backend': backend,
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
