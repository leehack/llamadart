import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import 'case_catalog.dart';
import 'decision_catalog.dart';
import 'litert_gpu_failure_markers.dart';
import 'manifest.dart';
import 'npu_evidence.dart';
import 'npu_profile_policy.dart';

/// Conservative native-log evidence. A selector or device inventory alone is
/// insufficient: every expected GGUF load needs positive offload and compute
/// allocation, and every expected LiteRT GPU load a fully initialized delegate.
Map<String, dynamic> inspectPlacement(
  Map<String, dynamic> manifest,
  List<Map<String, dynamic>> cases,
  String? log, {
  List<Map<String, dynamic>> journalEvents = const [],
  Map<int, String> journalEventDigests = const {},
}) {
  final profile = manifest['profile'] is Map
      ? manifest['profile'] as Map
      : const {};
  final backend = profile['backend'];
  // The selector determines the obligation; a journal flag cannot waive it.
  final required = !['cpu', 'auto', 'blas', 'web_cpu'].contains(backend);
  if (!required) {
    return {'required': false, 'verified': true, 'reason': 'not_required'};
  }
  final result = <String, dynamic>{
    'required': true,
    'verified': false,
    'reason': 'native placement evidence unavailable',
    if (log != null) 'log_sha256': sha256.convert(utf8.encode(log)).toString(),
  };
  if (profile['runtime'] == 'litert' && backend == 'web_gpu') {
    return {
      ...result,
      'placement': 'unverified',
      'reason':
          'LiteRT-LM Web exposes no native WebGPU placement log. '
          'Selector and engine settings do not prove hardware GPU execution.',
    };
  }
  // Derive obligations from the executable profile, never from a producer's
  // case inventory or the evidence records that happen to be present.
  final List<String> selected;
  var headContexts = const <String, int>{};
  var embeddingMetal = false;
  var mediaProjector = false;
  try {
    final parsed = ValidationProfile.fromJson(
      Map<String, dynamic>.from(profile),
    );
    final schema = manifest['schema_version'];
    if (!const [1, 2, 3].contains(schema) ||
        schema == 1 && (parsed.selection == 'focused' || parsed.isDecision)) {
      return result;
    }
    if (parsed.isDecision) headContexts = decisionHeadContexts;
    embeddingMetal = parsed.isEmbedding && backend == 'metal';
    mediaProjector = parsed.toolResultProjector != null;
    final catalog = manifest['catalog'] as Map?;
    final version = catalog?['version'] ?? 1;
    selected =
        (schema == 1
                ? parsed.legacyCaseIds
                : version is int &&
                      version >= 1 &&
                      version <= validationCatalogVersion
                ? parsed.caseIdsForCatalog(version)
                : parsed.caseIds)
            .where(
              (id) =>
                  !['C10.stop', 'C12.guards'].contains(id) ||
                  (schema != 1 &&
                      version is int &&
                      version >= 3 &&
                      !parsed.nativeReference),
            )
            .toList();
  } on ValidationProfileException catch (error) {
    return {
      ...result,
      'reason': 'Invalid validation profile: ${error.message}',
    };
  } catch (_) {
    return result;
  }
  if (profile['runtime'] == 'litert' && backend == 'npu') {
    return _inspectNpu(manifest, cases, selected, result);
  }
  final expectedIds = selected
      .where(
        (id) => [
          'C01.load',
          'C09.reload',
          'C12.recovery',
          'C09.reload.second',
          'C12.guards',
          'D06.reload',
        ].contains(id),
      )
      .toList();
  if (profile['runtime'] == 'litert' && backend == 'gpu') {
    return log == null
        ? result
        : _inspectLiteRtGpu(manifest, cases, expectedIds, log, result);
  }
  if (profile['runtime'] == 'gguf' && backend == 'webgpu' && log != null) {
    return _inspectWebGpu(
      manifest,
      cases,
      journalEvents,
      journalEventDigests,
      expectedIds,
      headContexts,
      mediaProjector,
      log,
      result,
    );
  }
  if (profile['runtime'] != 'gguf' ||
      log == null ||
      !['cuda', 'metal', 'vulkan'].contains(backend)) {
    return result;
  }
  if (backend == 'vulkan' && _softwareRenderer.hasMatch(log)) {
    return {
      ...result,
      'reason':
          'software Vulkan device present; physical accelerator execution is unproven',
    };
  }
  final expectedLoads = expectedIds.length;
  final prefix = {
    'cuda': r'CUDA\d+',
    'metal': r'MTL\d+|Metal',
    'vulkan': r'Vulkan\d+',
  }[backend]!;
  final heads = cases
      .where((c) => headContexts.containsKey(c['case_id']))
      .toList();
  final headDevices = [
    for (final head in heads)
      for (final evidence in [head, head['head_reload'], head['model_reload']])
        if (evidence is Map && evidence.containsKey('device_name'))
          evidence['device_name'],
  ];
  if (headContexts.keys.any(
        (id) =>
            heads
                .where((c) => c['case_id'] == id && c['status'] == 'PASS')
                .length !=
            1,
      ) ||
      headDevices.length != headContexts.values.fold(0, (a, b) => a + b) ||
      headDevices.any(
        (device) =>
            device is! String || !RegExp('^(?:$prefix)\$').hasMatch(device),
      )) {
    return {...result, 'reason': 'decision head placement evidence incomplete'};
  }
  if (!_loadsReport(cases, expectedIds, backend as String)) return result;
  final offloads = _gpuOffload.allMatches(log).toList();
  final buffers = RegExp(
    '(?:$prefix) compute buffer size =\\s*([0-9.]+) (?:MiB|MB)',
  ).allMatches(log).toList();
  final mtmdShape = RegExp(r'mtmd_(?:backends|context):').hasMatch(log);
  var deviceIdentityVerified = true;
  if (backend == 'vulkan') {
    final devices = <String, Set<String>>{};
    void addDevice(String index, String name, {bool discovery = false}) {
      // Discovery includes capability columns and sometimes a vendor suffix;
      // selected-model records contain just the same physical device name.
      final unsafe = _softwareDevice.hasMatch(name);
      final identity = !discovery || unsafe
          ? name.trim()
          : name
                .split('|')
                .first
                .trim()
                .replaceFirst(
                  RegExp(r'\s+\((?:NVIDIA|AMD|Intel|Apple|Qualcomm)\)$'),
                  '',
                );
      devices.putIfAbsent(index, () => {}).add(identity);
    }

    for (final match in RegExp(
      r'ggml_vulkan:\s*(\d+)\s*=\s*([^\r\n]+)',
    ).allMatches(log)) {
      addDevice(match[1]!, match[2]!, discovery: true);
    }
    // Devices without a PCI bus id, such as Android's, log `(unknown id)`.
    for (final match in RegExp(
      r'^llama_prepare_model_devices: using device Vulkan(\d+) '
      r'\(((?:[^()\r\n]|\([^()\r\n]*\))+)\)'
      r'(?: \((?:[0-9a-fA-F:.]+|unknown id)\))?'
      r' - [0-9]+(?:\.[0-9]+)? MiB free\r?$',
      multiLine: true,
    ).allMatches(log)) {
      addDevice(match[1]!, match[2]!);
    }
    final selectedDevices = RegExp(
      r'Vulkan(\d+) compute buffer size',
    ).allMatches(log).map((match) => match[1]!).toSet();
    deviceIdentityVerified =
        selectedDevices.isNotEmpty &&
        selectedDevices.every((id) {
          final names = devices[id];
          return names != null &&
              names.length == 1 &&
              _hardwareVendor.hasMatch(names.single) &&
              !_softwareDevice.hasMatch(names.single);
        });
  }
  final positive =
      deviceIdentityVerified &&
      offloads.length == expectedLoads &&
      offloads.every(
        (m) =>
            int.parse(m[1]!) > 0 &&
            (embeddingMetal
                ? m[1] == m[2]
                : int.parse(m[1]!) <= int.parse(m[2]!)),
      ) &&
      (embeddingMetal
          ? (mtmdShape
                ? _mtmdLoads(
                    log,
                    device: 'MTL0',
                    projectors: const ['gemma4v', 'gemma4a'],
                    repeatedReservations: true,
                  )
                : _embeddingMetalBuffers(log, expectedLoads))
          : mediaProjector
          ? (mtmdShape
                ? _mtmdLoads(
                    log,
                    device: prefix,
                    projectors: const ['qwen3vl_merger'],
                    repeatedReservations: false,
                  )
                : _projectorBuffers(log, prefix, buffers.length, expectedLoads))
          : !_projectorOwnedBuffer.hasMatch(log) &&
                buffers.length ==
                    expectedLoads +
                        headContexts.values.fold(0, (a, b) => a + b)) &&
      buffers.every((m) => (double.tryParse(m[1]!) ?? 0) > 0);
  return {
    ...result,
    'verified': positive,
    'reason': positive
        ? 'matching runtime diagnostics, positive native tensor offload and compute buffers for all $expectedLoads loads'
        : !deviceIdentityVerified
        ? 'Vulkan compute device identity is missing, contradictory or unrecognized as physical hardware'
        : 'native placement records incomplete or contradictory',
    'expected_loads': expectedLoads,
    'offload_records': offloads.map((m) => m[0]).toList(),
    'compute_records': buffers.map((m) => m[0]).toList(),
  };
}

