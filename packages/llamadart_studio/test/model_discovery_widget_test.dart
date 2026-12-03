// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

class _SameFilenameStorage extends FakeStoragePort {
  final descriptor = StudioModelDescriptor(
    id: 'local:same-name',
    name: 'My local model',
    description: 'Local file without curated companions',
    category: StudioModelCategory.chat,
    filename: CuratedModelCatalog.models.first.filename,
    sourceUri: '/tmp/same-name.gguf',
  );
  @override
  List<StudioModelDescriptor> get discoveredLocalModels => [descriptor];
  @override
  Future<List<StudioModelDescriptor>> refreshLocalModels({
    List<String> extraDirectories = const [],
  }) async => [descriptor];
  @override
  Future<bool> isCached(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
  }) async => false;
}

void main() {
  testWidgets('NPU filter tooltip explains the GGUF system RAM check', (
    tester,
  ) async {
    final deps = await buildTestDeps();
    addTearDown(deps.dispose);
    await tester.pumpWidget(
      StudioScope(
        deps: deps,
        child: MaterialApp(home: const Scaffold(body: ModelHubWorkspaceView())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('model_hub_filter_toggle')));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const Key('model_hub_compute_npu')),
        matching: find.byTooltip(
          'Eligible Android chat models with a system RAM check for GGUF',
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('360×800 filters remain usable at 1.8× text scale', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    final deps = await buildTestDeps(
      isMobile: true,
      storagePort: EmptyCacheStoragePort(),
    );
    addTearDown(deps.dispose);
    await tester.pumpWidget(
      StudioScope(
        deps: deps,
        child: MaterialApp(
          theme: StudioTheme.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.8)),
            child: child!,
          ),
          home: const Scaffold(body: ModelHubWorkspaceView()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = find
        .descendant(
          of: find.byType(ModelHubWorkspaceView),
          matching: find.byType(Scrollable),
        )
        .first;
    final runtime = find.byKey(const Key('model_hub_runtime_liteRtLm'));
    final installed = find.byKey(const Key('model_hub_installed_only'));
    expect(runtime.hitTestable(), findsOneWidget);
    expect(installed.hitTestable(), findsOneWidget);
    final count = find.byKey(const Key('model_hub_result_count'));
    final initialCount = tester.widget<Text>(count).data;
    await tester.tap(runtime);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      installed.hitTestable(),
      80,
      scrollable: scrollable,
    );
    await tester.tap(installed);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      count.hitTestable(),
      -80,
      scrollable: scrollable,
    );
    expect(tester.widget<Text>(count).data, '0 models available');
    expect(find.text('2 active'), findsOneWidget);

    final toggle = find.byKey(const Key('model_hub_filter_toggle'));
    await tester.scrollUntilVisible(
      toggle.hitTestable(),
      -80,
      scrollable: scrollable,
    );
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final capability = find.byKey(const Key('model_hub_capability_vision'));
    await tester.scrollUntilVisible(
      capability.hitTestable(),
      80,
      scrollable: scrollable,
    );
    await tester.tap(capability);
    await tester.pumpAndSettle();
    final gpu = find.byKey(const Key('model_hub_compute_gpu'));
    await tester.scrollUntilVisible(
      gpu.hitTestable(),
      -80,
      scrollable: scrollable,
    );
    await tester.tap(gpu);
    await tester.pumpAndSettle();
    expect(
      deps.modelHubController.state.browseFilters.computeDevice,
      ComputeDevice.gpu,
    );
    final sort = find.byKey(const Key('model_hub_sort'));
    await tester.scrollUntilVisible(
      sort.hitTestable(),
      80,
      scrollable: scrollable,
    );
    await tester.tap(sort);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Name A–Z').hitTestable());
    await tester.pumpAndSettle();
    expect(deps.modelHubController.state.browseFilters.sort, ModelHubSort.name);
    await tester.scrollUntilVisible(
      toggle.hitTestable(),
      -80,
      scrollable: scrollable,
    );
    expect(find.text('4 active'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    final reset = find.byKey(const Key('model_hub_reset'));
    await tester.scrollUntilVisible(
      reset.hitTestable(),
      60,
      scrollable: scrollable,
    );
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(runtime).selected, isFalse);
    expect(tester.widget<FilterChip>(installed).selected, isFalse);
    expect(
      deps.modelHubController.state.browseFilters.computeDevice,
      ComputeDevice.auto,
    );
    expect(
      deps.modelHubController.state.browseFilters.sort,
      ModelHubSort.recommended,
    );
    expect(tester.widget<Text>(count).data, initialCount);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'On device retains local file with unavailable curated filename',
    (tester) async {
      final storage = _SameFilenameStorage();
      final deps = await buildTestDeps(storagePort: storage);
      addTearDown(deps.dispose);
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
      await tester.tap(find.byKey(const Key('model_hub_section_onDevice')));
      await tester.pumpAndSettle();
      expect(find.text('My local model'), findsOneWidget);
      expect(find.text('Local file'), findsOneWidget);
      expect(find.text('Installed'), findsOneWidget);
      expect(find.byTooltip('Delete cached weights'), findsNothing);
    },
  );
  for (final width in <double>[360, 1280]) {
    testWidgets(
      'Model discovery filters, resets and switches sources at $width',
      (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final deps = await buildTestDeps();
        addTearDown(deps.dispose);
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
          'qwen 27b',
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('model_hub_result_count')),
        );
        await tester.pumpAndSettle();
        expect(find.text('Qwen3.8 27B Coding'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const Key('model_hub_search_field')),
          -250,
          scrollable: find
              .descendant(
                of: find.byKey(
                  const PageStorageKey<String>('model_hub_scroll'),
                ),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('model_hub_search_field')),
          'unavailable-model',
        );
        await tester.pumpAndSettle();
        expect(find.text('No models match your filters.'), findsOneWidget);
        if (find.byKey(const Key('model_hub_reset')).evaluate().isEmpty) {
          await tester.ensureVisible(
            find.byKey(const Key('model_hub_filter_toggle')),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('model_hub_filter_toggle')));
          await tester.pumpAndSettle();
        }
        await tester.ensureVisible(find.byKey(const Key('model_hub_reset')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('model_hub_reset')));
        await tester.pumpAndSettle();
        expect(deps.modelHubController.state.searchQuery, isEmpty);
        await tester.scrollUntilVisible(
          find.byKey(const Key('model_hub_section_onDevice')),
          -250,
          scrollable: find
              .descendant(
                of: find.byKey(
                  const PageStorageKey<String>('model_hub_scroll'),
                ),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.tap(find.byKey(const Key('model_hub_section_onDevice')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('add_model_folder_button')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('model_hub_section_huggingFace')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('model_hub_search_hf')), findsOneWidget);
        expect(find.byKey(const Key('model_hub_capability')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
