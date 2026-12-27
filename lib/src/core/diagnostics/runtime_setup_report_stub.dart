import '../exceptions.dart';
import 'runtime_setup_report.dart';

/// The collector requires native IO.
Future<LlamaRuntimeSetupReport> collectRuntimeSetupReport({
  bool probeDevices = false,
}) async => throw LlamaUnsupportedException(
  'Runtime setup reports require native IO on macOS, Linux, Windows or a mobile Android or iOS app. '
  'Web requires browser validation; use collectLlamaWebSetupReport(). '
  'web_setup --check only checks Web assets.',
);
