@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:llamadart/src/platform/io/mobile_runtime_diagnostics_io.dart';
import 'package:llamadart/src/platform/io/mobile_runtime_devices.dart';
import 'package:test/test.dart';

const _privateDir = '/data/app/~~canary/com.private.user/lib/arm64';
const _privateFrameworks = '/var/containers/PRIVATE/App.app/Frameworks';

void main() {
  test(
    'production collector forwards device opt-in through the isolate',
    () async {
      final passive = await collectMobileRuntimeSetupReport();
      final optedIn = await collectMobileRuntimeSetupReport(probeDevices: true);
      expect(passive.scope, 'mobile_app_setup');
      expect(optedIn.scope, 'mobile_app_device_setup');
    },
  );

  group('resident Vulkan adapter', () {
    late int countCalls;
    late NativeCallable<Int32 Function()> count;

    setUp(() {
      countCalls = 0;
      count = NativeCallable<Int32 Function()>.isolateLocal(() {
        countCalls++;
        return 0;
      }, exceptionalReturn: -1);
      addTearDown(count.close);
    });

    MobileSetupLibrary resident(Pointer<Void> info) {
      final library = openResidentMobileImage(
        'libllamadart.so',
        android: true,
        open: (_, _) => Pointer<Void>.fromAddress(1),
        lookup: (_, symbol) => switch (symbol) {
          'llama_dart_vulkan_get_device_count' => count.nativeFunction.cast(),
          'llama_dart_vulkan_get_device_info' => info,
          _ => throw StateError('Unexpected device export $symbol'),
        },
        close: (_) {},
        process: DynamicLibrary.process(),
      )!;
      addTearDown(library.close);
      return library;
    }

    test(
      'passes Vulkan and OpenCL packaging to their respective arguments',
      () {
        final info =
            NativeCallable<
              Int32 Function(Int32, Pointer<llama_dart_vulkan_device_info>)
            >.isolateLocal(
              (int _, Pointer<llama_dart_vulkan_device_info> _) => -1,
              exceptionalReturn: -1,
            );
        addTearDown(info.close);
        final library = resident(info.nativeFunction.cast());
        final result = library.probeVulkan(
          vulkanBundled: false,
          openClBundled: true,
        );
        expect(result.limitations, ['VULKAN_NO_DEVICES']);
        expect(result.gpu, 'unknown');
        expect(countCalls, 1);
      },
    );

    test('refuses a null info export before starting the Vulkan query', () {
      final result = resident(
        nullptr,
      ).probeVulkan(vulkanBundled: true, openClBundled: false);
      expect(countCalls, 0);
      expect(result.limitations, ['DEVICE_PROBE_UNSUPPORTED']);
    });
  });

  test('resident llama.cpp Metal adapter refuses a null info export', () {
    var countCalls = 0;
    final count = NativeCallable<Int32 Function()>.isolateLocal(() {
      countCalls++;
      return 0;
    }, exceptionalReturn: -5);
    addTearDown(count.close);
    final library = openResidentMobileImage(
      'llama.framework/llama',
      android: false,
      open: (_, _) => Pointer<Void>.fromAddress(1),
      lookup: (_, symbol) => switch (symbol) {
        'llama_dart_gpu_device_count' => count.nativeFunction.cast(),
        'llama_dart_gpu_device_get_info' => nullptr,
        _ => throw StateError('Unexpected device export $symbol'),
      },
      close: (_) {},
      process: DynamicLibrary.process(),
    )!;
    addTearDown(library.close);
    expect(library.probeLlamaMetal().limitations, ['DEVICE_PROBE_UNSUPPORTED']);
    expect(countCalls, 0);
  });

  test('production wiring preserves an incomplete Android inventory', () {
    final host = createMobileSetupHost(os: 'android', abi: Abi.androidArm64);
    expect(host.androidInventoryComplete, isFalse);
  });

  test('production iOS wiring only acquires a resident image', () async {
    final scratch = Directory.systemTemp.createTempSync('s124p-loader-');
    addTearDown(() => scratch.deleteSync(recursive: true));
    final file = '${scratch.path}/libsetup-test.dylib';
    final source = File('${scratch.path}/symbol.c')
      ..writeAsStringSync('int setup_test_marker(void) { return 19; }');
    final compile = await Process.run('cc', [
      '-dynamiclib',
      source.path,
      '-o',
      file,
    ]);
    expect(compile.exitCode, 0, reason: '${compile.stderr}');
    final host = createMobileSetupHost(os: 'ios', abi: Abi.iosArm64);
    final absent = host.loadedLibrary(file);
    absent?.close();
    expect(absent, isNull);

    final original = DynamicLibrary.open(file);
    addTearDown(original.close);
    final resident = host.loadedLibrary(file);
    expect(resident, isNotNull);
    addTearDown(resident!.close);
    expect(resident.readMarker('setup_test_marker'), 19);
  }, skip: !Platform.isMacOS);

  test('the production host wires resident, ordinary and process lookups', () {
    final scratch = Directory.systemTemp.createTempSync('mobile-loader-');
    addTearDown(() => scratch.deleteSync());
    final missing = '${scratch.path}/libLiteRtLm.so';
    final host = createMobileSetupHost(
      os: Platform.isMacOS ? 'ios' : 'android',
      abi: Abi.current(),
    );
    expect(host.loadedLibrary(missing), isNull);
    expect(() => host.openAndroid(missing), throwsArgumentError);
    final handle = host.processLibrary();
    expect(handle.hasSymbol('malloc'), isTrue);
    handle.close();
    expect(handle.hasSymbol('malloc'), isTrue);
  }, skip: !Platform.isMacOS && !Platform.isLinux);

  for (final complete in [true, false]) {
    test(
      'resident Android cores take precedence with inventory complete=$complete',
      () {
        final host = _Fixture.android()
          ..completeInventory = complete
          ..androidPath = '/data/user/0/PRIVATE/splitcompat/lib/'
          ..unlisted = {
            'libllamadart.so',
            'libLiteRtLm.so',
            'libstable-diffusion.so',
          }
          ..residentAndroid = {'libllamadart.so', 'libstable-diffusion.so'}
          ..files = [];
        final report = host.collect();
        expect(
          report.runtimes.map((runtime) => runtime.loadCode),
          everyElement('SURFACE_OBSERVED'),
        );
        expect(
          report.runtimes.map((runtime) => runtime.packaging),
          everyElement('extracted_jnilibs'),
        );
        expect(host.opened, isEmpty);
        expect(host.closed, [
          'libllamadart.so',
          'libLiteRtLm.so',
          'libstable-diffusion.so',
        ]);
        expect(report.toText(), isNot(contains('PRIVATE')));
      },
    );

    test(
      'Android reports absent libraries with inventory complete=$complete',
      () {
        final host = _Fixture.android()
          ..completeInventory = complete
          ..unlisted = {
            'libllamadart.so',
            'libLiteRtLm.so',
            'libstable-diffusion.so',
          }
          ..liteResident = false
          ..cpuInfo = 'Features: fp asimd';
        final report = host.collect();
        expect(
          report.runtimes.map((runtime) => runtime.loadCode),
          everyElement(complete ? 'NOT_INSTALLED' : 'NOT_CHECKED'),
        );
        expect(
          report.runtimes.map((runtime) => runtime.packaging),
          everyElement(complete ? 'not_installed' : 'unknown'),
        );
        expect(host.opened, isEmpty);
        expect(host.cpuReads, 0);
      },
    );
  }

  test('keeps observed Android packaging when a cold open fails', () {
    final host = _Fixture.android()
      ..androidPath = '/data/app/PRIVATE/base.apk!/lib/arm64-v8a/'
      ..errors['libllamadart.so'] =
          'dlopen failed: library "libllamadart.so" not found';
    final llama = host.collect().runtimes.first;
    expect(llama.loadCode, 'LOADER_FAILED');
    expect(llama.packaging, 'apk_backed');
  });

  test(
    'Android refuses the image runtime before opening it on an older CPU',
    () {
      final host = _Fixture.android()..cpuInfo = 'Features: fp asimd';
      final image = host.collect().runtimes.last;
      expect(image.loadCode, 'CPU_ISA_UNSUPPORTED');
      expect(image.status, 'blocked');
      expect(host.opened, isNot(contains('libstable-diffusion.so')));
      expect(host.opened, contains('libllamadart.so'));
      expect(host.opened, isNot(contains('libLiteRtLm.so')));
    },
  );

  test(
    'unreadable or partial per-core Arm features refuse the image runtime',
    () {
      for (final cpuInfo in [
        null,
        'Features: asimddp fphp asimdhp\nFeatures: asimd',
      ]) {
        final host = _Fixture.android()..cpuInfo = cpuInfo;
        expect(host.collect().runtimes.last.loadCode, 'CPU_ISA_UNSUPPORTED');
        expect(host.opened, isNot(contains('libstable-diffusion.so')));
      }
    },
  );

  test(
    'Android observes the first supported CPU module and closes every handle',
    () {
      final host = _Fixture.android();
      final report = host.collect();
      final [llama, lite, image] = report.runtimes;
      expect(report.operatingSystem, 'android');
      expect(report.androidApiLevel, 36);
      expect(llama.status, 'degraded');
      expect(llama.loadCode, 'SURFACE_OBSERVED');
      expect(llama.defaultBackend, 'cpu');
      expect(llama.packaging, 'extracted_jnilibs');
      expect(llama.bundledBackends, ['cpu', 'vulkan', 'opencl', 'hexagon']);
      expect(llama.cpuVariant, 'android_armv8.6_1');
      expect(_codes(llama), [
        'ANDROID_DEFAULT_CPU',
        'ANDROID_OPENCL_NAMESPACE_UNKNOWN',
        'ANDROID_FASTRPC_NAMESPACE_UNKNOWN',
      ]);
      expect(lite.cApiVersion, '1.2.0');
      expect(lite.defaultBackend, 'gpu');
      expect(lite.gpuUsability, 'unknown');
      expect(image.defaultBackend, 'cpu');
      expect(image.gpuUsability, 'unavailable');
      expect(_codes(image), ['BACKEND_NOT_BUNDLED']);
      expect(host.opened, [
        'libllamadart.so',
        '$_privateDir/libggml-cpu-android_armv9.2_2.so',
        '$_privateDir/libggml-cpu-android_armv8.6_1.so',
        'libstable-diffusion.so',
      ]);
      expect(host.closed, [
        '$_privateDir/libggml-cpu-android_armv9.2_2.so',
        '$_privateDir/libggml-cpu-android_armv8.6_1.so',
        'libllamadart.so',
        'libLiteRtLm.so',
        'libstable-diffusion.so',
      ]);
      expect(host.invoked, isNot(contains('sd_dart_gpu_device_count')));
      expect(host.invoked, isNot(contains('llama_backend_init')));
    },
  );

  test('APK path does not authorize scanning or opening split sidecars', () {
    final host = _Fixture.android()
      ..completeInventory = true
      ..androidPath = '/data/app/PRIVATE/base.apk!/lib/arm64-v8a/';
    final [llama, lite, _] = host.collect().runtimes;
    expect(llama.packaging, 'apk_backed');
    expect(llama.cpuVariant, 'unknown');
    expect(llama.bundledBackends, ['cpu', 'vulkan', 'opencl', 'hexagon']);
    expect(_codes(llama), [
      'ANDROID_DEFAULT_CPU',
      'ANDROID_JNILIBS_NOT_EXTRACTED',
      'ANDROID_OPENCL_NAMESPACE_UNKNOWN',
      'ANDROID_FASTRPC_NAMESPACE_UNKNOWN',
    ]);
    expect(host.listedDirectories, isEmpty);
    expect(host.invoked, isNot(contains('ggml_backend_score')));
    expect(_codes(lite), contains('NPU_EXTRACTION_DISABLED'));
    expect(host.opened, ['libllamadart.so', 'libstable-diffusion.so']);
  });

  test(
    'Android x64 APK reports the bundled baseline CPU with an unknown variant',
    () {
      final host = _Fixture.android()
        ..abi = Abi.androidX64
        ..completeInventory = true
        ..androidPath = '/data/app/PRIVATE/base.apk!/lib/x86_64/'
        ..files = ['libggml-cpu.so', 'libggml-vulkan.so'];
      final llama = host.collect().runtimes.first;
      expect(llama.bundledBackends, ['cpu', 'vulkan']);
      expect(llama.cpuVariant, 'unknown');
      expect(host.opened, ['libllamadart.so']);
    },
  );

  test(
    'extracted sidecars can be observed when app inventory cannot list them',
    () {
      final host = _Fixture.android()
        ..completeInventory = false
        ..unlisted = {
          'libggml-cpu-android_armv8.6_1.so',
          'libggml-opencl.so',
          'libggml-hexagon.so',
        }
        ..files = [
          'libggml-cpu-android_armv8.6_1.so',
          'libggml-opencl.so',
          'libggml-hexagon.so',
        ]
        ..residentAndroid = {'$_privateDir/libggml-cpu-android_armv8.6_1.so'};
      final llama = host.collect(probeDevices: true).runtimes.first;
      expect(llama.bundledBackends, ['cpu', 'opencl', 'hexagon']);
      expect(llama.cpuVariant, 'android_armv8.6_1');
      expect(
        _codes(llama),
        containsAll([
          'ANDROID_OPENCL_NAMESPACE_UNKNOWN',
          'ANDROID_FASTRPC_NAMESPACE_UNKNOWN',
        ]),
      );
      expect(host.deviceProbes, [('libllamadart.so', null, true)]);
    },
  );

  test(
    'incomplete APK lists observed modules without claiming the other routes absent',
    () {
      final host = _Fixture.android()
        ..androidPath = '/data/app/PRIVATE/base.apk!/lib/arm64-v8a/'
        ..files = ['libggml-opencl.so'];
      final report = host.collect(probeDevices: true);
      final llama = report.runtimes.first;
      expect(llama.bundledBackends, ['opencl']);
      expect(llama.cpuVariant, 'unknown');
      expect(report.toText(), contains('CPU variant unknown'));
      expect(
        (report.toJson()['runtime_checks'] as List).first,
        containsPair('cpu_variant', 'unknown'),
      );
      expect(_codes(llama), contains('ANDROID_OPENCL_NAMESPACE_UNKNOWN'));
      expect(
        _codes(llama),
        isNot(contains('ANDROID_FASTRPC_NAMESPACE_UNKNOWN')),
      );
      expect(host.deviceProbes, [('libllamadart.so', null, true)]);
    },
  );

  test('a complete inventory can establish that no CPU sidecar is bundled', () {
    final host = _Fixture.android()
      ..completeInventory = true
      ..androidPath = '/data/app/PRIVATE/base.apk!/lib/arm64-v8a/'
      ..files = [];
    final llama = host.collect(probeDevices: true).runtimes.first;
    expect(llama.bundledBackends, isEmpty);
    expect(llama.cpuVariant, isNull);
    expect(host.deviceProbes, [('libllamadart.so', false, false)]);
  });

  test(
    'an extracted CPU module remains bundled if its variant cannot be checked',
    () {
      final host = _Fixture.android()
        ..files = ['libggml-cpu-android_armv8.6_1.so']
        ..unsafe = {'libggml-cpu-android_armv8.6_1.so'};
      final llama = host.collect().runtimes.first;
      expect(llama.bundledBackends, ['cpu']);
      expect(llama.cpuVariant, 'unknown');
      expect(
        host.opened,
        isNot(contains('$_privateDir/libggml-cpu-android_armv8.6_1.so')),
      );
    },
  );

  test('Android probes only Vulkan, with the APK sidecar inventory', () {
    final host = _Fixture.android()
      ..completeInventory = true
      ..androidPath = '/data/app/PRIVATE/base.apk!/lib/arm64-v8a/'
      ..unlisted = {'libggml-opencl.so'};
    final defaultReport = host.collect();
    expect(host.deviceProbes, isEmpty);
    expect(defaultReport.scope, 'mobile_app_setup');
    host.opened.clear();
    final report = host.collect(probeDevices: true);
    final [llama, lite, image] = report.runtimes;
    expect(report.scope, 'mobile_app_device_setup');
    expect(host.deviceProbes, [('libllamadart.so', true, false)]);
    expect(host.opened, ['libllamadart.so', 'libstable-diffusion.so']);
    expect(llama.defaultBackend, 'cpu');
    expect(llama.gpuUsability, 'available');
    expect(_codes(lite), contains('DEVICE_PROBE_UNSUPPORTED'));
    expect(image.gpuUsability, 'unavailable');
    expect(_codes(image), ['BACKEND_NOT_BUNDLED']);
  });

  test('passes all three OpenCL inventory states to the Android probe', () {
    for (final (complete, unlisted, bundled) in [
      (false, <String>{}, true),
      (true, {'libggml-opencl.so'}, false),
      (false, {'libggml-opencl.so'}, null),
    ]) {
      final host = _Fixture.android()
        ..completeInventory = complete
        ..androidPath = '/data/app/PRIVATE/base.apk!/lib/arm64-v8a/'
        ..unlisted = unlisted;
      host.collect(probeDevices: true);
      expect(host.deviceProbes, [('libllamadart.so', true, bundled)]);
    }
  });

  test('carries the Adreno fallback policy to the rendered refusal', () {
    final host = _Fixture.android()
      ..vulkanProbe = (
        gpu: 'unknown',
        devices: [],
        limitations: ['ANDROID_QUALCOMM_VULKAN_REFUSED'],
        canTryAdrenoOpenCl: true,
      );
    final report = host.collect(probeDevices: true);
    expect(report.runtimes.first.gpuUsability, 'unknown');
    expect(report.toText(), contains('explicitly select GpuBackend.opencl'));
  });

  test('Android does not probe an unadmitted or absent llama.cpp', () {
    final wrongAbi = _Fixture.android()..llamaIdentity = 'other';
    final absent = _Fixture.android()
      ..completeInventory = true
      ..unlisted = {'libllamadart.so'};
    for (final host in [wrongAbi, absent]) {
      final report = host.collect(probeDevices: true);
      expect(report.runtimes.first.loadCode, isNot('SURFACE_OBSERVED'));
      expect(host.deviceProbes, isEmpty);
    }
  });

  test('the ordinary loader never receives an unsafe CPU sidecar', () {
    const unsafe = 'libggml-cpu-android_armv8.6_1.so';
    final host = _Fixture.android()..unsafe = {unsafe};
    expect(host.collect().runtimes.first.cpuVariant, 'android_armv8.2_1');
    expect(host.opened, isNot(contains('$_privateDir/$unsafe')));
  });

  test('Proc maps fallback requires an identified runtime mapping', () {
    final host = _Fixture.android()
      ..androidPath = null
      ..maps =
          '0001-0002 r-xp 0000000 00:00 1 $_privateDir/libllamadart.so\n'
          '0002-0003 r-xp 0000000 00:00 2 /data/app/PRIVATE/base.apk';
    final [llama, lite, _] = host.collect().runtimes;
    expect(llama.packaging, 'extracted_jnilibs');
    expect(lite.packaging, 'unknown');
    expect(lite.status, 'ready');
    expect(_codes(lite), contains('NPU_DISPATCH_UNVERIFIED'));
  });

  for (final (dispatch, api, firmware, expected) in [
    (<String>[], '36', 'CURRENT', 'NPU_DISPATCH_MISSING'),
    (
      ['libLiteRtDispatch_A.so', 'libLiteRtDispatch_B.so'],
      '36',
      'CURRENT',
      'NPU_MULTIPLE_DISPATCHERS',
    ),
    (
      ['libLiteRtDispatch_GoogleTensor.so'],
      '35',
      'CURRENT',
      'NPU_TENSOR_FIRMWARE_UNSUPPORTED',
    ),
    (
      ['libLiteRtDispatch_GoogleTensor.so'],
      '36',
      'BP2A.PRIVATE',
      'NPU_TENSOR_FIRMWARE_UNSUPPORTED',
    ),
    (
      ['libLiteRtDispatch_GoogleTensor.so'],
      '36',
      'CURRENT',
      'NPU_DISPATCH_UNVERIFIED',
    ),
    (['libLiteRtDispatch_A.so'], '36', 'CURRENT', 'NPU_DISPATCH_UNVERIFIED'),
  ]) {
    test('NPU classifies dispatch evidence as $expected ($api, $firmware)', () {
      final host = _Fixture.android()
        ..api = api
        ..firmware = firmware
        ..files = dispatch;
      expect(_codes(host.collect().runtimes[1]), contains(expected));
      expect(host.opened, isNot(contains(anyOf(dispatch))));
    });
  }

  test(
    'Android x64 omits Arm-only checks and reports an unpublished image runtime',
    () {
      final host = _Fixture.android()..abi = Abi.androidX64;
      final [llama, lite, image] = host.collect().runtimes;
      expect(llama.defaultBackend, 'cpu');
      expect(
        lite.issues.where((issue) => issue.code.startsWith('NPU')),
        isEmpty,
      );
      expect(image.loadCode, 'UNPUBLISHED_ABI');
      expect(host.opened, isNot(contains('libstable-diffusion.so')));
    },
  );

  test(
    'iOS simulator CPU policy and physical iOS Metal policy remain distinct',
    () {
      final simulator = _Fixture.ios()..simulator = true;
      final device = _Fixture.ios();
      final [simLlama, _, _] = simulator.collect().runtimes;
      final [physicalLlama, lite, image] = device.collect().runtimes;
      expect(simLlama.status, 'degraded');
      expect(simLlama.defaultBackend, 'cpu');
      expect(simLlama.gpuUsability, 'unavailable');
      expect(_codes(simLlama), ['IOS_SIMULATOR_METAL_DISABLED']);
      expect(physicalLlama.status, 'ready');
      expect(physicalLlama.defaultBackend, 'metal');
      expect(physicalLlama.gpuUsability, 'unknown');
      for (final runtime in [physicalLlama, lite, image]) {
        expect(runtime.packaging, 'in_process');
        expect(runtime.loadCode, 'SURFACE_OBSERVED');
      }
      expect(simulator.opened, isEmpty);
      expect(device.opened, isEmpty);
      expect(simulator.closed, isEmpty);
      expect(device.closed, isEmpty);
    },
  );

  test(
    'Intel iOS simulator skips unpublished LiteRT-LM even with exports present',
    () {
      final host = _Fixture.ios()..abi = Abi.iosX64;
      final report = host.collect();
      expect(report.isSimulator, isTrue);
      expect(report.runtimes[1].loadCode, 'UNPUBLISHED_ABI');
      expect(report.runtimes.first.defaultBackend, 'cpu');
    },
  );

  test(
    'physical iOS probes both admitted resident Metal runtimes on opt-in',
    () {
      final host = _Fixture.ios();
      final passive = host.collect();
      expect(passive.runtimes.map((runtime) => runtime.gpuUsability), [
        'unknown',
        'unknown',
        'unknown',
      ]);
      final checks = (passive.toJson()['runtime_checks'] as List).cast<Map>();
      expect(checks, everyElement(isNot(contains('devices'))));
      expect(host.deviceProbes, isEmpty);
      final [llama, lite, image] = host.collect(probeDevices: true).runtimes;
      expect(llama.gpuUsability, 'available');
      expect(_codes(llama), isEmpty);
      expect(_codes(lite), ['DEVICE_PROBE_UNSUPPORTED']);
      expect(image.gpuUsability, 'available');
      expect(host.deviceProbes, [
        ('llama-metal:<process>', null, false),
        ('metal:<process>', null, false),
      ]);
      expect(host.opened, isEmpty);
    },
  );

  test('an older admitted llama.cpp wrapper lacks only the opt-in probe', () {
    final host = _Fixture.ios()
      ..missing = {
        'llama_dart_gpu_device_count',
        'llama_dart_gpu_device_get_info',
      };
    final passive = host.collect().runtimes.first;
    final probed = host.collect(probeDevices: true).runtimes.first;
    for (final runtime in [passive, probed]) {
      expect(runtime.loadCode, 'SURFACE_OBSERVED');
      expect(runtime.status, 'ready');
      expect(runtime.gpuUsability, 'unknown');
      expect(runtime.devices, isEmpty);
    }
    expect(_codes(passive), isEmpty);
    expect(_codes(probed), ['DEVICE_PROBE_UNSUPPORTED']);
  });

  test('physical iOS skips Metal for absent, cold or unadmitted llama.cpp', () {
    final absent = _Fixture.ios()..inProcess = false;
    final cold = _Fixture.ios()
      ..inProcess = false
      ..inactiveFrameworks = {'llama'};
    final foreign = _Fixture.ios()..llamaIdentity = 'other-commit';
    final wrongAbi = _Fixture.ios()
      ..markerOverrides = {'llama_dart_tts_api_version': 2};
    for (final (host, code) in [
      (absent, 'NOT_INSTALLED'),
      (cold, 'NOT_CHECKED'),
      (foreign, 'IDENTITY_NOT_ADMITTED'),
      (wrongAbi, 'ABI_UNKNOWN'),
    ]) {
      final llama = host.collect(probeDevices: true).runtimes.first;
      expect(llama.loadCode, code);
      expect(llama.devices, isEmpty);
      expect(
        host.deviceProbes.map((probe) => probe.$1),
        isNot(contains(startsWith('llama-metal:'))),
      );
      expect(host.opened, isEmpty);
    }
  });

  test('both iOS simulator ABIs skip device calls', () {
    for (final (abi, isSimulator) in [
      (Abi.iosArm64, true),
      (Abi.iosX64, false),
    ]) {
      final host = _Fixture.ios()
        ..abi = abi
        ..simulator = isSimulator;
      final [llama, _, image] = host.collect(probeDevices: true).runtimes;
      expect(host.deviceProbes, isEmpty);
      expect(llama.gpuUsability, 'unavailable');
      expect(_codes(llama), ['IOS_SIMULATOR_METAL_DISABLED']);
      expect(_codes(image), ['IOS_SIMULATOR_DEVICE_PROBE_SKIPPED']);
    }
  });

  test(
    'physical iOS skips Metal when the image runtime is absent, cold or unadmitted',
    () {
      final absent = _Fixture.ios()..inProcess = false;
      final cold = _Fixture.ios()
        ..inProcess = false
        ..inactiveFrameworks = {'stable_diffusion'};
      final foreign = _Fixture.ios()..sdCommit = 'other-commit';
      for (final (host, code) in [
        (absent, 'NOT_INSTALLED'),
        (cold, 'NOT_CHECKED'),
        (foreign, 'IDENTITY_NOT_ADMITTED'),
      ]) {
        expect(host.collect(probeDevices: true).runtimes.last.loadCode, code);
        expect(
          host.deviceProbes,
          host.inProcess ? [('llama-metal:<process>', null, false)] : isEmpty,
        );
        expect(host.opened, isEmpty);
      }
    },
  );

  test('iOS fallback only observes already mapped frameworks', () {
    final host = _Fixture.ios()
      ..inProcess = false
      ..frameworks = {'LiteRtLm'}
      ..inactiveFrameworks = {'llama'};
    final [llama, lite, image] = host.collect().runtimes;
    expect(llama.loadCode, 'NOT_CHECKED');
    expect(llama.packaging, 'embedded_framework');
    expect(lite.packaging, 'embedded_framework');
    expect(lite.loadCode, 'SURFACE_OBSERVED');
    expect(image.status, 'not_installed');
    expect(host.opened, isEmpty);
    expect(host.closed, ['$_privateFrameworks/LiteRtLm.framework/LiteRtLm']);
  });

  test('Android never cold-opens LiteRT-LM even when a path is supplied', () {
    final host = _Fixture.android()..liteResident = false;
    final runtime = host.collect().runtimes[1];
    expect(runtime.loadCode, 'NOT_CHECKED');
    expect(runtime.packaging, 'extracted_jnilibs');
    expect(
      runtime.issues.single.problem,
      contains('only after the app loads it'),
    );
    expect(host.opened, isNot(contains('libLiteRtLm.so')));
  });

  test('unchecked Android closure never reaches the ordinary loader', () {
    final host = _Fixture.android()
      ..unsafe = {'libllamadart.so', 'libstable-diffusion.so'};
    final [llama, _, image] = host.collect().runtimes;
    expect(llama.loadCode, 'NOT_CHECKED');
    expect(image.loadCode, 'NOT_CHECKED');
    expect(host.opened, isEmpty);
  });

  test('iOS recognizes both native-assets framework spellings', () {
    final host = _Fixture.ios()
      ..inProcess = false
      ..frameworks = {'llamadart', 'stable-diffusion'};
    final [llama, _, image] = host.collect().runtimes;
    for (final runtime in [llama, image]) {
      expect(runtime.loadCode, 'SURFACE_OBSERVED');
      expect(runtime.packaging, 'embedded_framework');
    }
    expect(host.closed, [
      '$_privateFrameworks/llamadart.framework/llamadart',
      '$_privateFrameworks/stable-diffusion.framework/stable-diffusion',
    ]);
  });

  test(
    'resident image acquisition cannot cold-load and releases its handle',
    () {
      final closed = <int>[];
      final handle = Pointer<Void>.fromAddress(128);
      for (final (android, flags) in [(true, 0x5), (false, 0x11)]) {
        var present = false;
        MobileSetupLibrary? probe() => openResidentMobileImage(
          'framework',
          android: android,
          open: (_, mode) {
            expect(mode, flags);
            return present ? handle : nullptr;
          },
          lookup: (_, _) => nullptr,
          close: (owned) => closed.add(owned.address),
          process: DynamicLibrary.process(),
        );
        expect(probe(), isNull);
        present = true;
        probe()!.close();
      }
      expect(closed, [128, 128]);
    },
  );

  test('TTS and both LiteRT-LM stream markers reject incompatible ABIs', () {
    for (final (marker, runtime) in [
      ('llama_dart_tts_api_version', 0),
      ('stream_proxy_callback_abi_version', 1),
      ('stream_proxy_finish_reason_abi_version', 1),
    ]) {
      final host = _Fixture.android()..markerOverrides = {marker: -1};
      expect(host.collect().runtimes[runtime].loadCode, 'ABI_UNKNOWN');
    }
  });

  test('raw native identities must contain printable ASCII', () {
    final valid = 'stable release'.toNativeUtf8();
    final invalid = 'valid\u001bidentity'.toNativeUtf8();
    addTearDown(() => calloc.free(valid));
    addTearDown(() => calloc.free(invalid));
    expect(readMobileProbeIdentity(valid), 'stable release');
    expect(readMobileProbeIdentity(invalid), isNull);
  });

  test('refused or mismatched runtimes report only bounded loader facts', () {
    final host = _Fixture.android()
      ..api = '99999'
      ..maps = '0001-0002 r-xp 0000000 00:00 1 $_privateDir/libllamadart.so'
      ..firmware = 'BP2A.PRIVATE'
      ..errors = {
        'libllamadart.so':
            'dlopen failed: library "libusername_canary.so" needed or dlopened by '
            '"$_privateDir/libllamadart.so" is not accessible for the namespace "PRIVATE_NAMESPACE"',
      }
      ..sdCommit = 'PRIVATE_COMMIT';
    final report = host.collect();
    expect(report.androidApiLevel, isNull);
    expect(report.runtimes.first.loadCode, 'LINKER_NAMESPACE_BLOCKED');
    expect(report.runtimes.last.loadCode, 'IDENTITY_NOT_ADMITTED');
    expect(report.runtimes.last.defaultBackend, isNull);
    for (final format in [jsonEncode(report.toJson()), report.toText()]) {
      for (final canary in [
        '~~canary',
        'com.private.user',
        '/data/app/',
        'PRIVATE_UDID',
        'PRIVATE_NAMESPACE',
        'libusername_canary.so',
        'BP2A.PRIVATE',
        'PRIVATE_COMMIT',
      ]) {
        expect(format, isNot(contains(canary)));
      }
    }
  });

  test('identity, ABI and symbol refusals preserve handle ownership', () {
    final host = _Fixture.android()
      ..llamaIdentity = 'rejected'
      ..liteVersion = null
      ..missing = {'sd_dart_exit_free'};
    final report = host.collect();
    expect(report.runtimes.map((runtime) => runtime.loadCode), [
      'IDENTITY_NOT_ADMITTED',
      'ABI_UNKNOWN',
      'SYMBOL_MISSING',
    ]);
    expect(host.closed, [
      'libllamadart.so',
      'libLiteRtLm.so',
      'libstable-diffusion.so',
    ]);
  });
}

