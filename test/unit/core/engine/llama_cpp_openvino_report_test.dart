import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test(
    'availability and unknown driver versions follow the public contract',
    () {
      for (final status in LlamaCppOpenVinoStatus.values) {
        final report = LlamaCppOpenVinoReport(
          status: status,
          npuDriverVersion: 0,
        );
        expect(report.isAvailable, status == LlamaCppOpenVinoStatus.available);
        expect(report.npuDriverVersion, isNull);
      }
      const report = LlamaCppOpenVinoReport(
        status: LlamaCppOpenVinoStatus.deviceAccessDenied,
        npuDriverVersion: 123,
      );
      expect(report.npuDriverVersion, 123);
      expect(
        LlamaOpenVinoUnsupportedException('denied', status: report.status),
        isA<LlamaUnsupportedException>(),
      );
    },
  );
}
