import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as p;

import '../models/chat_conversation.dart';
import '../models/chat_message.dart';
import '../models/chat_settings.dart';
import '../models/downloadable_model.dart';
import '../models/live_speech_model.dart';
import '../services/assistant_output_service.dart';
import '../services/audio_recording_service.dart';
import '../services/chat_service.dart';
import '../services/chat_generation_service.dart';
import '../services/chat_session_service.dart';
import '../services/conversation_state_service.dart';
import '../services/cuda_runtime_controller.dart';
import '../services/cuda_runtime_platform.dart';
import '../services/host_tool_service.dart';
import '../services/runtime_profile_service.dart';
import '../services/settings_service.dart';
import '../services/model_service_base.dart' as model_service;
import '../services/live_speech_model_service.dart';
import '../services/live_speech_transcription_service.dart';
import '../services/tool_declaration_service.dart';
import '../utils/backend_utils.dart';

enum ModelLoadResult { loaded, failed, skipped }

class _ModelLoadRequest {
  _ModelLoadRequest(this.settings);

  ChatSettings settings;
  final cancellation = CancelToken();
  bool verifying = false;
  bool unloadQueued = false;

  bool matches(ChatSettings other) =>
      settings.modelPath == other.modelPath &&
      settings.mmprojPath == other.mmprojPath;
}

/// The chat app's microphone capture lifecycle.
enum ChatAudioRecordingState {
  /// No microphone operation is active.
  idle,

  /// Permission and recorder startup are pending.
  starting,

  /// Audio is being captured.
  recording,

  /// The WAV file is being finalized before transcription or chat input.
  stopping,

  /// An active or pending capture is being discarded.
  cancelling,
}

/// The action performed after a microphone recording is finalized.
enum ChatAudioRecordingPurpose {
  /// Run the dedicated whole-file speech-to-text workflow.
  transcription,

  /// Send the recording to a general audio-capable chat model for an answer.
  voiceQuestion,

  /// Use the recording as speaker-reference audio for text-to-speech.
  speakerReference,
}

typedef _VoiceQuestionContext = ({
  int operationId,
  int conversationRevision,
  String? modelPath,
  String? mmprojPath,
  String conversationId,
});

typedef _GenerationContext = ({
  int operationId,
  int conversationRevision,
  String? modelPath,
  String? mmprojPath,
  String conversationId,
  ChatSession session,
});

typedef _TextToSpeechContext = ({
  int operationId,
  int conversationRevision,
  String? modelPath,
  String? mmprojPath,
  String conversationId,
});

class ChatProvider extends ChangeNotifier {
  static const String _defaultToolDeclarationsJson = '''
[
  {
    "name": "getWeather",
    "description": "gets the weather for a requested city",
    "parameters": {
      "type": "object",
      "properties": {
        "city": {
          "type": "string"
        }
      },
      "required": ["city"]
    }
  }
]
''';
  static const Duration _settingsSaveDebounceDelay = Duration(
    milliseconds: 220,
  );
  static const int _multimodalMaxImageEdge = 384;
  static const int _webTextToSpeechMaxFrames = 96;
  static final _mediaLoadErrorPrefix = RegExp(
    r'^(?:Could not decode (?<decodeModality>audio|image) part \d+\.|'
    r'Could not allocate or read \d+ bytes for (?:audio|image) part \d+\.|'
    r'The (?:audio|image) file (?:was not found|could not be read|is empty|'
    r'ended before all its bytes could be read) \(part \d+\)\.)',
  );

  /// The maximum microphone recording length before automatic transcription.
  ///
  /// Whole-file Qwen3-ASR is validated up to this length.
  static const Duration maxAudioRecordingDuration = Duration(seconds: 30);

  /// The maximum live-dictation session before automatic finalization.
  static const Duration maxLiveSpeechTranscriptionDuration = Duration(
    minutes: 5,
  );

  /// The maximum voice-question recording accepted by Gemma 4 audio input.
  static const Duration maxVoiceQuestionRecordingDuration = Duration(
    seconds: 30,
  );

  /// The maximum microphone sample accepted as a TTS speaker reference.
  static const Duration maxSpeakerReferenceRecordingDuration = Duration(
    seconds: 30,
  );

  static const bool _requestParallelToolCalls = false;

  static const String _voiceQuestionPrompt =
      'Listen carefully to every spoken word. Determine what the speaker is '
      'asking, solve that request, and return only the final answer. Do not '
      'merely repeat a word from the recording.';
  static const String _androidDebugImagePath = String.fromEnvironment(
    'LLAMADART_CHAT_APP_DEBUG_IMAGE_PATH',
    defaultValue: '',
  );

  final ChatService _chatService;
  final AudioRecordingService _audioRecordingService;
  final ChatGenerationService _chatGenerationService;
  final ChatSessionService _chatSessionService;
  final ConversationStateService _conversationStateService;
  final RuntimeProfileService _runtimeProfileService;
  final SettingsService _settingsService;
  final model_service.ModelService _modelService;
  final LiveSpeechModelService _liveSpeechModelService;
  final LiveSpeechTranscriptionService _liveSpeechTranscriptionService;
  final AssistantOutputService _assistantOutputService;
  final ToolDeclarationService _toolDeclarationService;
  final HostToolService _hostToolService;
  final bool _enableWebModelPrefetch;

  final List<ChatMessage> _messages = [];
  final List<LlamaContentPart> _stagedParts = [];
  final List<ChatConversation> _conversations = [];
  final Map<String, String> _cudaFallbackByConversation = {};
  ChatSettings _settings = const ChatSettings();
  String _activeConversationId = '';
  String? _loadedModelPath;
  String? _loadedMmprojPath;
  bool _mmprojLoaded = false;

  // Chat session for stateful conversation
  ChatSession? _session;

  // Tool declarations supplied by the user, bound to the built-in host
  // implementations that are allowed to execute locally.
  List<ToolDefinition> _declaredTools = const <ToolDefinition>[];
  String? _toolDeclarationsError;

  String _activeBackend = "Unknown";
  bool _isInitializing = false;
  double _loadingProgress = 0.0;
  bool _isLoaded = false;
  bool _isGenerating = false;
  bool _isTranscribing = false;
  ChatAudioRecordingState _audioRecordingState = ChatAudioRecordingState.idle;
  Future<void>? _shutdown;
  bool _supportsVision = false;
  bool _supportsAudio = false;
  bool _templateSupportsTools = true;
  String? _toolCallingUnsupportedReason;
  bool _thinkingControlsSupported = true;
  LlamaEngineCapabilities _engineCapabilities = noEngineCapabilities;
  ChatFormat? _detectedChatFormat;
  String? _error;
  String? _sharedModelIntegrityError;
  _ModelLoadRequest? _modelLoad;
  Future<void> _engineWork = Future<void>.value();
  int _projectorLoadGeneration = 0;
  CancelToken? _projectorVerification;
  Timer? _settingsSaveDebounce;
  CancelToken? _activeModelPrefetchCancelToken;
  SpeechToTextTask? _activeSpeechToTextTask;
  Completer<void>? _activeTranscriptionDone;
  LiveSpeechTranscriptionTask? _activeLiveSpeechTask;
  StreamSubscription<LiveSpeechTranscriptUpdate>? _liveSpeechUpdates;
  Completer<void>? _activeLiveSpeechDone;
  Completer<void>? _activeLiveSpeechTransitionDone;
  LiveSpeechModel _selectedLiveSpeechModel = LiveSpeechModel.moonshineTiny;
  InstalledLiveSpeechModel? _installedLiveSpeechModel;
  CancelToken? _liveSpeechModelDownloadCancelToken;
  bool _isInspectingLiveSpeechModel = false;
  bool _isInstallingLiveSpeechModel = false;
  bool _isVerifyingLiveSpeechModel = false;
  bool _isLiveTranscribing = false;
  bool _liveSpeechEnabled = true;
  double _liveSpeechModelDownloadProgress = 0;
  String _liveSpeechConfirmedText = '';
  String _liveSpeechPendingText = '';
  Duration _liveSpeechAcceptedAudioDuration = Duration.zero;
  String? _liveSpeechError;
  String? _pendingLiveSpeechDraft;
  int _liveSpeechOperationSequence = 0;
  TextToSpeechTask? _activeTextToSpeechTask;
  Completer<void>? _activeTextToSpeechDone;
  TextToSpeechResult? _textToSpeechResult;
  TextToSpeechProgressEvent? _textToSpeechProgress;
  Duration _textToSpeechBufferedDuration = Duration.zero;
  String? _textToSpeechError;
  SpeechAudioBytesInput? _recordedSpeakerReference;
  bool _isSynthesizingSpeech = false;
  int _textToSpeechOperationSequence = 0;
  int? _activeTextToSpeechOperationId;
  Completer<void>? _activeRecordingTransitionDone;
  Completer<void>? _activeRecordingCancellationDone;
  Timer? _audioRecordingTimer;
  StreamSubscription<void>? _audioRecordingInterruptions;
  Duration _audioRecordingElapsed = Duration.zero;
  ChatAudioRecordingPurpose? _audioRecordingPurpose;
  int _voiceQuestionOperationSequence = 0;
  int? _activeVoiceQuestionOperationId;
  int _generationOperationSequence = 0;
  int? _activeGenerationOperationId;
  String? _audioRecordingModelPath;
  String? _audioRecordingMmprojPath;
  String? _audioRecordingConversationId;
  int _audioRecordingRevision = 0;
  int _conversationRevision = 0;
  bool _isDisposed = false;

  // Telemetry
  int _contextLimit = 2048;
  int _currentTokens = 0;
  bool _isPruning = false;
  int? _runtimeGpuLayers;
  int? _runtimeThreads;
  int? _runtimeThreadPoolSize;
  String? _runtimeExecution;
  String? _runtimeCoreVariant;
  String? _runtimeWorkerFallbackReason;
  String? _runtimeNotes;
  String? _runtimeModelSource;
  String? _runtimeModelCacheState;
  int? _lastPromptTokens;
  int? _lastCachedPromptTokens;
  int? _lastCompletionTokens;
  int? _lastFirstTokenLatencyMs;
  int? _lastGenerationLatencyMs;
  double? _lastTokensPerSecond;
  double? _lastDecodeTokensPerSecond;
  int? _lastNativePromptEvalMs;
  int? _lastNativeEvalMs;
  int? _lastNativeSampleMs;
  int? _lastNativePromptEvalTokens;
  int? _lastNativeEvalTokens;
  int? _lastNativeReusedGraphs;

  List<String> _availableDevices = [];
  bool _hasDownloadedCuda = false;

  // Getters
  List<ChatMessage> get messages => List.unmodifiable(_messages);
  List<LlamaContentPart> get stagedParts => List.unmodifiable(_stagedParts);
  List<ChatConversation> get conversations {
    final sorted = List<ChatConversation>.from(_conversations)
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return List.unmodifiable(sorted);
  }

  String get activeConversationId => _activeConversationId;
  ChatSettings get settings => _settings;
  String? get modelPath => _settings.modelPath;
  GpuBackend get preferredBackend => _settings.preferredBackend;
  CudaRuntimeController? get cudaRuntime => _chatService.cudaRuntime;
  bool get hasDownloadedCuda => _hasDownloadedCuda;
  String get activeBackend => _activeBackend;
  bool get isInitializing => _isInitializing;
  double get loadingProgress => _loadingProgress;
  bool get isLoaded => _isLoaded;
  bool get isGenerating => _isGenerating;
  bool get isTranscribing => _isTranscribing;

  /// Whether the LiteRT-LM live dictation model is being installed.
  bool get isInstallingLiveSpeechModel => _isInstallingLiveSpeechModel;

  /// Whether the user has enabled the optional live-dictation workflow.
  bool get liveSpeechEnabled => _liveSpeechEnabled;

  /// Whether downloaded live-dictation assets are being checksum-verified.
  bool get isVerifyingLiveSpeechModel => _isVerifyingLiveSpeechModel;

  /// Live-dictation sidecars available in the example app.
  List<LiveSpeechModel> get availableLiveSpeechModels =>
      LiveSpeechModel.defaultModels;

  /// Sidecar selected for the next live-dictation session.
  LiveSpeechModel get selectedLiveSpeechModel => _selectedLiveSpeechModel;

  /// Whether the selected sidecar's managed cache is being inspected.
  bool get isInspectingLiveSpeechModel => _isInspectingLiveSpeechModel;

  /// Aggregate progress for the live dictation model and tokenizer.
  double get liveSpeechModelDownloadProgress =>
      _liveSpeechModelDownloadProgress;

  /// Whether microphone PCM is currently feeding the live ASR worker.
  bool get isLiveTranscribing => _isLiveTranscribing;

  /// Stable transcript prefix from the active live ASR session.
  String get liveSpeechConfirmedText => _liveSpeechConfirmedText;

  /// Replaceable transcript suffix from the active live ASR session.
  String get liveSpeechPendingText => _liveSpeechPendingText;

  /// Audio duration accepted by the active live recognizer.
  Duration get liveSpeechAcceptedAudioDuration =>
      _liveSpeechAcceptedAudioDuration;

  /// Current live transcript for display.
  String get liveSpeechDisplayText => <String>[
    _liveSpeechConfirmedText.trim(),
    _liveSpeechPendingText.trim(),
  ].where((part) => part.isNotEmpty).join(' ');

  /// Latest actionable live transcription error.
  String? get liveSpeechError => _liveSpeechError;

  /// Whether a finalized transcript is waiting to be inserted in the composer.
  bool get hasPendingLiveSpeechDraft => _pendingLiveSpeechDraft != null;

  /// Whether the managed Moonshine model and tokenizer are installed.
  bool get isLiveSpeechModelReady => _installedLiveSpeechModel != null;

  /// Whether a text-to-speech task is currently generating audio.
  bool get isSynthesizingSpeech => _isSynthesizingSpeech;

  /// Latest complete synthesized audio for the active conversation and model.
  TextToSpeechResult? get textToSpeechResult => _textToSpeechResult;

  /// Audio streamed so far by a runtime that streams PCM, else zero.
  Duration get textToSpeechBufferedDuration => _textToSpeechBufferedDuration;

  /// Latest synthesis progress reported by the active runtime.
  TextToSpeechProgressEvent? get textToSpeechProgress => _textToSpeechProgress;

  /// Latest actionable text-to-speech failure.
  String? get textToSpeechError => _textToSpeechError;

  /// Latest microphone recording prepared as a TTS speaker reference.
  SpeechAudioBytesInput? get recordedSpeakerReference =>
      _recordedSpeakerReference;

  /// The current microphone capture phase.
  ChatAudioRecordingState get audioRecordingState => _audioRecordingState;

  /// Whether the microphone is actively capturing audio frames.
  bool get isRecordingAudio =>
      _audioRecordingState == ChatAudioRecordingState.recording;

  /// Whether microphone startup, capture, stop, or cancellation is active.
  bool get hasActiveAudioRecording =>
      _audioRecordingState != ChatAudioRecordingState.idle;

  /// The elapsed duration of the active microphone recording.
  Duration get audioRecordingElapsed => _audioRecordingElapsed;

  /// The action frozen when the current microphone recording began.
  ChatAudioRecordingPurpose? get audioRecordingPurpose =>
      _audioRecordingPurpose;

  /// Whether the latest plain assistant response can be generated again.
  bool get canRegenerateLastResponse {
    if (_isGenerating ||
        _isTranscribing ||
        _isLiveTranscribing ||
        hasActiveAudioRecording ||
        _session == null ||
        !_chatService.engine.isReady ||
        _messages.length < 2) {
      return false;
    }

    final assistant = _messages.last;
    if (assistant.isUser ||
        assistant.isInfo ||
        assistant.isToolCall ||
        assistant.isTranscription ||
        assistant.role == LlamaChatRole.tool) {
      return false;
    }

    return _messages
        .take(_messages.length - 1)
        .any((message) => message.isUser && !message.isInfo);
  }

  bool get supportsVision => _supportsVision;
  bool get supportsAudio => _supportsAudio;
  bool get canTranscribeAudio =>
      _isLoaded &&
      !_isInitializing &&
      !_isGenerating &&
      !_isTranscribing &&
      !_isLiveTranscribing &&
      !hasActiveAudioRecording &&
      _supportsAudio &&
      _settings.modelSupportsSpeechToText;

  /// Whether the selected profile exposes the dedicated synthesis experience.
  bool get supportsTextToSpeech => _settings.modelSupportsTextToSpeech;

  /// Whether a new utterance can be synthesized now.
  bool get canSynthesizeSpeech =>
      supportsTextToSpeech &&
      _isLoaded &&
      !_isInitializing &&
      !_isGenerating &&
      !_isTranscribing &&
      !_isLiveTranscribing &&
      !_isSynthesizingSpeech &&
      !hasActiveAudioRecording &&
      _mmprojLoaded &&
      _chatService.engine.isReady;

  /// Whether this runtime can record speaker-reference audio for TTS.
  bool get supportsSpeakerReferenceRecording =>
      !kIsWeb && _audioRecordingService.isSupported && supportsTextToSpeech;

  /// Whether a new TTS speaker-reference recording can start now.
  bool get canRecordSpeakerReference =>
      supportsSpeakerReferenceRecording &&
      _isLoaded &&
      !_isInitializing &&
      !_isGenerating &&
      !_isTranscribing &&
      !_isLiveTranscribing &&
      !_isSynthesizingSpeech &&
      !hasActiveAudioRecording &&
      _mmprojLoaded &&
      _chatService.engine.isReady;

  bool get _supportsVoiceQuestionInput {
    if (!_settings.modelSupportsAudio || _settings.modelSupportsSpeechToText) {
      return false;
    }
    if (_settings.directMediaInput) {
      return true;
    }

    final configuredMmproj = (_settings.mmprojPath ?? '').trim();
    final loadedMmproj = (_loadedMmprojPath ?? '').trim();
    return configuredMmproj.isNotEmpty &&
        _mmprojLoaded &&
        loadedMmproj == configuredMmproj &&
        _supportsAudio;
  }

  /// Whether the active audio-chat model can answer a recorded question.
  ///
  /// Direct-media models use their declared audio capability. External-media
  /// models additionally require a configured, loaded projector and a positive
  /// runtime audio capability probe. Dedicated ASR profiles remain separate.
  bool get canAskWithVoice =>
      !kIsWeb &&
      _isLoaded &&
      !_isInitializing &&
      !_isGenerating &&
      !_isTranscribing &&
      !_isLiveTranscribing &&
      !hasActiveAudioRecording &&
      _supportsAudio &&
      _supportsVoiceQuestionInput;

  /// Whether the selected model/platform exposes a microphone action.
  ///
  /// This remains true while the model is busy so the composer can keep the
  /// control visible but disabled instead of shifting its layout.
  bool get supportsMicrophoneRecording =>
      _audioRecordingService.isSupported &&
      (_settings.modelSupportsSpeechToText || _supportsVoiceQuestionInput);

  /// Whether the active model can start a supported microphone workflow.
  bool get canStartAudioRecording =>
      _audioRecordingService.isSupported &&
      (canTranscribeAudio || canAskWithVoice);

  /// Whether this platform packages the services required for live dictation.
  bool get supportsLiveSpeechFeature =>
      !kIsWeb &&
      _liveSpeechModelService.isSupported &&
      _liveSpeechTranscriptionService.isSupported;

  /// Whether this app configuration can offer LiteRT-LM live dictation
  /// alongside the selected chat model.
  ///
  /// Dedicated ASR and TTS profiles keep their specialized composer modes.
  /// Generic audio-chat models can expose both Ask with voice and live
  /// dictation because the two actions have different user-visible results.
  bool get supportsLiveSpeechTranscription =>
      _liveSpeechEnabled &&
      supportsLiveSpeechFeature &&
      !_settings.modelSupportsSpeechToText &&
      !supportsTextToSpeech;

  /// Whether live dictation can start immediately with the installed sidecar
  /// model.
  bool get canStartLiveSpeechTranscription =>
      supportsLiveSpeechTranscription &&
      _installedLiveSpeechModel != null &&
      _isLoaded &&
      !_isInitializing &&
      !_isGenerating &&
      !_isTranscribing &&
      !_isLiveTranscribing &&
      _activeLiveSpeechTransitionDone == null &&
      !_isInspectingLiveSpeechModel &&
      !_isInstallingLiveSpeechModel &&
      !hasActiveAudioRecording;

  /// Whether the selected live-dictation sidecar can be installed.
  bool get canInstallLiveSpeechModel =>
      supportsLiveSpeechTranscription &&
      _installedLiveSpeechModel == null &&
      _isLoaded &&
      !_isInitializing &&
      !_isGenerating &&
      !_isTranscribing &&
      !_isInspectingLiveSpeechModel &&
      !_isInstallingLiveSpeechModel &&
      !_isLiveTranscribing &&
      _activeLiveSpeechTransitionDone == null &&
      !hasActiveAudioRecording;
  bool get templateSupportsTools => _templateSupportsTools;
  String? get toolCallingUnsupportedReason => _toolCallingUnsupportedReason;
  bool get thinkingControlsSupported => _thinkingControlsSupported;
  bool get thinkingBudgetSupported =>
      _thinkingControlsSupported && !usesLiteRtLmWeb;
  bool get usesLiteRtLmWeb =>
      kIsWeb && _engineCapabilities.runtime == LlamaRuntime.liteRtLm;
  bool get minPSupported => _engineCapabilities.supportsMinP;