Iterable<String> _codes(LlamaRuntimeSetupRuntime runtime) =>
    runtime.issues.map((issue) => issue.code);

final class _Fixture {
  _Fixture.android() : os = 'android', abi = Abi.androidArm64;
  _Fixture.ios() : os = 'ios', abi = Abi.iosArm64;

  final String os;
  Abi abi;
  bool simulator = false;
  bool inProcess = true;
  bool liteResident = true;
  Set<String> residentAndroid = {};
  bool completeInventory = false;
  Set<String> unlisted = {};
  int cpuReads = 0;
  Set<String> unsafe = {};
  Map<String, int> markerOverrides = {};
  Set<String> frameworks = {};
  Set<String> inactiveFrameworks = {};
  String? androidPath = '$_privateDir/';
  String? cpuInfo = 'Features: asimddp fphp asimdhp';
  String? maps;
  String api = '36';
  String firmware = 'CURRENT';
  String? llamaIdentity =
      'llamadart-native-build/1;llama.cpp=$admittedLlamaCppCommit;variant=test;';
  String? sdCommit = stableDiffusionRuntimeCommit;
  ({int major, int minor, int patch})? liteVersion = (
    major: 1,
    minor: 2,
    patch: 0,
  );
  Map<String, String> errors = {};
  Set<String> missing = {};
  List<String> files = [
    'libggml-cpu-android_armv9.2_2.so',
    'libggml-cpu-android_armv8.6_1.so',
    'libggml-cpu-android_armv8.2_1.so',
    'libggml-vulkan.so',
    'libggml-opencl.so',
    'libggml-hexagon.so',
    'libLiteRtDispatch_GoogleTensor.so',
  ];
  final opened = <String>[];
  final closed = <String>[];
  final invoked = <String>[];
  final listedDirectories = <String>[];
  final deviceProbes = <(String, bool?, bool?)>[];
  MobileSetupDeviceProbe? vulkanProbe;

