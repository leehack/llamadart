import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../../core/exceptions.dart';
import '../../core/image/image_preview_request.dart';
import '../../core/image/image_generation_request.dart';
import '../../hook/native_release_pins.dart';
import 'stable_diffusion_bindings.dart' as sd;
import 'stable_diffusion_runtime_status.dart';

const _stableDiffusionAsset = 'package:llamadart/stable_diffusion';

typedef _CommitNative = Pointer<Char> Function();
typedef _ProgressEnableNative = Void Function();
typedef _ProgressReadNative =
    Size Function(
      Uint64,
      Pointer<sd.sd_dart_progress_t>,
      Size,
      Pointer<Uint64>,
    );
typedef _NewContextNative =
    UnsignedInt Function(
      Pointer<sd.sd_ctx_opt_t>,
      Pointer<Pointer<sd.sd_ctx_t>>,
    );
typedef _GenerateImageNative =
    UnsignedInt Function(
      Pointer<sd.sd_ctx_t>,
      Pointer<sd.sd_img_gen_opt_t>,
      Pointer<Pointer<sd.sd_result_t>>,
    );

/// The status and output-parameter contract for a guarded context load.
typedef StableDiffusionContextCall =
    int Function(Pointer<sd.sd_ctx_opt_t>, Pointer<Pointer<sd.sd_ctx_t>>);

/// The status and output-parameter contract for guarded generation.
typedef StableDiffusionGenerateCall =
    int Function(
      Pointer<sd.sd_ctx_t>,
      Pointer<sd.sd_img_gen_opt_t>,
      Pointer<Pointer<sd.sd_result_t>>,
    );
typedef _PreviewIdNative = Uint64 Function();
typedef _SupportsPreviewNative = Bool Function(Pointer<sd.sd_ctx_t>, Int32);
typedef _GeneratePreviewNative =
    UnsignedInt Function(
      Pointer<sd.sd_ctx_t>,
      Pointer<sd.sd_img_gen_opt_t>,
      Pointer<sd.sd_dart_preview_opt_t>,
      Pointer<Pointer<sd.sd_result_t>>,
    );
typedef _ReadPreviewNative =
    Int32 Function(
      Uint64,
      Uint64,
      Pointer<sd.sd_dart_preview_t>,
      Pointer<Uint8>,
      Size,
    );
typedef _CancelGenerationNative =
    Void Function(Pointer<sd.sd_ctx_t>, UnsignedInt);
typedef _CreateUpscalerNative =
    UnsignedInt Function(
      Pointer<sd.sd_upscaler_opt_t>,
      Pointer<Pointer<sd.sd_upscaler_t>>,
    );
typedef _UpscaleNative =
    UnsignedInt Function(
      Pointer<sd.sd_upscaler_t>,
      Pointer<sd.sd_upscale_opt_t>,
      Pointer<Pointer<sd.sd_result_t>>,
    );
typedef _UpscalerCancelNative = Void Function(Pointer<sd.sd_upscaler_t>);
typedef _UpscalerInfoNative =
    Bool Function(
      Pointer<sd.sd_upscaler_t>,
      Pointer<sd.sd_dart_upscaler_info_t>,
    );
typedef _UpscalerProgressNative =
    Size Function(
      Uint64,
      Pointer<sd.sd_dart_upscaler_progress_t>,
      Size,
      Pointer<Uint64>,
    );
typedef _CreateOptionNative = Pointer<sd.sd_opt_t> Function();

@Native<_CreateUpscalerNative>(
  symbol: 'sd_dart_upscaler_create_v1',
  assetId: _stableDiffusionAsset,
)
external int _createUpscaler(
  Pointer<sd.sd_upscaler_opt_t> options,
  Pointer<Pointer<sd.sd_upscaler_t>> out,
);

@Native<_UpscaleNative>(
  symbol: 'sd_dart_upscale_v1',
  assetId: _stableDiffusionAsset,
)
external int _upscale(
  Pointer<sd.sd_upscaler_t> handle,
  Pointer<sd.sd_upscale_opt_t> options,
  Pointer<Pointer<sd.sd_result_t>> out,
);

typedef _ProgramStatusNative = UnsignedInt Function(Int32);
typedef _RunImageProgramNative =
    UnsignedInt Function(
      Pointer<sd.sd_ctx_t>,
      Int32,
      Pointer<sd.sd_dart_program_input_t>,
      Size,
      Pointer<Pointer<sd.sd_result_t>>,
    );

@Native<_ProgramStatusNative>(
  symbol: 'sd_dart_program_status_v1',
  assetId: _stableDiffusionAsset,
)
external int _programStatus(int program);

@Native<_RunImageProgramNative>(
  symbol: 'sd_dart_run_image_program_v1',
  assetId: _stableDiffusionAsset,
)
external int _runImageProgram(
  Pointer<sd.sd_ctx_t> context,
  int program,
  Pointer<sd.sd_dart_program_input_t> inputs,
  int inputCount,
  Pointer<Pointer<sd.sd_result_t>> out,
);

typedef _ExitFreeNative = Void Function(Pointer<Void>);
typedef _GpuDeviceCountNative = Int32 Function();
typedef _GpuDeviceLostNative = Bool Function();
typedef _GraphSplitThresholdNative = Uint64 Function();
typedef _GpuDeviceMemoryNative =
    Int32 Function(Int32, Pointer<sd.sd_dart_gpu_device_memory_t>);
typedef _LogEnableNative = Void Function();
typedef _LogSetLevelNative = Void Function(Int32);
typedef _LogReadNative =
    Uint64 Function(Uint64, Pointer<Char>, Size, Pointer<Int32>, Pointer<Size>);
typedef _LogDroppedNative = Uint64 Function();
typedef _LastErrorNative = Size Function(Pointer<Char>, Size);

