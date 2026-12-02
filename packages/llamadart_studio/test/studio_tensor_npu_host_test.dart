// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio/src/app/studio_tensor_npu_host.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

void main() {
  const channel = MethodChannel('llamadart_studio/tensor_npu');

  void mockProbeChannel(Future<Object?> Function(MethodCall call) handler) {
    TestWidgetsFlutterBinding.ensureInitialized();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  test(
    'non-Android host returns unavailable without invoking channel or probe',
    () async {
      var channelCalled = false;
      var probeCalled = false;
      mockProbeChannel((call) async {
        channelCalled = true;
        return const {'dispatchDirectory': '/app/lib/arm64'};
      });

      final result = await probeStudioTensorNpu(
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
      mockProbeChannel((call) async {
        expect(call.method, 'probe');
        return const {'dispatchDirectory': '/app/lib/arm64'};
      });

      final result = await probeStudioTensorNpu(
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

      expect(probedDir, '/app/lib/arm64');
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
      'Google Tensor dispatch library',
    ),
    (
      'unavailable without reason',
      LiteRtLmNpuDispatchReport(
        status: LiteRtLmNpuDispatchStatus.missingDispatcher,
        hasPlacementAbi: true,
      ),
      'Studio could not verify the installed Google Tensor dispatch library.',
    ),
  ]) {
    test('returns unavailable when dispatch probe reports $label', () async {
      mockProbeChannel((call) async {
        expect(call.method, 'probe');
        return const {'dispatchDirectory': '/app/lib/arm64'};
      });

      final result = await probeStudioTensorNpu(
        isAndroidHost: true,
        probeDispatch: ({String? dispatchLibDir}) async => report,
      );

      expect(result.dispatchDirectory, isNull);
      expect(result.unavailableReason, contains(expectedSubstring));
    });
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

        final result = await probeStudioTensorNpu(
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
      mockProbeChannel(
        (call) async => const {'dispatchDirectory': '/app/lib/arm64'},
      );

      final probed = await probeStudioTensorNpu(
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
        tensorNpu: probed,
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
