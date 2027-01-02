@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:test/test.dart';

import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_bindings.dart'
    as sd;
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';

import '../../../support/fake_stable_diffusion_runtime.dart';

// The exports image generation depends on.
const _symbols = [
  'sd_dart_progress_enable',
  'sd_dart_progress_read',
  'sd_dart_ctx_create_v2',
  'sd_dart_generate_image_v2',
  'sd_dart_cancel_generation',
  'sd_dart_exit_free',
];

// The optional exports first shipped in stable-diffusion-native v0.2.0-2.
const _logSymbols = [
  'sd_dart_log_enable',
  'sd_dart_log_set_level',
  'sd_dart_log_read',
  'sd_dart_log_dropped',
  'sd_dart_last_error',
];
const _deviceMemorySymbols = [
  'sd_dart_gpu_device_count',
  'sd_dart_gpu_device_memory',
];

const _fp8MetalSymbols = ['sd_dart_ctx_create_v2'];

const _previewSymbols = [
  'sd_dart_preview_next_id',
  'sd_dart_ctx_supports_preview_v1',
  'sd_dart_generate_image_preview_v1',
  'sd_dart_preview_read',
];

// v0.3.0-4's Metal graph split; Dart reads only the threshold.
const _graphSplitSymbols = ['sd_dart_graph_split_threshold'];

