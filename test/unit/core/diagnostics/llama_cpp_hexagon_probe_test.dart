import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test(
    'the public probe reports unsupported platforms without leaking paths',
    () async {
      final report = await probeLlamaCppHexagon(
        hexagonAssetsDir: '/secret/app/files/hexagon',
        manifestPath: '/secret/app/files/hexagon-assets.json',
      );

      expect(report.status, LlamaCppHexagonStatus.unsupportedPlatform);
      expect(report.isAvailable, isFalse);
      expect(report.verifiedSkeletons, isEmpty);
      expect(report.deviceName, isNull);
      expect(report.hasFastRpc, isNull);
      expect(report.hasHostModule, isNull);
      expect(report.unsupportedReason, contains('android_arm64'));
      expect(report.unsupportedReason, isNot(contains('/secret')));
    },
    testOn: '!android',
  );
}
