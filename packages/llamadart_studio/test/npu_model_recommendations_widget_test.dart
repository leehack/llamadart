// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

const _nomicModelId = 'nomic-embed-text-v1.5-q8-0';

class _InstalledRecommendedModel extends EmptyCacheStoragePort {
  @override
  Future<bool> isCached(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
  }) async => descriptor.id == _nomicModelId;
}

void main() {
  const tensorHost = StudioAndroidNpu.available('/app/lib/arm64');
  const hexagonHost = StudioAndroidNpu.hexagon(
    StudioHexagonNpu.available('/app/hexagon', deviceName: 'HTP0'),
  );
  const mediatekHost = StudioAndroidNpu.available(
    '/app/lib/arm64',
    vendor: LiteRtLmNpuVendor.mediaTek,
  );
  const tensorBadge = 'Recommended · Tensor G6 NPU';
  const hexagonBadge = 'Recommended · Hexagon NPU';
  const importButton = Key('model_hub_import_mt6989');

  Future<void> openHub(WidgetTester tester, StudioAndroidNpu host) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final deps = await buildTestDeps(
      androidNpu: host,
      storagePort: _InstalledRecommendedModel(),
    );
    addTearDown(deps.dispose);
    await deps.modelHubController.refreshCacheInventory();
    expect(
      deps.modelHubController.state.cachedModelIds,
      contains(_nomicModelId),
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
  }

  for (final (hostName, host, model, badge) in [
    ('Tensor G6', tensorHost, CuratedModelCatalog.tensorG6Gemma, tensorBadge),
    ('Hexagon', hexagonHost, CuratedModelCatalog.hexagonQwen3, hexagonBadge),
  ]) {
    testWidgets(
      '$hostName sorts its model first ahead of an installed recommendation',
      (tester) async {
        await openHub(tester, host);
        final candidate = find.text(model.name);
        final nomic = find.text(CuratedModelCatalog.byId(_nomicModelId)!.name);
        expect(
          tester.getTopLeft(candidate).dy,
          lessThan(tester.getTopLeft(nomic).dy),
        );
        final cardActions = find.byWidgetPredicate(
          (widget) =>
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith(
                'activate_model_',
              ),
        );
        expect(
          tester.widget(cardActions.first).key,
          Key('activate_model_${model.id}'),
        );
      },
    );

    testWidgets('$hostName shows its recommendation badge', (tester) async {
      await openHub(tester, host);
      await tester.enterText(
        find.byKey(const Key('model_hub_search_field')),
        model.name,
      );
      await tester.pumpAndSettle();
      expect(find.text(badge), findsOneWidget);
    });
  }

  testWidgets('MT6989 guidance opens the custom model file picker dialog', (
    tester,
  ) async {
    await openHub(tester, mediatekHost);
    expect(
      find.textContaining(StudioAndroidNpu.mediaTekFilename),
      findsOneWidget,
    );
    expect(find.textContaining('experimental preview'), findsOneWidget);
    expect(find.textContaining('#2455'), findsOneWidget);
    expect(find.textContaining('publisher’s terms'), findsOneWidget);
    await tester.tap(find.byKey(importButton));
    await tester.pumpAndSettle();
    expect(find.text('Load Custom Model Path or URL'), findsOneWidget);
    expect(find.byTooltip('Browse local file'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('Non-NPU host omits host badges and MT6989 import guidance', (
    tester,
  ) async {
    await openHub(tester, const StudioAndroidNpu.unavailable());
    expect(find.byKey(importButton), findsNothing);
    for (final model in [
      CuratedModelCatalog.tensorG6Gemma,
      CuratedModelCatalog.hexagonQwen3,
    ]) {
      await tester.enterText(
        find.byKey(const Key('model_hub_search_field')),
        model.name,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(Key('activate_model_${model.id}')), findsOneWidget);
      expect(find.text(tensorBadge), findsNothing);
      expect(find.text(hexagonBadge), findsNothing);
    }
  });
}
