@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:test/test.dart';

class _VideoEngine extends PublicValidationEngine {
  final counted = <LlamaVideoContent?>[];
  final generated = <LlamaVideoContent?>[];

  @override
  Future<void> load(String location, ValidationProfile profile) async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<Map<String, dynamic>> diagnostics() async => {'backend_name': 'CPU'};

  @override
  Future<bool> get supportsVideo async => true;

  @override
  Future<int?> videoPromptTokenCount(List<LlamaChatMessage> messages) async {
    final video = messages.single.parts
        .whereType<LlamaVideoContent>()
        .firstOrNull;
    counted.add(video);
    if (video?.maxFrames == 1) {
      throw LlamaInferenceException('The video exceeded the 1-frame limit.');
    }
    return switch (video?.fps) {
      1 => 203,
      4 => 719,
      null => 20,
      _ => throw StateError('Unexpected sampling rate'),
    };
  }

  @override
  Future<Map<String, dynamic>> generate(
    String prompt,
    ValidationProfile profile, {
    bool raw = false,
    int? maxTokens,
    int? streamBatchTokens,
    int? streamBatchBytes,
    bool cancelAfterFirst = false,
    bool cancelOnListen = false,
    int? cancelAfterMs,
    List<LlamaChatMessage>? history,
    List<String>? stopSequences,
    bool? enableThinking,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    String? grammar,
  }) async {
    final video = history!.single.parts
        .whereType<LlamaVideoContent>()
        .firstOrNull;
    generated.add(video);
    return {
      'content': video == null ? 'MISSING' : 'Green',
      'stream_completed': true,
      'completion_order_valid': true,
    };
  }
}

ValidationProfile _profile([String id = 'video-gemma4-cpu']) =>
    ValidationProfile.fromJson(
      jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
          as Map<String, dynamic>,
    );

Future<List<Map<String, dynamic>>> _run(
  _VideoEngine engine,
  String host, {
  bool corrupt = false,
}) async {
  final clip = File('assets/desktop_video/v2/red-green.mp4');
  final bytes = clip.readAsBytesSync();
  if (corrupt) bytes[0] ^= 1;
  final profile = _profile();
  final events = <Map<String, dynamic>>[];
  await ValidationRunner(
    profile: profile,
    engine: engine,
    desktopVideoClip: (path: clip.path, bytes: bytes),
    emit: (event) async => events.add(event),
  ).run(
    'model.gguf',
    runId: 'desktop-video-model-free',
    environment: {'host_abi': host},
    preparation: const {},
  );
  return events;
}

Map<String, dynamic> _case(List<Map<String, dynamic>> events, String id) =>
    events.singleWhere(
      (event) => event['case_id'] == id && event['type'] == 'case',
    );

ValidationReport _report(List<Map<String, dynamic>> events) =>
    ValidationReport.parse(events.map(jsonEncode).join('\n'));

