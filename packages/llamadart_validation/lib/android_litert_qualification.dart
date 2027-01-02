/// Private S24 LiteRT admission and evidence checks; never submits a device run.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'src/manifest.dart';
import 'src/s24_litert_capture.dart';

const s24LiteRtCpuHash =
    'c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108';
const s24LiteRtGpuHash =
    '555579ff2f4fd13379abe69c1c3ab5200f7338bc92471557f1d6614a6e5ab0b4';
const s24LiteRtLegacyGpuProfileAsset =
    'assets/fixtures/s24/chat-litert-gpu-legacy.json';
const s24LiteRtFallbackWarning =
    'LiteRT-LM could not create a GPU engine under ComputeDevice.auto; '
    'retrying on the CPU.';
const s24LiteRtNativeLibraries = {
  'libLiteRtLm.so',
  'libLiteRtGpuAccelerator.so',
  'libLiteRtOpenClAccelerator.so',
  'libLiteRtWebGpuAccelerator.so',
  'libGemmaModelConstraintProvider.so',
  'libwebgpu_dawn.so',
};

const _s24LiteRtV020NativeLibraries = {
  'libLiteRtLm.so',
  'libGemmaModelConstraintProvider.so',
  'libwebgpu_dawn.so',
};
const _s24LiteRtInProcessProvenance = {
  'v0.20.0': (
    ownerCommit: 'd73bca7c92503e286895a03e16b9e65f874d0056',
    manifest:
        '25f13e745b428e0c427f90f9820655ffa98762aee345595d5d105a471fb58e29',
  ),
  'v0.20.0-1': (
    ownerCommit: 'fe03d1ea5ca452321cd9eb416b64b1e491db848e',
    manifest:
        '8337273a67dc3d891ca1b75188b04476bc6501094050da9386b4781951f0bf05',
  ),
  'v0.20.0-2': (
    ownerCommit: 'c30a242312e50720abb862dc94af9d8cb322baa8',
    manifest:
        '97396d967cadf8304d7a54789c8e919b7ee479d8dcc08e85581d1c5795606a27',
  ),
  'v0.20.1': (
    ownerCommit: '119799850f76b7f86d367a8cb02b04bd69c7975d',
    manifest:
        '33e58a0bd9bf762465285cda7051f3b110b63fa8e1411b764aaf4294ca9c65e0',
  ),
  'v0.20.1-1': (
    ownerCommit: 'd8072b81856365719c55308ace5ce7128c49ae55',
    manifest:
        '43b1ebe1df6d69d8e7bb0764c2a9101c0e6cd6e753b472287fd567fd6819e438',
  ),
  'v0.20.1-2': (
    ownerCommit: 'cd3203669c3836be91582177fbf631ab728ed142',
    manifest:
        '4f8799f65292d49801adf46f4e92e961e602eefa468d5dce65d4abf11f98fcea',
  ),
  'v0.20.1-3': (
    ownerCommit: '7fd9aee1a2c41bfd5a06578a5a165c0872950227',
    manifest:
        'b79ec917b2e6ce6ef05a104e3912815362632c55f0f1e238c932c79de835f6ca',
  ),
  'v0.20.1-4': (
    ownerCommit: '40bb85f74044fc55a4bb62669a527ab98fa685de',
    manifest:
        '3386bfa0041e8fadfefaa032d64a39b35fcd5085acf055a3d2e10e8f838d7cca',
  ),
  'v0.20.1-5': (
    ownerCommit: 'b8069033c466d7f4533c6106f6396f7895c03111',
    manifest:
        '5ee832afcb1c484d3ace67b92477048b7cd69c81ca64b73e74a8a0b9f830c18b',
  ),
  'v0.20.2': (
    ownerCommit: '8e479bcf8b517e2dfcdbd7d1b10869cfd0d722cd',
    manifest:
        '12a42a45803a2e9a403577a7442c7dbd9cd1bf97f49a67893a8b840e9beb6fa5',
  ),
  'v0.21.0-1': (
    ownerCommit: '872f8e2afef98a57da43ee4e78d2a77da840abea',
    manifest:
        'b51d83765273f23c0beb53649f0f94bebba1f7fab2086cb3a02c70816158f4c7',
  ),
  'v0.21.0-2': (
    ownerCommit: 'a37a157247e2198df78d6ddc41b8751ffdfa31c7',
    manifest:
        'b5c16dc997b308fca64030a39b13771418998b4b9a21ee23e116ad959ce6cc68',
  ),
  'v0.21.0-3': (
    ownerCommit: '568cac5bd7e580cbb4ac17de8fc0f975728160b3',
    manifest:
        'ecd453133548bd9b71b2d47d618736f7b57277715827c0523f2a3fbeca3261a2',
  ),
  'v0.21.0-4': (
    ownerCommit: '7e4a1168f61d5ea64c9cbfb89ee8d9bbe0ab98b3',
    manifest:
        'b4d26569e979f8e317a628bb23a55ecb6e90fa68abb2e2a66ba477ee41c4cff5',
  ),
  'v0.21.0-5': (
    ownerCommit: '18c61be758daacf72b0b8d327e13f0e5fc4d0f2e',
    manifest:
        '69698fddbce634bf4814107844a8c568271859c7df0a49292a9e44842f7d8a1f',
  ),
};

