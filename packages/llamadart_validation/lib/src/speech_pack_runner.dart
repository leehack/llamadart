import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as p;

import '../io.dart' show prepareLockedArtifact;
import 'manifest.dart';
import 'speech_catalog.dart';
import 'speech_edge_fixtures.dart';
import 'speech_runner.dart';

/// Executes an already locked speech pack and writes `speech-results.json`.
///
/// [suppliedPaths] are verified in place. With [stagedSource], each role must
/// have a supplied path, and the report records its staged provenance.
/// [requireSuppliedPaths] preserves the desktop dedicated ASR file-only mode.
Future<Map<String, Object?>> runLockedSpeechPack(
  Map<String, Object?> lock, {
  required GpuBackend backend,
  required Directory cache,
  required Directory output,
  required Map<String, String> suppliedPaths,
  File? fixtureFile,
  String? stagedSource,
  bool requireSuppliedPaths = false,
  Map<String, Object?>? environment,
  Duration timeout = const Duration(minutes: 5),
  Future<void> Function(String id, String status)? onCheckFinished,
  int? threads,
}) async {
  final pack = lock['pack'];
  if (pack is! String || lock['schema_version'] != 1) {
    throw ArgumentError('Unknown locked speech pack');
  }
  final os = Platform.operatingSystem;
  final mobile = os == 'android' || os == 'ios';
  requireSpeechPackBackend(pack, backend, os);
  final roles = speechLockedArtifacts[pack]!;
  if (stagedSource != null &&
      (stagedSource != '${os}_staged' ||
          !mobile ||
          !roles.every(suppliedPaths.containsKey))) {
    throw ArgumentError('Staged speech requires every locked artifact');
  }
  final dedicated = pack == 'litert-asr';
  if (threads != null && (threads <= 0 || dedicated)) {
    throw ArgumentError('Explicit positive thread counts are for GGUF speech');
  }
  final prepared = <String, ({String path, Map<String, dynamic> evidence})>{};
  for (final role in roles) {
    final artifact = lock[role];
    if (artifact is! Map<String, Object?>) {
      throw FormatException('Missing locked $role');
    }
    final path = suppliedPaths[role];
    if (requireSuppliedPaths && path == null) {
      throw ArgumentError('--$role required');
    }
    if (dedicated && requireSuppliedPaths) {
      // The file-only ASR CLI publishes the filesystem exception type.
      await File(path!).length();
    }
    prepared[role] = await prepareLockedArtifact(
      artifact,
      cache,
      artifact: role,
      profileId: 'speech-$pack-$role',
      suppliedPath: path,
      suppliedSource: stagedSource,
      timeout: timeout,
    );
  }

  final fixture = pack == 'tts'
      ? null
      : lock['fixture'] as Map<String, Object?>;
  final audio = fixture == null
      ? null
      : await _readFixture(fixtureFile, fixture);

  var outputIndex = 0;
  var mobileAudioBytes = 0;
  const mobileOutputLimit = 4 * 1024 * 1024;
  final SpeechValidationAdapter adapter = dedicated
      ? PublicDedicatedSpeechAdapter(
          model: SpeechToTextModel(
            ModelSource.path(prepared['model']!.path),
            tokenizer: ModelSource.path(prepared['tokenizer']!.path),
            adapter: const LiteRtLmAsrAdapter(
              LiteRtLmAsrModelPreset.moonshineTiny,
            ),
          ),
          wav: audio!,
          reference: fixture!['reference'] as String,
        )
      : PublicSpeechValidationAdapter(
          model: prepared['model']!.path,
          projector: prepared['projector']!.path,
          backend: backend,
          pack: pack,
          audio: audio,
          audioSeconds: audio == null ? null : speechFixtureSeconds(audio),
          audioPath: fixtureFile?.path,
          reference: fixture?['reference'] as String?,
          threads: threads,
          saveAudio: (bytes) async {
            if (mobile) {
              if (outputIndex > 0) return;
              if (bytes.length >= mobileOutputLimit) {
                throw const FormatException(
                  'Speech WAV exceeded the mobile output budget',
                );
              }
              mobileAudioBytes = bytes.length;
            }
            await File(
              p.join(output.path, 'speech-${outputIndex++}.wav'),
            ).writeAsBytes(bytes);
          },
        );
  final edges = pack == 'stt'
      ? buildSpeechEdgeFixtures(audio!)
      : const <SpeechEdgeFixture>[];
  final result = await runLockedSpeechChecks(
    adapter,
    pack,
    backend.name,
    os,
    edges,
    onCheckFinished: onCheckFinished,
  );
  result.addAll({
    if (!dedicated)
      'edge_fixtures': [
        for (final edge in edges)
          {
            'id': edge.id,
            'bytes': edge.bytes.length,
            'sha256': sha256.convert(edge.bytes).toString(),
            'sample_rate_hz': edge.sampleRateHz,
            'channels': edge.channelCount,
            'audio_seconds': edge.seconds,
            'contract': edge.contract.name,
            'reference_repeats': edge.referenceRepeats,
            'rationale': edge.rationale,
          },
      ],
    'pack': pack,
    if (dedicated)
      'backend': backend.name
    else ...{
      'requested_backend': backend.name,
      'accelerator_execution_verified': false,
      'runtime_observations':
          (adapter as PublicSpeechValidationAdapter).observedRuntime,
    },
    'os': os,
    if (!dedicated) 'dart': Platform.version,
    'model_lock': lock,
    'model_lock_hash': jsonHash(lock),
    'preparation': {
      for (final entry in prepared.entries)
        entry.key: dedicated && requireSuppliedPaths && stagedSource == null
            ? {
                for (final field in ['sha256', 'bytes', 'verified'])
                  field: entry.value.evidence[field],
              }
            : entry.value.evidence,
    },
    if (dedicated) ...{
      'sample_rate_hz': 16000,
      'pcm_push_samples': 1600,
    } else
      'config': {...speechGgufConfig, 'threads': ?threads},
    if (fixture != null)
      'fixture_verification': {
        for (final field in ['filename', 'bytes', 'sha256'])
          field: fixture[field],
        'verified': true,
      },
    'environment': ?environment,
  });
  final report = '${const JsonEncoder.withIndent('  ').convert(result)}\n';
  if (mobileAudioBytes > 0 &&
      mobileAudioBytes + utf8.encode(report).length > mobileOutputLimit) {
    throw const FormatException(
      'Speech report exceeded the mobile output budget',
    );
  }
  await File(p.join(output.path, 'speech-results.json')).writeAsString(report);
  return result;
}

