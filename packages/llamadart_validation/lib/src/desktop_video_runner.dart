part of 'runner.dart';

extension _DesktopVideoValidation on ValidationRunner {
  Future<Map<String, dynamic>> _desktopVideoCase(String id) async {
    final hostAbi = _structuredEnvironment['host_abi'];
    if (engine.isWeb || !desktopVideoHosts.contains(hostAbi)) {
      return {
        'status': 'UNSUPPORTED',
        'reason': 'The video profile requires a supported desktop ABI.',
      };
    }
    final adapter = engine;
    final clip = desktopVideoClip;
    if (adapter is! PublicValidationEngine || clip == null) {
      throw StateError('The desktop video profile needs the bundled clip.');
    }
    final digest = sha256.convert(clip.bytes).toString();
    if (digest != desktopVideoFixture['sha256']) {
      throw StateError('Desktop video clip checksum mismatch.');
    }
    final evidence = <String, dynamic>{'clip_sha256': digest};
    _partialCaseEvidence = evidence;
    evidence['supports_video'] = await _checked(() => adapter.supportsVideo);
    final lowFps = desktopVideoFixture['low_fps'] as double;
    final highFps = desktopVideoFixture['high_fps'] as double;
    final maxFrames = desktopVideoFixture['max_frames'] as int;

    List<LlamaChatMessage> request([LlamaVideoContent? video]) => [
      LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [
          ?video,
          LlamaTextContent(desktopVideoFixture['prompt'] as String),
        ],
      ),
    ];

    Future<void> runTrial(String key, [LlamaVideoContent? video]) async {
      _operationPhase = 'desktop_video.$key';
      final messages = request(video);
      final trial = <String, dynamic>{
        if (video != null) ...{
          'source': video.path != null ? 'file' : 'bytes',
          'fps': video.fps,
        },
      };
      evidence[key] = trial;
      trial['prompt_tokens'] = await _checked(
        () => adapter.videoPromptTokenCount(messages),
      );
      if (id != 'Y01.video_parity' && key != 'high') return;
      final output = await _checked(
        () => adapter.generate(
          desktopVideoFixture['prompt'] as String,
          profile,
          history: messages,
        ),
      );
      for (final key in [
        'content',
        'stream_completed',
        'completion_order_valid',
      ]) {
        trial[key] = output[key];
      }
    }

    if (id == 'Y01.video_parity') {
      await runTrial('control');
      await runTrial('file', LlamaVideoContent(path: clip.path, fps: lowFps));
      await runTrial(
        'bytes',
        LlamaVideoContent(bytes: clip.bytes, fps: lowFps),
      );
    } else {
      await runTrial('control');
      await runTrial('low', LlamaVideoContent(path: clip.path, fps: lowFps));
      await runTrial('high', LlamaVideoContent(path: clip.path, fps: highFps));
      _operationPhase = 'desktop_video.frame_limit';
      final capped = LlamaVideoContent(
        path: clip.path,
        fps: highFps,
        maxFrames: maxFrames,
      );
      final limit = <String, dynamic>{
        'fps': capped.fps,
        'max_frames': capped.maxFrames,
      };
      evidence['limit'] = limit;
      try {
        limit['prompt_tokens'] = await _checked(
          () => adapter.videoPromptTokenCount(request(capped)),
        );
      } on LlamaInferenceException catch (error) {
        limit['error_type'] = 'LlamaInferenceException';
        limit['message'] = redactDiagnostic(error.message);
      }
    }
    return {
      ...evidence,
      'status': validDesktopVideoEvidence(id, evidence, hostAbi)
          ? 'PASS'
          : 'FAIL',
    };
  }
}
