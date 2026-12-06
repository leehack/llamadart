import 'dart:convert';

import 'package:llamadart/llamadart.dart';

import 'manifest.dart' show jsonHash;
import 'speech_catalog.dart';

List<String> _sortedNames(Iterable<Enum> values) =>
    [for (final value in values) value.name]..sort();

/// Every [sttCapabilityFields] member of [capabilities], with sets sorted.
Map<String, Object?> sttCapabilitySnapshot(
  SpeechToTextCapabilities capabilities,
) => {
  'isSupported': capabilities.isSupported,
  'unsupportedReason': capabilities.unsupportedReason,
  'backendName': capabilities.backendName,
  'implementation': capabilities.implementation.name,
  'inputKinds': _sortedNames(capabilities.inputKinds),
  'encodedAudioFormats': [...capabilities.encodedAudioFormats]..sort(),
  'supportsPartialResults': capabilities.supportsPartialResults,
  'supportsStreamingInput': capabilities.supportsStreamingInput,
  'streamingInputUnsupportedReason':
      capabilities.streamingInputUnsupportedReason,
  'supportsTimestamps': capabilities.supportsTimestamps,
  'supportsSegmentTimestamps': capabilities.supportsSegmentTimestamps,
  'supportsWordTimestamps': capabilities.supportsWordTimestamps,
  'supportsConfidence': capabilities.supportsConfidence,
  'supportsSpeakerDiarization': capabilities.supportsSpeakerDiarization,
  'supportsLanguageDetection': capabilities.supportsLanguageDetection,
  'supportsLanguageHints': capabilities.supportsLanguageHints,
  'supportsCancellation': capabilities.supportsCancellation,
  'supportsOutputBackpressure': capabilities.supportsOutputBackpressure,
  'supportsInputBackpressure': capabilities.supportsInputBackpressure,
  'maxConcurrentTasks': capabilities.maxConcurrentTasks,
};

/// Every [ttsCapabilityFields] member of [capabilities], with sets sorted and
/// voices in model order.
Map<String, Object?> ttsCapabilitySnapshot(
  TextToSpeechCapabilities capabilities,
) => {
  'isSupported': capabilities.isSupported,
  'unsupportedReason': capabilities.unsupportedReason,
  'backendName': capabilities.backendName,
  'implementation': capabilities.implementation.name,
  'sampleRateHz': capabilities.sampleRateHz,
  'channelCount': capabilities.channelCount,
  'speakerReferenceInputKinds': _sortedNames(
    capabilities.speakerReferenceInputKinds,
  ),
  'supportsLanguage': capabilities.supportsLanguage,
  'supportedLanguages': [...capabilities.supportedLanguages]..sort(),
  'supportsSpeakerReference': capabilities.supportsSpeakerReference,
  'supportsVoice': capabilities.supportsVoice,
  'voices': [...capabilities.voices],
  'supportsIncrementalAudio': capabilities.supportsIncrementalAudio,
  'incrementalAudioUnsupportedReason':
      capabilities.incrementalAudioUnsupportedReason,
  'supportsCancellation': capabilities.supportsCancellation,
  'supportsOutputBackpressure': capabilities.supportsOutputBackpressure,
  'maxConcurrentTasks': capabilities.maxConcurrentTasks,
};

bool _sameJson(Object? left, Object? right) =>
    jsonEncode(left) == jsonEncode(right);

