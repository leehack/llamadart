@TestOn('vm')
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
// ignore: implementation_imports
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:test/test.dart';

import 'fixtures/image_recipe_parity.dart';

void main() {
  test('image recipes qualify the current Stable Diffusion runtime', () {
    expect(qualifiedMetalRecipeRuntimes, contains(stableDiffusionReleaseTag));
    expect(qualifiedVulkanRecipeRuntimes, contains(stableDiffusionReleaseTag));
  });

  test(
    'ERNIE fallback requires explicit OOM evidence from the failing run',
    () {
      final generic = LlamaInferenceException(
        'Possible causes include running out of memory.',
      );
      final structured = LlamaImageOutOfMemoryException(
        'Native allocation failure.',
      );
      const oom = 'vk::Device::allocateMemory: ErrorOutOfDeviceMemory';
      const reset = 'vk::Queue::submit: ErrorDeviceLost';

      expect(vulkanRecipeOomEvidence(structured, []), isNull);
      expect(
        vulkanRecipeOomEvidence(structured, [
          'Host allocation: std::bad_alloc',
        ]),
        isNull,
      );
      expect(
        vulkanRecipeOomEvidence(structured, [oom]),
        'ErrorOutOfDeviceMemory',
      );
      expect(vulkanRecipeOomEvidence(generic, [oom]), 'ErrorOutOfDeviceMemory');
      expect(
        vulkanRecipeOomEvidence(generic, ['VK_ERROR_OUT_OF_DEVICE_MEMORY']),
        'VK_ERROR_OUT_OF_DEVICE_MEMORY',
      );
      expect(vulkanRecipeOomEvidence(generic, []), isNull);
      expect(
        vulkanRecipeOomEvidence(generic, ['Automatic fit can stream weights.']),
        isNull,
      );
      expect(vulkanRecipeOomEvidence(generic, [oom, reset]), isNull);
      expect(vulkanRecipeOomEvidence(null, [oom]), isNull);
      expect(
        vulkanRecipeOomEvidence(LlamaGpuDeviceLostException('GPU lost'), [oom]),
        isNull,
      );
    },
  );

  test(
    'image recipe parity rejects noise, constants, local damage and unedited RGB',
    () {
      const side = 128;
      final oracle = Uint8List.fromList([
        for (var y = 0; y < side; y++)
          for (var x = 0; x < side; x++) ...[40 + x, 80 + y, 180],
      ]);
      final unedited = Uint8List.fromList(oracle);
      for (var i = 0; i < unedited.length; i++) {
        unedited[i] += 5;
      }
      final damage = Uint8List.fromList(oracle);
      for (var row = 32; row < 64; row++) {
        damage.fillRange((row * side + 32) * 3, (row * side + 64) * 3, 0);
      }
      final random = Random(42);

      void compare(
        Uint8List candidate, {
        List<Uint8List> controls = const [],
      }) => expectVulkanRecipeParity(
        actual: candidate,
        oracle: oracle,
        side: side,
        label: 'control',
        unedited: controls,
      );

      compare(oracle);
      compare(Uint8List.fromList([for (final channel in oracle) channel + 2]));
      for (final candidate in [
        Uint8List.fromList(
          List.generate(oracle.length, (_) => random.nextInt(256)),
        ),
        Uint8List.fromList([
          for (var pixel = 0; pixel < side * side; pixel++) ...[120, 110, 100],
        ]),
      ]) {
        expect(() => compare(candidate), throwsA(isA<TestFailure>()));
      }
      expect(
        () => compare(damage),
        throwsA(
          predicate<TestFailure>(
            (failure) => failure.message!.contains('worst 32×32 tile'),
          ),
        ),
      );
      compare(unedited);
      expect(
        () => compare(unedited, controls: [unedited]),
        throwsA(isA<TestFailure>()),
      );
    },
  );
}
