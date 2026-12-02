import 'dart:ui' as ui;

// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

class _UnavailableStorage extends EmptyCacheStoragePort {
  _UnavailableStorage({this.cachedModelId});

  final String? cachedModelId;
  final userDownloads = <String>[];

  @override
  Future<bool> isCached(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
  }) async => descriptor.id == cachedModelId;

  @override
  Future<ResolvedModelAssets> ensureDownloaded(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
    String? bearerToken,
    bool userInitiated = false,
  }) async {
    if (userInitiated) userDownloads.add(descriptor.id);
    throw LlamaUnsupportedException('Runtime unavailable on this host.');
  }
}

void main() {
  testWidgets('successful model load leaves the chat composer unobstructed', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final deps = await buildTestDeps();
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('nav_workspace_models')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('model_hub_search_field')),
      'qwen3.5 0.8b',
    );
    await tester.pumpAndSettle();
    final load = find.byKey(const Key('activate_model_qwen3.5-0.8b-q4-k-m'));
    await tester.ensureVisible(load);
    await tester.pumpAndSettle();
    await tester.tap(load);
    await tester.pumpAndSettle();
    expect(deps.shellController.state.activeWorkspace, StudioWorkspace.chat);
    expect(find.byKey(const Key('chat_send_button')), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Model Hub disables Download & Load on an ineligible G6 host', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final deps = await buildTestDeps(
      storagePort: _UnavailableStorage(),
      androidNpu: const StudioAndroidNpu.unavailable('Requires Tensor G6'),
    );
    addTearDown(deps.dispose);
    const model = CuratedModelCatalog.tensorG6Gemma;
    await tester.pumpWidget(
      StudioScope(
        deps: deps,
        child: MaterialApp(
          theme: StudioTheme.dark(),
          home: const Scaffold(body: ModelHubWorkspaceView()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('model_hub_search_field')),
      model.name,
    );
    await tester.pumpAndSettle();

    final load = find.byKey(Key('activate_model_${model.id}'));
    expect(
      find.descendant(of: load, matching: find.text('Download & Load')),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(load).onPressed, isNull);
  });

  for (final modelId in <String>[
    'qwen3.5-0.8b-q4-k-m',
    'sdxs-512-q8_0',
    'qwen3-tts-1.7b-base-q4-k-m',
    'qwen3-asr-0.6b-q8-0',
    'bge-reranker-v2-m3-q8-0',
  ]) {
    testWidgets('Model Hub reports failed load honestly for $modelId', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1280, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final storage = _UnavailableStorage();
      final deps = await buildTestDeps(storagePort: storage);
      addTearDown(deps.dispose);
      final descriptor = CuratedModelCatalog.models.firstWhere(
        (m) => m.id == modelId,
      );
      await tester.pumpWidget(
        StudioScope(
          deps: deps,
          child: MaterialApp(
            theme: StudioTheme.dark(),
            home: const Scaffold(body: ModelHubWorkspaceView()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('model_hub_search_field')),
        descriptor.name,
      );
      await tester.pumpAndSettle();
      final load = find.byKey(Key('activate_model_$modelId'));
      await tester.ensureVisible(load);
      await tester.pumpAndSettle();
      await tester.tap(load);
      await tester.pumpAndSettle();
      expect(storage.userDownloads, <String>[modelId]);
      expect(
        find.textContaining('Failed to load ${descriptor.name}:'),
        findsOneWidget,
      );
      expect(find.text('Loaded ${descriptor.name}'), findsNothing);
      expect(
        find.textContaining('Runtime unavailable on this host.'),
        findsOneWidget,
      );
    });
  }

  testWidgets('Chat starter Download and Retry both mark the transfer', (
    tester,
  ) async {
    final storage = _UnavailableStorage();
    final inference = FakeInferencePort();
    await inference.unloadModel();
    final deps = await buildTestDeps(
      storagePort: storage,
      inferencePort: inference,
    );
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();
    expect(storage.userDownloads, isEmpty);

    await tester.tap(find.byKey(const Key('chat_download_starter_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('retry_chat_model_load')));
    await tester.pumpAndSettle();
    expect(storage.userDownloads, <String>[
      'qwen3.5-0.8b-q4-k-m',
      'qwen3.5-0.8b-q4-k-m',
    ]);
  });

  testWidgets('the top-bar model picker records an explicit load', (
    tester,
  ) async {
    const modelId = 'qwen3.5-0.8b-q4-k-m';
    final storage = _UnavailableStorage(cachedModelId: modelId);
    final deps = await buildTestDeps(storagePort: storage);
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();
    expect(storage.userDownloads, isEmpty);

    await tester.tap(find.byKey(const Key('topbar_model_pill')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('quick_model_$modelId')));
    await tester.pumpAndSettle();
    expect(storage.userDownloads, <String>[modelId]);
  });

  testWidgets('Model search follows accessibility text updates', (
    tester,
  ) async {
    final deps = await buildTestDeps();
    addTearDown(deps.dispose);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      StudioScope(
        deps: deps,
        child: MaterialApp(
          theme: StudioTheme.dark(),
          home: const Scaffold(body: ModelHubWorkspaceView()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byKey(const Key('model_hub_search_field'));
    final editable = find.descendant(
      of: field,
      matching: find.byType(EditableText),
    );
    await tester.showKeyboard(field);
    await tester.pump();
    final node = tester.getSemantics(editable);
    tester.binding.performSemanticsAction(
      ui.SemanticsActionEvent(
        viewId: tester.view.viewId,
        nodeId: node.id,
        type: SemanticsAction.setText,
        arguments: 'qwen 27b',
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).controller.text, 'qwen 27b');
    expect(deps.modelHubController.state.searchQuery, 'qwen 27b');
    expect(find.text('Qwen3.8 27B Coding'), findsOneWidget);
    semantics.dispose();
  });
}
