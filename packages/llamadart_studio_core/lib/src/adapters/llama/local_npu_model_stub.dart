import 'package:llamadart/llamadart.dart';

/// Whether the app has a staged model at [modelPath].
Future<bool> localNpuModelExists(String modelPath) async => false;

/// Removes the app's private model copy.
Future<void> removeLocalNpuModel(String modelPath) async {}

/// Verifies a private copy before replacing the installed model.
Future<void> stageLocalNpuModel(
  String source,
  String destination,
  int expectedSize,
  Future<void> Function(String path) verify,
) async => throw LlamaUnsupportedException(
  'MediaTek model import requires a local Android file.',
);