// The root package does not bundle the stable_diffusion runtime, so these
// tests resolve the functions from stand-ins. That each name resolves to the
// runtime's own export is checked against the real runtime by
// example/basic_app/test/image_exit_teardown_e2e_test.dart.
void main() {
  test(
    'IP-Adapter programs require both exports, the release floor and OK',
    () {
      const statusName = 'sd_dart_program_status_v1';
      const runName = 'sd_dart_run_image_program_v1';
      var status = 0;
      var plusStatus = 5;
      final probe = NativeCallable<UnsignedInt Function(Int32)>.isolateLocal(
        (int program) => switch (program) {
          1 => status,
          2 => plusStatus,
          _ => 1,
        },
        exceptionalReturn: 1,
      );
      addTearDown(probe.close);
      for (final (tag, missing, available) in [
        ('v0.5.0-6', '', false),
        ('v0.5.0-7', statusName, false),
        ('v0.5.0-7', runName, false),
        ('v0.5.0-7', '', true),
        ('v0.5.0-8', '', true),
        ('v0.5.0-9', '', true),
      ]) {
        final calls = resolveFakeStableDiffusionExports((name) {
          if (name == missing) throw ArgumentError.value(name);
          return name == statusName
              ? probe.nativeFunction
              : Pointer.fromAddress(0x1000);
        }, releaseTag: tag)!;
        expect(calls.imageProgram != null, available);
        expect(calls.generateImage, isNotNull);
        status = 0;
        expect(calls.supportsIpAdapterProgramV1, available);
        plusStatus = 5;
        expect(calls.supportsIpAdapterPlusProgramV1, isFalse);
        plusStatus = 0;
        expect(calls.supportsIpAdapterPlusProgramV1, available);
        status = 5;
        expect(calls.supportsIpAdapterProgramV1, isFalse);
      }
    },
  );

  test('optionally binds the process-wide GPU loss query', () {
    const name = 'sd_dart_gpu_device_lost';
    final native = NativeCallable<Bool Function()>.isolateLocal(
      () => true,
      exceptionalReturn: false,
    );
    addTearDown(native.close);
    for (final exported in [false, true]) {
      final calls = resolveFakeStableDiffusionExports((symbol) {
        if (symbol != name) return Pointer.fromAddress(0x1000);
        if (!exported) throw ArgumentError.value(symbol);
        return native.nativeFunction;
      });
      expect(calls, isNotNull);
      expect(calls!.gpuDeviceLost?.call(), exported ? isTrue : isNull);
    }
  });

  test('guarded calls preserve raw device-loss status outside sd_status_t', () {
    const lost = sd.SD_DART_STATUS_DEVICE_LOST;
    expect(lost, 15);
    expect(() => sd.sd_status_t.fromValue(lost), throwsArgumentError);
    final exports = _RecordingExports()..statusOverride = lost;
    addTearDown(exports.close);
    final calls = resolveFakeStableDiffusionExports(exports.symbol)!;
    expect(calls.newContext(nullptr, nullptr), lost);
    expect(calls.generateImage(nullptr, nullptr, nullptr), lost);
    expect(calls.upscaler!.create(nullptr, nullptr), lost);
    expect(calls.upscaler!.upscale(nullptr, nullptr, nullptr), lost);
  });

  test(
    'upscaling requires the release floor and the complete symbol group',
    () {
      const symbols = [
        'sd_dart_upscaler_create_v1',
        'sd_dart_upscale_v1',
        'sd_dart_upscaler_cancel_v1',
        'sd_dart_upscaler_info_v1',
        'sd_dart_upscaler_progress_read_v1',
        'sd_upscaler_opt_create',
        'sd_upscale_opt_create',
      ];
      for (final tag in ['v0.5.0-1', 'v0.5.0-2', 'v0.5.1']) {
        for (final missing in [null, ...symbols]) {
          final calls = resolveFakeStableDiffusionExports(
            (name) => name == missing
                ? throw ArgumentError.value(name)
                : Pointer.fromAddress(0x1000),
            releaseTag: tag,
          );
          expect(
            calls,
            isNotNull,
            reason: 'image generation remains available',
          );
          expect(
            calls!.upscaler != null,
            tag != 'v0.5.0-1' && missing == null,
            reason: '$tag without $missing',
          );
        }
      }
    },
  );

  test('SDXL Diffusers requires the release floor and upscaler exports', () {
    for (final tag in ['v0.5.0-2', 'v0.5.0-3', 'v0.5.0-4', 'unknown']) {
      for (final missingUpscaler in [false, true]) {
        final calls = resolveFakeStableDiffusionExports(
          (name) => missingUpscaler && name == 'sd_dart_upscale_v1'
              ? throw ArgumentError.value(name)
              : Pointer.fromAddress(0x1000),
          releaseTag: tag,
        )!;
        expect(
          calls.supportsSdxlDiffusersV1,
          !missingUpscaler && (tag == 'v0.5.0-3' || tag == 'v0.5.0-4'),
          reason: '$tag with missing upscaler export: $missingUpscaler',
        );
      }
    }
  });

  test('fp16 Diffusers requires v0.5.0-4 and complete upscaler exports', () {
    for (final (tag, supported) in [
      ('unknown', false),
      ('v0.5.0-2', false),
      ('v0.5.0-3', false),
      ('v0.5.0-4', true),
      ('v0.5.0-10', true),
      ('v0.5.1', true),
    ]) {
      for (final missing in [null, 'sd_dart_upscale_v1']) {
        final calls = resolveFakeStableDiffusionExports(
          (name) => name == missing
              ? throw ArgumentError.value(name)
              : Pointer.fromAddress(0x1000),
          releaseTag: tag,
        )!;
        expect(
          calls.supportsDiffusersFp16V1,
          supported && missing == null,
          reason: '$tag / $missing',
        );
      }
    }
  });

  test('Vulkan attention cuts need the release floor and both exports', () {
    for (final (tag, supported) in [
      ('v0.5.0-7', false),
      ('v0.5.0-8', true),
      ('v0.5.0-10', true),
    ]) {
      for (final missing in [
        null,
        'sd_dart_gpu_device_lost',
        ..._graphSplitSymbols,
      ]) {
        final calls = resolveFakeStableDiffusionExports(
          (name) => name == missing
              ? throw ArgumentError.value(name)
              : Pointer.fromAddress(0x1000),
          releaseTag: tag,
        )!;
        expect(
          calls.supportsVulkanAttentionSplitV1,
          supported && missing == null,
          reason: '$tag / $missing',
        );
      }
    }
  });

  test('AYS needs the owner release floor and every preview export', () {
    for (final (tag, supported) in [
      ('v0.5.0', false),
      ('v0.5.0-1', true),
      ('v0.5.0-2', true),
      ('v0.5.0-3', true),
      ('invalid', false),
    ]) {
      for (final missing in [null, ..._previewSymbols]) {
        final calls = resolveFakeStableDiffusionExports(
          (name) => name == missing
              ? throw ArgumentError.value(name)
              : Pointer.fromAddress(0x1000),
          releaseTag: tag,
        )!;
        expect(
          calls.guardsAysModelFamily,
          missing == null && supported,
          reason: '$tag without $missing',
        );
      }
    }
  });

  test('rejects old, unknown and missing native source identities before '
      'resolving any initializer or generation symbol', () {
    final error = isA<LlamaUnsupportedException>().having(
      (error) => error.message,
      'message',
      allOf(contains('v2 image API'), contains('v0.5.0')),
    );
    for (final commit in [
      'be48649',
      'unknown',
      '',
      null,
      '5dcfa79',
      'da52b0',
      'da52b0f2ccd6310d0466acc3add1402bdde4d3ee',
    ]) {
      expect(
        () => resolveFakeStableDiffusionExports(
          (name) => fail('looked up $name before admission'),
          commit: commit,
        ),
        throwsA(error),
        reason: '$commit',
      );
    }
    expect(
      resolveFakeStableDiffusionExports(
        (_) => Pointer.fromAddress(0x1000),
        commit: 'da52b0f2ccd6310d0466acc3add1402bdde4d3ed',
      ),
      isNotNull,
    );
  });

  test('binds every sd_dart_ function through the lookup, and resolves '
      'nothing when one is missing', () {
    final requested = <String>[];
    Pointer<NativeType> exported(String name) {
      requested.add(name);
      return Pointer.fromAddress(0x1000 + requested.length);
    }

    expect(
      resolveFakeStableDiffusionExports(exported, releaseTag: 'v0.5.0-1'),
      isNotNull,
    );
    expect(
      requested,
      unorderedEquals([
        ..._symbols,
        ..._logSymbols,
        ..._deviceMemorySymbols,
        'sd_dart_gpu_device_lost',
        ..._fp8MetalSymbols,
        ..._graphSplitSymbols,
        ..._previewSymbols,
        'sd_dart_ctx_create_intrinsic_tiny_v2',
        'sd_dart_generate_image_required_loras_v2',
        'sd_opt_set_floats',
      ]),
    );
    expect(StableDiffusionCalls.wrapperSymbols, unorderedEquals(_symbols));

    for (final missing in _symbols) {
      expect(
        resolveFakeStableDiffusionExports(
          (name) => name == missing
              ? throw ArgumentError("Couldn't resolve native function '$name'")
              : exported(name),
        ),
        isNull,
        reason: missing,
      );
    }
  });

  test('custom sigmas depend on the optional float-array setter', () {
    for (final available in [true, false]) {
      final calls = resolveFakeStableDiffusionExports((name) {
        if (name == 'sd_opt_set_floats' && !available) {
          throw ArgumentError.value(name);
        }
        return Pointer.fromAddress(0x1000);
      });
      expect(calls, isNotNull);
      expect(calls!.setFloats != null, available);
    }
  });

  test('an admitted runtime without the log and device memory functions '
      'resolves with both absent', () {
    final calls = resolveFakeStableDiffusionExports(
      (name) => _symbols.contains(name)
          ? Pointer.fromAddress(0x1000)
          : throw ArgumentError("Couldn't resolve native function '$name'"),
    );

    expect(calls, isNotNull);
    expect(calls!.log, isNull);
    expect(calls.gpu, isNull);
  });

  test('requires every preview export and preserves the ordinary ABI', () {
    expect(StableDiffusionCalls.previewSymbols, _previewSymbols);
    expect(StableDiffusionCalls.previewNativeRelease, 'v0.5.0-1');
    for (final missing in [null, ..._previewSymbols]) {
      final calls = resolveFakeStableDiffusionExports(
        (name) => name == missing
            ? throw ArgumentError.value(name)
            : Pointer.fromAddress(0x1000),
      );
      expect(calls, isNotNull, reason: missing);
      expect(calls!.preview != null, missing == null, reason: missing);
    }
  });

  test('the log and the GPU queries are each bound only when the runtime '
      'exports all of their functions, one without the other', () {
    expect(StableDiffusionCalls.logSymbols, unorderedEquals(_logSymbols));
    expect(
      StableDiffusionCalls.deviceMemorySymbols,
      unorderedEquals(_deviceMemorySymbols),
    );
    expect(StableDiffusionCalls.optionalNativeRelease, 'v0.2.0-2');

    StableDiffusionCalls without(String missing) =>
        resolveFakeStableDiffusionExports(
          (name) => name == missing
              ? throw ArgumentError("Couldn't resolve native function '$name'")
              : Pointer.fromAddress(0x1000),
        )!;

    for (final missing in _logSymbols) {
      final calls = without(missing);
      expect(calls.log, isNull, reason: missing);
      expect(calls.gpu, isNotNull, reason: missing);
    }
    for (final missing in _deviceMemorySymbols) {
      final calls = without(missing);
      expect(calls.gpu, isNull, reason: missing);
      expect(calls.log, isNotNull, reason: missing);
    }
  });

  test(
    'the intrinsic tiny-decoder contract is optional and versioned by its export',
    () {
      final absent = resolveFakeStableDiffusionExports(
        (name) => name == 'sd_dart_ctx_create_intrinsic_tiny_v2'
            ? throw ArgumentError('missing')
            : Pointer.fromAddress(0x1000),
      );
      expect(absent, isNotNull);
      expect(absent!.newContextIntrinsicTinyV1, isNull);
      final present = resolveFakeStableDiffusionExports(
        (_) => Pointer.fromAddress(0x1000),
      );
      expect(present!.newContextIntrinsicTinyV1, isNotNull);
    },
  );

  test('the graph split query is bound only when the runtime exports it, and '
      'is active only above a zero threshold', () {
    expect(
      StableDiffusionCalls.graphSplitSymbols,
      unorderedEquals(_graphSplitSymbols),
    );
    expect(StableDiffusionCalls.graphSplitNativeRelease, 'v0.3.0-4');
    final absent = resolveFakeStableDiffusionExports(
      (name) => _graphSplitSymbols.contains(name)
          ? throw ArgumentError("Couldn't resolve native function '$name'")
          : Pointer.fromAddress(0x1000),
    );
    expect(absent, isNotNull);
    expect(absent!.graphSplit, isNull);
    expect(
      resolveFakeStableDiffusionExports(
        (_) => Pointer.fromAddress(0x1000),
      )!.graphSplit,
      isNotNull,
    );
    expect(
      StableDiffusionGraphSplitCalls(threshold: () => 0).isActive,
      isFalse,
    );
    expect(
      StableDiffusionGraphSplitCalls(threshold: () => 1 << 26).isActive,
      isTrue,
    );
  });

  group('loadsFp8AsF16OnMetal', () {
    StableDiffusionCalls resolve({
      String? releaseTag,
      Set<String> missing = const {},
    }) {
      Pointer<NativeType> symbol(String name) => missing.contains(name)
          ? throw ArgumentError("Couldn't resolve native function '$name'")
          : Pointer.fromAddress(0x1000);
      return resolveFakeStableDiffusionExports(symbol, releaseTag: releaseTag)!;
    }

    test('holds for the admitted runtime with the v2 create export', () {
      expect(StableDiffusionCalls.fp8MetalSymbols, _fp8MetalSymbols);
      expect(StableDiffusionCalls.fp8MetalNativeRelease, 'v0.5.0');
      expect(resolve().loadsFp8AsF16OnMetal, isTrue);
      expect(resolve(releaseTag: 'v1.0.0').loadsFp8AsF16OnMetal, isTrue);
    });

    test('fails closed for an older pin or invalid release tag', () {
      for (final tag in [
        'v0.4.0-5',
        'v0.2.0-4',
        'v0.2.9-9',
        'b1234',
        'latest',
        'v0.3.0-01',
        '',
      ]) {
        expect(
          resolve(releaseTag: tag).loadsFp8AsF16OnMetal,
          isFalse,
          reason: tag,
        );
      }
    });
  });

  test('calls the function exported under the name of each of its '
      'members', () {
    final exports = _RecordingExports();
    addTearDown(exports.close);
    final calls = resolveFakeStableDiffusionExports(exports.symbol)!;

    final members = <String, void Function()>{
      'sd_dart_progress_enable': calls.progressEnable,
      'sd_dart_ctx_create_v2': () =>
          expect(calls.newContext(nullptr, nullptr), 7),
      'sd_dart_ctx_create_intrinsic_tiny_v2': () =>
          expect(calls.newContextIntrinsicTinyV1!(nullptr, nullptr), 9),
      'sd_dart_generate_image_v2': () =>
          expect(calls.generateImage(nullptr, nullptr, nullptr), 8),
      'sd_dart_cancel_generation': () => calls.cancelGeneration(nullptr),
      'sd_dart_exit_free': () => calls.exitFree(nullptr),
      'sd_dart_log_enable': calls.log!.enable,
      'sd_dart_log_set_level': () => calls.log!.setLevel(3),
      'sd_dart_log_read': () =>
          expect(calls.log!.read(41, nullptr, 0, nullptr, nullptr), 42),
      'sd_dart_log_dropped': () => expect(calls.log!.dropped(), 7),
      'sd_dart_last_error': () => expect(calls.log!.lastError(nullptr, 9), 9),
      'sd_dart_gpu_device_count': () => expect(calls.gpu!.deviceCount(), 2),
      'sd_dart_gpu_device_memory': () =>
          expect(calls.gpu!.deviceMemory(1, nullptr), -3),
    };
    for (final MapEntry(key: name, value: call) in members.entries) {
      exports.called.clear();
      call();
      expect(exports.called, [name]);
    }
    expect(exports.cancelMode, sd.sd_cancel_mode_t.SD_CANCEL_ALL.value);
    expect(exports.logLevel, 3);
    expect(exports.deviceIndex, 1);
    expect(calls.exitFreeAddress, exports.symbol('sd_dart_exit_free'));

    // sd_dart_progress_read is a leaf call, which cannot call back into
    // Dart, so memcpy stands in for it: called as
    // (destination, source, length, ignored) it copies and returns its
    // destination.
    using((arena) {
      final source = arena<Uint8>(4)..asTypedList(4).setAll(0, [9, 8, 7, 6]);
      final destination = arena<Uint8>(4);
      expect(
        calls.progressRead(destination.address, source.cast(), 4, nullptr),
        destination.address,
      );
      expect(destination.asTypedList(4), [9, 8, 7, 6]);
    });
  });

  test(
    'resolves nothing from a process without the runtime',
    () {
      expect(StableDiffusionCalls.tryResolve(), isNull);
    },
    skip: probeStableDiffusionRuntime().isAvailable
        ? 'the stable_diffusion runtime is bundled here'
        : false,
  );

  test('the unsupported error names the functions, the release that has them '
      'and the pinned release', () {
    final message = stableDiffusionWrapperUnsupported().message;

    for (final symbol in _symbols) {
      expect(message, contains(symbol));
    }
    for (final symbol in [..._logSymbols, ..._deviceMemorySymbols]) {
      expect(message, isNot(contains(symbol)));
    }
    expect(message, contains('stable-diffusion-native v0.5.0 or later'));
    expect(message, contains('pinned release $stableDiffusionReleaseTag'));
  });

  group('generated bindings', () {
    final bindings = File(
      'lib/src/backends/stable_diffusion/stable_diffusion_bindings.dart',
    ).readAsStringSync();

    test('leave out the functions that are not safe from an isolate', () {
      for (final name in const [
        'sd_dart_exit_teardown',
        'sd_dart_exit_call_begin',
        'sd_dart_exit_call_end',
        'sd_dart_exit_track',
        'sd_dart_exit_untrack',
      ]) {
        expect(bindings, isNot(contains(RegExp('$name\\b'))), reason: name);
      }
    });

    // sd_dart_log_read and sd_dart_last_error can wait 100 ms for another
    // thread, and the first device query initializes the GPU backend.
    test('bind only progress readers as leaf calls', () {
      final leaves = RegExp(
        r'isLeaf: true\)\s*external \w[\w<>.]* (\w+)\(',
      ).allMatches(bindings).map((match) => match.group(1));

      expect(leaves, [
        'sd_dart_progress_read',
        'sd_dart_upscaler_progress_read_v1',
      ]);
      expect('isLeaf'.allMatches(bindings), hasLength(2));
    });
  });
}

