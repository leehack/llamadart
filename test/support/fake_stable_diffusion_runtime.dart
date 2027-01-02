import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_bindings.dart'
    as sd;
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_params.dart';
import 'package:llamadart/src/core/image/image_editing_request.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';

final class RecordingStableDiffusionOptions
    implements StableDiffusionOptionSink {
  final values = <String, Object>{};

  @override
  void setBool(String key, bool value) => values[key] = value;
  @override
  void setInt(String key, int value) => values[key] = value;
  @override
  void setFloat(String key, double value) => values[key] = value;
  @override
  void setFloats(String key, List<double> value) => values[key] = value;
  @override
  void setString(String key, String value) => values[key] = value;
  @override
  void setImage(String key, ImageEditingPixels image) => values[key] = image;
  @override
  void setImages(String key, List<ImageEditingPixels> images) =>
      values[key] = images;
  @override
  void setLoras(String key, List<ImageGenerationSessionLora> loras) =>
      values[key] = loras;
}

/// Resolves [lookup]'s image calls against a fake `sd_commit` export.
StableDiffusionCalls? resolveFakeStableDiffusionExports(
  Pointer<NativeType> Function(String) lookup, {
  String? commit = 'da52b0f',
  String? releaseTag,
}) {
  final text = commit?.toNativeUtf8().cast<Char>() ?? nullptr;
  final export = NativeCallable<Pointer<Char> Function()>.isolateLocal(
    () => text,
  );
  Pointer<NativeType> symbol(String name) =>
      name == 'sd_commit' ? export.nativeFunction : lookup(name);
  try {
    return releaseTag == null
        ? StableDiffusionCalls.tryResolve(symbol: symbol)
        : StableDiffusionCalls.tryResolve(
            symbol: symbol,
            releaseTag: releaseTag,
          );
  } finally {
    export.close();
    malloc.free(text);
  }
}

const _workerIsolateName = 'llamadart-image-generation';

// Byte offsets into the state block both isolates share.
const _enabled = 0;
const _cancelled = 1;
const _resume = 2;
const _missingInWorker = 3;
const _rejectLoad = 4;
const _videoOnly = 5;
const _throwInGenerate = 6;
const _holdStart = 7;
const _pauseAfter = 8;
const _loadReports = 12;
const _decodeReports = 16;
const _reportsPerRead = 20;
const _olderRelease = 24;
const _logEnabled = 25;
const _quietReject = 26;
const _holdLogDrain = 27;
const _racingReads = 28;
const _returnImagesDespiteError = 29;
const _controlNetLoaded = 30;
const _hideControlNet = 31;
const _latest = 32;
const _modelVersion = 40;
const _ring = 64;
const _ringSlots = 16384;
const _logState = _ring + _ringSlots * 8;
const _logThreshold = _logState;
const _logHistory = _logState + 4;
const _logLatest = _logState + 8;
const _logReadTo = _logState + 16;
const _logDropped = _logState + 24;
const _gpuCount = _logState + 32;
const _freeDelay = _logState + 36;
const _lastErrorLength = _logState + 56;
const _lastError = _logState + 64;
const _lastErrorBytes = 1024;
const _modelPath = _lastError + _lastErrorBytes;
const _modelPathBytes = 512;
const _fileRoles = [
  'model',
  'diffusionModel',
  'vae',
  'taesd',
  'clipL',
  'clipG',
  't5xxl',
  'llm',
  'controlNet',
];
const _logSlots = _modelPath + _modelPathBytes * 9;
const _logSlotCount = 256;
const _logSlotBytes = 512;
// One GPU: status and type as Int32, then total and free as Int64.
const _gpus = _logSlots + _logSlotCount * _logSlotBytes;
const _gpuBytes = 24;
const _maxGpus = 4;
const _generationErrorLength = _gpus + _maxGpus * _gpuBytes;
const _generationError = _generationErrorLength + 8;
const _generationErrorBytes = 1024;
const _conditioningCacheSize = _generationError + _generationErrorBytes;
const _vaeTiling = _conditioningCacheSize + 4;
const _imageInput = (_vaeTiling + 39) & ~7;
const _imageInputBytes = 96;
const _controlInput = _imageInput + _imageInputBytes * 2;
const _controlInputBytes = 64;
const _loadsFp8AsF16OnMetal = _controlInput + _controlInputBytes * 2;
const _intrinsicTinyPolicy = _loadsFp8AsF16OnMetal + 1;
const _intrinsicTinyMissingWorker = _loadsFp8AsF16OnMetal + 2;
const _wrongAbiInWorker = _loadsFp8AsF16OnMetal + 3;
const _noRequiredLoras = _loadsFp8AsF16OnMetal + 4;
// Hires: enabled and ignore flags as bytes, then upscaler, target width and
// height and steps as Int32, strength and scale as Float, the custom sigma
// count as Int32 and the upscaler model path address as Int64.
const _hires = _loadsFp8AsF16OnMetal + 8;
const _hiresBytes = 40;
// References at entry and after the held start: the count, then width,
// height, channels, sum and position-weighted sum of the first
// [_recordedReferences] references, all as Int64.
const _referenceInput = _hires + _hiresBytes;
const _recordedReferences = 4;
const _referenceInputBytes = 8 + _recordedReferences * 5 * 8;
const _badResultSize = _referenceInput + _referenceInputBytes * 2;
const _rejectPromptOption = _badResultSize + 1;
const _rejectControlType = _rejectPromptOption + 1;
const _liveInputTensors = (_rejectPromptOption + 4) & ~3;
const _previewEnabled = _liveInputTensors + 4;
const _previewBusy = _previewEnabled + 1;
const _previewUnsupported = _previewEnabled + 2;
const _previewSlotsFull = _previewEnabled + 3;
const _previewRequest = _previewEnabled + 4;
const _previewSequence = _previewRequest + 4;
const _previewDropped = _previewSequence + 4;
const _previewReadCount = _previewDropped + 4;
const _previewInterval = _previewReadCount + 4;
const _previewWritten = _previewInterval + 4;
const _previewAfter = _previewWritten + 4;
const _previewFrame = _previewAfter + 4;
const _ordinaryGenerationBusy = _previewFrame + 7 * 4;
const _generationUnsupported = _ordinaryGenerationBusy + 1;
const _rejectSamplingOption = _generationUnsupported + 1;
const _rejectSigmasOption = _rejectSamplingOption + 1;
const _missingSigmaSetter = _rejectSigmasOption + 1;
const _upscaleFamily = _missingSigmaSetter + 1;
const _upscaleScale = _upscaleFamily + 1;
const _upscaleIgnoresCancel = _upscaleScale + 1;
const _upscaleWrongResultAxis = _upscaleIgnoresCancel + 1;
const _requestStatus = _upscaleWrongResultAxis + 1;
const _loadStatus = _requestStatus + 1;
const _deviceLost = _loadStatus + 1;
const _hideDeviceLost = _deviceLost + 1;
const _loseDeviceOnRequest = _hideDeviceLost + 1;
const _ipProgram = _loseDeviceOnRequest + 1;
const _ipAdapterWrongWidth = _ipProgram + 1;
const _ipAdapterWrongHeight = _ipAdapterWrongWidth + 1;
const _ipPlusProgram = _ipAdapterWrongHeight + 1;
const _stateBytes = _ipPlusProgram + 1;

// sd_log_level_t.
const _sdLogDebug = 0;
const _sdLogInfo = 2;
const _sdLogError = 4;

