// ABI v1 from llamadart-native's llama_dart_wrapper.h. Optional until the
// runtime containing these declarations is pinned.
// ignore_for_file: public_member_api_docs

import 'dart:ffi';

import 'bindings.dart';

const _coreAsset = 'package:llamadart/llamadart';
const _wrapperAsset = 'package:llamadart/llamadart_wrapper';

final class VideoHandle extends Opaque {}

final class VideoSupport extends Struct {
  @Uint32()
  external int structSize;

  @Bool()
  external bool processLaunch;

  @Bool()
  external bool ffmpegFound;

  @Bool()
  external bool ffprobeFound;
}

final class VideoParams extends Struct {
  @Uint32()
  external int structSize;

  external Pointer<Char> ffmpegDir;

  @Float()
  external double fpsTarget;

  @Int64()
  external int timestampIntervalMs;

  @Bool()
  external bool noSoundtrack;

  @Bool()
  external bool noPixelAspect;

  @Int32()
  external int stallTimeoutMs;

  @Int32()
  external int maxFrames;

  @Int64()
  external int maxDecodedBytes;

  external Pointer<Int8> cancelFlag;

  external Pointer<Char> id;
}

final class VideoInfo extends Struct {
  @Uint32()
  external int structSize;

  @Uint32()
  external int width;

  @Uint32()
  external int height;

  @Float()
  external double fps;

  @Int32()
  external int frameCount;
}

final class VideoProgress extends Struct {
  @Uint32()
  external int structSize;

  @Int32()
  external int frames;

  @Int32()
  external int items;

  @Int64()
  external int decodedBytes;
}

const _versionSymbol = 'llama_dart_video_api_version';
typedef _VersionNative = Uint32 Function();

const _defaultsSymbol = 'llama_dart_video_params_default';
typedef _DefaultsNative = VideoParams Function();
typedef VideoDefaultsDart = VideoParams Function();

const _getSupportSymbol = 'llama_dart_video_get_support';
typedef _GetSupportNative = Int Function(Pointer<Char>, Pointer<VideoSupport>);
typedef VideoGetSupportDart =
    int Function(Pointer<Char>, Pointer<VideoSupport>);

const _openSymbol = 'llama_dart_video_open';
typedef _OpenNative =
    Pointer<VideoHandle> Function(
      Pointer<mtmd_context>,
      Pointer<Char>,
      Pointer<Uint8>,
      Size,
      Pointer<VideoParams>,
      Pointer<Int>,
    );
typedef VideoOpenDart =
    Pointer<VideoHandle> Function(
      Pointer<mtmd_context>,
      Pointer<Char>,
      Pointer<Uint8>,
      int,
      Pointer<VideoParams>,
      Pointer<Int>,
    );

const _infoSymbol = 'llama_dart_video_get_info';
typedef _InfoNative = Int Function(Pointer<VideoHandle>, Pointer<VideoInfo>);
typedef VideoInfoDart = int Function(Pointer<VideoHandle>, Pointer<VideoInfo>);

const _stepSymbol = 'llama_dart_video_step';
typedef _StepNative =
    Int Function(Pointer<VideoHandle>, Pointer<VideoProgress>);
typedef VideoStepDart =
    int Function(Pointer<VideoHandle>, Pointer<VideoProgress>);

const _takeBitmapSymbol = 'llama_dart_video_take_bitmap';
typedef _TakeBitmapNative =
    Pointer<mtmd_bitmap> Function(Pointer<VideoHandle>, Pointer<Int>);
typedef VideoTakeBitmapDart =
    Pointer<mtmd_bitmap> Function(Pointer<VideoHandle>, Pointer<Int>);

const _cancelSymbol = 'llama_dart_video_cancel';
typedef _CancelNative = Void Function(Pointer<VideoHandle>);

const _setCancelFlagSymbol = 'llama_dart_video_set_cancel_flag';
typedef _SetCancelFlagNative =
    Int Function(Pointer<VideoHandle>, Pointer<Int8>);

const _lastErrorSymbol = 'llama_dart_video_last_error';
typedef _LastErrorNative = Pointer<Char> Function(Pointer<VideoHandle>);

const _freeSymbol = 'llama_dart_video_free';
typedef _FreeNative = Void Function(Pointer<VideoHandle>);

enum VideoStatus {
  ok(0),
  end(1),
  invalidArgument(-1),
  unsupported(-2),
  invalidState(-3),
  upstreamError(-5),
  cancelled(-6),
  ffmpegNotFound(-8),
  ffprobeNotFound(-9),
  launchFailed(-10),
  notVideo(-11),
  decodeFailed(-12),
  stalled(-13),
  limitExceeded(-14);

