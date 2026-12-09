import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('dispatch reports take an immutable copy of discovered basenames', () {
    const tensor = 'libLiteRtDispatch_GoogleTensor.so';
    final entries = [tensor];
    final report = LiteRtLmNpuDispatchReport(
      status: LiteRtLmNpuDispatchStatus.available,
      discoveredLibraries: entries,
    );
    entries.clear();
    expect(report.discoveredLibraries, [tensor]);
    expect(report.discoveredLibraries.clear, throwsUnsupportedError);
    expect(report.hasResolvedSettingsAbi, isNull);
  });
}
