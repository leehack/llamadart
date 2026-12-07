import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/image_runner.dart';
import 'package:test/test.dart';

const host = 'macos_arm64';

Map<String, Object?> copy(Map<String, Object?> value) =>
    jsonDecode(jsonEncode(value)) as Map<String, Object?>;

Map<String, dynamic> profile(String id) =>
    jsonDecode(File('assets/image_profiles/$id.json').readAsStringSync())
        as Map<String, dynamic>;

ImageGenerationCapabilities capabilitiesOf(Map<String, Object?> snapshot) =>
    ImageGenerationCapabilities(
      isSupported: snapshot['isSupported']! as bool,
      unsupportedReason: snapshot['unsupportedReason'] as String?,
      backendName: snapshot['backendName'] as String?,
      deviceNames: (snapshot['deviceNames']! as List).cast<String>(),
      runtimeVersion: snapshot['runtimeVersion'] as String?,
      modelVersion: snapshot['modelVersion'] as String?,
      supportsCancellation: snapshot['supportsCancellation']! as bool,
      maxConcurrentTasks: snapshot['maxConcurrentTasks']! as int,
    );

Map<String, Object?> capabilityEvidence(String backend) => copy({
  'catalog_version': imageCapabilityCatalogVersion,
  'fields': imageCapabilityFields,
  'snapshots': expectedImageCapabilities(backend: backend, host: host),
});

/// Deterministic RGB pixels of a 512x512 image for [seed].
Uint8List seededPixels(int seed, {int width = 512, int height = 512}) {
  final pixels = Uint8List(width * height * 3);
  for (var i = 0; i < pixels.length; i++) {
    final value = (i + 1) * 0x9E3779B1 + seed * 0x85EBCA77;
    pixels[i] = (value ^ (value >> 15) ^ (value >> 29)) & 0xff;
  }
  return pixels;
}

final _pngs = <int, Uint8List>{};

/// The PNG of [seededPixels] for [seed].
Uint8List seededPng(int seed) => _pngs.putIfAbsent(
  seed,
  () => GeneratedImage(
    width: 512,
    height: 512,
    channels: 3,
    pixels: seededPixels(seed),
  ).toPng(),
);

/// The PNGs genuine [generationEvidence] for [backend] records.
List<Uint8List> generationPngs(String backend) => [
  for (final seed in imageGenerationFixture['seeds']! as List<int>)
    seededPng(seed + (backend == 'metal' ? 100 : 0)),
];

/// Genuine `I02.generate` evidence for [backend] over [generationPngs].
Map<String, Object?> generationEvidence({String backend = 'cpu'}) {
  final fixture = imageGenerationFixture;
  final pngs = generationPngs(backend);
  final seeds = fixture['seeds']! as List<int>;
  return copy({
    'request': {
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
    },
    'engine_backend_name':
        (imageCapabilityFixture['loaded_backend_names']! as Map)[backend],
    'runs': [
      for (final (index, seed) in seeds.indexed)
        {
          'seed': seed,
          'images': 1,
          'width': 512,
          'height': 512,
          'channels': 3,
          'pixel_sha256': sha256
              .convert(seededPixels(seed + (backend == 'metal' ? 100 : 0)))
              .toString(),
          'distinct_colors': distinctRgbColors(
            seededPixels(seed + (backend == 'metal' ? 100 : 0)),
          ),
          'png_sha256': sha256.convert(pngs[index]).toString(),
          'png_bytes': pngs[index].length,
          'elapsed_ms': 1500.0,
        },
    ],
  });
}

Object? wellFormedWrong(Object? value) => switch (value) {
  bool() => !value,
  int() => value + 1,
  String() => '${value}x',
  List() when value.isEmpty => ['CPU'],
  List() => value.sublist(1),
  null => 'unexpected',
  _ => throw ArgumentError('$value'),
};

Object? malformed(Object? value) => value is String ? 1 : '$value';

