import 'dart:async';
import 'dart:io';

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
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('studio_reveal_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<(ChatWorkspaceController, StudioShellController)> buildChat(
    StudioInferencePort inference,
  ) async {
    final kv = InMemoryKeyValueStore();
    final shell = StudioShellController(keyValueStore: kv);
    await shell.initialize();
    final chat = ChatWorkspaceController(
      conversationStore: createDefaultConversationStore(
        fallbackKeyValueStore: kv,
        directoryPath: tempDir.path,
      ),
      inferencePort: inference,
      shellController: shell,
    );
    await chat.initialize();
    return (chat, shell);
  }

  test(
    'a multi-token delta is revealed in steps, then committed whole',
    () async {
      final reply = 'The dragon circled the valley twice. ' * 4;
      final inference = _GatedInference(reply);
      final (chat, shell) = await buildChat(inference);
      final shown = <String>[];
      final revealed = Completer<void>();
      final sub = chat.activeStreamStore.stream.listen((s) {
        if (s.text.isEmpty) return;
        shown.add(s.text);
        if (s.text == reply && !revealed.isCompleted) revealed.complete();
      });

      final send = chat.sendMessage('Tell me a story.');
      await revealed.future.timeout(const Duration(seconds: 10));

      expect(shown.first.length, lessThan(reply.length ~/ 2));
      expect(shown.length, greaterThan(3));
      expect(shown.every(reply.startsWith), isTrue);

      inference.finish.complete();
      await send;
      await sub.cancel();
      expect(chat.state.activeConversation!.activeBranch.last.text, reply);
      await chat.dispose();
      await shell.dispose();
    },
  );

  test('a turn that ends mid-reveal commits the whole reply', () async {
    final reply = 'The dragon circled the valley twice. ' * 4;
    final inference = _GatedInference(reply)..finish.complete();
    final (chat, shell) = await buildChat(inference);

    await chat.sendMessage('Tell me a story.');

    expect(chat.state.activeConversation!.activeBranch.last.text, reply);
    expect(chat.activeStreamStore.state.isGenerating, isFalse);
    await chat.dispose();
    await shell.dispose();
  });
}