/// A stand-in for the stable_diffusion runtime, shared by the two isolates of
/// a `StableDiffusionImageWorker`.
///
/// It records every call made through [resolver] with the isolate that made
/// it, and reports progress the way stable-diffusion.cpp does: a generation
/// clears a pending cancel when it starts, samples every image of a batch
/// (`0/steps` when a pass starts, `k/steps` after step `k`) and only then
/// decodes, and looks at a cancel before each step and before each decode.
/// Like the real recorder it numbers reports from 1 for the whole process and
/// keeps the [history] most recent ones.
///
/// It logs the way the runtime of `StableDiffusionCalls.optionalNativeRelease`
/// does once its recorder is enabled: a load logs the file it loads at
/// `SD_LOG_INFO` and why it failed at `SD_LOG_ERROR`, and a generation logs
/// one `SD_LOG_DEBUG` and one `SD_LOG_INFO` message. Messages below the level
/// set are not recorded, and the oldest ones leave when more than
/// `logHistory` are kept.
final class FakeStableDiffusionRuntime {
  /// Creates a runtime that keeps [history] progress reports and [logHistory]
  /// log messages.
  FakeStableDiffusionRuntime({
    this.history = StableDiffusionCalls.progressHistory,
    int logHistory = 64,
  }) : _state = calloc<Uint8>(_stateBytes) {
    _state.cast<Int32>()[_pauseAfter ~/ 4] = -1;
    _state.cast<Int32>()[_logThreshold ~/ 4] = _sdLogInfo;
    _state.cast<Int32>()[_logHistory ~/ 4] = logHistory;
    _state.cast<Int32>()[_gpuCount ~/ 4] = -2;
    _state.cast<Int32>()[_generationErrorLength ~/ 4] = -1;
    _state[_upscaleScale] = 4;
    final version = 'SD 2.x'.codeUnits;
    for (var i = 0; i < version.length; i++) {
      _state[_modelVersion + i] = version[i];
    }
    _port = RawReceivePort(_received, 'fake-stable-diffusion-calls');
  }

  /// Publishes a program whose compile probe returns [status].
  void enableIpAdapterProgram({int status = 0, int? plusStatus}) {
    _state[_ipProgram] = status + 1;
    _state[_ipPlusProgram] = plusStatus == null ? 0 : plusStatus + 1;
  }

  set ipAdapterWrongWidth(bool value) =>
      _state[_ipAdapterWrongWidth] = value ? 1 : 0;

  set ipAdapterWrongHeight(bool value) =>
      _state[_ipAdapterWrongHeight] = value ? 1 : 0;

  /// Publishes the optional preview exports.
  set previewEnabled(bool value) => _state[_previewEnabled] = value ? 1 : 0;

  /// Makes a poll report the latest sequence without copying a busy slot.
  set previewBusy(bool value) => _state[_previewBusy] = value ? 1 : 0;

  /// Refuses the loaded model in the native preview probe.
  set previewUnsupported(bool value) =>
      _state[_previewUnsupported] = value ? 1 : 0;

  /// Refuses a preview generation because all native slots are in use.
  set previewSlotsFull(bool value) => _state[_previewSlotsFull] = value ? 1 : 0;

  set loadStatusCode(int status) => _state[_loadStatus] = status;

  set requestStatusCode(int status) => _state[_requestStatus] = status;

  set deviceLost(bool value) => _state[_deviceLost] = value ? 1 : 0;

  set hideGpuDeviceLost(bool value) => _state[_hideDeviceLost] = value ? 1 : 0;

  set loseDeviceOnRequest(bool value) =>
      _state[_loseDeviceOnRequest] = value ? 1 : 0;

  /// Overrides the status returned by generation and upscaling.
  set requestStatus(sd.sd_status_t status) =>
      _state[_requestStatus] = status.value;

  /// Signals the native refusal status when a generation error is set.
  set generationUnsupported(bool value) =>
      _state[_generationUnsupported] = value ? 1 : 0;

  /// Makes the v2 string option setter refuse sampler and scheduler names.
  set rejectSamplingOption(bool value) =>
      _state[_rejectSamplingOption] = value ? 1 : 0;

  set rejectSigmasOption(sd.sd_status_t status) =>
      _state[_rejectSigmasOption] = status.value;

  /// Omits the float-array export, optionally only in the worker's lookup.
  void hideSigmaSetter({bool workerOnly = false}) =>
      _state[_missingSigmaSetter] = workerOnly ? 2 : 1;

  /// Makes ordinary native generation return BUSY.
  set ordinaryGenerationBusy(bool value) =>
      _state[_ordinaryGenerationBusy] = value ? 1 : 0;

  /// The latest lower sequence bound sent to the native preview read.
  int get previewAfter => (_state + _previewAfter).cast<Int32>().value;

  /// The interval read from the native preview generation options.
  int get previewInterval => (_state + _previewInterval).cast<Int32>().value;

  /// Number of preview polls, including polls that returned EMPTY.
  int get previewReads => (_state + _previewReadCount).cast<Int32>().value;

  /// Publishes synthetic frames for the current generation, retaining one.
  void publishPreviews(
    int count, {
    int samplePass = 1,
    int? step,
    int steps = 4,
    int width = 1,
    int height = 1,
    int channels = 3,
    int byteSize = 3,
  }) {
    final ints = _state.cast<Int32>();
    final sequence = ints[_previewSequence ~/ 4];
    ints[_previewDropped ~/ 4] += count - 1;
    if (sequence > ints[_previewWritten ~/ 4]) {
      ints[_previewDropped ~/ 4]++;
    }
    (_state + _previewFrame).cast<Int32>().asTypedList(7).setAll(0, [
      samplePass,
      step ?? previewInterval,
      steps,
      width,
      height,
      channels,
      byteSize,
    ]);
    ints[_previewSequence ~/ 4] += count;
  }

  /// Reports the runtime keeps.
  final int history;

  /// Last tiling tuple received by the guarded native generation call.
  (bool, int, int, double, double, double) get lastVaeTiling => (
    _state[_vaeTiling] != 0,
    _state.cast<Int32>()[(_vaeTiling + 4) ~/ 4],
    _state.cast<Int32>()[(_vaeTiling + 8) ~/ 4],
    (_state + _vaeTiling + 12).cast<Float>().value,
    (_state + _vaeTiling + 16).cast<Float>().value,
    (_state + _vaeTiling + 20).cast<Float>().value,
  );

  final Pointer<Uint8> _state;
  late final RawReceivePort _port;
  final List<(String, String)> _calls = [];

  /// Live caller-owned handles from `sd_tensor_create`.
  int get liveInputTensors => (_state + _liveInputTensors).cast<Int32>().value;

  /// Input dimensions and checksums at entry and after the held native start.
  /// Values are read in the worker from native pointers, not the Dart request.
  List<num> imageInputSnapshot({bool afterHold = false}) {
    final offset = _imageInput + (afterHold ? _imageInputBytes : 0);
    return [
      for (var i = 0; i < 10; i++)
        (_state + offset + i * 8).cast<Int64>().value,
      (_state + offset + 80).cast<Double>().value,
    ];
  }

  /// ControlNet image dimensions, checksums and strength at entry and after
  /// the held native start, read in the worker from the native struct.
  List<num> controlInputSnapshot({bool afterHold = false}) {
    final offset = _controlInput + (afterHold ? _controlInputBytes : 0);
    return [
      for (var i = 0; i < 5; i++) (_state + offset + i * 8).cast<Int64>().value,
      (_state + offset + 40).cast<Double>().value,
    ];
  }

  /// Selector received by native generation; null if the option was omitted.
  String? controlTypeSnapshot({bool afterHold = false}) {
    final offset = _controlInput + (afterHold ? _controlInputBytes : 0) + 48;
    return _state[offset] == 0
        ? null
        : (_state + offset).cast<Utf8>().toDartString();
  }

  /// Makes the control type setter reject the value.
  set rejectControlType(bool value) =>
      _state[_rejectControlType] = value ? 1 : 0;

  /// The reference count, then width, height, channels, checksum and
  /// position-weighted checksum of each of the first two references, at
  /// entry and after the held native start, read in the worker from the
  /// native array.
  List<int> referenceInputSnapshot({bool afterHold = false}) {
    final offset = _referenceInput + (afterHold ? _referenceInputBytes : 0);
    return [
      for (var i = 0; i < _referenceInputBytes ~/ 8; i++)
        (_state + offset + i * 8).cast<Int64>().value,
    ];
  }