  /// The loaded model's runtime, or null before a model loads.
  LlamaRuntime? get activeRuntime => _engineCapabilities.runtime;
  String? get error => _error;
  String? get sharedModelIntegrityError => _sharedModelIntegrityError;
  double get temperature => _settings.temperature;
  int get topK => _settings.topK;
  double get topP => _settings.topP;
  double get minP => _settings.minP;
  double get penalty => _settings.penalty;
  int get contextSize => _settings.contextSize;
  int get gpuLayers => _settings.gpuLayers;
  bool get autoTuneModelParams => _settings.autoTuneModelParams;
  int get numberOfThreads => _settings.numberOfThreads;
  int get numberOfThreadsBatch => _settings.numberOfThreadsBatch;
  int get batchSize => _settings.batchSize;
  int get microBatchSize => _settings.microBatchSize;
  LlamaLogLevel get dartLogLevel => _settings.logLevel;
  LlamaLogLevel get nativeLogLevel => _settings.nativeLogLevel;
  int get contextLimit => _contextLimit; // Renamed from maxTokens
  int get maxGenerationTokens => _settings.maxTokens;
  int get currentTokens => _currentTokens;
  bool get isPruning => _isPruning;
  List<String> get availableDevices => _availableDevices;
  int? get runtimeGpuLayers => _runtimeGpuLayers;
  int? get runtimeThreads => _runtimeThreads;
  int? get runtimeThreadPoolSize => _runtimeThreadPoolSize;
  String? get runtimeExecution => _runtimeExecution;
  String? get runtimeCoreVariant => _runtimeCoreVariant;
  String? get runtimeWorkerFallbackReason => _runtimeWorkerFallbackReason;
  String? get runtimeNotes => _runtimeNotes;
  String? get runtimeModelSource => _runtimeModelSource;
  String? get runtimeModelCacheState => _runtimeModelCacheState;
  int? get lastPromptTokens => _lastPromptTokens;
  int? get lastCachedPromptTokens => _lastCachedPromptTokens;
  int? get lastCompletionTokens => _lastCompletionTokens;
  int? get lastFirstTokenLatencyMs => _lastFirstTokenLatencyMs;
  int? get lastGenerationLatencyMs => _lastGenerationLatencyMs;
  double? get lastTokensPerSecond => _lastTokensPerSecond;
  double? get lastDecodeTokensPerSecond => _lastDecodeTokensPerSecond;
  int? get lastNativePromptEvalMs => _lastNativePromptEvalMs;
  int? get lastNativeEvalMs => _lastNativeEvalMs;
  int? get lastNativeSampleMs => _lastNativeSampleMs;
  int? get lastNativePromptEvalTokens => _lastNativePromptEvalTokens;
  int? get lastNativeEvalTokens => _lastNativeEvalTokens;
  int? get lastNativeReusedGraphs => _lastNativeReusedGraphs;
  bool get hasConfiguredMmproj =>
      (_settings.mmprojPath ?? '').trim().isNotEmpty;
  bool get isMmprojLoaded => _mmprojLoaded;
  bool get canAttachMedia =>
      _supportsVision || _supportsAudio || (_isLoaded && hasConfiguredMmproj);
  String get activeModelName {
    final modelPath = _settings.modelPath;
    if (modelPath == null || modelPath.isEmpty) {
      return 'No model';
    }
    final withoutSensitiveSuffix = modelPath.split('?').first.split('#').first;
    final normalized = withoutSensitiveSuffix.replaceAll('\\', '/');
    final pieces = normalized.split('/').where((part) => part.isNotEmpty);
    return pieces.isEmpty ? 'Selected model' : pieces.last;
  }

  bool get toolsEnabled => _settings.toolsEnabled;
  String get toolDeclarations => _settings.toolDeclarations;
  String get defaultToolDeclarations => _defaultToolDeclarationsJson;
  String? get toolDeclarationsError => _toolDeclarationsError;
  int get declaredToolCount => _declaredTools.length;
  bool get thinkingEnabled =>
      _settings.thinkingEnabled ||
      (usesLiteRtLmWeb && !_thinkingControlsSupported);
  int get thinkingBudgetTokens => _settings.thinkingBudgetTokens;
  bool get singleTurnMode => _settings.singleTurnMode;

  bool get isReady => _error == null && !_isInitializing && _isLoaded;

  ChatProvider({
    ChatService? chatService,
    AudioRecordingService? audioRecordingService,
    ChatGenerationService? chatGenerationService,
    ChatSessionService? chatSessionService,
    ConversationStateService? conversationStateService,
    RuntimeProfileService? runtimeProfileService,
    SettingsService? settingsService,
    model_service.ModelService? modelService,
    LiveSpeechModelService? liveSpeechModelService,
    LiveSpeechTranscriptionService? liveSpeechTranscriptionService,
    AssistantOutputService? assistantOutputService,
    ToolDeclarationService? toolDeclarationService,
    HostToolService? hostToolService,
    ChatSettings? initialSettings,
    bool? enableWebModelPrefetch,
  }) : _chatService =
           chatService ??
           ChatService(cudaRuntime: createCudaRuntimeController()),
       _audioRecordingService =
           audioRecordingService ?? AudioRecordingService(),
       _chatGenerationService =
           chatGenerationService ?? const ChatGenerationService(),
       _chatSessionService = chatSessionService ?? const ChatSessionService(),
       _conversationStateService =
           conversationStateService ?? const ConversationStateService(),
       _runtimeProfileService =
           runtimeProfileService ?? const RuntimeProfileService(),
       _settingsService = settingsService ?? SettingsService(),
       _modelService = modelService ?? model_service.ModelService(),
       _liveSpeechModelService =
           liveSpeechModelService ?? LiveSpeechModelService(),
       _liveSpeechTranscriptionService =
           liveSpeechTranscriptionService ?? LiveSpeechTranscriptionService(),
       _assistantOutputService =
           assistantOutputService ?? const AssistantOutputService(),
       _toolDeclarationService =
           toolDeclarationService ?? const ToolDeclarationService(),
       _hostToolService = hostToolService ?? const HostToolService(),
       _enableWebModelPrefetch = enableWebModelPrefetch ?? kIsWeb,
       _settings = initialSettings ?? const ChatSettings() {
    _createInitialConversation();
    _rebuildDeclaredToolsFromSettings();
    _hasDownloadedCuda = cudaRuntime?.usableDirectory != null;
    cudaRuntime?.addListener(_onCudaRuntimeChanged);
    if (chatService == null && settingsService == null) {
      _init();
    }
  }

  void _createInitialConversation() {
    final id = _conversationStateService.newConversationId();
    _activeConversationId = id;
    _conversations.add(
      _conversationStateService.createEmptyConversation(
        id: id,
        settings: _settings,
      ),
    );
  }

  void _syncActiveConversationSnapshot({bool touchUpdatedAt = true}) {
    final index = _conversationStateService.activeConversationIndex(
      conversations: _conversations,
      activeConversationId: _activeConversationId,
    );
    if (index < 0) {
      return;
    }

    final existing = _conversations[index];
    _conversations[index] = _conversationStateService.buildSnapshot(
      existing: existing,
      messages: _messages,
      settings: _settings,
      currentTokens: _currentTokens,
      isPruning: _isPruning,
      touchUpdatedAt: touchUpdatedAt,
    );
  }

  void _restoreSessionFromMessages() {
    if (!_chatService.engine.isReady || !_isLoaded) {
      _session = null;
      return;
    }

    _session?.reset();
    _session = _rebuildSession(_messages);
  }

  // Runtimes reject media parts without a matching loaded projector, so
  // history is rebuilt with only the media the runtime can currently accept.
  ChatSession _rebuildSession(Iterable<ChatMessage> history) {
    final projectorReady = _settings.directMediaInput || _mmprojLoaded;
    return _chatSessionService.rebuildFromMessages(
      engine: _chatService.engine,
      contextSize: _settings.contextSize,
      enforcedContextSize: _contextLimit,
      systemPrompt: _sessionSystemPrompt(),
      messages: history,
      acceptsImages: projectorReady && _supportsVision,
      acceptsAudio: projectorReady && _supportsAudio,
    );
  }

  void createConversation() {
    unawaited(_cancelAndAwaitAudioRecording());
    unawaited(cancelLiveSpeechTranscription());
    _invalidateActiveTextToSpeech(clearOutput: true);
    final hadActiveGeneration = _activeGenerationOperationId != null;
    _invalidateActiveVoiceQuestion(releaseGeneration: true);
    _invalidateActiveGeneration(cancelNative: true);
    if (hadActiveGeneration) {
      _removeEmptyAssistantPlaceholder();
    }
    _invalidateActiveTranscription();
    _syncActiveConversationSnapshot();

    final id = _conversationStateService.newConversationId();
    final copiedSettings = _settings.copyWith();

    _messages.clear();
    _stagedParts.clear();
    _currentTokens = 0;
    _isPruning = false;
    _error = null;
    _isGenerating = _isTranscribing || _isSynthesizingSpeech;
    _settings = copiedSettings;
    _rebuildDeclaredToolsFromSettings();

    _conversations.insert(
      0,
      _conversationStateService.createEmptyConversation(
        id: id,
        settings: copiedSettings,
      ),
    );
    _activeConversationId = id;

    if (_chatService.engine.isReady && _isLoaded) {
      _session?.reset();
      _session = _chatSessionService.createSession(
        engine: _chatService.engine,
        contextSize: _settings.contextSize,
        enforcedContextSize: _contextLimit,
        systemPrompt: _sessionSystemPrompt(),
      );
    } else {
      _session = null;
    }

    notifyListeners();
  }

  Future<void> switchConversation(String conversationId) async {
    if (conversationId == _activeConversationId) {
      return;
    }

    final index = _conversations.indexWhere((c) => c.id == conversationId);
    if (index < 0) {
      return;
    }

    final hadActiveGeneration = _activeGenerationOperationId != null;
    _invalidateActiveVoiceQuestion(releaseGeneration: true);
    _invalidateActiveGeneration(cancelNative: true);
    if (hadActiveGeneration) {
      _removeEmptyAssistantPlaceholder();
      _restoreSessionFromMessages();
    }
    await _cancelAndAwaitAudioRecording();
    await cancelLiveSpeechTranscription();
    await _cancelAndAwaitActiveTranscription();
    await _cancelAndAwaitActiveTextToSpeech();
    _clearTextToSpeechOutput();

    _syncActiveConversationSnapshot();
    final target = _conversations[index];

    _activeConversationId = target.id;
    _settings = target.settings;
    _rebuildDeclaredToolsFromSettings();
    _messages
      ..clear()
      ..addAll(target.messages);
    _currentTokens = target.currentTokens;
    _isPruning = target.isPruning;
    _stagedParts.clear();
    _error = null;
    _isGenerating = false;

    final targetModelPath = _settings.modelPath;
    final targetMmprojPath = _settings.mmprojPath;
    final requiresLoad =
        targetModelPath != null &&
        targetModelPath.isNotEmpty &&
        (!_isLoaded ||
            _loadedModelPath != targetModelPath ||
            (_loadedMmprojPath ?? '') != (targetMmprojPath ?? ''));

    if (requiresLoad) {
      await loadModel();
      return;
    }

    if (targetModelPath == null || targetModelPath.isEmpty) {
      _session = null;
      _isLoaded = false;
      _resetRuntimeCapabilities();
      _clearRuntimeDiagnostics();
      notifyListeners();
      return;
    }

    _isLoaded = _chatService.engine.isReady;
    _restoreSessionFromMessages();
    notifyListeners();
  }

  Future<void> deleteConversation(String conversationId) async {
    final index = _conversations.indexWhere((c) => c.id == conversationId);
    if (index < 0) {
      return;
    }

    final wasActive = _activeConversationId == conversationId;
    _conversations.removeAt(index);
    _cudaFallbackByConversation.remove(conversationId);

    if (_conversations.isEmpty) {
      createConversation();
      return;
    }

    if (!wasActive) {
      notifyListeners();
      return;
    }

    await switchConversation(_conversations.first.id);
  }

  void _rebuildDeclaredToolsFromSettings() {
    final raw = _toolDeclarationService.normalizeDeclarations(
      _settings.toolDeclarations,
    );
    try {
      _declaredTools = _toolDeclarationService.parseDefinitions(
        raw,
        handlerFor: _hostToolService.handlerFor,
      );
      _toolDeclarationsError = null;
    } catch (error) {
      _declaredTools = const <ToolDefinition>[];
      _toolDeclarationsError = _toolDeclarationService.formatError(
        error,
        fallback: 'Tool declarations are invalid.',
      );
    }
  }

  Future<void> _init() async {
    _settings = await _settingsService.loadSettings();
    _liveSpeechEnabled = await _settingsService.loadLiveSpeechEnabled();
    _selectedLiveSpeechModel = LiveSpeechModel.byId(
      await _settingsService.loadLiveSpeechModelId(),
    );
    if (_liveSpeechEnabled) {
      await refreshLiveSpeechModel();
    }
    _rebuildDeclaredToolsFromSettings();
    final index = _conversationStateService.activeConversationIndex(
      conversations: _conversations,
      activeConversationId: _activeConversationId,
    );
    if (index >= 0) {
      _conversations[index] = _conversations[index].copyWith(
        settings: _settings,
      );
    }

    String? availableBackendInfo;
    String? activeBackendInfo;
    try {
      availableBackendInfo = await _chatService.engine.getAvailableBackends();
    } catch (e) {
      _logDart(LlamaLogLevel.warn, "Error fetching available backends: $e");
    }

    try {
      activeBackendInfo = await _chatService.engine.getBackendName();
    } catch (e) {
      _logDart(LlamaLogLevel.warn, "Error fetching active backend: $e");
    }

    if (availableBackendInfo != null) {
      _availableDevices = BackendUtils.parseBackendDevices(
        availableBackendInfo,
      );
    }

    final backendInfoForLabel = activeBackendInfo ?? availableBackendInfo;
    if (backendInfoForLabel != null) {
      _activeBackend = BackendUtils.deriveActiveBackendLabel(
        backendInfoForLabel,
        runtime: _chatService.engine.runtime,
        preferredBackend: _settings.preferredBackend,
        gpuLayers: _settings.gpuLayers,
      );
    } else {
      _activeBackend = _settings.preferredBackend == GpuBackend.cpu
          ? 'CPU'
          : _settings.preferredBackend.name.toUpperCase();
    }
    _syncActiveConversationSnapshot(touchUpdatedAt: false);
    notifyListeners();
  }

  void _logDart(LlamaLogLevel level, String message) {
    final configured = _settings.logLevel;
    if (configured == LlamaLogLevel.none || level.index < configured.index) {
      return;
    }
    debugPrint(message);
  }

  bool _isRemoteUrl(String? value) {
    if (value == null || value.isEmpty) {
      return false;
    }
    final uri = Uri.tryParse(value);
    return uri != null && (uri.scheme == 'http' || uri.scheme == 'https');
  }

  bool _isLiteRtLmModelPath(String? value) {
    if (value == null || value.isEmpty) {
      return false;
    }
    return ModelFormat.fromPath(value) == ModelFormat.liteRtLm;
  }

  bool _webCachePrefetchWouldPersistSensitiveUrl() {
    return hasPersistentCacheSensitiveUrlParts(_settings.modelPath ?? '');
  }

  String _filenameFromPathOrUrl(
    String value, {
    String fallback = 'model.gguf',
  }) {
    final uri = Uri.tryParse(value);
    final path = (uri?.hasScheme ?? false) ? uri!.path : value;
    final normalized = path.replaceAll('\\', '/');
    final pieces = normalized.split('/').where((part) => part.isNotEmpty);
    final filename = pieces.isEmpty ? fallback : pieces.last;
    return filename.isEmpty ? fallback : filename;
  }

  DownloadableModel? _downloadableModelForCurrentSettings() {
    final modelPath = _settings.modelPath;
    if (!_isRemoteUrl(modelPath)) {
      return null;
    }

    return DownloadableModel(
      name: _filenameFromPathOrUrl(modelPath!),
      description: 'Chat startup model cache prefetch',
      url: modelPath,
      filename: _filenameFromPathOrUrl(modelPath),
      sizeBytes: 0,
    );
  }

  bool _sameLocalPath(String first, String second) {
    return p.equals(
      p.normalize(p.absolute(first)),
      p.normalize(p.absolute(second)),
    );
  }

  Future<bool> _isRelocatableIosCatalogPath(
    String configuredPath, {
    required String expectedFilename,
  }) async {
    if (kIsWeb ||
        defaultTargetPlatform != TargetPlatform.iOS ||
        !p.isAbsolute(configuredPath) ||
        !p.equals(p.basename(configuredPath), expectedFilename) ||
        await File(configuredPath).exists()) {
      return false;
    }

    final components = p
        .normalize(configuredPath)
        .split(p.separator)
        .where((component) => component.isNotEmpty)
        .toList(growable: false);
    if (components.length < 10) {
      return false;
    }
    final tail = components.sublist(components.length - 10);
    return p.equals(tail[0], 'var') &&
        p.equals(tail[1], 'mobile') &&
        p.equals(tail[2], 'Containers') &&
        p.equals(tail[3], 'Data') &&
        p.equals(tail[4], 'Application') &&
        tail[5].isNotEmpty &&
        p.equals(tail[6], 'Library') &&
        p.equals(tail[7], 'Caches') &&
        p.equals(tail[8], 'models') &&
        p.equals(tail[9], expectedFilename);
  }

  Future<void> _preflightManagedCatalogModel() async {
    final configuredModelPath = _settings.modelPath?.trim();
    if (kIsWeb ||
        configuredModelPath == null ||
        configuredModelPath.isEmpty ||
        !p.isAbsolute(configuredModelPath) ||
        _isRemoteUrl(configuredModelPath)) {
      return;
    }

    final configuredFilename = p.basename(configuredModelPath);
    final matchingCatalogModels = <DownloadableModel>[];
    for (final candidate in DownloadableModel.defaultModels) {
      final source = candidate.modelSource;
      if (source is RemoteModelAssetSource &&
          p.equals(source.filename, configuredFilename)) {
        matchingCatalogModels.add(candidate);
      }
    }
    if (matchingCatalogModels.isEmpty) {
      return;
    }

    final modelsDir = await _modelService.getModelsDirectory();
    DownloadableModel? catalogModel;
    var shouldRelocateModelPath = false;
    for (final candidate in matchingCatalogModels) {
      final source = candidate.modelSource as RemoteModelAssetSource;
      final managedPath = p.join(modelsDir, source.filename);
      if (_sameLocalPath(configuredModelPath, managedPath)) {
        catalogModel = candidate;
        break;
      }
      if (await _isRelocatableIosCatalogPath(
        configuredModelPath,
        expectedFilename: source.filename,
      )) {
        catalogModel = candidate;
        shouldRelocateModelPath = true;
        break;
      }
    }
    if (catalogModel == null) {
      return;
    }

    final cacheState = await _modelService.getModelCacheState(catalogModel);
    if (!cacheState.model.isAvailable || cacheState.model.sharedPath != null) {
      throw LlamaModelException(
        'The cached ${catalogModel.name} model is incomplete or does not '
        'match the pinned catalog artifact. Open Manage models, remove its '
        'cached assets, and download it again.',
      );
    }

    final projectorSource = catalogModel.multimodalProjectorSource;
    final configuredProjectorPath = _settings.mmprojPath?.trim();
    var shouldRelocateProjectorPath = false;
    var usesManagedCatalogProjector = false;
    String? managedProjectorPath;
    if (projectorSource is RemoteModelAssetSource &&
        configuredProjectorPath != null &&
        configuredProjectorPath.isNotEmpty) {
      managedProjectorPath = p.join(modelsDir, projectorSource.filename);
      usesManagedCatalogProjector = _sameLocalPath(
        configuredProjectorPath,
        managedProjectorPath,
      );
      if (!usesManagedCatalogProjector) {
        shouldRelocateProjectorPath = await _isRelocatableIosCatalogPath(
          configuredProjectorPath,
          expectedFilename: projectorSource.filename,
        );
        usesManagedCatalogProjector = shouldRelocateProjectorPath;
      }
    }
    if (usesManagedCatalogProjector &&
        (!(cacheState.multimodalProjector?.isAvailable ?? false) ||
            cacheState.multimodalProjector?.sharedPath != null)) {
      throw LlamaModelException(
        'The cached ${catalogModel.name} multimodal projector is incomplete '
        'or does not match the pinned catalog artifact. Open Manage models, '
        'remove its cached assets, and download it again.',
      );
    }

    final catalogSizeBytes = catalogModel.sizeBytesFor(web: false);
    final usesCompleteManagedCatalogProfile =
        projectorSource == null || usesManagedCatalogProjector;
    final shouldUpdateSizeHint =
        usesCompleteManagedCatalogProfile &&
        catalogSizeBytes > 0 &&
        _settings.modelBytesHint != catalogSizeBytes;
    if (shouldRelocateModelPath ||
        shouldRelocateProjectorPath ||
        shouldUpdateSizeHint) {
      _settings = _settings.copyWith(
        modelPath: shouldRelocateModelPath
            ? p.join(
                modelsDir,
                (catalogModel.modelSource as RemoteModelAssetSource).filename,
              )
            : _settings.modelPath,
        mmprojPath: shouldRelocateProjectorPath
            ? managedProjectorPath
            : _settings.mmprojPath,
        modelBytesHint: shouldUpdateSizeHint
            ? catalogSizeBytes
            : _settings.modelBytesHint,
      );
      _syncActiveConversationSnapshot(touchUpdatedAt: false);
      await _saveSettingsNow();
    }
  }

  void _cancelActiveModelPrefetch() {
    final cancelToken = _activeModelPrefetchCancelToken;
    if (cancelToken != null && !cancelToken.isCancelled) {
      cancelToken.cancel('Model prefetch cancelled');
    }
    _activeModelPrefetchCancelToken = null;
  }

  void _resetRuntimeCapabilities() {
    _supportsVision = false;
    _supportsAudio = false;
    _mmprojLoaded = false;
    _templateSupportsTools = true;
    _toolCallingUnsupportedReason = null;
    _thinkingControlsSupported = true;
    _engineCapabilities = noEngineCapabilities;
  }