/// Rejects a locked pack/backend combination before any file preparation.
void requireSpeechPackBackend(String pack, GpuBackend backend, String os) {
  if (speechCapabilityBackends[pack]?.contains(backend.name) != true) {
    throw ArgumentError('Unknown locked speech pack or unsupported backend');
  }
  if (pack == 'tts' && os == 'android' && backend == GpuBackend.vulkan) {
    throw UnsupportedError('Android Vulkan TTS is unavailable (#322)');
  }
}

/// Runs the check inventory shared by desktop and staged speech packs.
Future<Map<String, Object?>> runLockedSpeechChecks(
  SpeechValidationAdapter adapter,
  String pack,
  String backend,
  String os,
  List<SpeechEdgeFixture> edges, {
  Future<void> Function(String id, String status)? onCheckFinished,
}) => runSpeechValidation(
  adapter,
  checkBytes: ggufSpeechTranscriptionAdapters.containsKey(pack),
  edgeFixtures: edges,
  checkTranscriptLimits: pack == 'stt',
  checkSynthesisInterrupts: pack == 'tts',
  checkCapabilities: true,
  operatingSystem: os,
  backend: backend,
  onCheckFinished: onCheckFinished,
);

Future<Uint8List> _readFixture(File? file, Map<String, Object?> lock) async {
  if (file == null) throw ArgumentError('Speech fixture required');
  final size = lock['bytes'];
  if (size is! int ||
      size <= 0 ||
      size > speechFixtureByteCap ||
      await file.length() != size) {
    throw const FormatException('Speech fixture lock mismatch');
  }
  final bytes = await file.readAsBytes();
  if (bytes.length != size ||
      sha256.convert(bytes).toString() != lock['sha256']) {
    throw const FormatException('Speech fixture lock mismatch');
  }
  return bytes;
}