  set badResultSize(bool value) => _state[_badResultSize] = value ? 1 : 0;

  /// Makes the prompt setter return invalid argument instead of unknown key.
  set rejectInvalidPromptOption(bool value) =>
      _state[_rejectPromptOption] = value ? 2 : 0;

  set rejectPromptOption(bool value) =>
      _state[_rejectPromptOption] = value ? 1 : 0;

  /// Makes `sd_dart_ctx_has_control_net_v2` answer false although the load named a
  /// ControlNet, as a runtime that skipped it would.
  set hideControlNet(bool value) => _state[_hideControlNet] = value ? 1 : 0;

  /// The hires-fix fields the guarded generation received last: enabled,
  /// upscaler, target width and height, steps, denoising strength, scale,
  /// custom sigma count and model path address.
  (bool, int, int, int, int, double, double, int, int) get lastHires => (
    _state[_hires] != 0,
    _state.cast<Int32>()[(_hires + 4) ~/ 4],
    _state.cast<Int32>()[(_hires + 8) ~/ 4],
    _state.cast<Int32>()[(_hires + 12) ~/ 4],
    _state.cast<Int32>()[(_hires + 16) ~/ 4],
    (_state + _hires + 20).cast<Float>().value,
    (_state + _hires + 24).cast<Float>().value,
    _state.cast<Int32>()[(_hires + 28) ~/ 4],
    (_state + _hires + 32).cast<Int64>().value,
  );

  /// Makes a generation skip an enabled hires pass and return first-pass
  /// images as success, as the runtime does after disabling a hires fix it
  /// cannot apply.
  set ignoreHires(bool value) => _state[_hires + 1] = value ? 1 : 0;

  /// What `sd_get_model_version_name` answers; `SD 2.x` at first.
  set modelVersion(String value) {
    final bytes = utf8.encode(value);
    (_state + _modelVersion).asTypedList(24)
      ..fillRange(0, 24, 0)
      ..setAll(0, bytes);
  }

  /// Completes when the native stand-in has copied its entry observation.
  Future<void> imageInputHeld() => _next('image-input-held');

  final List<(String, Completer<void>)> _waiting = [];
  final List<String> _arrived = [];
  int _flushes = 0;

  /// What a worker resolves its native calls with, in either isolate.
  StableDiffusionCalls? Function() get resolver => _FakeCalls(
    _state.address,
    _port.sendPort,
    history,
    loadDiagnostic,
  ).resolve;

  /// Error log returned by the next resolver when [rejectLoad] is enabled.
  String? loadDiagnostic;

  /// Makes [resolver] return `null` in the worker isolate only.
  set missingInWorker(bool value) => _state[_missingInWorker] = value ? 1 : 0;

  /// Makes [resolver] reject the ABI in the worker isolate only.
  set wrongAbiInWorker(bool value) => _state[_wrongAbiInWorker] = value ? 1 : 0;

  /// Makes the load fail.
  set rejectLoad(bool value) => _state[_rejectLoad] = value ? 1 : 0;

  /// Makes a failed load log no error.
  set quietReject(bool value) => _state[_quietReject] = value ? 1 : 0;

  /// Holds the next drain of the log in the worker isolate that reads it
  /// once it has read its messages, before it sends them, until
  /// [releaseLogDrain]. [logDrainHeld] completes when it is held.
  void holdNextLogDrain() => _state[_holdLogDrain] = 1;

  /// Completes when the drain [holdNextLogDrain] asked for is held.
  Future<void> logDrainHeld() => _next('log-drain-held');

  /// Lets the held drain send what it read.
  void releaseLogDrain() => _state[_holdLogDrain] = 0;

  /// Makes [resolver] return the calls of a runtime older than
  /// `StableDiffusionCalls.optionalNativeRelease`: no log and no device
  /// memory.
  set olderRelease(bool value) => _state[_olderRelease] = value ? 1 : 0;

  /// Makes [resolver] return the calls of a runtime older than
  /// `StableDiffusionCalls.requiredLorasNativeRelease`, which does not
  /// export the required-LoRA generation.
  set noRequiredLoras(bool value) => _state[_noRequiredLoras] = value ? 1 : 0;

  /// Makes [resolver] return the calls of a runtime that loads FP8 weights
  /// as F16 on Metal, as `StableDiffusionCalls.fp8MetalNativeRelease` does.
  set supportsIntrinsicTinyDecoderV1(bool value) =>
      _state[_intrinsicTinyPolicy] = value ? 1 : 0;
  set intrinsicTinyMissingInWorker(bool value) =>
      _state[_intrinsicTinyMissingWorker] = value ? 1 : 0;

  set loadsFp8AsF16OnMetal(bool value) =>
      _state[_loadsFp8AsF16OnMetal] = value ? 1 : 0;

  /// The GPUs the runtime lists: device `i` is `Vulkan<i>`, a `Fake GPU <i>`,
  /// with its total and free bytes, and `sd_dart_gpu_device_memory` answers
  /// its status when that is not 0. Past the last one it answers
  /// `SD_DART_GPU_NO_DEVICE`.
  set gpus(List<({int total, int free, bool integrated, int status})> devices) {
    _state.cast<Int32>()[_gpuCount ~/ 4] = devices.length;
    for (final (index, device) in devices.indexed) {
      final entry = _state + _gpus + index * _gpuBytes;
      entry.cast<Int32>()[0] = device.status;
      entry.cast<Int32>()[1] = device.integrated ? 2 : 1;
      entry.cast<Int64>()[1] = device.total;
      entry.cast<Int64>()[2] = device.free;
    }
  }

  /// What `sd_dart_gpu_device_count` answers instead of a count:
  /// `SD_DART_GPU_NO_BACKEND` at first.
  set gpuCountStatus(int status) =>
      _state.cast<Int32>()[_gpuCount ~/ 4] = status;

  /// One GPU, as [gpus].
  void setGpuMemory({
    int status = 0,
    int total = 0,
    int free = 0,
    bool integrated = false,
  }) => gpus = [
    (total: total, free: free, integrated: integrated, status: status),
  ];

  /// Adds [count] to the messages the runtime dropped without recording
  /// one, as a recorder that could not take its buffer in time does.
  void dropUnrecorded(int count) =>
      _state.cast<Int64>()[_logDropped ~/ 8] += count;

  /// The model path the last load read from its context parameters, or an
  /// empty string when they had none.
  String get loadedModelPath =>
      Pointer<Utf8>.fromAddress(_state.address + _modelPath).toDartString();

  /// Conditioning capacity read by the worker's native load.
  int get loadedConditioningCacheSize =>
      _state.cast<Int32>()[_conditioningCacheSize ~/ 4];

  /// Non-null file paths read from the last load's native parameters.
  Map<String, String> get loadedFiles => {
    for (final (index, role) in _fileRoles.indexed)
      if (Pointer<Utf8>.fromAddress(
            _state.address + _modelPath + index * _modelPathBytes,
          ).toDartString()
          case final path when path.isNotEmpty)
        role: path,
  };

  /// Records [bytes] as a log message at `sd_log_level_t` [level], as a
  /// thread of the runtime does.
  void log(int level, List<int> bytes) => _FakeCalls(
    _state.address,
    _port.sendPort,
    history,
  )._logMessage(level, bytes);

  /// Makes the loaded model one that cannot generate images.
  set videoOnly(bool value) => _state[_videoOnly] = value ? 1 : 0;

  /// Makes a generation throw a Dart error in the worker. The worker records
  /// `uncaught generation error`, with how it holds its context, when the
  /// error ends it.
  set throwInGenerate(bool value) => _state[_throwInGenerate] = value ? 1 : 0;

