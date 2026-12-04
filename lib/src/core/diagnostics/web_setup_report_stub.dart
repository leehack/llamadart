import '../exceptions.dart';
import 'web_setup_report.dart';

/// Rejects collection when the browser probes are unavailable.
Future<LlamaWebSetupReport> collectWebSetupReport() async =>
    throw LlamaUnsupportedException(
      'Browser setup reports require Web. On desktop, use '
      'collectLlamaRuntimeSetupReport() or dart run llamadart:doctor.',
    );
