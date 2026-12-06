import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:llamadart/llamadart.dart';

import 'image_catalog.dart';

/// Every [imageCapabilityFields] member of [capabilities].
Map<String, Object?> imageCapabilitySnapshot(
  ImageGenerationCapabilities capabilities,
) => {
  'isSupported': capabilities.isSupported,
  'unsupportedReason': capabilities.unsupportedReason,
  'backendName': capabilities.backendName,
  'deviceNames': [...capabilities.deviceNames],
  'runtimeVersion': capabilities.runtimeVersion,
  'modelVersion': capabilities.modelVersion,
  'supportsCancellation': capabilities.supportsCancellation,
  'maxConcurrentTasks': capabilities.maxConcurrentTasks,
};

bool _sameJson(Object? left, Object? right) =>
    jsonEncode(left) == jsonEncode(right);

/// The exact `runtime` (`ImageGenerationEngine.checkRuntime`), `loaded` and
/// `disposed` snapshots for [backend] on [host], or null when the host or
/// backend is not pinned in [imageCapabilityFixture].
Map<String, Map<String, Object?>>? expectedImageCapabilities({
  required String backend,
  required String host,
}) {
  final hosts = imageCapabilityFixture['hosts']! as Map;
  final loadedNames = imageCapabilityFixture['loaded_backend_names']! as Map;
  final pinned = hosts[host];
  final loadedName = loadedNames[backend];
  if (pinned is! Map || loadedName is! String) return null;
  Map<String, Object?> supported(String backendName, String? modelVersion) => {
    'isSupported': true,
    'unsupportedReason': null,
    'backendName': backendName,
    'deviceNames': pinned['device_names'],
    'runtimeVersion': imageCapabilityFixture['runtime_version'],
    'modelVersion': modelVersion,
    'supportsCancellation': true,
    'maxConcurrentTasks': 1,
  };
  return {
    'runtime': supported(pinned['runtime_backend_name'] as String, null),
    'loaded': supported(
      loadedName,
      imageCapabilityFixture['model_version'] as String,
    ),
    'disposed': {
      'isSupported': false,
      'unsupportedReason': imageCapabilityFixture['disposed_reason'],
      'backendName': null,
      'deviceNames': <String>[],
      'runtimeVersion': null,
      'modelVersion': null,
      'supportsCancellation': false,
      'maxConcurrentTasks': 0,
    },
  };
}

/// Problems with a recorded `I01.capabilities` check for [backend] on
/// [host]; empty when every field of every snapshot is the pinned value.
List<String> imageCapabilityProblems(
  Map<String, Object?> evidence, {
  required String backend,
  required String host,
}) {
  final expected = expectedImageCapabilities(backend: backend, host: host);
  if (expected == null) return ['No pinned image capabilities for $host'];
  final problems = <String>[];
  if (evidence['catalog_version'] != imageCapabilityCatalogVersion) {
    problems.add('Wrong image capability catalog version');
  }
  if (!_sameJson(evidence['fields'], imageCapabilityFields)) {
    problems.add('Capability field inventory differs');
  }
  final snapshots = evidence['snapshots'];
  if (snapshots is! Map ||
      !_sameJson(
        ([...snapshots.keys.map((key) => '$key')]..sort()),
        [...expected.keys]..sort(),
      )) {
    return [...problems, 'Capability snapshots differ'];
  }
  for (final MapEntry(key: name, value: want) in expected.entries) {
    final actual = snapshots[name];
    if (actual is! Map ||
        !_sameJson(
          ([...actual.keys.map((key) => '$key')]..sort()),
          [...imageCapabilityFields]..sort(),
        )) {
      problems.add('$name snapshot fields differ');
      continue;
    }
    for (final field in imageCapabilityFields) {
      if (!actual.containsKey(field) ||
          !_sameJson(actual[field], want[field])) {
        problems.add('$name.$field differs');
      }
    }
  }
  return problems;
}

final _sha256 = RegExp(r'^[0-9a-f]{64}$');

/// The size and 8-bit RGB pixels of [png], or null when it is not a
/// decodable non-palette 8-bit RGB PNG.
({int width, int height, Uint8List rgb})? decodeRgbPng(Uint8List png) {
  final img.Image? image;
  try {
    image = img.decodePng(png);
  } catch (_) {
    return null;
  }
  if (image == null ||
      image.hasPalette ||
      image.numChannels != 3 ||
      image.format != img.Format.uint8) {
    return null;
  }
  return (
    width: image.width,
    height: image.height,
    rgb: image.getBytes(order: img.ChannelOrder.rgb),
  );
}

/// The number of distinct RGB colors in packed 3-channel [pixels].
int distinctRgbColors(Uint8List pixels) {
  final seen = Uint32List(1 << 19);
  var count = 0;
  for (var i = 0; i + 2 < pixels.length; i += 3) {
    final color = pixels[i] << 16 | pixels[i + 1] << 8 | pixels[i + 2];
    final bit = 1 << (color & 31);
    if (seen[color >> 5] & bit == 0) {
      seen[color >> 5] |= bit;
      count++;
    }
  }
  return count;
}

