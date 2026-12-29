// Native ABI introduced in llamadart-native v1.2.0-6.
// ignore_for_file: public_member_api_docs

import 'dart:ffi';

import 'bindings.dart';

const _primaryAsset = 'package:llamadart/llamadart';
const _wrapperAsset = 'package:llamadart/llamadart_wrapper';

final class DiffusionNativeSession extends Opaque {}

final class DiffusionNativeInfo extends Struct {
  @Uint32()
  external int structSize;

  @Uint32()
  external int apiVersion;

  @Int32()
  external int maskToken;

  @Int32()
  external int vocabSize;

  @Int32()
  external int shiftLogits;

  @Int32()
  external int maxLength;
}

final class DiffusionNativeParams extends Struct {
  @Uint32()
  external int structSize;

  @Int32()
  external int steps;

  @Int32()
  external int maxLength;

  @Int32()
  external int algorithm;

  @Int32()
  external int schedule;

  @Float()
  external double epsilon;

  @Int32()
  external int blockLength;

  @Float()
  external double temperature;

  @Int32()
  external int topK;

  @Float()
  external double topP;

  @Uint32()
  external int seed;

  @Float()
  external double cfgScale;

  @Int64()
  external int maxOutputBytes;
}

final class DiffusionNativeProgress extends Struct {
  @Uint32()
  external int structSize;

  @Int32()
  external int state;

  @Int32()
  external int step;

  @Int32()
  external int totalSteps;

  @Int32()
  external int maskedRemaining;

  @Int32()
  external int tokenCount;
}

typedef _VersionNative = Uint32 Function();

@Native<_VersionNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_api_version',
)
external int _primaryVersion();

@Native<_VersionNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_api_version',
)
external int _wrapperVersion();

typedef _ParamsDefaultNative = DiffusionNativeParams Function();
typedef DiffusionParamsDefaultDart = DiffusionNativeParams Function();

@Native<_ParamsDefaultNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_params_default',
)
external DiffusionNativeParams _primaryParamsDefault();

@Native<_ParamsDefaultNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_params_default',
)
external DiffusionNativeParams _wrapperParamsDefault();

typedef _GetInfoNative =
    Int Function(Pointer<llama_context>, Pointer<DiffusionNativeInfo>);
typedef DiffusionGetInfoDart =
    int Function(Pointer<llama_context>, Pointer<DiffusionNativeInfo>);

@Native<_GetInfoNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_get_info',
)
external int _primaryGetInfo(
  Pointer<llama_context> context,
  Pointer<DiffusionNativeInfo> info,
);

@Native<_GetInfoNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_get_info',
)
external int _wrapperGetInfo(
  Pointer<llama_context> context,
  Pointer<DiffusionNativeInfo> info,
);

typedef _InitNative =
    Pointer<DiffusionNativeSession> Function(
      Pointer<llama_context>,
      Pointer<Int32>,
      Int32,
      Pointer<DiffusionNativeParams>,
      Pointer<Int>,
    );
typedef DiffusionInitDart =
    Pointer<DiffusionNativeSession> Function(
      Pointer<llama_context>,
      Pointer<Int32>,
      int,
      Pointer<DiffusionNativeParams>,
      Pointer<Int>,
    );

@Native<_InitNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_init',
)
external Pointer<DiffusionNativeSession> _primaryInit(
  Pointer<llama_context> context,
  Pointer<Int32> tokens,
  int count,
  Pointer<DiffusionNativeParams> params,
  Pointer<Int> status,
);

@Native<_InitNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_init',
)
external Pointer<DiffusionNativeSession> _wrapperInit(
  Pointer<llama_context> context,
  Pointer<Int32> tokens,
  int count,
  Pointer<DiffusionNativeParams> params,
  Pointer<Int> status,
);

typedef _StepNative =
    Int Function(
      Pointer<DiffusionNativeSession>,
      Pointer<DiffusionNativeProgress>,
    );
typedef DiffusionStepDart =
    int Function(
      Pointer<DiffusionNativeSession>,
      Pointer<DiffusionNativeProgress>,
    );

