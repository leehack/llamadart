import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/speech_report_schema.dart';
import 'package:llamadart_validation/src/speech_runner.dart';
import 'package:test/test.dart';

import 'speech_runner_test.dart' show FakeSpeech, FakeSpeechEngine;
import 'support/speech_report_fields.dart';

Map<String, Object?> copy(Map<String, Object?> value) =>
    jsonDecode(jsonEncode(value)) as Map<String, Object?>;

/// Genuine capability evidence of [pack], as the runner records it.
Map<String, Object?> evidence(String pack, {String backend = 'cpu'}) {
  final caseId = speechCapabilityCaseForPack[pack]!;
  final engineName = speechLoadedBackendNames[backend] ?? 'Vulkan0';
  return copy({
    'id': caseId,
    'catalog_version': speechCapabilityCatalogVersion,
    'pack': pack,
    'backend': backend,
    'fields': caseId == 'A01.stt_capabilities'
        ? sttCapabilityFields
        : ttsCapabilityFields,
    if (pack != 'litert-asr') 'engine_backend_name': engineName,
    'snapshots': {
      for (final MapEntry(:key, :value)
          in speechCapabilityExpectations[pack]!.entries)
        key: {
          for (final MapEntry(key: field, value: expected) in value.entries)
            field: expected == speechEngineBackendName ? engineName : expected,
        },
    },
  });
}

/// The decoded `assets/speech/` lock of [pack].
Map<String, Object?> lockOf(String pack) =>
    jsonDecode(File('assets/speech/$pack.json').readAsStringSync())
        as Map<String, Object?>;

/// [report] inside the envelope the speech CLI of [pack] writes on [backend].
Map<String, Object?> journal(
  Map<String, Object?> report,
  String pack, {
  String backend = 'cpu',
}) {
  final lock = lockOf(pack);
  return copy({
    ...report,
    'pack': pack,
    pack == 'litert-asr' ? 'backend' : 'requested_backend': backend,
    'model_lock': lock,
    'model_lock_hash': jsonHash(lock),
    'preparation': {
      for (final name in speechLockedArtifacts[pack]!)
        name: {
          'sha256': (lock[name]! as Map)['sha256'],
          'bytes': (lock[name]! as Map)['bytes'],
          'verified': true,
        },
    },
    if (pack != 'litert-asr')
      'runtime_observations': {
        'backend_name': speechLoadedBackendNames[backend] ?? 'Vulkan0',
        'resolved_gpu_layers': backend == 'cpu' ? 0 : 99,
      },
  });
}

/// A recorded journal of [pack] on [backend] from the runner.
Future<Map<String, Object?>> recordedJournal(
  String pack, {
  String backend = 'cpu',
}) async => journal(
  await runSpeechValidation(
    CapabilitySpeech(
      pack,
      evidence(pack, backend: backend),
      capabilityBackend: backend,
    ),
    checkCapabilities: true,
    footprintBytes: () => 1,
  ),
  pack,
  backend: backend,
);

/// A valid JSON value of the same type as [value] that differs from it.
Object? wellFormedWrong(Object? value) => switch (value) {
  bool() => !value,
  int() => value + 1,
  String() => '${value}x',
  List() when value.isEmpty => ['wav'],
  List() => value.sublist(1),
  null => 'unexpected',
  _ => throw ArgumentError('$value'),
};

/// A value of another JSON type than [value].
Object? malformed(Object? value) => value is String ? 1 : '$value';

