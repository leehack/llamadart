import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('LlamaCppHexagonStatus covers every probe outcome', () {
    expect(LlamaCppHexagonStatus.values, const [
      LlamaCppHexagonStatus.available,
      LlamaCppHexagonStatus.unsupportedPlatform,
      LlamaCppHexagonStatus.runtimeUnsupported,
      LlamaCppHexagonStatus.missingHostModule,
      LlamaCppHexagonStatus.missingFastRpc,
      LlamaCppHexagonStatus.missingSkeletonAssets,
      LlamaCppHexagonStatus.manifestMismatch,
      LlamaCppHexagonStatus.invalidSkeletonHash,
      LlamaCppHexagonStatus.reinitializationRequired,
      LlamaCppHexagonStatus.sessionFailed,
    ]);
  });

  test('reports take an immutable copy of verified skeleton basenames and only '
      'report available when status is available', () {
    final entries = ['libggml-htp-v75.so', 'libggml-htp-v79.so'];
    final available = LlamaCppHexagonReport(
      status: LlamaCppHexagonStatus.available,
      deviceName: 'HTP0',
      verifiedSkeletons: entries,
      hasFastRpc: true,
      hasHostModule: true,
    );
    entries.clear();

    expect(available.isAvailable, isTrue);
    expect(available.deviceName, 'HTP0');
    expect(available.hasFastRpc, isTrue);
    expect(available.hasHostModule, isTrue);
    expect(available.unsupportedReason, isNull);
    expect(available.verifiedSkeletons, [
      'libggml-htp-v75.so',
      'libggml-htp-v79.so',
    ]);
    expect(available.verifiedSkeletons.clear, throwsUnsupportedError);

    for (final status in LlamaCppHexagonStatus.values.where(
      (s) => s != LlamaCppHexagonStatus.available,
    )) {
      final negative = LlamaCppHexagonReport(
        status: status,
        unsupportedReason: 'Actionable status ${status.name}.',
      );
      expect(negative.isAvailable, isFalse);
      expect(negative.deviceName, isNull);
    }
  });
}
