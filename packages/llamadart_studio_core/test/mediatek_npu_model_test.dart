import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:test/test.dart';

void main() {
  const mediaTek = StudioAndroidNpu.available(
    '/app/lib/arm64',
    vendor: LiteRtLmNpuVendor.mediaTek,
  );
  final model = StudioAndroidNpu.mediaTekModel('/app/files/model.litertlm');
  const settings = StudioSettings(contextSize: 4096);

  test(
    'pinned local MT6989 bundle uses NPU auto-discovery and 1280 context',
    () {
      final params = mediaTek.modelParams(
        descriptor: model,
        settings: settings,
        isWeb: false,
        verifiedPrimarySha256:
            '10b10bb55851448c54840d3730650f6242245828a904d0baa2255ec5c0e8ff89',
      );
      expect(params?.device, ComputeDevice.npu);
      expect(params?.contextSize, 1280);
      expect(params?.dispatchLibDir, isNull);
      expect(CuratedModelCatalog.byId(model.id), isNull);
    },
  );

  test('wrong MediaTek artifact digest is refused', () {
    expect(
      () => mediaTek.modelParams(
        descriptor: model,
        settings: settings,
        isWeb: false,
        verifiedPrimarySha256: CuratedModelCatalog.tensorG6Gemma.sha256,
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  test('MT6989 and Tensor G6 descriptors cannot cross host vendors', () {
    const tensor = StudioAndroidNpu.available('/app/lib/arm64');
    for (final (host, descriptor) in [
      (tensor, model),
      (mediaTek, CuratedModelCatalog.tensorG6Gemma),
    ]) {
      expect(
        () => host.modelParams(
          descriptor: descriptor,
          settings: settings,
          isWeb: false,
          verifiedPrimarySha256: descriptor.sha256,
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    }
  });

  test('import refuses remote and wrong-size local sources', () async {
    final temp = await Directory.systemTemp.createTemp('studio_mtk_import_');
    addTearDown(() => temp.delete(recursive: true));
    final input = await File(
      '${temp.path}/${StudioAndroidNpu.mediaTekFilename}',
    ).writeAsString('incorrect');
    final modelDirectory = '${temp.path}/private';
    final storage = DefaultStudioModelStorageAdapter(
      mediaTekModelDirectory: modelDirectory,
      localScanner: LocalModelScanner(defaultRoots: [temp.path]),
    );
    addTearDown(storage.dispose);
    for (final source in [
      'https://example.test/${StudioAndroidNpu.mediaTekFilename}',
      input.path,
    ]) {
      await expectLater(
        storage.importMediaTekModel(source),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    }
    expect(await Directory(modelDirectory).exists(), isFalse);
    expect(await storage.refreshLocalModels(), isEmpty);
  });
}
