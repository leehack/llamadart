import 'case_catalog.dart';

String _videoAnswer(Object? value) => value is String
    ? value.trim().toLowerCase().replaceFirst(RegExp(r'[.!]$'), '')
    : '';

bool _completedVideoAnswer(Object? trial, String expected) =>
    trial is Map &&
    trial['stream_completed'] == true &&
    trial['completion_order_valid'] == true &&
    _videoAnswer(trial['content']) == expected;

bool validDesktopVideoEvidence(String id, Map event, Object? hostAbi) {
  if (!desktopVideoHosts.contains(hostAbi) ||
      event['clip_sha256'] != desktopVideoFixture['sha256'] ||
      event['supports_video'] != true) {
    return false;
  }
  if (id == 'Y01.video_parity') {
    final file = event['file'];
    final bytes = event['bytes'];
    final control = event['control'];
    final answer = desktopVideoFixture['answer'] as String;
    return file is Map &&
        bytes is Map &&
        control is Map &&
        file['source'] == 'file' &&
        bytes['source'] == 'bytes' &&
        file['fps'] == desktopVideoFixture['low_fps'] &&
        bytes['fps'] == desktopVideoFixture['low_fps'] &&
        file['prompt_tokens'] is int &&
        control['prompt_tokens'] is int &&
        (control['prompt_tokens'] as int) > 0 &&
        (file['prompt_tokens'] as int) > (control['prompt_tokens'] as int) &&
        file['prompt_tokens'] == bytes['prompt_tokens'] &&
        _completedVideoAnswer(file, answer) &&
        _completedVideoAnswer(bytes, answer) &&
        (file['content'] as String).trim() ==
            (bytes['content'] as String).trim() &&
        _completedVideoAnswer(
          control,
          desktopVideoFixture['no_media_answer'] as String,
        );
  }
  final control = event['control'];
  final low = event['low'];
  final high = event['high'];
  final limit = event['limit'];
  final maxFrames = desktopVideoFixture['max_frames'];
  return id == 'Y02.video_sampling' &&
      low is Map &&
      high is Map &&
      limit is Map &&
      low['fps'] == desktopVideoFixture['low_fps'] &&
      high['fps'] == desktopVideoFixture['high_fps'] &&
      control is Map &&
      control['prompt_tokens'] is int &&
      (control['prompt_tokens'] as int) > 0 &&
      _matchesVideoTokenBudget(low, control, 'low_extra_prompt_tokens') &&
      _matchesVideoTokenBudget(high, control, 'high_extra_prompt_tokens') &&
      _completedVideoAnswer(high, desktopVideoFixture['answer'] as String) &&
      limit['fps'] == high['fps'] &&
      limit['max_frames'] == maxFrames &&
      limit['error_type'] == 'LlamaInferenceException' &&
      limit['message'] is String &&
      (limit['message'] as String).contains('exceeded the $maxFrames-frame');
}

bool _matchesVideoTokenBudget(Map sample, Map control, String budget) {
  final tokens = sample['prompt_tokens'];
  final expected =
      (control['prompt_tokens'] as int) + (desktopVideoFixture[budget] as int);
  return tokens is int &&
      (tokens - expected).abs() <=
          (desktopVideoFixture['prompt_token_tolerance'] as int);
}
