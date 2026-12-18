import 'dart:io';

import 'package:args/args.dart';

import 'server_cli_config.dart';

/// Parses validated runtime config from parsed args.
ServerCliConfig parseServerCliConfig(ArgResults results) {
  final host = results['host'] as String;
  final address = InternetAddress.tryParse(host);
  if (address == null) {
    throw ArgumentError('Invalid --host value: $host');
  }

  final contextSize = _parseIntOption(
    results['context-size'] as String,
    'context-size',
  );
  final maxParallelGenerations = int.tryParse(
    results['max-parallel-generations'] as String,
  );
  if (maxParallelGenerations == null || maxParallelGenerations < 1) {
    throw ArgumentError(
      '`max-parallel-generations` must be a positive integer.',
    );
  }
  if (contextSize > 0xffffffff ~/ maxParallelGenerations) {
    throw ArgumentError(
      '`context-size` times `max-parallel-generations` must fit in an '
      'unsigned 32-bit context size.',
    );
  }

  return ServerCliConfig(
    modelInput: results['model'] as String,
    modelId: results['model-id'] as String,
    address: address,
    port: _parseIntOption(results['port'] as String, 'port'),
    apiKey: results['api-key'] as String?,
    contextSize: contextSize,
    maxParallelGenerations: maxParallelGenerations,
    gpuLayers: _parseIntOption(results['gpu-layers'] as String, 'gpu-layers'),
    enableDartLogs: results['log'] as bool,
  );
}

int _parseIntOption(String raw, String fieldName) {
  final value = int.tryParse(raw);
  if (value == null || value < 0) {
    throw ArgumentError('`$fieldName` must be a non-negative integer.');
  }
  return value;
}