  /// Makes every generation fail after logging [errors] at `SD_LOG_ERROR`,
  /// which `sd_dart_last_error` then returns, as the runtime does for the
  /// errors of a call; `null` lets generations succeed again.
  set generationErrors(String? errors) {
    final bytes = utf8.encode(errors ?? '');
    _state.cast<Int32>()[_generationErrorLength ~/ 4] = errors == null
        ? -1
        : bytes.length;
    (_state + _generationError).asTypedList(bytes.length).setAll(0, bytes);
  }

  /// Returns an image even after recording [generationErrors], as an older
  /// native runtime can when upstream ignores a failed Metal command buffer.
  set returnImagesDespiteError(bool value) =>
      _state[_returnImagesDespiteError] = value ? 1 : 0;

  /// Keeps a generation from starting, so from clearing a pending cancel,
  /// while it is set.
  set holdStart(bool value) => _state[_holdStart] = value ? 1 : 0;

  /// Pauses a generation once it has reported this many times (0 pauses it
  /// right after it starts), until [resume]; `-1` never pauses.
  set pauseAfter(int reports) =>
      _state.cast<Int32>()[_pauseAfter ~/ 4] = reports;

  /// Reports a load records.
  set loadReports(int count) => _state.cast<Int32>()[_loadReports ~/ 4] = count;

  /// Tile reports the decode of a batch records.
  set decodeReports(int count) =>
      _state.cast<Int32>()[_decodeReports ~/ 4] = count;

  /// Reports recorded during each of the next 200 reads that ask for some,
  /// as a runtime that reports faster than its reader reads does.
  set reportsPerRead(int count) {
    _state.cast<Int32>()[_reportsPerRead ~/ 4] = count;
    _state.cast<Int32>()[_racingReads ~/ 4] = 200;
  }

  /// Whether a cancel is pending.
  bool get cancelPending => _state[_cancelled] != 0;

  /// Lets a paused generation continue.
  void resume() => _state[_resume] = 1;

  /// How long the worker's explicit context free takes.
  set freeDelay(Duration delay) =>
      _state.cast<Int32>()[_freeDelay ~/ 4] = delay.inMilliseconds;

  /// Sets the model metadata returned at load and after an upscale.
  void upscaleModel({required int scale, bool mosr = false}) {
    _state[_upscaleFamily] = mosr ? 1 : 0;
    _state[_upscaleScale] = scale;
  }

  /// Lets the native call return a result after a cancellation was requested.
  set upscaleIgnoresCancel(bool value) =>
      _state[_upscaleIgnoresCancel] = value ? 1 : 0;

  /// Reports the wrong size of one result axis without changing its buffer.
  set upscaleWrongResultAxis(int axis) =>
      _state[_upscaleWrongResultAxis] = axis + 1;

  /// Completes once the worker has started a cancellable upscale.
  Future<void> waitForUpscale() => _next('upscaling');

  /// Names of the calls [isolate] (`caller` or `worker`) made so far that
  /// have arrived here; await [flush] first.
  List<String> calls(String isolate) => [
    for (final (from, name) in _calls)
      if (from == isolate) name,
  ];

  /// Forgets the calls recorded so far.
  void clearCalls() => _calls.clear();

  /// Completes when the worker reports that [generation] is paused, and
  /// fails when it ends without pausing.
  Future<void> pausedIn(Future<Object?> generation) => Future.any([
    _next('paused'),
    generation.then(
      (_) => throw StateError('The generation ended without pausing.'),
    ),
  ]);

  /// Completes once every call made before this one has arrived.
  Future<void> flush() {
    final marker = 'flush-${_flushes++}';
    final arrived = _next(marker);
    _port.sendPort.send(('signal', marker));
    return arrived;
  }

  /// Frees the state. Call after the worker is disposed.
  void close() {
    _port.close();
    calloc.free(_state);
  }

  Future<void> _next(String name) {
    if (_arrived.remove(name)) {
      return Future.value();
    }
    final completer = Completer<void>();
    _waiting.add((name, completer));
    return completer.future.timeout(const Duration(seconds: 15));
  }

  void _received(Object? message) {
    final (isolate, name) = message! as (String, String);
    if (isolate != 'signal') {
      _calls.add((isolate, name));
      return;
    }
    final waiting = _waiting.indexWhere((entry) => entry.$1 == name);
    if (waiting >= 0) {
      _waiting.removeAt(waiting).$2.complete();
    } else {
      _arrived.add(name);
    }
  }
}

final class _FakeCalls {
  _FakeCalls(
    this._stateAddress,
    this._log,
    this._history, [
    this._loadDiagnostic,
  ]);

  final int _stateAddress;
  final SendPort _log;
  final int _history;
  final String? _loadDiagnostic;

  final _options = <int, Map<String, Object>>{};
  final _tensors = <int, _FakeTensor>{};
  final _results = <int, List<Pointer<sd.sd_tensor_t>>>{};

  Pointer<sd.sd_opt_t> _optionsCreate(String name) {
    _record('$name$_held');
    final pointer = malloc<Uint8>().cast<sd.sd_opt_t>();
    _options[pointer.address] = {};
    return pointer;
  }

  int _set(Pointer<sd.sd_opt_t> pointer, Pointer<Char> key, Object value) {
    final name = key.cast<Utf8>().toDartString();
    if (name == 'prompt') {
      if (_state[_rejectPromptOption] == 1) {
        return sd.sd_status_t.SD_STATUS_UNKNOWN_KEY.value;
      }
      if (_state[_rejectPromptOption] == 2) {
        return sd.sd_status_t.SD_STATUS_INVALID_ARGUMENT.value;
      }
    }
    if (_state[_rejectControlType] != 0 && name == 'control_type') {
      return sd.sd_status_t.SD_STATUS_INVALID_ARGUMENT.value;
    }
    if (_state[_rejectSamplingOption] != 0 &&
        (name == 'sample.method' || name == 'sample.scheduler')) {
      return sd.sd_status_t.SD_STATUS_INVALID_ARGUMENT.value;
    }
    _options[pointer.address]![name] = value;
    return 0;
  }

  Pointer<sd.sd_tensor_t> _tensor(List<int> shape, Uint8List pixels) {
    final pointer = malloc<Uint8>().cast<sd.sd_tensor_t>();
    final data = malloc<Uint8>(pixels.length);
    data.asTypedList(pixels.length).setAll(0, pixels);
    _tensors[pointer.address] = _FakeTensor(shape, data, pixels.length);
    return pointer;
  }

  void _tensorFree(Pointer<sd.sd_tensor_t> pointer) {
    final tensor = _tensors.remove(pointer.address)!;
    malloc.free(tensor.data);
    malloc.free(pointer);
  }

  _FakeImage _retainedImage(Pointer<sd.sd_tensor_t> pointer) {
    final tensor = _tensors[pointer.address]!;
    return _FakeImage(
      tensor.shape[1],
      tensor.shape[2],
      tensor.shape[0],
      Uint8List.fromList(tensor.data.asTypedList(tensor.size)),
    );
  }

  Pointer<Uint8> get _state => Pointer.fromAddress(_stateAddress);
  Pointer<Int32> get _ints => _state.cast();
  Pointer<Uint64> get _latestSequence =>
      Pointer.fromAddress(_stateAddress + _latest);

  bool get _inWorker => const {
    _workerIsolateName,
    'llamadart-image-upscaler',
  }.contains(Isolate.current.debugName);

  void _record(String name) =>
      _log.send((_inWorker ? 'worker' : 'caller', name));

  /// How the worker isolate holds its context for its own shutdown.
  String get _held {
    final held = IsolateShutdownReleases.current.debugHeldForTesting;
    if (held.isEmpty) {
      return '';
    }
    final expected =
        held.length == 1 &&
        held.single.free == malloc.nativeFree &&
        held.single.stage == ShutdownStage.model;
    return expected ? '+held' : '+held-wrong';
  }

  Pointer<Int64> get _longs => _state.cast();