/// Every native call an image worker makes.
///
/// The `sd_dart_` members are stable-diffusion-native's wrapper functions
/// (`src/sd_dart_wrapper.h` there):
///
/// - The library records progress reports itself and [progressRead] copies
///   them out, so Dart gives stable-diffusion.cpp no callback. A callback
///   into the VM from the generating thread aborts the process when the VM
///   is already shutting down.
/// - [newContext] tracks the context in a registry inside the creating call,
///   [generateImage] and [imageProgram] run under the exit teardown guard.
///   On Apple platforms the library frees what is still tracked during C
///   `exit`, before ggml-metal's static destructor, which aborts while a
///   Metal buffer is allocated. See `doc/llama_cpp_exit_teardown.md` for the
///   guarded calls and wait bounds.
///
/// [tryResolve] checks the runtime's source identity before binding the
/// v2 wrapper functions from the same lookup.
///
/// [log] and [gpu] are the functions [optionalNativeRelease]
/// added. Each group is bound only when the runtime exports all of it, and is
/// `null` otherwise, disabling that optional feature. [graphSplit] is the same for
/// [graphSplitNativeRelease]'s Metal graph splitting.
///
/// `sd_dart_exit_teardown`, `sd_dart_exit_call_begin`,
/// `sd_dart_exit_call_end`, `sd_dart_exit_track` and `sd_dart_exit_untrack`
/// are left unbound: an isolate killed after a native call never reaches the
/// call that would follow it, and a Dart program that returns from `main`
/// after teardown waits forever for its blocked isolates.
///
/// The remaining members are upstream functions that return at once. A new
/// call on a context that can run for longer than the registry's 250 ms
/// settle time needs an `sd_dart_` wrapper in stable-diffusion-native first.
final class StableDiffusionCalls {
  /// Creates the calls from functions.
  const StableDiffusionCalls({
    required this.progressEnable,
    required this.progressRead,
    required this.newContext,
    required this.generateImage,
    required this.cancelGeneration,
    required this.exitFree,
    required this.exitFreeAddress,
    required this.supportsImageGeneration,
    required this.hasControlNet,
    required this.modelVersionName,
    required this.contextOptionsCreate,
    required this.imageOptionsCreate,
    required this.optionsFree,
    required this.setBool,
    required this.setInt,
    required this.setFloat,
    this.setFloats,
    required this.setString,
    required this.setTensor,
    required this.setTensors,
    required this.setLoras,
    required this.tensorCreate,
    required this.tensorFree,
    required this.tensorDim,
    required this.tensorData,
    required this.tensorByteSize,
    required this.resultImageCount,
    required this.resultImage,
    required this.resultFree,
    this.log,
    this.gpu,
    this.graphSplit,
    this.gpuDeviceLost,
    this.preview,
    this.upscaler,
    this.supportsSdxlDiffusersV1 = false,
    this.supportsDiffusersFp16V1 = false,
    this.supportsVulkanAttentionSplitV1 = false,
    this.loadsFp8AsF16OnMetal = false,
    this.guardsAysModelFamily = false,
    this.newContextIntrinsicTinyV1,
    this.generateImageRequiredLorasV1,
    this.imageProgram,
  });

  /// The owner release that introduced the opaque v2 image API.
  static const String runtimeAbiRelease = 'v0.5.0';

  /// The `sd_dart_` functions [tryResolve] needs the runtime to export.
  static const List<String> wrapperSymbols = [
    'sd_dart_progress_enable',
    'sd_dart_progress_read',
    'sd_dart_ctx_create_v2',
    'sd_dart_generate_image_v2',
    'sd_dart_cancel_generation',
    'sd_dart_exit_free',
  ];

  /// The `stable-diffusion-native` release that added [logSymbols] and
  /// [deviceMemorySymbols].
  static const String optionalNativeRelease = 'v0.2.0-2';

  /// The `sd_dart_` functions of [log].
  static const List<String> logSymbols = [
    'sd_dart_log_enable',
    'sd_dart_log_set_level',
    'sd_dart_log_read',
    'sd_dart_log_dropped',
    'sd_dart_last_error',
  ];

  /// The `sd_dart_` functions of [gpu].
  static const List<String> deviceMemorySymbols = [
    'sd_dart_gpu_device_count',
    'sd_dart_gpu_device_memory',
  ];

  /// The `stable-diffusion-native` release that added [graphSplitSymbols].
  static const String graphSplitNativeRelease = 'v0.3.0-4';

  /// The `sd_dart_` functions of [graphSplit] that [tryResolve] binds. The
  /// release also exports `sd_dart_graph_split_set_threshold` and
  /// `sd_dart_graph_split_cuts`, which Dart does not call.
  static const List<String> graphSplitSymbols = [
    'sd_dart_graph_split_threshold',
  ];

  /// The first `stable-diffusion-native` release that exports
  /// `sd_dart_generate_image_required_loras_v2`
  /// ([generateImageRequiredLorasV1]).
  static const String requiredLorasNativeRelease = runtimeAbiRelease;

  /// The owner release that introduced the sampling preview API.
  static const String previewNativeRelease = imagePreviewNativeRelease;

  /// First owner release with a native AYS model-family guard.
  static const String aysGuardNativeRelease = imageAysGuardRelease;

  /// The optional sampling preview functions, bound as a group.
  static const List<String> previewSymbols = [
    'sd_dart_preview_next_id',
    'sd_dart_ctx_supports_preview_v1',
    'sd_dart_generate_image_preview_v1',
    'sd_dart_preview_read',
  ];

  /// The admitted release carries the FP8-to-F16 Metal patch.
  static const String fp8MetalNativeRelease = runtimeAbiRelease;

  /// Identifies the wrapper ABI shipped with that carried patch.
  static const List<String> fp8MetalSymbols = ['sd_dart_ctx_create_v2'];

