/// The dedicated integration target for locked mobile speech packs.
const speechValidationTestTarget =
    'integration_test/speech_validation_test.dart';

const mobileSpeechProgressFile = 'speech-progress.jsonl';

/// The shortest provider deadline that leaves time to collect app failures.
int mobileSpeechPlatformTimeoutMinutes(String target, String id) =>
    switch ((target, id)) {
      ('android' || 'ios', 'speech-litert-asr-cpu') => 10,
      ('android', 'speech-stt-cpu') || ('ios', 'speech-tts-metal') => 25,
      ('android', 'speech-tts-cpu') => 30,
      ('ios', 'speech-stt-metal') => 20,
      _ => throw const FormatException('Unknown mobile speech timeout row'),
    };

Duration mobileSpeechAppTimeout(String target, String id) =>
    Duration(minutes: mobileSpeechPlatformTimeoutMinutes(target, id) - 2);

Duration mobileSpeechHarnessTimeout(String target, String id) =>
    Duration(minutes: mobileSpeechPlatformTimeoutMinutes(target, id) - 1);

const _mobilePacks = ['litert-asr', 'stt', 'tts'];

bool isSpeechProfile(Map profile) => profile['runtime'] == 'speech';

/// Distinguishes the public profiles from the desktop-only speech commands.
bool isMobileSpeechProfileId(String id) =>
    _mobilePacks.any((pack) => id == 'speech-$pack-cpu') ||
    id == 'speech-stt-metal' ||
    id == 'speech-tts-metal';

/// Validates an immutable mobile speech profile before staging or inference.
SpeechProfile requireSpeechProfile(Map speechProfile, String target) {
  final id = speechProfile['id'];
  final pack = speechProfile['pack'];
  final backend = speechProfile['backend'];
  if (!isSpeechProfile(speechProfile) ||
      speechProfile.length != 5 ||
      speechProfile['schema_version'] != 1 ||
      pack is! String ||
      !_mobilePacks.contains(pack) ||
      backend is! String ||
      id is! String ||
      id != 'speech-$pack-$backend') {
    throw const FormatException('Invalid mobile speech profile');
  }
  if (target == 'android' && pack == 'tts' && backend == 'vulkan') {
    throw UnsupportedError('Android Vulkan TTS is unavailable (#322)');
  }
  final supported = switch (target) {
    'android' => backend == 'cpu',
    'ios' => backend == (pack == 'litert-asr' ? 'cpu' : 'metal'),
    _ => false,
  };
  if (!supported) {
    throw UnsupportedError('Unsupported speech pack/backend for $target');
  }
  return (id: id, pack: pack, backend: backend);
}

typedef SpeechProfile = ({String id, String pack, String backend});

typedef SpeechArtifact = ({
  String role,
  Map<String, Object?> lock,
  String payload,
});

/// Both payloads of a mobile speech lock, in device staging order.
List<SpeechArtifact> speechArtifactLocks(Map lock, {required String pack}) {
  if (!_mobilePacks.contains(pack) ||
      lock['schema_version'] != 1 ||
      lock['pack'] != pack) {
    throw const FormatException('Speech lock names the wrong pack');
  }
  return [
    for (final (role, extension)
        in pack == 'litert-asr'
            ? [('model', 'tflite'), ('tokenizer', 'json')]
            : [('model', 'gguf'), ('projector', 'gguf')])
      (
        role: role,
        lock: _requireArtifact(lock[role], extension),
        payload: 'staged-$role.$extension',
      ),
  ];
}

Map<String, Object?> _requireArtifact(Object? value, String extension) {
  if (value is! Map<String, Object?> ||
      value['filename'] is! String ||
      !RegExp(
        r'^[A-Za-z0-9][A-Za-z0-9._-]{0,118}\.' + extension + r'$',
      ).hasMatch(value['filename'] as String) ||
      value['sha256'] is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(value['sha256'] as String) ||
      value['bytes'] is! int ||
      (value['bytes'] as int) <= 0) {
    throw const FormatException('Invalid locked speech artifact');
  }
  return value;
}