  void _clearRuntimeDiagnostics() {
    _runtimeGpuLayers = null;
    _runtimeThreads = null;
    _runtimeThreadPoolSize = null;
    _runtimeExecution = null;
    _runtimeCoreVariant = null;
    _runtimeWorkerFallbackReason = null;
    _runtimeNotes = null;
    _runtimeModelSource = null;
    _runtimeModelCacheState = null;
  }

  void _clearGenerationMetrics() {
    _lastPromptTokens = null;
    _lastCachedPromptTokens = null;
    _lastCompletionTokens = null;
    _lastFirstTokenLatencyMs = null;
    _lastGenerationLatencyMs = null;
    _lastTokensPerSecond = null;
    _lastDecodeTokensPerSecond = null;
    _lastNativePromptEvalMs = null;
    _lastNativeEvalMs = null;
    _lastNativeSampleMs = null;
    _lastNativePromptEvalTokens = null;
    _lastNativeEvalTokens = null;
    _lastNativeReusedGraphs = null;
  }

  void _clearLoadedRuntimeState({String? activeBackend, int? contextLimit}) {
    _isLoaded = false;
    if (activeBackend != null) {
      _activeBackend = activeBackend;
    }
    if (contextLimit != null) {
      _contextLimit = contextLimit;
    }
    _loadedModelPath = null;
    _loadedMmprojPath = null;
    _resetRuntimeCapabilities();
    _clearRuntimeDiagnostics();
    _clearGenerationMetrics();
  }

  Future<bool> _prefetchWebRemoteModelIfNeeded(
    void Function(double value, {String? backendLabel, bool forceNotify})
    updateLoadingUi,
  ) async {
    if (!_enableWebModelPrefetch || !_isRemoteUrl(_settings.modelPath)) {
      return false;
    }
    if (_webCachePrefetchWouldPersistSensitiveUrl()) {
      updateLoadingUi(
        0.14,
        backendLabel:
            'Browser cache skipped for credentialed URL; loading from network...',
        forceNotify: true,
      );
      return false;
    }
    if (_modelService is! model_service.WebCachePrefetchModelService) {
      return false;
    }
    final prefetchService =
        _modelService as model_service.WebCachePrefetchModelService;
    if (!await prefetchService.supportsWebCachePrefetch()) {
      return false;
    }

    final model = _downloadableModelForCurrentSettings();
    if (model == null) {
      return false;
    }

    final cancelToken = CancelToken();
    _activeModelPrefetchCancelToken = cancelToken;
    final modelsDir = await _modelService.getModelsDirectory();
    Object? downloadError;
    var completed = false;

    try {
      updateLoadingUi(
        0.14,
        backendLabel: 'Downloading model 0%',
        forceNotify: true,
      );

      await _modelService.downloadModel(
        model: model,
        modelsDir: modelsDir,
        cancelToken: cancelToken,
        onProgress: (progress) {
          if (cancelToken.isCancelled || _isDisposed) {
            return;
          }
          final normalized = progress.clamp(0.0, 1.0);
          updateLoadingUi(
            0.14 + (normalized * 0.58),
            backendLabel:
                'Downloading model ${(normalized * 100).toStringAsFixed(0)}%',
            forceNotify: normalized >= 1.0,
          );
        },
        onProgressDetail: (progress) {
          if (cancelToken.isCancelled || _isDisposed) {
            return;
          }
          final normalized = progress.overallProgress.clamp(0.0, 1.0);
          updateLoadingUi(
            0.14 + (normalized * 0.58),
            backendLabel:
                'Downloading model ${(normalized * 100).toStringAsFixed(0)}%',
            forceNotify: normalized >= 1.0,
          );
        },
        onSuccess: (_) {
          completed = true;
        },
        onError: (error) {
          downloadError = error;
        },
      );
    } finally {
      if (identical(_activeModelPrefetchCancelToken, cancelToken)) {
        _activeModelPrefetchCancelToken = null;
      }
    }

    if (cancelToken.isCancelled) {
      throw DioException(
        requestOptions: RequestOptions(path: 'web-cache-prefetch'),
        type: DioExceptionType.cancel,
        message: 'Model prefetch cancelled',
      );
    }
    if (downloadError != null) {
      if (_isNonFatalWebCachePrefetchFailure(downloadError!)) {
        updateLoadingUi(
          0.14,
          backendLabel: 'Browser cache unavailable; loading from network...',
          forceNotify: true,
        );
        return false;
      }
      throw downloadError!;
    }
    if (!completed) {
      throw Exception('Model download did not complete.');
    }

    updateLoadingUi(
      0.72,
      backendLabel: _isLiteRtLmModelPath(_settings.modelPath)
          ? 'Preparing LiteRT-LM runtime...'
          : 'Preparing WebGPU runtime...',
      forceNotify: true,
    );
    return true;
  }

  ({Future<void> ready, Completer<void> done}) _queueEngineWork() {
    final work = (ready: _engineWork, done: Completer<void>());
    _engineWork = work.done.future;
    return work;
  }

  Future<ModelLoadResult> loadModel() async {
    if (_isDisposed) return ModelLoadResult.skipped;
    final pending = _modelLoad;
    if (pending != null &&
        (!pending.verifying ||
            (pending.matches(_settings) &&
                !pending.cancellation.isCancelled))) {
      return ModelLoadResult.skipped;
    }

    _sharedModelIntegrityError = null;
    if (_settings.modelPath == null || _settings.modelPath!.isEmpty) {
      _error = 'Model path not set. Please configure in settings.';
      _syncActiveConversationSnapshot(touchUpdatedAt: false);
      notifyListeners();
      return ModelLoadResult.failed;
    }

    pending?.cancellation.cancel();
    final request = _modelLoad = _ModelLoadRequest(_settings);
    _projectorLoadGeneration++;
    _projectorVerification?.cancel();
    bool ownsLoad() =>
        !_isDisposed &&
        identical(_modelLoad, request) &&
        !request.cancellation.isCancelled;
    bool verifiesCurrentPaths() => ownsLoad() && request.matches(_settings);
    ({Future<void> ready, Completer<void> done})? engineWork;
    var initializingEngine = false;

    _isInitializing = true;
    _isLoaded = false;
    _error = null;
    _loadingProgress = 0.0;
    _activeBackend = 'Loading model...';
    _resetRuntimeCapabilities();
    _clearRuntimeDiagnostics();
    _clearGenerationMetrics();
    notifyListeners();

    DateTime lastProgressNotifyAt = DateTime.now();
    double lastProgressNotified = 0.0;

    void updateLoadingUi(
      double value, {
      String? backendLabel,
      bool forceNotify = false,
    }) {
      if (!ownsLoad()) return;
      final double clamped = value.clamp(0.0, 1.0);
      var changed = false;

      if (clamped > _loadingProgress) {
        _loadingProgress = clamped;
        changed = true;
      }

      if (backendLabel != null) {
        _activeBackend = backendLabel;
        changed = true;
      }

      if (!changed) {
        return;
      }

      final now = DateTime.now();
      final shouldNotify =
          forceNotify ||
          _loadingProgress >= 1.0 ||
          (_loadingProgress - lastProgressNotified) >= 0.01 ||
          now.difference(lastProgressNotifyAt) >=
              const Duration(milliseconds: 80);

      if (!shouldNotify) {
        return;
      }

      lastProgressNotifyAt = now;
      lastProgressNotified = _loadingProgress;
      notifyListeners();
    }

    updateLoadingUi(0.04, forceNotify: true);

    updateLoadingUi(0.1);

    try {
      await _cancelAndAwaitAudioRecording();
      if (!ownsLoad()) return ModelLoadResult.skipped;
      await _cancelAndAwaitActiveTextToSpeech();
      if (!ownsLoad()) return ModelLoadResult.skipped;
      request.verifying = !kIsWeb && !_enableWebModelPrefetch;
      await _preflightManagedCatalogModel();
      if (!ownsLoad()) return ModelLoadResult.skipped;
      request.verifying = false;

      await LlamaLogging.configure(
        level: _settings.logLevel,
        nativeLevel: _settings.nativeLogLevel,
      );
      if (!ownsLoad()) return ModelLoadResult.skipped;

      final preparation = _queueEngineWork();
      try {
        await preparation.ready;
        if (!ownsLoad()) return ModelLoadResult.skipped;
        if (_chatService.engine.isReady) {
          await _chatService.unloadModel();
          if (!ownsLoad()) return ModelLoadResult.skipped;
        }

        // Measure headroom after unloading the previous model.
        if (!_isLiteRtLmModelPath(_settings.modelPath) &&
            _settings.preferredBackend == GpuBackend.auto &&
            (_settings.autoTuneModelParams ||
                _settings.gpuLayers == 32 ||
                _settings.gpuLayers >= 99)) {
          await estimateDynamicSettings();
          if (!ownsLoad()) return ModelLoadResult.skipped;
        }
      } finally {
        preparation.done.complete();
      }
      updateLoadingUi(0.14);

      // On web the LiteRT-LM backend downloads + initializes the model through
      // @litert-lm/core and only reports 0%/100%, so a percentage would sit at
      // "0%" for the whole download and look frozen. Show an honest
      // indeterminate message there. Native/local .litertlm loads read from a
      // file path (no download), so they keep the generic progress label.
      final isLiteRtLmLoad =
          kIsWeb && _isLiteRtLmModelPath(_settings.modelPath);
      final prefetchedWebModel = await _prefetchWebRemoteModelIfNeeded(
        updateLoadingUi,
      );
      if (!ownsLoad()) return ModelLoadResult.skipped;
      final modelLoadStart = prefetchedWebModel ? 0.72 : 0.14;
      final modelLoadSpan = prefetchedWebModel ? 0.12 : 0.7;
      const liteRtLmLoadingLabel =
          'Downloading and initializing model (first load may take a while)...';
      const liteRtLmCachedLoadingLabel =
          'Initializing cached LiteRT-LM model...';
      if (prefetchedWebModel) {
        updateLoadingUi(
          modelLoadStart,
          backendLabel: isLiteRtLmLoad
              ? liteRtLmCachedLoadingLabel
              : 'Loading model into memory...',
          forceNotify: true,
        );
      } else if (isLiteRtLmLoad) {
        updateLoadingUi(
          modelLoadStart,
          backendLabel: liteRtLmLoadingLabel,
          forceNotify: true,
        );
      }

      if (isLiteRtLmLoad) {
        await Future<void>.delayed(Duration.zero);
        if (!ownsLoad()) return ModelLoadResult.skipped;
      }

      final loadSettings = request.settings = _settings;
      String? liteRtLmCacheDir;
      if (_modelService
          case final model_service.SharedPinnedModelVerifier verifier) {
        request.verifying = true;
        liteRtLmCacheDir = await verifier.verifySharedPinnedAssets(
          modelPath: loadSettings.modelPath?.trim(),
          projectorPath: loadSettings.mmprojPath?.trim(),
          cancelToken: request.cancellation,
        );
      }
      if (!verifiesCurrentPaths()) return ModelLoadResult.skipped;
      engineWork = _queueEngineWork();
      await engineWork.ready;
      if (!verifiesCurrentPaths()) return ModelLoadResult.skipped;
      request.verifying = false;
      initializingEngine = true;
      final eagerLoadMmproj =
          loadSettings.mmprojPath?.trim().isNotEmpty ?? false;
      await _chatService.init(
        loadSettings,
        liteRtLmCacheDir: liteRtLmCacheDir,
        eagerLoadMultimodalProjector: eagerLoadMmproj,
        eagerWarmUpLiteRtLmRuntime: !isLiteRtLmLoad,
        onProgress: (progress) {
          final normalized = progress.clamp(0.0, 1.0);
          final staged = modelLoadStart + (normalized * modelLoadSpan);
          final String backendLabel;
          if (prefetchedWebModel && isLiteRtLmLoad) {
            backendLabel = liteRtLmCachedLoadingLabel;
          } else if (prefetchedWebModel) {
            backendLabel =
                'Loading model into memory ${(normalized * 100).toStringAsFixed(0)}%';
          } else if (isLiteRtLmLoad) {
            // Avoid a misleading "0%" stuck for the whole load.
            backendLabel = liteRtLmLoadingLabel;
          } else {
            backendLabel =
                'Loading model ${(normalized * 100).toStringAsFixed(0)}%';
          }
          updateLoadingUi(staged, backendLabel: backendLabel);
        },
      );

      if (!ownsLoad()) return ModelLoadResult.skipped;
      final cudaFallback = _chatService.cudaFallbackNotice;
      updateLoadingUi(0.72);

      if (!_chatService.engine.isReady) {
        throw Exception('Engine initialization did not complete.');
      }

      final contextLimit = await _chatService.engine.getContextSize();
      final availableBackendInfo = await _getAvailableBackendInfoBestEffort();
      final activeBackendInfo = await _getBackendInfoBestEffort();
      final metadata = await _chatService.engine.getMetadata();
      final runtimeSupportsVision = await _chatService.engine.supportsVision;
      final runtimeSupportsAudio = await _chatService.engine.supportsAudio;
      final capabilities = await _chatService.engine.capabilities;
      final runtimeGpuLayers = await _getResolvedGpuLayersBestEffort();
      if (!ownsLoad()) return ModelLoadResult.skipped;

      _contextLimit = contextLimit;
      _session = _chatSessionService.createSession(
        engine: _chatService.engine,
        contextSize: _settings.contextSize,
        enforcedContextSize: _contextLimit,
        systemPrompt: _sessionSystemPrompt(),
      );
      if (availableBackendInfo != null) {
        _availableDevices = BackendUtils.parseBackendDevices(
          availableBackendInfo,
        );
      }

      final backendInfoForLabel = activeBackendInfo ?? availableBackendInfo;
      final loadBackend = cudaFallback == null
          ? loadSettings.preferredBackend
          : GpuBackend.auto;
      if (backendInfoForLabel != null) {
        _activeBackend = BackendUtils.deriveActiveBackendLabel(
          backendInfoForLabel,
          runtime: _chatService.engine.runtime,
          preferredBackend: loadBackend,
          gpuLayers: _settings.gpuLayers,
        );
      } else {
        _activeBackend = loadBackend == GpuBackend.cpu
            ? 'CPU'
            : loadBackend.name.toUpperCase();
      }

      _mmprojLoaded = eagerLoadMmproj;
      final inferredCapabilities = _inferMultimodalCapabilities(metadata);
      _engineCapabilities = capabilities;
      final declaredDirectVision =
          _settings.directMediaInput && _settings.modelSupportsVision;
      final declaredDirectAudio =
          _settings.directMediaInput && _settings.modelSupportsAudio;
      _supportsVision =
          runtimeSupportsVision ||
          declaredDirectVision ||
          (!_mmprojLoaded && inferredCapabilities.supportsVision);
      _supportsAudio =
          runtimeSupportsAudio ||
          declaredDirectAudio ||
          (!_mmprojLoaded && inferredCapabilities.supportsAudio);
      _updateThinkingControlSupport(metadata);
      _updateToolTemplateSupport(metadata);
      updateLoadingUi(0.9);

      final runtimeDiagnostics = _runtimeProfileService.buildDiagnostics(
        metadata: metadata,
      );
      _runtimeGpuLayers =
          runtimeGpuLayers ?? runtimeDiagnostics.runtimeGpuLayers;
      _runtimeThreads = runtimeDiagnostics.runtimeThreads;
      _runtimeThreadPoolSize = runtimeDiagnostics.runtimeThreadPoolSize;
      _runtimeExecution = runtimeDiagnostics.runtimeExecution;
      _runtimeCoreVariant = runtimeDiagnostics.runtimeCoreVariant;
      _runtimeWorkerFallbackReason =
          runtimeDiagnostics.runtimeWorkerFallbackReason;
      _runtimeNotes = runtimeDiagnostics.runtimeNotes;
      _runtimeModelSource = runtimeDiagnostics.runtimeModelSource;
      _runtimeModelCacheState = runtimeDiagnostics.runtimeModelCacheState;
      _publishWebRuntimeDiagnosticsHints();

      if (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          (_runtimeGpuLayers ?? 0) > 0 &&
          _activeBackend.toUpperCase().contains('VULKAN')) {
        _addInfoMessage(
          'Android Vulkan stability mode is active. Prompt batching is reduced to avoid driver crashes, so first-token latency can be higher.',
        );
      }

      final normalizedModelPath = (_settings.modelPath ?? '').toLowerCase();
      final isGemma4 =
          normalizedModelPath.contains('gemma-4') ||
          normalizedModelPath.contains('gemma_4') ||
          normalizedModelPath.contains('gemma4');
      if (isGemma4 &&
          _settings.modelSupportsAudio &&
          _mmprojLoaded &&
          _supportsVision &&
          !_supportsAudio) {
        _addInfoMessage(
          'This Gemma 4 GGUF projector currently exposes vision only in the '
          'llama.cpp mtmd runtime. Image input is available, but audio input is disabled.',
        );
      }

      if (cudaFallback == null) {
        _cudaFallbackByConversation.remove(_activeConversationId);
      } else if (_cudaFallbackByConversation[_activeConversationId] !=
          cudaFallback) {
        _cudaFallbackByConversation[_activeConversationId] = cudaFallback;
        _addInfoMessage(cudaFallback);
      }
      _addInfoMessage('Model loaded successfully! Ready to chat.');
      _isLoaded = true;
      _loadedModelPath = loadSettings.modelPath;
      _loadedMmprojPath = loadSettings.mmprojPath;
      _restoreSessionFromMessages();
      _syncActiveConversationSnapshot(touchUpdatedAt: false);
      updateLoadingUi(1.0, forceNotify: true);
      return ownsLoad() ? ModelLoadResult.loaded : ModelLoadResult.skipped;
    } catch (e, stackTrace) {
      if (!ownsLoad() || (request.verifying && !request.matches(_settings))) {
        return ModelLoadResult.skipped;
      }
      final displayError = _formatDisplayError(e);
      if (e is model_service.SharedModelIntegrityException) {
        _sharedModelIntegrityError = e.message;
      }
      _logDart(LlamaLogLevel.error, 'Error loading model: $displayError');
      _logDart(LlamaLogLevel.debug, stackTrace.toString());
      _error = displayError;
      _loadedModelPath = null;
      _loadedMmprojPath = null;
      _resetRuntimeCapabilities();
      return ModelLoadResult.failed;
    } finally {
      var cleanupFailed = false;
      try {
        if (!_isDisposed &&
            !ownsLoad() &&
            !request.unloadQueued &&
            (initializingEngine ||
                (identical(_modelLoad, request) &&
                    _chatService.engine.isReady))) {
          final work = engineWork ??= _queueEngineWork();
          await work.ready;
          if (!_isDisposed &&
              !request.unloadQueued &&
              (initializingEngine || identical(_modelLoad, request))) {
            await _chatService.unloadModel();
          }
        }
      } catch (_) {
        cleanupFailed = true;
        _logDart(LlamaLogLevel.warn, 'Could not unload an obsolete model.');
      } finally {
        engineWork?.done.complete();
        if (identical(_modelLoad, request)) {
          _modelLoad = null;
          _isInitializing = false;
          if (!_isDisposed) {
            if (request.cancellation.isCancelled ||
                (request.verifying && !request.matches(_settings))) {
              _loadingProgress = 0.0;
              if (cleanupFailed && _chatService.engine.isReady) {
                _isLoaded = true;
              } else {
                _clearLoadedRuntimeState(
                  activeBackend: 'Unloaded',
                  contextLimit: 0,
                );
              }
            }
            notifyListeners();
          }
        }
      }
    }
  }

  bool _isNonFatalWebCachePrefetchFailure(Object error) {
    final normalized = error.toString().toLowerCase();
    if (normalized.contains('browser cache prefetch skipped') &&
        normalized.contains('credentialed')) {
      return true;
    }
    final mentionsCache =
        normalized.contains('browser cache') ||
        normalized.contains('cachestorage') ||
        normalized.contains('cache storage') ||
        normalized.contains('model cache') ||
        normalized.contains('quota');
    final mentionsStoreFailure =
        normalized.contains('failed to store') ||
        normalized.contains('store_failed') ||
        normalized.contains('storage') ||
        normalized.contains('quota') ||
        normalized.contains('quotaexceeded');
    return mentionsCache && mentionsStoreFailure;
  }

