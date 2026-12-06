import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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

Map<String, Object?> generationEvidence() {
  final fixture = imageGenerationFixture;
  String hash(int seed) => seed.toRadixString(16).padLeft(64, '0');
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
    'runs': [
      for (final seed in fixture['seeds']! as List<int>)
        {
          'seed': seed,
          'images': 1,
          'width': 512,
          'height': 512,
          'channels': 3,
          'pixel_sha256': hash(seed),
          'distinct_colors': 5000,
          'png_sha256': hash(seed + 1000),
          'png_bytes': 700000,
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
  int size = 64;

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
    final seed = ignoreSeed ? 1 : request.seed!;
    final pixels = Uint8List(request.width! * request.height! * 3);
    for (var i = 0; i < pixels.length; i++) {
      final value = (i + 1) * 0x9E3779B1 + seed * 0x85EBCA77;
      pixels[i] = (value ^ (value >> 15) ^ (value >> 29)) & 0xff;
    }
    return ImageGenerationResult(
      images: [
        GeneratedImage(
          width: request.width!,
          height: request.height!,
          channels: 3,
          pixels: pixels,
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
    for (final change in <void Function(Map<String, dynamic>)>[
      (data) => data['schema_version'] = 2,
      (data) => data['runtime'] = 'gguf',
      (data) => data['backend'] = 'vulkan',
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

  test('generation evidence rejects forged runs', () {
    expect(imageGenerationProblems(generationEvidence()), isEmpty);
    void rejects(void Function(Map<String, Object?>) change, String problem) {
      final receipt = generationEvidence();
      change(receipt);
      expect(imageGenerationProblems(receipt), contains(problem));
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
    }
    rejects(
      (e) => run(e, 1)['pixel_sha256'] = '1' * 64,
      'Seeded pixels are not reproducible and distinct',
    );
    rejects(
      (e) => run(e, 2)['pixel_sha256'] = run(e, 0)['pixel_sha256'],
      'Seeded pixels are not reproducible and distinct',
    );
    rejects((e) => (e['runs']! as List).removeLast(), 'Generation runs differ');
    rejects((e) => e['runs'] = 'x', 'Generation runs differ');
  });

  test('the runner records both cases and verifies its journal', () async {
    for (final backend in ['cpu', 'metal']) {
      final adapter = FakeImage(backend);
      final saved = <int>[];
      final report = await runImageValidation(
        adapter,
        profile: profile('image-sdxs-$backend'),
        host: host,
        savePng: (index, png) async => saved.add(index),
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
      expect(verifyImageCapabilityJournal(copy(report)), isEmpty);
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
      'Seeded pixels are not reproducible and distinct',
    ]);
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
      verifyImageCapabilityJournal(copy(report)),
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
    final report = copy(
      await runImageValidation(
        FakeImage('metal'),
        profile: profile('image-sdxs-metal'),
        host: host,
      ),
    );
    expect(verifyImageCapabilityJournal(report), isEmpty);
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
          verifyImageCapabilityJournal(tampered),
          isNotEmpty,
          reason: '$id $label',
        );
      }
    }
    for (final (label, change)
        in <(String, void Function(Map<String, Object?>))>[
          ('host', (journal) => journal['host'] = 'linux_x64'),
          ('backend', (journal) => journal['backend'] = 'cpu'),
          ('kind', (journal) => journal['kind'] = 'speech_validation'),
          ('catalog', (journal) => journal['catalog_version'] = 2),
          (
            'profile',
            (journal) => journal['profile'] = profile('image-settings-metal'),
          ),
          ('no profile', (journal) => journal.remove('profile')),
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
      expect(verifyImageCapabilityJournal(tampered), isNotEmpty, reason: label);
    }
  });
}