  /// Resolves the calls from the bundled runtime, or returns `null` if the
  /// library or required wrapper functions could not be resolved. Throws
  /// [LlamaUnsupportedException] if the loaded source or its ABI exports do
  /// not match [runtimeAbiRelease]. [log], [gpu] and
  /// [graphSplit] are `null` when it does not export theirs
  /// ([logSymbols], [deviceMemorySymbols], [graphSplitSymbols]).
  ///
  /// [symbol] replaces the lookup: it returns the address of the function
  /// exported under a name, and throws [ArgumentError] when there is none.
  /// [releaseTag] replaces the hook-pinned [stableDiffusionReleaseTag], the
  /// release whose checksum-verified archive or matching Apple companion the
  /// build hook links.
  static StableDiffusionCalls? tryResolve({
    Pointer<NativeType> Function(String name)? symbol,
    String releaseTag = stableDiffusionReleaseTag,
  }) {
    try {
      final lookup = symbol ?? symbolAddress;
      final readCommit = lookup(
        'sd_commit',
      ).cast<NativeFunction<_CommitNative>>().asFunction<_CommitNative>();
      final commitPointer = readCommit();
      final commit = commitPointer == nullptr
          ? ''
          : commitPointer.cast<Utf8>().toDartString();
      if (commit.length < 7 ||
          !stableDiffusionRuntimeCommit.startsWith(commit)) {
        throw stableDiffusionAbiUnsupported();
      }
      return StableDiffusionCalls._fromSymbols(lookup, releaseTag);
    } on ArgumentError {
      return null;
    }
  }

  /// The address of the function the bundled runtime exports as [name].
  /// Throws [ArgumentError] when the symbol cannot be resolved.
  static Pointer<NativeType> symbolAddress(String name) => switch (name) {
    'sd_commit' => Native.addressOf<NativeFunction<_CommitNative>>(
      sd.sd_commit,
    ),
    'sd_dart_progress_enable' =>
      Native.addressOf<NativeFunction<_ProgressEnableNative>>(
        sd.sd_dart_progress_enable,
      ),
    'sd_dart_progress_read' =>
      Native.addressOf<NativeFunction<_ProgressReadNative>>(
        sd.sd_dart_progress_read,
      ),
    'sd_dart_ctx_create_v2' =>
      Native.addressOf<NativeFunction<_NewContextNative>>(_newContext),
    'sd_dart_ctx_create_intrinsic_tiny_v2' =>
      Native.addressOf<NativeFunction<_NewContextNative>>(
        _newContextIntrinsicTinyV1,
      ),
    'sd_dart_generate_image_v2' =>
      Native.addressOf<NativeFunction<_GenerateImageNative>>(_generateImage),
    'sd_dart_generate_image_required_loras_v2' =>
      Native.addressOf<NativeFunction<_GenerateImageNative>>(
        _generateImageRequiredLorasV1,
      ),
    'sd_dart_program_status_v1' =>
      Native.addressOf<NativeFunction<_ProgramStatusNative>>(_programStatus),
    'sd_dart_run_image_program_v1' =>
      Native.addressOf<NativeFunction<_RunImageProgramNative>>(
        _runImageProgram,
      ),
    'sd_dart_preview_next_id' =>
      Native.addressOf<NativeFunction<_PreviewIdNative>>(
        sd.sd_dart_preview_next_id,
      ),
    'sd_dart_ctx_supports_preview_v1' =>
      Native.addressOf<NativeFunction<_SupportsPreviewNative>>(
        sd.sd_dart_ctx_supports_preview_v1,
      ),
    'sd_dart_generate_image_preview_v1' =>
      Native.addressOf<NativeFunction<_GeneratePreviewNative>>(
        _generatePreview,
      ),
    'sd_dart_preview_read' =>
      Native.addressOf<NativeFunction<_ReadPreviewNative>>(
        sd.sd_dart_preview_read,
      ),
    'sd_dart_cancel_generation' =>
      Native.addressOf<NativeFunction<_CancelGenerationNative>>(
        _cancelGeneration,
      ),
    'sd_dart_exit_free' => Native.addressOf<NativeFunction<_ExitFreeNative>>(
      sd.sd_dart_exit_free,
    ),
    'sd_opt_set_floats' => Native.addressOf<NativeFunction<_SetFloatsNative>>(
      _setFloats,
    ),
    'sd_dart_log_enable' => Native.addressOf<NativeFunction<_LogEnableNative>>(
      sd.sd_dart_log_enable,
    ),
    'sd_dart_log_set_level' =>
      Native.addressOf<NativeFunction<_LogSetLevelNative>>(
        sd.sd_dart_log_set_level,
      ),
    'sd_dart_log_read' => Native.addressOf<NativeFunction<_LogReadNative>>(
      sd.sd_dart_log_read,
    ),
    'sd_dart_log_dropped' =>
      Native.addressOf<NativeFunction<_LogDroppedNative>>(
        sd.sd_dart_log_dropped,
      ),
    'sd_dart_last_error' => Native.addressOf<NativeFunction<_LastErrorNative>>(
      sd.sd_dart_last_error,
    ),
    'sd_dart_gpu_device_count' =>
      Native.addressOf<NativeFunction<_GpuDeviceCountNative>>(
        sd.sd_dart_gpu_device_count,
      ),
    'sd_dart_gpu_device_lost' =>
      Native.addressOf<NativeFunction<_GpuDeviceLostNative>>(
        sd.sd_dart_gpu_device_lost,
      ),
    'sd_dart_gpu_device_memory' =>
      Native.addressOf<NativeFunction<_GpuDeviceMemoryNative>>(
        sd.sd_dart_gpu_device_memory,
      ),
    'sd_dart_graph_split_threshold' =>
      Native.addressOf<NativeFunction<_GraphSplitThresholdNative>>(
        sd.sd_dart_graph_split_threshold,
      ),
    'sd_dart_upscaler_create_v1' =>
      Native.addressOf<NativeFunction<_CreateUpscalerNative>>(_createUpscaler),
    'sd_dart_upscale_v1' => Native.addressOf<NativeFunction<_UpscaleNative>>(
      _upscale,
    ),
    'sd_dart_upscaler_cancel_v1' =>
      Native.addressOf<NativeFunction<_UpscalerCancelNative>>(
        sd.sd_dart_upscaler_cancel_v1,
      ),
    'sd_dart_upscaler_info_v1' =>
      Native.addressOf<NativeFunction<_UpscalerInfoNative>>(
        sd.sd_dart_upscaler_info_v1,
      ),
    'sd_dart_upscaler_progress_read_v1' =>
      Native.addressOf<NativeFunction<_UpscalerProgressNative>>(
        sd.sd_dart_upscaler_progress_read_v1,
      ),
    'sd_upscaler_opt_create' =>
      Native.addressOf<NativeFunction<_CreateOptionNative>>(
        sd.sd_upscaler_opt_create,
      ),
    'sd_upscale_opt_create' =>
      Native.addressOf<NativeFunction<_CreateOptionNative>>(
        sd.sd_upscale_opt_create,
      ),
    _ => throw ArgumentError.value(name, 'name', 'not bound'),
  };