/// Owner runtime tags the S24 binding admits. `v0.19.1-2` changes only the
/// Android `libLiteRtLm.so` and passed the full S24 graph again
/// (Test Lab `matrix-wmalbq6nz437a`, #1830).
/// `v0.19.1-5` changes the Android `libLiteRtLm.so` again (it links the WebGPU
/// top-k sampler, #1998) and is admitted for its S24 requalification.
/// `v0.19.1-6` is admitted for S24 requalification of the recurrent-state fix (#672).
/// `v0.19.1-7` is admitted for S24 requalification of the GPU binding fix (#2134).
/// `v0.20.0-2` is admitted for S24 requalification of the NPU progress rebuild (#2602).
/// `v0.20.1` is admitted for S24 requalification at the core pin (#2886).
/// `v0.20.1-1` is admitted for S24 requalification of the OpenCL device record (#2864).
/// `v0.20.1-2` is admitted for S24 requalification of the engine owner slot (#2911).
/// `v0.20.1-3` is admitted for S24 requalification after the upstream repin (#2946).
/// `v0.20.1-4` is admitted for S24 requalification of the Windows cache and source-root rebuild.
/// `v0.20.1-5` is admitted for S24 requalification of the Windows mapping-handle rebuild.
/// `v0.20.2` is admitted for S24 requalification of the upstream refresh.
const s24LiteRtRuntimeTags = {
  'v0.19.1',
  'v0.19.1-1',
  'v0.19.1-2',
  'v0.19.1-3',
  'v0.19.1-4',
  'v0.19.1-5',
  'v0.19.1-6',
  'v0.19.1-7',
  'v0.20.0',
  'v0.20.0-1',
  'v0.20.0-2',
  'v0.20.1',
  'v0.20.1-1',
  'v0.20.1-2',
  'v0.20.1-3',
  'v0.20.1-4',
  'v0.20.1-5',
  'v0.20.2',
  'v0.21.0-1',
  'v0.21.0-2',
  'v0.21.0-3',
  'v0.21.0-4',
  'v0.21.0-5',
};

