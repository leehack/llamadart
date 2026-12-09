import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('an unavailable snapshot has no partial flags or options', () {
    const settings = LiteRtLmNpuResolvedSettings.unavailable();
    expect(settings.available, isFalse);
    expect(settings.genericPluginPath, isFalse);
    expect(settings.hasExecutorMetadata, isFalse);
    expect(settings.hasNpuMetadata, isFalse);
    expect(settings.missingNpuMetadata, isFalse);
    expect(settings.usesRingbuffer, isFalse);
    expect(settings.ringbufferForcedCacheUpdate, isFalse);
    expect(settings.metadataOptions, isEmpty);
    expect(settings.explicitOverrides, isEmpty);
    expect(settings.resolvedOptions, isEmpty);
    expect(
      const LiteRtLmNpuPlacementReport(resolvedSettings: settings).toString(),
      contains(
        'resolvedSettings: LiteRtLmNpuResolvedSettings(available: false',
      ),
    );
    expect(
      const LiteRtLmNpuPlacementReport().toString(),
      isNot(contains('resolvedSettings')),
    );
  });

  test('an available snapshot owns immutable option collections', () {
    const option = LiteRtLmNpuExecutorOption.handwrittenCacheUpdate;
    final metadata = {option: true};
    final overrides = {option: false};
    final resolved = {option};
    final settings = LiteRtLmNpuResolvedSettings(
      genericPluginPath: false,
      hasExecutorMetadata: true,
      hasNpuMetadata: true,
      usesRingbuffer: true,
      ringbufferForcedCacheUpdate: true,
      metadataOptions: metadata,
      explicitOverrides: overrides,
      resolvedOptions: resolved,
    );
    metadata.clear();
    overrides.clear();
    resolved.clear();
    expect(settings.metadataOptions, {option: true});
    expect(settings.explicitOverrides, {option: false});
    expect(settings.resolvedOptions, {option});
    expect(settings.metadataOptions.clear, throwsUnsupportedError);
    expect(settings.explicitOverrides.clear, throwsUnsupportedError);
    expect(settings.resolvedOptions.clear, throwsUnsupportedError);
  });
}
