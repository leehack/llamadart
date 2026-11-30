import 'dart:async';

// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio/src/widgets/tool_availability_notice_card.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

const _unavailable = StudioToolAvailabilityNotice(
  toolName: 'rip_grep_packages',
  reason:
      'This model cannot safely use this tool. Choose another model to use it.',
);
const _restricted = StudioToolAvailabilityNotice(
  toolName: 'analyze_files',
  reason: 'This model can use a limited set of inputs. Other inputs remain unavailable.',
  isUnavailable: false,
);

Finder _findFallbackNotice() => find.textContaining(
  'This reply fell back to plain decoding because MTP could not start.',
);

void main() {
  for (final workspace in [StudioWorkspace.chat, StudioWorkspace.coding]) {
    for (final width in [420.0, 1440.0]) {
      testWidgets('${workspace.name} shows per-tool limits at width $width', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(Size(width, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final inference = _AvailabilityInference();
        final deps = await buildTestDeps(inferencePort: inference);
        addTearDown(deps.dispose);
        await deps.shellController.selectWorkspace(workspace);
        await tester.pumpWidget(_app(deps, workspace));
        await tester.pumpAndSettle();
        expect(find.byType(ToolAvailabilityNoticeCard), findsNothing);

        if (workspace == StudioWorkspace.chat) {
          await deps.chatController.sendMessage('Find the relevant code');
        } else {
          await deps.codingController.sendCodingPrompt(
            'Find the relevant code',
          );
        }
        await tester.pumpAndSettle();
        final card = find.byKey(const Key('tool_availability_notice_card'));
        await tester.ensureVisible(card);
        await tester.pumpAndSettle();
        expect(card, findsOneWidget);
        expect(
          find.text('1 unavailable · 1 with limited inputs'),
          findsOneWidget,
        );
        expect(find.text('rip_grep_packages · Unavailable'), findsOneWidget);
        expect(find.text('analyze_files · Limited inputs'), findsOneWidget);
        expect(find.text(_unavailable.reason), findsOneWidget);
        expect(find.text(_restricted.reason), findsOneWidget);
        final messages = workspace == StudioWorkspace.chat
            ? deps.chatController.state.activeConversation!.activeBranch
            : deps.codingController.state.messages;
        expect(
          messages
              .where((message) => message.role == StudioRole.assistant)
              .map((message) => message.text),
          ['I can continue using the compatible tools.'],
        );
        expect(
          messages.any((message) => message.text.contains(_unavailable.reason)),
          isFalse,
        );

        final chooseModel = find.byKey(
          const Key('tool_availability_choose_model'),
        );
        await tester.ensureVisible(chooseModel);
        await tester.pumpAndSettle();
        await tester.tap(chooseModel);
        await tester.pumpAndSettle();
        expect(
          deps.shellController.state.activeWorkspace,
          StudioWorkspace.models,
        );

        inference.emitNotices = false;
        if (workspace == StudioWorkspace.chat) {
          await deps.chatController.sendMessage('Continue');
        } else {
          await deps.codingController.sendCodingPrompt('Continue');
        }
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('tool_availability_notice_card')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final workspace in [StudioWorkspace.chat, StudioWorkspace.coding]) {
    testWidgets('${workspace.name} shows the fallback on the affected reply', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1050, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final inference = _SpeculativeInference();
      final kv = InMemoryKeyValueStore();
      final deps = await buildTestDeps(
        inferencePort: inference,
        keyValueStore: kv,
      );
      addTearDown(deps.dispose);
      await deps.shellController.selectWorkspace(workspace);
      await tester.pumpWidget(_app(deps, workspace));
      await tester.pumpAndSettle();

      final send = workspace == StudioWorkspace.chat
          ? deps.chatController.sendMessage
          : deps.codingController.sendCodingPrompt;
      await send('First question');
      await tester.pumpAndSettle();
      final notice = _findFallbackNotice();
      expect(notice, findsOneWidget);
      expect(
        find.textContaining('A compatible external drafter is required.'),
        findsOneWidget,
      );

      if (workspace == StudioWorkspace.chat) {
        final active = deps.chatController.state.activeConversation!;
        final saved = (await KeyValueConversationStore(kv).loadAll())
            .singleWhere((conversation) => conversation.id == active.id);
        expect(
          saved.activeBranch.last.speculativeFallbackNotice,
          (tester.widget<Text>(notice)).data,
        );
        expect(saved.activeBranch.last.text, 'Reply to: First question');
      }

      inference.fallback = false;
      await send('Second question');
      await tester.pumpAndSettle();
      expect(notice, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Notebook shows the fallback only on the affected answer', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1360, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final inference = _SpeculativeInference();
    final deps = await buildTestDeps(inferencePort: inference);
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nav_workspace_notes')));
    await tester.pumpAndSettle();
    final ask = find.text('Ask notebook');
    final scrollable = find
        .descendant(
          of: find.byKey(const Key('notebook_workspace_scroll')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(ask, 200, scrollable: scrollable);
    await tester.pumpAndSettle();
    await tester.tap(ask);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('vault_search_input')), findsOneWidget);

    await deps.notebookController.askNotebook('First question');
    await tester.pumpAndSettle();
    final state = deps.notebookController.state;
    expect(state.errorMessage, isNull);
    expect(state.notebookAnswerText, contains('Reply to:'));
    expect(state.speculativeFallbackNotice, contains('MTP could not start'));
    final answer = find.byKey(const Key('notebook_answer_card'));
    await tester.scrollUntilVisible(answer, 160, scrollable: scrollable);
    await tester.pumpAndSettle();
    final notice = find.descendant(of: answer, matching: _findFallbackNotice());
    expect(notice, findsOneWidget);

    inference.fallback = false;
    await deps.notebookController.askNotebook('Second question');
    await tester.pumpAndSettle();
    expect(answer, findsOneWidget);
    expect(notice, findsNothing);
  });

  testWidgets('Notebook empty answer omits the fallback notice', (
    tester,
  ) async {
    final deps = await buildTestDeps(
      inferencePort: _SpeculativeInference()
        ..pendingReply = (Completer<void>()..complete()),
    );
    addTearDown(deps.dispose);

    await deps.notebookController.askNotebook('Question');

    final state = deps.notebookController.state;
    expect(state.errorMessage, isNull);
    expect(state.notebookAnswerText, isEmpty);
    expect(state.speculativeFallbackNotice, isEmpty);
  });

  testWidgets(
    'Coding error reply without partial text omits the fallback notice',
    (tester) async {
      final deps = await buildTestDeps(
        inferencePort: _SpeculativeInference()..failAfterFallback = true,
      );
      addTearDown(deps.dispose);
      await deps.shellController.selectWorkspace(StudioWorkspace.coding);
      await tester.pumpWidget(_app(deps, StudioWorkspace.coding));
      await tester.pumpAndSettle();

      await deps.codingController.sendCodingPrompt('Question');
      await tester.pumpAndSettle();

      final reply = deps.codingController.state.messages.last;
      expect(reply.role, StudioRole.assistant);
      expect(reply.isError, isTrue);
      expect(reply.text, contains('Retry failed'));
      expect(reply.speculativeFallbackNotice, isNull);
      expect(_findFallbackNotice(), findsNothing);
    },
  );

  testWidgets('Chat error reply omits the fallback notice', (tester) async {
    final deps = await buildTestDeps(
      inferencePort: _SpeculativeInference()..failAfterFallback = true,
    );
    addTearDown(deps.dispose);
    await tester.pumpWidget(_app(deps, StudioWorkspace.chat));
    await tester.pumpAndSettle();

    await deps.chatController.sendMessage('Question');
    await tester.pumpAndSettle();
    final reply =
        deps.chatController.state.activeConversation!.activeBranch.last;
    expect(reply.isError, isTrue);
    expect(reply.speculativeFallbackNotice, isNull);
    expect(_findFallbackNotice(), findsNothing);
  });

  for (final workspace in [StudioWorkspace.chat, StudioWorkspace.coding]) {
    testWidgets(
      '${workspace.name} stopped before output omits the fallback notice',
      (tester) async {
        final inference = _SpeculativeInference()
          ..pendingReply = Completer<void>();
        addTearDown(inference.cancelGeneration);
        final deps = await buildTestDeps(inferencePort: inference);
        addTearDown(deps.dispose);
        await deps.shellController.selectWorkspace(workspace);
        await tester.pumpWidget(_app(deps, workspace));
        await tester.pumpAndSettle();

        final turn = workspace == StudioWorkspace.chat
            ? deps.chatController.sendMessage('Question')
            : deps.codingController.sendCodingPrompt('Question');
        await tester.pump();
        if (workspace == StudioWorkspace.chat) {
          deps.chatController.stopGeneration();
        } else {
          deps.codingController.cancelGeneration();
        }
        await turn;
        await tester.pumpAndSettle();

        final messages = workspace == StudioWorkspace.chat
            ? deps.chatController.state.activeConversation!.activeBranch
            : deps.codingController.state.messages;
        expect(messages.last.role, StudioRole.assistant);
        expect(messages.last.text, isEmpty);
        expect(messages.last.speculativeFallbackNotice, isNull);
        expect(_findFallbackNotice(), findsNothing);
      },
    );
  }

  testWidgets('long tool names and reasons remain usable with large text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 460));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var selectedModel = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: StudioTheme.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.8)),
          child: child!,
        ),
        home: Scaffold(
          body: ListView(
            children: [
              ToolAvailabilityNoticeCard(
                notices: [
                  StudioToolAvailabilityNotice(
                    toolName: 'dart_flutter_workspace_rip_grep_packages_with_a_long_exposed_name',
                    reason: List.filled(12, _unavailable.reason).join(' '),
                  ),
                ],
                onChooseModel: () => selectedModel = true,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final chooseModel = find.byKey(const Key('tool_availability_choose_model'));
    await tester.ensureVisible(chooseModel);
    await tester.pumpAndSettle();
    await tester.tap(chooseModel);
    expect(selectedModel, isTrue);
    expect(tester.takeException(), isNull);
  });
}

Widget _app(StudioDependencies deps, StudioWorkspace workspace) => StudioScope(
  deps: deps,
  child: MaterialApp(
    theme: StudioTheme.dark(),
    home: Scaffold(
      body: workspace == StudioWorkspace.chat
          ? const ChatWorkspaceView()
          : const CodingWorkspaceView(),
    ),
  ),
);

class _AvailabilityInference extends FakeInferencePort {
  bool emitNotices = true;

  @override
  Stream<StudioTurnEvent> streamTurn(StudioTurnRequest request) =>
      Stream.fromIterable([
        if (emitNotices)
          const StudioToolAvailabilityEvent([_unavailable, _restricted]),
        const StudioTextDeltaEvent(
          'I can continue using the compatible tools.',
        ),
        const StudioTurnCompletedEvent(
          StudioTurnResult(
            text: 'I can continue using the compatible tools.',
            metrics: StudioTurnMetrics(
              generatedTokens: 8,
              elapsedMs: 1,
              decodeElapsedMs: 1,
            ),
          ),
        ),
      ]);
}

class _SpeculativeInference extends FakeInferencePort {
  bool fallback = true;
  bool failAfterFallback = false;
  Completer<void>? pendingReply;

  @override
  void cancelGeneration() {
    final pending = pendingReply;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  @override
  Stream<StudioTurnEvent> streamTurn(StudioTurnRequest request) async* {
    if (fallback) {
      yield const StudioSpeculativeFallbackEvent(
        StudioSpeculativeMode.mtp,
        hint: 'A compatible external drafter is required.',
      );
    }
    if (failAfterFallback) throw StateError('Retry failed');
    if (pendingReply case final pending?) {
      await pending.future;
      yield const StudioTurnCompletedEvent(
        StudioTurnResult(
          text: '',
          metrics: StudioTurnMetrics(
            generatedTokens: 0,
            elapsedMs: 1,
            decodeElapsedMs: 0,
          ),
        ),
      );
      return;
    }
    yield* super.streamTurn(request);
  }
}