final _gpuOffload = RegExp(
  r'load_tensors: offloaded (\d+)/(\d+) layers to GPU',
);
final _projectorOwnedBuffer = RegExp(
  r'(?:mtmd_context|reserve_compute_meta):\s*\S+ compute buffer size',
);

// From llama.cpp a591cbe17 (native v1.0.0) a projector is one `mtmd_context`
// whose encoders share a compute buffer, logged after the encoder types and
// the `mtmd_backends` device. Each offload record opens a load, which owns
// every record up to the next: one llama context, its reservations and that
// one projector. A projector buffer never stands in for the load's own
// `sched_reserve` buffer.
bool _mtmdLoads(
  String log, {
  required String device,
  String? backendDevice,
  required List<String> projectors,
  required bool repeatedReservations,
}) {
  final accelerator = RegExp('^(?:$device)\$');
  final buffer = RegExp(
    r'(\w+):\s*(\S+) compute buffer size =\s*([0-9.]+) (?:MiB|MB)',
  );
  final backend = RegExp(
    'mtmd_backends: using (${backendDevice == null ? r'\S+' : RegExp.escape(backendDevice)}) backend',
  );
  final type = RegExp(r'load_hparams: projector:\s*(\S+)');
  // The projector backend and every accelerator buffer must name one device.
  final devices = <String>{};
  var loads = 0;
  var contexts = 0;
  var reservations = 0;
  var projectorContexts = 0;
  var types = <String>[];
  // The block that owns the compute records being read, if any.
  String? owner;
  var accelerated = 0;

  // Only its `reserve took` record completes a llama reservation.
  bool closeBlock({bool reserved = false}) {
    final complete =
        owner == null ||
        accelerated == 1 && (owner == 'sched_reserve') == reserved;
    owner = null;
    accelerated = 0;
    return complete;
  }

  bool closeLoad() =>
      closeBlock() &&
      (repeatedReservations ? reservations >= 1 : reservations == 1) &&
      projectorContexts == 1 &&
      types.isEmpty;

  for (final line in const LineSplitter().convert(log)) {
    if (line.contains('clip_ctx:')) return false;
    if (_gpuOffload.hasMatch(line)) {
      if (loads > 0 && !closeLoad()) return false;
      loads++;
      contexts = reservations = projectorContexts = 0;
      continue;
    }
    if (line.contains('compute buffer size')) {
      final allocation = buffer.firstMatch(line);
      final name = allocation?[2];
      if (allocation == null ||
          'compute buffer size'.allMatches(line).length != 1 ||
          allocation[1] != owner ||
          (double.tryParse(allocation[3]!) ?? 0) <= 0) {
        return false;
      }
      if (accelerator.hasMatch(name!)) {
        accelerated++;
        devices.add(name);
      } else if (name != 'CPU') {
        return false;
      }
      continue;
    }
    final starts = line.contains('sched_reserve: reserving ...');
    final ends = line.contains('sched_reserve: reserve took');
    final selects = backend.firstMatch(line);
    final declares = type.firstMatch(line);
    final constructs = line.contains(
      'llama_context: constructing llama_context',
    );
    if (!starts &&
        !ends &&
        selects == null &&
        declares == null &&
        !constructs) {
      continue;
    }
    if (loads == 0) return false;
    if (ends) {
      if (!closeBlock(reserved: true)) return false;
      reservations++;
    } else if (!closeBlock()) {
      return false;
    } else if (constructs) {
      if (contexts != 0) return false;
      contexts++;
    } else if (contexts != 1) {
      return false;
    } else if (starts) {
      owner = 'sched_reserve';
    } else if (declares != null) {
      types.add(declares[1]!);
    } else {
      if (types.join(',') != projectors.join(',')) return false;
      devices.add(backendDevice == null ? selects![1]! : device);
      types = [];
      projectorContexts++;
      owner = 'mtmd_context';
    }
  }
  return closeLoad() && devices.length == 1;
}

// Each load of a tool-result media profile also builds one CLIP context whose
// `reserve_compute_meta` logs a second compute buffer on the same backend.
bool _projectorBuffers(
  String log,
  String prefix,
  int compute,
  int expectedLoads,
) =>
    compute == expectedLoads * 2 &&
    RegExp('clip_ctx: CLIP using (?:$prefix) backend').allMatches(log).length ==
        expectedLoads &&
    RegExp(
          r'load_hparams: projector:\s*qwen3vl_merger',
        ).allMatches(log).length ==
        expectedLoads &&
    RegExp('(?:$prefix) compute buffer size').allMatches(log).length ==
        compute &&
    RegExp(
          'reserve_compute_meta:\\s*(?:$prefix) compute buffer size',
        ).allMatches(log).length ==
        expectedLoads;