  // Every wrapper is called through the address resolved here, so none can be
  // bound without being part of the probe.
  factory StableDiffusionCalls._fromSymbols(
    Pointer<NativeType> Function(String name) symbol,
    String releaseTag,
  ) {
    Pointer<NativeFunction<T>> function<T extends Function>(String name) =>
        symbol(name).cast();
    // A group whose functions the runtime does not all export.
    T? optional<T>(T Function() bind) {
      try {
        return bind();
      } on ArgumentError {
        return null;
      }
    }

    final exitFree = function<_ExitFreeNative>('sd_dart_exit_free');
    final void Function(Pointer<sd.sd_ctx_t>, int) cancelGeneration =
        function<_CancelGenerationNative>(
          'sd_dart_cancel_generation',
        ).asFunction();
    final preview = optional(
      () => StableDiffusionPreviewCalls(
        nextId: function<_PreviewIdNative>(
          'sd_dart_preview_next_id',
        ).asFunction(),
        supports: function<_SupportsPreviewNative>(
          'sd_dart_ctx_supports_preview_v1',
        ).asFunction(),
        generate: function<_GeneratePreviewNative>(
          'sd_dart_generate_image_preview_v1',
        ).asFunction(),
        read: function<_ReadPreviewNative>('sd_dart_preview_read').asFunction(),
      ),
    );
    final upscaler =
        stableDiffusionReleaseAtLeast(
          releaseTag,
          stableDiffusionUpscalerRelease,
        )
        ? optional(
            () => StableDiffusionUpscalerCalls(
              create: function<_CreateUpscalerNative>(
                'sd_dart_upscaler_create_v1',
              ).asFunction(),
              upscale: function<_UpscaleNative>(
                'sd_dart_upscale_v1',
              ).asFunction(),
              cancel: function<_UpscalerCancelNative>(
                'sd_dart_upscaler_cancel_v1',
              ).asFunction(),
              info: function<_UpscalerInfoNative>(
                'sd_dart_upscaler_info_v1',
              ).asFunction(),
              readProgress: function<_UpscalerProgressNative>(
                'sd_dart_upscaler_progress_read_v1',
              ).asFunction(isLeaf: true),
              modelOptions: function<_CreateOptionNative>(
                'sd_upscaler_opt_create',
              ).asFunction(),
              upscaleOptions: function<_CreateOptionNative>(
                'sd_upscale_opt_create',
              ).asFunction(),
            ),
          )
        : null;
    final bool Function()? gpuDeviceLost = optional(
      () => function<_GpuDeviceLostNative>(
        'sd_dart_gpu_device_lost',
      ).asFunction(),
    );
    final graphSplit = optional(
      () => StableDiffusionGraphSplitCalls(
        threshold: function<_GraphSplitThresholdNative>(
          'sd_dart_graph_split_threshold',
        ).asFunction(),
      ),
    );
    return StableDiffusionCalls(
      progressEnable: function<_ProgressEnableNative>(
        'sd_dart_progress_enable',
      ).asFunction(),
      progressRead: function<_ProgressReadNative>(
        'sd_dart_progress_read',
      ).asFunction(isLeaf: true),
      newContext: function<_NewContextNative>(
        'sd_dart_ctx_create_v2',
      ).asFunction(),
      newContextIntrinsicTinyV1: optional(
        () => function<_NewContextNative>(
          'sd_dart_ctx_create_intrinsic_tiny_v2',
        ).asFunction(),
      ),
      generateImage: function<_GenerateImageNative>(
        'sd_dart_generate_image_v2',
      ).asFunction(),
      generateImageRequiredLorasV1: optional(
        () => function<_GenerateImageNative>(
          'sd_dart_generate_image_required_loras_v2',
        ).asFunction(),
      ),
      imageProgram:
          stableDiffusionReleaseAtLeast(
            releaseTag,
            stableDiffusionIpAdapterProgramRelease,
          )
          ? optional(
              () => StableDiffusionImageProgramCalls(
                programStatus: function<_ProgramStatusNative>(
                  'sd_dart_program_status_v1',
                ).asFunction(),
                runImageProgram: function<_RunImageProgramNative>(
                  'sd_dart_run_image_program_v1',
                ).asFunction(),
              ),
            )
          : null,
      cancelGeneration: (context) =>
          cancelGeneration(context, sd.sd_cancel_mode_t.SD_CANCEL_ALL.value),
      exitFree: exitFree.asFunction(),
      exitFreeAddress: exitFree.cast(),
      supportsImageGeneration: sd.sd_ctx_supports_image_generation,
      hasControlNet: sd.sd_dart_ctx_has_control_net_v2,
      modelVersionName: sd.sd_get_model_version_name,
      contextOptionsCreate: sd.sd_ctx_opt_create,
      imageOptionsCreate: sd.sd_img_gen_opt_create,
      optionsFree: sd.sd_opt_free,
      setBool: _setBool,
      setInt: _setInt,
      setFloat: _setFloat,
      setFloats: optional(
        () => function<_SetFloatsNative>('sd_opt_set_floats').asFunction(),
      ),
      setString: _setString,
      setTensor: _setTensor,
      setTensors: _setTensors,
      setLoras: _setLoras,
      tensorCreate: sd.sd_tensor_create,
      tensorFree: sd.sd_tensor_free,
      tensorDim: sd.sd_tensor_dim,
      tensorData: sd.sd_tensor_data,
      tensorByteSize: sd.sd_tensor_byte_size,
      resultImageCount: sd.sd_result_get_image_count,
      resultImage: sd.sd_result_get_image,
      resultFree: sd.sd_result_free,
      log: optional(
        () => StableDiffusionLogCalls(
          enable: StableDiffusionLogCalls.resolveEnable(symbol),
          setLevel: function<_LogSetLevelNative>(
            'sd_dart_log_set_level',
          ).asFunction(),
          read: function<_LogReadNative>('sd_dart_log_read').asFunction(),
          dropped: function<_LogDroppedNative>(
            'sd_dart_log_dropped',
          ).asFunction(),
          lastError: function<_LastErrorNative>(
            'sd_dart_last_error',
          ).asFunction(),
        ),
      ),
      gpu: StableDiffusionGpuCalls.tryResolve(symbol),
      gpuDeviceLost: gpuDeviceLost,
      graphSplit: graphSplit,
      supportsVulkanAttentionSplitV1:
          gpuDeviceLost != null &&
          graphSplit != null &&
          stableDiffusionReleaseAtLeast(
            releaseTag,
            stableDiffusionVulkanAttentionSplitRelease,
          ),
      preview: preview,
      upscaler: upscaler,
      supportsSdxlDiffusersV1:
          upscaler != null &&
          stableDiffusionReleaseAtLeast(
            releaseTag,
            stableDiffusionSdxlDiffusersRelease,
          ),
      supportsDiffusersFp16V1:
          upscaler != null &&
          stableDiffusionReleaseAtLeast(
            releaseTag,
            stableDiffusionDiffusersFp16Release,
          ),
      guardsAysModelFamily:
          preview != null &&
          stableDiffusionReleaseAtLeast(releaseTag, aysGuardNativeRelease),
      loadsFp8AsF16OnMetal:
          stableDiffusionReleaseAtLeast(releaseTag, fp8MetalNativeRelease) &&
          (optional(() => fp8MetalSymbols.map(symbol).toList()) != null),
    );
  }