/// Fake public image API; [runtime], [loaded] and [disposed] are its
/// capability snapshots, and each seed's pixels are derived from the seed.
class FakeImage implements ImageValidationAdapter {
  FakeImage(String backend)
    : runtime = expectedImageCapabilities(
        backend: backend,
        host: host,
      )!['runtime']!,
      loaded = expectedImageCapabilities(
        backend: backend,
        host: host,
      )!['loaded']!,
      disposed = expectedImageCapabilities(
        backend: backend,
        host: host,
      )!['disposed']!;
  Map<String, Object?> runtime;
  Map<String, Object?> loaded;
  Map<String, Object?> disposed;
  final calls = <String>[];
  final requests = <ImageGenerationRequest>[];
  bool failLoad = false;
  bool ignoreSeed = false;
  bool isDisposed = false;

  /// Added to the requested seed by the engine and reported in the result.
  int seedOffset = 0;

  /// Added to the seed that derives the pixels, as another backend would.
  int pixelSalt = 0;

  /// Replaces the encoder output of each generated image.
  Uint8List? png;

  @override
  Future<ImageGenerationCapabilities> checkRuntime() async {
    calls.add('runtime');
    return capabilitiesOf(runtime);
  }

  @override
  Future<void> load() async {
    calls.add('load');
    if (failLoad) throw StateError('load failure');
  }

  @override
  Future<ImageGenerationCapabilities> capabilities() async {
    calls.add('capabilities');
    return capabilitiesOf(isDisposed ? disposed : loaded);
  }

  @override
  Future<ImageGenerationResult> generate(ImageGenerationRequest request) async {
    calls.add('generate');
    requests.add(request);
    final seed = ignoreSeed ? 1 : request.seed! + seedOffset;
    final pixels = seededPixels(
      seed + pixelSalt,
      width: request.width!,
      height: request.height!,
    );
    return ImageGenerationResult(
      images: [
        _Image(
          width: request.width!,
          height: request.height!,
          pixels: pixels,
          png: png,
        ),
      ],
      seed: seed,
      elapsed: Duration.zero,
    );
  }

  @override
  Future<void> dispose() async {
    calls.add('dispose');
    isDisposed = true;
  }
}

/// A generated image whose encoder returns [png] when given.
class _Image extends GeneratedImage {
  const _Image({
    required super.width,
    required super.height,
    required super.pixels,
    this.png,
  }) : super(channels: 3);

  final Uint8List? png;

  @override
  Uint8List toPng() => png ?? super.toPng();
}