// Pooled embedding requests toggle the graph shape, so sched_reserve can emit
// repeatedly for one llama_context. Count contexts, then account for every
// reservation instead of imposing a request-dependent buffer-record ceiling.
// This shape is qualified only for the locked Gemma embedding Metal pack.
bool _embeddingMetalBuffers(String log, int expectedLoads) {
  final contexts = RegExp(
    r'llama_context: constructing llama_context',
  ).allMatches(log).toList();
  final allocations = RegExp(
    r'(\w+):\s*(\S+) compute buffer size =\s*([0-9.]+) (?:MiB|MB)',
  ).allMatches(log).toList();
  if (contexts.length != expectedLoads ||
      allocations.length != 'compute buffer size'.allMatches(log).length) {
    return false;
  }
  var accounted = 0;
  for (var i = 0; i < contexts.length; i++) {
    final start = contexts[i].start;
    final end = i + 1 < contexts.length ? contexts[i + 1].start : log.length;
    final context = log.substring(start, end);
    final reservations = RegExp(
      r'sched_reserve: reserving \.\.\.[\s\S]*?'
      r'sched_reserve: reserve took[^\r\n]*',
    ).allMatches(context).toList();
    final projectors = RegExp(
      r'clip_ctx: CLIP using (\S+) backend[\s\S]*?'
      r'reserve_compute_meta: graph splits =[^\r\n]*',
    ).allMatches(context).toList();
    final projectorIdentities = projectors.map((p) {
      final types = RegExp(
        r'load_hparams: projector:\s*(\S+)',
      ).allMatches(p[0]!).map((m) => m[1]).join(',');
      return '${p[1]}:$types';
    });
    if (reservations.isEmpty ||
        reservations.length !=
            'sched_reserve: reserving ...'.allMatches(context).length ||
        projectors.length !=
            'clip_ctx: CLIP using '.allMatches(context).length ||
        projectorIdentities.join(',') != 'MTL0:gemma4v,MTL0:gemma4a') {
      return false;
    }
    for (final block in [...reservations, ...projectors]) {
      final records = allocations
          .where(
            (a) => a.start >= start + block.start && a.end <= start + block.end,
          )
          .toList();
      final owner = reservations.contains(block)
          ? 'sched_reserve'
          : 'reserve_compute_meta';
      if (records.where((a) => a[2] == 'MTL0').length != 1 ||
          records.any(
            (a) =>
                a[1] != owner ||
                !['MTL0', 'CPU'].contains(a[2]) ||
                (double.tryParse(a[3]!) ?? 0) <= 0,
          )) {
        return false;
      }
      accounted += records.length;
    }
  }
  // Includes CPU scratch buffers: they may accompany Metal, but a CPU-only
  // reservation cannot satisfy the per-block MTL0 requirement above.
  return accounted == allocations.length;
}

final _softwareRenderer = RegExp(
  r'llvmpipe|lavapipe|swiftshader|microsoft basic render driver|software rasterizer',
  caseSensitive: false,
);
final _softwareDevice = RegExp(
  r'\b(cpu|software|virtual)\b',
  caseSensitive: false,
);
final _hardwareVendor = RegExp(
  r'\b(NVIDIA|AMD|Radeon|Intel|Apple|Adreno|Mali|PowerVR|Immortalis|Xclipse|Qualcomm)\b',
  caseSensitive: false,
);

/// Whether every expected load passed exactly once and reported [backend].
bool _loadsReport(
  List<Map<String, dynamic>> cases,
  List<String> expectedIds,
  String backend,
) {
  final loads = cases
      .where((c) => expectedIds.contains(c['case_id']) && c['status'] == 'PASS')
      .toList();
  return expectedIds.isNotEmpty &&
      expectedIds.every(
        (id) => loads.where((c) => c['case_id'] == id).length == 1,
      ) &&
      loads.every((c) {
        final name = (c['diagnostics'] as Map?)?['backend_name'];
        return name is String && name.toLowerCase().contains(backend);
      });
}

/// LiteRT-LM tags whose sources were read for the two rules
/// [_inspectLiteRtGpu] rests on. Before adding a tag, re-read
/// `runtime/executor/llm_executor_settings_utils.cc` and LiteRT's
/// `litert/runtime/compiled_model.cc` at that tag's pins. A `-N` wrapper
/// rebuild is listed only once its upstream sources are confirmed unchanged.
/// v0.18.0-2 and v0.18.0-3 retain both source pins; their patches touch only
/// ASR sources and the conversation finish reason. v0.18.1 keeps the
/// LiteRT-LM source and moves LiteRT to `ca21dc99`, where both rules hold and
/// the undelegated-node count can only grow. v0.18.1-1 and v0.18.1-2 add only XNNPACK
/// CPU kernel patches to those sources. v0.18.1-3 changes only the Windows
/// runtime. v0.18.1-4 patches only LiteRT's CPU options identifier, which
/// `compiled_model.cc` reads only when the CPU accelerator is requested.
const _liteRtGpuOnlyDelegationTags = {
  '0.18.0',
  '0.18.0-1',
  '0.18.0-2',
  '0.18.0-3',
  '0.18.1',
  '0.18.1-1',
  '0.18.1-2',
  '0.18.1-3',
  '0.18.1-4',
};

/// A logcat `threadtime` record's tag:
/// `MM-DD HH:MM:SS.mmm PID TID L tag: message`.
final _logcatTag = RegExp(
  r'^\d\d-\d\d \d\d:\d\d:\d\d\.\d{3} +\d+ +\d+ [VDIWEF] ([^ :]+) *: ',
);