  /// `sd_dart_progress_enable`: from then on the library records every
  /// progress report in the process, loads included, and prints no progress
  /// bars. Its first call is not synchronized with a load or generation on
  /// another thread.
  final void Function() progressEnable;

  /// `sd_dart_progress_read`: copies up to `capacity` reports whose sequence
  /// is greater than `after` into `reports`, oldest first, returns how many,
  /// and writes the newest recorded sequence to `latest`. The library keeps
  /// the [progressHistory] most recent reports; when older ones are gone the
  /// first report returned is not `after + 1`. A leaf call: it takes no lock
  /// and never waits.
  final int Function(
    int after,
    Pointer<sd.sd_dart_progress_t> reports,
    int capacity,
    Pointer<Uint64> latest,
  )
  progressRead;

  /// The number of reports [progressRead] keeps.
  static const int progressHistory = 4095;

  /// Creates and tracks a context. The output is null on failure.
  final StableDiffusionContextCall newContext;

  /// Creates a tracked context that requires the intrinsic SDXS decoder.
  final StableDiffusionContextCall? newContextIntrinsicTinyV1;

  /// Generates images under the exit teardown guard.
  final StableDiffusionGenerateCall generateImage;

  /// Fails the generation if any requested adapter applies no tensor.
  final StableDiffusionGenerateCall? generateImageRequiredLorasV1;

  /// Guarded owner-program calls, available as a pair.
  final StableDiffusionImageProgramCalls? imageProgram;

  /// Whether this runtime can compile the IP-Adapter program and report errors.
  bool get supportsIpAdapterProgramV1 =>
      _supportsImageProgram(StableDiffusionImageProgramCalls.ipAdapter);

  /// Whether this runtime can compile the Plus program and report errors.
  bool get supportsIpAdapterPlusProgramV1 =>
      _supportsImageProgram(StableDiffusionImageProgramCalls.ipAdapterPlus);

  bool _supportsImageProgram(int program) =>
      log != null &&
      imageProgram?.programStatus(program) == sd.sd_status_t.SD_STATUS_OK.value;

  /// `sd_dart_cancel_generation` with `SD_CANCEL_ALL`: callable from any
  /// thread while another generates, and does nothing for a context that was
  /// already freed.
  final void Function(Pointer<sd.sd_ctx_t> context) cancelGeneration;

  /// `sd_dart_exit_free`: frees a context [newContext] returned, once; does
  /// nothing for one that exit teardown already freed.
  final void Function(Pointer<Void> context) exitFree;

  /// The address of [exitFree], for `IsolateShutdownReleases`.
  final Pointer<NativeFinalizerFunction> exitFreeAddress;

  /// `sd_ctx_supports_image_generation`.
  final bool Function(Pointer<sd.sd_ctx_t> context) supportsImageGeneration;

  /// `sd_dart_ctx_has_control_net_v2`: whether the load built a ControlNet. Only
  /// called after a load that named one, which only the pinned runtime the
  /// ControlNet recipe requires receives.
  final bool Function(Pointer<sd.sd_ctx_t> context) hasControlNet;

  /// `sd_get_model_version_name`: a static string, or `nullptr`.
  final Pointer<Char> Function(Pointer<sd.sd_ctx_t> context) modelVersionName;

  /// Allocates context options owned by the caller.
  final Pointer<sd.sd_ctx_opt_t> Function() contextOptionsCreate;

  /// Allocates image options owned by the caller.
  final Pointer<sd.sd_img_gen_opt_t> Function() imageOptionsCreate;

  /// Frees options and releases any retained tensors.
  final void Function(Pointer<sd.sd_opt_t>) optionsFree;

  /// Sets a native boolean option.
  final int Function(Pointer<sd.sd_opt_t>, Pointer<Char>, bool) setBool;

  /// Sets a 64-bit integer option.
  final int Function(Pointer<sd.sd_opt_t>, Pointer<Char>, int) setInt;

  /// Sets a double-precision option.
  final int Function(Pointer<sd.sd_opt_t>, Pointer<Char>, double) setFloat;

  /// Sets an option by copying a float32 array, when the runtime exports it.
  final int Function(Pointer<sd.sd_opt_t>, Pointer<Char>, Pointer<Float>, int)?
  setFloats;

  /// Sets a string option by copying its value.
  final int Function(Pointer<sd.sd_opt_t>, Pointer<Char>, Pointer<Char>)
  setString;

  /// Sets a tensor option and retains the tensor.
  final int Function(
    Pointer<sd.sd_opt_t>,
    Pointer<Char>,
    Pointer<sd.sd_tensor_t>,
  )
  setTensor;

  /// Sets an ordered list of tensors and retains each tensor.
  final int Function(
    Pointer<sd.sd_opt_t>,
    Pointer<Char>,
    Pointer<Pointer<sd.sd_tensor_t>>,
    int,
  )
  setTensors;

