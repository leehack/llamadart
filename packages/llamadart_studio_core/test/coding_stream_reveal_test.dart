import 'dart:async';

import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

class _GatedInference extends FakeInferencePort {
  _GatedInference(this.reply);

  final String reply;
  final Completer<void> finish = Completer<void>();

  @override
  Stream<StudioTurnEvent> streamTurn(StudioTurnRequest request) async* {
    yield StudioTextDeltaEvent(reply);
    await finish.future;
    yield StudioTurnCompletedEvent(
      StudioTurnResult(
        text: reply,
        metrics: const StudioTurnMetrics(
          generatedTokens: 30,
          elapsedMs: 10,
          decodeElapsedMs: 10,
        ),
      ),
    );
  }
}

void main() {
  final reply = 'The dragon circled the valley twice. ' * 4;

  Future<(CodingWorkspaceController, _GatedInference)> buildCoding() async {
    final kv = InMemoryKeyValueStore();
    final shell = StudioShellController(keyValueStore: kv);
    await shell.initialize();
    final mcp = McpManager(keyValueStore: kv);
    await mcp.initialize();
    final skills = SkillRegistry(keyValueStore: kv);
    await skills.initialize();
    final inference = _GatedInference(reply);
    final coding = CodingWorkspaceController(
      inferencePort: inference,
      shellController: shell,
      keyValueStore: kv,
      mcpManager: mcp,
      skillRegistry: skills,
      autoConnectWorkspaceMcp: false,
    );
    await coding.initialize(autoDetectDefaultRoot: false);
    addTearDown(() async {
      if (!inference.finish.isCompleted) inference.finish.complete();
      await coding.dispose();
      await skills.dispose();
      await mcp.dispose();
      await shell.dispose();
    });
    return (coding, inference);
  }

  test(
    'a multi-token delta is revealed in steps, then committed whole',
    () async {
      final (coding, inference) = await buildCoding();
      final shown = <String>[];
      final revealed = Completer<void>();
      final sub = coding.activeStreamStore.stream.listen((s) {
        if (s.text.isEmpty) return;
        shown.add(s.text);
        if (s.text == reply && !revealed.isCompleted) revealed.complete();
      });

      final send = coding.sendCodingPrompt('Tell me a story.');
      await revealed.future.timeout(const Duration(seconds: 10));

      expect(shown.first.length, lessThan(reply.length ~/ 2));
      expect(shown.length, greaterThan(3));
      expect(shown.every(reply.startsWith), isTrue);

      inference.finish.complete();
      await send;
      await sub.cancel();
      expect(coding.state.messages.last.text, reply);
    },
  );

  test('a turn that ends mid-reveal commits the whole reply', () async {
    final (coding, inference) = await buildCoding();
    inference.finish.complete();

    await coding.sendCodingPrompt('Tell me a story.');

    expect(coding.state.messages.last.text, reply);
    expect(coding.activeStreamStore.state.isGenerating, isFalse);
  });
}
