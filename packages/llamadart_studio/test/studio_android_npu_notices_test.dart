// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/src/widgets/studio_android_npu_notices.dart';

void main() {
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