  /// Sets adapters by copying the array and paths.
  final int Function(
    Pointer<sd.sd_opt_t>,
    Pointer<Char>,
    Pointer<sd.sd_lora_t>,
    int,
  )
  setLoras;

  /// Copies shape and data into a tensor owned by the caller.
  final Pointer<sd.sd_tensor_t> Function(
    int,
    int,
    Pointer<Int64>,
    Pointer<Void>,
    int,
  )
  tensorCreate;

  /// Releases a tensor reference.
  final void Function(Pointer<sd.sd_tensor_t>) tensorFree;

  /// Reads a dimension in contiguous-first order.
  final int Function(Pointer<sd.sd_tensor_t>, int) tensorDim;

  /// Borrows tensor data for the lifetime of the tensor.
  final Pointer<Void> Function(Pointer<sd.sd_tensor_t>) tensorData;

  /// Returns the size of the contiguous tensor data.
  final int Function(Pointer<sd.sd_tensor_t>) tensorByteSize;

  /// Returns the number of images in the result.
  final int Function(Pointer<sd.sd_result_t>) resultImageCount;

  /// Borrows an image tensor for the lifetime of the result.
  final Pointer<sd.sd_tensor_t> Function(Pointer<sd.sd_result_t>, int)
  resultImage;

  /// Frees a generation result and all its tensors.
  final void Function(Pointer<sd.sd_result_t>) resultFree;

  /// The runtime's log recorder, or `null` if it lacks [logSymbols].
  final StableDiffusionLogCalls? log;

  /// The runtime's GPU device queries, or `null` if it lacks
  /// [deviceMemorySymbols].
  final StableDiffusionGpuCalls? gpu;

  /// The process-wide device-loss flag, or null on older runtimes.
  final bool Function()? gpuDeviceLost;

  /// Refuses GPU work after a device loss or classifies a failed native call.
  ///
  /// Pass [status] and [errors] only for a failed call, since the runtime can
  /// return a completed result even if another call lost the device.
  void checkGpuDeviceLoss(String? backend, {int? status, String errors = ''}) {
    if (status == sd.SD_DART_STATUS_DEVICE_LOST ||
        (backend?.toLowerCase() != 'cpu' &&
            (gpuDeviceLost?.call() == true ||
                stableDiffusionDeviceLostInError(errors)))) {
      throw stableDiffusionGpuDeviceLost();
    }
  }

  /// The runtime's Metal graph-split query, or `null` if it lacks
  /// [graphSplitSymbols].
  final StableDiffusionGraphSplitCalls? graphSplit;

  /// The runtime's preview API, or null if any of [previewSymbols] is absent.
  final StableDiffusionPreviewCalls? preview;

  /// Guarded upscaling from a release with the complete v1 API.
  final StableDiffusionUpscalerCalls? upscaler;

  /// Whether the pinned owner release and wrapper admit SDXL Base directories.
  final bool supportsSdxlDiffusersV1;

  /// The selected owner artifact supports the Diffusers fp16 filename fallback.
  final bool supportsDiffusersFp16V1;

  /// The pinned artifact cuts Vulkan submissions for flash and regular
  /// attention. v0.5.0-7 shares these exports, so the release floor relies
  /// on the hook verifying the artifact.
  final bool supportsVulkanAttentionSplitV1;

  /// Whether the runtime loads FP8 weights a Metal backend computes with as
  /// F16, so FP8 weights can reach a Metal context without aborting the
  /// process.
  ///
  /// `true` only when the hook-pinned release is [fp8MetalNativeRelease] or
  /// later and the runtime exports [fp8MetalSymbols]. Neither proves the
  /// patch on its own: the pinned release is the build the hook verified,
  /// and the symbols reject an older runtime that reached the process.
  final bool loadsFp8AsF16OnMetal;

  /// Whether the release and preview export group identify the AYS guard.
  final bool guardsAysModelFamily;
}

/// The optional guarded native image-program API.
final class StableDiffusionImageProgramCalls {
  /// The bounded SD 1.x IP-Adapter owner program.
  static final int ipAdapter =
      sd.sd_dart_program_t.SD_DART_PROGRAM_IP_ADAPTER_SD1_TXT2IMG.value;

  /// The bounded SD 1.x IP-Adapter Plus owner program.
  static final int ipAdapterPlus =
      sd.sd_dart_program_t.SD_DART_PROGRAM_IP_ADAPTER_SD1_PLUS_TXT2IMG.value;

  /// Binds the two program exports.
  const StableDiffusionImageProgramCalls({
    required this.programStatus,
    required this.runImageProgram,
  });

  /// Compiles the named program without loading weights.
  final int Function(int program) programStatus;

  /// Runs the named program under the native exit teardown guard.
  final int Function(
    Pointer<sd.sd_ctx_t> context,
    int program,
    Pointer<sd.sd_dart_program_input_t> inputs,
    int inputCount,
    Pointer<Pointer<sd.sd_result_t>> out,
  )
  runImageProgram;
}

/// Sampling preview functions, bound together.
final class StableDiffusionPreviewCalls {
  /// Creates the preview API from native functions.
  const StableDiffusionPreviewCalls({
    required this.nextId,
    required this.supports,
    required this.generate,
    required this.read,
  });

  /// Returns a fresh process-wide request token.
  final int Function() nextId;

  /// Whether the model supports projections with the specified native mode.
  final bool Function(Pointer<sd.sd_ctx_t>, int) supports;

  /// Generates with preview recording under the exit teardown guard.
  final int Function(
    Pointer<sd.sd_ctx_t>,
    Pointer<sd.sd_img_gen_opt_t>,
    Pointer<sd.sd_dart_preview_opt_t>,
    Pointer<Pointer<sd.sd_result_t>>,
  )
  generate;

  /// Copies the latest new frame for the request into caller-owned buffers.
  final int Function(
    int,
    int,
    Pointer<sd.sd_dart_preview_t>,
    Pointer<Uint8>,
    int,
  )
  read;
}

