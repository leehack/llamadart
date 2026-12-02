@TestOn('browser')
library;

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('browser probe reports unsupported even with supplied paths', () async {
    final report = await probeLlamaCppOpenVino(
      sidecarDir: '/private/sidecar',
      cacheDir: '/private/cache',
    );
    expect(report.status, LlamaCppOpenVinoStatus.unsupportedPlatform);
    expect(report.unsupportedReason, contains('Linux x64'));
    expect(report.unsupportedReason, isNot(contains('/private')));
  });
}