  Pointer<Uint8> _logSlot(int sequence) =>
      _state + _logSlots + (sequence % _logSlotCount) * _logSlotBytes;

  /// Records a message when the recorder is enabled and [level] reaches the
  /// level set. The oldest message kept leaves when there are too many, and
  /// counts as dropped when no read had reached it.
  void _logMessage(int level, List<int> bytes) {
    if (_state[_logEnabled] == 0 || level < _ints[_logThreshold ~/ 4]) {
      return;
    }
    final sequence = ++_longs[_logLatest ~/ 8];
    final slot = _logSlot(sequence);
    slot.cast<Int32>()[0] = level;
    slot.cast<Int32>()[1] = bytes.length;
    (slot + 8).asTypedList(bytes.length).setAll(0, bytes);
    final gone = sequence - _ints[_logHistory ~/ 4];
    if (gone > _longs[_logReadTo ~/ 8]) {
      _longs[_logDropped ~/ 8]++;
    }
  }

  void _logText(int level, String text) =>
      _logMessage(level, utf8.encode(text));

  int _logRead(
    int after,
    Pointer<Char> text,
    int capacity,
    Pointer<Int32> level,
    Pointer<Size> length,
  ) {
    _record('sd_dart_log_read');
    final newest = _longs[_logLatest ~/ 8];
    final oldest = newest - _ints[_logHistory ~/ 4] + 1;
    final sequence = after + 1 > oldest ? after + 1 : oldest;
    if (sequence > newest) {
      return 0;
    }
    final slot = _logSlot(sequence);
    final size = slot.cast<Int32>()[1];
    final copied = size < capacity ? size : capacity - 1;
    text.cast<Uint8>().asTypedList(capacity)
      ..setRange(0, copied, (slot + 8).asTypedList(copied))
      ..[copied] = 0;
    level.value = slot.cast<Int32>()[0];
    if (length != nullptr) {
      length.value = size;
    }
    if (sequence > _longs[_logReadTo ~/ 8]) {
      _longs[_logReadTo ~/ 8] = sequence;
    }
    return sequence;
  }

  int _readLastError(Pointer<Char> text, int capacity) {
    _record('sd_dart_last_error');
    final size = _ints[_lastErrorLength ~/ 4];
    text.cast<Uint8>().asTypedList(capacity)
      ..setRange(0, size, (_state + _lastError).asTypedList(size))
      ..[size] = 0;
    return size;
  }

  int _gpuDeviceMemory(
    int deviceIndex,
    Pointer<sd.sd_dart_gpu_device_memory_t> out,
  ) {
    _record(
      _state[_logEnabled] != 0
          ? 'sd_dart_gpu_device_memory:$deviceIndex'
          : 'sd_dart_gpu_device_memory:$deviceIndex:before-log-enable',
    );
    if (deviceIndex < 0 || deviceIndex >= _ints[_gpuCount ~/ 4]) {
      return -3;
    }
    final entry = _state + _gpus + deviceIndex * _gpuBytes;
    final status = entry.cast<Int32>()[0];
    if (status != 0) {
      return status;
    }
    out.ref
      ..total_bytes = entry.cast<Int64>()[1]
      ..free_bytes = entry.cast<Int64>()[2]
      ..type = entry.cast<Int32>()[1];
    for (final (index, unit) in 'Vulkan$deviceIndex\x00'.codeUnits.indexed) {
      out.ref.name[index] = unit;
    }
    for (final (index, unit) in 'Fake GPU $deviceIndex\x00'.codeUnits.indexed) {
      out.ref.description[index] = unit;
    }
    return 0;
  }

  int _gpuDeviceCount() {
    _record(
      _state[_logEnabled] != 0
          ? 'sd_dart_gpu_device_count'
          : 'sd_dart_gpu_device_count:before-log-enable',
    );
    return _ints[_gpuCount ~/ 4];
  }

  int _newContext(
    Pointer<sd.sd_ctx_opt_t> options,
    Pointer<Pointer<sd.sd_ctx_t>> out,
  ) {
    _record(
      _state[_enabled] != 0
          ? 'sd_dart_ctx_create_v2'
          : 'sd_dart_ctx_create_v2:before-enable',
    );
    if (_state[_loadStatus] != 0) return _state[_loadStatus];
    final values = _options[options.address]!;
    if (values['prediction'] case final String prediction) {
      _record('context prediction $prediction');
    }
    _ints[_conditioningCacheSize ~/ 4] =
        values['conditioning_cache_size'] as int? ?? 4;
    final modelPath = values['model_path'] as String? ?? '';
    const pathKeys = [
      'model_path',
      'diffusion_model_path',
      'vae_path',
      'taesd_path',
      'clip_l_path',
      'clip_g_path',
      't5xxl_path',
      'llm_path',
      'control_net_path',
    ];
    _state[_controlNetLoaded] = values.containsKey('control_net_path') ? 1 : 0;
    for (final (index, key) in pathKeys.indexed) {
      (_state + _modelPath + index * _modelPathBytes).asTypedList(
          _modelPathBytes,
        )
        ..fillRange(0, _modelPathBytes, 0)
        ..setAll(0, utf8.encode(values[key] as String? ?? ''));
    }
    _ints[_lastErrorLength ~/ 4] = 0;
    _logText(
      _sdLogInfo,
      "stable-diffusion.cpp:262 - loading model from '$modelPath'",
    );
    if (_state[_rejectLoad] != 0) {
      if (_state[_quietReject] == 0 && _state[_logEnabled] != 0) {
        final error = utf8.encode(
          _loadDiagnostic ??
              "model_loader.cpp:1061 - cannot inspect model source '$modelPath': "
                  'No such file or directory',
        );
        _logMessage(_sdLogError, error);
        _ints[_lastErrorLength ~/ 4] = error.length;
        (_state + _lastError).asTypedList(error.length).setAll(0, error);
      }
      return 7;
    }
    final reports = _ints[_loadReports ~/ 4];
    for (var i = 1; i <= reports; i++) {
      _report(i, reports);
    }
    out.value = malloc<Uint8>(16).cast();
    return 0;
  }

  void _report(int step, int steps) {
    final sequence = _latestSequence.value + 1;
    final slot = Pointer<Int32>.fromAddress(
      _stateAddress + _ring + (sequence % _ringSlots) * 8,
    );
    slot[0] = step;
    slot[1] = steps;
    _latestSequence.value = sequence;
  }

  int _setFloats(
    Pointer<sd.sd_opt_t> options,
    Pointer<Char> key,
    Pointer<Float> values,
    int count,
  ) {
    final sigmas = values.asTypedList(count).toList();
    _record('sd_opt_set_floats:${key.cast<Utf8>().toDartString()}:$sigmas');
    final status = _state[_rejectSigmasOption];
    if (status != 0) return status;
    if (sigmas.isNotEmpty &&
        (sigmas.length < 2 ||
            sigmas.last != 0 ||
            sigmas.indexed.any(
              (entry) =>
                  !entry.$2.isFinite ||
                  entry.$2 < 0 ||
                  (entry.$1 > 0 && entry.$2 >= sigmas[entry.$1 - 1]),
            ))) {
      return sd.sd_status_t.SD_STATUS_INVALID_ARGUMENT.value;
    }
    return _set(options, key, sigmas);
  }