/// Load-time evidence that LiteRT-LM's main model was delegated to one
/// hardware WebGPU-on-Vulkan adapter on Android for every expected load.
///
/// The LiteRT-LM GPU executor requests the GPU accelerator alone, and LiteRT
/// then refuses to compile a model with an undelegated node, so one completed
/// GPU delegate initialization per expected load implies full delegation of
/// the main model. The delegate-kernel count is a consistency check on top of
/// that rule, not proof by itself. No generation request is observed, and the
/// embedding models LiteRT-LM loads beside the main model and any CPU engine
/// the process creates are outside this evidence.
///
/// [log] is logcat `threadtime` records, as collection retains them. Adapter
/// and delegate-kernel records count only under the `native` tag and
/// signature and environment records only under `litert`, as LiteRT-LM 0.18.0
/// logs them; the same text under another tag, such as a Dart `print` under
/// `flutter`, leaves placement unverified. Failure markers count under any
/// tag and are not exhaustive.
///
/// Accelerator registration records are ignored: a CPU engine logs them too.
/// Tags in [_liteRtOpenClDelegationTags] take [_inspectLiteRtOpenCl] instead.
/// Metal, desktop and Web logs have no qualified shape here.
Map<String, dynamic> _inspectLiteRtGpu(
  Map<String, dynamic> manifest,
  List<Map<String, dynamic>> cases,
  List<String> expectedIds,
  String log,
  Map<String, dynamic> result,
) {
  Map<String, dynamic> unverified(
    String reason, [
    Map<String, dynamic> details = const {},
  ]) => {...result, 'reason': reason, 'placement': 'unverified', ...details};

  final environment = manifest['environment'];
  if (environment is! Map ||
      environment['platform'] != 'android' ||
      environment['web'] != false) {
    return unverified(
      'LiteRT GPU placement evidence is defined only for Android WebGPU on Vulkan',
    );
  }
  final openCl = _liteRtOpenClDelegationTags.contains(
    environment['litert_tag'],
  );
  if (!openCl &&
      !_liteRtGpuOnlyDelegationTags.contains(environment['litert_tag'])) {
    return unverified(
      'LiteRT-LM tag is not source-qualified for GPU-only delegation',
    );
  }
  if (!_loadsReport(cases, expectedIds, 'gpu')) {
    return unverified(
      'expected load cases did not each pass once reporting the GPU backend',
    );
  }
  if (openCl) {
    return _inspectLiteRtOpenCl(expectedIds.length, log, result, unverified);
  }
  final expectedLoads = expectedIds.length;
  final lowered = log.toLowerCase();
  final failures = [
    for (final marker in liteRtGpuFailureMarkers)
      if (lowered.contains(marker.toLowerCase())) marker,
  ];
  final adapter = RegExp(
    r'Selected adapter: (([^,]+), arch=[^,]*, vendor=[^,]*, '
    r'backend=([^,]+), adapterType=([^,]+))$',
  );
  final loaded = RegExp(r'Loaded: num_subgraphs=\d+, num_signatures=(\d+)');
  final kernel = RegExp(
    r'Total \d+ external tensors are used for delegate inputs and outputs',
  );
  const created = 'Created a WebGPU environment.';

  // One window per engine load, opened by its adapter selection. The main
  // model's signature record is the last one before that selection and
  // declares more signatures than any other record in the log; the embedding
  // models' records follow the main model's delegate kernels.
  final adapters = <RegExpMatch>[];
  final signatures = <int?>[];
  final environments = <int>[];
  final kernels = <int>[];
  var adapterMentions = 0;
  var beforeFirstLoad = 0;
  var unusable = 0;
  var mostOtherSignatures = 0;
  int? pendingSignatures;
  for (final line in const LineSplitter().convert(log)) {
    final tag = _logcatTag.firstMatch(line)?[1];
    final selects = line.contains('Selected adapter:');
    final record = loaded.firstMatch(line);
    final count = record == null ? null : int.tryParse(record[1]!);
    final initialized = kernel.allMatches(line).length;
    final ready = created.allMatches(line).length;
    if (selects) adapterMentions++;
    if ((selects || initialized > 0) && tag != 'native' ||
        (record != null || ready > 0) && tag != 'litert' ||
        record != null && count == null) {
      unusable++;
      continue;
    }
    if (selects) {
      final match = adapter.firstMatch(line);
      if (match != null) {
        adapters.add(match);
        signatures.add(pendingSignatures);
        environments.add(0);
        kernels.add(0);
        pendingSignatures = null;
      }
    }
    if (count != null) {
      mostOtherSignatures = math.max(
        mostOtherSignatures,
        pendingSignatures ?? 0,
      );
      pendingSignatures = count;
    }
    if (adapters.isEmpty) {
      beforeFirstLoad += initialized + ready;
    } else {
      kernels.last += initialized;
      environments.last += ready;
    }
  }
  mostOtherSignatures = math.max(mostOtherSignatures, pendingSignatures ?? 0);
  final identities = {for (final match in adapters) match[1]!};
  final details = <String, dynamic>{
    'expected_loads': expectedLoads,
    'adapter': identities.length == 1 ? identities.single : null,
    'adapter_records': adapterMentions,
    'environment_records': created.allMatches(log).length,
    'signatures_per_load': signatures.toSet().length == 1
        ? signatures.first
        : null,
    'delegate_records': kernel.allMatches(log).length,
    'failure_markers': failures,
  };
  if (failures.isNotEmpty) {
    return unverified(
      'native log reports a GPU delegate failure or CPU fallback',
      details,
    );
  }
  if (unusable != 0) {
    return unverified(
      'GPU delegate records are malformed or were not logged under the '
      'native runtime tags',
      details,
    );
  }
  if (adapterMentions != expectedLoads ||
      adapters.length != expectedLoads ||
      identities.length != 1) {
    return unverified(
      'WebGPU adapter selection is missing, repeated or inconsistent across loads',
      details,
    );
  }
  final selected = adapters.first;
  if (selected[3] != 'Vulkan' ||
      !const ['Integrated GPU', 'Discrete GPU'].contains(selected[4]) ||
      !_hardwareVendor.hasMatch(selected[2]!) ||
      _softwareRenderer.hasMatch(selected[1]!) ||
      _softwareDevice.hasMatch(selected[1]!) ||
      RegExp('basic render', caseSensitive: false).hasMatch(selected[1]!)) {
    return unverified(
      'WebGPU adapter is not a recognized hardware Vulkan GPU',
      details,
    );
  }
  final perLoad = signatures.first;
  if (beforeFirstLoad != 0 ||
      perLoad == null ||
      perLoad < 1 ||
      perLoad <= mostOtherSignatures ||
      signatures.any((count) => count != perLoad) ||
      environments.any((count) => count != 1) ||
      kernels.any((count) => count != perLoad)) {
    return unverified(
      'WebGPU environment or delegate initialization records are incomplete or contradictory',
      details,
    );
  }
  return {
    ...result,
    'verified': true,
    'reason':
        'matching runtime diagnostics and a hardware WebGPU/Vulkan delegate '
        'initialized for all $perLoad main-model signatures of all '
        '$expectedLoads loads; per-request execution and embedding-model '
        'placement are unobserved',
    'placement': 'gpu_delegate_initialized_per_load_execution_unobserved',
    ...details,
  };
}

/// LiteRT-LM tags whose Android GPU accelerator logs the OpenCL device it
/// created (`OpenCL device: name=…, vendor=…, type=…`, added by the owner
/// runtime at `0.20.1-1`) and whose sources were read for the three rules
/// [_inspectLiteRtOpenCl] rests on, at LiteRT-LM `12e5b654` (`-1`, `-2`),
/// `e88157cd` (`-3`, `-4`, `-5`) and `5a1cfa11` (`0.20.2`), LiteRT
/// `28e1e805` and ML Drift `1b18771f`:
///
/// - `llm_executor_settings_utils.cc` requests the GPU accelerator alone, and
///   LiteRT's `compiled_model.cc` refuses a model with an undelegated node
///   when the CPU accelerator was not requested;
/// - `ml_drift_gpu_accelerator.cc` selects OpenCL whenever the device has a
///   GPU-type OpenCL device, else WebGPU;
/// - ML Drift's `cl_device.cc` and the OpenCL delegate use the first GPU-type
///   device of the first platform, and nothing in LiteRT-LM overrides it.
///
/// Before adding a tag, re-read those files at that tag's pins.
const _liteRtOpenClDelegationTags = {
  '0.20.1-1',
  '0.20.1-2',
  '0.20.1-3',
  '0.20.1-4',
  '0.20.1-5',
  '0.20.2',
};