/// Problems with one recorded capability case of speech [pack] on
/// [backend]; empty when every field of every snapshot equals
/// [speechCapabilityExpectations]. A loaded GGUF snapshot's backend name is
/// pinned by [speechLoadedBackendNames] and must equal the name the engine
/// reported, recorded as `engine_backend_name`.
List<String> speechCapabilityProblems(
  Map<String, Object?> evidence, {
  required String pack,
  required String backend,
}) {
  final caseId = speechCapabilityCaseForPack[pack];
  final expected = speechCapabilityExpectations[pack];
  if (caseId == null || expected == null) return ['Unknown speech pack'];
  final problems = <String>[];
  if (evidence['id'] != caseId) problems.add('Wrong capability case');
  if (evidence['catalog_version'] != speechCapabilityCatalogVersion) {
    problems.add('Wrong speech capability catalog version');
  }
  if (evidence['pack'] != pack || evidence['backend'] != backend) {
    problems.add('Capability evidence names another pack or backend');
  }
  final fields = caseId == 'A01.stt_capabilities'
      ? sttCapabilityFields
      : ttsCapabilityFields;
  if (!_sameJson(evidence['fields'], fields)) {
    problems.add('Capability field inventory differs');
  }
  final engineName = evidence['engine_backend_name'];
  final usesEngineName = expected.values.any(
    (snapshot) => snapshot['backendName'] == speechEngineBackendName,
  );
  if (usesEngineName) {
    final pinned = speechLoadedBackendNames[backend];
    if (engineName is! String ||
        engineName.isEmpty ||
        (pinned != null && engineName != pinned)) {
      problems.add('Engine backend name is missing or unpinned');
    }
  } else if (evidence.containsKey('engine_backend_name')) {
    problems.add('Dedicated recognizer records an engine backend name');
  }
  final snapshots = evidence['snapshots'];
  if (snapshots is! Map ||
      !_sameJson(
        ([...snapshots.keys.map((key) => '$key')]..sort()),
        [...expected.keys]..sort(),
      )) {
    return [...problems, 'Capability snapshots differ'];
  }
  for (final MapEntry(key: name, value: want) in expected.entries) {
    final actual = snapshots[name];
    if (actual is! Map ||
        !_sameJson(
          ([...actual.keys.map((key) => '$key')]..sort()),
          [...fields]..sort(),
        )) {
      problems.add('$name snapshot fields differ');
      continue;
    }
    for (final field in fields) {
      final value = want[field] == speechEngineBackendName
          ? engineName
          : want[field];
      if (!actual.containsKey(field) || !_sameJson(actual[field], value)) {
        problems.add('$name.$field differs');
      }
    }
  }
  return problems;
}

/// Problems with the capability case of a written `speech-results.json`
/// whose pack is locked by [lock], the decoded `assets/speech/` file: the
/// journal must carry that lock and its digest, the verified preparation of
/// each locked artifact and a backend [speechCapabilityBackends] admits for
/// the pack. A GGUF journal's runtime observation must name the backend the
/// engine reported in the case, with no offloaded layers on the CPU. The
/// pack's case must be recorded once, pass, and verify again here.
List<String> verifySpeechCapabilityJournal(
  Map<String, Object?> report, {
  required Map<String, Object?> lock,
}) {
  final pack = report['pack'];
  final caseId = speechCapabilityCaseForPack[pack];
  final dedicated = pack == 'litert-asr';
  final backend = report[dedicated ? 'backend' : 'requested_backend'];
  if (pack is! String || backend is! String || caseId == null) {
    return ['Speech journal names no capability pack or backend'];
  }
  final problems = <String>[];
  if (lock['pack'] != pack ||
      !_sameJson(report['model_lock'], lock) ||
      report['model_lock_hash'] != jsonHash(lock)) {
    problems.add('Speech journal model lock differs');
  }
  final preparation = report['preparation'];
  for (final name in speechLockedArtifacts[pack]!) {
    final locked = lock[name];
    final prepared = preparation is Map ? preparation[name] : null;
    if (locked is! Map ||
        prepared is! Map ||
        prepared['verified'] != true ||
        prepared['sha256'] != locked['sha256'] ||
        prepared['bytes'] != locked['bytes']) {
      problems.add('Prepared $name differs from the lock');
    }
  }
  if (!speechCapabilityBackends[pack]!.contains(backend) ||
      report.containsKey(dedicated ? 'requested_backend' : 'backend')) {
    problems.add('Speech backend $backend is not admitted for $pack');
  }
  final checks = report['checks'];
  final matches = checks is List
      ? checks.whereType<Map>().where((check) => check['id'] == caseId)
      : const <Map>[];
  if (matches.length != 1) {
    return [...problems, 'Capability case $caseId is not recorded'];
  }
  final check = Map<String, Object?>.from(matches.single);
  if (!dedicated) {
    final observed = report['runtime_observations'];
    if (observed is! Map ||
        observed['backend_name'] != check['engine_backend_name'] ||
        (backend == 'cpu' && observed['resolved_gpu_layers'] != 0)) {
      problems.add('Runtime observation differs from the engine backend');
    }
  }
  final found = speechCapabilityProblems(check, pack: pack, backend: backend);
  problems.addAll(found);
  if (check['status'] != 'PASS' ||
      check['predicate_passed'] != true ||
      !_sameJson(check['problems'], found)) {
    problems.add('Recorded capability verdict differs');
  }
  return problems;
}