  StableDiffusionCalls? resolve() {
    if (_inWorker && _state[_wrongAbiInWorker] != 0) {
      throw stableDiffusionAbiUnsupported();
    }
    if (_inWorker && _state[_missingInWorker] != 0) {
      return null;
    }
    return StableDiffusionCalls(
      gpuDeviceLost: _state[_hideDeviceLost] != 0
          ? null
          : () => _state[_deviceLost] != 0,
      upscaler: StableDiffusionUpscalerCalls(
        create: (options, out) {
          _record('sd_dart_upscaler_create_v1');
          if (_state[_loadStatus] != 0) return _state[_loadStatus];
          final modelPath = _options[options.address]!['model_path']! as String;
          _logText(_sdLogInfo, "loading '$modelPath'");
          _logText(_sdLogInfo, 'MTL0: available weight/compute budget');
          if (_state[_rejectLoad] != 0) {
            final error =
                "cannot load '$modelPath': INT8 tensorwise/convrot is not supported";
            _logText(_sdLogError, error);
            final bytes = utf8.encode(error);
            _ints[_lastErrorLength ~/ 4] = bytes.length;
            (_state + _lastError).asTypedList(bytes.length).setAll(0, bytes);
            return sd.sd_status_t.SD_STATUS_LOAD_FAILED.value;
          }
          out.value = malloc<Uint8>().cast();
          return 0;
        },
        info: (handle, out) {
          final scale = _state[_upscaleScale];
          final family = _state[_upscaleFamily] != 0 ? 'mosr' : 'esrgan';
          out.ref
            ..id = 51
            ..scale = scale;
          for (final (index, code) in family.codeUnits.indexed) {
            out.ref.architecture[index] = code;
          }
          return true;
        },
        upscale: _upscale,
        cancel: (_) {
          _record('sd_dart_upscaler_cancel_v1');
          _state[_cancelled] = 1;
        },
        readProgress: (after, stats, capacity, latest) {
          latest.value = _latestSequence.value;
          if (capacity == 0 || after == latest.value) return 0;
          final count = latest.value - after;
          for (var i = 0; i < count; i++) {
            final sequence = after + i + 1;
            stats[i]
              ..sequence = sequence
              ..upscaler_id = sequence.isOdd ? 99 : 51
              ..completed = sequence.isOdd ? 400 : 0
              ..total = sequence.isOdd ? 400 : 6;
          }
          return count;
        },
        modelOptions: () => _optionsCreate('sd_upscaler_opt_create'),
        upscaleOptions: () => _optionsCreate('sd_upscale_opt_create'),
      ),
      progressEnable: () {
        _record('sd_dart_progress_enable');
        _state[_enabled] = 1;
      },
      progressRead: _progressRead,
      newContext: _newContext,
      newContextIntrinsicTinyV1:
          _state[_intrinsicTinyPolicy] != 0 &&
              !(_inWorker && _state[_intrinsicTinyMissingWorker] != 0)
          ? (options, out) {
              _record('sd_dart_ctx_create_intrinsic_tiny_v2');
              return _newContext(options, out);
            }
          : null,
      generateImage: (context, options, out) =>
          _state[_ordinaryGenerationBusy] != 0
          ? sd.sd_status_t.SD_STATUS_BUSY.value
          : _generateImage('sd_dart_generate_image_v2', options, out),
      generateImageRequiredLorasV1: _state[_noRequiredLoras] != 0
          ? null
          : (context, options, out) => _generateImage(
              'sd_dart_generate_image_required_loras_v2'
              ':${_options[options.address]!['loras']!}',
              options,
              out,
            ),
      imageProgram: _state[_ipProgram] == 0
          ? null
          : StableDiffusionImageProgramCalls(
              programStatus: (program) => switch (program) {
                1 => _state[_ipProgram] - 1,
                2 when _state[_ipPlusProgram] != 0 =>
                  _state[_ipPlusProgram] - 1,
                _ => 1,
              },
              runImageProgram: _runImageProgram,
            ),
      guardsAysModelFamily: _state[_previewEnabled] != 0,
      preview: _state[_previewEnabled] == 0
          ? null
          : StableDiffusionPreviewCalls(
              nextId: () => ++_ints[_previewRequest ~/ 4],
              supports: (context, mode) =>
                  mode == 1 && _state[_previewUnsupported] == 0,
              generate: (context, options, preview, out) {
                if (preview.ref.request_id != _ints[_previewRequest ~/ 4]) {
                  throw StateError(
                    'The request token did not reach the worker.',
                  );
                }
                if (_state[_previewSlotsFull] != 0) {
                  return sd.sd_status_t.SD_STATUS_BUSY.value;
                }
                _ints[_previewInterval ~/ 4] = preview.ref.interval;
                _ints[_previewSequence ~/ 4] = 0;
                _ints[_previewWritten ~/ 4] = 0;
                _ints[_previewDropped ~/ 4] = 0;
                return _generateImage(
                  'sd_dart_generate_image_preview_v1',
                  options,
                  out,
                );
              },
              read: (id, after, frame, pixels, capacity) {
                _ints[_previewReadCount ~/ 4]++;
                _ints[_previewAfter ~/ 4] = after;
                final sequence = _ints[_previewSequence ~/ 4];
                if (id != _ints[_previewRequest ~/ 4] || sequence <= after) {
                  return 0;
                }
                frame.ref
                  ..sequence = sequence
                  ..dropped = _ints[_previewDropped ~/ 4];
                if (_state[_previewBusy] != 0) return 0;
                final metadata = (_state + _previewFrame).cast<Int32>();
                frame.ref
                  ..sample_pass = metadata[0]
                  ..step = metadata[1]
                  ..steps = metadata[2]
                  ..width = metadata[3]
                  ..height = metadata[4]
                  ..channels = metadata[5]
                  ..byte_size = metadata[6];
                pixels.asTypedList(3).fillRange(0, 3, sequence);
                _ints[_previewWritten ~/ 4] = sequence;
                return 1;
              },
            ),
      cancelGeneration: (context) {
        _record('sd_dart_cancel_generation');
        _state[_cancelled] = 1;
      },
      exitFree: (context) {
        _record('sd_dart_exit_free$_held');
        sleep(Duration(milliseconds: _ints[_freeDelay ~/ 4]));
        malloc.free(context);
      },
      exitFreeAddress: malloc.nativeFree,
      supportsImageGeneration: (context) {
        _record('sd_ctx_supports_image_generation$_held');
        return _state[_videoOnly] == 0;
      },
      hasControlNet: (context) {
        _record('sd_dart_ctx_has_control_net_v2$_held');
        return _state[_controlNetLoaded] != 0 && _state[_hideControlNet] == 0;
      },
      modelVersionName: (context) {
        _record('sd_get_model_version_name$_held');
        return Pointer.fromAddress(_stateAddress + _modelVersion);
      },
      contextOptionsCreate: () => _optionsCreate('sd_ctx_opt_create'),
      imageOptionsCreate: () => _optionsCreate('sd_img_gen_opt_create'),
      optionsFree: (options) {
        _record('sd_opt_free$_held');
        if (_options.remove(options.address) == null) {
          throw StateError('Option handle was freed twice.');
        }
        malloc.free(options);
      },
      setBool: _set,
      setInt: _set,
      setFloat: _set,
      setFloats:
          _state[_missingSigmaSetter] == 1 ||
              (_inWorker && _state[_missingSigmaSetter] == 2)
          ? null
          : _setFloats,
      setString: (options, key, value) {
        final name = key.cast<Utf8>().toDartString();
        if (name == 'ip_adapter_path' ||
            name == 'clip_vision_path' ||
            name == 'ip_vision_path') {
          throw StateError(
            'A program file path reached a native option setter.',
          );
        }
        return _set(options, key, value.cast<Utf8>().toDartString());
      },
      setTensor: (options, key, value) =>
          _set(options, key, _retainedImage(value)),
      setTensors: (options, key, values, count) => _set(options, key, [
        for (var i = 0; i < count; i++) _retainedImage(values[i]),
      ]),
      setLoras: (options, key, values, count) => _set(options, key, count),
      tensorCreate: (type, rank, shape, data, size) {
        if (_state[_ipProgram] != 0) _record('sd_tensor_create');
        if (type != sd.SD_TENSOR_U8 || rank != 3) {
          throw StateError('Expected a rank-three byte tensor.');
        }
        final tensor = _tensor(
          shape.asTypedList(rank),
          data.cast<Uint8>().asTypedList(size),
        );
        _ints[_liveInputTensors ~/ 4]++;
        return tensor;
      },
      tensorFree: (tensor) {
        if (_state[_ipProgram] != 0) _record('sd_tensor_free');
        _tensorFree(tensor);
        _ints[_liveInputTensors ~/ 4]--;
      },
      tensorDim: (tensor, axis) =>
          _tensors[tensor.address]!.shape[axis] +
          (_state[_upscaleWrongResultAxis] == axis + 1 ? 1 : 0),
      tensorData: (tensor) => _tensors[tensor.address]!.data.cast(),
      tensorByteSize: (tensor) =>
          _tensors[tensor.address]!.size - _state[_badResultSize],
      resultImageCount: (result) => _results[result.address]!.length,
      resultImage: (result, index) => _results[result.address]![index],
      resultFree: (result) {
        _record('sd_result_free$_held');
        for (final image in _results.remove(result.address)!) {
          _tensorFree(image);
        }
        malloc.free(result);
      },
      loadsFp8AsF16OnMetal: _state[_loadsFp8AsF16OnMetal] != 0,
      log: _state[_olderRelease] != 0
          ? null
          : StableDiffusionLogCalls(
              enable: () {
                _record('sd_dart_log_enable');
                _state[_logEnabled] = 1;
              },
              setLevel: (level) {
                _record('sd_dart_log_set_level:$level');
                _ints[_logThreshold ~/ 4] = level;
              },
              read: _logRead,
              dropped: () {
                _record('sd_dart_log_dropped');
                final dropped = _longs[_logDropped ~/ 8];
                // The last call of a drain, so what it read is settled.
                if (_inWorker && _state[_holdLogDrain] == 1) {
                  _state[_holdLogDrain] = 2;
                  _log.send(('signal', 'log-drain-held'));
                  _waitWhile(() => _state[_holdLogDrain] == 2);
                }
                return dropped;
              },
              lastError: _readLastError,
            ),
      gpu: _state[_olderRelease] != 0
          ? null
          : StableDiffusionGpuCalls(
              deviceCount: _gpuDeviceCount,
              deviceMemory: _gpuDeviceMemory,
            ),
    );
  }

