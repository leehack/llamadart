// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio/src/app/studio_android_npu_host.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

void main() {
  const channel = MethodChannel('llamadart_studio/tensor_npu');
  const tensorHost = {
    'dispatchDirectory': '/app/lib/arm64',
    'vendor': 'googleTensor',
    'soc': 'Tensor G6',
  };
  const hexagonDirectory = '/app/no_backup/llamadart_hexagon';
  const hexagonAssets = {'assetsDir': hexagonDirectory, 'hasNotices': 'true'};

  void mockProbeChannel(Future<Object?> Function(MethodCall call) handler) {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  test(
    'MediaTek host requires matching dispatcher from auto-discovery',
    () async {
      mockProbeChannel(
        (_) async => const {
          'vendor': 'mediaTek',
          'soc': 'MT6989',
          'dispatchDirectory': '/app/lib/arm64',
          'noticeDirectory': 'llamadart_notices/mediatek',
        },
      );

      final result = await probeStudioAndroidNpu(
        isAndroidHost: true,
        probeDispatch: ({String? dispatchLibDir}) async {
          expect(dispatchLibDir, isNull);
          return LiteRtLmNpuDispatchReport(
            status: LiteRtLmNpuDispatchStatus.available,
            vendor: LiteRtLmNpuVendor.mediaTek,
            dispatchLibDir: '/app/lib/arm64',
            hasPlacementAbi: true,
          );
        },
      );
      expect(result.dispatchDirectory, '/app/lib/arm64');
      expect(result.unavailableReason, isNull);
      expect(result.vendor, LiteRtLmNpuVendor.mediaTek);
    },
  );

  test(
    'non-Android host returns unavailable without invoking channel or probe',
    () async {
      var channelCalled = false;
      var probeCalled = false;
      mockProbeChannel((call) async {
        channelCalled = true;
        return tensorHost;
      });

      final result = await probeStudioAndroidNpu(
        isAndroidHost: false,
        probeDispatch: ({String? dispatchLibDir}) async {
          probeCalled = true;
          return LiteRtLmNpuDispatchReport(
            status: LiteRtLmNpuDispatchStatus.available,
            vendor: LiteRtLmNpuVendor.googleTensor,
            dispatchLibDir: dispatchLibDir,
            hasPlacementAbi: true,
          );
        },
        probeHexagon: ({String? hexagonAssetsDir, String? manifestPath}) async {
          fail('A non-Android host must not probe Hexagon');
        },
      );

      expect(result.dispatchDirectory, isNull);
      expect(result.unavailableReason, isNotNull);
      expect(channelCalled, isFalse);
      expect(probeCalled, isFalse);
    },
  );

  test(
    'returns available when channel and Google Tensor dispatch probe succeed',
    () async {
      String? probedDir;
      mockProbeChannel(
        (call) async => switch (call.method) {
          'probe' => tensorHost,
          'prepareHexagonAssets' => null,
          _ => throw MissingPluginException(),
        },
      );

      final result = await probeStudioAndroidNpu(
        isAndroidHost: true,
        probeDispatch: ({String? dispatchLibDir}) async {
          probedDir = dispatchLibDir;
          return LiteRtLmNpuDispatchReport(
            status: LiteRtLmNpuDispatchStatus.available,
            vendor: LiteRtLmNpuVendor.googleTensor,
            dispatchLibDir: '/app/lib/arm64',
            discoveredLibraries: const ['libLiteRtDispatch_GoogleTensor.so'],
            hasPlacementAbi: true,
          );
        },
      );

      expect(probedDir, isNull);
      expect(result.dispatchDirectory, '/app/lib/arm64');
      expect(result.unavailableReason, isNull);
    },
  );

  for (final (label, report, expectedSubstring) in [
    (
      'runtimeUnsupported',
      LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.runtimeUnsupported,
        hasPlacementAbi: false,
        unsupportedReason:
            'LiteRT-LM NPU dispatch on android_arm64 lacks placement ABI 1. '
            'Use litert-lm-native v0.20.0-1 or newer.',
      ),
      'v0.20.0-1',
    ),
    (
      'multipleDispatchers',
      LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.multipleDispatchers,
        hasPlacementAbi: true,
        discoveredLibraries: const [
          'libLiteRtDispatch_GoogleTensor.so',
          'libLiteRtDispatch_Qualcomm.so',
        ],
        unsupportedReason:
            'LiteRT-LM NPU dispatch on android_arm64 found multiple vendor '
            'dispatch libraries.',
      ),
      'multiple vendor dispatch libraries',
    ),
    (
      'extractionDisabled',
      LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.extractionDisabled,
        hasPlacementAbi: true,
        unsupportedReason:
            'LiteRT-LM NPU dispatch on android_arm64 requires extracted '
            'native libraries.',
      ),
      'extracted native libraries',
    ),
    (
      'unsupportedTensorFirmware',
      LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.unsupportedTensorFirmware,
        vendor: LiteRtLmNpuVendor.googleTensor,
        hasPlacementAbi: true,
        discoveredLibraries: const ['libLiteRtDispatch_GoogleTensor.so'],
        unsupportedReason:
            'Google Tensor NPU requires Android API 36 or later.',
      ),
      'API 36',
    ),
    (
      'non-Google vendor dispatch',
      LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.available,
        vendor: LiteRtLmNpuVendor.qualcomm,
        dispatchLibDir: '/app/lib/arm64',
        discoveredLibraries: const ['libLiteRtDispatch_Qualcomm.so'],
        hasPlacementAbi: true,
      ),
      'different NPU dispatch libraries',
    ),
    (
      'unavailable without reason',
      LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.missingDispatcher,
        hasPlacementAbi: true,
      ),
      'Studio could not verify the installed NPU dispatch library.',
    ),
  ]) {
    test('returns unavailable when dispatch probe reports $label', () async {
      mockProbeChannel(
        (call) async => switch (call.method) {
          'probe' => tensorHost,
          'prepareHexagonAssets' => null,
          _ => throw MissingPluginException(),
        },
      );

      final result = await probeStudioAndroidNpu(
        isAndroidHost: true,
        probeDispatch: ({String? dispatchLibDir}) async => report,
      );

      expect(result.dispatchDirectory, isNull);
      expect(result.unavailableReason, contains(expectedSubstring));
    });
  }

  for (final dispatchHost in [
    const {'reason': 'Unsupported SoC'},
    tensorHost,
  ]) {
    test(
      'probes Hexagon even when LiteRT-LM fails for $dispatchHost',
      () async {
        mockProbeChannel(
          (call) async => switch (call.method) {
            'probe' => dispatchHost,
            'prepareHexagonAssets' => hexagonAssets,
            _ => throw MissingPluginException(),
          },
        );
        final result = await probeStudioAndroidNpu(
          isAndroidHost: true,
          probeDispatch: ({String? dispatchLibDir}) async =>
              LiteRtLmNpuDispatchReport(
                status: LiteRtLmNpuDispatchStatus.missingDispatcher,
                unsupportedReason: 'No LiteRT-LM dispatcher',
              ),
          probeHexagon:
              ({String? hexagonAssetsDir, String? manifestPath}) async {
                expect(hexagonAssetsDir, hexagonDirectory);
                return LlamaCppHexagonReport(
                  status: LlamaCppHexagonStatus.available,
                  deviceName: 'HTP0',
                );
              },
        );
        expect(result.hexagon.isAvailable, isTrue);
        expect(result.hexagon.assetsDir, hexagonDirectory);
        expect(result.hexagon.deviceName, 'HTP0');
        expect(result.hexagon.hasNotices, isTrue);
        expect(
          result.unavailableReason,
          dispatchHost['reason'] ?? 'No LiteRT-LM dispatcher',
        );
      },
    );
  }

  for (final status in LlamaCppHexagonStatus.values) {
    if (status == LlamaCppHexagonStatus.available) continue;
    test('preserves Hexagon $status reason and notices', () async {
      mockProbeChannel(
        (call) async => switch (call.method) {
          'probe' => throw MissingPluginException(),
          'prepareHexagonAssets' => hexagonAssets,
          _ => throw MissingPluginException(),
        },
      );
      final reason = 'Hexagon probe reported ${status.name}.';
      final result = await probeStudioAndroidNpu(
        isAndroidHost: true,
        probeHexagon:
            ({String? hexagonAssetsDir, String? manifestPath}) async =>
                LlamaCppHexagonReport(
                  status: status,
                  unsupportedReason: reason,
                ),
      );
      expect(result.hexagon.isAvailable, isFalse);
      expect(result.hexagon.unavailableReason, reason);
      expect(result.hexagon.hasNotices, isTrue);
    });
  }

  test('keeps LiteRT-LM available when the Hexagon probe throws', () async {
    mockProbeChannel(
      (call) async => switch (call.method) {
        'probe' => tensorHost,
        'prepareHexagonAssets' => hexagonAssets,
        _ => throw MissingPluginException(),
      },
    );

    final result = await probeStudioAndroidNpu(
      isAndroidHost: true,
      probeHexagon: ({String? hexagonAssetsDir, String? manifestPath}) async {
        throw StateError('Unexpected probe failure: /private/runtime.so');
      },
      probeDispatch: ({String? dispatchLibDir}) async =>
          LiteRtLmNpuDispatchReport(
            status: LiteRtLmNpuDispatchStatus.available,
            vendor: LiteRtLmNpuVendor.googleTensor,
            dispatchLibDir: '/app/lib/arm64',
            hasPlacementAbi: true,
          ),
    );

    expect(result.vendor, LiteRtLmNpuVendor.googleTensor);
    expect(result.dispatchDirectory, '/app/lib/arm64');
    expect(result.hexagon.isAvailable, isFalse);
    expect(
      result.hexagon.unavailableReason,
      'Studio could not verify the Hexagon NPU runtime.',
    );
    expect(result.hexagon.hasNotices, isTrue);
  });

  for (final prepare in <Object? Function()>[
    () => const {
      'reason': 'Hexagon DSP assets are not packaged in this build.',
    },
    () => throw PlatformException(code: 'hexagon_prepare_failed'),
    () => throw MissingPluginException(),
  ]) {
    test(
      'keeps LiteRT-LM available when Hexagon assets cannot be prepared',
      () async {
        mockProbeChannel(
          (call) async => switch (call.method) {
            'probe' => tensorHost,
            'prepareHexagonAssets' => prepare(),
            _ => throw MissingPluginException(),
          },
        );
        final result = await probeStudioAndroidNpu(
          isAndroidHost: true,
          probeDispatch: ({String? dispatchLibDir}) async =>
              LiteRtLmNpuDispatchReport(
                status: LiteRtLmNpuDispatchStatus.available,
                vendor: LiteRtLmNpuVendor.googleTensor,
                dispatchLibDir: '/app/lib/arm64',
                hasPlacementAbi: true,
              ),
          probeHexagon:
              ({String? hexagonAssetsDir, String? manifestPath}) async {
                fail('Hexagon requires packaged DSP assets');
              },
        );
        expect(result.dispatchDirectory, '/app/lib/arm64');
        expect(result.hexagon.isAvailable, isFalse);
        expect(
          result.hexagon.unavailableReason,
          contains('Hexagon DSP assets'),
        );
      },
    );
  }

  for (final (label, handler, expectedSubstring) in [
    (
      'reason payload',
      (MethodCall _) async => const {'reason': 'Requires Tensor G6'},
      'Requires Tensor G6',
    ),
    (
      'PlatformException',
      (MethodCall _) async => throw PlatformException(code: 'probe_failed'),
      'Studio could not verify',
    ),
    (
      'MissingPluginException',
      (MethodCall _) async => throw MissingPluginException(),
      'Studio could not verify',
    ),
  ]) {
    test(
      'returns unavailable on channel $label without calling dispatch probe',
      () async {
        var probeCalled = false;
        mockProbeChannel(handler);

        final result = await probeStudioAndroidNpu(
          isAndroidHost: true,
          probeDispatch: ({String? dispatchLibDir}) async {
            probeCalled = true;
            return LiteRtLmNpuDispatchReport(
              status: LiteRtLmNpuDispatchStatus.available,
              vendor: LiteRtLmNpuVendor.googleTensor,
              dispatchLibDir: dispatchLibDir,
              hasPlacementAbi: true,
            );
          },
        );

        expect(probeCalled, isFalse);
        expect(result.dispatchDirectory, isNull);
        expect(result.unavailableReason, contains(expectedSubstring));
      },
    );
  }

  testWidgets(
    'failed dispatch probe disables Inspector NPU segment with probe reason',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1360, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      mockProbeChannel((call) async => tensorHost);

      final probed = await probeStudioAndroidNpu(
        isAndroidHost: true,
        probeDispatch: ({String? dispatchLibDir}) async =>
            LiteRtLmNpuDispatchReport(
              status: LiteRtLmNpuDispatchStatus.runtimeUnsupported,
              hasPlacementAbi: false,
              unsupportedReason:
                  'LiteRT-LM NPU dispatch on android_arm64 lacks placement ABI 1. '
                  'Use litert-lm-native v0.20.0-1 or newer.',
            ),
      );

      final descriptor = CuratedModelCatalog.tensorG6Gemma;
      final deps = await buildTestDeps(
        androidNpu: probed,
        inferencePort: FakeInferencePort(
          snapshot: StudioRuntimeSnapshot(
            phase: StudioEnginePhase.ready,
            activeDescriptor: descriptor,
            activeModelLabel: descriptor.name,
            capabilities: const LlamaEngineCapabilities(
              isSupported: true,
              runtime: LlamaRuntime.liteRtLm,
            ),
          ),
        ),
      );
      addTearDown(deps.dispose);

      await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
      await tester.pumpAndSettle();

      final selector = tester.widget<SegmentedButton<ComputeDevice>>(
        find.byWidgetPredicate(
          (widget) => widget is SegmentedButton<ComputeDevice>,
        ),
      );
      final npu = selector.segments.singleWhere(
        (segment) => segment.value == ComputeDevice.npu,
      );
      expect(npu.enabled, isFalse);
      expect(npu.tooltip, contains('v0.20.0-1'));
    },
  );
}