// Pin the exact Android archive for every tag, including rebuilds that share
// library bytes. The inventory digest hashes canonical JSON of basename to SHA-256.
const _s24LiteRtPublishedDigests =
    <String, ({String archive, String libraries})>{
      'v0.19.1': (
        archive:
            'abe6732029a99a5825dd644655eae18fb0e193f8af1bdf41f5c5ff5aa69650b9',
        libraries:
            '1b60e80533a1bb1dee19bac289de9006823660d176a3b1fba539a4e6c4a960a4',
      ),
      'v0.19.1-1': (
        archive:
            '0f719f12595963f9c3718b920c85be94c0813089e051e95326351d92356f2d21',
        libraries:
            '1b60e80533a1bb1dee19bac289de9006823660d176a3b1fba539a4e6c4a960a4',
      ),
      'v0.19.1-2': (
        archive:
            '1b72d7f6b144b3c7514e7c8a1573abf190e57dfc9808037302c113d1713c1bf5',
        libraries:
            'c21036e25fe26518ca48bf2199b1377c8cfdd75bdb1b92d486ee54536122e806',
      ),
      'v0.19.1-3': (
        archive:
            'c79e5d825537f0c914cefc6a94001cbb5aa55dab1d9f44aa4d76c61c86e1a069',
        libraries:
            'c21036e25fe26518ca48bf2199b1377c8cfdd75bdb1b92d486ee54536122e806',
      ),
      'v0.19.1-4': (
        archive:
            '1a75bcb89152db7659fdf565e45efac01ff3e486ecbd6e86971392a62ffacd6e',
        libraries:
            'c21036e25fe26518ca48bf2199b1377c8cfdd75bdb1b92d486ee54536122e806',
      ),
      'v0.19.1-5': (
        archive:
            '09da4ead66bfe95d32aefb890c5b45b10074c60545b99d6c10266d054d93e55f',
        libraries:
            'ae8452144db326698fac50d2c4da20411468b7715fd2d1eae9e73827cec8f50a',
      ),
      'v0.19.1-6': (
        archive:
            '2c1d9dfb62b02ef2a2c73f7bb4089f84a8c10363d8f2e36560263f62aa984fcb',
        libraries:
            'b36636e0b03c1bab7cf48b44bc601245d3cf3245135bbae561b4dc50fcea8a28',
      ),
      'v0.19.1-7': (
        archive:
            'ad437e55e0c2c56b0d76c4711923eca71b027bcdffee293b2b48ffe6de3a7d3a',
        libraries:
            '8ceef81c639c619a5638862b85bf88e8192937e2cf18f0e72c56a68ddfbf1a98',
      ),
      'v0.20.0': (
        archive:
            '93e00094fb080f4355ca3a385f71844e44376807fb2771600e1d6e0ad1b316e2',
        libraries:
            '893c572d4ca9b5b357206abb86c387b5733d3962a2d760e5da7d0c7e6c6dcc49',
      ),
      'v0.20.0-1': (
        archive:
            'ad2422846d3673a3c61fa8a5bd5093be0c38c8853ded2e1bf8fcdd23bb9552a2',
        libraries:
            '527cca5d1c322c07513fb543bebe3fe3a8f1705110534956f4dbd4a7da4ec0a8',
      ),
      'v0.20.0-2': (
        archive:
            '65ce08ee4054d3ed2f59a5c7d446d44bc15aff815d3ee5da6846fec57e4df58e',
        libraries:
            'b9f390b28620534eb3f48e6116856c88dda8355ff1f0187fd8872fea607f54af',
      ),
      'v0.20.1': (
        archive:
            'af1bf6405293e2186127ae90835a56969f217e039b1bf7ee5da6a3c4471de090',
        libraries:
            'aea1f6777d61e5901f31298d98019b8b6c144ca06ff63c917455f2ff737762e5',
      ),
      'v0.20.1-1': (
        archive:
            '8046247bcb0400743948338b6b22c0766df25a030081f5ba910dd868404a0374',
        libraries:
            'e4c04a9ec24dd1f2ee07e92a1916034e62381736d39a22a9a122d7bc694126d6',
      ),
      'v0.20.1-2': (
        archive:
            'fff0c268ac88d10b9404b387e0bfc572140762ba5b73b0b2bd37143be0775640',
        libraries:
            '72ff52caec41ee10d50c6b1ecbf81c51280715b16163abf3be7817da78d4eb82',
      ),
      'v0.20.1-3': (
        archive:
            '384ff36ffdff9946c883c5a91fd2a6dce6883b4e4c1de1584a32455dab3106e3',
        libraries:
            'd3330462c2afd7d1f036f10ff4d4aecde06c97eaba9b4a598c8e847a8e26d915',
      ),
      'v0.20.1-4': (
        archive:
            'f81cf1a61130d143dce9229af87200a7741c13cc3413143a6c2ab2fbb6f71a2e',
        libraries:
            '45a4a94eb1ec63497b5c4da88f41557fd6ba262591c4b62800313eae0242a4a8',
      ),
      'v0.20.1-5': (
        archive:
            '75c10423638c7e52806ce31e338ebbaf9752e8c8c8eea5620491dd9d3ea94d20',
        libraries:
            '48458ad3d21f75a2555fbb6a64ca7ff64e3f88192ae627e0714d902c773a6510',
      ),
      'v0.20.2': (
        archive:
            'b3e16d23347bc16cfcc97c2a139e28d2fcae9e5bb70767fc7d0815a8b8c769cf',
        libraries:
            'e77ebd02256e6f9e3c28e2dfb5d531ab9254d93952a7a30114985eea36d35884',
      ),
      'v0.21.0-1': (
        archive:
            '95d9e36a83764242c5be84f3c31393bbbec423d3421f7f4464722f91c7f337ab',
        libraries:
            '4ee2651963b7eef43718d3532595b2c52bb2bd068a34e8eaff800f7ce171516e',
      ),
      'v0.21.0-2': (
        archive:
            'e04d2134d389ae9fcaf14b4052f613501f1a77e885f6beb19bbffe3ca0240134',
        libraries:
            '808ddfc04c9e7a436254ac9eb4d130031a450b1e89bf4da9245c24e7d7d18b4d',
      ),
      'v0.21.0-3': (
        archive:
            '4c19d39846d246237ed86fd4407b283076d444d48d56f5bd66a95203c28a1af2',
        libraries:
            '225340f5a69579c1265079d8211ac50d08c7ee77afc196b4e01d6ca26de2a87e',
      ),
      'v0.21.0-4': (
        archive:
            '005ffac60f660f6049efeacf9f6873fd440e7b0d22d1cf65b0774704e460d7df',
        libraries:
            'f7dc874cd19c479c8099b00b13d65f7161e54ff7570dde04c91349f23a9ddd5a',
      ),
      'v0.21.0-5': (
        archive:
            'b6e27ae845178ac81cbbae5072ce93267a3d3dbcd5ff5a128c879d8f1648f608',
        libraries:
            'bd1540983a0c58e35f356540f17cc6c7d3606aff1675bc4a69a9a1595e926fec',
      ),
    };