void main() {
  test('the catalog declares both cases and pins the locked SDXS model', () {
    expect(
      [for (final definition in imageCapabilityCases) definition.id],
      ['I01.capabilities', 'I02.generate'],
    );
    for (final definition in imageCapabilityCases) {
      expect(definition.features, ['image_capabilities']);
      expect(definition.fixtures, ['image_capabilities']);
    }
    expect(imageCapabilityFields, [
      'isSupported',
      'unsupportedReason',
      'backendName',
      'deviceNames',
      'runtimeVersion',
      'modelVersion',
      'supportsCancellation',
      'maxConcurrentTasks',
    ]);
    for (final id in ['image-sdxs-cpu', 'image-sdxs-metal']) {
      final model = profile(id)['model'] as Map;
      expect(model['sha256'], imageCapabilityFixture['model_sha256']);
      expect(model['bytes'], imageCapabilityFixture['model_bytes']);
      expect(imageProfileCaseIds(profile(id)), [
        'I01.capabilities',
        'I02.generate',
      ]);
    }
    for (final file in Directory('assets/image_profiles').listSync()) {
      final id = file.uri.pathSegments.last.replaceAll('.json', '');
      if (id.startsWith('image-settings-')) {
        expect(imageProfileCaseIds(profile(id)), isEmpty, reason: id);
      }
    }
    expect(imageCapabilityProfileBackends, {
      'image-sdxs-cpu': 'cpu',
      'image-sdxs-metal': 'metal',
    });
    for (final change in <void Function(Map<String, dynamic>)>[
      (data) => data['schema_version'] = 2,
      (data) => data['runtime'] = 'gguf',
      (data) => data['backend'] = 'vulkan',
      (data) => data['backend'] = 'metal',
      (data) => data['id'] = 'image-sdxs-metal',
      (data) => data['id'] = 'image-settings-cpu',
      (data) => data.remove('id'),
      (data) => data['suite'] = 'settings-comparison',
      (data) => data['model']['kind'] = 'raw',
      (data) => data['model']['sha256'] = '0' * 64,
      (data) => data['model']['bytes'] = 1,
      (data) => data.remove('model'),
    ]) {
      final forged = profile('image-sdxs-cpu');
      change(forged);
      expect(imageProfileCaseIds(forged), isEmpty);
    }
    // The Metal profile cannot select its cases on another backend.
    for (final backend in ['cpu', 'vulkan']) {
      expect(
        imageProfileCaseIds({
          ...profile('image-sdxs-metal'),
          'backend': backend,
        }),
        isEmpty,
      );
    }
  });

  test('snapshots record every capability member', () {
    const base = ImageGenerationCapabilities(isSupported: false);
    final baseline = imageCapabilitySnapshot(base);
    expect(baseline.keys, imageCapabilityFields);
    for (final (field, capabilities) in [
      ('isSupported', const ImageGenerationCapabilities(isSupported: true)),
      (
        'unsupportedReason',
        const ImageGenerationCapabilities(
          isSupported: false,
          unsupportedReason: 'r',
        ),
      ),
      (
        'backendName',
        const ImageGenerationCapabilities(isSupported: false, backendName: 'b'),
      ),
      (
        'deviceNames',
        const ImageGenerationCapabilities(
          isSupported: false,
          deviceNames: ['CPU'],
        ),
      ),
      (
        'runtimeVersion',
        const ImageGenerationCapabilities(
          isSupported: false,
          runtimeVersion: 'v',
        ),
      ),
      (
        'modelVersion',
        const ImageGenerationCapabilities(
          isSupported: false,
          modelVersion: 'm',
        ),
      ),
      (
        'supportsCancellation',
        const ImageGenerationCapabilities(
          isSupported: false,
          supportsCancellation: true,
        ),
      ),
      (
        'maxConcurrentTasks',
        const ImageGenerationCapabilities(
          isSupported: false,
          maxConcurrentTasks: 1,
        ),
      ),
    ]) {
      final snapshot = imageCapabilitySnapshot(capabilities);
      expect(
        [
          for (final name in imageCapabilityFields)
            if (jsonEncode(snapshot[name]) != jsonEncode(baseline[name])) name,
        ],
        [field],
      );
    }
  });

  test('pinned snapshots match the observed macOS arm64 runtime', () {
    final cpu = expectedImageCapabilities(backend: 'cpu', host: host)!;
    final metal = expectedImageCapabilities(backend: 'metal', host: host)!;
    expect(cpu['runtime'], {
      'isSupported': true,
      'unsupportedReason': null,
      'backendName': 'MTL0',
      'deviceNames': ['MTL0', 'BLAS', 'CPU'],
      'runtimeVersion': 'unknown',
      'modelVersion': null,
      'supportsCancellation': true,
      'maxConcurrentTasks': 1,
    });
    expect(cpu['loaded']!['backendName'], 'CPU');
    expect(metal['loaded']!['backendName'], 'MTL0');
    expect(cpu['loaded']!['modelVersion'], 'SDXS (512-DS)');
    expect(cpu['disposed'], {
      'isSupported': false,
      'unsupportedReason': 'The ImageGenerationEngine is disposed.',
      'backendName': null,
      'deviceNames': <String>[],
      'runtimeVersion': null,
      'modelVersion': null,
      'supportsCancellation': false,
      'maxConcurrentTasks': 0,
    });
    expect(
      expectedImageCapabilities(backend: 'cpu', host: 'linux_x64'),
      isNull,
    );
    expect(expectedImageCapabilities(backend: 'vulkan', host: host), isNull);
    for (final backend in ['cpu', 'metal']) {
      expect(
        imageCapabilityProblems(
          capabilityEvidence(backend),
          backend: backend,
          host: host,
        ),
        isEmpty,
      );
    }
    expect(
      imageCapabilityProblems(
        capabilityEvidence('cpu'),
        backend: 'cpu',
        host: 'linux_x64',
      ),
      ['No pinned image capabilities for linux_x64'],
    );
  });

  test('every recorded capability field rejects forged receipts', () {
    for (final backend in ['cpu', 'metal']) {
      final genuine = capabilityEvidence(backend);
      final other = capabilityEvidence(backend == 'cpu' ? 'metal' : 'cpu');
      final snapshots = genuine['snapshots']! as Map<String, Object?>;
      for (final MapEntry(key: name, value: raw) in snapshots.entries) {
        final snapshot = raw! as Map<String, Object?>;
        for (final field in imageCapabilityFields) {
          final alternatives = [
            for (final source in [
              ...(other['snapshots']! as Map).values,
              ...snapshots.values,
            ])
              if (jsonEncode((source as Map)[field]) !=
                  jsonEncode(snapshot[field]))
                source[field],
          ];
          for (final (label, forged) in [
            ('wrong', wellFormedWrong(snapshot[field])),
            ('malformed', malformed(snapshot[field])),
            ('other snapshot or profile', alternatives.first),
          ]) {
            final receipt = copy(genuine);
            ((receipt['snapshots']! as Map)[name] as Map)[field] = forged;
            expect(
              imageCapabilityProblems(receipt, backend: backend, host: host),
              contains('$name.$field differs'),
              reason: '$backend $name $field $label',
            );
          }
          final missing = copy(genuine);
          ((missing['snapshots']! as Map)[name] as Map).remove(field);
          expect(
            imageCapabilityProblems(missing, backend: backend, host: host),
            contains('$name snapshot fields differ'),
          );
        }
      }
    }
    void rejects(void Function(Map<String, Object?>) change, String problem) {
      final receipt = capabilityEvidence('cpu');
      change(receipt);
      expect(
        imageCapabilityProblems(receipt, backend: 'cpu', host: host),
        contains(problem),
        reason: problem,
      );
    }

    rejects(
      (e) => e['catalog_version'] = 2,
      'Wrong image capability catalog version',
    );
    rejects(
      (e) => e.remove('catalog_version'),
      'Wrong image capability catalog version',
    );
    rejects(
      (e) => (e['fields']! as List).removeLast(),
      'Capability field inventory differs',
    );
    rejects(
      (e) => (e['snapshots']! as Map).remove('runtime'),
      'Capability snapshots differ',
    );
    rejects(
      (e) => (e['snapshots']! as Map)['unloaded'] = {},
      'Capability snapshots differ',
    );
    rejects(
      (e) => (e['snapshots']! as Map)['loaded'] = 'x',
      'loaded snapshot fields differ',
    );
    rejects(
      (e) => ((e['snapshots']! as Map)['disposed'] as Map)['extra'] = 1,
      'disposed snapshot fields differ',
    );
    // The CPU profile cannot pass with the Metal engine's snapshot.
    expect(
      imageCapabilityProblems(
        capabilityEvidence('metal'),
        backend: 'cpu',
        host: host,
      ),
      ['loaded.backendName differs'],
    );
  });

  test(
    'generation evidence rejects forged runs and PNGs',
    () {
      for (final backend in ['cpu', 'metal']) {
        expect(
          imageGenerationProblems(
            generationEvidence(backend: backend),
            backend: backend,
            pngs: generationPngs(backend),
          ),
          isEmpty,
        );
      }
      void rejects(
        void Function(Map<String, Object?>) change,
        String problem, {
        List<Uint8List>? pngs,
      }) {
        final receipt = generationEvidence();
        change(receipt);
        expect(
          imageGenerationProblems(
            receipt,
            backend: 'cpu',
            pngs: pngs ?? generationPngs('cpu'),
          ),
          contains(problem),
          reason: problem,
        );
      }

      Map run(Map<String, Object?> receipt, int index) =>
          (receipt['runs']! as List)[index] as Map;
      for (final key in (generationEvidence()['request']! as Map).keys) {
        rejects((e) {
          final request = e['request']! as Map;
          request[key] = wellFormedWrong(
            request[key] is double ? 2 : request[key],
          );
        }, 'Generation request differs');
        rejects(
          (e) => (e['request']! as Map).remove(key),
          'Generation request differs',
        );
      }
      for (final forged in ['MTL0', 'cpu', null]) {
        rejects(
          (e) => e['engine_backend_name'] = forged,
          'Generation engine backend differs',
        );
      }
      rejects(
        (e) => e.remove('engine_backend_name'),
        'Generation engine backend differs',
      );
      for (var index = 0; index < 3; index++) {
        for (final (field, forged) in <(String, Object?)>[
          ('seed', 43),
          ('seed', '42'),
          ('images', 2),
          ('width', 256),
          ('height', 256),
          ('channels', 4),
          ('pixel_sha256', 'f' * 63),
          ('pixel_sha256', 'F' * 64),
          ('png_sha256', null),
          ('png_bytes', 0),
          ('png_bytes', '1'),
          ('distinct_colors', 4095),
          ('distinct_colors', null),
          ('elapsed_ms', -1),
          ('elapsed_ms', double.nan),
          ('elapsed_ms', 'fast'),
        ]) {
          rejects((e) => run(e, index)[field] = forged, 'Run $index differs');
          rejects((e) => run(e, index).remove(field), 'Run $index differs');
        }
        rejects(
          (e) => (e['runs']! as List)[index] = 'x',
          'Run $index is malformed',
        );
        // Well-formed records that the PNG or its decoded pixels contradict.
        rejects(
          (e) => run(e, index)['png_sha256'] = '0' * 64,
          'Run $index PNG differs',
        );
        rejects(
          (e) => run(e, index)['png_bytes'] = 1,
          'Run $index PNG differs',
        );
        rejects(
          (e) => run(e, index)['pixel_sha256'] = '0' * 64,
          'Run $index decoded pixels differ',
        );
        rejects(
          (e) => run(e, index)['distinct_colors'] = 262145,
          'Run $index decoded pixels differ',
        );
      }
      rejects(
        (e) => (e['runs']! as List).removeLast(),
        'Generation runs differ',
      );
      rejects((e) => e['runs'] = 'x', 'Generation runs differ');

      // Another image's record and PNG under the pinned seed.
      rejects(
        (e) => (e['runs']! as List)[1] = {...run(e, 2), 'seed': 42},
        'Seeded pixels are not reproducible and distinct',
        pngs: [...generationPngs('cpu')]..[1] = generationPngs('cpu')[2],
      );
      rejects(
        (e) => (e['runs']! as List)[2] = {...run(e, 0), 'seed': 7},
        'Seeded pixels are not reproducible and distinct',
        pngs: [...generationPngs('cpu')]..[2] = generationPngs('cpu')[0],
      );

      // PNG files that differ from the recorded ones.
      final undecodable = Uint8List.fromList([0x58]);
      final metal = generationPngs('metal');
      for (final (pngs, problem) in <(List<Uint8List>, String)>[
        (generationPngs('cpu').sublist(1), 'Generated PNGs differ'),
        (metal, 'Run 0 PNG differs'),
        ([undecodable, ...generationPngs('cpu').skip(1)], 'Run 0 PNG differs'),
      ]) {
        rejects((_) {}, problem, pngs: pngs);
      }

      // Records consistent with an undecodable PNG, a resized PNG or an RGBA
      // PNG whose color channels are the genuine pixels.
      final resized = seededPixels(42, width: 256, height: 256);
      final genuine = seededPixels(42);
      final rgba = Uint8List(512 * 512 * 4);
      for (var pixel = 0; pixel < 512 * 512; pixel++) {
        rgba.setRange(pixel * 4, pixel * 4 + 3, genuine, pixel * 3);
        rgba[pixel * 4 + 3] = 255;
      }
      for (final (png, pixels) in [
        (undecodable, genuine),
        (
          GeneratedImage(
            width: 256,
            height: 256,
            channels: 3,
            pixels: resized,
          ).toPng(),
          resized,
        ),
        (
          GeneratedImage(
            width: 512,
            height: 512,
            channels: 4,
            pixels: rgba,
          ).toPng(),
          genuine,
        ),
      ]) {
        rejects(
          (e) => run(e, 0)
            ..['png_sha256'] = sha256.convert(png).toString()
            ..['png_bytes'] = png.length
            ..['pixel_sha256'] = sha256.convert(pixels).toString()
            ..['distinct_colors'] = distinctRgbColors(pixels),
          'Run 0 decoded pixels differ',
          pngs: [png, ...generationPngs('cpu').skip(1)],
        );
      }
    },
    // Every forgery decodes the untouched PNGs again.
    timeout: const Timeout.factor(4),
  );

  test('the runner records both cases and verifies its journal', () async {
    for (final backend in ['cpu', 'metal']) {
      final adapter = FakeImage(backend);
      final saved = <int>[];
      final pngs = <Uint8List>[];
      final report = await runImageValidation(
        adapter,
        profile: profile('image-sdxs-$backend'),
        host: host,
        savePng: (index, png) async {
          saved.add(index);
          pngs.add(png);
        },
      );
      expect(report['functional_pass'], isTrue, reason: backend);
      expect(
        (report['checks']! as List).cast<Map>().map((check) => check['id']),
        ['runtime', 'load', 'I02.generate', 'dispose', 'I01.capabilities'],
      );
      expect(adapter.calls, [
        'runtime',
        'load',
        'capabilities',
        'capabilities',
        'generate',
        'generate',
        'generate',
        'dispose',
        'capabilities',
      ]);
      expect(saved, [0, 1, 2]);
      expect(adapter.requests.map((request) => request.seed), [42, 42, 7]);
      expect(adapter.requests.first.width, 512);
      expect(adapter.requests.first.steps, 1);
      expect(adapter.requests.first.guidanceScale, 1.0);
      expect(adapter.requests.first.sampler, ImageGenerationSampler.euler);
      expect(
        adapter.requests.first.scheduler,
        ImageGenerationScheduler.discrete,
      );
      final generation = (report['checks']! as List).cast<Map>().singleWhere(
        (check) => check['id'] == 'I02.generate',
      );
      expect(
        generation['engine_backend_name'],
        backend == 'cpu' ? 'CPU' : 'MTL0',
      );
      expect((generation['runs'] as List).map((run) => run['seed']), [
        42,
        42,
        7,
      ]);
      expect(verifyImageCapabilityJournal(copy(report), pngs: pngs), isEmpty);
      expect(report['qualified'], isFalse);
    }
  });

  test('a wrong capability, generation or load fails its case', () async {
    Future<Map<String, Object?>> check(
      FakeImage adapter,
      String id, {
      String backend = 'cpu',
    }) async {
      final report = await runImageValidation(
        adapter,
        profile: profile('image-sdxs-$backend'),
        host: host,
      );
      expect(report['functional_pass'], isFalse);
      return (report['checks']! as List)
          .cast<Map<String, Object?>>()
          .singleWhere((entry) => entry['id'] == id);
    }

    final cancellation = FakeImage('cpu')
      ..loaded = {...FakeImage('cpu').loaded, 'supportsCancellation': false};
    expect((await check(cancellation, 'I01.capabilities'))['problems'], [
      'loaded.supportsCancellation differs',
    ]);
    final runtime = FakeImage('cpu')
      ..runtime = {...FakeImage('cpu').runtime, 'runtimeVersion': 'master-1'};
    expect((await check(runtime, 'I01.capabilities'))['problems'], [
      'runtime.runtimeVersion differs',
    ]);
    final undisposed = FakeImage('metal')..disposed = FakeImage('metal').loaded;
    expect(
      (await check(undisposed, 'I01.capabilities', backend: 'metal'))['status'],
      'FAIL',
    );
    final seedless = FakeImage('cpu')..ignoreSeed = true;
    expect((await check(seedless, 'I02.generate'))['problems'], [
      'Run 0 differs',
      'Run 1 differs',
      'Run 2 differs',
    ]);
    // The engine generates with, and reports, other seeds than requested.
    final shifted = FakeImage('cpu')..seedOffset = 1;
    final shiftedCheck = await check(shifted, 'I02.generate');
    expect(shifted.requests.map((request) => request.seed), [42, 42, 7]);
    expect((shiftedCheck['runs'] as List).map((run) => run['seed']), [
      43,
      43,
      8,
    ]);
    expect(shiftedCheck['problems'], [
      'Run 0 differs',
      'Run 1 differs',
      'Run 2 differs',
    ]);
    final corrupt = FakeImage('cpu')..png = Uint8List.fromList([0x58]);
    expect((await check(corrupt, 'I02.generate'))['problems'], [
      'Run 0 decoded pixels differ',
      'Run 1 decoded pixels differ',
      'Run 2 decoded pixels differ',
    ]);
    // A Metal profile whose engine loads on the CPU.
    final cpuEngine = FakeImage('cpu');
    expect(
      (await check(
        cpuEngine,
        'I01.capabilities',
        backend: 'metal',
      ))['problems'],
      ['loaded.backendName differs'],
    );
    expect(
      (await check(
        FakeImage('cpu'),
        'I02.generate',
        backend: 'metal',
      ))['problems'],
      ['Generation engine backend differs'],
    );
    final unloadable = FakeImage('cpu')..failLoad = true;
    final report = await runImageValidation(
      unloadable,
      profile: profile('image-sdxs-cpu'),
      host: host,
    );
    expect(report['functional_pass'], isFalse);
    expect(unloadable.calls, ['runtime', 'load', 'dispose']);
    final checks = (report['checks']! as List).cast<Map>();
    expect(checks.map((entry) => entry['id']), [
      'runtime',
      'load',
      'dispose',
      'I01.capabilities',
    ]);
    expect(checks.last['status'], 'FAIL');
    expect(
      verifyImageCapabilityJournal(copy(report), pngs: const []),
      contains('I02.generate is not recorded'),
    );
    final linux = await runImageValidation(
      FakeImage('cpu'),
      profile: profile('image-sdxs-cpu'),
      host: 'linux_x64',
    );
    expect(linux['functional_pass'], isFalse);
    await expectLater(
      runImageValidation(
        FakeImage('cpu'),
        profile: profile('image-settings-cpu'),
        host: host,
      ),
      throwsArgumentError,
    );
  });

  test('journal re-verification rejects tampered reports', () async {
    Future<(Map<String, Object?>, List<Uint8List>)> journal(
      String backend,
    ) async {
      final pngs = <Uint8List>[];
      final report = copy(
        await runImageValidation(
          FakeImage(backend)..pixelSalt = backend == 'metal' ? 100 : 0,
          profile: profile('image-sdxs-$backend'),
          host: host,
          savePng: (index, png) async => pngs.add(png),
        ),
      );
      return (report, pngs);
    }

    final (cpuReport, cpuPngs) = await journal('cpu');
    final (report, pngs) = await journal('metal');
    expect(verifyImageCapabilityJournal(report, pngs: pngs), isEmpty);
    expect(verifyImageCapabilityJournal(cpuReport, pngs: cpuPngs), isEmpty);
    Map<String, Object?> caseOf(Map<String, Object?> journal, String id) =>
        (journal['checks']! as List).cast<Map<String, Object?>>().singleWhere(
          (entry) => entry['id'] == id,
        );
    for (final id in ['I01.capabilities', 'I02.generate']) {
      for (final (label, change)
          in <(String, void Function(Map<String, Object?>))>[
            ('status', (journal) => caseOf(journal, id)['status'] = 'FAIL'),
            (
              'predicate',
              (journal) => caseOf(journal, id)['predicate_passed'] = false,
            ),
            ('problems', (journal) => caseOf(journal, id)['problems'] = ['x']),
            (
              'missing',
              (journal) =>
                  (journal['checks']! as List).remove(caseOf(journal, id)),
            ),
            (
              'duplicate',
              (journal) =>
                  (journal['checks']! as List).add(copy(caseOf(journal, id))),
            ),
          ]) {
        final tampered = copy(report);
        change(tampered);
        expect(
          verifyImageCapabilityJournal(tampered, pngs: pngs),
          isNotEmpty,
          reason: '$id $label',
        );
      }
    }
    for (final (label, change)
        in <(String, void Function(Map<String, Object?>))>[
          ('host', (journal) => journal['host'] = 'linux_x64'),
          ('backend', (journal) => journal['backend'] = 'cpu'),
          (
            'profile backend',
            (journal) => (journal['profile']! as Map)['backend'] = 'cpu',
          ),
          (
            'profile and journal backend',
            (journal) => journal
              ..['backend'] = 'cpu'
              ..['profile'] = {...journal['profile']! as Map, 'backend': 'cpu'},
          ),
          ('kind', (journal) => journal['kind'] = 'speech_validation'),
          ('catalog', (journal) => journal['catalog_version'] = 2),
          (
            'profile',
            (journal) => journal['profile'] = profile('image-settings-metal'),
          ),
          ('no profile', (journal) => journal.remove('profile')),
          (
            'no profile id',
            (journal) => (journal['profile']! as Map).remove('id'),
          ),
          (
            'field',
            (journal) =>
                ((caseOf(journal, 'I01.capabilities')['snapshots']!
                            as Map)['loaded']
                        as Map)['modelVersion'] =
                    'SD 2.x',
          ),
          (
            'pixels',
            (journal) =>
                ((caseOf(journal, 'I02.generate')['runs']! as List)[1]
                        as Map)['pixel_sha256'] =
                    '0' * 64,
          ),
        ]) {
      final tampered = copy(report);
      change(tampered);
      expect(
        verifyImageCapabilityJournal(tampered, pngs: pngs),
        isNotEmpty,
        reason: label,
      );
    }

    // A CPU journal relabelled with the Metal profile, or without its ID.
    for (final change in <void Function(Map<String, Object?>)>[
      (journal) => (journal['profile']! as Map)['id'] = 'image-sdxs-metal',
      (journal) => journal
        ..['backend'] = 'metal'
        ..['profile'] = profile('image-sdxs-metal'),
      (journal) => (journal['profile']! as Map).remove('id'),
    ]) {
      final tampered = copy(cpuReport);
      change(tampered);
      expect(verifyImageCapabilityJournal(tampered, pngs: cpuPngs), isNotEmpty);
    }

    // Metal generation receipts in a CPU journal, with or without the Metal
    // PNGs, and the CPU PNGs under the Metal journal.
    final spliced = copy(cpuReport);
    final splicedCase = caseOf(spliced, 'I02.generate');
    splicedCase.addAll(copy(caseOf(report, 'I02.generate')));
    for (final files in [cpuPngs, pngs]) {
      expect(
        verifyImageCapabilityJournal(spliced, pngs: files),
        contains('Generation engine backend differs'),
      );
    }
    expect(
      verifyImageCapabilityJournal(report, pngs: cpuPngs),
      contains('Run 0 PNG differs'),
    );
    expect(
      verifyImageCapabilityJournal(
        report,
        pngs: [
          Uint8List.fromList([0x58]),
          ...pngs.skip(1),
        ],
      ),
      contains('Run 0 PNG differs'),
    );
  });
}