/// The GPU device queries of the stable_diffusion runtime.
///
/// The first query in a process initializes the GPU backend, which on Metal
/// with an empty shader cache takes many seconds, so none runs on a UI
/// isolate. Each is a call exit teardown waits for, with the bound of a load.
final class StableDiffusionGpuCalls {
  /// Creates the calls from functions.
  const StableDiffusionGpuCalls({
    required this.deviceCount,
    required this.deviceMemory,
  });

  /// Resolves the guarded device calls from an already admitted runtime.
  static StableDiffusionGpuCalls? tryResolve(
    Pointer<NativeType> Function(String name) symbol,
  ) {
    try {
      return StableDiffusionGpuCalls(
        deviceCount: symbol(
          'sd_dart_gpu_device_count',
        ).cast<NativeFunction<_GpuDeviceCountNative>>().asFunction(),
        deviceMemory: symbol(
          'sd_dart_gpu_device_memory',
        ).cast<NativeFunction<_GpuDeviceMemoryNative>>().asFunction(),
      );
    } on ArgumentError {
      return null;
    }
  }

  /// `sd_dart_gpu_device_count`: the number of GPU devices, discrete and
  /// integrated, numbered from 0 in the order `sd_list_devices` lists them,
  /// or a negative `sd_dart_gpu_status` without a GPU backend.
  final int Function() deviceCount;

  /// `sd_dart_gpu_device_memory`: writes the memory, type and name of GPU
  /// `deviceIndex` to `out` and returns an `sd_dart_gpu_status`.
  final int Function(
    int deviceIndex,
    Pointer<sd.sd_dart_gpu_device_memory_t> out,
  )
  deviceMemory;
}

/// The Metal graph-split query of the stable_diffusion runtime.
///
/// On iOS Metal the runtime commits a graph in several command buffers, so
/// that no single one of a full-VAE decode outlasts the GPU watchdog.
final class StableDiffusionGraphSplitCalls {
  /// Creates the calls from functions.
  const StableDiffusionGraphSplitCalls({required this.threshold});

  /// `sd_dart_graph_split_threshold`: the number of tensor elements after
  /// which a graph is split, or 0 when it is not split. Returns at once.
  final int Function() threshold;

  /// Whether the runtime splits graphs.
  bool get isActive => threshold() > 0;
}

/// The log recorder of the stable_diffusion runtime: the library copies each
/// message of stable-diffusion.cpp and ggml into a buffer of its own and Dart
/// reads them, so Dart gives the runtime no log callback either.
///
/// [read] and [lastError] wait up to 100 ms for a thread that is copying a
/// message, so they are not leaf calls and run in the worker isolate. All of
/// them stay valid during and after exit teardown.
final class StableDiffusionLogCalls {
  /// Creates the calls from functions.
  const StableDiffusionLogCalls({
    required this.enable,
    required this.setLevel,
    required this.read,
    required this.dropped,
    required this.lastError,
  });

  /// Resolves recorder registration from an already admitted runtime image.
  static void Function() resolveEnable(
    Pointer<NativeType> Function(String name) symbol,
  ) => symbol(
    'sd_dart_log_enable',
  ).cast<NativeFunction<_LogEnableNative>>().asFunction();

  /// `sd_dart_log_enable`: from then on the library records the messages of
  /// every call in the process, and ggml's no longer go to stderr. Its first
  /// call is not synchronized with a load, a generation or a device query on
  /// another thread.
  final void Function() enable;

  /// `sd_dart_log_set_level`: the lowest `sd_log_level_t` recorded;
  /// `SD_LOG_ERROR + 1` records nothing.
  final void Function(int level) setLevel;

  /// `sd_dart_log_read`: copies the oldest message whose sequence is greater
  /// than `after` to `text` and returns its sequence, or 0 when there is
  /// none. A sequence other than `after + 1` means the messages in between
  /// left the buffer.
  final int Function(
    int after,
    Pointer<Char> text,
    int capacity,
    Pointer<Int32> level,
    Pointer<Size> length,
  )
  read;

  /// `sd_dart_log_dropped`: messages that left the buffer unread, or could
  /// not be recorded.
  final int Function() dropped;

  /// `sd_dart_last_error`: the error messages recorded while the calling
  /// thread's most recent [StableDiffusionCalls.newContext] or
  /// [StableDiffusionCalls.generateImage] ran, joined by line breaks; returns
  /// the bytes of the whole text. Empty unless [enable] was called before
  /// that call.
  final int Function(Pointer<Char> text, int capacity) lastError;
}

/// The error for a stable_diffusion runtime that does not export every
/// function of [StableDiffusionCalls].
LlamaUnsupportedException stableDiffusionWrapperUnsupported() =>
    LlamaUnsupportedException(
      'The stable_diffusion runtime does not export the sd_dart_ functions '
      'image generation needs for progress '
      'without a Dart callback and for '
      'freeing its contexts at process exit '
      '(${StableDiffusionCalls.wrapperSymbols.join(', ')}): '
      'stable-diffusion-native ${StableDiffusionCalls.runtimeAbiRelease} '
      'or later is required. Bundle the package-pinned release '
      '$stableDiffusionReleaseTag.',
    );

/// The error for a loaded runtime with an unrecognized image parameter ABI.
LlamaUnsupportedException
stableDiffusionAbiUnsupported() => LlamaUnsupportedException(
  'The loaded stable_diffusion runtime does not match the v2 image API '
  'from stable-diffusion-native ${StableDiffusionCalls.runtimeAbiRelease}. '
  'Bundle the package-pinned release $stableDiffusionReleaseTag and rebuild.',
);

@Native<_CancelGenerationNative>(
  symbol: 'sd_dart_cancel_generation',
  assetId: _stableDiffusionAsset,
)
external void _cancelGeneration(Pointer<sd.sd_ctx_t> context, int mode);

@Native<_NewContextNative>(
  symbol: 'sd_dart_ctx_create_v2',
  assetId: _stableDiffusionAsset,
)
external int _newContext(
  Pointer<sd.sd_ctx_opt_t> options,
  Pointer<Pointer<sd.sd_ctx_t>> out,
);

@Native<_NewContextNative>(
  symbol: 'sd_dart_ctx_create_intrinsic_tiny_v2',
  assetId: _stableDiffusionAsset,
)
external int _newContextIntrinsicTinyV1(
  Pointer<sd.sd_ctx_opt_t> options,
  Pointer<Pointer<sd.sd_ctx_t>> out,
);

