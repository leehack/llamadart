// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio/src/widgets/studio_android_npu_notices.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

void main() {
  for (final hasNotices in [false, true]) {
    testWidgets('Hexagon notices follow asset availability: $hasNotices', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1360, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      const channel = MethodChannel('llamadart_studio/tensor_npu');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return ['HEXAGON-NOTICES.txt fixture'];
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final deps = await buildTestDeps(
        androidNpu: StudioAndroidNpu.hexagon(
          hasNotices
              ? const StudioHexagonNpu.unavailable('Unsupported device', true)
              : const StudioHexagonNpu.available('/app/hexagon'),
        ),
      );
      addTearDown(deps.dispose);
      await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
      await tester.pumpAndSettle();

      final sidebarNotice = find.byKey(const Key('sidebar_hexagon_notices'));
      final inspectorNotice = find.byKey(
        const Key('inspector_hexagon_notices'),
      );
      expect(sidebarNotice, hasNotices ? findsOneWidget : findsNothing);
      expect(inspectorNotice, hasNotices ? findsOneWidget : findsNothing);
      expect(calls, isEmpty);
      if (!hasNotices) return;

      for (final noticeButton in [sidebarNotice, inspectorNotice]) {
        expect(
          find.descendant(
            of: noticeButton,
            matching: find.text('Hexagon notices'),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(noticeButton);
        await tester.tap(noticeButton);
        await tester.pumpAndSettle();
        expect(find.text('HEXAGON-NOTICES.txt fixture'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      expect(calls.map((call) => (call.method, call.arguments)), [
        ('readNotices', 'hexagon'),
        ('readNotices', 'hexagon'),
      ]);
    });
  }

  testWidgets('MediaTek notices displays both Android asset documents', (
    tester,
  ) async {
    const channel = MethodChannel('llamadart_studio/tensor_npu');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'readNotices');
      expect(call.arguments, 'mediaTek');
      return ['License fixture', 'Attribution fixture'];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () => showStudioAndroidNpuNotices(
                context,
                LiteRtLmNpuVendor.mediaTek,
              ),
              child: const Text('MediaTek notices'),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('MediaTek notices'));
    await tester.pumpAndSettle();
    expect(find.text('License fixture'), findsOneWidget);
    await tester.tap(find.text('Third-party notices'));
    await tester.pumpAndSettle();
    expect(find.text('Attribution fixture'), findsOneWidget);
  });
}