/// Load-time evidence that LiteRT-LM's main model was delegated to one
/// hardware OpenCL GPU on Android for every expected load.
///
/// Source rules in [_liteRtOpenClDelegationTags] make a completed delegate
/// initialization per load imply full delegation. The device record is
/// logged once per engine load under `litert`, the delegate-kernel and
/// initialization records under `native`; each device record opens a load
/// window. Every window must hold the same positive number of kernel records
/// and as many initialization records. The count is a consistency check, not
/// proof: the models LiteRT-LM runs here log no signature count to compare
/// it with. No generation request is observed.
Map<String, dynamic> _inspectLiteRtOpenCl(
  int expectedLoads,
  String log,
  Map<String, dynamic> result,
  Map<String, dynamic> Function(String, [Map<String, dynamic>]) unverified,
) {
  final lowered = log.toLowerCase();
  final failures = [
    for (final marker in liteRtGpuFailureMarkers)
      if (lowered.contains(marker.toLowerCase())) marker,
  ];
  final device = RegExp(
    r'OpenCL device: (name=([^,]+), vendor=([^,]+), type=([A-Z_]+))$',
  );
  final kernel = RegExp(
    r'Total \d+ external tensors are used for delegate inputs and outputs',
  );
  final initialized = RegExp(
    r'Initializing OpenCL-based API from (?:serialized data|graph)\.$',
  );
  const webGpu = ['Selected adapter:', 'Created a WebGPU environment.'];

  final devices = <RegExpMatch>[];
  final kernels = <int>[];
  final initializations = <int>[];
  var deviceMentions = 0;
  var beforeFirstLoad = 0;
  var unusable = 0;
  for (final line in const LineSplitter().convert(log)) {
    final tag = _logcatTag.firstMatch(line)?[1];
    final names = line.contains('OpenCL device:');
    final delegates = kernel.allMatches(line).length;
    final starts = line.contains('Initializing OpenCL-based API') ? 1 : 0;
    if (names) deviceMentions++;
    if ((names && tag != 'litert') ||
        (delegates + starts > 0 && tag != 'native')) {
      unusable++;
      continue;
    }
    if (names) {
      final match = device.firstMatch(line);
      if (match == null) {
        unusable++;
        continue;
      }
      devices.add(match);
      kernels.add(0);
      initializations.add(0);
    }
    if (starts > 0 && !initialized.hasMatch(line)) unusable++;
    if (devices.isEmpty) {
      beforeFirstLoad += delegates + starts;
    } else {
      kernels.last += delegates;
      initializations.last += starts;
    }
  }
  final identities = {for (final match in devices) match[1]!};
  final details = <String, dynamic>{
    'expected_loads': expectedLoads,
    'gpu_api': 'OpenCL',
    'device': identities.length == 1 ? identities.single : null,
    'device_records': deviceMentions,
    'delegates_per_load': kernels.toSet().length == 1 ? kernels.first : null,
    'delegate_records': kernel.allMatches(log).length,
    'failure_markers': failures,
  };
  if (failures.isNotEmpty) {
    return unverified(
      'native log reports a GPU delegate failure or CPU fallback',
      details,
    );
  }
  if (webGpu.any(log.contains)) {
    return unverified(
      'WebGPU records have no source-qualified shape at this LiteRT-LM tag',
      details,
    );
  }
  if (unusable != 0) {
    return unverified(
      'GPU delegate records are malformed or were not logged under the '
      'native runtime tags',
      details,
    );
  }
  if (deviceMentions != expectedLoads ||
      devices.length != expectedLoads ||
      identities.length != 1) {
    return unverified(
      'OpenCL device record is missing, repeated or inconsistent across loads',
      details,
    );
  }
  final selected = devices.first;
  final identity = '${selected[2]} ${selected[3]}';
  if (selected[4] != 'GPU' ||
      !_hardwareVendor.hasMatch(identity) ||
      _softwareRenderer.hasMatch(identity) ||
      _softwareDevice.hasMatch(identity)) {
    return unverified(
      'OpenCL device is not a recognized hardware GPU',
      details,
    );
  }
  final perLoad = kernels.first;
  if (beforeFirstLoad != 0 ||
      perLoad < 1 ||
      kernels.any((count) => count != perLoad) ||
      initializations.any((count) => count != perLoad)) {
    return unverified(
      'OpenCL delegate initialization records are incomplete or contradictory',
      details,
    );
  }
  return {
    ...result,
    'verified': true,
    'reason':
        'matching runtime diagnostics and a hardware OpenCL GPU delegate '
        'initialized $perLoad times for each of all $expectedLoads loads; '
        'per-request execution and embedding-model placement are unobserved',
    'placement': 'gpu_delegate_initialized_per_load_execution_unobserved',
    ...details,
  };
}

Iterable<int?> _npuPlacementSchemas(Object? value) sync* {
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key == 'npu_placement') {
        final placement = entry.value;
        final schema = placement is Map ? placement['schema_version'] : null;
        yield schema is int ? schema : null;
      } else {
        yield* _npuPlacementSchemas(entry.value);
      }
    }
  } else if (value is List) {
    for (final item in value) {
      yield* _npuPlacementSchemas(item);
    }
  }
}

