import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test(
    'the public probe reports unsupported platforms without throwing',
    () async {
      final report = await probeLiteRtLmNpuDispatch(
        dispatchLibDir: '/secret/base.apk!/lib/arm64-v8a',
      );
      expect(report.status, LiteRtLmNpuDispatchStatus.unsupportedPlatform);
      expect(report.isAvailable, isFalse);
      expect(report.discoveredLibraries, isEmpty);
      expect(report.hasPlacementAbi, isNull);
      expect(report.unsupportedReason, contains('android_arm64'));
      expect(report.unsupportedReason, isNot(contains('/secret')));
    },
    testOn: '!android',
  );
}
