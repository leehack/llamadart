@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/multimodal_chat_evidence.dart';
import 'package:test/test.dart';

class _MediaBackend
    implements
        LlamaBackend,
        BackendMultimodalSupport,
        BackendChatPromptGeneration {
  _MediaBackend({this.drop});

  final String? drop;
  bool _projector = false;
  final projectorPaths = <String>[];

  @override
  bool get supportsUrlLoading => false;
  @override
  Future<int> modelLoad(String path, ModelParams params) async => 1;
  @override
  Future<int> contextCreate(int modelHandle, ModelParams params) async => 1;
  @override
  Future<void> contextFree(int handle) async {}
  @override
  Future<void> modelFree(int handle) async {}
  @override
  Future<void> dispose() async {}
  @override
  void cancelGeneration() {}
  @override
  Future<void> setLogLevel(LlamaLogLevel level) async {}
  @override
  Future<int> getContextSize(int handle) async => 4096;
  @override
  Future<String> getBackendName() async => 'CPU';
  @override
  Future<Map<String, String>> modelMetadata(int handle) async => {};
  @override
  Future<List<int>> tokenize(
    int model,
    String text, {
    bool addSpecial = true,
  }) async => utf8.encode(text);

  @override
  Future<int?> multimodalContextCreate(int modelHandle, String path) async {
    projectorPaths.add(path);
    _projector = true;
    return projectorPaths.length;
  }

  @override
  Future<void> multimodalContextFree(int handle) async => _projector = false;
  @override
  Future<bool> supportsVision(int handle) async => _projector;
  @override
  Future<bool> supportsAudio(int handle) async => _projector;

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) => Stream.value(utf8.encode('MISSING'));

  @override
  Stream<List<int>> generateChatPrompt(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    required String mediaMarker,
    List<LlamaContentPart>? parts,
  }) async* {
    final (modality, bytes) = switch (parts?.lastOrNull) {
      LlamaImageContent(:final bytes) => ('image', bytes),
      LlamaAudioContent(:final bytes) => ('audio', bytes),
      _ => (null, null),
    };
    if (modality == null || modality == drop) {
      yield utf8.encode('MISSING');
      return;
    }
    expect(prompt, contains(multimodalChatPrompt(modality)));
    expect(prompt, contains(mediaMarker));
    if (!_projector) {
      throw LlamaUnsupportedException(
        '$modality input needs a multimodal projector on llama.cpp, and none is loaded.',
      );
    }
    final hash = sha256.convert(bytes!).toString();
    final fixture = multimodalChatHashes(
      modality,
    ).entries.singleWhere((entry) => entry.value == hash);
    yield utf8.encode(fixture.key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ValidationProfile _profile([String id = 'multimodal-chat-gemma4-cpu']) =>
    ValidationProfile.fromJson(
      jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
          as Map<String, dynamic>,
    );

Future<List<Map<String, dynamic>>> _run(
  _MediaBackend backend, {
  bool corruptAudio = false,
}) async {
  final directory = Directory.systemTemp.createTempSync('chat-media-');
  addTearDown(() => directory.deleteSync(recursive: true));
  final model = File('${directory.path}/model.gguf')..writeAsBytesSync([1]);
  final projector = File('${directory.path}/mmproj.gguf')
    ..writeAsBytesSync([2]);
  final audio = {
    for (final word in multimodalChatHashes('audio').keys)
      word: File('assets/multimodal_chat/v1/$word.wav').readAsBytesSync(),
  };
  if (corruptAudio) audio.values.first[0] ^= 1;
  final profile = _profile();
  final events = <Map<String, dynamic>>[];
  await ValidationRunner(
    profile: profile,
    engine: PublicValidationEngine(
      projector: projector.path,
      engineFactory: () => LlamaEngine(backend),
    ),
    emit: (event) async => events.add(event),
    multimodalChatAudio: audio,
  ).run(
    model.path,
    runId: 'multimodal-chat-model-free',
    environment: const {},
    preparation: {
      'verified': true,
      'sha256': profile.modelHash,
      'bytes': profile.model['bytes'],
      'projector': {
        'verified': true,
        'sha256': profile.chatProjector!['sha256'],
        'bytes': profile.chatProjector!['bytes'],
      },
    },
  );
  return events;
}

Map<String, dynamic> _record(List<Map<String, dynamic>> events, String id) =>
    events.singleWhere((e) => e['type'] == 'case' && e['case_id'] == id);

ValidationReport _report(List<Map<String, dynamic>> events) =>
    ValidationReport.parse(events.map(jsonEncode).join('\n'));

void main() {
  test('catalog 17 selects the cases only on the locked profile', () {
    final profile = _profile();
    expect(profile.caseIds, [
      'C01.load',
      'V01.image',
      'V02.audio',
      'V03.projector',
    ]);
    expect(() => profile.catalogForVersion(16), throwsFormatException);
    expect(
      () => profile.requireRunnable(web: true),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(
      () => ValidationProfile.fromJson(
        {...profile.toJson()}..remove('projector'),
      ),
      throwsFormatException,
    );
    final tool = _profile('qwen3vl-gguf-cpu');
    expect(tool.caseIds, contains('M01.tool_result_image'));
    expect(tool.caseIds, isNot(contains('V01.image')));
    expect(
      tool.catalogForVersion(16)['features'],
      isNot(contains('multimodal_chat')),
    );
    expect(
      tool.catalogForVersion(16)['fixtures'],
      isNot(contains('multimodal_chat')),
    );
  });

  test(
    'public engine routes both media types and reloads the same projector',
    () async {
      final backend = _MediaBackend();
      final events = await _run(backend);
      final cases = [for (final id in _profile().caseIds) _record(events, id)];
      expect(
        cases.map((record) => record['status']),
        everyElement('PASS'),
        reason: jsonEncode(cases),
      );
      expect(
        backend.projectorPaths,
        List.filled(3, backend.projectorPaths.first),
      );
      expect(
        _report(events).problems,
        isNot(contains(contains('Invalid multimodal chat'))),
      );
    },
  );

  for (final (modality, id) in [
    ('image', 'V01.image'),
    ('audio', 'V02.audio'),
  ]) {
    test(
      'a backend dropping $modality fails the oracle and typed refusal',
      () async {
        final events = await _run(_MediaBackend(drop: modality));
        expect(_record(events, id)['status'], 'FAIL');
        expect(_record(events, 'V03.projector')['status'], 'FAIL');
      },
    );
  }

  test('changed fixture bytes fail before submission', () async {
    final events = await _run(_MediaBackend(), corruptAudio: true);
    final audio = _record(events, 'V02.audio');
    expect(audio['status'], 'ERROR');
    expect(audio['message'], contains('fixture banana hash mismatch'));
  });

  test(
    'reporter rejects swapped media, a text guess and an untyped refusal',
    () async {
      final events = await _run(_MediaBackend());
      final image = _record(events, 'V01.image');
      image['trials'] = (image['trials'] as List).reversed.toList();
      final audio = _record(events, 'V02.audio');
      (audio['control'] as Map)['content'] = 'banana';
      final projector = _record(events, 'V03.projector');
      ((projector['refusals'] as Map)['audio'] as Map)['error_type'] =
          'StateError';
      expect(
        _report(events).problems,
        containsAll([
          'Invalid multimodal chat case evidence: V01.image',
          'Invalid multimodal chat case evidence: V02.audio',
          'Invalid multimodal chat case evidence: V03.projector',
        ]),
      );
    },
  );
}