Map<String, dynamic> _inspectNpu(
  Map<String, dynamic> manifest,
  List<Map<String, dynamic>> cases,
  List<String> selected,
  Map<String, dynamic> result,
) {
  final profile = manifest['profile'] as Map;
  final target = profile['npu_target'] as Map? ?? {};
  final identity = (manifest['preparation'] as Map?)?['npu'] as Map? ?? {};
  final device = identity['device'] as Map? ?? {};
  final kit = identity['kit'] as Map? ?? {};
  final libraries = kit['libraries'] as Map? ?? {};
  final locks = target['libraries'] as Map? ?? {};
  final aliases = target['device_soc_models'] as List? ?? [];
  final recordedTag = (manifest['environment'] as Map?)?['litert_tag'];
  final identitiesMatch =
      locks.isNotEmpty &&
      kit['schema_version'] == 1 &&
      npuKitIdentityMatches(target, kit, runtimeTag: recordedTag) &&
      device['verified'] == true &&
      device['abi'] == target['abi'] &&
      device['android_api'] is int &&
      target['minimum_android_api'] is int &&
      (device['android_api'] as int) >=
          (target['minimum_android_api'] as int) &&
      aliases.any(
        (soc) => '$soc'.toLowerCase() == '${device['soc_model']}'.toLowerCase(),
      ) &&
      libraries.length == locks.length &&
      locks.entries.every((entry) {
        final value = libraries[entry.key];
        final lock = entry.value as Map;
        return value is Map &&
            value['bytes'] is int &&
            (value['bytes'] as int) > 0 &&
            RegExp(r'^[a-f0-9]{64}$').hasMatch('${value['sha256']}') &&
            (lock['sha256'] == null || value['sha256'] == lock['sha256']);
      });
  final usesPlacement = npuEvidenceKind(target) == placementAbi1;
  final schemas = usesPlacement
      ? _npuPlacementSchemas(cases).toSet()
      : const <int?>{};
  final schemaVersion = schemas.length == 1 ? schemas.single : null;
  if (usesPlacement && schemaVersion != 1 && schemaVersion != 2) {
    return {
      ...result,
      'reason': 'NPU placement records must use one supported schema version',
    };
  }
  final usesTurnIds = schemaVersion == 2;
  final version = (manifest['catalog'] as Map?)?['version'];
  final expected = selected.where(
    (id) => [
      'C03.raw',
      'C04.hello',
      'C04.arithmetic',
      'C06.history',
      'C06.history.public_system_wire',
      'C06.history.no_system',
      'C06.history.combined',
      'C08.cancel',
      if (usesPlacement && usesTurnIds && version is int && version >= 29)
        'C08.cancel.restart',
      'C09.reload',
      'C10.limit',
      'C12.recovery',
      'B01.warmup',
      'B01.1',
      'B01.2',
      'B01.3',
      'C09.reload.second',
      'C10.stop',
      'C12.guards',
      if (version is int && version >= 4) ...[
        'C02.generate',
        'C05.thinking',
        'C07.tools',
      ],
      if (version is int && version >= 5) ...[
        'C08.cancel.early',
        'C07.tools.auto_text',
      ],
    ].contains(id),
  );
  int? lastTurnId;
  final seenTurnIds = <int>{};
  final records = {for (final record in cases) record['case_id']: record};
  var valid = identitiesMatch;
  var proven = 0;
  List<int>? previous;
  for (final id in expected) {
    if (usesTurnIds &&
        const {
          'C09.reload',
          'C09.reload.second',
          'C12.guards',
          'C12.recovery',
        }.contains(id)) {
      lastTurnId = null;
      seenTurnIds.clear();
    }
    final record = records[id];
    if (record == null) {
      valid = false;
      continue;
    }
    final generations = switch (id) {
      'C08.cancel' => [
        record['uncancelled_control'],
        record,
        record['recovery'],
      ],
      'C08.cancel.restart' => [
        record['first'],
        switch (record['second']) {
          final Map second && {'cancel_requested': false} => second,
          _ => null,
        },
      ],
      'C10.stop' => [record['control'], record['stopped'], record['recovery']],
      // Schema 1 cannot associate the cancelled snapshot with the request.
      'C08.cancel.early' when usesPlacement => [
        if (usesTurnIds) record['cancelled'],
        switch (record['uncancelled_control']) {
          final Map control && {'cancel_requested': false} => control,
          _ => null,
        },
      ],
      'C12.guards' || 'C08.cancel.early' => [record['recovery']],
      'C05.thinking' => [
        for (var i = 0; i < 2; i++)
          record['trials'] is List && (record['trials'] as List).length > i
              ? (record['trials'] as List)[i]
              : null,
      ],
      'C07.tools' => [
        for (var i = 0; i < 3; i++) ...[
          record['trials'] is List && (record['trials'] as List).length > i
              ? (record['trials'] as List)[i]
              : null,
          if (i < 2)
            record['trials'] is List &&
                    (record['trials'] as List).length > i &&
                    (record['trials'] as List)[i] is Map
                ? ((record['trials'] as List)[i] as Map)['tool_result_followup']
                : null,
        ],
        record['recovery'],
      ],
      _ => [record],
    };
    final provenBeforeCase = proven;
    for (final generation in generations) {
      if (usesPlacement) {
        final evidence = generation is Map ? generation['npu_placement'] : null;
        if (evidence is! Map ||
            evidence['schema_version'] != schemaVersion ||
            evidence['abi'] != 1 ||
            evidence['compatibility'] is! String ||
            evidence['engine'] is! String ||
            evidence['turn'] is! String) {
          valid = false;
          continue;
        }
        int? turnId;
        var effectivePrevious = lastTurnId;
        if (usesTurnIds) {
          final recordedTurnId = evidence['turn_id'];
          final recordedPrevious = evidence['previous_turn_id'];
          if (!evidence.containsKey('turn_id') ||
              !evidence.containsKey('previous_turn_id') ||
              recordedTurnId != null && recordedTurnId is! int ||
              recordedPrevious != null && recordedPrevious is! int ||
              recordedTurnId is int && seenTurnIds.contains(recordedTurnId)) {
            valid = false;
            continue;
          }
          turnId = recordedTurnId as int?;
          if (recordedPrevious is int &&
              recordedPrevious > (effectivePrevious ?? 0)) {
            effectivePrevious = recordedPrevious;
          }
        }
        final output = generation as Map;
        final checked = npuPlacementEvidence(
          compatibility: evidence['compatibility'] as String,
          engine: evidence['engine'] as String,
          turn: evidence['turn'] as String,
          cancelRequested: output['cancel_requested'] == true,
          schemaVersion: schemaVersion as int,
          turnId: turnId,
          previousTurnId: effectivePrevious,
          allowAbsentOnEarlyCancel:
              id == 'C08.cancel.early' &&
              identical(generation, record['cancelled']) &&
              output['cancel_on_listen'] == true &&
              noOutputForEarlyNpuCancel(output),
        );
        if (checked['consistent'] != true) {
          valid = false;
          continue;
        }
        if (turnId != null) {
          seenTurnIds.add(turnId);
          lastTurnId = turnId;
        }
        if (checked['verified'] == true) proven++;
        continue;
      }
      final evidence = generation is Map ? generation['npu_execution'] : null;
      final before = evidence is Map ? evidence['before'] : null;
      final after = evidence is Map ? evidence['after'] : null;
      if (before is! List ||
          after is! List ||
          before.any((v) => v is! int) ||
          after.any((v) => v is! int)) {
        valid = false;
        continue;
      }
      final start = before.cast<int>();
      final end = after.cast<int>();
      final checked = npuGenerationEvidence(start, end);
      if (checked['verified'] != true ||
          (previous != null &&
              (start.length != 7 ||
                  List.generate(
                    5,
                    (i) => start[i + 1] < previous![i + 1],
                  ).any((v) => v)))) {
        valid = false;
      } else {
        proven++;
      }
      if (end.length == 7) previous = end;
    }
    if (usesPlacement && proven == provenBeforeCase) valid = false;
  }
  return {
    ...result,
    'verified': valid,
    'reason': valid
        ? usesPlacement
              ? 'Per-case terminal NPU participation; CPU partitions remain unknown'
              : 'Per-generation completed vendor calls; CPU partitions remain unknown'
        : 'Missing, inconsistent or failed per-generation NPU evidence/device identity',
    'placement': valid
        ? 'npu_participation_cpu_partitions_unknown'
        : 'unverified',
    'proven_generations': proven,
    'native_reference_only': profile['execution_path'] == 'native_c_api',
  };
}