  int _upscale(
    Pointer<sd.sd_upscaler_t> handle,
    Pointer<sd.sd_upscale_opt_t> options,
    Pointer<Pointer<sd.sd_result_t>> out,
  ) {
    _record('sd_dart_upscale_v1$_held');
    _state[_cancelled] = 0;
    _log.send(('signal', 'upscaling'));
    _waitWhile(() => _state[_holdStart] != 0);
    // Native clears a cancellation sent before the call begins.
    _state[_cancelled] = 0;
    _latestSequence.value += 2;
    _waitWhile(
      () =>
          _ints[_pauseAfter ~/ 4] == 0 &&
          _state[_resume] == 0 &&
          _state[_cancelled] == 0,
    );
    if (_state[_cancelled] != 0 && _state[_upscaleIgnoresCancel] == 0) {
      return 10;
    }
    if (_state[_loseDeviceOnRequest] != 0) _state[_deviceLost] = 1;
    final status = _state[_requestStatus];
    final errorLength = _ints[_generationErrorLength ~/ 4];
    if (errorLength >= 0) {
      _ints[_lastErrorLength ~/ 4] = errorLength;
      (_state + _lastError)
          .asTypedList(errorLength)
          .setAll(0, (_state + _generationError).asTypedList(errorLength));
      return status == 0 ? 8 : status;
    }
    if (status != 0) return status;
    final values = _options[options.address]!;
    final image = values['image']! as _FakeImage;
    var factor = 1;
    for (var i = 0; i < (values['repeats']! as int); i++) {
      factor *= _state[_upscaleScale];
    }
    final width = image.width * factor;
    final height = image.height * factor;
    final result = malloc<Uint8>().cast<sd.sd_result_t>();
    _results[result.address] = [
      _tensor([3, width, height], Uint8List(width * height * 3)),
    ];
    out.value = result;
    return 0;
  }

  int _progressRead(
    int after,
    Pointer<sd.sd_dart_progress_t> reports,
    int capacity,
    Pointer<Uint64> latest,
  ) {
    if (capacity == 0) {
      _record('sd_dart_progress_read:mark');
    } else {
      _record('sd_dart_progress_read');
      final racing = _ints[_reportsPerRead ~/ 4];
      if (racing > 0 && _ints[_racingReads ~/ 4]-- > 0) {
        for (var i = 1; i <= racing; i++) {
          _report(i, racing);
        }
      }
    }
    final newest = _latestSequence.value;
    if (latest != nullptr) {
      latest.value = newest;
    }
    final oldest = newest - _history + 1;
    var sequence = after + 1 > oldest ? after + 1 : oldest;
    var count = 0;
    while (count < capacity && sequence <= newest) {
      final slot = Pointer<Int32>.fromAddress(
        _stateAddress + _ring + (sequence % _ringSlots) * 8,
      );
      reports[count]
        ..sequence = sequence
        ..step = slot[0]
        ..steps = slot[1]
        ..time = 0;
      count++;
      sequence++;
    }
    return count;
  }

  void _waitWhile(bool Function() blocked) {
    final waited = Stopwatch()..start();
    while (blocked()) {
      if (waited.elapsed > const Duration(seconds: 10)) {
        throw StateError('The fake generation was never released.');
      }
      sleep(const Duration(milliseconds: 1));
    }
  }

  int _runImageProgram(
    Pointer<sd.sd_ctx_t> context,
    int program,
    Pointer<sd.sd_dart_program_input_t> inputs,
    int count,
    Pointer<Pointer<sd.sd_result_t>> out,
  ) {
    final values = <String, Object>{};
    for (var index = 0; index < count; index++) {
      final input = inputs[index];
      final name = input.name.cast<Utf8>().toDartString();
      final Object value = switch (input.kind) {
        0 => input.string.cast<Utf8>().toDartString(),
        1 => input.integer,
        2 => input.number,
        3 when input.tensor_count == 1 => _programTensor(input.tensors.value),
        _ => throw StateError('Unexpected program input kind or tensor count.'),
      };
      values[name] = [input.kind, value];
    }
    _record('IP-Adapter program:${jsonEncode([program, values])}');
    return _generateWithValues('sd_dart_run_image_program_v1', {
      'width':
          ((values['width']! as List)[1] as int) + _state[_ipAdapterWrongWidth],
      'height':
          ((values['height']! as List)[1] as int) +
          _state[_ipAdapterWrongHeight],
      'sample.steps': (values['steps']! as List)[1],
      'batch_count': 1,
    }, out);
  }

  List<Object> _programTensor(Pointer<sd.sd_tensor_t> handle) {
    final tensor = _tensors[handle.address]!;
    return [tensor.shape, tensor.data.asTypedList(tensor.size)];
  }

  int _generateImage(
    String call,
    Pointer<sd.sd_img_gen_opt_t> options,
    Pointer<Pointer<sd.sd_result_t>> out,
  ) => _generateWithValues(call, _options[options.address]!, out);

