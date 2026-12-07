import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

void main() {
  late FakeStudioStoragePort storage;
  late _RuntimeImagePort port;

  setUp(() {
    storage = FakeStudioStoragePort();
    port = _RuntimeImagePort();
  });

  tearDown(() => storage.dispose());

  ImageWorkspaceController webController() {
    final controller = ImageWorkspaceController(
      storagePort: storage,
      imagePort: port,
      isWeb: true,
      isMobile: false,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  test('the web host offers every image checkpoint', () {
    final ids = webController().availableModels
        .map((StudioModelDescriptor model) => model.id)
        .toList();

    expect(ids, containsAll(<String>['sdxs-512-q8_0', 'sd-turbo-q8_0-taesd']));
  });

  test('the web host asks the image runtime instead of refusing', () async {
    final controller = webController();

    await controller.initialize();

    expect(port.checkCalls, 1);
    expect(controller.state.runtimeCapabilities?.isSupported, isTrue);
  });

  test('the web host shows why the image runtime is unsupported', () async {
    port.capabilities = const ImageGenerationCapabilities(
      isSupported: false,
      unsupportedReason: 'Image generation on the web needs shader-f16.',
    );
    final controller = webController();

    await controller.initialize();

    expect(controller.state.runtimeCapabilities?.isSupported, isFalse);
    expect(
      controller.state.runtimeCapabilities?.unsupportedReason,
      'Image generation on the web needs shader-f16.',
    );
  });

  test('a web load hands the engine the checkpoint and TAESD URLs', () async {
    final realStorage = DefaultStudioModelStorageAdapter();
    addTearDown(realStorage.dispose);
    final controller = ImageWorkspaceController(
      storagePort: realStorage,
      imagePort: port,
      isWeb: true,
      isMobile: false,
    );
    addTearDown(controller.dispose);
    final descriptor = controller.availableModels.firstWhere(
      (StudioModelDescriptor model) => model.id == 'sd-turbo-q8_0-taesd',
    );

    await controller.loadModel(descriptor);

    final assets = port.loadedAssets.single;
    expect(assets.primarySource.isRemote, isTrue);
    expect(assets.companionSources['taesd']?.isRemote, isTrue);
    expect(controller.state.activeModel?.id, descriptor.id);
  });
}

class _RuntimeImagePort extends CountingMockImagePort {
  ImageGenerationCapabilities capabilities = const ImageGenerationCapabilities(
    isSupported: true,
  );
  int checkCalls = 0;
  final List<ResolvedModelAssets> loadedAssets = <ResolvedModelAssets>[];

  @override
  Future<ImageGenerationCapabilities> checkRuntime() async {
    checkCalls += 1;
    return capabilities;
  }

  @override
  Future<ImageGenerationCapabilities> loadModel({
    required ResolvedModelAssets assets,
    ComputeDevice device = ComputeDevice.auto,
  }) async {
    loadedAssets.add(assets);
    return capabilities;
  }
}