final _webFrame = RegExp(
  r'^WEB_CONSOLE v1 (page|worker) ([0-9A-Fa-f-]+) '
  r'(?:log|info|warning|error|debug) (\S+) \| (.*)$',
);
final _webWorker = RegExp(
  r'^WEB_WORKER_(OPENED|CLOSED) ([0-9A-Fa-f-]+) (\S+)$',
);
final _webBridgePath = RegExp(
  r'^/webgpu_bridge/llama_webgpu_(?:bridge_worker|core(?:_mem64)?(?:_st)?)\.js$',
);
final _webEvent = RegExp(
  r'^LLAMADART_VALIDATION_EVENT ([0-9]{1,6}) ([0-9a-f]{64})$',
);
final _webOmitted = RegExp(
  r'^WEB_CONSOLE_OMITTED (?:page|worker) [0-9A-Fa-f-]+ '
  r'(?:log|info|warning|error|debug) [1-9]\d*$',
);
const _webBridgeWorker = '/webgpu_bridge/llama_webgpu_bridge_worker.js';
const _webRecovery = 'C12.recovery';
final _webMarker = RegExp(r'^LLAMADART_VALIDATION_RUN_(START|END) (\S+)$');
final _webFallback = RegExp(
  r'WebGPU is unavailable|loading on the WebAssembly CPU runtime|'
  r'CPU fallback|gpu_unavailable:|generation_recovery_cpu_applied|'
  r'core abort|Device lost!|Device error!',
  caseSensitive: false,
);
final _webPlacementLine = RegExp(
  r'ggml_webgpu: adapter_info:|llama_prepare_model_devices: using device WebGPU|'
  r'load_tensors: offloaded|WebGPU compute buffer size',
);
final _webAdapter = RegExp(
  r'^ggml_webgpu: adapter_info: vendor_id: \d+ \| vendor:\s*(.*?)\s*\| '
  r'architecture:\s*(.*?)\s*\| device_id: \d+ \| name:\s*(.*?)\s*\| '
  r'device_desc:\s*(.*?)\s*$',
);
final _webDevice = RegExp(
  r'^llama_prepare_model_devices: using device WebGPU \(WebGPU\) '
  r'\(unknown id\) - \d+ MiB free$',
);
final _webOffload = RegExp('^${_gpuOffload.pattern}\$');
final _webBuffer = RegExp(
  r'^sched_reserve:\s*WebGPU compute buffer size =\s*([0-9.]+) (?:MiB|MB)$',
);