void main() {
  test('only the locked video profile selects desktop video cases', () {
    final profile = _profile();
    expect(profile.caseIds, [
      'C01.load',
      'Y01.video_parity',
      'Y02.video_sampling',
    ]);
    expect(() => profile.catalogForVersion(30), throwsFormatException);
    expect(
      _profile('multimodal-chat-gemma4-cpu').caseIds,
      isNot(contains('Y01.video_parity')),
    );
    final historic = _profile(
      'multimodal-chat-gemma4-cpu',
    ).catalogForVersion(30);
    expect(historic['features'], isNot(contains('desktop_video')));
    expect(historic['fixtures'], isNot(contains('desktop_video')));
    expect(
      () => profile.requireRunnable(web: true),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  for (final host in [
    'macos_arm64',
    'linux_arm64',
    'linux_x64',
    'windows_x64',
  ]) {
    test(
      '$host selects both cases and sends the intended video parts',
      () async {
        final engine = _VideoEngine();
        final events = await _run(engine, host);
        expect(_report(events).assertionsPassed, isTrue);
        expect(engine.counted.map((video) => video?.fps), [
          null,
          1,
          1,
          null,
          1,
          4,
          4,
        ]);
        expect(engine.counted.last?.maxFrames, 1);
        expect(engine.generated.map((video) => video?.path != null), [
          false,
          true,
          false,
          true,
        ]);
        expect(engine.generated[2]?.bytes, isNotEmpty);
        expect(engine.generated.last?.fps, 4);
        expect(jsonEncode(events), isNot(contains('assets/desktop_video')));
      },
    );
  }

  for (final host in [
    'android_arm64',
    'ios_arm64',
    'web',
    'windows_arm64',
    'macos_x64',
  ]) {
    test('$host remains unsupported', () async {
      final engine = _VideoEngine();
      final events = await _run(engine, host);
      final report = _report(events);
      expect(_case(events, 'Y01.video_parity')['status'], 'UNSUPPORTED');
      expect(_case(events, 'Y02.video_sampling')['status'], 'UNSUPPORTED');
      expect(report.qualified, isFalse);
      expect(
        report.qualificationGaps,
        contains('unsupported_case_unqualified'),
      );
      expect(engine.generated, isEmpty);
    });
  }

  test('a corrupt clip is rejected before media dispatch', () async {
    final engine = _VideoEngine();
    final events = await _run(engine, 'macos_arm64', corrupt: true);
    expect(_case(events, 'Y01.video_parity')['status'], 'ERROR');
    expect(
      _case(events, 'Y01.video_parity')['message'],
      contains('checksum mismatch'),
    );
    expect(engine.counted, isEmpty);
  });

  test(
    'report rechecks parity, visual evidence and sampling controls',
    () async {
      final events = await _run(_VideoEngine(), 'linux_x64');
      for (final (field, value) in [
        ('supports_video', false),
        ('clip_sha256', '0' * 64),
      ]) {
        final changed = (jsonDecode(jsonEncode(events)) as List)
            .cast<Map<String, dynamic>>();
        _case(changed, 'Y01.video_parity')[field] = value;
        expect(
          _report(changed).problems,
          contains('Invalid desktop video case evidence: Y01.video_parity'),
        );
      }
      final textBudget = (jsonDecode(jsonEncode(events)) as List)
          .cast<Map<String, dynamic>>();
      final parity = _case(textBudget, 'Y01.video_parity');
      (parity['control'] as Map)['prompt_tokens'] =
          (parity['file'] as Map)['prompt_tokens'];
      expect(
        _report(textBudget).problems,
        contains('Invalid desktop video case evidence: Y01.video_parity'),
      );
      for (final (id, trial, field, value) in [
        ('Y01.video_parity', 'bytes', 'prompt_tokens', 199),
        ('Y01.video_parity', 'control', 'content', 'Red'),
        ('Y01.video_parity', 'file', 'content', 'Blue'),
        ('Y01.video_parity', 'file', 'stream_completed', false),
        ('Y01.video_parity', 'bytes', 'source', 'file'),
        ('Y02.video_sampling', 'high', 'prompt_tokens', 375),
        ('Y02.video_sampling', 'high', 'prompt_tokens', 722),
        ('Y02.video_sampling', 'low', 'prompt_tokens', 206),
        ('Y02.video_sampling', 'high', 'content', 'Blue'),
        ('Y02.video_sampling', 'limit', 'error_type', null),
        (
          'Y02.video_sampling',
          'limit',
          'message',
          'Unrelated video decode error',
        ),
      ]) {
        final changed = (jsonDecode(jsonEncode(events)) as List)
            .cast<Map<String, dynamic>>();
        (_case(changed, id)[trial] as Map)[field] = value;
        final report = _report(changed);
        expect(
          report.problems,
          contains('Invalid desktop video case evidence: $id'),
        );
        expect(report.qualified, isFalse);
      }
    },
  );
}
