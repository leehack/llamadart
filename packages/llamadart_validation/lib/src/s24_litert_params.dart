import 'package:llamadart/llamadart.dart';

/// Effective public options for the private S24 qualification runner.
ModelParams s24LiteRtPublicParams(
  ComputeDevice device, {
  required String cacheDir,
}) => LiteRtLmModelParams(
  device: device,
  contextSize: 1024,
  // The fixed qualifier keeps automatic CPU threads on the auto fallback.
  numberOfThreads: device == ComputeDevice.cpu ? 4 : 0,
  cacheDir: cacheDir,
);