@Native<_GenerateImageNative>(
  symbol: 'sd_dart_generate_image_v2',
  assetId: _stableDiffusionAsset,
)
external int _generateImage(
  Pointer<sd.sd_ctx_t> context,
  Pointer<sd.sd_img_gen_opt_t> options,
  Pointer<Pointer<sd.sd_result_t>> out,
);

@Native<_GenerateImageNative>(
  symbol: 'sd_dart_generate_image_required_loras_v2',
  assetId: _stableDiffusionAsset,
)
external int _generateImageRequiredLorasV1(
  Pointer<sd.sd_ctx_t> context,
  Pointer<sd.sd_img_gen_opt_t> options,
  Pointer<Pointer<sd.sd_result_t>> out,
);

@Native<_GeneratePreviewNative>(
  symbol: 'sd_dart_generate_image_preview_v1',
  assetId: _stableDiffusionAsset,
)
external int _generatePreview(
  Pointer<sd.sd_ctx_t> context,
  Pointer<sd.sd_img_gen_opt_t> options,
  Pointer<sd.sd_dart_preview_opt_t> preview,
  Pointer<Pointer<sd.sd_result_t>> out,
);

@Native<UnsignedInt Function(Pointer<sd.sd_opt_t>, Pointer<Char>, Bool)>(
  symbol: 'sd_opt_set_bool',
  assetId: _stableDiffusionAsset,
)
external int _setBool(
  Pointer<sd.sd_opt_t> options,
  Pointer<Char> key,
  bool value,
);

@Native<UnsignedInt Function(Pointer<sd.sd_opt_t>, Pointer<Char>, Int64)>(
  symbol: 'sd_opt_set_int',
  assetId: _stableDiffusionAsset,
)
external int _setInt(
  Pointer<sd.sd_opt_t> options,
  Pointer<Char> key,
  int value,
);

@Native<UnsignedInt Function(Pointer<sd.sd_opt_t>, Pointer<Char>, Double)>(
  symbol: 'sd_opt_set_float',
  assetId: _stableDiffusionAsset,
)
external int _setFloat(
  Pointer<sd.sd_opt_t> options,
  Pointer<Char> key,
  double value,
);

typedef _SetFloatsNative =
    UnsignedInt Function(
      Pointer<sd.sd_opt_t>,
      Pointer<Char>,
      Pointer<Float>,
      Size,
    );

@Native<_SetFloatsNative>(
  symbol: 'sd_opt_set_floats',
  assetId: _stableDiffusionAsset,
)
external int _setFloats(
  Pointer<sd.sd_opt_t> options,
  Pointer<Char> key,
  Pointer<Float> values,
  int count,
);

@Native<
  UnsignedInt Function(Pointer<sd.sd_opt_t>, Pointer<Char>, Pointer<Char>)
>(symbol: 'sd_opt_set_string', assetId: _stableDiffusionAsset)
external int _setString(
  Pointer<sd.sd_opt_t> options,
  Pointer<Char> key,
  Pointer<Char> value,
);

@Native<
  UnsignedInt Function(
    Pointer<sd.sd_opt_t>,
    Pointer<Char>,
    Pointer<sd.sd_tensor_t>,
  )
>(symbol: 'sd_opt_set_tensor', assetId: _stableDiffusionAsset)
external int _setTensor(
  Pointer<sd.sd_opt_t> options,
  Pointer<Char> key,
  Pointer<sd.sd_tensor_t> value,
);

@Native<
  UnsignedInt Function(
    Pointer<sd.sd_opt_t>,
    Pointer<Char>,
    Pointer<Pointer<sd.sd_tensor_t>>,
    Size,
  )
>(symbol: 'sd_opt_set_tensors', assetId: _stableDiffusionAsset)
external int _setTensors(
  Pointer<sd.sd_opt_t> options,
  Pointer<Char> key,
  Pointer<Pointer<sd.sd_tensor_t>> value,
  int count,
);

@Native<
  UnsignedInt Function(
    Pointer<sd.sd_opt_t>,
    Pointer<Char>,
    Pointer<sd.sd_lora_t>,
    Size,
  )
>(symbol: 'sd_opt_set_loras', assetId: _stableDiffusionAsset)
external int _setLoras(
  Pointer<sd.sd_opt_t> options,
  Pointer<Char> key,
  Pointer<sd.sd_lora_t> value,
  int count,
);

/// The guarded upscaler API and the two upstream option allocators.
final class StableDiffusionUpscalerCalls {
  /// Binds the upscaler functions as a group.
  const StableDiffusionUpscalerCalls({
    required this.create,
    required this.upscale,
    required this.cancel,
    required this.info,
    required this.readProgress,
    required this.modelOptions,
    required this.upscaleOptions,
  });

  /// Creates and tracks an upscaler until exit or explicit release.
  final int Function(
    Pointer<sd.sd_upscaler_opt_t>,
    Pointer<Pointer<sd.sd_upscaler_t>>,
  )
  create;

  /// Runs one upscale under the runtime's exit guard.
  final int Function(
    Pointer<sd.sd_upscaler_t>,
    Pointer<sd.sd_upscale_opt_t>,
    Pointer<Pointer<sd.sd_result_t>>,
  )
  upscale;

  /// Requests cooperative cancellation from any isolate.
  final void Function(Pointer<sd.sd_upscaler_t>) cancel;

  /// Reads cached metadata for the tracked handle.
  final bool Function(
    Pointer<sd.sd_upscaler_t>,
    Pointer<sd.sd_dart_upscaler_info_t>,
  )
  info;

  /// Copies recorded progress by sequence, including reports for other handles.
  final int Function(
    int,
    Pointer<sd.sd_dart_upscaler_progress_t>,
    int,
    Pointer<Uint64>,
  )
  readProgress;

  /// Allocates upscaler model options.
  final Pointer<sd.sd_upscaler_opt_t> Function() modelOptions;

  /// Allocates per-request upscale options.
  final Pointer<sd.sd_upscale_opt_t> Function() upscaleOptions;
}