/// Problems with a recorded `I02.generate` check on [backend], verified
/// against the generated [pngs] in run order: the engine must report the
/// loaded backend and each pinned seed, each run one image whose PNG decodes
/// to the requested 8-bit RGB size with the recorded pixel digest and color
/// count (at least `min_distinct_colors`), the repeated seed the same decoded
/// pixels and the other seed different ones.
List<String> imageGenerationProblems(
  Map<String, Object?> evidence, {
  required String backend,
  required List<Uint8List> pngs,
}) {
  final problems = <String>[];
  final fixture = imageGenerationFixture;
  if (!_sameJson(evidence['request'], {
    for (final key in [
      'prompt',
      'width',
      'height',
      'steps',
      'guidance_scale',
      'sampler',
      'scheduler',
    ])
      key: fixture[key],
  })) {
    problems.add('Generation request differs');
  }
  final loadedNames = imageCapabilityFixture['loaded_backend_names']! as Map;
  final engineName = evidence['engine_backend_name'];
  if (engineName is! String || engineName != loadedNames[backend]) {
    problems.add('Generation engine backend differs');
  }
  final runs = evidence['runs'];
  final seeds = fixture['seeds']! as List;
  if (runs is! List || runs.length != seeds.length) {
    return [...problems, 'Generation runs differ'];
  }
  if (pngs.length != seeds.length) {
    return [...problems, 'Generated PNGs differ'];
  }
  final hashes = <String>[];
  for (var index = 0; index < runs.length; index++) {
    final run = runs[index];
    if (run is! Map) {
      problems.add('Run $index is malformed');
      continue;
    }
    final pixels = run['pixel_sha256'];
    final png = run['png_sha256'];
    final colors = run['distinct_colors'];
    final pngBytes = run['png_bytes'];
    final elapsed = run['elapsed_ms'];
    if (run['seed'] != seeds[index] ||
        run['images'] != 1 ||
        run['width'] != fixture['width'] ||
        run['height'] != fixture['height'] ||
        run['channels'] != fixture['channels'] ||
        pixels is! String ||
        !_sha256.hasMatch(pixels) ||
        png is! String ||
        !_sha256.hasMatch(png) ||
        pngBytes is! int ||
        pngBytes <= 0 ||
        colors is! int ||
        colors < (fixture['min_distinct_colors']! as int) ||
        elapsed is! num ||
        !elapsed.isFinite ||
        elapsed < 0) {
      problems.add('Run $index differs');
      continue;
    }
    final file = pngs[index];
    if (file.length != pngBytes || sha256.convert(file).toString() != png) {
      problems.add('Run $index PNG differs');
      continue;
    }
    final decoded = decodeRgbPng(file);
    if (decoded == null ||
        decoded.width != fixture['width'] ||
        decoded.height != fixture['height'] ||
        sha256.convert(decoded.rgb).toString() != pixels ||
        distinctRgbColors(decoded.rgb) != colors) {
      problems.add('Run $index decoded pixels differ');
      continue;
    }
    hashes.add(pixels);
  }
  if (hashes.length == seeds.length &&
      (hashes[0] != hashes[1] || hashes[2] == hashes[0])) {
    problems.add('Seeded pixels are not reproducible and distinct');
  }
  return problems;
}

Map<String, Object?>? _check(Object? checks, String id) {
  final matches = checks is List
      ? checks.whereType<Map>().where((check) => check['id'] == id)
      : const <Map>[];
  return matches.length == 1 ? Map.from(matches.single) : null;
}

/// Problems with a written `image-results.json` and its generated [pngs]:
/// both cases must be recorded once, pass, and verify again here for the
/// backend [imageCapabilityProfileBackends] pins to its profile and its host.
List<String> verifyImageCapabilityJournal(
  Map<String, Object?> report, {
  required List<Uint8List> pngs,
}) {
  final host = report['host'];
  final profile = report['profile'];
  final backend = profile is Map
      ? imageCapabilityProfileBackends[profile['id']]
      : null;
  if (host is! String || profile is! Map || backend == null) {
    return ['Image journal names no locked profile or host'];
  }
  final problems = <String>[];
  if (report['kind'] != 'image_capability_validation' ||
      report['catalog_version'] != imageCapabilityCatalogVersion ||
      report['backend'] != backend ||
      !_sameJson(imageProfileCaseIds(profile), [
        for (final definition in imageCapabilityCases) definition.id,
      ])) {
    problems.add('Image journal identity differs');
  }
  for (final (id, verify) in [
    (
      'I01.capabilities',
      (Map<String, Object?> check) =>
          imageCapabilityProblems(check, backend: backend, host: host),
    ),
    (
      'I02.generate',
      (Map<String, Object?> check) =>
          imageGenerationProblems(check, backend: backend, pngs: pngs),
    ),
  ]) {
    final check = _check(report['checks'], id);
    if (check == null) {
      problems.add('$id is not recorded');
      continue;
    }
    final found = verify(check);
    problems.addAll(found);
    if (check['status'] != 'PASS' ||
        check['predicate_passed'] != true ||
        !_sameJson(check['problems'], found)) {
      problems.add('Recorded $id verdict differs');
    }
  }
  return problems;
}