@Native<_StepNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_step',
)
external int _primaryStep(
  Pointer<DiffusionNativeSession> session,
  Pointer<DiffusionNativeProgress> progress,
);

@Native<_StepNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_step',
)
external int _wrapperStep(
  Pointer<DiffusionNativeSession> session,
  Pointer<DiffusionNativeProgress> progress,
);

typedef _ReadTokensNative =
    Int Function(
      Pointer<DiffusionNativeSession>,
      Pointer<Int32>,
      Size,
      Pointer<Size>,
    );
typedef DiffusionReadTokensDart =
    int Function(
      Pointer<DiffusionNativeSession>,
      Pointer<Int32>,
      int,
      Pointer<Size>,
    );

@Native<_ReadTokensNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_read_tokens',
)
external int _primaryReadTokens(
  Pointer<DiffusionNativeSession> session,
  Pointer<Int32> tokens,
  int capacity,
  Pointer<Size> count,
);

@Native<_ReadTokensNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_read_tokens',
)
external int _wrapperReadTokens(
  Pointer<DiffusionNativeSession> session,
  Pointer<Int32> tokens,
  int capacity,
  Pointer<Size> count,
);

typedef _SetCancelFlagNative =
    Int Function(Pointer<DiffusionNativeSession>, Pointer<Int8>);
typedef DiffusionSetCancelFlagDart =
    int Function(Pointer<DiffusionNativeSession>, Pointer<Int8>);

@Native<_SetCancelFlagNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_set_cancel_flag',
)
external int _primarySetCancelFlag(
  Pointer<DiffusionNativeSession> session,
  Pointer<Int8> cancelFlag,
);

@Native<_SetCancelFlagNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_set_cancel_flag',
)
external int _wrapperSetCancelFlag(
  Pointer<DiffusionNativeSession> session,
  Pointer<Int8> cancelFlag,
);

typedef _LastErrorNative =
    Pointer<Char> Function(Pointer<DiffusionNativeSession>);
typedef DiffusionLastErrorDart =
    Pointer<Char> Function(Pointer<DiffusionNativeSession>);

@Native<_LastErrorNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_last_error',
)
external Pointer<Char> _primaryLastError(
  Pointer<DiffusionNativeSession> session,
);

@Native<_LastErrorNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_last_error',
)
external Pointer<Char> _wrapperLastError(
  Pointer<DiffusionNativeSession> session,
);

typedef _FreeNative = Void Function(Pointer<DiffusionNativeSession>);
typedef DiffusionFreeDart = void Function(Pointer<DiffusionNativeSession>);

@Native<_FreeNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_diffusion_free',
)
external void _primaryFree(Pointer<DiffusionNativeSession> session);

@Native<_FreeNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_diffusion_free',
)
external void _wrapperFree(Pointer<DiffusionNativeSession> session);

typedef _AbortCallbackNative = Bool Function(Pointer<Void>);

@Native<_AbortCallbackNative>(
  assetId: _primaryAsset,
  symbol: 'llama_dart_cancel_flag_abort_callback',
)
external bool _primaryAbortCallback(Pointer<Void> data);

@Native<_AbortCallbackNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_cancel_flag_abort_callback',
)
external bool _wrapperAbortCallback(Pointer<Void> data);

/// Optional bindings resolved atomically from the asset that owns the context.
final class DiffusionNativeApi {
  static const version = 1;
  static const runtimeRequirement =
      'Diffusion text generation requires llamadart-native v1.2.0-6 or newer '
      'with diffusion ABI 1.';

  static const ok = 0;
  static const invalidArgument = -1;
  static const unsupported = -2;
  static const invalidState = -3;
  static const memoryLimit = -4;
  static const upstreamError = -5;
  static const cancelled = -6;

  static const running = 0;
  static const done = 1;

