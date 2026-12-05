import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

const openVinoFiles = [
  'libllamadart-openvino.so',
  'libopenvino.so.2650',
  'libopenvino_intel_npu_plugin.so',
  'libopenvino_intel_npu_compiler_loader.so',
  'libopenvino_intel_npu_vm_runtime.so',
  'libtbb.so.12',
  'libOpenCL.so.1',
  'plugins.xml',
];

const openVinoNotices = [
  'licenses/NOTICE.md',
  'licenses/OpenCL-ICD-Loader-LICENSE',
  'licenses/openvino/Apache_license.txt',
  'licenses/openvino/EULA.htm',
  'licenses/openvino/EULA.rtf',
  'licenses/openvino/EULA.txt',
  'licenses/openvino/LICENSE',
  'licenses/openvino/OpenVINOsupport.txt',
  'licenses/openvino/documentation-third-party-programs.txt',
  'licenses/openvino/onednn_third-party-programs.txt',
  'licenses/openvino/onetbb_third-party-programs.txt',
  'licenses/openvino/readme.txt',
  'licenses/openvino/redist.txt',
  'licenses/openvino/runtime-third-party-programs.txt',
];

Map<String, List<int>> openVinoArchiveFiles() {
  final files = {
    for (final name in openVinoFiles) name: utf8.encode('sidecar-$name'),
  };
  return {
    ...files,
    for (final name in openVinoNotices) name: utf8.encode(name),
    'llamadart-sidecar.json': utf8.encode(
      jsonEncode({
        'schema': 1,
        'bundle': 'linux-x64',
        'backend': 'openvino',
        'module': 'libllamadart-openvino.so',
        'owner_api_version': 1,
        'shim_abi': 1,
        'build_identity': 'sidecar;backends=cpu,openvino;options=sidecar',
        'llama_cpp_commit': 'owner-commit',
        'ggml_backend_api_version': 3,
        'glibc_floor': '2.38',
        'openvino': {'version': '2026.4.1', 'archive_sha256': 'a' * 64},
        'devices': ['NPU'],
        'files': [
          for (final entry in files.entries)
            {
              'name': entry.key,
              'role': switch (entry.key) {
                'plugins.xml' => 'config',
                'libllamadart-openvino.so' => 'module',
                _ => 'runtime',
              },
              'sha256': sha256.convert(entry.value).toString(),
              'size': entry.value.length,
              'license': 'MIT',
            },
        ],
        'notices': openVinoNotices,
      }),
    ),
  };
}

List<int> openVinoArchive({
  String? omit,
  String? replacement,
  TarFile? extra,
  Map<String, List<int>> coreFiles = const {},
}) {
  final output = OutputMemoryStream();
  for (final name in ['licenses/', 'licenses/openvino/']) {
    (TarFile()
          ..filename = name
          ..typeFlag = TarFile.directory)
        .write(output);
  }
  for (final MapEntry(:key, :value) in {
    ...coreFiles,
    ...openVinoArchiveFiles(),
  }.entries) {
    if (key == omit) continue;
    final bytes = Uint8List.fromList(
      key == 'plugins.xml' && replacement != null
          ? utf8.encode(replacement)
          : value,
    );
    (TarFile()
          ..filename = key
          ..fileSize = bytes.length
          ..contentBytes = bytes)
        .write(output);
  }
  extra?.write(output);
  output.writeBytes(Uint8List(1024));
  return GZipEncoder().encode(output.getBytes());
}