/// A capability recognizer whose snapshot is [loaded] until disposed.
class SnapshotRecognizer implements SpeechToTextEngine {
  SnapshotRecognizer(this.loaded);
  final SpeechToTextCapabilities loaded;
  var disposals = 0;
  @override
  bool get isDisposed => disposals > 0;
  @override
  Future<void> dispose() async => disposals++;
  @override
  Future<SpeechToTextCapabilities> get capabilities async => isDisposed
      ? const SpeechToTextCapabilities(
          isSupported: false,
          unsupportedReason: 'The SpeechToTextEngine is disposed.',
        )
      : loaded;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A fake speech adapter that reports [snapshots] as its capabilities.
class CapabilitySpeech extends FakeSpeech implements SpeechCapabilityAdapter {
  CapabilitySpeech(
    this.capabilityPack,
    this.capabilities, {
    this.capabilityBackend = 'cpu',
  });
  @override
  final String capabilityPack;
  @override
  final String capabilityBackend;
  final Map<String, Object?> capabilities;
  @override
  Future<Map<String, Object?>> executeCapabilities() async {
    calls.add('capabilities');
    final recorded = copy(capabilities);
    return {
      if (recorded.containsKey('engine_backend_name'))
        'engine_backend_name': recorded['engine_backend_name'],
      'snapshots': recorded['snapshots'],
    };
  }
}

const loadedStt = SpeechToTextCapabilities(
  isSupported: true,
  backendName: 'CPU',
  implementation: SpeechToTextImplementation.multimodalPromptAdapter,
  inputKinds: {SpeechAudioInputKind.file, SpeechAudioInputKind.encodedBytes},
  encodedAudioFormats: {'wav', 'mp3', 'flac'},
  streamingInputUnsupportedReason:
      'The Qwen3-ASR prompt adapter accepts complete encoded audio only. '
      'Use Qwen3WindowedAsrAdapter for opt-in windowed live PCM on '
      'Qwen3-ASR, or LlamaCppLiveAsrAdapter / LiteRtLmAsrAdapter for '
      'stateful incremental PCM streaming.',
  supportsCancellation: true,
  maxConcurrentTasks: 1,
);

const loadedTts = TextToSpeechCapabilities(
  isSupported: true,
  backendName: 'CPU',
  implementation: TextToSpeechImplementation.nativeAudioGeneration,
  sampleRateHz: 24000,
  channelCount: 1,
  speakerReferenceInputKinds: {
    SpeechAudioInputKind.file,
    SpeechAudioInputKind.encodedBytes,
  },
  supportsLanguage: true,
  supportedLanguages: {
    'zh',
    'en',
    'ja',
    'ko',
    'de',
    'fr',
    'ru',
    'pt',
    'es',
    'it',
  },
  supportsSpeakerReference: true,
  supportsIncrementalAudio: true,
  supportsCancellation: true,
  maxConcurrentTasks: 1,
);

void main() {
  test('the catalog declares both cases for the speech pack only', () {
    expect(
      [for (final definition in speechCapabilityCases) definition.id],
      ['A01.stt_capabilities', 'A02.tts_capabilities'],
    );
    for (final definition in speechCapabilityCases) {
      expect(definition.features, ['speech_capabilities']);
      expect(definition.fixtures, ['speech_capabilities']);
      expect(definition.implemented, isTrue);
    }
    expect(speechCapabilityCaseForPack, {
      'stt': 'A01.stt_capabilities',
      'voxtral-stt': 'A01.stt_capabilities',
      'granite-speech-stt': 'A01.stt_capabilities',
      'nemotron-omni-stt': 'A01.stt_capabilities',
      'litert-asr': 'A01.stt_capabilities',
      'tts': 'A02.tts_capabilities',
    });
    expect(
      speechCapabilityExpectations.keys,
      unorderedEquals([
        'stt',
        'voxtral-stt',
        'granite-speech-stt',
        'nemotron-omni-stt',
        'litert-asr',
        'tts',
      ]),
    );
    expect(speechCapabilityExpectations['stt']!.keys, [
      'unloaded',
      'loaded',
      'disposed',
    ]);
    expect(speechCapabilityExpectations['litert-asr']!.keys, [
      'loaded',
      'disposed',
    ]);
    expect(speechCapabilityExpectations['tts']!.keys, [
      'unloaded',
      'loaded',
      'disposed',
    ]);
    expect(sttCapabilityFields, hasLength(20));
    expect(ttsCapabilityFields, hasLength(17));
    for (final MapEntry(key: pack, value: snapshots)
        in speechCapabilityExpectations.entries) {
      final fields = pack == 'tts' ? ttsCapabilityFields : sttCapabilityFields;
      for (final snapshot in snapshots.values) {
        expect(snapshot.keys, unorderedEquals(fields), reason: pack);
      }
    }
    expect(speechLoadedBackendNames, {'cpu': 'CPU', 'metal': 'Metal'});
  });

  test('snapshots record every member of the public capability types', () {
    expect(
      sttCapabilitySnapshot(loadedStt),
      speechCapabilityExpectations['stt']!['loaded']!.map(
        (key, value) =>
            MapEntry(key, value == speechEngineBackendName ? 'CPU' : value),
      ),
    );
    expect(
      ttsCapabilitySnapshot(loadedTts),
      speechCapabilityExpectations['tts']!['loaded']!.map(
        (key, value) =>
            MapEntry(key, value == speechEngineBackendName ? 'CPU' : value),
      ),
    );
    const base = SpeechToTextCapabilities(isSupported: false);
    final baseline = sttCapabilitySnapshot(base);
    expect(baseline.keys, sttCapabilityFields);
    for (final (changed, capabilities) in [
      (['isSupported'], const SpeechToTextCapabilities(isSupported: true)),
      (
        ['unsupportedReason'],
        const SpeechToTextCapabilities(
          isSupported: false,
          unsupportedReason: 'r',
        ),
      ),
      (
        ['backendName'],
        const SpeechToTextCapabilities(isSupported: false, backendName: 'b'),
      ),
      (
        ['implementation'],
        const SpeechToTextCapabilities(
          isSupported: false,
          implementation: SpeechToTextImplementation.dedicatedBackend,
        ),
      ),
      (
        ['inputKinds'],
        const SpeechToTextCapabilities(
          isSupported: false,
          inputKinds: {SpeechAudioInputKind.pcmFloat32},
        ),
      ),
      (
        ['encodedAudioFormats'],
        const SpeechToTextCapabilities(
          isSupported: false,
          encodedAudioFormats: {'wav'},
        ),
      ),
      (
        ['supportsPartialResults'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsPartialResults: true,
        ),
      ),
      (
        ['supportsStreamingInput'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsStreamingInput: true,
        ),
      ),
      (
        ['streamingInputUnsupportedReason'],
        const SpeechToTextCapabilities(
          isSupported: false,
          streamingInputUnsupportedReason: 's',
        ),
      ),
      (
        ['supportsSegmentTimestamps', 'supportsTimestamps'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsSegmentTimestamps: true,
        ),
      ),
      (
        ['supportsWordTimestamps', 'supportsTimestamps'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsWordTimestamps: true,
        ),
      ),
      (
        ['supportsConfidence'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsConfidence: true,
        ),
      ),
      (
        ['supportsSpeakerDiarization'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsSpeakerDiarization: true,
        ),
      ),
      (
        ['supportsLanguageDetection'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsLanguageDetection: true,
        ),
      ),
      (
        ['supportsLanguageHints'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsLanguageHints: true,
        ),
      ),
      (
        ['supportsCancellation'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsCancellation: true,
        ),
      ),
      (
        ['supportsOutputBackpressure'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsOutputBackpressure: true,
        ),
      ),
      (
        ['supportsInputBackpressure'],
        const SpeechToTextCapabilities(
          isSupported: false,
          supportsInputBackpressure: true,
        ),
      ),
      (
        ['maxConcurrentTasks'],
        const SpeechToTextCapabilities(
          isSupported: false,
          maxConcurrentTasks: 2,
        ),
      ),
    ]) {
      final snapshot = sttCapabilitySnapshot(capabilities);
      expect(
        [
          for (final field in sttCapabilityFields)
            if (jsonEncode(snapshot[field]) != jsonEncode(baseline[field]))
              field,
        ],
        unorderedEquals(changed),
        reason: '$changed',
      );
    }
    const ttsBase = TextToSpeechCapabilities(isSupported: false);
    final ttsBaseline = ttsCapabilitySnapshot(ttsBase);
    expect(ttsBaseline.keys, ttsCapabilityFields);
    for (final (field, capabilities) in [
      ('isSupported', const TextToSpeechCapabilities(isSupported: true)),
      (
        'unsupportedReason',
        const TextToSpeechCapabilities(
          isSupported: false,
          unsupportedReason: 'r',
        ),
      ),
      (
        'backendName',
        const TextToSpeechCapabilities(isSupported: false, backendName: 'b'),
      ),
      (
        'implementation',
        const TextToSpeechCapabilities(
          isSupported: false,
          implementation: TextToSpeechImplementation.webAudioGeneration,
        ),
      ),
      (
        'sampleRateHz',
        const TextToSpeechCapabilities(isSupported: false, sampleRateHz: 1),
      ),
      (
        'channelCount',
        const TextToSpeechCapabilities(isSupported: false, channelCount: 1),
      ),
      (
        'speakerReferenceInputKinds',
        const TextToSpeechCapabilities(
          isSupported: false,
          speakerReferenceInputKinds: {SpeechAudioInputKind.file},
        ),
      ),
      (
        'supportsLanguage',
        const TextToSpeechCapabilities(
          isSupported: false,
          supportsLanguage: true,
        ),
      ),
      (
        'supportedLanguages',
        const TextToSpeechCapabilities(
          isSupported: false,
          supportedLanguages: {'en'},
        ),
      ),
      (
        'supportsSpeakerReference',
        const TextToSpeechCapabilities(
          isSupported: false,
          supportsSpeakerReference: true,
        ),
      ),
      (
        'supportsVoice',
        const TextToSpeechCapabilities(isSupported: false, supportsVoice: true),
      ),
      (
        'voices',
        const TextToSpeechCapabilities(isSupported: false, voices: ['a']),
      ),
      (
        'supportsIncrementalAudio',
        const TextToSpeechCapabilities(
          isSupported: false,
          supportsIncrementalAudio: true,
        ),
      ),
      (
        'incrementalAudioUnsupportedReason',
        const TextToSpeechCapabilities(
          isSupported: false,
          incrementalAudioUnsupportedReason: 'i',
        ),
      ),
      (
        'supportsCancellation',
        const TextToSpeechCapabilities(
          isSupported: false,
          supportsCancellation: true,
        ),
      ),
      (
        'supportsOutputBackpressure',
        const TextToSpeechCapabilities(
          isSupported: false,
          supportsOutputBackpressure: true,
        ),
      ),
      (
        'maxConcurrentTasks',
        const TextToSpeechCapabilities(
          isSupported: false,
          maxConcurrentTasks: 2,
        ),
      ),
    ]) {
      final snapshot = ttsCapabilitySnapshot(capabilities);
      expect(
        [
          for (final name in ttsCapabilityFields)
            if (jsonEncode(snapshot[name]) != jsonEncode(ttsBaseline[name]))
              name,
        ],
        [field],
      );
    }
    expect(
      ttsCapabilitySnapshot(
        const TextToSpeechCapabilities(isSupported: true, voices: ['b', 'a']),
      )['voices'],
      ['b', 'a'],
    );
  });

  test('genuine evidence of every pack and pinned backend passes', () {
    for (final pack in speechCapabilityCaseForPack.keys) {
      for (final backend
          in pack == 'litert-asr' ? ['cpu'] : ['cpu', 'metal', 'vulkan']) {
        expect(
          speechCapabilityProblems(
            evidence(pack, backend: backend),
            pack: pack,
            backend: backend,
          ),
          isEmpty,
          reason: '$pack $backend',
        );
      }
    }
  });

  test('every recorded field rejects forged receipts', () {
    for (final pack in speechCapabilityCaseForPack.keys) {
      final genuine = evidence(pack);
      final snapshots = genuine['snapshots']! as Map<String, Object?>;
      for (final MapEntry(key: name, value: raw) in snapshots.entries) {
        final snapshot = raw! as Map<String, Object?>;
        for (final field in snapshot.keys) {
          final others = <Object?>[
            for (final otherPack in speechCapabilityExpectations.keys)
              for (final other
                  in (evidence(otherPack)['snapshots']! as Map).values)
                if ((other as Map).containsKey(field) &&
                    jsonEncode(other[field]) != jsonEncode(snapshot[field]))
                  other[field],
          ];
          for (final (label, forged) in [
            ('wrong', wellFormedWrong(snapshot[field])),
            ('malformed', malformed(snapshot[field])),
            if (others.isNotEmpty) ('other profile', others.first),
          ]) {
            final receipt = copy(genuine);
            ((receipt['snapshots']! as Map)[name] as Map)[field] = forged;
            expect(
              speechCapabilityProblems(receipt, pack: pack, backend: 'cpu'),
              contains('$name.$field differs'),
              reason: '$pack $name $field $label',
            );
          }
          final missing = copy(genuine);
          ((missing['snapshots']! as Map)[name] as Map).remove(field);
          expect(
            speechCapabilityProblems(missing, pack: pack, backend: 'cpu'),
            contains('$name snapshot fields differ'),
            reason: '$pack $name $field missing',
          );
        }
      }
    }
  });

  test('forged envelopes, snapshots and backend names fail', () {
    void rejects(
      String pack,
      void Function(Map<String, Object?>) change,
      String problem, {
      String backend = 'cpu',
    }) {
      final receipt = evidence(pack, backend: backend);
      change(receipt);
      expect(
        speechCapabilityProblems(receipt, pack: pack, backend: backend),
        contains(problem),
        reason: problem,
      );
    }

    rejects(
      'stt',
      (e) => e['id'] = 'A02.tts_capabilities',
      'Wrong capability case',
    );
    rejects(
      'stt',
      (e) => e['catalog_version'] = 2,
      'Wrong speech capability catalog version',
    );
    rejects(
      'stt',
      (e) => e.remove('catalog_version'),
      'Wrong speech capability catalog version',
    );
    rejects(
      'stt',
      (e) => e['pack'] = 'litert-asr',
      'Capability evidence names another pack or backend',
    );
    rejects(
      'stt',
      (e) => e['backend'] = 'metal',
      'Capability evidence names another pack or backend',
    );
    rejects(
      'tts',
      (e) => e['fields'] = sttCapabilityFields,
      'Capability field inventory differs',
    );
    rejects(
      'stt',
      (e) => (e['fields']! as List).removeLast(),
      'Capability field inventory differs',
    );
    rejects(
      'stt',
      (e) => e['engine_backend_name'] = 'Metal',
      'Engine backend name is missing or unpinned',
    );
    rejects(
      'stt',
      (e) => e.remove('engine_backend_name'),
      'Engine backend name is missing or unpinned',
    );
    rejects(
      'tts',
      (e) => e['engine_backend_name'] = '',
      'Engine backend name is missing or unpinned',
      backend: 'vulkan',
    );
    rejects(
      'litert-asr',
      (e) => e['engine_backend_name'] = 'CPU',
      'Dedicated recognizer records an engine backend name',
    );
    rejects(
      'stt',
      (e) => (e['snapshots']! as Map).remove('unloaded'),
      'Capability snapshots differ',
    );
    rejects(
      'litert-asr',
      (e) => (e['snapshots']! as Map)['unloaded'] = {},
      'Capability snapshots differ',
    );
    rejects(
      'tts',
      (e) => e['snapshots'] = 'loaded',
      'Capability snapshots differ',
    );
    rejects(
      'tts',
      (e) => (e['snapshots']! as Map)['loaded'] = 'x',
      'loaded snapshot fields differ',
    );
    rejects(
      'tts',
      (e) => ((e['snapshots']! as Map)['loaded'] as Map)['extra'] = 1,
      'loaded snapshot fields differ',
    );
    // An unpinned backend must match the name the engine reports.
    rejects(
      'tts',
      (e) => ((e['snapshots']! as Map)['loaded'] as Map)['backendName'] = 'CPU',
      'loaded.backendName differs',
      backend: 'vulkan',
    );
    expect(
      speechCapabilityProblems(evidence('stt'), pack: 'voice', backend: 'cpu'),
      ['Unknown speech pack'],
    );
  });

  test(
    'the runner records the case after load and fails forged ones',
    () async {
      final adapter = CapabilitySpeech('tts', evidence('tts'));
      final report = await runSpeechValidation(
        adapter,
        checkCapabilities: true,
        footprintBytes: () => 1,
      );
      expect(report['functional_pass'], isTrue);
      expect(report['expected_checks'], speechLifecycleCheckCount + 1);
      final checks = (report['checks']! as List).cast<Map>();
      expect(checks[0]['id'], 'load');
      expect(checks[1]['id'], 'A02.tts_capabilities');
      expect(checks[1]['status'], 'PASS');
      expect(checks[1]['problems'], isEmpty);
      expect(adapter.calls.take(3), ['load', 'capabilities', 'execute']);
      expect(
        verifySpeechCapabilityJournal(
          journal(report, 'tts'),
          lock: lockOf('tts'),
        ),
        isEmpty,
      );

      final forged = evidence('stt');
      ((forged['snapshots']! as Map)['loaded']
              as Map)['supportsStreamingInput'] =
          true;
      final failed = await runSpeechValidation(
        CapabilitySpeech('stt', forged),
        checkCapabilities: true,
        footprintBytes: () => 1,
      );
      expect(failed['functional_pass'], isFalse);
      final check = (failed['checks']! as List).cast<Map>().singleWhere(
        (entry) => entry['id'] == 'A01.stt_capabilities',
      );
      expect(check['status'], 'FAIL');
      expect(check['problems'], ['loaded.supportsStreamingInput differs']);

      final plain = await runSpeechValidation(
        CapabilitySpeech('tts', evidence('tts')),
        footprintBytes: () => 1,
      );
      expect(plain['expected_checks'], speechLifecycleCheckCount);
      expect(
        (plain['checks']! as List).cast<Map>().map((entry) => entry['id']),
        isNot(contains('A02.tts_capabilities')),
      );
      expect(
        () => runSpeechValidation(FakeSpeech(), checkCapabilities: true),
        throwsArgumentError,
      );
      expect(
        () => runSpeechValidation(
          CapabilitySpeech('voice', evidence('tts')),
          checkCapabilities: true,
        ),
        throwsArgumentError,
      );
      final unloadable = CapabilitySpeech('tts', evidence('tts'))
        ..failLoad = true;
      final notLoaded = await runSpeechValidation(
        unloadable,
        checkCapabilities: true,
        footprintBytes: () => 1,
      );
      expect(notLoaded['functional_pass'], isFalse);
      expect(unloadable.calls, isNot(contains('capabilities')));
    },
  );

  test('the pack contracts pin backends and locked artifacts', () {
    expect(speechCapabilityBackends, {
      'stt': ['cpu', 'metal', 'vulkan', 'cuda', 'opencl'],
      'voxtral-stt': ['cpu', 'metal', 'vulkan', 'cuda', 'opencl'],
      'granite-speech-stt': ['cpu', 'metal', 'vulkan', 'cuda', 'opencl'],
      'nemotron-omni-stt': ['cpu', 'metal', 'vulkan', 'cuda', 'opencl'],
      'tts': ['cpu', 'metal', 'vulkan', 'cuda', 'opencl'],
      'litert-asr': ['cpu'],
    });
    expect(speechLockedArtifacts, {
      'stt': ['model', 'projector'],
      'voxtral-stt': ['model', 'projector'],
      'granite-speech-stt': ['model', 'projector'],
      'nemotron-omni-stt': ['model', 'projector'],
      'tts': ['model', 'projector'],
      'litert-asr': ['model', 'tokenizer'],
    });
    for (final pack in speechCapabilityCaseForPack.keys) {
      final lock = lockOf(pack);
      expect(lock['pack'], pack);
      for (final name in speechLockedArtifacts[pack]!) {
        expect((lock[name]! as Map)['sha256'], matches(r'^[0-9a-f]{64}$'));
      }
    }
    expect(lockOf('litert-asr')['backend'], 'cpu');
  });

  test('the Nemotron Omni pack selects its text-first adapter', () {
    final adapter = ggufSpeechTranscriptionAdapters['nemotron-omni-stt'];
    expect(adapter, isNotNull);
    expect(adapter!.name, 'Nemotron Omni');
    expect(adapter.supportsContextPrompt, isFalse);
    expect(
      adapter.promptFor(
        const SpeechToTextRequest(audio: SpeechAudioFileInput('jfk.wav')),
      ),
      'Transcribe this audio.',
    );
    expect(adapter.parseTranscript(' transcript\n').text, 'transcript');
  });

  test(
    'journal re-verification rejects tampered capability verdicts',
    () async {
      final report = await recordedJournal('stt');
      final lock = lockOf('stt');
      expect(verifySpeechCapabilityJournal(report, lock: lock), isEmpty);
      for (final backend in ['metal', 'vulkan']) {
        expect(
          verifySpeechCapabilityJournal(
            await recordedJournal('tts', backend: backend),
            lock: lockOf('tts'),
          ),
          isEmpty,
          reason: backend,
        );
      }
      Map<String, Object?> caseOf(Map<String, Object?> journal) =>
          (journal['checks']! as List).cast<Map<String, Object?>>().singleWhere(
            (entry) => entry['id'] == 'A01.stt_capabilities',
          );
      for (final (label, change)
          in <(String, void Function(Map<String, Object?>))>[
            ('status', (journal) => caseOf(journal)['status'] = 'FAIL'),
            (
              'predicate',
              (journal) => caseOf(journal)['predicate_passed'] = false,
            ),
            ('problems', (journal) => caseOf(journal)['problems'] = ['x']),
            (
              'field',
              (journal) =>
                  ((caseOf(journal)['snapshots']! as Map)['disposed']
                          as Map)['unsupportedReason'] =
                      null,
            ),
            (
              'missing case',
              (journal) => (journal['checks']! as List).remove(caseOf(journal)),
            ),
            (
              'duplicate case',
              (journal) =>
                  (journal['checks']! as List).add(copy(caseOf(journal))),
            ),
            ('other pack', (journal) => journal['pack'] = 'tts'),
            (
              'other backend',
              (journal) => journal['requested_backend'] = 'metal',
            ),
            ('no pack', (journal) => journal.remove('pack')),
          ]) {
        final tampered = copy(report);
        change(tampered);
        expect(
          verifySpeechCapabilityJournal(tampered, lock: lock),
          isNotEmpty,
          reason: label,
        );
      }

      void rejects(
        Map<String, Object?> genuine,
        void Function(Map<String, Object?>) change,
        String problem, {
        Map<String, Object?>? lock,
      }) {
        final tampered = copy(genuine);
        change(tampered);
        expect(
          verifySpeechCapabilityJournal(
            tampered,
            lock: lock ?? lockOf('${genuine['pack']}'),
          ),
          contains(problem),
          reason: problem,
        );
      }

      // The journal must carry its own pack's lock.
      final tts = await recordedJournal('tts');
      rejects(
        report,
        (journal) => journal
          ..['model_lock'] = tts['model_lock']
          ..['model_lock_hash'] = tts['model_lock_hash'],
        'Speech journal model lock differs',
      );
      rejects(
        report,
        (journal) => journal
          ..remove('model_lock')
          ..remove('model_lock_hash'),
        'Speech journal model lock differs',
      );
      rejects(
        report,
        (journal) => journal['model_lock_hash'] = '0' * 64,
        'Speech journal model lock differs',
      );
      rejects(
        report,
        (journal) => (journal['model_lock']! as Map)['revision'] = 'x',
        'Speech journal model lock differs',
      );
      rejects(
        report,
        (_) {},
        'Speech journal model lock differs',
        lock: lockOf('tts'),
      );
      // An STT journal claiming the TTS lock and preparation consistently.
      rejects(
        report,
        (journal) => journal
          ..['model_lock'] = tts['model_lock']
          ..['model_lock_hash'] = tts['model_lock_hash']
          ..['preparation'] = tts['preparation'],
        'Speech journal model lock differs',
        lock: lockOf('tts'),
      );
      // Each locked artifact must have been prepared and verified.
      for (final name in ['model', 'projector']) {
        for (final (field, forged) in <(String, Object?)>[
          ('sha256', (lockOf('tts')['model']! as Map)['sha256']),
          ('bytes', 1),
          ('verified', false),
        ]) {
          rejects(
            report,
            (journal) =>
                ((journal['preparation']! as Map)[name] as Map)[field] = forged,
            'Prepared $name differs from the lock',
          );
        }
        rejects(
          report,
          (journal) => (journal['preparation']! as Map).remove(name),
          'Prepared $name differs from the lock',
        );
      }
      rejects(
        report,
        (journal) => journal.remove('preparation'),
        'Prepared model differs from the lock',
      );
      // The runtime must have observed the backend the case reports.
      final metal = await recordedJournal('stt', backend: 'metal');
      rejects(report, (journal) {
        journal['requested_backend'] = 'metal';
        caseOf(journal).addAll(copy(caseOf(metal)));
      }, 'Runtime observation differs from the engine backend');
      rejects(
        report,
        (journal) => journal.remove('runtime_observations'),
        'Runtime observation differs from the engine backend',
      );
      rejects(
        report,
        (journal) =>
            (journal['runtime_observations']! as Map)['resolved_gpu_layers'] =
                99,
        'Runtime observation differs from the engine backend',
      );
      rejects(
        metal,
        (journal) =>
            (journal['runtime_observations']! as Map)['backend_name'] = 'CPU',
        'Runtime observation differs from the engine backend',
      );
      rejects(
        report,
        (journal) => journal['backend'] = 'cpu',
        'Speech backend cpu is not admitted for stt',
      );
      rejects(report, (journal) {
        journal['requested_backend'] = 'webgpu';
        caseOf(journal)['backend'] = 'webgpu';
      }, 'Speech backend webgpu is not admitted for stt');

      // The dedicated CLI records `backend` instead of `requested_backend`,
      // and runs only on its locked CPU backend.
      final dedicated = await recordedJournal('litert-asr');
      expect(
        verifySpeechCapabilityJournal(dedicated, lock: lockOf('litert-asr')),
        isEmpty,
      );
      rejects(dedicated, (journal) {
        journal['backend'] = 'metal';
        (journal['checks']! as List).cast<Map>().singleWhere(
          (entry) => entry['id'] == 'A01.stt_capabilities',
        )['backend'] = 'metal';
      }, 'Speech backend metal is not admitted for litert-asr');
      rejects(
        dedicated,
        (journal) => journal['requested_backend'] = 'cpu',
        'Speech backend cpu is not admitted for litert-asr',
      );
      rejects(
        dedicated,
        (journal) => (journal['preparation']! as Map).remove('tokenizer'),
        'Prepared tokenizer differs from the lock',
      );
      rejects(
        dedicated,
        (journal) => journal
          ..['model_lock'] = report['model_lock']
          ..['model_lock_hash'] = report['model_lock_hash'],
        'Speech journal model lock differs',
      );
    },
  );

  test(
    'the GGUF adapter reads unloaded, loaded and disposed snapshots',
    () async {
      for (final pack in ['stt', 'tts']) {
        final engines = <FakeSpeechEngine>[];
        final adapter = PublicSpeechValidationAdapter(
          model: 'model.gguf',
          projector: 'mmproj.gguf',
          backend: GpuBackend.cpu,
          pack: pack,
          audio: Uint8List.fromList(List.filled(44, 7)),
          audioSeconds: 1,
          reference: 'expected',
          saveAudio: (_) async {},
          createEngine: () {
            final engine = FakeSpeechEngine();
            engines.add(engine);
            return engine;
          },
        );
        expect(adapter.capabilityPack, pack);
        expect(adapter.capabilityBackend, 'cpu');
        await expectLater(adapter.executeCapabilities(), throwsStateError);
        await adapter.load();
        final recorded = await adapter.executeCapabilities();
        expectSpeechReportFields(
          recorded,
          speechCheckFields[speechCapabilityCaseForPack[pack]]!,
        );
        expect(recorded['engine_backend_name'], 'cpu');
        final snapshots = recorded['snapshots']! as Map;
        expect(snapshots.keys, ['unloaded', 'loaded', 'disposed']);
        expect((snapshots['unloaded'] as Map)['isSupported'], isFalse);
        // The fake backend has no Qwen3-TTS projector.
        expect((snapshots['loaded'] as Map)['isSupported'], pack == 'stt');
        expect((snapshots['loaded'] as Map)['backendName'], 'cpu');
        expect(
          (snapshots['disposed'] as Map)['unsupportedReason'],
          pack == 'stt'
              ? 'The SpeechToTextEngine is disposed.'
              : 'The TextToSpeechEngine is disposed.',
        );
        // The unloaded control engine is disposed; the loaded one is kept.
        expect(engines, hasLength(2));
        expect(engines[0].disposals, 0);
        expect(engines[1].disposals, 1);
        // A fake backend named `cpu` is not the pinned CPU backend name.
        expect(
          speechCapabilityProblems(
            {
              'id': speechCapabilityCaseForPack[pack],
              'catalog_version': speechCapabilityCatalogVersion,
              'pack': pack,
              'backend': 'cpu',
              'fields': pack == 'stt'
                  ? sttCapabilityFields
                  : ttsCapabilityFields,
              ...recorded,
            },
            pack: pack,
            backend: 'cpu',
          ),
          contains('Engine backend name is missing or unpinned'),
        );
      }
    },
  );

  test(
    'the dedicated adapter keeps its recognizer and disposes a second',
    () async {
      final recognizers = <SnapshotRecognizer>[];
      final adapter = PublicDedicatedSpeechAdapter(
        model: SpeechToTextModel(
          ModelSource.path('fixture'),
          tokenizer: ModelSource.path('fixture'),
          adapter: const LiteRtLmAsrAdapter(
            LiteRtLmAsrModelPreset.moonshineTiny,
          ),
        ),
        wav: File('assets/speech/jfk.wav').readAsBytesSync(),
        reference: 'expected',
        loadRecognizer: (_) async {
          final recognizer = SnapshotRecognizer(
            const SpeechToTextCapabilities(
              isSupported: true,
              backendName: 'LiteRT-LM ASR CPU',
              implementation: SpeechToTextImplementation.dedicatedBackend,
              inputKinds: {SpeechAudioInputKind.pcmFloat32},
              supportsPartialResults: true,
              supportsStreamingInput: true,
              supportsCancellation: true,
              supportsInputBackpressure: true,
              maxConcurrentTasks: 1,
            ),
          );
          recognizers.add(recognizer);
          return recognizer;
        },
      );
      expect(adapter.capabilityPack, 'litert-asr');
      expect(adapter.capabilityBackend, 'cpu');
      await adapter.load();
      final recorded = await adapter.executeCapabilities();
      expectSpeechReportFields(
        recorded,
        speechCheckFields['A01.stt_capabilities']!,
      );
      expect(recorded.keys, ['snapshots']);
      expect(
        speechCapabilityProblems(
          {
            'id': 'A01.stt_capabilities',
            'catalog_version': speechCapabilityCatalogVersion,
            'pack': 'litert-asr',
            'backend': 'cpu',
            'fields': sttCapabilityFields,
            ...recorded,
          },
          pack: 'litert-asr',
          backend: 'cpu',
        ),
        isEmpty,
      );
      expect(recognizers, hasLength(2));
      expect(recognizers[0].disposals, 0);
      expect(recognizers[1].disposals, greaterThan(0));
      await adapter.dispose();
      expect(recognizers[0].disposals, 1);
    },
  );
}
