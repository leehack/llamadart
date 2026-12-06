import 'case_catalog.dart';

/// Version of the speech capability catalog. It is independent of
/// [validationCatalogVersion], so text and embedding journals keep their
/// catalog identity.
const speechCapabilityCatalogVersion = 1;

/// Capability cases recorded by the locked `assets/speech/` packs.
const speechCapabilityCases = [
  ValidationCaseDefinition(
    'A01.stt_capabilities',
    ['speech_capabilities'],
    ['speech_capabilities'],
  ),
  ValidationCaseDefinition(
    'A02.tts_capabilities',
    ['speech_capabilities'],
    ['speech_capabilities'],
  ),
];

/// The capability case each locked speech pack records.
const speechCapabilityCaseForPack = {
  'stt': 'A01.stt_capabilities',
  'litert-asr': 'A01.stt_capabilities',
  'tts': 'A02.tts_capabilities',
};

/// The backends each locked speech pack's CLI admits; the dedicated
/// LiteRT-LM recognizer runs only on its locked CPU backend.
const speechCapabilityBackends = {
  'stt': ['cpu', 'metal', 'vulkan', 'cuda', 'opencl'],
  'tts': ['cpu', 'metal', 'vulkan', 'cuda', 'opencl'],
  'litert-asr': ['cpu'],
};

/// The locked artifacts whose preparation a speech pack's journal records.
const speechLockedArtifacts = {
  'stt': ['model', 'projector'],
  'tts': ['model', 'projector'],
  'litert-asr': ['model', 'tokenizer'],
};

/// Every public `SpeechToTextCapabilities` member, as the coverage inventory
/// names it.
const sttCapabilityFields = [
  'isSupported',
  'unsupportedReason',
  'backendName',
  'implementation',
  'inputKinds',
  'encodedAudioFormats',
  'supportsPartialResults',
  'supportsStreamingInput',
  'streamingInputUnsupportedReason',
  'supportsTimestamps',
  'supportsSegmentTimestamps',
  'supportsWordTimestamps',
  'supportsConfidence',
  'supportsSpeakerDiarization',
  'supportsLanguageDetection',
  'supportsLanguageHints',
  'supportsCancellation',
  'supportsOutputBackpressure',
  'supportsInputBackpressure',
  'maxConcurrentTasks',
];

/// Every public `TextToSpeechCapabilities` member, as the coverage inventory
/// names it.
const ttsCapabilityFields = [
  'isSupported',
  'unsupportedReason',
  'backendName',
  'implementation',
  'sampleRateHz',
  'channelCount',
  'speakerReferenceInputKinds',
  'supportsLanguage',
  'supportedLanguages',
  'supportsSpeakerReference',
  'supportsVoice',
  'voices',
  'supportsIncrementalAudio',
  'incrementalAudioUnsupportedReason',
  'supportsCancellation',
  'supportsOutputBackpressure',
  'maxConcurrentTasks',
];

/// Stands for the backend name the loaded GGUF engine reports, which
/// [speechLoadedBackendNames] pins for CPU and Metal.
const speechEngineBackendName = '<engine backend name>';

/// The loaded GGUF engine's backend name for each pinned backend. Other
/// backends must report the same nonempty name as `LlamaEngine`.
const speechLoadedBackendNames = {'cpu': 'CPU', 'metal': 'Metal'};

const _sttUnavailable = <String, Object?>{
  'isSupported': false,
  'unsupportedReason': null,
  'backendName': null,
  'implementation': 'unavailable',
  'inputKinds': <String>[],
  'encodedAudioFormats': <String>[],
  'supportsPartialResults': false,
  'supportsStreamingInput': false,
  'streamingInputUnsupportedReason': null,
  'supportsTimestamps': false,
  'supportsSegmentTimestamps': false,
  'supportsWordTimestamps': false,
  'supportsConfidence': false,
  'supportsSpeakerDiarization': false,
  'supportsLanguageDetection': false,
  'supportsLanguageHints': false,
  'supportsCancellation': false,
  'supportsOutputBackpressure': false,
  'supportsInputBackpressure': false,
  'maxConcurrentTasks': 0,
};

const _ttsUnavailable = <String, Object?>{
  'isSupported': false,
  'unsupportedReason': null,
  'backendName': null,
  'implementation': 'unavailable',
  'sampleRateHz': null,
  'channelCount': null,
  'speakerReferenceInputKinds': <String>[],
  'supportsLanguage': false,
  'supportedLanguages': <String>[],
  'supportsSpeakerReference': false,
  'supportsVoice': false,
  'voices': <String>[],
  'supportsIncrementalAudio': false,
  'incrementalAudioUnsupportedReason': null,
  'supportsCancellation': false,
  'supportsOutputBackpressure': false,
  'maxConcurrentTasks': 0,
};