  const VideoStatus(this.value);

  final int value;

  static VideoStatus? fromValue(int value) {
    for (final status in values) {
      if (status.value == value) return status;
    }
    return null;
  }
}

/// The bounded desktop video session ABI, resolved as a complete group.
final class VideoApi {
  static const String minimumNativeRelease = 'v1.2.0-3';

  final VideoDefaultsDart defaults;
  final VideoGetSupportDart getSupport;
  final VideoOpenDart open;
  final VideoInfoDart info;
  final VideoStepDart step;
  final VideoTakeBitmapDart takeBitmap;
  final Pointer<NativeFinalizerFunction> freeAddress;
  final void Function(Pointer<VideoHandle>) free;

  VideoApi._({
    required this.defaults,
    required this.getSupport,
    required this.open,
    required this.info,
    required this.step,
    required this.takeBitmap,
    required Pointer<NativeFunction<_FreeNative>> free,
  }) : freeAddress = free.cast(),
       free = free.asFunction();

  static VideoApi? tryResolve({
    required bool isWindows,
    Pointer<NativeType> Function(String)? symbol,
  }) {
    final resolve = symbol ?? (name) => _assetSymbol(name, isWindows);
    Pointer<NativeFunction<T>> function<T extends Function>(String name) {
      final address = resolve(name);
      if (address == nullptr) throw ArgumentError.value(name, 'name');
      return address.cast();
    }

    try {
      final version = function<_VersionNative>(
        _versionSymbol,
      ).asFunction<int Function()>();
      if (version() != 1) return null;
      function<_CancelNative>(_cancelSymbol);
      function<_SetCancelFlagNative>(_setCancelFlagSymbol);
      function<_LastErrorNative>(_lastErrorSymbol);
      return VideoApi._(
        defaults: function<_DefaultsNative>(
          _defaultsSymbol,
        ).asFunction<VideoDefaultsDart>(),
        getSupport: function<_GetSupportNative>(
          _getSupportSymbol,
        ).asFunction<VideoGetSupportDart>(),
        open: function<_OpenNative>(_openSymbol).asFunction<VideoOpenDart>(),
        info: function<_InfoNative>(_infoSymbol).asFunction<VideoInfoDart>(),
        step: function<_StepNative>(_stepSymbol).asFunction<VideoStepDart>(),
        takeBitmap: function<_TakeBitmapNative>(
          _takeBitmapSymbol,
        ).asFunction<VideoTakeBitmapDart>(),
        free: function<_FreeNative>(_freeSymbol),
      );
    } on ArgumentError {
      return null;
    }
  }
}

Pointer<NativeType> _assetSymbol(String name, bool windows) => switch (name) {
  _versionSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_VersionNative>>(_versionWindows)
        : Native.addressOf<NativeFunction<_VersionNative>>(_versionCore),
  _defaultsSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_DefaultsNative>>(_defaultsWindows)
        : Native.addressOf<NativeFunction<_DefaultsNative>>(_defaultsCore),
  _getSupportSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_GetSupportNative>>(
            _getSupportWindows,
          )
        : Native.addressOf<NativeFunction<_GetSupportNative>>(_getSupportCore),
  _openSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_OpenNative>>(_openWindows)
        : Native.addressOf<NativeFunction<_OpenNative>>(_openCore),
  _infoSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_InfoNative>>(_infoWindows)
        : Native.addressOf<NativeFunction<_InfoNative>>(_infoCore),
  _stepSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_StepNative>>(_stepWindows)
        : Native.addressOf<NativeFunction<_StepNative>>(_stepCore),
  _takeBitmapSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_TakeBitmapNative>>(
            _takeBitmapWindows,
          )
        : Native.addressOf<NativeFunction<_TakeBitmapNative>>(_takeBitmapCore),
  _cancelSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_CancelNative>>(_cancelWindows)
        : Native.addressOf<NativeFunction<_CancelNative>>(_cancelCore),
  _setCancelFlagSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_SetCancelFlagNative>>(
            _setCancelFlagWindows,
          )
        : Native.addressOf<NativeFunction<_SetCancelFlagNative>>(
            _setCancelFlagCore,
          ),
  _lastErrorSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_LastErrorNative>>(_lastErrorWindows)
        : Native.addressOf<NativeFunction<_LastErrorNative>>(_lastErrorCore),
  _freeSymbol =>
    windows
        ? Native.addressOf<NativeFunction<_FreeNative>>(_freeWindows)
        : Native.addressOf<NativeFunction<_FreeNative>>(_freeCore),
  _ => throw ArgumentError.value(name, 'name'),
};

