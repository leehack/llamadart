import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

const _gib = 1024 * 1024 * 1024;

void main() {
  final plain = _model('plain');
  final vision = _model('vision', vision: true);
  final audio = _model('audio', extension: '.litertlm', audio: true);
  final speech = _model('speech', stt: true, extension: '.tflite');
  final tts = _model('tts', tts: true);
  final tools = _model('tools', tools: true);
  final thinking = _model('thinking', thinking: true);
  final combo = _model(
    'combo',
    extension: '.litertlm',
    vision: true,
    tools: true,
  );
  final embedding = _model(
    'embedding',
    specialty: StudioModelSpecialty.embedding,
  );
  final reranker = _model('reranker', specialty: StudioModelSpecialty.reranker);
  final hybrid = _model('hybrid', size: 3 * _gib);
  final large = _model('large', size: 10 * _gib);
  final unknown = _model('unknown', size: 0);
  final local = _model('local', local: true);
  final models = [
    plain,
    vision,
    audio,
    speech,
    tts,
    tools,
    thinking,
    combo,
    embedding,
    reranker,
    hybrid,
    large,
    unknown,
  ];

  Future<ModelHubController> makeHub({
    bool isWeb = false,
    StudioAndroidNpu npu = const StudioAndroidNpu.unavailable(),
    StudioRuntimeSnapshot runtime = const StudioRuntimeSnapshot(
      vramFreeBytes: 2 * _gib,
      systemRamAvailableBytes: 5 * _gib,
      systemRamTotalBytes: 8 * _gib,
    ),
  }) async {
    final storage = _Storage(local);
    final inference = _Inference(runtime);
    final shell = StudioShellController(keyValueStore: InMemoryKeyValueStore());
    final hub = ModelHubController(
      deps: StudioStorageAndInferenceDeps(
        storagePort: storage,
        inferencePort: inference,
        shellController: shell,
      ),
      isWeb: isWeb,
      isMobile: !isWeb,
      androidNpu: npu,
      modelCatalog: CuratedStudioModelCatalog(extraModels: models),
    );
    addTearDown(() async {
      await hub.dispose();
      await shell.dispose();
      await inference.dispose();
      await storage.dispose();
    });
    await hub.refreshCacheInventory();
    hub.setSearchQuery('filter fixture');
    return hub;
  }

  for (final (capability, expected) in [
    (ModelHubCapability.vision, [vision, combo]),
    (ModelHubCapability.audio, [audio, speech, tts]),
    (ModelHubCapability.tools, [tools, combo]),
    (ModelHubCapability.thinking, [thinking]),
    (ModelHubCapability.embeddings, [embedding]),
    (ModelHubCapability.reranking, [reranker]),
  ]) {
    test('${capability.label} matches its descriptor metadata', () async {
      final hub = await makeHub();
      expect(
        hub.browseModels(capabilities: {capability}),
        unorderedEquals(expected),
      );
    });
  }

  test('Audio honors the browser-specific audio capability', () async {
    final hub = await makeHub(isWeb: true);
    expect(
      hub.browseModels(capabilities: {ModelHubCapability.audio}),
      unorderedEquals([speech, tts]),
    );
  });

  test('runtime filters both formats and excludes TFLite from GGUF', () async {
    final hub = await makeHub();
    expect(
      hub.browseModels(format: ModelFormat.gguf),
      unorderedEquals([
        plain,
        vision,
        tts,
        tools,
        thinking,
        embedding,
        reranker,
        hybrid,
        large,
        unknown,
        local,
      ]),
    );
    expect(
      hub.browseModels(format: ModelFormat.liteRtLm),
      unorderedEquals([audio, combo]),
    );
  });

  test(
    'installed-only includes the cache and discovered native files',
    () async {
      final hub = await makeHub();
      expect(
        hub.browseModels(installedOnly: true),
        unorderedEquals([combo, local]),
      );
    },
  );

  test('GPU fit excludes hybrid, over-budget and unknown models', () async {
    final hub = await makeHub();
    expect(
      hub.browseModels(computeDevice: ComputeDevice.gpu),
      unorderedEquals([
        plain,
        vision,
        audio,
        tts,
        tools,
        thinking,
        combo,
        embedding,
        reranker,
        local,
      ]),
    );
  });

  test('RAM alone does not show a GPU fit on a native host', () async {
    final hub = await makeHub(
      runtime: const StudioRuntimeSnapshot(systemRamTotalBytes: 10 * _gib),
    );
    expect(hub.browseModels(computeDevice: ComputeDevice.gpu), isEmpty);
    expect(
      hub.browseModels(computeDevice: ComputeDevice.cpu),
      contains(hybrid),
    );
  });

  test('Web GPU fit uses browser limits without GPU telemetry', () async {
    final hub = await makeHub(
      isWeb: true,
      runtime: const StudioRuntimeSnapshot(),
    );
    final matching = hub.browseModels(computeDevice: ComputeDevice.gpu);
    expect(matching, contains(vision));
    expect(matching, isNot(contains(plain)));
    expect(matching, isNot(contains(unknown)));
  });

  test('CPU fit uses system RAM instead of the GPU budget', () async {
    final hub = await makeHub();
    expect(
      hub.browseModels(computeDevice: ComputeDevice.cpu),
      unorderedEquals([
        plain,
        vision,
        audio,
        speech,
        tts,
        tools,
        thinking,
        combo,
        embedding,
        reranker,
        hybrid,
        local,
      ]),
    );
    final noRam = await makeHub(
      runtime: const StudioRuntimeSnapshot(vramTotalBytes: 16 * _gib),
    );
    expect(noRam.browseModels(computeDevice: ComputeDevice.cpu), isEmpty);
    final browser = await makeHub(isWeb: true);
    expect(browser.browseModels(computeDevice: ComputeDevice.cpu), isEmpty);
  });

  test(
    'NPU filter checks the host and model using existing eligibility',
    () async {
      final unsupported = await makeHub();
      unsupported.setSearchQuery('');
      expect(
        unsupported.browseModels(computeDevice: ComputeDevice.npu),
        isEmpty,
      );

      final tensor = await makeHub(
        npu: const StudioAndroidNpu.available('/app/dispatch'),
        runtime: const StudioRuntimeSnapshot(),
      );
      tensor.setSearchQuery('');
      expect(tensor.browseModels(computeDevice: ComputeDevice.npu), [
        CuratedModelCatalog.tensorG6Gemma,
      ]);
      for (final device in [ComputeDevice.gpu, ComputeDevice.cpu]) {
        expect(
          tensor.browseModels(computeDevice: device),
          isNot(contains(CuratedModelCatalog.tensorG6Gemma)),
        );
      }

      final hexagon = await makeHub(
        npu: const StudioAndroidNpu.hexagon(
          StudioHexagonNpu.available('/app/htp'),
        ),
      );
      expect(
        hexagon.browseModels(computeDevice: ComputeDevice.npu),
        unorderedEquals([plain, vision, tools, thinking, local, hybrid]),
      );
    },
  );

  test(
    'Hexagon filter excludes GGUF chat models that exceed system RAM',
    () async {
      final hub = await makeHub(
        npu: const StudioAndroidNpu.hexagon(
          StudioHexagonNpu.available('/app/htp'),
        ),
        runtime: const StudioRuntimeSnapshot(
          systemRamAvailableBytes: 3 * _gib,
          systemRamTotalBytes: 8 * _gib,
        ),
      );
      hub.setSearchQuery('');
      final matchingIds = hub
          .browseModels(computeDevice: ComputeDevice.npu)
          .map((model) => model.id);
      expect(matchingIds, contains(CuratedModelCatalog.hexagonQwen3.id));
      expect(matchingIds, isNot(contains('gemma-4-e2b-it-q4-k-s')));
      expect(matchingIds, isNot(contains('gemma-4-e4b-it-q4-k-s')));
    },
  );

  test('Hexagon GPU telemetry alone does not establish GGUF fit', () async {
    final hub = await makeHub(
      npu: const StudioAndroidNpu.hexagon(
        StudioHexagonNpu.available('/app/htp'),
      ),
      runtime: const StudioRuntimeSnapshot(vramTotalBytes: 16 * _gib),
    );
    expect(hub.browseModels(computeDevice: ComputeDevice.npu), isEmpty);
  });

  test(
    'category, search, runtime, installed and all capabilities intersect',
    () async {
      final hub = await makeHub();
      const capabilities = {
        ModelHubCapability.vision,
        ModelHubCapability.tools,
      };
      hub.selectCategory(StudioModelCategory.chat);
      expect(
        hub.browseModels(
          capabilities: capabilities,
          format: ModelFormat.liteRtLm,
          installedOnly: true,
          computeDevice: ComputeDevice.gpu,
        ),
        [combo],
      );
      expect(
        hub.browseModels(capabilities: capabilities, format: ModelFormat.gguf),
        isEmpty,
      );
      hub.setSearchQuery('filter fixture missing');
      expect(hub.browseModels(capabilities: capabilities), isEmpty);
      hub.setSearchQuery('filter fixture');
      hub.selectCategory(StudioModelCategory.image);
      expect(hub.browseModels(capabilities: capabilities), isEmpty);
    },
  );

  test(
    'explicit ordering keeps unknown sizes last and uses Web size',
    () async {
      final hub = await makeHub(isWeb: true);
      final smallest = hub.browseModels(sort: ModelHubSort.smallest);
      final largest = hub.browseModels(sort: ModelHubSort.largest);
      expect(smallest.first, audio);
      expect(largest.first, plain);
      expect(smallest.last, unknown);
      expect(largest.last, unknown);
      final names = hub
          .browseModels(sort: ModelHubSort.name)
          .map((m) => m.name);
      expect(names, orderedEquals(names.toList()..sort()));
    },
  );

  test('installed-first keeps alphabetical order inside each group', () async {
    final hub = await makeHub();
    final sorted = hub.browseModels(sort: ModelHubSort.installed);
    expect(sorted.take(2), [combo, local]);
    expect(sorted[2], audio);
  });
}