Map<String, Object?> _unavailable(
  Map<String, Object?> base,
  String reason, {
  String? backendName,
}) => Map.unmodifiable({
  ...base,
  'unsupportedReason': reason,
  'backendName': backendName,
});

/// Exact capability snapshots each locked speech pack must report: before a
/// model is loaded (`unloaded`, a fresh `LlamaEngine`), with the locked model
/// (`loaded`) and after the speech engine is disposed (`disposed`). Sets are
/// recorded sorted. The dedicated LiteRT-LM recognizer has no unloaded state.
final speechCapabilityExpectations = <String, Map<String, Map<String, Object?>>>{
  'stt': {
    'unloaded': _unavailable(
      _sttUnavailable,
      'Load a model and its audio-capable multimodal projector first.',
    ),
    'loaded': {
      'isSupported': true,
      'unsupportedReason': null,
      'backendName': speechEngineBackendName,
      'implementation': 'multimodalPromptAdapter',
      'inputKinds': ['encodedBytes', 'file'],
      'encodedAudioFormats': ['flac', 'mp3', 'wav'],
      'supportsPartialResults': false,
      'supportsStreamingInput': false,
      'streamingInputUnsupportedReason':
          'The Qwen3-ASR prompt adapter accepts complete encoded audio only. '
          'Use Qwen3WindowedAsrAdapter for opt-in windowed live PCM on '
          'Qwen3-ASR, or LlamaCppLiveAsrAdapter / LiteRtLmAsrAdapter for '
          'stateful incremental PCM streaming.',
      'supportsTimestamps': false,
      'supportsSegmentTimestamps': false,
      'supportsWordTimestamps': false,
      'supportsConfidence': false,
      'supportsSpeakerDiarization': false,
      'supportsLanguageDetection': false,
      'supportsLanguageHints': false,
      'supportsCancellation': true,
      'supportsOutputBackpressure': false,
      'supportsInputBackpressure': false,
      'maxConcurrentTasks': 1,
    },
    'disposed': _unavailable(
      _sttUnavailable,
      'The SpeechToTextEngine is disposed.',
    ),
  },
  'litert-asr': {
    'loaded': {
      'isSupported': true,
      'unsupportedReason': null,
      'backendName': 'LiteRT-LM ASR CPU',
      'implementation': 'dedicatedBackend',
      'inputKinds': ['pcmFloat32'],
      'encodedAudioFormats': <String>[],
      'supportsPartialResults': true,
      'supportsStreamingInput': true,
      'streamingInputUnsupportedReason': null,
      'supportsTimestamps': false,
      'supportsSegmentTimestamps': false,
      'supportsWordTimestamps': false,
      'supportsConfidence': false,
      'supportsSpeakerDiarization': false,
      'supportsLanguageDetection': false,
      'supportsLanguageHints': false,
      'supportsCancellation': true,
      'supportsOutputBackpressure': false,
      'supportsInputBackpressure': true,
      'maxConcurrentTasks': 1,
    },
    'disposed': _unavailable(
      _sttUnavailable,
      'The SpeechToTextEngine is disposed.',
    ),
  },
  'tts': {
    'unloaded': _unavailable(
      _ttsUnavailable,
      'Load a model and its text-to-speech projector first.',
      backendName: 'Native auto',
    ),
    'loaded': {
      'isSupported': true,
      'unsupportedReason': null,
      'backendName': speechEngineBackendName,
      'implementation': 'nativeAudioGeneration',
      'sampleRateHz': 24000,
      'channelCount': 1,
      'speakerReferenceInputKinds': ['encodedBytes', 'file'],
      'supportsLanguage': true,
      'supportedLanguages': [
        'de',
        'en',
        'es',
        'fr',
        'it',
        'ja',
        'ko',
        'pt',
        'ru',
        'zh',
      ],
      'supportsSpeakerReference': true,
      'supportsVoice': false,
      'voices': <String>[],
      'supportsIncrementalAudio': true,
      'incrementalAudioUnsupportedReason': null,
      'supportsCancellation': true,
      'supportsOutputBackpressure': false,
      'maxConcurrentTasks': 1,
    },
    'disposed': _unavailable(
      _ttsUnavailable,
      'The TextToSpeechEngine is disposed.',
    ),
  },
};
