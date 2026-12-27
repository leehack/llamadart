import 'dart:io';

import 'package:llamadart/llamadart.dart';

String get kvCacheTypeNames =>
    KvCacheType.values.map((type) => type.name).join(', ');

KvCacheType parseBenchmarkCacheType(Map<String, String> flags, String name) {
  final value = flags[name];
  if (value == null) return KvCacheType.f16;

  final normalized = value.trim().toLowerCase();
  for (final type in KvCacheType.values) {
    if (type.name == normalized) return type;
  }
  stderr.writeln(
    'Invalid --$name: "$value". Allowed values: $kvCacheTypeNames.',
  );
  exit(64);
}

int parseBenchmarkNonNegativeInt(Map<String, String> flags, String name) {
  final value = flags[name];
  if (value == null) return 0;

  final parsed = int.tryParse(value, radix: 10);
  if (parsed == null || parsed < 0) {
    stderr.writeln(
      'Invalid --$name: "$value". Expected a non-negative integer.',
    );
    exit(64);
  }
  return parsed;
}