  LlamaRuntimeSetupReport collect({bool probeDevices = false}) =>
      buildMobileSetupReport(
        (
          os: os,
          osVersion: '18.3',
          abi: abi,
          dartVersion: '3.13.1',
          isIosSimulator: simulator,
          frameworksDirectory: _privateFrameworks,
          environment: {
            'SIMULATOR_UDID': 'PRIVATE_UDID',
            'LLAMADART_NATIVE_LIB_DIR': _privateDir,
          },
          androidProperty: (name) => name == 'ro.build.id' ? firmware : api,
          cpuInfo: () {
            cpuReads++;
            return cpuInfo;
          },
          procMaps: () => maps,
          listFiles: (directory) {
            listedDirectories.add(directory);
            return files;
          },
          fileExists: (path) =>
              inactiveFrameworks.contains(path.split('/').last),
          openAndroid: (name) {
            opened.add(name);
            if (errors[name] case final error?) throw ArgumentError(error);
            return _Library(this, name);
          },
          androidColdPath: (name) =>
              unsafe.contains(name) || unlisted.contains(name)
              ? null
              : name.startsWith('libggml-cpu')
              ? '$_privateDir/$name'
              : name,
          androidPackaging: (name) =>
              androidPath == null ||
                  unlisted.contains(name) ||
                  (name.startsWith('libggml-') && !files.contains(name))
              ? null
              : androidPath!.contains('!/')
              ? 'apk_backed'
              : 'extracted_jnilibs',
          androidInventoryComplete: completeInventory,
          processLibrary: () => _Library(this, '<process>'),
          loadedLibrary: (path) =>
              frameworks.contains(path.split('/').last) ||
                  residentAndroid.contains(path) ||
                  (path == 'libLiteRtLm.so' && liteResident)
              ? _Library(this, path)
              : null,
        ),
        packageVersion: '0.37.0',
        probeDevices: probeDevices,
      );
}

