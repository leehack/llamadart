@TestOn('browser')
library;

import 'package:llamadart/src/core/diagnostics/llama_cpp_hexagon_probe_stub.dart';
import 'package:llamadart/src/core/engine/llama_cpp_hexagon_report.dart';
import 'package:test/test.dart';

void main() {
  test('the web Hexagon probe stub rejects without leaking paths', () async {
    final report = await probeLlamaCppHexagonPlatform(
      hexagonAssetsDir: '/secret/base.apk!/assets/hexagon',
      manifestPath: '/secret/hexagon-assets.json',
    );

    expect(report.status, LlamaCppHexagonStatus.unsupportedPlatform);
    expect(report.isAvailable, isFalse);
    expect(report.verifiedSkeletons, isEmpty);
    expect(report.unsupportedReason, llamaCppHexagonPlatformRequirement);
    expect(report.unsupportedReason, isNot(contains('/secret')));
    expect(report.unsupportedReason, isNot(contains('base.apk')));
  });
}