@Native<_VersionNative>(assetId: _coreAsset, symbol: _versionSymbol)
external int _versionCore();

@Native<_VersionNative>(assetId: _wrapperAsset, symbol: _versionSymbol)
external int _versionWindows();

@Native<_DefaultsNative>(assetId: _coreAsset, symbol: _defaultsSymbol)
external VideoParams _defaultsCore();

@Native<_DefaultsNative>(assetId: _wrapperAsset, symbol: _defaultsSymbol)
external VideoParams _defaultsWindows();

@Native<_GetSupportNative>(assetId: _coreAsset, symbol: _getSupportSymbol)
external int _getSupportCore(Pointer<Char> dir, Pointer<VideoSupport> out);

@Native<_GetSupportNative>(assetId: _wrapperAsset, symbol: _getSupportSymbol)
external int _getSupportWindows(Pointer<Char> dir, Pointer<VideoSupport> out);

@Native<_OpenNative>(assetId: _coreAsset, symbol: _openSymbol)
external Pointer<VideoHandle> _openCore(
  Pointer<mtmd_context> ctx,
  Pointer<Char> path,
  Pointer<Uint8> bytes,
  int length,
  Pointer<VideoParams> params,
  Pointer<Int> status,
);

@Native<_OpenNative>(assetId: _wrapperAsset, symbol: _openSymbol)
external Pointer<VideoHandle> _openWindows(
  Pointer<mtmd_context> ctx,
  Pointer<Char> path,
  Pointer<Uint8> bytes,
  int length,
  Pointer<VideoParams> params,
  Pointer<Int> status,
);

@Native<_InfoNative>(assetId: _coreAsset, symbol: _infoSymbol)
external int _infoCore(Pointer<VideoHandle> video, Pointer<VideoInfo> out);

@Native<_InfoNative>(assetId: _wrapperAsset, symbol: _infoSymbol)
external int _infoWindows(Pointer<VideoHandle> video, Pointer<VideoInfo> out);

@Native<_StepNative>(assetId: _coreAsset, symbol: _stepSymbol)
external int _stepCore(Pointer<VideoHandle> video, Pointer<VideoProgress> out);

@Native<_StepNative>(assetId: _wrapperAsset, symbol: _stepSymbol)
external int _stepWindows(
  Pointer<VideoHandle> video,
  Pointer<VideoProgress> out,
);

@Native<_TakeBitmapNative>(assetId: _coreAsset, symbol: _takeBitmapSymbol)
external Pointer<mtmd_bitmap> _takeBitmapCore(
  Pointer<VideoHandle> video,
  Pointer<Int> status,
);

@Native<_TakeBitmapNative>(assetId: _wrapperAsset, symbol: _takeBitmapSymbol)
external Pointer<mtmd_bitmap> _takeBitmapWindows(
  Pointer<VideoHandle> video,
  Pointer<Int> status,
);

@Native<_CancelNative>(assetId: _coreAsset, symbol: _cancelSymbol)
external void _cancelCore(Pointer<VideoHandle> video);

@Native<_CancelNative>(assetId: _wrapperAsset, symbol: _cancelSymbol)
external void _cancelWindows(Pointer<VideoHandle> video);

@Native<_SetCancelFlagNative>(assetId: _coreAsset, symbol: _setCancelFlagSymbol)
external int _setCancelFlagCore(Pointer<VideoHandle> video, Pointer<Int8> flag);

@Native<_SetCancelFlagNative>(
  assetId: _wrapperAsset,
  symbol: _setCancelFlagSymbol,
)
external int _setCancelFlagWindows(
  Pointer<VideoHandle> video,
  Pointer<Int8> flag,
);

@Native<_LastErrorNative>(assetId: _coreAsset, symbol: _lastErrorSymbol)
external Pointer<Char> _lastErrorCore(Pointer<VideoHandle> video);

@Native<_LastErrorNative>(assetId: _wrapperAsset, symbol: _lastErrorSymbol)
external Pointer<Char> _lastErrorWindows(Pointer<VideoHandle> video);

@Native<_FreeNative>(assetId: _coreAsset, symbol: _freeSymbol)
external void _freeCore(Pointer<VideoHandle> video);

@Native<_FreeNative>(assetId: _wrapperAsset, symbol: _freeSymbol)
external void _freeWindows(Pointer<VideoHandle> video);
