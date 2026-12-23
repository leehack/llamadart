part of 'llama_cpp_service.dart';

const _videoRuntimeError =
    'Video input requires the desktop video session API from llamadart-native '
    '${VideoApi.minimumNativeRelease} or later. Update the native runtime.';

const _videoProjectorError =
    'Video input requires a loaded multimodal projector with a vision encoder.';

const _videoLaunchError =
    'Video input could not launch ffmpeg or ffprobe. Check execute permissions '
    'and the app sandbox, including macOS App Sandbox.';

final class _VideoInputCancelled implements Exception {
  const _VideoInputCancelled();
}

void _checkVideoCancelled(Pointer<Int8> flag) {
  if (flag != nullptr && flag.value != 0) throw const _VideoInputCancelled();
}

LlamaUnsupportedException _missingVideoTool(String tool) =>
    LlamaUnsupportedException(
      'Video input could not find $tool on PATH. Install FFmpeg (including '
      "ffmpeg and ffprobe) and add its bin directory to the app's PATH.",
    );

extension _DesktopVideoInput on LlamaCppService {
  VideoApi _requireVideoApi(int? mmHandle) {
    final platform = switch (_abi) {
      Abi.androidArm ||
      Abi.androidArm64 ||
      Abi.androidIA32 ||
      Abi.androidX64 ||
      Abi.androidRiscv64 => 'Android',
      Abi.iosArm64 || Abi.iosX64 => 'iOS',
      _ => _operatingSystem,
    };
    if (platform != 'macos' && platform != 'linux' && platform != 'windows') {
      throw LlamaUnsupportedException(
        'Video input is unavailable on $platform. Use llama.cpp on macOS, '
        'Linux, or Windows.',
      );
    }

    final api = _videoApi;
    if (api == null || _mtmdExitTeardown == null || _mtmdBarrier == null) {
      throw LlamaUnsupportedException(_videoRuntimeError);
    }
    final mmCtx = _mtmdContexts[mmHandle];
    if (mmCtx == null) throw LlamaUnsupportedException(_videoProjectorError);
    _calls.failures.ensureUsable(mmCtx, 'This multimodal projector');
    if (!supportsVision(mmHandle!)) {
      throw LlamaUnsupportedException(_videoProjectorError);
    }

    return using((arena) {
      final support = arena<VideoSupport>();
      support.ref.structSize = sizeOf<VideoSupport>();
      final status = api.getSupport(nullptr, support);
      if (status != VideoStatus.ok.value || !support.ref.processLaunch) {
        throw LlamaUnsupportedException(
          'Video input is unavailable in this native build. Use a desktop '
          'llamadart-native runtime built with LLAMADART_VIDEO_SUBPROCESS.',
        );
      }
      if (!support.ref.ffmpegFound) throw _missingVideoTool('ffmpeg');
      if (!support.ref.ffprobeFound) throw _missingVideoTool('ffprobe');
      return api;
    });
  }

  Pointer<VideoHandle> _decodeVideo(
    Pointer<mtmd_context> projector,
    VideoApi api,
    LlamaVideoContent part,
    int index,
    Pointer<Int8> cancelToken,
  ) {
    _checkVideoCancelled(cancelToken);
    return using((arena) {
      final params = arena<VideoParams>()..ref = api.defaults();
      params.ref.cancelFlag = cancelToken;
      if (part.fps case final fps?) params.ref.fpsTarget = fps;
      if (part.maxFrames case final frames?) params.ref.maxFrames = frames;

      final status = arena<Int>();
      final path = part.path;
      if (path?.contains('\u0000') ?? false) {
        throw LlamaArgumentException(
          'LlamaVideoContent.path cannot contain a NUL character.',
          name: 'path',
        );
      }
      final bytes = path == null ? part.bytes : null;
      final Pointer<VideoHandle> session = using((input) {
        final data = bytes == null || bytes.isEmpty
            ? nullptr
            : (input<Uint8>(bytes.length)
                ..asTypedList(bytes.length).setAll(0, bytes));
        return _calls.videoOpen(
          api,
          projector,
          path?.toNativeUtf8(allocator: input).cast() ?? nullptr,
          data,
          bytes?.length ?? 0,
          params,
          status,
        );
      });
      if (session == nullptr) {
        _throwVideoError(
          status.value,
          index,
          params.ref,
          cancelToken: cancelToken,
        );
      }

      var completed = false;
      try {
        final info = arena<VideoInfo>();
        info.ref.structSize = sizeOf<VideoInfo>();
        final infoStatus = _calls.videoInfo(api, session, info);
        final progress = arena<VideoProgress>();
        progress.ref.structSize = sizeOf<VideoProgress>();
        int stepStatus;
        do {
          stepStatus = _calls.videoStep(api, session, progress);
        } while (stepStatus == VideoStatus.ok.value);
        if (stepStatus != VideoStatus.end.value) {
          _throwVideoError(
            stepStatus,
            index,
            params.ref,
            cancelToken: cancelToken,
            info: infoStatus == VideoStatus.ok.value ? info.ref : null,
            progress: progress.ref,
            hasFpsOverride: part.fps != null,
          );
        }
        completed = true;
        return session;
      } finally {
        if (!completed) _calls.videoFree(api, session);
      }
    });
  }

