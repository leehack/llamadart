// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart_studio/src/widgets/studio_tensor_npu_notices.dart';

void main() {
  testWidgets('Tensor notices displays both Android asset documents', (
    tester,
  ) async {
    const channel = MethodChannel('llamadart_studio/tensor_npu');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'readNotices');
      return ['License fixture', 'Attribution fixture'];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () => showStudioTensorNpuNotices(context),
              child: const Text('Google Tensor notices'),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Google Tensor notices'));
    await tester.pumpAndSettle();
    expect(find.text('License fixture'), findsOneWidget);
    await tester.tap(find.text('Third-party notices'));
    await tester.pumpAndSettle();
    expect(find.text('Attribution fixture'), findsOneWidget);
  });
}
