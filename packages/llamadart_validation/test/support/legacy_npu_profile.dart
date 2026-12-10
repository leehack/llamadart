import 'dart:convert';
import 'dart:io';

Map<String, dynamic> legacyNpuProfile([String id = 'npu-qualcomm-sm8650']) {
  final profile =
      jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
          as Map<String, dynamic>;
  (profile['npu_target'] as Map)
    ..remove('evidence')
    ..remove('model_delivery')
    ..remove('kit_lock');
  return profile;
}