  Pointer<mtmd_bitmap> _takeVideoBitmap(
    VideoApi api,
    Pointer<VideoHandle> session,
    Pointer<mtmd_context> projector,
    int index,
    Pointer<Int8> cancelToken,
  ) => using((arena) {
    _checkVideoCancelled(cancelToken);
    final status = arena<Int>();
    final bitmap = _calls.videoTakeBitmap(api, session, projector, status);
    if (bitmap == nullptr) {
      throw LlamaInferenceException(
        'Could not prepare video part $index for tokenization '
        '(native status ${status.value}).',
      );
    }
    try {
      final Pointer<NativeFinalizerFunction>? freeAddress =
          _mtmdPrimarySymbolsUnavailable
          ? _resolveMtmdFallbackApi()?.library?.lookup('mtmd_bitmap_free')
          : Native.addressOf<
                  NativeFunction<Void Function(Pointer<mtmd_bitmap>)>
                >(mtmd_bitmap_free)
                .cast();
      if (freeAddress != null) {
        IsolateShutdownReleases.current.hold(
          ShutdownStage.videoBitmap,
          freeAddress,
          bitmap,
        );
      }
    } catch (_) {
      _mtmdBitmapFree(bitmap);
      rethrow;
    }
    return bitmap;
  });
}

Never _throwVideoError(
  int status,
  int index,
  VideoParams params, {
  required Pointer<Int8> cancelToken,
  VideoInfo? info,
  VideoProgress? progress,
  bool hasFpsOverride = false,
}) {
  _checkVideoCancelled(cancelToken);
  final reason = switch (VideoStatus.fromValue(status)) {
    VideoStatus.cancelled => throw const _VideoInputCancelled(),
    VideoStatus.unsupported => throw LlamaUnsupportedException(
      _videoProjectorError,
    ),
    VideoStatus.ffmpegNotFound => throw _missingVideoTool('ffmpeg'),
    VideoStatus.ffprobeNotFound => throw _missingVideoTool('ffprobe'),
    VideoStatus.launchFailed => throw LlamaUnsupportedException(
      _videoLaunchError,
    ),
    VideoStatus.invalidArgument =>
      'Provide a readable regular video file or '
          'nonempty encoded video bytes.',
    VideoStatus.notVideo => 'No usable video stream was found.',
    VideoStatus.decodeFailed when progress?.frames == 0 =>
      'FFmpeg returned no complete video frames. '
          '${hasFpsOverride ? 'Try increasing fps or omit it to use the default. ' : ''}'
          'Check that FFmpeg can decode the clip.',
    VideoStatus.decodeFailed => 'FFmpeg returned an incomplete video stream.',
    VideoStatus.stalled =>
      'FFmpeg made no progress for '
          '${params.stallTimeoutMs ~/ 1000} seconds.',
    VideoStatus.limitExceeded => _videoLimitMessage(params, info, progress),
    _ => 'Native video session failed (status $status).',
  };
  throw LlamaInferenceException('Could not decode video part $index. $reason');
}

String _videoLimitMessage(
  VideoParams params,
  VideoInfo? info,
  VideoProgress? progress,
) {
  final atFrameLimit = progress?.frames == params.maxFrames;
  final estimate = info == null
      ? ''
      : ' Selected video is ${info.width}×${info.height} at '
            '${info.fps.toStringAsFixed(2)} fps'
            '${info.frameCount < 0 ? '' : ', estimated ${info.frameCount} frames'}.';
  final retained = progress == null
      ? ''
      : ' Retained ${progress.frames} frames and ${progress.decodedBytes} '
            'decoded bytes before the next item exceeded the limit.';
  final byteLimit =
      '${params.maxDecodedBytes ~/ (1 << 20)} MiB decoded-data limit';
  final limit = progress == null || atFrameLimit
      ? 'The video exceeded the ${params.maxFrames}-frame or $byteLimit.'
      : 'The $byteLimit was exceeded.';
  final adjustment = info == null
      ? null
      : _suggestVideoAdjustment(params, info);
  return '$limit$estimate$retained'
      '${adjustment == null ? ' Trim the clip or reduce its resolution.' : ' $adjustment'}'
      '${atFrameLimit ? ' Increase maxFrames if the byte budget permits.' : ''}';
}

String? _suggestVideoAdjustment(VideoParams params, VideoInfo info) {
  if (info.width == 0 ||
      info.height == 0 ||
      info.frameCount < 1 ||
      !info.fps.isFinite ||
      info.fps <= 0) {
    return null;
  }
  final rgbFrames = params.maxDecodedBytes ~/ 3 ~/ info.width ~/ info.height;
  final budgetFrames = math.min(params.maxFrames, rgbFrames);
  if (budgetFrames < 2 || info.frameCount <= budgetFrames) return null;

  // Leave a frame for rounding in the upstream stream estimates.
  final targetFrames = budgetFrames - 1;
  final seconds = (targetFrames / info.fps * 10).floor() / 10;
  final fps = (targetFrames / info.frameCount * info.fps * 10).floor() / 10;
  final trim = seconds > 0
      ? 'Trim to about ${seconds.toStringAsFixed(1)} seconds at '
            '${info.fps.toStringAsFixed(2)} fps'
      : 'Trim the clip';
  final sample = fps > 0
      ? ', or try fps: ${fps.toStringAsFixed(1)} if the model honors it'
      : '';
  return '$trim$sample. These estimates are for RGB frames. '
      'A soundtrack also uses the decoded-data budget.';
}
