@TestOn('browser')
library;

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/diagnostics/litert_lm_npu_probe_stub.dart';
import 'package:test/test.dart';

void main() {
  test(
    'the web dispatch stub never interprets an override as a path',
    () async {
      final report = await probeLiteRtLmNpuDispatchPlatform(
        '/base.apk!/native',
      );
      expect(report.status, LiteRtLmNpuDispatchStatus.unsupportedPlatform);
      expect(report.hasPlacementAbi, isNull);
      expect(report.hasResolvedSettingsAbi, isNull);
      expect(report.unsupportedReason, isNot(contains('/base.apk')));
    },
  );
}