Map<String, dynamic> _inspectWebGpu(
  Map<String, dynamic> manifest,
  List<Map<String, dynamic>> cases,
  List<Map<String, dynamic>> events,
  Map<int, String> journalEventDigests,
  List<String> expectedIds,
  Map<String, int> headContexts,
  bool mediaProjector,
  String log,
  Map<String, dynamic> result,
) {
  Map<String, dynamic> reject(String reason) => {...result, 'reason': reason};
  if ((manifest['environment'] as Map?)?['web'] != true ||
      !_loadsReport(cases, expectedIds, 'webgpu')) {
    return reject('Expected WebGPU load diagnostics are incomplete');
  }
  for (final record in cases) {
    final diagnostics = record['diagnostics'] as Map?;
    final metadata = diagnostics?['model_metadata'] as Map?;
    if (_webFallback.hasMatch(
      '${metadata?['llamadart.webgpu.runtime_notes'] ?? ''}',
    )) {
      return reject('WebGPU runtime reported fallback or device failure');
    }
  }
  for (final id in headContexts.keys) {
    final heads = cases.where(
      (c) => c['case_id'] == id && c['status'] == 'PASS',
    );
    final devices = [
      for (final head in heads)
        for (final evidence in [
          head,
          head['head_reload'],
          head['model_reload'],
        ])
          if (evidence is Map && evidence.containsKey('device_name'))
            evidence['device_name'],
    ];
    if (heads.length != 1 ||
        devices.length != headContexts[id] ||
        devices.any((device) => device != 'WebGPU: WebGPU')) {
      return reject('Decision head WebGPU placement evidence is incomplete');
    }
  }
  if (log.contains('\nWEB_CONSOLE_TRUNCATED ') ||
      log.startsWith('WEB_CONSOLE_TRUNCATED ') ||
      log.contains('\nWEB_CONSOLE_ERROR ') ||
      log.startsWith('WEB_CONSOLE_ERROR ')) {
    return reject('Web console capture was truncated or failed');
  }
  final journal = {
    for (final event in events)
      if (event['sequence'] is int) event['sequence'] as int: event,
  };
  final activeWorkers = <String, String>{};
  final openedWorkers = <String>{};
  final loadWorkers = <String, String>{};
  String? recoveryProbe;
  var recoveryStarted = false;
  final adapters = <String, String>{};
  final placements = <String, Map<String, List<String>>>{};
  final startedCases = <String>{};
  final finishedCases = <String>{};
  final verifiedOffloads = <String>[];
  final verifiedBuffers = <String>[];
  final verifiedVendors = <String>{};
  String? page;
  String? activeCase;
  var ended = false;
  var sequence = -1;
  for (final line in const LineSplitter().convert(log)) {
    if (line.isEmpty || _webOmitted.hasMatch(line)) continue;
    final lifecycle = _webWorker.firstMatch(line);
    if (lifecycle != null) {
      final id = lifecycle[2]!;
      final path = lifecycle[3]!;
      if (lifecycle[1] == 'OPENED') {
        if (!openedWorkers.add(id)) {
          return reject('Duplicate Web worker identity');
        }
        final loadCase = activeCase;
        if (path == _webBridgeWorker &&
            loadCase != null &&
            expectedIds.contains(loadCase)) {
          if (loadCase == _webRecovery && !recoveryStarted) {
            if (recoveryProbe != null) {
              return reject(
                'More than one worker opened for the recovery probe',
              );
            }
            recoveryProbe = id;
          } else {
            if (loadWorkers.containsKey(loadCase)) {
              return reject(
                'More than one bridge worker opened during $loadCase',
              );
            }
            loadWorkers[loadCase] = id;
          }
        }
        activeWorkers[id] = path;
      } else if (activeWorkers.remove(id) != path) {
        return reject('Unknown Web worker closed');
      }
      continue;
    }
    final frame = _webFrame.firstMatch(line);
    if (frame == null) return reject('Invalid Web console frame');
    final source = frame[1]!;
    final id = frame[2]!;
    final path = frame[3]!;
    final message = frame[4]!;
    final marker = _webMarker.firstMatch(message);
    if (marker == null && message.startsWith('LLAMADART_VALIDATION_RUN_')) {
      return reject('Invalid Web console run boundary');
    }
    if (marker != null) {
      if (source != 'page' ||
          path != '/' ||
          marker[2] != manifest['run_id'] ||
          (marker[1] == 'START'
              ? page != null
              : page != id || ended || activeCase != null)) {
        return reject(
          'Web console run identity or boundaries do not match the journal',
        );
      }
      page = id;
      ended = marker[1] == 'END';
      continue;
    }
    final inRun = page != null && !ended;
    if (message == 'WEB_MALFORMED_PLACEMENT') {
      return reject('Malformed WebGPU placement or failure record');
    }
    if (message.startsWith('LLAMADART_VALIDATION_EVENT')) {
      if (!inRun || source != 'page' || id != page || path != '/') {
        return reject('Web console journal event is outside its page and run');
      }
      final compact = _webEvent.firstMatch(message);
      if (compact == null) return reject('Invalid Web console journal event');
      final eventSequence = int.parse(compact[1]!);
      final bound = journal[eventSequence];
      if (bound == null ||
          compact[2] !=
              (journalEventDigests[eventSequence] ??
                  sha256.convert(utf8.encode(jsonEncode(bound))).toString())) {
        return reject('Web console event contradicts the journal');
      }
      if (eventSequence <= sequence) {
        return reject(
          'Web console journal events are duplicated or out of order',
        );
      }
      sequence = eventSequence;
      final caseId = bound['case_id'];
      switch (bound['type']) {
        case 'case_start':
          if (activeCase != null ||
              caseId is! String ||
              !startedCases.add(caseId)) {
            return reject('Web console case windows overlap or repeat');
          }
          activeCase = caseId;
        case 'load_start':
          if (caseId != _webRecovery ||
              activeCase != caseId ||
              recoveryStarted) {
            return reject(
              'WebGPU recovery did not finish its missing-model probe',
            );
          }
          recoveryStarted = true;
        case 'case' when activeCase == caseId && activeCase != null:
          if (expectedIds.contains(activeCase)) {
            final worker = loadWorkers[activeCase];
            if (worker == null || activeWorkers[worker] != _webBridgeWorker) {
              return reject(
                'WebGPU load worker was not open at the end of $activeCase',
              );
            }
          }
          finishedCases.add(activeCase);
          activeCase = null;
      }
      continue;
    }
    if (inRun &&
        (message == 'WEB_RUNTIME_FAILURE' || _webFallback.hasMatch(message))) {
      return reject('Web console reported fallback or device failure');
    }
    final isPlacement = _webPlacementLine.hasMatch(message);
    final isProjectorBuffer = _projectorOwnedBuffer.hasMatch(message);
    if ((isPlacement || isProjectorBuffer) &&
        (!inRun ||
            activeCase == null ||
            source != 'worker' ||
            !_webBridgePath.hasMatch(path) ||
            activeWorkers[id] != path)) {
      return reject(
        'WebGPU placement line is outside its bridge worker and load window',
      );
    }
    if (!inRun || activeCase == null) continue;
    if (id == recoveryProbe &&
        (isPlacement || message.contains('CPU compute buffer size')) &&
        (recoveryStarted ||
            !message.startsWith('ggml_webgpu: adapter_info:'))) {
      // Chrome can deliver the probe's detach after the successful load.
      // The rejected attempt can only report adapter discovery before retry.
      return reject('Missing-model probe produced WebGPU placement evidence');
    }
    final adapter = _webAdapter.firstMatch(message);
    if (adapter != null) {
      final identity = [
        adapter[1]!,
        adapter[2]!,
        adapter[3]!,
        adapter[4]!,
      ].where((field) => field.isNotEmpty).join(' ');
      if (!_hardwareVendor.hasMatch(identity) ||
          _softwareRenderer.hasMatch(identity) ||
          _softwareDevice.hasMatch(identity) ||
          adapters.containsKey(id) && adapters[id] != identity) {
        return reject(
          'WebGPU adapter is software, contradictory, or unrecognized',
        );
      }
      adapters[id] = identity;
      continue;
    }
    if (message.contains('ggml_webgpu: adapter_info:')) {
      return reject('Invalid WebGPU adapter record');
    }
    if (isPlacement ||
        isProjectorBuffer ||
        mediaProjector &&
            expectedIds.contains(activeCase) &&
            _webBridgePath.hasMatch(path)) {
      (placements[activeCase] ??= {})[id] ??= [];
      placements[activeCase]![id]!.add(message);
    }
  }
  final requiredCases = {...expectedIds, ...headContexts.keys};
  if (!ended || !finishedCases.containsAll(requiredCases)) {
    return reject('Web console did not capture every required case window');
  }
  if (startedCases.where(expectedIds.contains).join(',') !=
      expectedIds.join(',')) {
    return reject('Web console load order contradicts the profile');
  }
  String? loadedWorker;
  for (final caseId in startedCases) {
    final load = expectedIds.contains(caseId);
    final heads = headContexts[caseId] ?? 0;
    if (heads > 0 && loadedWorker == null) {
      return reject('WebGPU decision head has no preceding model load');
    }
    final workers = placements[caseId] ?? const <String, List<String>>{};
    final worker = loadWorkers[caseId];
    if (load && worker == null) {
      return reject('WebGPU load has missing or conflicting worker evidence');
    }
    final expectedBuffers = <String, int>{
      if (heads > 0 && loadedWorker != null) loadedWorker: load ? 1 : heads,
      ?worker: heads == 0 ? 1 : heads,
    };
    for (final id in {...workers.keys, ...expectedBuffers.keys}) {
      final messages = workers[id] ?? const <String>[];
      final devices = messages.where(_webDevice.hasMatch).length;
      final offloads = messages.map(_webOffload.firstMatch).nonNulls.toList();
      final buffers = messages.map(_webBuffer.firstMatch).nonNulls.toList();
      final ownsLoad = id == worker;
      if (adapters[id] == null ||
          devices != (ownsLoad ? 1 : 0) ||
          offloads.length != (ownsLoad ? 1 : 0) ||
          offloads.any((record) {
            final count = int.tryParse(record[1]!) ?? 0;
            return count <= 0 || count > (int.tryParse(record[2]!) ?? 0);
          }) ||
          buffers.length != (expectedBuffers[id] ?? 0) ||
          buffers.any((record) {
            final size = double.tryParse(record[1]!) ?? 0;
            return !size.isFinite || size <= 0;
          }) ||
          messages.where(_webPlacementLine.hasMatch).length !=
              devices +
                  offloads.length +
                  buffers.length +
                  (mediaProjector && ownsLoad ? 1 : 0) ||
          (mediaProjector && ownsLoad
              ? !_mtmdLoads(
                  messages.join('\n'),
                  device: 'WebGPU',
                  backendDevice: 'WebGPU: WebGPU',
                  projectors: const ['qwen3vl_merger'],
                  repeatedReservations: false,
                )
              : _projectorOwnedBuffer.hasMatch(messages.join('\n')))) {
        return reject(
          'WebGPU device, offload or compute records are incomplete or contradictory for $caseId',
        );
      }
      verifiedOffloads.addAll(offloads.map((record) => record[0]!));
      verifiedBuffers.addAll(buffers.map((record) => record[0]!));
      if (ownsLoad) {
        verifiedVendors.add(
          _hardwareVendor.firstMatch(adapters[id]!)![0]!.toLowerCase(),
        );
      }
    }
    if (load) loadedWorker = worker;
  }
  return {
    ...result,
    'verified': true,
    'reason':
        'Hardware WebGPU placement verified for all ${expectedIds.length} loads',
    'expected_loads': expectedIds.length,
    'adapter_vendors': verifiedVendors.toList()..sort(),
    'offload_records': verifiedOffloads,
    'compute_records': verifiedBuffers,
  };
}