// These rebuilds retain byte-identical Android libraries (#1808, #1798, #1911).
const _s24LiteRtRuntimeAliases = {
  'v0.19.1-1': 'v0.19.1',
  'v0.19.1-3': 'v0.19.1-2',
  'v0.19.1-4': 'v0.19.1-2',
};

/// Fixed prospective stage caps sum to 1,050s; FTL still caps the run at 1,200s.
const s24LiteRtStageSeconds = {
  'staging-and-identity': 120,
  'native-guard': 120,
  'public-gpu-refusal': 60,
  'native-cpu-corrected': 120,
  'public-cpu-corrected': 150,
  'public-auto-legacy': 150,
  'native-gpu-corrected': 120,
  'public-auto-corrected': 150,
  'cleanup-and-export': 60,
};

final List<String> s24LiteRtCases = List.unmodifiable([
  's24.native.launch',
  's24.native.gpu-guard',
  'public.legacy.gpu-refusal',
  's24.native.cpu-corrected',
  for (final route in ['cpu-corrected', 'auto-legacy', 'auto-corrected']) ...[
    for (final lifetime in [1, 2]) ...[
      '$route.$lifetime.hello',
      '$route.$lifetime.arithmetic',
    ],
    '$route.cancel',
  ],
  's24.native.gpu-corrected',
]);

String s24LiteRtHash(Object? value) =>
    sha256.convert(utf8.encode(canonicalJson(value))).toString();

void _require(bool condition, String message) {
  if (!condition) throw FormatException(message);
}

void requireS24LiteRtProfile(Map<String, dynamic> value, String backend) {
  final profile = ValidationProfile.fromJson(value);
  _require(
    profile.id == 'chat-litert-$backend' &&
        value['runtime'] == 'litert' &&
        value['backend'] == backend &&
        value['context_size'] == 1024 &&
        value['threads'] == 4 &&
        value['max_tokens'] == 32,
    'S24 requires the unchanged maintained chat profile configuration',
  );
  final model = value['model'] as Map;
  final revision = backend == 'cpu'
      ? 'e6687177e00897731e7716267eebd4eba0dde7c2'
      : '8414150f2e9dcc82449bcc9c5abc404b399a4d06';
  _require(
    model['id'] == 'chat-litert' &&
        model['filename'] == 'Qwen3-0.6B.litertlm' &&
        model['kind'] == 'chat' &&
        model['revision'] == revision &&
        model['url'] ==
            'https://huggingface.co/litert-community/Qwen3-0.6B/resolve/$revision/Qwen3-0.6B.litertlm',
    'Model metadata must identify its own maintained CPU or GPU artifact',
  );

  _require(
    model['sha256'] ==
            (backend == 'cpu' ? s24LiteRtCpuHash : s24LiteRtGpuHash) &&
        model['bytes'] == (backend == 'cpu' ? 613722264 : 614236160),
    'S24 CPU and GPU artifacts must retain their separate model locks',
  );
  _require(
    canonicalJson(value['fixtures']) ==
        canonicalJson({
          'hello': {
            'prompt': 'Reply with one short sentence saying hello.',
            'regex': r'\bhello\b',
          },
          'arithmetic': {
            'prompt': 'What is 3 + 4? Reply with only the number.',
            'regex': r'^(?:3 \+ 4 = )?7[.!]?$',
          },
        }),
    'The maintained C04 prompts and semantic oracles cannot change',
  );
}