  int _generateWithValues(
    String call,
    Map<String, Object> values,
    Pointer<Pointer<sd.sd_result_t>> out,
  ) {
    _record('$call$_held');
    int integer(String key) => values[key] as int? ?? 0;
    double number(String key) => values[key] as double? ?? 0;
    final tiling = values['vae_tiling.enabled'] == true;
    _state[_vaeTiling] = tiling ? 1 : 0;
    _ints[(_vaeTiling + 4) ~/ 4] = integer('vae_tiling.tile_size_w');
    _ints[(_vaeTiling + 8) ~/ 4] = integer('vae_tiling.tile_size_h');
    (_state + _vaeTiling + 12).cast<Float>().value = number(
      'vae_tiling.target_overlap',
    );
    (_state + _vaeTiling + 16).cast<Float>().value = number(
      'vae_tiling.rel_size_w',
    );
    (_state + _vaeTiling + 20).cast<Float>().value = number(
      'vae_tiling.rel_size_h',
    );
    final hires = values['hires.enabled'] == true;
    final hiresWidth = integer('hires.target_width');
    final hiresHeight = integer('hires.target_height');
    final hiresSteps = integer('hires.steps');
    _state[_hires] = hires ? 1 : 0;
    _ints[(_hires + 4) ~/ 4] = values['hires.upscaler'] == 'latent' ? 1 : 0;
    _ints[(_hires + 8) ~/ 4] = hiresWidth;
    _ints[(_hires + 12) ~/ 4] = hiresHeight;
    _ints[(_hires + 16) ~/ 4] = hiresSteps;
    (_state + _hires + 20).cast<Float>().value = number(
      'hires.denoising_strength',
    );
    (_state + _hires + 24).cast<Float>().value = number('hires.scale');
    _logText(_sdLogDebug, 'stable-diffusion.cpp:3120 - sampling');
    _logText(_sdLogInfo, 'stable-diffusion.cpp:3391 - generating');
    _ints[_lastErrorLength ~/ 4] = 0;
    void recordImageInput(bool afterHold) {
      final offset = _imageInput + (afterHold ? _imageInputBytes : 0);
      var field = 0;
      for (final key in ['init_image', 'mask_image']) {
        for (final value in _imageSnapshot(values[key] as _FakeImage?)) {
          (_state + offset + field++ * 8).cast<Int64>().value = value;
        }
      }
      (_state + offset + 80).cast<Double>().value = number('strength');
      final controlOffset =
          _controlInput + (afterHold ? _controlInputBytes : 0);
      for (final (index, value) in _imageSnapshot(
        values['control_image'] as _FakeImage?,
      ).indexed) {
        (_state + controlOffset + index * 8).cast<Int64>().value = value;
      }
      (_state + controlOffset + 40).cast<Double>().value = number(
        'control_strength',
      );
      if (values['control_type'] case final String type) {
        final bytes = utf8.encode(type);
        (_state + controlOffset + 48)
            .asTypedList(16)
            .setRange(0, bytes.length, bytes);
        _state[controlOffset + 48 + bytes.length] = 0;
      } else {
        _state[controlOffset + 48] = 0;
      }
      final referenceOffset =
          _referenceInput + (afterHold ? _referenceInputBytes : 0);
      final references = values['ref_images'] as List<_FakeImage>? ?? const [];
      (_state + referenceOffset).cast<Int64>().value = references.length;
      for (var index = 0; index < _recordedReferences; index++) {
        final image = index < references.length ? references[index] : null;
        for (final (field, value) in _imageSnapshot(image).indexed) {
          (_state + referenceOffset + 8 + (index * 5 + field) * 8)
                  .cast<Int64>()
                  .value =
              value;
        }
      }
    }

    recordImageInput(false);
    if (_state[_holdStart] != 0) _log.send(('signal', 'image-input-held'));
    _waitWhile(() => _state[_holdStart] != 0);
    recordImageInput(true);
    _state[_cancelled] = 0;
    if (_state[_throwInGenerate] != 0) {
      throw _GenerationFailure(this);
    }
    if (_state[_loseDeviceOnRequest] != 0) _state[_deviceLost] = 1;
    final status = _state[_requestStatus];
    final errorLength = _ints[_generationErrorLength ~/ 4];
    if (errorLength >= 0) {
      final errors = (_state + _generationError).asTypedList(errorLength);
      for (final line in utf8.decode(errors).split('\n')) {
        _logText(_sdLogError, line);
      }
      if (_state[_logEnabled] != 0) {
        _ints[_lastErrorLength ~/ 4] = errorLength;
        (_state + _lastError).asTypedList(errorLength).setAll(0, errors);
      }
      if (status != 0) return status;
      if (_state[_generationUnsupported] != 0) {
        return sd.sd_status_t.SD_STATUS_UNSUPPORTED.value;
      }
      if (_state[_returnImagesDespiteError] == 0) return 8;
    }
    if (status != 0) return status;
    final sigmas = values['sample.sigmas'] as List<double>?;
    final steps = sigmas == null ? integer('sample.steps') : sigmas.length - 1;
    final images = integer('batch_count');
    final pauseAfter = _ints[_pauseAfter ~/ 4];
    var reported = 0;
    void pauseAt(int count) {
      if (count != pauseAfter) {
        return;
      }
      _log.send(('signal', 'paused'));
      _waitWhile(() => _state[_resume] == 0);
      _state[_resume] = 0;
    }

    void report(int step, int total) {
      _report(step, total);
      pauseAt(++reported);
    }

    pauseAt(0);
    for (var image = 0; image < images; image++) {
      report(0, steps);
      for (var step = 1; step <= steps; step++) {
        if (_state[_cancelled] != 0) {
          return 10;
        }
        report(step, steps);
      }
    }
    final refines = hires && _state[_hires + 1] == 0;
    if (refines) {
      for (var image = 0; image < images; image++) {
        if (_state[_cancelled] != 0) {
          return 10;
        }
        report(0, hiresSteps);
        for (var step = 1; step <= hiresSteps; step++) {
          if (_state[_cancelled] != 0) {
            return 10;
          }
          report(step, hiresSteps);
        }
      }
    }
    if (_state[_cancelled] != 0) {
      return 10;
    }
    final tiles = _ints[_decodeReports ~/ 4];
    for (var tile = 1; tile <= tiles; tile++) {
      report(tile, tiles);
    }

    final width = refines ? hiresWidth : integer('width');
    final height = refines ? hiresHeight : integer('height');
    final result = malloc<Uint8>().cast<sd.sd_result_t>();
    final length = width * height * 3;
    _results[result.address] = [
      for (var i = 0; i < images; i++)
        _tensor([
          3,
          width,
          height,
        ], Uint8List(length)..fillRange(0, length, i + 1)),
    ];
    out.value = result;
    return 0;
  }

  List<int> _imageSnapshot(_FakeImage? image) {
    if (image == null) return const [0, 0, 0, 0, 0];
    var sum = 0;
    var weighted = 0;
    for (final (i, byte) in image.pixels.indexed) {
      sum += byte;
      weighted += byte * (i + 1);
    }
    return [image.width, image.height, image.channels, sum, weighted];
  }
}

final class _FakeTensor {
  const _FakeTensor(this.shape, this.data, this.size);
  final List<int> shape;
  final Pointer<Uint8> data;
  final int size;
}

final class _FakeImage {
  const _FakeImage(this.width, this.height, this.channels, this.pixels);
  final int width;
  final int height;
  final int channels;
  final Uint8List pixels;
}

/// Records how the worker holds its context when the VM reports this error
/// as uncaught, which is after any handler of the worker ran.
final class _GenerationFailure extends Error {
  _GenerationFailure(this._calls);

  final _FakeCalls _calls;

  @override
  String toString() {
    _calls._record('uncaught generation error${_calls._held}');
    return 'The fake generation failed.';
  }
}

/// The progress timers a worker started, which a test fires by hand.
final class ManualProgressTimers {
  /// Intervals of the timers started so far.
  final List<Duration> intervals = [];

  final List<_ManualTimer> _timers = [];

  /// Timers started and not cancelled.
  int get active => _timers.where((timer) => timer.isActive).length;

  /// Starts a timer that fires only on [poll].
  Timer start(Duration interval, void Function(Timer timer) poll) {
    intervals.add(interval);
    final timer = _ManualTimer(poll);
    _timers.add(timer);
    return timer;
  }

  /// Fires the one active timer once.
  void poll() {
    final timer = _timers.singleWhere((timer) => timer.isActive);
    timer._poll(timer);
  }
}

final class _ManualTimer implements Timer {
  _ManualTimer(this._poll);

  final void Function(Timer timer) _poll;

  @override
  bool isActive = true;

  @override
  int get tick => 0;

  @override
  void cancel() => isActive = false;
}