final class _Library implements MobileSetupLibrary {
  _Library(this.fixture, this.name);
  final _Fixture fixture;
  final String name;

  @override
  bool hasSymbol(String symbol) =>
      !fixture.missing.contains(symbol) &&
      (name != '<process>' || fixture.inProcess);

  @override
  int readMarker(String symbol) {
    fixture.invoked.add(symbol);
    if (fixture.markerOverrides[symbol] case final value?) return value;
    return switch (symbol) {
      'ggml_backend_score' => name.contains('9.2_2') ? 0 : 100,
      'stream_proxy_callback_abi_version' => 2,
      'stream_proxy_finish_reason_abi_version' ||
      'llama_dart_tts_api_version' ||
      'litert_lm_native_npu_abi_version' => 1,
      _ => throw StateError('Unexpected native call $symbol'),
    };
  }

  @override
  String? readIdentity(String symbol) {
    fixture.invoked.add(symbol);
    return switch (symbol) {
      'llama_dart_build_identity' => fixture.llamaIdentity,
      'sd_commit' => fixture.sdCommit,
      _ => throw StateError('Unexpected native identity $symbol'),
    };
  }

  @override
  ({int major, int minor, int patch})? liteRtVersion() => fixture.liteVersion;

  @override
  String? pathOf(String symbol) {
    final path = fixture.androidPath;
    return path == null ? null : '$path$name';
  }

  @override
  MobileSetupDeviceProbe probeVulkan({
    required bool? vulkanBundled,
    required bool? openClBundled,
  }) {
    fixture.deviceProbes.add((name, vulkanBundled, openClBundled));
    return fixture.vulkanProbe ??
        (
          gpu: 'available',
          devices: const [],
          limitations: const [],
          canTryAdrenoOpenCl: false,
        );
  }

  @override
  MobileSetupDeviceProbe probeLlamaMetal() {
    fixture.deviceProbes.add(('llama-metal:$name', null, false));
    final hasExports =
        hasSymbol('llama_dart_gpu_device_count') &&
        hasSymbol('llama_dart_gpu_device_get_info');
    return (
      gpu: hasExports ? 'available' : 'unknown',
      devices: const [],
      limitations: [if (!hasExports) 'DEVICE_PROBE_UNSUPPORTED'],
      canTryAdrenoOpenCl: false,
    );
  }

  @override
  MobileSetupDeviceProbe probeImageMetal() {
    fixture.deviceProbes.add(('metal:$name', null, false));
    return (
      gpu: 'available',
      devices: const [],
      limitations: const [],
      canTryAdrenoOpenCl: false,
    );
  }

  @override
  void close() {
    fixture.closed.add(name);
  }
}