/// Validates a prospective final build binding, independently of run claims.
void requireS24LiteRtBinding(Map<String, dynamic> value) {
  final runtimeTag = value['runtime_tag'];
  final published = _s24LiteRtPublishedDigests[runtimeTag];
  final provenance = _s24LiteRtInProcessProvenance[runtimeTag];
  final requiredLibraries = switch (runtimeTag) {
    'v0.21.0-1' ||
    'v0.21.0-2' ||
    'v0.21.0-3' ||
    'v0.21.0-4' ||
    'v0.21.0-5' => const {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
    _ when provenance != null => _s24LiteRtV020NativeLibraries,
    _ => s24LiteRtNativeLibraries,
  };
  _require(
    value['schema'] == 1 &&
        value['source_dirty'] == false &&
        s24LiteRtRuntimeTags.contains(
          _s24LiteRtRuntimeAliases[runtimeTag] ?? runtimeTag,
        ) &&
        published != null &&
        value['abi'] == 'android-arm64' &&
        value['test_class'] ==
            'com.example.llamadart_chat_example.S24LiteRtPublicTest' &&
        value['max_minutes'] == 20 &&
        value['execution_count'] == 1 &&
        value['reservation_usd'] == '2.50' &&
        value['shared_cap_usd'] == '22.50',
    'S24 admission requires one bounded run and the existing shared budget',
  );
  for (final key in ['source_commit', 'source_tree', 'owner_commit']) {
    _require(
      value[key] is String && RegExp(r'^[a-f0-9]{40}$').hasMatch(value[key]),
      'Missing exact source/owner revision: $key',
    );
  }
  _require(
    value['owner_commit'] != '7ea10d0cce10dfddbae273bb69e253d9ea97e1d2',
    'The aborted 7ea candidate is not the final rebuilt owner artifact',
  );
  for (final key in [
    'source_inventory_sha256',
    'runtime_archive_sha256',
    'runtime_manifest_sha256',
    'shared_budget_receipt_sha256',
    'template_sha256',
    'child_sha256',
  ]) {
    _require(
      value[key] is String && RegExp(r'^[a-f0-9]{64}$').hasMatch(value[key]),
      'Missing admitted source/artifact/budget binding: $key',
    );
  }
  if (provenance != null) {
    _require(
      value['owner_commit'] == provenance.ownerCommit &&
          value['runtime_manifest_sha256'] == provenance.manifest,
      'S24 $runtimeTag requires the published owner commit and manifest',
    );
  }
  final inventory = value['libraries'];
  _require(inventory is Map, 'Missing installed native inventory');
  _require(
    (inventory as Map)['libllamadart_litert_child.so']?['sha256'] ==
        value['child_sha256'],
    'The owned child executable must be part of the APK inventory',
  );
  final profiles = value['profiles'];
  _require(profiles is Map, 'Missing maintained profiles');
  for (final backend in ['cpu', 'gpu']) {
    _require(
      (profiles as Map)[backend] is Map,
      'Missing maintained $backend profile',
    );
    requireS24LiteRtProfile(
      Map<String, dynamic>.from(profiles[backend] as Map),
      backend,
    );
  }
  _require(
    inventory.keys.toSet().containsAll(requiredLibraries),
    'Incomplete Android owner runtime inventory',
  );
  if (runtimeTag == 'v0.20.0-1' ||
      runtimeTag == 'v0.20.0-2' ||
      runtimeTag == 'v0.20.1' ||
      runtimeTag == 'v0.20.1-1' ||
      runtimeTag == 'v0.20.1-2' ||
      runtimeTag == 'v0.20.1-3' ||
      runtimeTag == 'v0.20.1-4' ||
      runtimeTag == 'v0.20.1-5' ||
      runtimeTag == 'v0.20.2' ||
      runtimeTag == 'v0.21.0-1' ||
      runtimeTag == 'v0.21.0-2' ||
      runtimeTag == 'v0.21.0-3' ||
      runtimeTag == 'v0.21.0-4' ||
      runtimeTag == 'v0.21.0-5') {
    _require(
      !inventory.containsKey('libLiteRt.so') &&
          !s24LiteRtNativeLibraries
              .difference(requiredLibraries)
              .any(inventory.containsKey),
      'S24 $runtimeTag requires the in-process LiteRT inventory',
    );
  }
  _require(
    value['owner_libraries'] is Map &&
        canonicalJson(value['owner_libraries']) ==
            canonicalJson(value['archive_libraries']) &&
        (value['owner_libraries'] as Map).keys.toSet().containsAll(
          requiredLibraries,
        ),
    'Owner libraries must match the complete admitted archive',
  );
  for (final entry in (value['owner_libraries'] as Map).entries) {
    _require(
      canonicalJson(inventory[entry.key]) == canonicalJson(entry.value),
      'APK owner payload differs from its archive',
    );
  }
  for (final entry in inventory.entries) {
    _require(
      entry.key is String &&
          RegExp(r'^lib[A-Za-z0-9_.+-]+\.so$').hasMatch(entry.key) &&
          entry.value is Map &&
          entry.value['bytes'] is int &&
          entry.value['bytes'] > 0 &&
          entry.value['sha256'] is String &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(entry.value['sha256']),
      'Invalid runtime library identity',
    );
  }
  _require(
    value['runtime_archive_sha256'] == published!.archive,
    'S24 runtime archive digest differs from the published tag',
  );
  final ownerLibraries = value['owner_libraries'] as Map;
  _require(
    s24LiteRtHash({
          for (final entry in ownerLibraries.entries)
            entry.key: entry.value['sha256'],
        }) ==
        published.libraries,
    'S24 owner library digests differ from the published tag',
  );
}

/// Grades copied public bytes only after the caller has persisted them.
void requireS24LiteRtAnswer(String name, List<int> bytes) {
  _require(
    const ['hello', 'arithmetic'].contains(name),
    'Unknown fixed C04 fixture',
  );
  final text = utf8.decode(bytes);
  _require(
    !text.contains('<think>') && !text.contains('</think>'),
    'Thinking delimiters escaped into the public answer',
  );
  final expression = name == 'hello'
      ? RegExp(r'\bhello\b', caseSensitive: false)
      : RegExp(r'^(?:3 \+ 4 = )?7[.!]?$');
  _require(expression.hasMatch(text.trim()), 'Fixed C04 $name oracle failed');
}

/// Minimum observable proof; public backend labels alone are not placement proof.
void requireS24LiteRtCpuObservation(
  Map<String, dynamic> value, {
  required bool automatic,
  required String lifetimeId,
}) {
  _require(
    value['backend_name'] == 'LiteRT-LM cpu' &&
        value['reported_gpu_layers'] == 0 &&
        value['native_finish'] == 'not_exposed_by_default_service' &&
        value['native_settlement'] == 'settled' &&
        value['input_tokens'] is int &&
        value['input_tokens'] > 0 &&
        value['output_tokens'] is int &&
        value['output_tokens'] > 0 &&
        value['mapped_core_verified'] == true,
    'CPU functionality lacks correlated native/provenance/lifecycle evidence',
  );
  List<int> captured(Map value) => decodeS24LiteRtCapture(value);

  final initialization = value['process_cpu_delegate_initialization'];
  final current = value['native_stderr'];
  _require(
    initialization is Map &&
        initialization['pid'] == value['public_process_pid'] &&
        current is Map &&
        current['lifetime_id'] == lifetimeId &&
        current['empty_at_load'] == true,
    'CPU initialization scope or fresh lifetime capture differs',
  );
  final processLog = utf8.decode(
    captured((initialization as Map)['capture'] as Map),
    allowMalformed: true,
  );
  final currentLog = utf8.decode(
    captured(current as Map),
    allowMalformed: true,
  );
  _require(
    processLog.contains('Created TensorFlow Lite XNNPACK delegate for CPU.') &&
        currentLog.contains(
          'Flatbuffer model initialized directly from incoming litert model.',
        ),
    'Need process-wide CPU initialization and fresh current-lifetime native compilation',
  );
  final warnings = value['warnings'];
  _require(warnings is List, 'Missing per-lifetime warning capture');
  final observed = (warnings as List).whereType<String>().any(
    (line) => line.contains(s24LiteRtFallbackWarning),
  );
  _require(
    observed == automatic,
    'Auto requires observed GPU failure then CPU recovery; explicit CPU must skip it',
  );
}