  String _redactPotentiallySensitiveUrls(String text) {
    final urlPattern = RegExp(r'''https?:\/\/[^\s\])}>"']+''');
    return text.replaceAllMapped(urlPattern, (match) {
      final value = match.group(0)!;
      final uri = Uri.tryParse(value);
      if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
        return value;
      }
      final redacted = Uri(
        scheme: uri.scheme,
        host: uri.host,
        port: uri.hasPort ? uri.port : null,
        path: uri.path,
      );
      return redacted.toString();
    });
  }

  String _formatDisplayError(Object error) {
    final raw = _redactPotentiallySensitiveUrls(error.toString().trim());
    const prefixes = <String>['LlamaException: ', 'Exception: '];
    for (final prefix in prefixes) {
      if (raw.startsWith(prefix)) {
        return raw.substring(prefix.length).trim();
      }
    }
    return raw;
  }

  String? _mediaLoadErrorMessage(Object error) {
    if (error is! LlamaInferenceException) return null;
    final match = _mediaLoadErrorPrefix.firstMatch(error.message);
    if (match == null) return null;

    final message = _redactPotentiallySensitiveUrls(error.message);
    if (match.namedGroup('decodeModality') == 'audio') {
      return '$message Voice-note containers like `.m4a` can fail here. '
          'Try converting the clip to `.wav` and retrying.';
    }
    return message;
  }

  void clearConversation() {
    _cudaFallbackByConversation.remove(_activeConversationId);
    unawaited(_cancelAndAwaitAudioRecording());
    final wasSynthesizingSpeech = _isSynthesizingSpeech;
    _invalidateActiveTextToSpeech(clearOutput: true);
    _invalidateActiveVoiceQuestion(releaseGeneration: true);
    _invalidateActiveGeneration(cancelNative: true);
    final wasTranscribing = _isTranscribing;
    _invalidateActiveTranscription();
    _messages.clear();
    _session?.reset();
    _session = _chatService.engine.isReady && _isLoaded
        ? _chatSessionService.createSession(
            engine: _chatService.engine,
            contextSize: _settings.contextSize,
            enforcedContextSize: _contextLimit,
            systemPrompt: _sessionSystemPrompt(),
          )
        : null;
    _currentTokens = 0;
    _isPruning = false;
    _isGenerating = wasTranscribing || wasSynthesizingSpeech;
    _stagedParts.clear();
    _clearGenerationMetrics();
    _messages.add(
      ChatMessage(
        text: 'Conversation cleared. Ready for a new topic!',
        isUser: false,
        isInfo: true,
      ),
    );
    _syncActiveConversationSnapshot();
    notifyListeners();
  }

  Future<void> sendMessage(String text) async {
    if (_isGenerating ||
        _isTranscribing ||
        hasActiveAudioRecording ||
        _session == null) {
      return;
    }

    if (!_chatService.engine.isReady) {
      _messages.add(
        ChatMessage(
          text: 'Model is not ready yet. Please reload and try again.',
          isUser: false,
          isInfo: true,
        ),
      );
      notifyListeners();
      return;
    }

    final parts = List<LlamaContentPart>.from(_stagedParts);
    // Don't add text here - ChatSession.chat will handle it

    if (parts.isEmpty && text.isEmpty) return;

    final generationContext = _beginGeneration();
    if (generationContext == null) {
      return;
    }
    var generationStarted = false;
    try {
      if (_settings.singleTurnMode) {
        generationContext.session.reset();
      }

      if (!await _ensureMultimodalProjectorForMedia(parts) ||
          !_generationContextMatches(generationContext)) {
        return;
      }

      // For UI display, include text in parts
      final displayParts = [
        ...parts,
        if (text.isNotEmpty) LlamaTextContent(text),
      ];
      final userMsg = ChatMessage(
        text: text,
        isUser: true,
        parts: displayParts,
      );
      _messages.add(userMsg);
      _stagedParts.clear();
      _syncActiveConversationSnapshot();
      notifyListeners();

      await _yieldUiFrame();
      if (!_generationContextMatches(generationContext)) {
        return;
      }

      generationStarted = true;
      await _generateResponse(
        text,
        context: generationContext,
        parts: parts.isEmpty ? null : parts,
      );
    } finally {
      if (!generationStarted) {
        _releaseGeneration(generationContext);
      }
    }
  }

  /// Removes the latest plain assistant response and generates a replacement.
  Future<void> regenerateLastResponse() async {
    if (!canRegenerateLastResponse) return;

    final replacedTokenCount =
        _messages.last.generatedTokenCount ?? _messages.last.tokenCount ?? 0;
    var userIndex = -1;
    for (var index = _messages.length - 2; index >= 0; index--) {
      if (_messages[index].isUser && !_messages[index].isInfo) {
        userIndex = index;
        break;
      }
    }
    if (userIndex < 0) return;

    final userMessage = _messages[userIndex];
    final requestText = userMessage.parts
        ?.whereType<LlamaTextContent>()
        .map((part) => part.text)
        .where((text) => text.trim().isNotEmpty)
        .join('\n');
    final mediaParts = userMessage.parts
        ?.where((part) => part is! LlamaTextContent)
        .toList(growable: false);
    final expectedConversationRevision = _conversationRevision;
    final expectedModelPath = _settings.modelPath;
    final expectedMmprojPath = _settings.mmprojPath;
    final expectedConversationId = _activeConversationId;
    final expectedSession = _session;
    if (mediaParts != null &&
        mediaParts.isNotEmpty &&
        !await _ensureMultimodalProjectorForMedia(mediaParts)) {
      return;
    }
    if (expectedConversationRevision != _conversationRevision ||
        expectedModelPath != _settings.modelPath ||
        expectedMmprojPath != _settings.mmprojPath ||
        expectedConversationId != _activeConversationId ||
        !identical(expectedSession, _session)) {
      return;
    }

    _messages.removeLast();
    _currentTokens = math.max(0, _currentTokens - replacedTokenCount);
    _clearGenerationMetrics();

    final history = _settings.singleTurnMode
        ? const <ChatMessage>[]
        : _messages.take(userIndex);
    _session = _rebuildSession(history);
    final generationContext = _beginGeneration();
    if (generationContext == null) {
      return;
    }
    _syncActiveConversationSnapshot();
    notifyListeners();

    var generationStarted = false;
    try {
      await _yieldUiFrame();
      if (!_generationContextMatches(generationContext)) {
        return;
      }
      generationStarted = true;
      await _generateResponse(
        requestText == null || requestText.isEmpty
            ? userMessage.text
            : requestText,
        context: generationContext,
        parts: mediaParts == null || mediaParts.isEmpty ? null : mediaParts,
      );
    } finally {
      if (!generationStarted) {
        _releaseGeneration(generationContext);
      }
    }
  }

  Map<String, dynamic>? _thinkingTemplateKwargs() {
    if (usesLiteRtLmWeb ||
        (_settings.thinkingEnabled && _settings.thinkingBudgetTokens <= 0)) {
      return null;
    }

    final kwargs = <String, dynamic>{
      'enable_thinking': _settings.thinkingEnabled,
      'thinking': _settings.thinkingEnabled,
      'reasoning': _settings.thinkingEnabled,
    };

    if (_settings.thinkingBudgetTokens > 0) {
      kwargs['thinking_budget'] = _settings.thinkingBudgetTokens;
      kwargs['reasoning_budget'] = _settings.thinkingBudgetTokens;
      kwargs['max_thinking_tokens'] = _settings.thinkingBudgetTokens;
    }

    return kwargs;
  }

  // The render holds the request's single-call rule and tool schemas, which
  // the raw-output fallback needs to match the session's parse.
  Future<LlamaChatTemplateResult?> _renderTurnTemplate(
    ChatSession session,
    List<ToolDefinition>? tools,
  ) async {
    if (tools == null || tools.isEmpty) {
      return null;
    }

    final history = session.history;
    final requestHistory =
        history.isNotEmpty && history.last.role == LlamaChatRole.assistant
        ? history.sublist(0, history.length - 1)
        : history;
    final systemPrompt = session.systemPrompt;
    try {
      return await _chatService.engine.chatTemplate(
        [
          if (systemPrompt != null && systemPrompt.isNotEmpty)
            LlamaChatMessage.fromText(
              role: LlamaChatRole.system,
              text: systemPrompt,
            ),
          ...requestHistory.where(
            (message) => message.role != LlamaChatRole.system,
          ),
        ],
        tools: tools,
        toolChoice: ToolChoice.auto,
        parallelToolCalls: _requestParallelToolCalls,
        enableThinking: thinkingEnabled,
        chatTemplateKwargs: _thinkingTemplateKwargs(),
        includeTokenCount: false,
      );
    } catch (_) {
      return null;
    }
  }

  String? _sessionSystemPrompt() {
    if (!_settings.toolsEnabled) {
      return null;
    }

    return 'When function declarations are available, call tools only when '
        'they are needed. If no tool is needed, answer directly.';
  }

  bool _containsAnyNeedle(String haystack, List<String> needles) {
    for (final needle in needles) {
      if (haystack.contains(needle)) {
        return true;
      }
    }
    return false;
  }

  ({bool supportsVision, bool supportsAudio}) _inferMultimodalCapabilities(
    Map<String, String> metadata,
  ) {
    final mmprojPath = (_settings.mmprojPath ?? '').trim();
    if (mmprojPath.isEmpty) {
      return (supportsVision: false, supportsAudio: false);
    }

    final modelHint =
        '${_settings.modelPath ?? ''} ${_settings.mmprojPath ?? ''}'
            .toLowerCase();
    final metadataHint = metadata.entries
        .map((entry) => '${entry.key}:${entry.value}')
        .join(' ')
        .toLowerCase();

    const audioNeedles = <String>[
      'ultravox',
      'audio',
      'speech',
      'whisper',
      'conformer',
      'asr',
    ];
    const visionNeedles = <String>[
      'vision',
      'image',
      'qwen2vl',
      'qwen3vl',
      'llava',
      'glm4v',
      'internvl',
      'pixtral',
      'cogvlm',
      'minicpmv',
      'smolvlm',
      'lfm2-vl',
    ];

    final supportsAudio =
        _containsAnyNeedle(modelHint, audioNeedles) ||
        _containsAnyNeedle(metadataHint, audioNeedles);
    final supportsVision =
        _containsAnyNeedle(modelHint, visionNeedles) ||
        _containsAnyNeedle(metadataHint, visionNeedles) ||
        !supportsAudio;

    return (supportsVision: supportsVision, supportsAudio: supportsAudio);
  }

  Future<bool> _ensureMultimodalProjectorForMedia(
    List<LlamaContentPart> parts,
  ) async {
    final needsMultimodal = parts.any(
      (part) => part is LlamaImageContent || part is LlamaAudioContent,
    );
    if (!needsMultimodal) {
      return true;
    }

    if (_settings.directMediaInput) {
      final needsVision = parts.any((part) => part is LlamaImageContent);
      final needsAudio = parts.any((part) => part is LlamaAudioContent);
      final missing = <String>[
        if (needsVision && !_supportsVision) 'image',
        if (needsAudio && !_supportsAudio) 'audio',
      ];
      if (missing.isEmpty) {
        return true;
      }

      _addInfoMessage(
        'The active model backend does not support ${missing.join(' or ')} input on this platform.',
      );
      notifyListeners();
      return false;
    }

    if (_mmprojLoaded) {
      final runtimeSupportsVision = await _chatService.engine.supportsVision;
      final runtimeSupportsAudio = await _chatService.engine.supportsAudio;
      if (runtimeSupportsVision || runtimeSupportsAudio) {
        _supportsVision = runtimeSupportsVision;
        _supportsAudio = runtimeSupportsAudio;
        return true;
      }

      _mmprojLoaded = false;
    }

    if (!hasConfiguredMmproj) {
      _addInfoMessage(
        'This model was loaded without an mmproj. Configure a matching mmproj in Manage models to send media.',
      );
      notifyListeners();
      return false;
    }

    return _loadConfiguredMmproj(
      successMessage: 'Multimodal projector loaded on demand.',
      restoreSessionMedia: false,
    );
  }

  List<ToolDefinition>? _toolsForTurn() {
    if (!_settings.toolsEnabled || !_templateSupportsTools) {
      return null;
    }
    if (_declaredTools.isEmpty) {
      return null;
    }
    return _declaredTools;
  }

  Future<void> _yieldUiFrame() async {
    await Future<void>.delayed(Duration.zero);
    if (kIsWeb) {
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }

  _GenerationContext? _beginGeneration() {
    final session = _session;
    if (session == null || !_chatService.engine.isReady) {
      return null;
    }

    final operationId = ++_generationOperationSequence;
    final context = (
      operationId: operationId,
      conversationRevision: _conversationRevision,
      modelPath: _settings.modelPath,
      mmprojPath: _settings.mmprojPath,
      conversationId: _activeConversationId,
      session: session,
    );
    _activeGenerationOperationId = operationId;
    _isGenerating = true;
    return context;
  }

  bool _generationContextMatches(_GenerationContext context) =>
      _activeGenerationOperationId == context.operationId &&
      _isGenerating &&
      context.conversationRevision == _conversationRevision &&
      context.modelPath == _settings.modelPath &&
      context.mmprojPath == _settings.mmprojPath &&
      context.conversationId == _activeConversationId &&
      identical(context.session, _session);

  void _releaseGeneration(_GenerationContext context) {
    if (_activeGenerationOperationId != context.operationId) {
      return;
    }
    _activeGenerationOperationId = null;
    if (!_isTranscribing) {
      _isGenerating = false;
    }
    if (_generationIdentityMatches(context)) {
      _syncActiveConversationSnapshot();
    }
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  bool _generationIdentityMatches(_GenerationContext context) =>
      context.conversationRevision == _conversationRevision &&
      context.modelPath == _settings.modelPath &&
      context.mmprojPath == _settings.mmprojPath &&
      context.conversationId == _activeConversationId &&
      identical(context.session, _session);

  void _invalidateActiveGeneration({bool cancelNative = false}) {
    final hadActiveGeneration = _activeGenerationOperationId != null;
    _activeGenerationOperationId = null;
    if (cancelNative && hadActiveGeneration) {
      _chatService.cancelGeneration();
    }
    if (!_isTranscribing) {
      _isGenerating = false;
    }
  }

  Future<void> _generateResponse(
    String text, {
    required _GenerationContext context,
    List<LlamaContentPart>? parts,
    bool allowToolExecution = true,
    List<ToolDefinition>? turnTools,
  }) async {
    if (!_generationContextMatches(context)) {
      _releaseGeneration(context);
      return;
    }

    GenerationStreamResult? generationResult;
    _clearGenerationMetrics();
    final toolsForTurn = turnTools ?? _toolsForTurn();
    var appliedGeneratedTokenDeltas = 0;
    var hasMediaPartsInTurn = false;
    var isCpuMultimodalTurn = false;
    var pendingToolCalls = const <LlamaToolCallContent>[];
    var toolCallsCutOff = false;
    var accountingApplied = false;

    try {
      if (!_generationContextMatches(context)) {
        return;
      }
      _messages.add(ChatMessage(text: "...", isUser: false));
      notifyListeners();

      await _yieldUiFrame();
      if (!_generationContextMatches(context)) {
        return;
      }

      final params = _chatGenerationService.buildParams(
        _settings,
        capabilities: _engineCapabilities,
      );
      final chatParts = _chatGenerationService.buildChatParts(
        text: text,
        stagedParts: parts,
      );
      hasMediaPartsInTurn = chatParts.any(
        (part) => part is LlamaImageContent || part is LlamaAudioContent,
      );
      final resolvedGpuLayers = _runtimeGpuLayers;
      final runtimeLooksCpu = resolvedGpuLayers != null
          ? resolvedGpuLayers <= 0
          : _settings.preferredBackend == GpuBackend.cpu;
      isCpuMultimodalTurn = hasMediaPartsInTurn && runtimeLooksCpu;
      final effectiveParams = isCpuMultimodalTurn
          ? params.copyWith(maxTokens: math.min(params.maxTokens, 192))
          : params;
      final streamStallTimeout = kIsWeb
          ? Duration(
              seconds: hasMediaPartsInTurn
                  ? (isCpuMultimodalTurn ? 150 : 120)
                  : 75,
            )
          : const Duration(seconds: 180);
      final cpuMultimodalWallSeconds = math.max(
        180,
        math.min(420, effectiveParams.maxTokens * 2),
      );
      final streamWallTimeout = kIsWeb
          ? Duration(
              seconds: hasMediaPartsInTurn
                  ? (isCpuMultimodalTurn ? cpuMultimodalWallSeconds : 180)
                  : 130,
            )
          : const Duration(seconds: 240);

      final templateKwargs = _thinkingTemplateKwargs();
      final enableThinking = thinkingEnabled;
      context.session.systemPrompt = _sessionSystemPrompt();

      generationResult = await _chatGenerationService
          .consumeStream(
            stream: context.session.create(
              chatParts,
              params: effectiveParams,
              tools: toolsForTurn,
              toolChoice: toolsForTurn != null ? ToolChoice.auto : null,
              parallelToolCalls: _requestParallelToolCalls,
              enableThinking: enableThinking,
              chatTemplateKwargs: templateKwargs,
            ),
            thinkingEnabled: enableThinking,
            uiNotifyIntervalMs: 16,
            cleanResponse: (response) => response,
            shouldContinue: () => _generationContextMatches(context),
            stallTimeout: streamStallTimeout,
            onUpdate: (update) {
              if (!_generationContextMatches(context)) {
                return;
              }
              _currentTokens += update.generatedTokenDelta;
              appliedGeneratedTokenDeltas += update.generatedTokenDelta;

              final shouldRefreshStreamingMessage =
                  update.shouldNotify || update.generatedTokenDelta == 0;
              var streamingMessageChanged = false;
              if (shouldRefreshStreamingMessage) {
                streamingMessageChanged = _updateStreamingAssistantMessage(
                  cleanText: update.cleanText,
                  fullThinking: update.fullThinking,
                );
              }

              if (update.shouldNotify) {
                if (streamingMessageChanged ||
                    update.generatedTokenDelta != 0) {
                  notifyListeners();
                }
              }
            },
          )
          .timeout(
            streamWallTimeout,
            onTimeout: () {
              if (_generationContextMatches(context)) {
                _chatService.cancelGeneration();
              }
              throw TimeoutException(
                'Generation exceeded wall timeout.',
                streamWallTimeout,
              );
            },
          );

      if (!_generationContextMatches(context)) {
        return;
      }

      final fullResponse = generationResult.fullResponse;
      final fullThinking = generationResult.fullThinking;
      // Final update
      if (_messages.isNotEmpty && !_messages.last.isUser) {
        final lastSessionMessage = context.session.history.isNotEmpty
            ? context.session.history.last
            : null;
        var toolCalls = lastSessionMessage == null
            ? const <LlamaToolCallContent>[]
            : lastSessionMessage.parts.whereType<LlamaToolCallContent>().toList(
                growable: false,
              );
        if (toolCalls.isEmpty) {
          toolCalls = _assistantOutputService.parseToolCallsForDisplay(
            streamedContent: fullResponse,
            detectedChatFormat: _detectedChatFormat,
            rendered: await _renderTurnTemplate(context.session, toolsForTurn),
            tools: toolsForTurn,
          );
        }

        final hadRawThinkingTags = _assistantOutputService.containsReasoningTag(
          fullResponse,
        );
        final hadThinkingStream = fullThinking.trim().isNotEmpty;
        final normalized = _assistantOutputService.normalizeAssistantOutput(
          streamedContent: fullResponse,
          streamedThinking: fullThinking,
          toolsEnabled: _settings.toolsEnabled,
          detectedChatFormat: _detectedChatFormat,
          cleanResponse: _chatService.cleanResponse,
        );
        var finalText = normalized.text;
        var finalThinking = normalized.thinking;
        if (!enableThinking) {
          finalThinking = '';
        }

        final debugBadges = kDebugMode
            ? _assistantOutputService.buildAssistantDebugBadges(
                detectedChatFormat: _detectedChatFormat,
                hadRawThinkingTags: hadRawThinkingTags,
                hadThinkingStream: hadThinkingStream,
                finalThinking: finalThinking,
                finalText: finalText,
              )
            : <String>[];

        if (_messages.isNotEmpty && !_messages.last.isUser) {
          final messageParts = <LlamaContentPart>[];
          if (finalThinking.isNotEmpty) {
            messageParts.add(LlamaThinkingContent(finalThinking));
          }
          if (toolCalls.isNotEmpty) {
            messageParts.addAll(toolCalls);
          } else if (finalText.isNotEmpty) {
            messageParts.add(LlamaTextContent(finalText));
          }

          _messages[_messages.length - 1] = _messages.last.copyWith(
            text: finalText,
            parts: messageParts,
            debugBadges: debugBadges,
          );
          // Some backends (e.g. LiteRT-LM on web) don't expose tokenizer
          // operations, so retain the generated-token count as the cache hint
          // instead of failing the turn.
          var tokenCount =
              generationResult.usage?.completionTokens ??
              generationResult.generatedTokens;
          try {
            tokenCount = await _chatService.engine.getTokenCount(finalText);
          } on LlamaUnsupportedException {
            // Keep the generated-token fallback.
          } on UnsupportedError {
            // Keep the generated-token fallback.
          }
          if (!_generationContextMatches(context)) {
            return;
          }
          if (_messages.isNotEmpty && !_messages.last.isUser) {
            _messages.last.tokenCount = tokenCount;
          }
          if (allowToolExecution &&
              toolsForTurn != null &&
              toolCalls.isNotEmpty) {
            // A reply cut off at a token limit may hold only some of its calls.
            if (generationResult.reachedTokenLimit) {
              toolCallsCutOff = true;
            } else {
              pendingToolCalls = toolCalls;
            }
          }
        }
      }

      if (pendingToolCalls.isNotEmpty) {
        // Close out this leg's accounting before the tool result and the
        // continuation leg change which message is current.
        await _applyGenerationAccounting(
          context: context,
          generationResult: generationResult,
          appliedGeneratedTokenDeltas: appliedGeneratedTokenDeltas,
        );
        accountingApplied = true;
        await _runToolCallContinuation(
          context: context,
          toolCalls: pendingToolCalls,
          declaredTools: toolsForTurn!,
        );
        return;
      }

      _removeEmptyAssistantPlaceholder();
      if (toolCallsCutOff) {
        _addInfoMessage(
          'The reply reached the token limit, so its tool calls were not run. Raise Max generated tokens, or start a new chat if the context is full, and send it again.',
        );
      }
    } catch (e) {
      if (!_generationContextMatches(context)) {
        return;
      }
      _removeEmptyAssistantPlaceholder();
      final errorText = e.toString();
      if (e is TimeoutException) {
        if (_generationContextMatches(context)) {
          _chatService.cancelGeneration();
        }
        _messages.add(
          ChatMessage(
            text: hasMediaPartsInTurn && isCpuMultimodalTurn
                ? 'CPU multimodal generation timed out before completion. '
                      'Try lowering Max generated tokens or sending a smaller image and retrying.'
                : 'Generation timed out waiting for model output. The request was cancelled. '
                      'Try lowering Max generated tokens for multimodal prompts and resending.',
            isUser: false,
            isInfo: true,
          ),
        );
      } else if (errorText.contains('Multimodal worker')) {
        _messages.add(
          ChatMessage(
            text:
                'Multimodal worker failed in this browser session. '
                'Reload model and retry with a smaller image, or disable mmproj for text-only chat.',
            isUser: false,
            isInfo: true,
          ),
        );
      } else if (errorText.contains('CPU multimodal request failed')) {
        _messages.add(
          ChatMessage(
            text:
                'CPU multimodal inference failed before producing tokens. '
                'Reload model and retry with a smaller image.',
            isUser: false,
            isInfo: true,
          ),
        );
      } else if (errorText.contains('mtmd_tokenize failed')) {
        _messages.add(
          ChatMessage(
            text:
                'Vision processing failed for this prompt. Try reloading the '
                'model, using the bundled mmproj, or reducing image size.',
            isUser: false,
            isInfo: true,
          ),
        );
      } else if (_mediaLoadErrorMessage(e) case final String message) {
        _messages.add(ChatMessage(text: message, isUser: false, isInfo: true));
      } else if (errorText.contains('Multimodal prompt evaluation failed') ||
          errorText.contains('produced no logits for sampling')) {
        _messages.add(
          ChatMessage(
            text:
                'This multimodal turn exceeded the active context window before decoding could finish. '
                'Try a smaller image, a larger Context size, or clearing earlier image turns.',
            isUser: false,
            isInfo: true,
          ),
        );
      } else if (e is LlamaUnsupportedException) {
        _messages.add(
          ChatMessage(
            text: _redactPotentiallySensitiveUrls(e.message),
            isUser: false,
            isInfo: true,
          ),
        );
      } else {
        _messages.add(
          ChatMessage(
            text:
                'Generation failed before a usable response was produced. '
                'Reload the model and retry; if it continues, check backend diagnostics.',
            isUser: false,
            isInfo: true,
          ),
        );
      }
    } finally {
      if (!accountingApplied && generationResult != null) {
        await _applyGenerationAccounting(
          context: context,
          generationResult: generationResult,
          appliedGeneratedTokenDeltas: appliedGeneratedTokenDeltas,
        );
      }
      _releaseGeneration(context);
    }
  }

  Future<void> _applyGenerationAccounting({
    required _GenerationContext context,
    required GenerationStreamResult generationResult,
    required int appliedGeneratedTokenDeltas,
  }) async {
    if (!_generationContextMatches(context)) {
      return;
    }

    final usage = generationResult.usage;

    BackendPerfContextData? performance;
    try {
      performance = await _chatService.engine.getPerformanceContext();
    } catch (_) {
      performance = null;
    }

    if (!_generationContextMatches(context)) {
      return;
    }

    final nativeEvalTokens = performance?.evalTokens;
    final nativeEvalMs = performance?.evalMs;
    _lastNativePromptEvalMs = performance?.promptEvalMs.round();
    _lastNativeEvalMs = performance?.evalMs.round();
    _lastNativeSampleMs = performance?.sampleMs.round();
    _lastNativePromptEvalTokens = performance?.promptEvalTokens;
    _lastNativeEvalTokens = nativeEvalTokens;
    _lastNativeReusedGraphs = performance?.reusedGraphs;

    final reportedCompletionTokens =
        usage?.completionTokens ?? nativeEvalTokens;
    final effectiveGeneratedTokens =
        reportedCompletionTokens ?? generationResult.generatedTokens;
    _lastPromptTokens = usage?.promptTokens;
    _lastCachedPromptTokens = usage?.cachedPromptTokens;
    _lastCompletionTokens =
        reportedCompletionTokens ??
        (effectiveGeneratedTokens > 0 ? effectiveGeneratedTokens : null);
    if (_messages.isNotEmpty &&
        !_messages.last.isUser &&
        !_messages.last.isInfo) {
      _messages.last.generatedTokenCount = effectiveGeneratedTokens;
    }
    if (reportedCompletionTokens != null &&
        reportedCompletionTokens != appliedGeneratedTokenDeltas) {
      _currentTokens = math.max(
        0,
        _currentTokens + reportedCompletionTokens - appliedGeneratedTokenDeltas,
      );
    }

    final elapsed = usage?.duration;
    final firstToken = usage?.timeToFirstToken;
    final double? elapsedMs;
    final double? decodeElapsedMs;
    if (usage == null) {
      _lastFirstTokenLatencyMs = generationResult.firstTokenLatencyMs;
      if (generationResult.firstTokenLatencyMs != null ||
          generationResult.fullResponse.isNotEmpty ||
          generationResult.fullThinking.isNotEmpty) {
        _lastGenerationLatencyMs = generationResult.elapsedMs;
      }
      elapsedMs = generationResult.elapsedMs.toDouble();
      decodeElapsedMs = nativeEvalMs != null && nativeEvalMs > 0
          ? nativeEvalMs
          : generationResult.decodeElapsedMs.toDouble();
    } else {
      _lastFirstTokenLatencyMs = firstToken?.inMilliseconds;
      _lastGenerationLatencyMs = elapsed?.inMilliseconds;
      elapsedMs = elapsed == null ? null : elapsed.inMicroseconds / 1000;
      decodeElapsedMs = elapsed == null || firstToken == null
          ? null
          : (elapsed - firstToken).inMicroseconds / 1000;
    }

    _lastTokensPerSecond =
        effectiveGeneratedTokens > 0 && elapsedMs != null && elapsedMs > 0
        ? effectiveGeneratedTokens / (elapsedMs / 1000)
        : null;
    _lastDecodeTokensPerSecond =
        effectiveGeneratedTokens > 0 &&
            decodeElapsedMs != null &&
            decodeElapsedMs > 0
        ? effectiveGeneratedTokens / (decodeElapsedMs / 1000)
        : null;
  }

  /// Executes the parsed [toolCalls], records their results, and runs the
  /// single follow-up model turn that produces the final assistant answer.
  Future<void> _runToolCallContinuation({
    required _GenerationContext context,
    required List<LlamaToolCallContent> toolCalls,
    required List<ToolDefinition> declaredTools,
  }) async {
    if (!_generationContextMatches(context)) {
      return;
    }

    // The session reports when even the active turn could not be compacted
    // into the context window. Executing a model-proposed side effect from a
    // request that did not fit would act on an unreliable prompt.
    if (!context.session.lastRequestFitContext) {
      _addInfoMessage(
        'The requested tool was not executed because this turn no longer fits '
        'the context window. Increase Context size or clear earlier turns.',
      );
      notifyListeners();
      return;
    }

    final results = <LlamaToolResultContent>[];
    for (final call in toolCalls) {
      final result = await _executeDeclaredToolCall(call, declaredTools);
      if (!_generationContextMatches(context)) {
        return;
      }
      results.add(result);
    }

    final lastIndex = _messages.length - 1;
    if (lastIndex >= 0 &&
        (_messages[lastIndex].parts
                ?.whereType<LlamaToolCallContent>()
                .isNotEmpty ??
            false)) {
      final toolCallMessage = _messages[lastIndex];
      _messages[lastIndex] = toolCallMessage.copyWith(
        parts: <LlamaContentPart>[...?toolCallMessage.parts, ...results],
      );
    }

    _messages.add(
      ChatMessage(
        text: '',
        isUser: false,
        role: LlamaChatRole.tool,
        parts: List<LlamaContentPart>.from(results),
      ),
    );
    context.session.addMessage(
      LlamaChatMessage.withContent(
        role: LlamaChatRole.tool,
        content: List<LlamaContentPart>.from(results),
      ),
    );
    _syncActiveConversationSnapshot();
    notifyListeners();

    await _yieldUiFrame();
    if (!_generationContextMatches(context)) {
      return;
    }

    await _generateResponse(
      '',
      context: context,
      allowToolExecution: false,
      turnTools: declaredTools,
    );

    final history = context.session.history;
    if (_generationIdentityMatches(context) &&
        history.isNotEmpty &&
        history.last.role == LlamaChatRole.assistant &&
        history.last.parts.isEmpty) {
      _restoreSessionFromMessages();
    }
  }

  Future<LlamaToolResultContent> _executeDeclaredToolCall(
    LlamaToolCallContent call,
    List<ToolDefinition> declaredTools,
  ) async {
    ToolDefinition? declared;
    for (final tool in declaredTools) {
      if (tool.name == call.name) {
        declared = tool;
        break;
      }
    }

    if (declared == null) {
      return LlamaToolResultContent(
        id: call.id,
        name: call.name,
        result: _hostToolService.unsupportedToolResult(call.name),
      );
    }

    try {
      return LlamaToolResultContent(
        id: call.id,
        name: call.name,
        result: await declared.invoke(call.arguments),
      );
    } catch (_) {
      return LlamaToolResultContent(
        id: call.id,
        name: call.name,
        result: _hostToolService.failedToolResult(call.name),
      );
    }
  }

  void _removeEmptyAssistantPlaceholder() {
    if (_messages.isEmpty) {
      return;
    }

    final last = _messages.last;
    final hasContentParts = last.parts?.isNotEmpty ?? false;
    final text = last.text.trim();
    if (!last.isUser &&
        !last.isInfo &&
        !hasContentParts &&
        (text.isEmpty || text == '...' || text == 'Transcribing…')) {
      _messages.removeLast();
    }
  }

  bool _updateStreamingAssistantMessage({
    required String cleanText,
    required String fullThinking,
  }) {
    if (_messages.isEmpty || _messages.last.isUser) {
      return false;
    }

    final lastMessage = _messages.last;
    final currentThinking = lastMessage.thinkingText ?? '';
    if (lastMessage.text == cleanText && currentThinking == fullThinking) {
      return false;
    }

    final parts = <LlamaContentPart>[];
    if (fullThinking.isNotEmpty) {
      parts.add(LlamaThinkingContent(fullThinking));
    }
    if (cleanText.isNotEmpty) {
      parts.add(LlamaTextContent(cleanText));
    }

    _messages[_messages.length - 1] = _messages.last.copyWith(
      text: cleanText,
      parts: parts,
    );
    return true;
  }

  void _addInfoMessage(String text) {
    final last = _messages.isNotEmpty ? _messages.last : null;
    if (last != null && last.isInfo && last.text == text) {
      return;
    }

    _messages.add(ChatMessage(text: text, isUser: false, isInfo: true));
    _syncActiveConversationSnapshot();
  }

  void _publishWebRuntimeDiagnosticsHints() {
    if (!kIsWeb) {
      return;
    }

    final runtimeNotes = (_runtimeNotes ?? '')
        .split(';')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty)
        .toSet();

    if (runtimeNotes.contains('threads_capped_no_pthread')) {
      _addInfoMessage(
        'Loaded bridge core does not include pthread support, so runtime threads are capped to 1. '
        'Use pthread-enabled bridge assets for faster text and multimodal generation.',
      );
    }

    final runtimeThreads = _runtimeThreads;
    if (runtimeThreads != null && runtimeThreads <= 1) {
      if (_settings.thinkingEnabled && _settings.contextSize > 4096) {
        _addInfoMessage(
          'Single-thread web runtime detected. For faster text generation, disable thinking and lower context to 4096.',
        );
      } else if (_settings.thinkingEnabled) {
        _addInfoMessage(
          'Single-thread web runtime detected. Disable thinking mode to improve text throughput.',
        );
      } else if (_settings.contextSize > 4096) {
        _addInfoMessage(
          'Single-thread web runtime detected. Reducing context size to 4096 usually improves throughput.',
        );
      }
    }

    final runtimeGpuLayers = _runtimeGpuLayers;
    if (_settings.preferredBackend != GpuBackend.cpu &&
        runtimeGpuLayers != null &&
        runtimeGpuLayers <= 0) {
      _addInfoMessage(
        'Web runtime is currently operating in CPU mode (resolved GPU layers = 0). '
        'Reload model after backend changes or lower context/GPU layers to avoid fallback.',
      );
    }

    final poolCapNote = runtimeNotes.firstWhere(
      (note) => note.startsWith('threads_capped_pool:'),
      orElse: () => '',
    );
    if (poolCapNote.isNotEmpty) {
      final poolSize = poolCapNote.split(':').last;
      _addInfoMessage(
        'Web runtime threads were capped to $poolSize to match pthread pool size and avoid deadlock risks.',
      );
    }

    final workerFallbackReason = _runtimeWorkerFallbackReason;
    if (workerFallbackReason != null && workerFallbackReason.isNotEmpty) {
      _addInfoMessage(
        'Web bridge worker fallback detected ($workerFallbackReason). '
        'Model load/generation may be slower in this mode.',
      );
    }
  }

  void _addStagedPart(LlamaContentPart part) {
    _stagedParts.add(part);
    notifyListeners();
  }

  void removeStagedPart(int index) {
    if (index >= 0 && index < _stagedParts.length) {
      _stagedParts.removeAt(index);
      notifyListeners();
    }
  }

  /// Prepares image [bytes] and stages them for the next message.
  Future<bool> stageImageAttachment(Uint8List bytes) async {
    final prepared = await _prepareImagePartFromBytes(bytes);
    if (prepared == null) {
      return false;
    }
    _addStagedPart(prepared);
    return true;
  }

  /// Stages audio [bytes] for the next message.
  bool stageAudioAttachment(Uint8List bytes) {
    if (bytes.isEmpty) {
      return false;
    }
    _addStagedPart(LlamaAudioContent(bytes: bytes));
    return true;
  }

  Future<void> pickImage() async {
    if (!kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        _androidDebugImagePath.isNotEmpty) {
      final prepared = await _prepareImagePartFromPath(_androidDebugImagePath);
      if (prepared != null) {
        _addStagedPart(prepared);
        return;
      }
    }

    await _pickMediaPart(
      type: FileType.image,
      fromPath: (path) async {
        final prepared = await _prepareImagePartFromPath(path);
        if (prepared != null) {
          return prepared;
        }
        return LlamaImageContent(path: path);
      },
      fromBytes: (bytes) async {
        final prepared = await _prepareImagePartFromBytes(bytes);
        if (prepared != null) {
          return prepared;
        }
        return LlamaImageContent(bytes: bytes);
      },
      browserReadError:
          'Could not read image bytes in browser. Try a different image file.',
      fileReadError: 'Could not read selected image file.',
      debugLabel: 'image',
    );
  }

  Future<void> pickAudio() async {
    await _pickMediaPart(
      type: FileType.audio,
      fromPath: (path) async => LlamaAudioContent(path: path),
      fromBytes: (bytes) async => LlamaAudioContent(bytes: bytes),
      browserReadError:
          'Could not read audio bytes in browser. Try a different audio file.',
      fileReadError: 'Could not read selected audio file.',
      debugLabel: 'audio',
    );
  }

  /// Selects the managed sidecar used by subsequent live-dictation sessions.
  Future<void> selectLiveSpeechModel(String modelId) async {
    final model = LiveSpeechModel.byId(modelId);
    if (model.id == _selectedLiveSpeechModel.id ||
        _isInstallingLiveSpeechModel ||
        _isLiveTranscribing ||
        _activeLiveSpeechTransitionDone != null) {
      return;
    }
    _selectedLiveSpeechModel = model;
    _installedLiveSpeechModel = null;
    _liveSpeechModelDownloadProgress = 0;
    _liveSpeechError = null;
    notifyListeners();
    try {
      await _settingsService.saveLiveSpeechModelId(model.id);
    } catch (error) {
      _logDart(
        LlamaLogLevel.warn,
        'Could not persist live speech model selection: $error',
      );
    }
    await refreshLiveSpeechModel();
  }

  /// Enables or disables the optional app-owned live-dictation workflow.
  Future<void> updateLiveSpeechEnabled(bool enabled) async {
    if (_liveSpeechEnabled == enabled || _isDisposed) {
      return;
    }
    _liveSpeechEnabled = enabled;
    if (!enabled) {
      cancelLiveSpeechModelInstall();
      await cancelLiveSpeechTranscription();
      _pendingLiveSpeechDraft = null;
      _liveSpeechError = null;
      _liveSpeechModelDownloadProgress = 0;
    }
    if (!_isDisposed) {
      notifyListeners();
    }
    try {
      await _settingsService.saveLiveSpeechEnabled(enabled);
    } catch (error) {
      _logDart(
        LlamaLogLevel.warn,
        'Could not persist live dictation preference: $error',
      );
    }
    if (enabled && !_isDisposed) {
      await refreshLiveSpeechModel();
    }
  }

  /// Refreshes integrity-checked availability for the selected live STT model.
  Future<void> refreshLiveSpeechModel() async {
    if (!_liveSpeechModelService.isSupported || _isDisposed) {
      _installedLiveSpeechModel = null;
      return;
    }
    final model = _selectedLiveSpeechModel;
    _isInspectingLiveSpeechModel = true;
    if (!_isDisposed) {
      notifyListeners();
    }
    try {
      final installed = await _liveSpeechModelService.resolve(model);
      if (_selectedLiveSpeechModel.id == model.id) {
        _installedLiveSpeechModel = installed;
        _liveSpeechError = null;
      }
    } catch (error) {
      if (_selectedLiveSpeechModel.id == model.id) {
        _installedLiveSpeechModel = null;
        _liveSpeechError =
            'Could not inspect the live transcription model: '
            '${_formatDisplayError(error)}';
      }
    } finally {
      if (_selectedLiveSpeechModel.id == model.id) {
        _isInspectingLiveSpeechModel = false;
      }
    }
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  /// Installs the checksum-pinned selected model and tokenizer.
  Future<bool> installLiveSpeechModel() async {
    if (!canInstallLiveSpeechModel) {
      return _installedLiveSpeechModel != null;
    }
    final cancelToken = CancelToken();
    _liveSpeechModelDownloadCancelToken = cancelToken;
    _isInstallingLiveSpeechModel = true;
    _liveSpeechModelDownloadProgress = 0;
    _liveSpeechError = null;
    notifyListeners();
    final model = _selectedLiveSpeechModel;
    try {
      _installedLiveSpeechModel = await _liveSpeechModelService.install(
        model,
        cancelToken: cancelToken,
        onProgress: (progress) {
          if (!identical(_liveSpeechModelDownloadCancelToken, cancelToken) ||
              _selectedLiveSpeechModel.id != model.id ||
              _isDisposed) {
            return;
          }
          _isVerifyingLiveSpeechModel = false;
          _liveSpeechModelDownloadProgress = progress;
          notifyListeners();
        },
        onVerifying: () {
          if (!identical(_liveSpeechModelDownloadCancelToken, cancelToken) ||
              _selectedLiveSpeechModel.id != model.id ||
              _isDisposed) {
            return;
          }
          _isVerifyingLiveSpeechModel = true;
          notifyListeners();
        },
      );
      _liveSpeechModelDownloadProgress = 1;
      return true;
    } catch (error) {
      if (!cancelToken.isCancelled && !_isDisposed) {
        _liveSpeechError =
            'Could not install live transcription: '
            '${_formatDisplayError(error)}';
      } else {
        _liveSpeechModelDownloadProgress = 0;
      }
      return false;
    } finally {
      if (identical(_liveSpeechModelDownloadCancelToken, cancelToken)) {
        _liveSpeechModelDownloadCancelToken = null;
        _isInstallingLiveSpeechModel = false;
        _isVerifyingLiveSpeechModel = false;
      }
      if (!_isDisposed) {
        notifyListeners();
      }
    }
  }

  /// Cancels the selected sidecar download without deleting completed assets.
  void cancelLiveSpeechModelInstall() {
    _liveSpeechModelDownloadCancelToken?.cancel(
      'Live transcription model download cancelled by the user.',
    );
  }

  /// Starts worker-isolated LiteRT-LM live microphone transcription.
  Future<void> startLiveSpeechTranscription() async {
    if (_installedLiveSpeechModel == null) {
      if (!await installLiveSpeechModel()) {
        return;
      }
    }
    if (!canStartLiveSpeechTranscription) {
      return;
    }
    final installed = _installedLiveSpeechModel!;
    final operationId = ++_liveSpeechOperationSequence;
    final transitionDone = Completer<void>();
    _activeLiveSpeechTransitionDone = transitionDone;
    _isLiveTranscribing = true;
    _liveSpeechConfirmedText = '';
    _liveSpeechPendingText = '';
    _liveSpeechAcceptedAudioDuration = Duration.zero;
    _liveSpeechError = null;
    notifyListeners();

    try {
      final task = await _liveSpeechTranscriptionService.start(
        modelPath: installed.modelPath,
        tokenizerPath: installed.tokenizerPath,
        preset: installed.model.preset,
      );
      if (_isDisposed || operationId != _liveSpeechOperationSequence) {
        final settled = task.done.then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        );
        await task.cancel();
        await settled;
        return;
      }
      _activeLiveSpeechTask = task;
      final done = Completer<void>();
      _activeLiveSpeechDone = done;
      _liveSpeechUpdates = task.updates.listen((update) {
        if (_isDisposed || operationId != _liveSpeechOperationSequence) {
          return;
        }
        _liveSpeechConfirmedText = update.confirmedText;
        _liveSpeechPendingText = update.pendingText;
        _liveSpeechAcceptedAudioDuration = update.acceptedAudioDuration;
        notifyListeners();
        if (!update.isFinal &&
            update.acceptedAudioDuration >=
                maxLiveSpeechTranscriptionDuration) {
          unawaited(stopLiveSpeechTranscription());
        }
      });
      unawaited(_monitorLiveSpeechTask(task, operationId, done));
    } catch (error) {
      if (!_isDisposed && operationId == _liveSpeechOperationSequence) {
        _isLiveTranscribing = false;
        _liveSpeechError =
            'Could not start live transcription: '
            '${_formatDisplayError(error)}';
        notifyListeners();
      }
    } finally {
      if (identical(_activeLiveSpeechTransitionDone, transitionDone)) {
        _activeLiveSpeechTransitionDone = null;
      }
      if (!transitionDone.isCompleted) {
        transitionDone.complete();
      }
    }
  }

  Future<void> _monitorLiveSpeechTask(
    LiveSpeechTranscriptionTask task,
    int operationId,
    Completer<void> done,
  ) async {
    try {
      final result = await task.done;
      if (_isDisposed || operationId != _liveSpeechOperationSequence) {
        return;
      }
      final transcript = result.text.trim();
      _liveSpeechAcceptedAudioDuration = result.acceptedAudioDuration;
      if (transcript.isEmpty) {
        _liveSpeechError =
            'Live transcription completed without returning text.';
      } else {
        _liveSpeechConfirmedText = transcript;
        _liveSpeechPendingText = '';
        _pendingLiveSpeechDraft = transcript;
      }
    } catch (error) {
      if (!_isDisposed && operationId == _liveSpeechOperationSequence) {
        _liveSpeechError = _formatDisplayError(error);
      }
    } finally {
      if (operationId == _liveSpeechOperationSequence) {
        final updates = _liveSpeechUpdates;
        _liveSpeechUpdates = null;
        if (updates != null) {
          unawaited(updates.cancel());
        }
        _activeLiveSpeechTask = null;
        _activeLiveSpeechDone = null;
        _isLiveTranscribing = false;
        if (!_isDisposed) {
          notifyListeners();
        }
      }
      if (!done.isCompleted) {
        done.complete();
      }
    }
  }

  /// Stops live capture and flushes the final partial inference window.
  Future<void> stopLiveSpeechTranscription() async {
    final task = _activeLiveSpeechTask;
    final done = _activeLiveSpeechDone;
    if (task == null || !_isLiveTranscribing) {
      return;
    }
    await task.stop();
    await done?.future;
  }

  /// Cancels live capture without producing a composer draft.
  Future<void> cancelLiveSpeechTranscription() async {
    final task = _activeLiveSpeechTask;
    final done = _activeLiveSpeechDone;
    final priorTransition = _activeLiveSpeechTransitionDone;
    if (task == null && !_isLiveTranscribing && priorTransition == null) {
      return;
    }
    if (task == null && !_isLiveTranscribing && priorTransition != null) {
      await priorTransition.future;
      return;
    }
    final cancellationDone = Completer<void>();
    _activeLiveSpeechTransitionDone = cancellationDone;
    _liveSpeechOperationSequence += 1;
    _activeLiveSpeechTask = null;
    _activeLiveSpeechDone = null;
    _isLiveTranscribing = false;
    _liveSpeechConfirmedText = '';
    _liveSpeechPendingText = '';
    _liveSpeechAcceptedAudioDuration = Duration.zero;
    _liveSpeechError = null;
    await _liveSpeechUpdates?.cancel();
    _liveSpeechUpdates = null;
    if (!_isDisposed) {
      notifyListeners();
    }
    try {
      await priorTransition?.future;
      if (task != null) {
        await task.cancel();
        try {
          await task.done;
        } catch (_) {
          // Cancellation is the expected terminal state.
        }
      }
      await done?.future;
    } finally {
      if (identical(_activeLiveSpeechTransitionDone, cancellationDone)) {
        _activeLiveSpeechTransitionDone = null;
      }
      if (!cancellationDone.isCompleted) {
        cancellationDone.complete();
      }
    }
  }

  /// Returns the next finalized live transcript exactly once.
  String? takeLiveSpeechDraft() {
    final draft = _pendingLiveSpeechDraft;
    _pendingLiveSpeechDraft = null;
    return draft;
  }

  /// Starts foreground microphone capture for the active model's voice flow.
  Future<void> startAudioRecording({ChatAudioRecordingPurpose? purpose}) async {
    if (!_audioRecordingService.isSupported) {
      _addInfoMessage('Microphone recording is unavailable on this platform.');
      notifyListeners();
      return;
    }

    final selectedPurpose =
        purpose ??
        (canTranscribeAudio
            ? ChatAudioRecordingPurpose.transcription
            : ChatAudioRecordingPurpose.voiceQuestion);
    final canStartSelectedPurpose = switch (selectedPurpose) {
      ChatAudioRecordingPurpose.transcription => canTranscribeAudio,
      ChatAudioRecordingPurpose.voiceQuestion => canAskWithVoice,
      ChatAudioRecordingPurpose.speakerReference => canRecordSpeakerReference,
    };
    if (!canStartSelectedPurpose || hasActiveAudioRecording) {
      return;
    }

    final revision = ++_audioRecordingRevision;
    final transitionDone = Completer<void>();
    _activeRecordingTransitionDone = transitionDone;
    _audioRecordingState = ChatAudioRecordingState.starting;
    _audioRecordingElapsed = Duration.zero;
    _audioRecordingPurpose = selectedPurpose;
    _audioRecordingModelPath = _settings.modelPath;
    _audioRecordingMmprojPath = _settings.mmprojPath;
    _audioRecordingConversationId = _activeConversationId;
    notifyListeners();

    try {
      _audioRecordingInterruptions = _audioRecordingService.interruptions
          .listen((_) => _stopInterruptedAudioRecording(revision));
      await _audioRecordingService.start();
      if (revision != _audioRecordingRevision || _isDisposed) {
        return;
      }

      _audioRecordingState = ChatAudioRecordingState.recording;
      _startAudioRecordingTimer(revision);
    } catch (error) {
      if (revision != _audioRecordingRevision || _isDisposed) {
        return;
      }
      _addInfoMessage(
        error is AudioRecordingException
            ? error.message
            : 'Could not start microphone recording.',
      );
      _resetAudioRecordingState();
    } finally {
      if (identical(_activeRecordingTransitionDone, transitionDone)) {
        _activeRecordingTransitionDone = null;
      }
      if (!transitionDone.isCompleted) {
        transitionDone.complete();
      }
      if (revision == _audioRecordingRevision &&
          _audioRecordingState == ChatAudioRecordingState.starting) {
        _resetAudioRecordingState();
      }
      if (!_isDisposed) {
        notifyListeners();
      }
    }
  }

  Future<String?> _finishAudioRecording(
    ChatAudioRecordingPurpose purpose,
  ) async {
    if (_audioRecordingState != ChatAudioRecordingState.recording ||
        _audioRecordingPurpose != purpose) {
      return null;
    }

    final revision = _audioRecordingRevision;
    final transitionDone = Completer<void>();
    _activeRecordingTransitionDone = transitionDone;
    _audioRecordingTimer?.cancel();
    _audioRecordingTimer = null;
    _audioRecordingState = ChatAudioRecordingState.stopping;
    notifyListeners();

    String? path;
    try {
      path = await _audioRecordingService.stop();
      if (revision != _audioRecordingRevision || _isDisposed) {
        await _audioRecordingService.deleteRecording(path);
        return null;
      }
    } catch (error) {
      await _audioRecordingService.cancel();
      if (revision == _audioRecordingRevision && !_isDisposed) {
        _addInfoMessage(
          error is AudioRecordingException
              ? error.message
              : 'Could not finish the microphone recording.',
        );
      }
    } finally {
      if (identical(_activeRecordingTransitionDone, transitionDone)) {
        _activeRecordingTransitionDone = null;
      }
      if (!transitionDone.isCompleted) {
        transitionDone.complete();
      }
    }

    if (revision != _audioRecordingRevision || _isDisposed || path == null) {
      if (revision == _audioRecordingRevision) {
        _resetAudioRecordingState();
        if (!_isDisposed) {
          notifyListeners();
        }
      }
      return null;
    }

    final contextMatches =
        _audioRecordingModelPath == _settings.modelPath &&
        _audioRecordingMmprojPath == _settings.mmprojPath &&
        _audioRecordingConversationId == _activeConversationId;
    _resetAudioRecordingState();
    notifyListeners();

    if (!contextMatches) {
      await _audioRecordingService.deleteRecording(path);
      _addInfoMessage(
        'Recording discarded because the active model or conversation changed.',
      );
      notifyListeners();
      return null;
    }

    return path;
  }

  /// Stops microphone capture and runs dedicated whole-file transcription.
  Future<void> stopAudioRecordingAndTranscribe() async {
    final path = await _finishAudioRecording(
      ChatAudioRecordingPurpose.transcription,
    );
    if (path == null) {
      return;
    }

    try {
      if (kIsWeb) {
        final bytes = await _audioRecordingService.readRecording(path);
        final untrimmedBytes = await _audioRecordingService
            .readUntrimmedRecording(path);
        await transcribeAudio(
          SpeechAudioBytesInput(
            bytes,
            format: const SpeechAudioFormat(
              encoding: 'wav',
              mimeType: 'audio/wav',
            ),
          ),
          displayName: 'Microphone recording',
          fallbackAudio: untrimmedBytes == null
              ? null
              : SpeechAudioBytesInput(
                  untrimmedBytes,
                  format: const SpeechAudioFormat(
                    encoding: 'wav',
                    mimeType: 'audio/wav',
                  ),
                ),
        );
      } else {
        await transcribeAudio(
          SpeechAudioFileInput(path),
          displayName: 'Microphone recording',
        );
      }
    } finally {
      await _audioRecordingService.deleteRecording(path);
    }
  }

  /// Stops microphone capture and asks the active audio-chat model to answer.
  Future<void> stopAudioRecordingAndAsk() async {
    final path = await _finishAudioRecording(
      ChatAudioRecordingPurpose.voiceQuestion,
    );
    if (path == null) {
      return;
    }

    final context = _reserveVoiceQuestion();
    if (context == null) {
      await _audioRecordingService.deleteRecording(path);
      if (!_isDisposed) {
        _addInfoMessage(
          'The active model can no longer accept a recorded voice question.',
        );
        notifyListeners();
      }
      return;
    }

    Uint8List? audioBytes;
    try {
      audioBytes = await _audioRecordingService.readRecording(path);
    } catch (error) {
      if (_voiceQuestionContextMatches(context) && !_isDisposed) {
        _addInfoMessage(
          error is AudioRecordingException
              ? error.message
              : 'The microphone recording could not be read.',
        );
      }
    } finally {
      await _audioRecordingService.deleteRecording(path);
    }

    if (audioBytes == null) {
      _releaseVoiceQuestionReservation(context);
      return;
    }
    await _submitVoiceQuestion(audioBytes, context);
  }

  /// Stops microphone capture and keeps the WAV bytes as a speaker reference.
  Future<void> stopAudioRecordingForSpeakerReference() async {
    final path = await _finishAudioRecording(
      ChatAudioRecordingPurpose.speakerReference,
    );
    if (path == null) {
      return;
    }

    Uint8List? audioBytes;
    try {
      audioBytes = await _audioRecordingService.readRecording(path);
    } catch (error) {
      if (!_isDisposed) {
        _addInfoMessage(
          error is AudioRecordingException
              ? error.message
              : 'The speaker-reference recording could not be read.',
        );
      }
    } finally {
      await _audioRecordingService.deleteRecording(path);
    }

    if (audioBytes == null || _isDisposed) {
      if (!_isDisposed) {
        notifyListeners();
      }
      return;
    }
    _recordedSpeakerReference = SpeechAudioBytesInput(
      audioBytes,
      format: const SpeechAudioFormat(
        sampleRateHz: 16000,
        channelCount: 1,
        encoding: 'wav',
        mimeType: 'audio/wav',
      ),
    );
    notifyListeners();
  }

  /// Clears microphone audio retained as the current TTS speaker reference.
  void clearRecordedSpeakerReference() {
    if (_recordedSpeakerReference == null) {
      return;
    }
    _recordedSpeakerReference = null;
    notifyListeners();
  }

  /// Sends encoded [audioBytes] as a spoken question to the active chat model.
  ///
  /// Existing staged composer attachments are intentionally left untouched.
  Future<void> askWithVoice(Uint8List audioBytes) async {
    final context = _reserveVoiceQuestion();
    if (context == null) {
      return;
    }
    await _submitVoiceQuestion(audioBytes, context);
  }

  _VoiceQuestionContext? _reserveVoiceQuestion() {
    if (!canAskWithVoice || _session == null || !_chatService.engine.isReady) {
      return null;
    }
    final operationId = ++_voiceQuestionOperationSequence;
    final context = (
      operationId: operationId,
      conversationRevision: _conversationRevision,
      modelPath: _settings.modelPath,
      mmprojPath: _settings.mmprojPath,
      conversationId: _activeConversationId,
    );
    _activeVoiceQuestionOperationId = operationId;
    _isGenerating = true;
    notifyListeners();
    return context;
  }

  bool _voiceQuestionContextMatches(_VoiceQuestionContext context) =>
      _activeVoiceQuestionOperationId == context.operationId &&
      _isGenerating &&
      context.conversationRevision == _conversationRevision &&
      context.modelPath == _settings.modelPath &&
      context.mmprojPath == _settings.mmprojPath &&
      context.conversationId == _activeConversationId;

  Future<void> _submitVoiceQuestion(
    Uint8List audioBytes,
    _VoiceQuestionContext context,
  ) async {
    _GenerationContext? generationContext;
    var generationStarted = false;
    try {
      if (!_voiceQuestionContextMatches(context)) {
        return;
      }
      if (audioBytes.isEmpty) {
        _addInfoMessage('The microphone recording did not contain any audio.');
        return;
      }

      final audio = LlamaAudioContent(bytes: audioBytes);
      if (!await _ensureMultimodalProjectorForMedia(<LlamaContentPart>[
            audio,
          ]) ||
          !_voiceQuestionContextMatches(context)) {
        return;
      }

      generationContext = _beginGeneration();
      if (generationContext == null) {
        return;
      }

      if (_settings.singleTurnMode) {
        generationContext.session.reset();
      }

      _messages.add(
        ChatMessage(
          text: 'Voice question',
          isUser: true,
          parts: <LlamaContentPart>[
            audio,
            const LlamaTextContent(_voiceQuestionPrompt),
          ],
        ),
      );
      _syncActiveConversationSnapshot();
      notifyListeners();
      await _yieldUiFrame();

      if (!_voiceQuestionContextMatches(context)) {
        return;
      }
      generationStarted = true;
      await _generateResponse(
        _voiceQuestionPrompt,
        context: generationContext,
        parts: <LlamaContentPart>[audio],
      );
    } catch (error) {
      if (_voiceQuestionContextMatches(context) && !_isDisposed) {
        _addInfoMessage('Voice question failed: ${_formatDisplayError(error)}');
      }
    } finally {
      final reservedGeneration = generationContext;
      if (!generationStarted && reservedGeneration != null) {
        _releaseGeneration(reservedGeneration);
      }
      _releaseVoiceQuestionReservation(
        context,
        releaseGeneration: generationContext == null,
      );
    }
  }

  void _releaseVoiceQuestionReservation(
    _VoiceQuestionContext context, {
    bool releaseGeneration = true,
  }) {
    if (_activeVoiceQuestionOperationId != context.operationId) {
      return;
    }
    _activeVoiceQuestionOperationId = null;
    if (releaseGeneration &&
        _activeGenerationOperationId == null &&
        !_isTranscribing) {
      _isGenerating = false;
      _syncActiveConversationSnapshot();
      if (!_isDisposed) {
        notifyListeners();
      }
    }
  }

  void _invalidateActiveVoiceQuestion({bool releaseGeneration = false}) {
    final hadActiveVoiceQuestion = _activeVoiceQuestionOperationId != null;
    _activeVoiceQuestionOperationId = null;
    if (releaseGeneration &&
        hadActiveVoiceQuestion &&
        _activeGenerationOperationId == null &&
        !_isTranscribing) {
      _isGenerating = false;
    }
  }

  /// Discards an active microphone recording without processing it.
  Future<void> cancelAudioRecording({bool showMessage = true}) async {
    await Future.wait<void>(<Future<void>>[
      _cancelAndAwaitAudioRecording(showMessage: showMessage),
      cancelLiveSpeechTranscription(),
    ]);
  }

  void _startAudioRecordingTimer(int revision) {
    _audioRecordingTimer?.cancel();
    _audioRecordingTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (revision != _audioRecordingRevision ||
          _audioRecordingState != ChatAudioRecordingState.recording) {
        _audioRecordingTimer?.cancel();
        _audioRecordingTimer = null;
        return;
      }

      _audioRecordingElapsed = Duration(seconds: timer.tick);
      final purpose = _audioRecordingPurpose;
      final maximumDuration = switch (purpose) {
        ChatAudioRecordingPurpose.voiceQuestion =>
          maxVoiceQuestionRecordingDuration,
        ChatAudioRecordingPurpose.speakerReference =>
          maxSpeakerReferenceRecordingDuration,
        ChatAudioRecordingPurpose.transcription => maxAudioRecordingDuration,
        null => maxAudioRecordingDuration,
      };
      if (_audioRecordingElapsed >= maximumDuration) {
        _audioRecordingElapsed = maximumDuration;
        if (purpose == ChatAudioRecordingPurpose.voiceQuestion) {
          _addInfoMessage('30-second limit reached. Asking the model now.');
          unawaited(stopAudioRecordingAndAsk());
        } else if (purpose == ChatAudioRecordingPurpose.speakerReference) {
          _addInfoMessage(
            '30-second limit reached. Using the recording as the speaker reference.',
          );
          unawaited(stopAudioRecordingForSpeakerReference());
        } else {
          _addInfoMessage(
            'Maximum recording length reached. Transcribing the recording now.',
          );
          unawaited(stopAudioRecordingAndTranscribe());
        }
        return;
      }
      if (!_isDisposed) {
        notifyListeners();
      }
    });
  }

  void _stopInterruptedAudioRecording(int revision) {
    if (revision != _audioRecordingRevision ||
        _audioRecordingState != ChatAudioRecordingState.recording) {
      return;
    }
    _addInfoMessage(
      'Microphone input was interrupted. Using the audio recorded so far.',
    );
    switch (_audioRecordingPurpose) {
      case ChatAudioRecordingPurpose.voiceQuestion:
        unawaited(stopAudioRecordingAndAsk());
      case ChatAudioRecordingPurpose.speakerReference:
        unawaited(stopAudioRecordingForSpeakerReference());
      case ChatAudioRecordingPurpose.transcription || null:
        unawaited(stopAudioRecordingAndTranscribe());
    }
  }

  void _resetAudioRecordingState() {
    _audioRecordingTimer?.cancel();
    _audioRecordingTimer = null;
    unawaited(_audioRecordingInterruptions?.cancel());
    _audioRecordingInterruptions = null;
    _audioRecordingState = ChatAudioRecordingState.idle;
    _audioRecordingElapsed = Duration.zero;
    _audioRecordingPurpose = null;
    _audioRecordingModelPath = null;
    _audioRecordingMmprojPath = null;
    _audioRecordingConversationId = null;
  }

  /// Picks one complete audio file and transcribes it with the loaded model.
  Future<void> pickAudioForTranscription() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const <String>['wav', 'mp3', 'flac'],
        allowMultiple: false,
        withData: kIsWeb,
      );
      if (result == null || result.files.isEmpty) {
        return;
      }

      final file = result.files.single;
      final bytes = file.bytes;
      final extension = p.extension(file.name).replaceFirst('.', '');
      if (kIsWeb && bytes != null && bytes.isNotEmpty) {
        await transcribeAudio(
          SpeechAudioBytesInput(
            bytes,
            format: SpeechAudioFormat(
              encoding: extension.isEmpty ? 'wav' : extension,
            ),
          ),
          displayName: file.name,
        );
        return;
      }

      final path = file.path;
      if (path != null && path.isNotEmpty) {
        await transcribeAudio(
          SpeechAudioFileInput(path),
          displayName: file.name,
        );
        return;
      }

      if (bytes != null && bytes.isNotEmpty) {
        await transcribeAudio(
          SpeechAudioBytesInput(
            bytes,
            format: SpeechAudioFormat(
              encoding: extension.isEmpty ? null : extension,
            ),
          ),
          displayName: file.name,
        );
        return;
      }

      _addInfoMessage('Could not read the selected audio file.');
      notifyListeners();
    } catch (error) {
      _logDart(
        LlamaLogLevel.warn,
        'Error picking audio for transcription: $error',
      );
      _addInfoMessage('Could not open the selected audio file.');
      notifyListeners();
    }
  }

  /// Transcribes one complete [audio] input and displays the result in chat.
  ///
  /// This is intentionally separate from attaching audio to a generic chat
  /// turn. The current native backend emits only a final transcript.
  Future<void> transcribeAudio(
    SpeechAudioInput audio, {
    String? displayName,
    SpeechAudioInput? fallbackAudio,
  }) async {
    if (_isGenerating ||
        _isTranscribing ||
        _session == null ||
        !_chatService.engine.isReady) {
      return;
    }
    if (!_settings.modelSupportsSpeechToText) {
      _addInfoMessage(
        'The selected model is audio-capable but is not declared as a '
        'speech-to-text model.',
      );
      notifyListeners();
      return;
    }

    final conversationRevision = _conversationRevision;
    final operationDone = Completer<void>();
    _activeTranscriptionDone = operationDone;
    _isGenerating = true;
    _isTranscribing = true;
    notifyListeners();

    final recognizer = SpeechToTextEngine.attach(
      _chatService.engine,
      adapter: const Qwen3AsrAdapter(),
    );
    try {
      final llamaAudio = switch (audio) {
        SpeechAudioFileInput(:final path) => LlamaAudioContent(path: path),
        SpeechAudioBytesInput(:final bytes) => LlamaAudioContent(bytes: bytes),
        SpeechAudioPcmInput() => throw LlamaUnsupportedException(
          'The chat model transcription flow accepts encoded audio only.',
        ),
      };
      if (!await _ensureMultimodalProjectorForMedia(<LlamaContentPart>[
        llamaAudio,
      ])) {
        return;
      }
      if (conversationRevision != _conversationRevision) {
        return;
      }

      if (_settings.singleTurnMode) {
        _session!.reset();
      }

      final sourceLabel = (displayName ?? '').trim().isEmpty
          ? 'selected audio'
          : displayName!.trim();
      _messages.add(
        ChatMessage(text: 'Transcribe audio: $sourceLabel', isUser: true),
      );
      _messages.add(ChatMessage(text: 'Transcribing…', isUser: false));
      _syncActiveConversationSnapshot();
      notifyListeners();
      await _yieldUiFrame();

      Future<({SpeechToTextCompletion completion, SpeechToTextResult? result})>
      runAttempt(SpeechAudioInput attemptAudio) async {
        final task = await recognizer.transcribe(
          SpeechToTextRequest(
            audio: attemptAudio,
            maxOutputTokens: math.min(1024, math.max(64, _settings.maxTokens)),
          ),
        );
        _activeSpeechToTextTask = task;
        if (!_isGenerating || conversationRevision != _conversationRevision) {
          task.cancel();
        }

        SpeechToTextResult? result;
        await for (final event in task.events) {
          if (event is SpeechToTextFinalEvent) {
            result = event.result;
          }
        }
        return (completion: await task.done, result: result);
      }

      var attempt = await runAttempt(audio);
      var completion = attempt.completion;
      var result = attempt.result;
      var transcript = (result ?? completion.result)?.text.trim() ?? '';
      // SpeechToTextEngine fails a task whose transcript is empty, so a
      // trimmed capture that lost all speech arrives as a failure.
      if (completion.state != SpeechToTextCompletionState.cancelled &&
          completion.error is! LlamaSpeechTranscriptTruncatedException &&
          transcript.isEmpty &&
          fallbackAudio != null &&
          _isGenerating &&
          conversationRevision == _conversationRevision) {
        _logDart(
          LlamaLogLevel.info,
          'Retrying failed or empty browser microphone transcription with the '
          'untrimmed WAV.',
        );
        attempt = await runAttempt(fallbackAudio);
        completion = attempt.completion;
        result = attempt.result;
        transcript = (result ?? completion.result)?.text.trim() ?? '';
      }

      if (conversationRevision != _conversationRevision) {
        return;
      }

      if (completion.state == SpeechToTextCompletionState.cancelled) {
        _removeEmptyAssistantPlaceholder();
        _addInfoMessage('Transcription cancelled.');
        return;
      }
      if (completion.state == SpeechToTextCompletionState.failed) {
        throw completion.error ?? LlamaSpeechException('Transcription failed.');
      }

      if (transcript.isEmpty) {
        throw LlamaSpeechException(
          'The model completed without returning transcript text.',
        );
      }

      int? transcriptTokens;
      try {
        transcriptTokens = await _chatService.engine.getTokenCount(transcript);
      } on LlamaUnsupportedException {
        // Token counting is optional for transcription display.
      } on UnsupportedError {
        // Token counting is optional for transcription display.
      }
      if (conversationRevision != _conversationRevision) {
        return;
      }

      if (_messages.isNotEmpty && !_messages.last.isUser) {
        _messages[_messages.length - 1] = _messages.last.copyWith(
          text: transcript,
          parts: <LlamaContentPart>[LlamaTextContent(transcript)],
          debugBadges: const <String>['Transcription'],
        );
      }
      _session!.addMessage(
        LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: 'Transcribe audio: $sourceLabel',
        ),
      );
      _session!.addMessage(
        LlamaChatMessage.fromText(
          role: LlamaChatRole.assistant,
          text: transcript,
        ),
      );
      if (transcriptTokens != null) {
        _messages.last.tokenCount = transcriptTokens;
        _messages.last.generatedTokenCount = transcriptTokens;
        _currentTokens += transcriptTokens;
      }
    } catch (error) {
      if (conversationRevision != _conversationRevision) {
        return;
      }
      _removeEmptyAssistantPlaceholder();
      _addInfoMessage(
        error is LlamaUnsupportedException
            ? error.message
            : 'Transcription failed: ${_formatDisplayError(error)}',
      );
    } finally {
      _activeSpeechToTextTask = null;
      await recognizer.dispose();
      if (identical(_activeTranscriptionDone, operationDone)) {
        _activeTranscriptionDone = null;
      }
      if (!operationDone.isCompleted) {
        operationDone.complete();
      }
      _isTranscribing = false;
      _isGenerating = false;
      _syncActiveConversationSnapshot();
      if (!_isDisposed) {
        notifyListeners();
      }
    }
  }

  /// Synthesizes [text] with the selected dedicated text-to-speech model.
  ///
  /// The active runtime reports progress while generating, then makes one
  /// complete PCM buffer available for playback or WAV export.
  Future<bool> synthesizeSpeech(
    String text, {
    String? language,
    SpeechAudioInput? speakerReference,
  }) async {
    final normalizedText = text.trim();
    if (normalizedText.isEmpty || !canSynthesizeSpeech) {
      return false;
    }

    final context = (
      operationId: ++_textToSpeechOperationSequence,
      conversationRevision: _conversationRevision,
      modelPath: _settings.modelPath,
      mmprojPath: _settings.mmprojPath,
      conversationId: _activeConversationId,
    );
    final operationDone = Completer<void>();
    _activeTextToSpeechOperationId = context.operationId;
    _activeTextToSpeechDone = operationDone;
    _isGenerating = true;
    _isSynthesizingSpeech = true;
    _textToSpeechResult = null;
    _textToSpeechProgress = null;
    _textToSpeechBufferedDuration = Duration.zero;
    _textToSpeechError = null;
    notifyListeners();

    final synthesizer = TextToSpeechEngine.attach(
      _chatService.engine,
      adapter: const Qwen3TtsAdapter(),
    );
    TextToSpeechTask? task;
    StreamSubscription<TextToSpeechEvent>? eventSubscription;
    try {
      final streamAudio =
          (await synthesizer.capabilities).supportsIncrementalAudio;
      task = await synthesizer.synthesize(
        TextToSpeechRequest(
          streamAudio: streamAudio,
          text: normalizedText,
          language: (language?.trim().isEmpty ?? true)
              ? null
              : language!.trim(),
          speakerReference: speakerReference,
          maxFrames: kIsWeb
              ? math.min(
                  _settings.maxTokens.clamp(1, 4096).toInt(),
                  _webTextToSpeechMaxFrames,
                )
              : _settings.maxTokens.clamp(1, 4096).toInt(),
          topK: _settings.topK.clamp(1, 1000).toInt(),
          topP: _settings.topP.clamp(0.000001, 1).toDouble(),
          minP: minPSupported ? _settings.minP.clamp(0, 1).toDouble() : 0,
          temperature: math.max(0, _settings.temperature),
        ),
      );
      if (!_textToSpeechContextMatches(context)) {
        task.cancel();
        await task.done;
        return false;
      }
      _activeTextToSpeechTask = task;
      eventSubscription = task.events.listen((event) {
        if (!identical(_activeTextToSpeechTask, task) ||
            !_textToSpeechContextMatches(context)) {
          return;
        }
        if (event is TextToSpeechProgressEvent) {
          _textToSpeechProgress = event;
        } else if (event is TextToSpeechAudioChunkEvent) {
          _textToSpeechBufferedDuration = _bufferedDuration(
            event.sampleOffset + event.samples.length,
            event.sampleRateHz,
            event.channelCount,
          );
        } else {
          return;
        }
        if (!_isDisposed) {
          notifyListeners();
        }
      });

      final completion = await task.done;
      if (!_textToSpeechContextMatches(context)) {
        return false;
      }
      switch (completion.state) {
        case TextToSpeechCompletionState.completed:
          final result = completion.result;
          if (result == null || result.samples.isEmpty) {
            throw LlamaTextToSpeechException(
              'The model completed without returning audio samples.',
            );
          }
          _textToSpeechResult = result;
          return true;
        case TextToSpeechCompletionState.cancelled:
          _textToSpeechError = 'Speech synthesis cancelled.';
          return false;
        case TextToSpeechCompletionState.failed:
          throw completion.error ??
              LlamaTextToSpeechException('Speech synthesis failed.');
      }
    } catch (error) {
      if (_textToSpeechContextMatches(context)) {
        _textToSpeechError = error is LlamaUnsupportedException
            ? error.message
            : _formatTextToSpeechError(error);
      }
      return false;
    } finally {
      await eventSubscription?.cancel();
      if (identical(_activeTextToSpeechTask, task)) {
        _activeTextToSpeechTask = null;
      }
      final ownsActiveDone = identical(_activeTextToSpeechDone, operationDone);
      if (ownsActiveDone) {
        _activeTextToSpeechDone = null;
      }
      if (!operationDone.isCompleted) {
        operationDone.complete();
      }
      if (_activeTextToSpeechOperationId == context.operationId ||
          (_activeTextToSpeechOperationId == null && ownsActiveDone)) {
        _activeTextToSpeechOperationId = null;
        _isSynthesizingSpeech = false;
        _textToSpeechProgress = null;
        _textToSpeechBufferedDuration = Duration.zero;
        if (_activeGenerationOperationId == null &&
            _activeVoiceQuestionOperationId == null &&
            !_isTranscribing) {
          _isGenerating = false;
        }
        if (!_isDisposed) {
          notifyListeners();
        }
      }
    }
  }

  String _formatTextToSpeechError(Object error) {
    final displayError = _formatDisplayError(error);
    if (kIsWeb && displayError.contains('Aborted()')) {
      return 'WebGPU speech synthesis stopped, usually because the browser '
          'lost its GPU device or ran out of memory. Close other GPU-heavy '
          'tabs, reload the model, and retry a shorter sentence.';
    }
    return 'Speech synthesis failed: $displayError';
  }

  /// Cancels an active text-to-speech task.
  void cancelSpeechSynthesis() {
    _activeTextToSpeechTask?.cancel();
  }

  /// Removes the retained synthesized output from the example UI.
  void clearSynthesizedSpeech() {
    _clearTextToSpeechOutput();
    notifyListeners();
  }

  static Duration _bufferedDuration(
    int samples,
    int sampleRateHz,
    int channelCount,
  ) => sampleRateHz <= 0 || channelCount <= 0
      ? Duration.zero
      : Duration(
          microseconds:
              samples *
              Duration.microsecondsPerSecond ~/
              (sampleRateHz * channelCount),
        );

  void _clearTextToSpeechOutput() {
    _textToSpeechResult = null;
    _textToSpeechProgress = null;
    _textToSpeechBufferedDuration = Duration.zero;
    _textToSpeechError = null;
  }

  Future<void> _pickMediaPart({
    required FileType type,
    required Future<LlamaContentPart> Function(String path) fromPath,
    required Future<LlamaContentPart> Function(Uint8List bytes) fromBytes,
    required String browserReadError,
    required String fileReadError,
    required String debugLabel,
  }) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: type,
        allowMultiple: false,
        withData: kIsWeb,
      );
      if (result == null || result.files.isEmpty) {
        return;
      }

      final file = result.files.single;
      if (kIsWeb) {
        final bytes = file.bytes;
        if (bytes != null && bytes.isNotEmpty) {
          _addStagedPart(await fromBytes(bytes));
          return;
        }

        _addInfoMessage(browserReadError);
        notifyListeners();
        return;
      }

      final path = file.path;
      if (path != null && path.isNotEmpty) {
        _addStagedPart(await fromPath(path));
        return;
      }

      final bytes = file.bytes;
      if (bytes != null && bytes.isNotEmpty) {
        _addStagedPart(await fromBytes(bytes));
        return;
      }

      _addInfoMessage(fileReadError);
      notifyListeners();
    } catch (error) {
      _logDart(LlamaLogLevel.warn, 'Error picking $debugLabel: $error');
    }
  }

  Future<LlamaImageContent?> _prepareImagePartFromPath(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      return await _prepareImagePartFromBytes(bytes);
    } catch (error) {
      _logDart(
        LlamaLogLevel.warn,
        'Error preparing image bytes from path: $error',
      );
      return null;
    }
  }

  Future<LlamaImageContent?> _prepareImagePartFromBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      return null;
    }

    final resizedBytes = await _downscaleImageBytesIfNeeded(
      bytes,
      maxEdge: _multimodalMaxImageEdge,
    );
    return LlamaImageContent(bytes: resizedBytes);
  }

  Future<Uint8List> _downscaleImageBytesIfNeeded(
    Uint8List bytes, {
    required int maxEdge,
  }) async {
    ui.Codec? probeCodec;
    ui.Codec? resizedCodec;
    ui.Image? probedImage;
    ui.Image? resizedImage;

    try {
      probeCodec = await ui.instantiateImageCodec(bytes);
      final probeFrame = await probeCodec.getNextFrame();
      probedImage = probeFrame.image;
      final width = probedImage.width;
      final height = probedImage.height;
      final longestEdge = math.max(width, height);
      if (longestEdge <= maxEdge) {
        return bytes;
      }

      final scale = maxEdge / longestEdge;
      final targetWidth = math.max(1, (width * scale).round());
      final targetHeight = math.max(1, (height * scale).round());
      resizedCodec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
      );
      final resizedFrame = await resizedCodec.getNextFrame();
      resizedImage = resizedFrame.image;
      final byteData = await resizedImage.toByteData(
        format: ui.ImageByteFormat.png,
      );
      return byteData?.buffer.asUint8List() ?? bytes;
    } catch (_) {
      return bytes;
    } finally {
      resizedImage?.dispose();
      resizedCodec?.dispose();
      probedImage?.dispose();
      probeCodec?.dispose();
    }
  }

  void stopGeneration() {
    if (_isSynthesizingSpeech) {
      cancelSpeechSynthesis();
      notifyListeners();
      return;
    }
    if (_isTranscribing) {
      _invalidateActiveTranscription();
      notifyListeners();
      return;
    }
    if (_isGenerating) {
      final hadActiveGeneration = _activeGenerationOperationId != null;
      _invalidateActiveVoiceQuestion(releaseGeneration: true);
      _invalidateActiveGeneration(cancelNative: true);
      if (hadActiveGeneration) {
        _removeEmptyAssistantPlaceholder();
        _restoreSessionFromMessages();
      }
      notifyListeners();
    }
  }

  void _updateSettings(ChatSettings newSettings) {
    final declarationsChanged =
        _settings.toolDeclarations != newSettings.toolDeclarations;
    final loadPathsChanged =
        _settings.modelPath != newSettings.modelPath ||
        _settings.mmprojPath != newSettings.mmprojPath;
    if (loadPathsChanged) {
      if (_modelLoad case final request? when request.verifying) {
        request.cancellation.cancel();
      }
      _projectorVerification?.cancel();
    }
    final modelContextChanged =
        loadPathsChanged ||
        _settings.directMediaInput != newSettings.directMediaInput ||
        _settings.modelSupportsAudio != newSettings.modelSupportsAudio ||
        _settings.modelSupportsSpeechToText !=
            newSettings.modelSupportsSpeechToText ||
        _settings.modelSupportsTextToSpeech !=
            newSettings.modelSupportsTextToSpeech;
    final hadActiveGeneration = _activeGenerationOperationId != null;
    if (modelContextChanged) {
      _invalidateActiveTextToSpeech(clearOutput: true);
      _invalidateActiveVoiceQuestion(releaseGeneration: true);
      _invalidateActiveGeneration(cancelNative: true);
    }
    _settings = newSettings;
    if (modelContextChanged && hadActiveGeneration) {
      _removeEmptyAssistantPlaceholder();
      _restoreSessionFromMessages();
    }
    if (declarationsChanged) {
      _rebuildDeclaredToolsFromSettings();
    }
    _scheduleSettingsSave();
    _syncActiveConversationSnapshot(touchUpdatedAt: false);
    notifyListeners();
  }

  void _scheduleSettingsSave() {
    _settingsSaveDebounce?.cancel();
    _settingsSaveDebounce = Timer(_settingsSaveDebounceDelay, () {
      _settingsSaveDebounce = null;
      unawaited(_settingsService.saveSettings(_settings));
    });
  }

  Future<void> _saveSettingsNow() async {
    _settingsSaveDebounce?.cancel();
    _settingsSaveDebounce = null;
    await _settingsService.saveSettings(_settings);
  }

  void updateTemperature(double value) =>
      _updateSettings(_settings.copyWith(temperature: value));
  void updateTopK(int value) =>
      _updateSettings(_settings.copyWith(topK: value));
  void updateTopP(double value) =>
      _updateSettings(_settings.copyWith(topP: value));
  void updateMinP(double value) =>
      _updateSettings(_settings.copyWith(minP: value.clamp(0.0, 1.0)));
  void updatePenalty(double value) =>
      _updateSettings(_settings.copyWith(penalty: value.clamp(0.8, 2.0)));
  void updateContextSize(int value) {
    final effectiveContextSize = value == 0 ? 0 : value.clamp(512, 32768);
    _updateSettings(
      _settings.copyWith(
        contextSize: effectiveContextSize,
        autoTuneRequestedContextSize: effectiveContextSize,
      ),
    );
  }

  void updateMaxTokens(int value) =>
      _updateSettings(_settings.copyWith(maxTokens: value.clamp(512, 32768)));
  void updateGpuLayers(int value) {
    final normalized = value >= 99 ? 99 : value.clamp(0, 98);
    _updateSettings(
      _settings.copyWith(
        gpuLayers: normalized,
        autoTuneModelParams:
            _settings.preferredBackend == GpuBackend.auto && normalized >= 99,
        autoTuneRequestedContextSize: normalized >= 99
            ? _settings.autoTuneRequestedContextSize ?? _settings.contextSize
            : _settings.autoTuneRequestedContextSize,
      ),
    );
  }

  void updateNumberOfThreads(int value) =>
      _updateSettings(_settings.copyWith(numberOfThreads: value.clamp(0, 64)));
  void updateNumberOfThreadsBatch(int value) => _updateSettings(
    _settings.copyWith(numberOfThreadsBatch: value.clamp(0, 128)),
  );
  void updateBatchSize(int value) {
    final normalized = value.clamp(0, 32768);
    final microBatchSize =
        normalized > 0 && _settings.microBatchSize > normalized
        ? normalized
        : _settings.microBatchSize;
    _updateSettings(
      _settings.copyWith(batchSize: normalized, microBatchSize: microBatchSize),
    );
  }

  void updateMicroBatchSize(int value) {
    final normalized = value.clamp(0, 32768);
    final capped = _settings.batchSize > 0
        ? math.min(normalized, _settings.batchSize)
        : normalized;
    _updateSettings(_settings.copyWith(microBatchSize: capped));
  }

  void updateLogLevel(LlamaLogLevel value) {
    _updateSettings(_settings.copyWith(logLevel: value));
    LlamaLogging.configure(level: value, nativeLevel: _settings.nativeLogLevel);
  }

  void updateNativeLogLevel(LlamaLogLevel value) {
    _updateSettings(_settings.copyWith(nativeLogLevel: value));
    LlamaLogging.configure(level: _settings.logLevel, nativeLevel: value);
  }

  void updateToolsEnabled(bool value) {
    if (value && !_templateSupportsTools) {
      _addInfoMessage(
        _toolCallingUnsupportedReason ??
            'Tool calling is unavailable for this loaded runtime/template.',
      );
      notifyListeners();
      return;
    }
    _updateSettings(_settings.copyWith(toolsEnabled: value));
  }

  bool updateToolDeclarations(String declarationsJson) {
    final normalized = _toolDeclarationService.normalizeDeclarations(
      declarationsJson,
    );
    try {
      final parsed = _toolDeclarationService.parseDefinitions(
        normalized,
        handlerFor: _hostToolService.handlerFor,
      );
      _declaredTools = parsed;
      _toolDeclarationsError = null;
      _updateSettings(_settings.copyWith(toolDeclarations: normalized));
      return true;
    } catch (error) {
      _toolDeclarationsError = _toolDeclarationService.formatError(
        error,
        fallback: 'Tool declarations are invalid.',
      );
      notifyListeners();
      return false;
    }
  }

  void resetToolDeclarations() {
    updateToolDeclarations(_defaultToolDeclarationsJson);
  }

  void updateThinkingEnabled(bool value) {
    if (value && !_thinkingControlsSupported) {
      _addInfoMessage(
        'Thinking controls are unavailable for this loaded runtime.',
      );
      notifyListeners();
      return;
    }
    _updateSettings(_settings.copyWith(thinkingEnabled: value));
  }

  void updateThinkingBudgetTokens(int value) {
    _updateSettings(
      _settings.copyWith(thinkingBudgetTokens: value.clamp(0, 8192)),
    );
  }

  void updateSingleTurnMode(bool value) {
    _updateSettings(_settings.copyWith(singleTurnMode: value));
  }

  Future<void> unloadModel() async {
    final request = _modelLoad;
    _modelLoad = null;
    if (request != null) {
      request.unloadQueued = true;
      request.cancellation.cancel();
    }
    _projectorLoadGeneration++;
    _projectorVerification?.cancel();
    final work = _queueEngineWork();
    var unloaded = false;
    try {
      await _cancelAndAwaitAudioRecording();
      await _cancelAndAwaitActiveTranscription();
      await _cancelAndAwaitActiveTextToSpeech();
      if (_isDisposed) return;
      _clearTextToSpeechOutput();
      stopGeneration();
      _cancelActiveModelPrefetch();
      _liveSpeechModelDownloadCancelToken?.cancel(
        'Live transcription model download cancelled during unload.',
      );
      _liveSpeechModelDownloadCancelToken = null;
      await work.ready;
      if (_isDisposed) return;
      await _chatService.unloadModel();
      unloaded = true;
    } finally {
      await work.ready;
      work.done.complete();
      if (_modelLoad == null && !_isDisposed) {
        _isInitializing = false;
        _loadingProgress = 0.0;
        if (unloaded || !_chatService.engine.isReady) {
          _session?.reset();
          _session = null;
          _error = null;
          _clearLoadedRuntimeState(activeBackend: 'Unloaded', contextLimit: 0);
        } else {
          _isLoaded = true;
        }
        _syncActiveConversationSnapshot(touchUpdatedAt: false);
        notifyListeners();
      }
    }
  }

  void updateModelPath(String path) {
    unawaited(_cancelAndAwaitAudioRecording());
    _updateSettings(
      _settings.copyWith(
        modelPath: path,
        modelSupportsVision: false,
        modelSupportsAudio: false,
        modelSupportsSpeechToText: false,
        modelSupportsTextToSpeech: false,
        directMediaInput: false,
      ),
    );
  }

  /// Apply model-specific recommended generation and runtime parameters.
  void applyModelPreset(DownloadableModel model) {
    unawaited(_cancelAndAwaitAudioRecording());
    final shouldKeepToolsEnabled =
        model.supportsToolCalling && _settings.toolsEnabled;
    final shouldUseReducedAndroidContext =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        model.name == 'Qwen3.5 0.8B Instruct';
    final shouldPreferCpuOnAndroid =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        model.name == 'Qwen3.5 0.8B Instruct' &&
        (_settings.preferredBackend == GpuBackend.auto ||
            _settings.preferredBackend == GpuBackend.vulkan ||
            _settings.preferredBackend == GpuBackend.cpu);
    final mediaInputMode = model.mediaInputModeFor(web: kIsWeb);

    _updateSettings(
      _settings.copyWith(
        temperature: model.preset.temperature,
        topK: model.preset.topK,
        topP: model.preset.topP,
        minP: model.preset.minP,
        penalty: model.preset.penalty,
        contextSize: shouldUseReducedAndroidContext
            ? 2048
            : model.preset.contextSize,
        maxTokens: model.preset.maxTokens,
        gpuLayers: shouldPreferCpuOnAndroid ? 0 : model.preset.gpuLayers,
        autoTuneModelParams:
            !shouldPreferCpuOnAndroid &&
            _settings.preferredBackend == GpuBackend.auto &&
            model.preset.gpuLayers >= 99,
        autoTuneRequestedContextSize: shouldUseReducedAndroidContext
            ? 2048
            : model.preset.contextSize,
        preferredBackend: shouldPreferCpuOnAndroid
            ? GpuBackend.cpu
            : _settings.preferredBackend,
        toolsEnabled: shouldKeepToolsEnabled,
        thinkingEnabled: model.preset.thinkingEnabled,
        thinkingBudgetTokens: model.preset.thinkingBudgetTokens,
        singleTurnMode: false,
        modelSupportsVision: model.supportsVisionFor(web: kIsWeb),
        modelSupportsAudio: model.supportsAudioFor(web: kIsWeb),
        modelSupportsSpeechToText: model.supportsSpeechToTextFor(web: kIsWeb),
        modelSupportsTextToSpeech: model.supportsTextToSpeechFor(web: kIsWeb),
        directMediaInput: mediaInputMode == ModelMediaInputMode.direct,
        // Auto uses the size for native memory planning; WebGPU also uses it
        // to select the mem64 core before loading large models.
        modelBytesHint: model.sizeBytesFor(web: kIsWeb),
      ),
    );

    if (shouldPreferCpuOnAndroid) {
      _addInfoMessage(
        'On Android, Qwen3.5 0.8B currently runs faster and more reliably in CPU mode than Vulkan. You can switch back manually in Inference settings if you want to compare.',
      );
      notifyListeners();
    }
  }

  void _updateThinkingControlSupport(Map<String, String> metadata) {
    if (usesLiteRtLmWeb) {
      _thinkingControlsSupported =
          _engineCapabilities.supportsMultiTurnChat &&
          metadata['llamadart.litert_lm_web.thinking_off'] == 'true';
      if (!_thinkingControlsSupported) {
        _addInfoMessage(
          'Thinking controls are unavailable for this LiteRT-LM Web runtime, '
          'so the model uses its default thinking behavior.',
        );
      }
      return;
    }
    _thinkingControlsSupported = _engineCapabilities.supportsMultiTurnChat;
    if (_thinkingControlsSupported || !_settings.thinkingEnabled) {
      return;
    }

    _settings = _settings.copyWith(thinkingEnabled: false);
    unawaited(_saveSettingsNow());
    _addInfoMessage(
      'Thinking controls disabled for this runtime: it passes only the latest message to the model.',
    );
  }

  void _updateToolTemplateSupport(Map<String, String> metadata) {
    // This app runs the model's calls itself, so it needs a reply cut off at
    // a token limit reported; LiteRT-LM Web reports it only on runtimes that
    // pass its load probe (#919).
    final backend = _chatService.engine.backend;
    final unreportedTruncation =
        kIsWeb &&
        _engineCapabilities.runtime == LlamaRuntime.liteRtLm &&
        (backend is! BackendGenerationLimitSupport ||
            (backend as BackendGenerationLimitSupport)
                    .generationLimitUnsupportedReason !=
                null);
    if (!_engineCapabilities.supportsToolCalling || unreportedTruncation) {
      _detectedChatFormat = ChatFormat.contentOnly;
      _templateSupportsTools = false;
      final reason = _engineCapabilities.supportsToolCalling
          ? 'Tool calling disabled for LiteRT-LM Web in this app: it runs tool calls automatically, and this runtime does not report a reply cut off at the token limit. Use GGUF/WebGPU or a native LiteRT-LM target.'
          : 'Tool calling disabled for this runtime: it does not pass tools to the model. Use GGUF/WebGPU or a native LiteRT-LM target for structured tool calls.';
      _toolCallingUnsupportedReason = reason;
      if (_settings.toolsEnabled) {
        _settings = _settings.copyWith(toolsEnabled: false);
        unawaited(_saveSettingsNow());
      }
      _addInfoMessage(reason);
      return;
    }

    final toolTemplate = metadata['tokenizer.chat_template.tool_use'];
    // LiteRT-LM parses with this template when its runtime renders another.
    final defaultTemplate =
        metadata['llamadart.chat_template.parsing'] ??
        metadata['tokenizer.chat_template'];

    final hasDedicatedToolTemplate =
        toolTemplate != null && toolTemplate.trim().isNotEmpty;
    final effectiveTemplate = hasDedicatedToolTemplate
        ? toolTemplate
        : defaultTemplate;

    if (effectiveTemplate == null || effectiveTemplate.trim().isEmpty) {
      _detectedChatFormat = null;
      _templateSupportsTools = true;
      _toolCallingUnsupportedReason = null;
      return;
    }

    final format = ChatTemplateEngine.detectFormat(effectiveTemplate);
    _detectedChatFormat = format;

    final reason =
        ChatTemplateEngine.toolCallsUnsupportedReason(format) ??
        (!hasDedicatedToolTemplate && format == ChatFormat.contentOnly
            ? 'The template is content-only.'
            : null);
    _toolCallingUnsupportedReason = reason;
    _templateSupportsTools = reason == null;

    if (_settings.toolsEnabled && reason != null) {
      _settings = _settings.copyWith(toolsEnabled: false);
      unawaited(_saveSettingsNow());
      _addInfoMessage('Tool calling disabled for this model. $reason');
    }
  }

  Future<String?> _getBackendInfoBestEffort() async {
    try {
      return await _chatService.engine.getBackendName();
    } catch (_) {
      return null;
    }
  }

  Future<String?> _getAvailableBackendInfoBestEffort() async {
    try {
      return await _chatService.engine.getAvailableBackends();
    } catch (_) {
      return null;
    }
  }

  Future<int?> _getResolvedGpuLayersBestEffort() async {
    try {
      return await _chatService.engine.getResolvedGpuLayers();
    } catch (_) {
      return null;
    }
  }

  void updateMmprojPath(String path) {
    unawaited(_cancelAndAwaitAudioRecording());
    _updateSettings(_settings.copyWith(mmprojPath: path));
  }

  Future<bool> loadConfiguredMmproj({
    String successMessage = 'Multimodal projector loaded.',
  }) {
    // Loading replaces the session, so an in-flight reply is stopped first,
    // as other projector and model changes do.
    if (_activeGenerationOperationId != null) {
      stopGeneration();
    }
    return _loadConfiguredMmproj(
      successMessage: successMessage,
      restoreSessionMedia: true,
    );
  }

  // On-demand loads run inside a send whose session identity is already
  // captured, so they keep the current session instead of replacing it.
  Future<bool> _loadConfiguredMmproj({
    required String successMessage,
    required bool restoreSessionMedia,
  }) async {
    final generation = ++_projectorLoadGeneration;
    _projectorVerification?.cancel();
    final modelPath = _settings.modelPath;
    final mmprojPath = (_settings.mmprojPath ?? '').trim();
    CancelToken? verification;
    ({Future<void> ready, Completer<void> done})? engineWork;
    var attached = false;
    var published = false;
    bool isCurrent() =>
        !_isDisposed &&
        generation == _projectorLoadGeneration &&
        modelPath == _settings.modelPath &&
        mmprojPath == (_settings.mmprojPath ?? '').trim() &&
        verification?.isCancelled != true;

    _sharedModelIntegrityError = null;
    await _cancelAndAwaitAudioRecording();
    if (!isCurrent()) return false;
    if (mmprojPath.isEmpty) {
      _addInfoMessage(
        'No mmproj is configured for the active model. Select a multimodal preset or add a matching mmproj first.',
      );
      notifyListeners();
      return false;
    }

    if (!_isLoaded || !_chatService.engine.isReady) {
      _addInfoMessage('Load the model first, then enable mmproj.');
      notifyListeners();
      return false;
    }

    if (_mmprojLoaded && _loadedMmprojPath == mmprojPath) {
      final vision = await _chatService.engine.supportsVision;
      if (!isCurrent()) return false;
      final audio = await _chatService.engine.supportsAudio;
      if (!isCurrent()) return false;
      _supportsVision = vision;
      _supportsAudio = audio;
      notifyListeners();
      return true;
    }

    try {
      if (_modelService
          case final model_service.SharedPinnedModelVerifier verifier) {
        final token = verification = _projectorVerification = CancelToken();
        await verifier.verifySharedPinnedAssets(
          projectorPath: mmprojPath,
          cancelToken: token,
        );
      }
      if (!isCurrent() || !_isLoaded || _isInitializing) return false;
      engineWork = _queueEngineWork();
      await engineWork.ready;
      if (!isCurrent() || !_isLoaded || _isInitializing) return false;
      await _chatService.loadMultimodalProjector(mmprojPath);
      attached = true;
      if (!isCurrent()) return false;
      final vision = await _chatService.engine.supportsVision;
      if (!isCurrent()) return false;
      final audio = await _chatService.engine.supportsAudio;
      if (!isCurrent()) return false;
      _mmprojLoaded = true;
      _loadedMmprojPath = mmprojPath;
      _supportsVision = vision;
      _supportsAudio = audio;
      if (restoreSessionMedia) {
        _restoreSessionFromMessages();
      }
      _addInfoMessage(successMessage);
      published = true;
      notifyListeners();
      return true;
    } catch (error) {
      if (!isCurrent()) return false;
      if (error is model_service.SharedModelIntegrityException) {
        _sharedModelIntegrityError = error.message;
      }
      final text = error is model_service.SharedModelIntegrityException
          ? error.message
          : error.toString();
      _addInfoMessage(
        text.startsWith('Exception: ') ? text.substring(11) : text,
      );
      notifyListeners();
      return false;
    } finally {
      try {
        if (attached && !published && !_isDisposed) {
          await _chatService.unloadMultimodalProjector();
          _mmprojLoaded = false;
          _loadedMmprojPath = null;
        }
      } catch (_) {
        _logDart(LlamaLogLevel.warn, 'Could not unload an obsolete projector.');
      } finally {
        engineWork?.done.complete();
        if (identical(_projectorVerification, verification)) {
          _projectorVerification = null;
        }
      }
    }
  }

  Future<void> clearMmprojPath() async {
    await _cancelAndAwaitAudioRecording();
    if ((_settings.mmprojPath ?? '').isEmpty && !_mmprojLoaded) {
      return;
    }

    if (_mmprojLoaded) {
      try {
        await _chatService.unloadMultimodalProjector();
      } catch (error) {
        _logDart(LlamaLogLevel.warn, 'Failed to unload active mmproj: $error');
        _addInfoMessage(
          'Failed to unload the active mmproj cleanly. Reload the model if text output still looks wrong.',
        );
      }
    }

    _updateSettings(_settings.copyWith(mmprojPath: ''));
    _loadedMmprojPath = null;
    _supportsVision = false;
    _supportsAudio = false;
    _mmprojLoaded = false;
    _restoreSessionFromMessages();
    _addInfoMessage(
      'Switched to text-only mode. Multimodal projector cleared.',
    );
    notifyListeners();
  }

  Future<void> updatePreferredBackend(GpuBackend backend) {
    final restoresGpuOffload =
        backend != GpuBackend.cpu && _settings.gpuLayers == 0;
    _updateSettings(
      _settings.copyWith(
        preferredBackend: backend,
        gpuLayers: restoresGpuOffload ? 99 : _settings.gpuLayers,
        autoTuneModelParams:
            backend == GpuBackend.auto &&
            (restoresGpuOffload || _settings.autoTuneModelParams),
        autoTuneRequestedContextSize: backend == GpuBackend.auto
            ? _settings.autoTuneRequestedContextSize ?? _settings.contextSize
            : _settings.autoTuneRequestedContextSize,
      ),
    );
    _messages.add(
      ChatMessage(
        text: restoresGpuOffload
            ? 'Backend preference set to ${backend.name}. GPU offload restored to Max; reload model to apply.'
            : 'Backend preference set to ${backend.name}. Reload model to apply.',
        isUser: false,
        isInfo: true,
      ),
    );
    _syncActiveConversationSnapshot();
    notifyListeners();
    return Future<void>.value();
  }

  void _onCudaRuntimeChanged() {
    final available = cudaRuntime?.usableDirectory != null;
    if (_isDisposed || _hasDownloadedCuda == available) return;
    _hasDownloadedCuda = available;
    notifyListeners();
  }

  @override
  void dispose() {
    cudaRuntime?.removeListener(_onCudaRuntimeChanged);
    _modelLoad?.cancellation.cancel();
    _projectorVerification?.cancel();
    _isDisposed = true;
    _isInitializing = false;
    _isLoaded = false;
    unawaited(_audioRecordingInterruptions?.cancel());
    _audioRecordingInterruptions = null;
    _settingsSaveDebounce?.cancel();
    _settingsSaveDebounce = null;
    unawaited(_settingsService.saveSettings(_settings));
    final recordingDone = _cancelAndAwaitAudioRecording();
    final transcriptionDone = _cancelAndAwaitActiveTranscription();
    final liveSpeechDone = cancelLiveSpeechTranscription();
    final textToSpeechDone = _cancelAndAwaitActiveTextToSpeech();
    stopGeneration();
    _cancelActiveModelPrefetch();
    _session?.reset();
    _session = null;
    unawaited(() async {
      await recordingDone;
      await transcriptionDone;
      await liveSpeechDone;
      await textToSpeechDone;
      await _audioRecordingService.dispose();
      await _liveSpeechTranscriptionService.dispose();
      await _chatService.dispose();
    }());
    super.dispose();
  }

  /// Stops all work and frees every model. A call made while a shutdown
  /// runs waits for it, so a second quit request cannot exit before the
  /// model is freed.
  Future<void> shutdown() => _shutdown ??= _runShutdown().whenComplete(() {
    _shutdown = null;
  });

  Future<void> _runShutdown() async {
    // The engine is freed even if an earlier step fails: a model left
    // loaded at exit aborts the process on macOS Metal.
    try {
      await _saveSettingsNow();
      await _cancelAndAwaitAudioRecording();
      await cancelLiveSpeechTranscription();
      await _cancelAndAwaitActiveTranscription();
      await _cancelAndAwaitActiveTextToSpeech();
      stopGeneration();
      _cancelActiveModelPrefetch();
      _liveSpeechModelDownloadCancelToken?.cancel(
        'Live transcription model download cancelled during shutdown.',
      );
      _liveSpeechModelDownloadCancelToken = null;
      _session?.reset();
      _session = null;
      _isLoaded = false;
      _loadedModelPath = null;
      _loadedMmprojPath = null;
      _supportsVision = false;
      _supportsAudio = false;
      _mmprojLoaded = false;
      _runtimeGpuLayers = null;
      _runtimeThreads = null;
      _runtimeThreadPoolSize = null;
      _runtimeExecution = null;
      _runtimeCoreVariant = null;
      _runtimeWorkerFallbackReason = null;
      _runtimeNotes = null;
      _runtimeModelSource = null;
      _runtimeModelCacheState = null;
      await _audioRecordingService.dispose();
      await _liveSpeechTranscriptionService.dispose();
    } finally {
      await _chatService.dispose();
    }
  }

  void _invalidateActiveTranscription() {
    _conversationRevision += 1;
    _activeSpeechToTextTask?.cancel();
  }

  Future<void> _cancelAndAwaitActiveTranscription() async {
    final task = _activeSpeechToTextTask;
    final done = _activeTranscriptionDone;
    if (!_isTranscribing && task == null && done == null) {
      return;
    }
    _conversationRevision += 1;
    task?.cancel();
    if (task != null) {
      await task.done;
    }
    if (done != null) {
      await done.future;
    }
  }

  Future<void> _cancelAndAwaitActiveTextToSpeech() async {
    final task = _activeTextToSpeechTask;
    final done = _activeTextToSpeechDone;
    if (!_isSynthesizingSpeech && task == null && done == null) {
      return;
    }
    task?.cancel();
    if (task != null) {
      await task.done;
    }
    if (done != null) {
      await done.future;
    }
  }

  bool _textToSpeechContextMatches(_TextToSpeechContext context) =>
      _activeTextToSpeechOperationId == context.operationId &&
      _isSynthesizingSpeech &&
      context.conversationRevision == _conversationRevision &&
      context.modelPath == _settings.modelPath &&
      context.mmprojPath == _settings.mmprojPath &&
      context.conversationId == _activeConversationId;

  void _invalidateActiveTextToSpeech({bool clearOutput = false}) {
    _activeTextToSpeechOperationId = null;
    _activeTextToSpeechTask?.cancel();
    if (clearOutput) {
      _clearTextToSpeechOutput();
    }
  }

  Future<void> _cancelAndAwaitAudioRecording({bool showMessage = false}) async {
    final activeCancellation = _activeRecordingCancellationDone;
    if (activeCancellation != null) {
      await activeCancellation.future;
      return;
    }

    final transition = _activeRecordingTransitionDone;
    if (_audioRecordingState == ChatAudioRecordingState.idle &&
        transition == null) {
      return;
    }

    final cancellationDone = Completer<void>();
    _activeRecordingCancellationDone = cancellationDone;
    final conversationRevision = _conversationRevision;
    final revision = ++_audioRecordingRevision;
    _audioRecordingTimer?.cancel();
    _audioRecordingTimer = null;
    _audioRecordingState = ChatAudioRecordingState.cancelling;
    if (!_isDisposed) {
      notifyListeners();
    }

    try {
      if (transition != null) {
        await transition.future;
      }
      await _audioRecordingService.cancel();
    } finally {
      if (revision == _audioRecordingRevision) {
        _resetAudioRecordingState();
        if (showMessage &&
            !_isDisposed &&
            conversationRevision == _conversationRevision) {
          _addInfoMessage('Microphone recording cancelled.');
        }
      }
      if (identical(_activeRecordingCancellationDone, cancellationDone)) {
        _activeRecordingCancellationDone = null;
      }
      if (!cancellationDone.isCompleted) {
        cancellationDone.complete();
      }
      if (!_isDisposed) {
        notifyListeners();
      }
    }
  }

  Future<void> estimateDynamicSettings() async {
    try {
      String? probedBackendInfo;
      if (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          (_settings.preferredBackend == GpuBackend.auto ||
              _settings.preferredBackend == GpuBackend.vulkan)) {
        try {
          final devices = await _chatService.engine.listGpuDevices(
            probeBackends: const [GpuBackend.vulkan],
          );
          if (devices.isNotEmpty) {
            probedBackendInfo = devices
                .map((device) => device.backend.name.toUpperCase())
                .toSet()
                .join(', ');
            _availableDevices = {
              ..._availableDevices,
              ...devices.map(
                (device) =>
                    '${device.backend.name.toUpperCase()}: ${device.description}',
              ),
            }.toList(growable: false);
          }
        } catch (e) {
          _logDart(
            LlamaLogLevel.warn,
            'Vulkan capability probe failed during Auto tuning: $e',
          );
        }
      }
      final vram = await _chatService.engine.getVramInfo();
      final backendInfo =
          probedBackendInfo ?? await _getAvailableBackendInfoBestEffort();
      final catalogModel = _downloadableModelForCurrentSettings();
      final modelBytes =
          _settings.modelBytesHint ??
          catalogModel?.sizeBytesFor(web: kIsWeb) ??
          0;
      final estimate = _runtimeProfileService.estimateDynamicSettings(
        totalVramBytes: vram.total,
        freeVramBytes: vram.free,
        isWeb: kIsWeb,
        preferredBackend: _settings.preferredBackend,
        currentContextSize:
            _settings.autoTuneRequestedContextSize ?? _settings.contextSize,
        modelBytes: modelBytes,
        backendInfo: backendInfo,
      );

      _updateSettings(
        _settings.copyWith(
          gpuLayers: estimate.gpuLayers,
          contextSize: estimate.contextSize,
        ),
      );
    } catch (e) {
      _logDart(LlamaLogLevel.warn, "Error estimating dynamic settings: $e");
    }
  }
}