  final DiffusionParamsDefaultDart paramsDefault;
  final DiffusionGetInfoDart getInfo;
  final DiffusionInitDart init;
  final DiffusionStepDart step;
  final DiffusionReadTokensDart readTokens;
  final DiffusionSetCancelFlagDart setCancelFlag;
  final DiffusionLastErrorDart lastError;
  final DiffusionFreeDart free;
  final ggml_abort_callback abortCallback;
  final Pointer<NativeFinalizerFunction> freeAddress;

  const DiffusionNativeApi._({
    required this.paramsDefault,
    required this.getInfo,
    required this.init,
    required this.step,
    required this.readTokens,
    required this.setCancelFlag,
    required this.lastError,
    required this.free,
    required this.abortCallback,
    required this.freeAddress,
  });

  /// Resolves the selected runtime's ABI. Tests can probe a separate library
  /// with [readVersion].
  static DiffusionNativeApi? tryLoad({
    required bool isWindows,
    int Function()? readVersion,
  }) {
    try {
      final apiVersion =
          readVersion?.call() ??
          (isWindows ? _wrapperVersion() : _primaryVersion());
      if (apiVersion != version) return null;
      final paramsDefault = isWindows
          ? Native.addressOf<NativeFunction<_ParamsDefaultNative>>(
              _wrapperParamsDefault,
            )
          : Native.addressOf<NativeFunction<_ParamsDefaultNative>>(
              _primaryParamsDefault,
            );
      final getInfo = isWindows
          ? Native.addressOf<NativeFunction<_GetInfoNative>>(_wrapperGetInfo)
          : Native.addressOf<NativeFunction<_GetInfoNative>>(_primaryGetInfo);
      final init = isWindows
          ? Native.addressOf<NativeFunction<_InitNative>>(_wrapperInit)
          : Native.addressOf<NativeFunction<_InitNative>>(_primaryInit);
      final step = isWindows
          ? Native.addressOf<NativeFunction<_StepNative>>(_wrapperStep)
          : Native.addressOf<NativeFunction<_StepNative>>(_primaryStep);
      final readTokens = isWindows
          ? Native.addressOf<NativeFunction<_ReadTokensNative>>(
              _wrapperReadTokens,
            )
          : Native.addressOf<NativeFunction<_ReadTokensNative>>(
              _primaryReadTokens,
            );
      final setCancelFlag = isWindows
          ? Native.addressOf<NativeFunction<_SetCancelFlagNative>>(
              _wrapperSetCancelFlag,
            )
          : Native.addressOf<NativeFunction<_SetCancelFlagNative>>(
              _primarySetCancelFlag,
            );
      final lastError = isWindows
          ? Native.addressOf<NativeFunction<_LastErrorNative>>(
              _wrapperLastError,
            )
          : Native.addressOf<NativeFunction<_LastErrorNative>>(
              _primaryLastError,
            );
      final free = isWindows
          ? Native.addressOf<NativeFunction<_FreeNative>>(_wrapperFree)
          : Native.addressOf<NativeFunction<_FreeNative>>(_primaryFree);
      final abortCallback = isWindows
          ? Native.addressOf<NativeFunction<_AbortCallbackNative>>(
              _wrapperAbortCallback,
            )
          : Native.addressOf<NativeFunction<_AbortCallbackNative>>(
              _primaryAbortCallback,
            );
      return DiffusionNativeApi._(
        paramsDefault: paramsDefault.asFunction<DiffusionParamsDefaultDart>(),
        getInfo: getInfo.asFunction<DiffusionGetInfoDart>(),
        init: init.asFunction<DiffusionInitDart>(),
        step: step.asFunction<DiffusionStepDart>(),
        readTokens: readTokens.asFunction<DiffusionReadTokensDart>(),
        setCancelFlag: setCancelFlag.asFunction<DiffusionSetCancelFlagDart>(),
        lastError: lastError.asFunction<DiffusionLastErrorDart>(),
        free: free.asFunction<DiffusionFreeDart>(),
        abortCallback: abortCallback,
        freeAddress: free.cast(),
      );
    } on ArgumentError {
      return null;
    }
  }
}