/// A stand-in export for each `sd_dart_` function, which records its name
/// when called.
final class _RecordingExports {
  final List<String> called = <String>[];
  int? cancelMode;
  int? logLevel;
  int? deviceIndex;
  int? statusOverride;

  late final Map<String, NativeCallable<Function>> _functions = {
    'sd_dart_progress_enable': NativeCallable<Void Function()>.isolateLocal(
      () => _record('sd_dart_progress_enable', null),
    ),
    for (final (name, status) in [
      ('sd_dart_ctx_create_v2', 7),
      ('sd_dart_ctx_create_intrinsic_tiny_v2', 9),
    ])
      name:
          NativeCallable<
            UnsignedInt Function(
              Pointer<sd.sd_ctx_opt_t>,
              Pointer<Pointer<sd.sd_ctx_t>>,
            )
          >.isolateLocal(
            (Pointer<sd.sd_ctx_opt_t> _, Pointer<Pointer<sd.sd_ctx_t>> _) =>
                _record(name, statusOverride ?? status),
            exceptionalReturn: 1,
          ),
    'sd_dart_generate_image_v2':
        NativeCallable<
          UnsignedInt Function(
            Pointer<sd.sd_ctx_t>,
            Pointer<sd.sd_img_gen_opt_t>,
            Pointer<Pointer<sd.sd_result_t>>,
          )
        >.isolateLocal(
          (
            Pointer<sd.sd_ctx_t> _,
            Pointer<sd.sd_img_gen_opt_t> _,
            Pointer<Pointer<sd.sd_result_t>> _,
          ) => _record('sd_dart_generate_image_v2', statusOverride ?? 8),
          exceptionalReturn: 1,
        ),
    'sd_dart_upscaler_create_v1':
        NativeCallable<
          UnsignedInt Function(
            Pointer<sd.sd_opt_t>,
            Pointer<Pointer<sd.sd_upscaler_t>>,
          )
        >.isolateLocal(
          (Pointer<sd.sd_opt_t> _, Pointer<Pointer<sd.sd_upscaler_t>> _) =>
              statusOverride ?? 7,
          exceptionalReturn: 1,
        ),
    'sd_dart_upscale_v1':
        NativeCallable<
          UnsignedInt Function(
            Pointer<sd.sd_upscaler_t>,
            Pointer<sd.sd_opt_t>,
            Pointer<Pointer<sd.sd_result_t>>,
          )
        >.isolateLocal(
          (
            Pointer<sd.sd_upscaler_t> _,
            Pointer<sd.sd_opt_t> _,
            Pointer<Pointer<sd.sd_result_t>> _,
          ) => statusOverride ?? 8,
          exceptionalReturn: 1,
        ),
    'sd_dart_cancel_generation':
        NativeCallable<
          Void Function(Pointer<sd.sd_ctx_t>, UnsignedInt)
        >.isolateLocal((Pointer<sd.sd_ctx_t> _, int mode) {
          cancelMode = mode;
          _record('sd_dart_cancel_generation', null);
        }),
    'sd_dart_exit_free':
        NativeCallable<Void Function(Pointer<Void>)>.isolateLocal(
          (Pointer<Void> _) => _record('sd_dart_exit_free', null),
        ),
    'sd_dart_log_enable': NativeCallable<Void Function()>.isolateLocal(
      () => _record('sd_dart_log_enable', null),
    ),
    'sd_dart_log_set_level': NativeCallable<Void Function(Int32)>.isolateLocal((
      int level,
    ) {
      logLevel = level;
      _record('sd_dart_log_set_level', null);
    }),
    'sd_dart_log_read':
        NativeCallable<
          Uint64 Function(
            Uint64,
            Pointer<Char>,
            Size,
            Pointer<Int32>,
            Pointer<Size>,
          )
        >.isolateLocal(
          (
            int after,
            Pointer<Char> _,
            int _,
            Pointer<Int32> _,
            Pointer<Size> _,
          ) => _record('sd_dart_log_read', after + 1),
          exceptionalReturn: 0,
        ),
    'sd_dart_log_dropped': NativeCallable<Uint64 Function()>.isolateLocal(
      () => _record('sd_dart_log_dropped', 7),
      exceptionalReturn: 0,
    ),
    'sd_dart_last_error':
        NativeCallable<Size Function(Pointer<Char>, Size)>.isolateLocal(
          (Pointer<Char> _, int capacity) =>
              _record('sd_dart_last_error', capacity),
          exceptionalReturn: 0,
        ),
    'sd_dart_gpu_device_count': NativeCallable<Int32 Function()>.isolateLocal(
      () => _record('sd_dart_gpu_device_count', 2),
      exceptionalReturn: 0,
    ),
    'sd_dart_gpu_device_memory':
        NativeCallable<
          Int32 Function(Int32, Pointer<sd.sd_dart_gpu_device_memory_t>)
        >.isolateLocal((int index, Pointer<sd.sd_dart_gpu_device_memory_t> _) {
          deviceIndex = index;
          return _record('sd_dart_gpu_device_memory', -3);
        }, exceptionalReturn: 0),
  };

  T _record<T>(String name, T result) {
    called.add(name);
    return result;
  }

  Pointer<NativeType> symbol(String name) => switch (name) {
    'sd_dart_progress_read' => _memcpy,
    'sd_dart_upscaler_cancel_v1' ||
    'sd_dart_upscaler_info_v1' ||
    'sd_dart_upscaler_progress_read_v1' ||
    'sd_upscaler_opt_create' ||
    'sd_upscale_opt_create' => Pointer.fromAddress(0x1000),
    _ =>
      _functions[name]?.nativeFunction ??
          (throw ArgumentError("Couldn't resolve native function '$name'")),
  };

  void close() {
    for (final function in _functions.values) {
      function.close();
    }
  }
}

final Pointer<NativeType> _memcpy =
    (Platform.isWindows
            ? DynamicLibrary.open('msvcrt.dll')
            : DynamicLibrary.process())
        .lookup('memcpy');
