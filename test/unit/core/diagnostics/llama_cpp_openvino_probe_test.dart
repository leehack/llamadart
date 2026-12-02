import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test(
    'rejects unsupported platforms or invalid Linux options without paths',
    () async {
      final report = await probeLlamaCppOpenVino(cacheDir: 'private/cache');
      expect(report.isAvailable, isFalse);
      expect(
        report.status,
        anyOf(
          LlamaCppOpenVinoStatus.unsupportedPlatform,
          LlamaCppOpenVinoStatus.probeFailed,
        ),
      );
      expect(report.unsupportedReason, isNot(contains('private/cache')));
    },
  );
}
