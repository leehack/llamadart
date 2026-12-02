// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

void main() {
  const hexagonHost = StudioAndroidNpu.hexagon(
    StudioHexagonNpu.available('/app/hexagon', deviceName: 'HTP0'),
  );
  const gguf = CuratedModelCatalog.hexagonQwen3;

  FakeInferencePort loadedGguf({LlamaLoadReport? report}) => FakeInferencePort(
    snapshot: StudioRuntimeSnapshot(
      phase: StudioEnginePhase.ready,
      activeDescriptor: gguf,
      activeModelLabel: gguf.name,
      capabilities: const LlamaEngineCapabilities(
        isSupported: true,
        runtime: LlamaRuntime.llamaCpp,
      ),
      loadReport: report,
    ),
  );

  testWidgets('Hexagon GGUF normalizes NPU settings and shows HTP0 controls', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1360, 1050));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final deps = await buildTestDeps(
      androidNpu: hexagonHost,
      inferencePort: loadedGguf(),
    );
    addTearDown(deps.dispose);
    await deps.shellController.updateSettings(
      (s) => s.copyWith(
        inspectorExpertMode: true,
        computeDevice: ComputeDevice.cpu,
        preferredBackend: GpuBackend.vulkan,
        gpuLayers: 0,
        cpuMoeLayers: 2,
        moeCacheBytes: 512 * 1024 * 1024,
      ),
    );
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();
    final selector = find.byType(SegmentedButton<ComputeDevice>);
    expect(
      tester
          .widget<SegmentedButton<ComputeDevice>>(selector)
          .segments
          .where((segment) => segment.enabled)
          .map((segment) => segment.value),
      containsAll(ComputeDevice.values),
    );
    expect(find.text('GPU Layers (ngl)'), findsOneWidget);
    await tester.ensureVisible(selector);
    await tester.tap(find.descendant(of: selector, matching: find.text('NPU')));
    await tester.pumpAndSettle();

    final settings = deps.shellController.state.settings;
    expect(settings.computeDevice, ComputeDevice.npu);
    expect(settings.preferredBackend, GpuBackend.auto);
    expect(settings.gpuLayers, 99);
    expect(settings.moeCacheBytes, 0);
    expect(find.text('NPU selected · Hexagon (HTP0)'), findsOneWidget);
    expect(find.textContaining('TPU execution unverified'), findsNothing);
    expect(find.text('GPU Layers (ngl)'), findsNothing);

    final hardwareScrollable = find.descendant(
      of: find.byKey(const Key('inspector_hardware_list')),
      matching: find.byType(Scrollable),
    );
    final advanced = find.byKey(const Key('inspector_advanced_engine_tile'));
    await tester.scrollUntilVisible(
      advanced,
      200,
      scrollable: hardwareScrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(advanced);
    await tester.pumpAndSettle();
    final cacheBudget = find.widgetWithText(ChoiceChip, '512 MB');
    await tester.ensureVisible(cacheBudget);
    expect(tester.widget<ChoiceChip>(cacheBudget).onSelected, isNull);
    expect(
      find.text('MoE host caching is unavailable with NPU.'),
      findsOneWidget,
    );
  });

  testWidgets('Applied configuration reports the loaded Hexagon device', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1360, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final deps = await buildTestDeps(
      androidNpu: hexagonHost,
      inferencePort: loadedGguf(
        report: const LlamaLoadReport(
          runtime: LlamaRuntime.llamaCpp,
          requestedDevice: ComputeDevice.npu,
          device: ComputeDevice.npu,
          backendName: 'Hexagon (HTP0)',
          gpuLayers: 29,
          contextSize: 1024,
          threads: null,
          threadsBatch: null,
        ),
      ),
    );
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();
    expect(find.text('Applied configuration'), findsOneWidget);
    expect(find.text('NPU · Hexagon (HTP0)'), findsOneWidget);
    expect(find.textContaining('TPU execution unverified'), findsNothing);
  });

  testWidgets('Unavailable Hexagon gives the exact GGUF NPU probe reason', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1360, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const reason = 'This device has no supported Hexagon DSP skeleton.';
    final deps = await buildTestDeps(
      androidNpu: const StudioAndroidNpu.hexagon(
        StudioHexagonNpu.unavailable(reason),
      ),
      inferencePort: loadedGguf(),
    );
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();
    final selector = tester.widget<SegmentedButton<ComputeDevice>>(
      find.byType(SegmentedButton<ComputeDevice>),
    );
    final npu = selector.segments.singleWhere(
      (segment) => segment.value == ComputeDevice.npu,
    );
    expect(npu.enabled, isFalse);
    expect(npu.tooltip, reason);
  });

  testWidgets(
    'Web Expert exposes honored batching and explains managed controls',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1360, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final kv = InMemoryKeyValueStore();
      final deps = await StudioDependencies.fromPorts(
        keyValueStore: kv,
        conversationStore: KeyValueConversationStore(kv),
        storagePort: FakeStoragePort(),
        inferencePort: FakeInferencePort(),
        speechPort: FakeSpeechPort(),
        imagePort: FakeImagePort(),
        playgroundPort: FakePlaygroundPort(),
        isWeb: true,
      );
      addTearDown(deps.dispose);
      await deps.shellController.updateSettings(
        (s) => s.copyWith(inspectorExpertMode: true),
      );
      await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
      await tester.pumpAndSettle();
      expect(find.textContaining('manages cache'), findsOneWidget);
      expect(find.text('KV Cache Quantization (K / V)'), findsNothing);
      expect(find.text('Decode Threads (n_threads)'), findsNothing);
      expect(find.text('Memory-Map Weights (use_mmap)'), findsNothing);
      expect(
        find.byKey(const Key('inspector_advanced_engine_tile')),
        findsNothing,
      );
      final batch = find.byKey(const Key('inspector_batch_size_512'));
      await tester.ensureVisible(batch);
      await tester.tap(batch);
      await tester.pumpAndSettle();
      expect(
        deps.shellController.state.settings
            .toModelParams(format: ModelFormat.gguf, isWeb: true)
            .batchSize,
        512,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('GGUF NPU target is disabled with a runtime explanation', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1360, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final deps = await buildTestDeps();
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();
    final selector = tester.widget<SegmentedButton<ComputeDevice>>(
      find.byWidgetPredicate(
        (widget) => widget is SegmentedButton<ComputeDevice>,
      ),
    );
    final npu = selector.segments.singleWhere(
      (segment) => segment.value == ComputeDevice.npu,
    );
    expect(npu.enabled, isFalse);
    expect(npu.tooltip, contains('LiteRT-LM'));
  });

  testWidgets('Tensor NPU Inspector offers only supported context sizes', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1360, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final descriptor = CuratedModelCatalog.tensorG6Gemma;
    final deps = await buildTestDeps(
      androidNpu: const StudioAndroidNpu.available('/app/lib/arm64'),
      inferencePort: FakeInferencePort(
        snapshot: StudioRuntimeSnapshot(
          phase: StudioEnginePhase.ready,
          activeDescriptor: descriptor,
          activeModelLabel: descriptor.name,
          capabilities: const LlamaEngineCapabilities(
            isSupported: true,
            runtime: LlamaRuntime.liteRtLm,
          ),
        ),
      ),
    );
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ChoiceChip, '2K'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '4K'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '8K'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, '16K'), findsNothing);
    expect(find.widgetWithText(ChoiceChip, '32K'), findsNothing);
  });

  testWidgets('MT6989 Inspector shows NPU participation and its context cap', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1360, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final descriptor = StudioAndroidNpu.mediaTekModel(
      '/app/files/model.litertlm',
    );
    final deps = await buildTestDeps(
      androidNpu: const StudioAndroidNpu.available(
        '/app/lib/arm64',
        vendor: LiteRtLmNpuVendor.mediaTek,
      ),
      inferencePort: FakeInferencePort(
        snapshot: StudioRuntimeSnapshot(
          phase: StudioEnginePhase.ready,
          activeDescriptor: descriptor,
          activeModelLabel: descriptor.name,
          capabilities: const LlamaEngineCapabilities(
            isSupported: true,
            runtime: LlamaRuntime.liteRtLm,
          ),
          loadReport: const LlamaLoadReport(
            runtime: LlamaRuntime.liteRtLm,
            requestedDevice: ComputeDevice.npu,
            device: ComputeDevice.npu,
            backendName: 'LiteRT-LM (NPU)',
            gpuLayers: 0,
            contextSize: 1280,
            threads: null,
            threadsBatch: null,
            liteRtLmNpuPlacement: LiteRtLmNpuPlacementReport(
              compatibility: LiteRtLmNpuCompatibility.compatible,
              engine: LiteRtLmNpuEnginePlacement.admitted,
              turn: LiteRtLmNpuTurnPlacement.participated,
            ),
          ),
        ),
      ),
    );
    addTearDown(deps.dispose);
    await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
    await tester.pumpAndSettle();

    expect(find.textContaining('NPU participated'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '1280'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '2K'), findsNothing);
  });

  for (final (label, host, g6, reason) in [
    (
      'wrong SoC',
      const StudioAndroidNpu.unavailable('Requires Tensor G6'),
      true,
      'Requires Tensor G6',
    ),
    (
      'missing dispatch',
      const StudioAndroidNpu.unavailable('Missing dispatch library'),
      true,
      'Missing dispatch library',
    ),
    (
      'generic LiteRT',
      const StudioAndroidNpu.available('/app/lib/arm64'),
      false,
      'verified Tensor G6 Gemma',
    ),
    (
      'verified G6',
      const StudioAndroidNpu.available('/app/lib/arm64'),
      true,
      null,
    ),
  ]) {
    testWidgets('$label controls Tensor NPU selection', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1360, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final descriptor = g6
          ? CuratedModelCatalog.tensorG6Gemma
          : CuratedModelCatalog.byId('gemma-4-e2b-litertlm')!;
      final deps = await buildTestDeps(
        androidNpu: host,
        inferencePort: FakeInferencePort(
          snapshot: StudioRuntimeSnapshot(
            phase: StudioEnginePhase.ready,
            activeDescriptor: descriptor,
            activeModelLabel: descriptor.name,
            capabilities: const LlamaEngineCapabilities(
              isSupported: true,
              runtime: LlamaRuntime.liteRtLm,
            ),
          ),
        ),
      );
      addTearDown(deps.dispose);
      await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
      await tester.pumpAndSettle();
      final selector = tester.widget<SegmentedButton<ComputeDevice>>(
        find.byWidgetPredicate(
          (widget) => widget is SegmentedButton<ComputeDevice>,
        ),
      );
      final npu = selector.segments.singleWhere(
        (segment) => segment.value == ComputeDevice.npu,
      );
      expect(npu.enabled, reason == null);
      expect(npu.tooltip, reason == null ? isNull : contains(reason));
    });
  }
}
