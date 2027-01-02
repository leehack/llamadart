@Tags(['local-only'])
@Timeout(Duration(minutes: 60))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'fixtures/image_ip_adapter_comparison.dart';

void main() {
  final env = Platform.environment;
  final backend = env['LLAMADART_IP_ADAPTER_DEVICE'] ?? 'cpu';
  final device = backend == 'cpu' ? ComputeDevice.cpu : ComputeDevice.gpu;
  final abi = Abi.current();
  final compactParity = device == ComputeDevice.cpu && abi != Abi.macosArm64;
  final paritySize = compactParity ? 64 : 512;
  final paritySteps = compactParity ? 2 : 12;
  test(
    'SD 1.5 IP-Adapter steers, matches plain generation at zero, and recovers after cancellation',
    () async {
      File input(String key) {
        final path = env[key];
        if (path == null || path.trim().isEmpty || !File(path).existsSync()) {
          fail('IP-Adapter qualification requires an existing file for $key.');
        }
        return File(path);
      }

      final checkpoint = input('LLAMADART_SD15_MODEL');
      final adapter = input('LLAMADART_SD15_IP_ADAPTER');
      final plus = env['LLAMADART_IP_ADAPTER_VARIANT'] == 'plus'
          ? input('LLAMADART_SD15_IP_ADAPTER_PLUS')
          : null;
      final vision = input('LLAMADART_SD15_CLIP_VISION');
      final reference = input('LLAMADART_IP_ADAPTER_NATIVE_RGB');
      expect(const {
        Abi.macosArm64,
        Abi.linuxX64,
        Abi.windowsX64,
      }, contains(abi));

      ImageGenerationModel modelFor(File adapter) => ImageGenerationModel(
        ModelSource.path(checkpoint.path),
        components: [
          ImageModelComponent.auto(ModelSource.path(vision.path)),
          ImageModelComponent.auto(ModelSource.path(adapter.path)),
        ],
      );
      final model = modelFor(plus ?? adapter);
      final parityParams = ImageModelParams(
        device: device,
        threads: 2,
        // Keep the kernel modes explicit in both parity runs.
        flashAttention: false,
        vaeDirectConvolution: false,
      );
      final engine = await ImageGenerationEngine.load(
        model,
        params: parityParams,
      );
      addTearDown(engine.dispose);
      final caps = await engine.capabilities;
      expect(caps.modelVersion, 'SD 1.x');
      expect(caps.supportsIpAdapter, isTrue);
      expect(caps.backendName, switch (backend) {
        'cpu' => equals('CPU'),
        'metal' => startsWith('MTL'),
        'vulkan' => startsWith('Vulkan'),
        _ => fail('Unsupported IP-Adapter test backend: $backend'),
      });

      final orange = _reference();
      final blue = _reference(blue: true);
      final narrow = ImageIpAdapterPixels.rgb(
        width: 1,
        height: 4096,
        pixels: Uint8List(3 * 4096)..fillRange(0, 3 * 4096, 128),
      );
      ImageGenerationRequest request({
        ImageIpAdapterPixels? image,
        double strength = 0.8,
        String prompt = 'a lighthouse <image:',
        int size = 256,
        int steps = 4,
        int seed = 42,
        int count = 1,
        ImageGenerationSampler? sampler = ImageGenerationSampler.euler,
        ImageGenerationScheduler? scheduler = ImageGenerationScheduler.discrete,
      }) => image == null
          ? ImageGenerationRequest(
              prompt: prompt,
              width: size,
              height: size,
              steps: steps,
              seed: seed,
              count: count,
              sampler: sampler,
              scheduler: scheduler,
            )
          : IpAdapterImageGenerationRequest(
              prompt: prompt,
              ipAdapter: ImageIpAdapterCondition(
                image: image,
                strength: strength,
              ),
              width: size,
              height: size,
              steps: steps,
              seed: seed,
              count: count,
              sampler: sampler,
              scheduler: scheduler,
            );

      final evidence = <String, Object?>{
        'backend': caps.backendName,
        'runtimeVersion': caps.runtimeVersion,
      };
      Future<Uint8List> render(
        String name,
        ImageGenerationRequest settings, {
        ImageGenerationEngine? using,
      }) async {
        final result = (await (using ?? engine).generateImage(
          settings,
        )).images.single;
        expect(
          (result.width, result.height, result.channels),
          (settings.width, settings.height, 3),
        );
        evidence[name] = sha256.convert(result.pixels).toString();
        return result.pixels;
      }

      final parityRequest = request(
        image: orange,
        prompt: 'a lighthouse',
        seed: 7,
        size: paritySize,
        steps: paritySteps,
      );
      final native = reference.readAsBytesSync();
      final header = ascii.encode('P6\n$paritySize $paritySize\n255\n');
      expect(native.take(header.length), header);
      final parity = await render('nativeParity', parityRequest);
      expect(parity, Uint8List.sublistView(native, header.length));
      if (compactParity) expect(hasSpatialRgbVariation(parity), isTrue);
      evidence['nativeParitySize'] = paritySize;
      evidence['nativeParitySteps'] = paritySteps;

      final baseline = await render('plain', request());
      final conditioned = await render('orange', request(image: orange));
      var sum = 0;
      for (var i = 0; i < baseline.length; i++) {
        sum += (conditioned[i] - baseline[i]).abs();
      }
      final mae = sum / baseline.length;
      evidence['steeringMae'] = mae;
      expect(mae, greaterThan(1));
      expect(await render('blue', request(image: blue)), isNot(conditioned));
      expect(
        await render('weaker', request(image: orange, strength: 0.3)),
        isNot(conditioned),
      );
      expect(await render('repeat', request(image: orange)), conditioned);

      for (final (name, sampler, scheduler) in [
        (
          'euler',
          ImageGenerationSampler.euler,
          ImageGenerationScheduler.discrete,
        ),
        ('default', null, null),
        ('lcm', ImageGenerationSampler.lcm, null),
      ]) {
        final plain = await render(
          'plain-$name',
          request(sampler: sampler, scheduler: scheduler),
        );
        final zero = await render(
          'zero-$name',
          request(
            image: orange,
            strength: 0,
            sampler: sampler,
            scheduler: scheduler,
          ),
        );
        expect(zero, plain, reason: 'zero strength with $name selectors');
      }
      expect(await render('plain-after-adapter', request()), baseline);
      await render('narrow', request(image: narrow));

      const maxSeed = 0x7fffffffffffffff;
      final batch = await engine.generateImage(
        request(seed: maxSeed, size: 64, steps: 2, count: 2),
      );
      final zeroBatch = await engine.generateImage(
        request(
          image: orange,
          strength: 0,
          seed: maxSeed,
          size: 64,
          steps: 2,
          count: 2,
        ),
      );
      expect(batch.images, hasLength(2));
      expect(
        zeroBatch.images.map((image) => image.pixels),
        batch.images.map((image) => image.pixels),
      );
      expect(
        batch.images.last.pixels,
        (await engine.generateImage(
          request(seed: 0, size: 64, steps: 2),
        )).images.single.pixels,
      );
      evidence['maxSeedBatchZero'] = true;

      final task = await engine.generate(request(image: narrow, steps: 30));
      var cancelledWhileSampling = false;
      await for (final event in task.events) {
        if (event case ImageGenerationProgressEvent(
          phase: ImageGenerationPhase.sampling,
          :final step,
        ) when step > 0 && !cancelledWhileSampling) {
          cancelledWhileSampling = true;
          task.cancel();
        }
      }
      expect(cancelledWhileSampling, isTrue);
      expect((await task.done).state, ImageGenerationCompletionState.cancelled);
      expect(
        await render('orange-after-cancel', request(image: orange)),
        conditioned,
      );
      expect(await render('plain-after-cancel', request()), baseline);
      await engine.dispose();
      expect((await engine.capabilities).supportsIpAdapter, isFalse);
      if (plus != null) {
        final classic = await ImageGenerationEngine.load(
          modelFor(adapter),
          params: parityParams,
        );
        addTearDown(classic.dispose);
        expect((await classic.capabilities).supportsIpAdapter, isTrue);
        final classicPixels = await render(
          'classic-after-plus',
          request(image: orange),
          using: classic,
        );
        expect(classicPixels, isNot(conditioned));
        expect(
          await render(
            'classic-repeat',
            request(image: orange),
            using: classic,
          ),
          classicPixels,
        );
        await classic.dispose();

        final reloaded = await ImageGenerationEngine.load(
          model,
          params: parityParams,
        );
        addTearDown(reloaded.dispose);
        expect((await reloaded.capabilities).supportsIpAdapter, isTrue);
        expect(
          await render(
            'plus-after-classic',
            request(image: orange),
            using: reloaded,
          ),
          conditioned,
        );
        await reloaded.dispose();
      }
      if (backend == 'vulkan') {
        final defaults = await ImageGenerationEngine.load(
          model,
          params: const ImageModelParams(device: ComputeDevice.gpu, threads: 2),
        );
        addTearDown(defaults.dispose);
        final defaultCaps = await defaults.capabilities;
        expect(defaultCaps.backendName, caps.backendName);
        expect(defaultCaps.supportsIpAdapter, isTrue);
        final actual = await render(
          'vulkanDefault',
          parityRequest,
          using: defaults,
        );
        final unconditioned = await render(
          'vulkanDefaultUnconditioned',
          request(
            prompt: parityRequest.prompt,
            seed: 7,
            size: paritySize,
            steps: paritySteps,
          ),
          using: defaults,
        );
        final defaultMae = expectDefaultIpAdapterParity(
          actual: actual,
          nativeParity: parity,
          unconditioned: unconditioned,
        );
        if (plus != null) expect(defaultMae, lessThan(6));
        evidence['vulkanDefaultMae'] = defaultMae;
        await defaults.dispose();
      }
      print(jsonEncode(evidence));
    },
  );
}

ImageIpAdapterPixels _reference({bool blue = false}) {
  // Match the native test's procedural references for the seed-7 replay.
  const size = 224;
  final rgb = Uint8List(size * size * 3);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final offset = (y * size + x) * 3;
      rgb[offset] = blue ? 20 : 220;
      rgb[offset + 1] = blue
          ? 60
          : (x ~/ 28).isOdd
          ? 40
          : 160;
      rgb[offset + 2] = blue ? ((x ~/ 56 + y ~/ 56).isOdd ? 230 : 90) : 20;
    }
  }
  return ImageIpAdapterPixels.rgb(width: size, height: size, pixels: rgb);
}