StudioModelDescriptor _model(
  String id, {
  bool local = false,
  String extension = '.gguf',
  int size = _gib,
  bool vision = false,
  bool audio = false,
  bool stt = false,
  bool tts = false,
  bool tools = false,
  bool thinking = false,
  StudioModelSpecialty specialty = StudioModelSpecialty.generalChat,
}) => StudioModelDescriptor(
  id: id,
  name: id,
  description: 'Filter fixture',
  category: stt || tts
      ? StudioModelCategory.speech
      : specialty == StudioModelSpecialty.generalChat
      ? StudioModelCategory.chat
      : StudioModelCategory.playground,
  filename: '$id$extension',
  sourceUri: '${local ? '/tmp' : 'https://example.test'}/$id$extension',
  sizeBytes: size,
  webSizeBytes: id == 'plain' ? 12 * _gib : null,
  supportsVision: vision,
  supportsAudio: audio,
  webSupportsAudio: audio ? false : null,
  supportsSpeechToText: stt,
  supportsTextToSpeech: tts,
  supportsToolCalling: tools,
  supportsThinking: thinking,
  specialty: specialty,
);

class _Storage extends FakeStudioStoragePort {
  _Storage(this.local);

  final StudioModelDescriptor local;

  @override
  Future<List<StudioModelDescriptor>> refreshLocalModels({
    List<String> extraDirectories = const [],
  }) async => [local];

  @override
  Future<bool> isCached(
    StudioModelDescriptor model, {
    required bool isWeb,
  }) async => model.id == 'combo';
}

class _Inference extends FakeInferencePort {
  _Inference(StudioRuntimeSnapshot snapshot) : _snapshot = StateStore(snapshot);

  final StateStore<StudioRuntimeSnapshot> _snapshot;

  @override
  ReadOnlyStore<StudioRuntimeSnapshot> get runtimeStore => _snapshot;

  @override
  Future<void> dispose() async {
    await super.dispose();
    await _snapshot.dispose();
  }
}
