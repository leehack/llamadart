@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../tool/testing/validation/bundle.dart';
import '../../../tool/testing/validation/npu.dart';
import '../../../tool/testing/validation/process.dart';

void main() {
  late Directory root;
  late Directory kit;
  late File model;
  late File dispatch;
  late Map<String, dynamic> manifest;
  const id = 'npu-tensor-g5';

  Future<Map<String, dynamic>> inspect() =>
      inspectNpuInputs(root.path, id, kitPath: kit.path, modelPath: model.path);
  void save() => File(
    p.join(kit.path, 'npu-kit.json'),
  ).writeAsStringSync(jsonEncode(manifest));
  String status(Map<String, dynamic> report, String id) =>
      (report['checks'] as List).cast<Map>().singleWhere(
            (check) => check['id'] == id,
          )['status']
          as String;

  setUp(() {
    root = Directory.systemTemp.createTempSync('npu-input-test-');
    kit = Directory(p.join(root.path, 'kit'))..createSync();
    model = File(p.join(root.path, 'model.litertlm'))
      ..writeAsStringSync('fixture model');
    final header = List<int>.filled(20, 0)
      ..setRange(0, 6, [0x7f, 0x45, 0x4c, 0x46, 2, 1])
      ..[18] = 183;
    dispatch = File(p.join(kit.path, 'libLiteRtDispatch_GoogleTensor.so'))
      ..writeAsBytesSync(header);
    final profile =
        jsonDecode(
              File(
                'packages/llamadart_validation/assets/profiles/$id.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    profile['model']['bytes'] = model.lengthSync();
    (profile['npu_target'] as Map)
      ..remove('evidence')
      ..remove('model_delivery')
      ..remove('kit_lock');
    // Fixture checks filesystem behavior with a tiny ELF header; real binary
    // qualification is deliberately outside this model-free unit test.
    profile['npu_target']['libraries'][p.basename(dispatch.path)]['sha256'] =
        sha256.convert(dispatch.readAsBytesSync()).toString();
    profile['model']['sha256'] = sha256
        .convert(model.readAsBytesSync())
        .toString();
    final profileFile = File(
      p.join(
        root.path,
        'packages/llamadart_validation/assets/profiles/$id.json',
      ),
    );
    profileFile.parent.createSync(recursive: true);
    profileFile.writeAsStringSync(jsonEncode(profile));
    final pins = File(
      p.join(root.path, 'lib/src/hook/native_release_pins.dart'),
    );
    pins.parent.createSync(recursive: true);
    pins.writeAsStringSync("const liteRtLmVersion = '$npuRuntimeTag';");
    manifest = {
      'schema_version': 1,
      'target': 'Google_Tensor_G5',
      'runtime_tag': npuRuntimeTag,
      'litert_revision': npuLiteRtRevision,
      'dispatch_header_sha256': npuDispatchHeaderHash,
      'libraries': {
        p.basename(dispatch.path): {
          'bytes': dispatch.lengthSync(),
          'sha256': sha256.convert(dispatch.readAsBytesSync()).toString(),
        },
      },
    };
    save();
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('gated CPU profiles require local-file support before remote use', () {
    final profile =
        jsonDecode(
              File(
                'packages/llamadart_validation/assets/profiles/gemma3-litert-cpu.json',
              ).readAsStringSync(),
            )
            as Map;
    expect(
      () => requireExecutableValidationProfile(profile),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains('desktop runner with --model'),
        ),
      ),
    );
    expect(
      () => requireExecutableValidationProfile(
        profile,
        supportsLocalModelPath: true,
      ),
      returnsNormally,
    );
    expect(
      () => requireExecutableValidationProfile({
        'backend': 'cpu',
        'model': {'access': 'public'},
      }),
      returnsNormally,
    );
  });

  test('WebGPU profiles need a Web bundle, and Web decision bundles WebGPU', () {
    Map profile(String backend, {String family = 'decision'}) =>
        jsonDecode(
              File(
                'packages/llamadart_validation/assets/profiles/$family-gguf-$backend.json',
              ).readAsStringSync(),
            )
            as Map;
    Matcher rejects(String message) => throwsA(
      isA<StateError>().having(
        (error) => error.message,
        'message',
        contains(message),
      ),
    );
    for (final family in ['decision', 'chat']) {
      expect(
        () => requireExecutableValidationProfile(
          profile('webgpu', family: family),
        ),
        rejects('only in Web bundles'),
        reason: family,
      );
      expect(
        () => requireExecutableValidationProfile(
          profile('webgpu', family: family),
          web: true,
        ),
        returnsNormally,
        reason: family,
      );
    }
    expect(
      () => requireExecutableValidationProfile(profile('cpu'), web: true),
      rejects('only on WebGPU'),
    );
    expect(
      () => requireExecutableValidationProfile(profile('cpu')),
      returnsNormally,
    );
    expect(
      () => requireExecutableValidationProfile({
        'backend': 'cpu',
        'model': {'access': 'public', 'kind': 'raw'},
      }, web: true),
      returnsNormally,
    );
  });

  test('gated CPU mobile builds fail before any build command', () async {
    final profile = File(
      p.join(
        root.path,
        'packages/llamadart_validation/assets/profiles/gemma3-litert-cpu.json',
      ),
    );
    profile.writeAsStringSync(
      File(
        'packages/llamadart_validation/assets/profiles/gemma3-litert-cpu.json',
      ).readAsStringSync(),
    );
    for (final target in ['android', 'ios', 'ios-inputs', 'web']) {
      var invoked = false;
      await expectLater(
        buildValidationBundle(
          root.path,
          target,
          p.join(root.path, 'output-$target'),
          profile: 'gemma3-litert-cpu',
          execute: (binary, args, {directory, timeout, environment}) async {
            invoked = true;
            throw StateError('Build command must not run');
          },
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('Mobile/remote model transfer is not implemented'),
          ),
        ),
      );
      expect(invoked, false);
    }
  });

  test(
    'WebGPU and decision bundles off their host fail before any build command',
    () async {
      for (final (target, id, message) in [
        ('desktop', 'decision-gguf-webgpu', 'only in Web bundles'),
        ('android', 'decision-gguf-webgpu', 'only in Web bundles'),
        ('ios-inputs', 'decision-gguf-webgpu', 'only in Web bundles'),
        ('web', 'decision-gguf-cpu', 'only on WebGPU'),
        ('web', 'decision-gguf-metal', 'only on WebGPU'),
        ('desktop', 'chat-gguf-webgpu', 'only in Web bundles'),
        ('android', 'chat-gguf-webgpu', 'only in Web bundles'),
        ('ios', 'chat-gguf-webgpu', 'only in Web bundles'),
        ('ios-inputs', 'chat-gguf-webgpu', 'only in Web bundles'),
        ('desktop', 'gemma4-gguf-webgpu', 'only in Web bundles'),
        ('desktop', 'gemma4-litert-web-gpu', 'only in Web bundles'),
        ('android', 'gemma4-litert-web-gpu', 'only in Web bundles'),
        ('ios-inputs', 'gemma4-litert-web-gpu', 'only in Web bundles'),
        ('desktop', 'chat-litert-web-cpu', 'only in Web bundles'),
      ]) {
        File(
          p.join(
            root.path,
            'packages/llamadart_validation/assets/profiles/$id.json',
          ),
        ).writeAsStringSync(
          File(
            'packages/llamadart_validation/assets/profiles/$id.json',
          ).readAsStringSync(),
        );
        var invoked = false;
        await expectLater(
          buildValidationBundle(
            root.path,
            target,
            p.join(root.path, 'output-$target-$id'),
            profile: id,
            execute: (binary, args, {directory, timeout, environment}) async {
              invoked = true;
              throw StateError('Build command must not run');
            },
          ),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains(message),
            ),
          ),
          reason: '$target $id',
        );
        expect(invoked, false);
      }
    },
  );

  test(
    'matching input inventory never qualifies or permits dispatch',
    () async {
      final report = await inspect();
      expect(report['inputs_verified'], true);
      expect(report['qualified'], false);
      expect(report['dispatch_allowed'], false);
      expect(report['status'], 'NOT_RUN');
      expect(report['remaining'], isNotEmpty);
      expect(jsonEncode(report), isNot(contains(root.path)));
    },
  );

  test(
    'absent model and kit are actionable, not a download or success',
    () async {
      final report = await inspectNpuInputs(root.path, id);
      expect(status(report, 'model'), 'NOT_RUN');
      expect(status(report, 'kit_identity'), 'NOT_RUN');
      expect(report['inputs_verified'], false);
    },
  );

  test('wrong SoC, revision, header or runtime invalidates the kit', () async {
    for (final key in [
      'target',
      'runtime_tag',
      'litert_revision',
      'dispatch_header_sha256',
    ]) {
      final original = manifest[key];
      manifest[key] = 'incompatible';
      save();
      final report = await inspect();
      expect(status(report, 'kit_identity'), 'NOT_RUN', reason: key);
      expect(report['inputs_verified'], false, reason: key);
      manifest[key] = original;
    }
  });

  test('runtime pin drift requires a new dependency audit', () async {
    File(
      p.join(root.path, 'lib/src/hook/native_release_pins.dart'),
    ).writeAsStringSync("const liteRtLmVersion = '0.18.0';");
    expect(status(await inspect(), 'runtime_pin'), 'NOT_RUN');
  });

  test(
    'undeclared or unrelated libraries cannot enter a verified kit',
    () async {
      File(p.join(kit.path, 'libUnexpected.so')).writeAsStringSync('extra');
      expect(status(await inspect(), 'kit_library_inventory'), 'NOT_RUN');
      File(p.join(kit.path, 'libUnexpected.so')).deleteSync();
      manifest['libraries']['libUnexpected.so'] = {'bytes': 1, 'sha256': 'bad'};
      save();
      expect(status(await inspect(), 'kit_library_inventory'), 'NOT_RUN');
    },
  );

  test('corrupted, missing or symlinked library fails input checks', () async {
    for (final mutation in ['corrupt', 'missing', 'symlink']) {
      if (dispatch.existsSync()) dispatch.deleteSync();
      if (mutation == 'corrupt') dispatch.writeAsStringSync('bad');
      if (mutation == 'symlink') Link(dispatch.path).createSync(model.path);
      final report = await inspect();
      expect(
        status(report, 'library:${p.basename(dispatch.path)}'),
        'NOT_RUN',
        reason: mutation,
      );
    }
  });

  test(
    'matching hash cannot disguise a host/DSP architecture mismatch',
    () async {
      final bytes = dispatch.readAsBytesSync()..[18] = 164;
      dispatch.writeAsBytesSync(bytes);
      manifest['libraries'][p.basename(dispatch.path)]['sha256'] = sha256
          .convert(bytes)
          .toString();
      final profileFile = File(
        p.join(
          root.path,
          'packages/llamadart_validation/assets/profiles/$id.json',
        ),
      );
      final profile = jsonDecode(profileFile.readAsStringSync()) as Map;
      profile['npu_target']['libraries'][p.basename(dispatch.path)]['sha256'] =
          manifest['libraries'][p.basename(dispatch.path)]['sha256'];
      profileFile.writeAsStringSync(jsonEncode(profile));
      save();
      expect(
        status(await inspect(), 'library:${p.basename(dispatch.path)}'),
        'NOT_RUN',
      );
    },
  );

  test('a caller-supplied hash cannot replace the locked probe', () async {
    final bytes = [...dispatch.readAsBytesSync(), 1];
    dispatch.writeAsBytesSync(bytes);
    manifest['libraries'][p.basename(dispatch.path)] = {
      'bytes': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
    };
    save();
    expect(
      status(await inspect(), 'library:${p.basename(dispatch.path)}'),
      'NOT_RUN',
    );
  });

  test('model size and SHA256 must both match', () async {
    model.writeAsStringSync('fixture Model');
    expect(status(await inspect(), 'model'), 'NOT_RUN');
    model.writeAsStringSync('short');
    expect(status(await inspect(), 'model'), 'NOT_RUN');
  });

  test('NPU build rejected before SDK or build commands', () async {
    var calls = 0;
    await expectLater(
      buildValidationBundle(
        root.path,
        'android',
        p.join(root.path, 'out'),
        profile: id,
        execute: (binary, arguments, {directory, timeout, environment}) async {
          calls++;
          throw StateError('must not reach build executor');
        },
      ),
      throwsA(isA<StateError>().having((e) => '$e', 'reason', contains('NPU'))),
    );
    expect(calls, 0);
  });

  test(
    'verified NPU build passes the staged inputs to every Android build',
    () async {
      for (final path in [
        '.flutter-version',
        'hook/build.dart',
        'scripts/fetch_webgpu_bridge_assets.sh',
        'packages/llamadart_validation/pubspec.lock',
        'example/chat_app/pubspec.lock',
        'example/chat_app/android/app/src/main/AndroidManifest.xml',
      ]) {
        final target = File(p.join(root.path, path));
        target.parent.createSync(recursive: true);
        File(path).copySync(target.path);
      }
      File(
        p.join(root.path, 'lib/src/hook/native_release_pins.dart'),
      ).writeAsStringSync(
        "const llamaCppTag = 'v0.0.0';\n"
        "const liteRtLmVersion = '$npuRuntimeTag';\n",
      );
      final javaHome = p.join(root.path, 'jdk');
      File(
        p.join(javaHome, 'bin', Platform.isWindows ? 'java.exe' : 'java'),
      ).createSync(recursive: true);
      final commands = <(String, List<String>, Map<String, String>?)>[];
      final outputs = p.join(root.path, 'example/chat_app/build/app/outputs');
      await buildValidationBundle(
        root.path,
        'android',
        p.join(root.path, 'out'),
        profile: id,
        npuKit: kit.path,
        model: model.path,
        environment: {'JAVA_HOME': javaHome},
        execute: (binary, args, {directory, timeout, environment}) async {
          commands.add((binary, args, environment));
          if (binary == 'git') {
            return CommandResult(
              0,
              args.first == 'rev-parse' ? 'a' * 40 : '',
              '',
            );
          }
          if (binary == 'flutter' && args.first == '--version') {
            return CommandResult(
              0,
              jsonEncode({
                'frameworkVersion': File(
                  '.flutter-version',
                ).readAsStringSync().trim(),
                'dartSdkVersion': Platform.version.split(' ').first,
              }),
              '',
            );
          }
          if (binary == 'flutter' && args.first == 'config') {
            return CommandResult(0, jsonEncode({'jdk-dir': javaHome}), '');
          }
          for (final path in [
            if (binary == 'flutter' && args.first == 'build')
              p.join(outputs, 'flutter-apk', 'app-debug.apk'),
            if (binary.contains('gradlew'))
              p.join(
                outputs,
                'apk',
                'androidTest',
                'debug',
                'app-debug-androidTest.apk',
              ),
          ]) {
            File(path).createSync(recursive: true);
          }
          return const CommandResult(0, '', '');
        },
      );
      final builds = commands.where(
        (command) =>
            command.$2.take(2).join(' ') == 'pub get' ||
            command.$2.first == 'build' ||
            command.$1.contains('gradlew'),
      );
      expect(builds.map((command) => command.$2.first), [
        'pub',
        'build',
        'build',
        'app:assembleAndroidTest',
      ]);
      for (final (binary, args, environment) in builds) {
        expect(
          environment,
          containsPair(
            'LLAMADART_VALIDATION_NPU_STAGE',
            isA<String>().having(p.basename, 'basename', 'npu'),
          ),
          reason: '$binary $args',
        );
      }
    },
    skip: Platform.isWindows ? 'NPU APK builder needs macOS/Linux' : false,
  );

  const qnnLibraryHashes = {
    'libQnnHtp.so':
        '10cefeda0429dd2ebe022d1b7e026ca6b04c2e7245c14d292b1ac93bc2a49a4b',
    'libQnnSystem.so':
        'dfad964db348edb8c2f1b5c663029e8a4b3220fe547742de7429a9c172f8c3fd',
    'libQnnHtpPrepare.so':
        '6197d31a0ae498d88e9ee70e922662c408f5b0c517cf0e475ed70e503e36c239',
    'libQnnHtpV75Stub.so':
        'ed5584de3c74901a74aca989aeab4081a67e22f9fb6cfcc34a56e8efb4441a5e',
    'libQnnHtpV75Skel.so':
        'f6f6d9c0130ad13a47ea6693143baa62569bbaa35e0f7b5c5365782046d76d70',
  };
  for (final (
        profileId,
        vendor,
        archiveHash,
        archiveBytes,
        dispatchHash,
        systemLibraries,
      )
      in const [
        (
          'npu-tensor-g5',
          'GoogleTensor',
          '944aadafc6b362aa7fbb5467528d3d579c641e35cb056b5bbace854e816370a7',
          689114,
          'c46a85d4362d77d1ce81eec8d990a2597372a30f874b78b1ad2b2d72d2a4874b',
          ['libedgetpu_litert.so', 'libedgetpu_util.so'],
        ),
        (
          'npu-qualcomm-sm8650',
          'Qualcomm',
          'bcdb085afef54baea3624fa6effc98c0535a06aad97e969f7e87b25303e8599d',
          596163,
          'a5cdbc8da207eae2f9822fe6b19c61a8d26a584dbc71bb7a986b82195887a74e',
          ['libcdsprpc.so'],
        ),
        (
          'npu-mediatek-mt6989',
          'MediaTek',
          '9a9b1214b1cb5852a6f5cc9b019921eae3624af6715c289e01dc1fce12d674c3',
          232942,
          '646334f5fba55f5bb61f3da5176cf2d48f1d69f316b228b4e63399c9d52a99d2',
          [
            'libneuronusdk_adapter.mtk.so',
            'libneuron_sys_util.mtk.so',
            'libneuronusdk_adapter.9.mtk.so',
            'libneuron_adapter_mgvi.so',
          ],
        ),
      ]) {
    test(
      '$profileId locks the stock placement kit and stages without model bytes',
      () async {
        final profilePath =
            'packages/llamadart_validation/assets/profiles/$profileId.json';
        final profile = jsonDecode(File(profilePath).readAsStringSync()) as Map;
        final target = profile['npu_target'] as Map;
        final libraries = target['libraries'] as Map;
        final dispatchName = 'libLiteRtDispatch_$vendor.so';
        final artifact = vendor == 'GoogleTensor'
            ? 'google-tensor'
            : vendor.toLowerCase();
        expect(target['evidence'], placementAbi1);
        expect(target['model_delivery'], appPrivateStage);
        expect(target.containsKey('firebase_model'), isFalse);
        expect(target['kit_lock'], {
          'runtime_tag': '0.21.0-3',
          'dispatch_source':
              'com.google.ai.edge.litert:litert-npu-runtime-$artifact:2.4.1',
          'dispatch_source_sha256': archiveHash,
          'dispatch_source_bytes': archiveBytes,
        });
        expect(libraries[dispatchName], {
          'elf_machine': 183,
          'elf_class': 2,
          'sha256': dispatchHash,
        });
        expect(
          libraries.keys,
          unorderedEquals([
            dispatchName,
            if (vendor == 'Qualcomm') ...qnnLibraryHashes.keys,
          ]),
        );
        if (vendor == 'Qualcomm') {
          expect(target['qairt_version'], '2.52.0');
          for (final entry in qnnLibraryHashes.entries) {
            expect(
              libraries[entry.key]['sha256'],
              entry.value,
              reason: entry.key,
            );
          }
        }
        if (profileId == 'npu-mediatek-mt6989') {
          expect(
            profile['model']['revision'],
            'a9bd85643f05cdb1e5cd5af7ba4e74b0e8210ca0',
          );
        }

        dispatch.deleteSync();
        final kitLibraries = <String, dynamic>{};
        for (final MapEntry(:key, value: lock) in libraries.entries) {
          final header = List<int>.filled(21, 0)
            ..setRange(0, 6, [
              0x7f,
              0x45,
              0x4c,
              0x46,
              lock['elf_class'] as int,
              1,
            ])
            ..[18] = lock['elf_machine'] as int
            ..[20] = kitLibraries.length;
          final hash = sha256.convert(header).toString();
          File(p.join(kit.path, key as String)).writeAsBytesSync(header);
          lock['sha256'] = hash;
          kitLibraries[key] = {'bytes': header.length, 'sha256': hash};
        }
        profile['model']['bytes'] = model.lengthSync();
        profile['model']['sha256'] = sha256
            .convert(model.readAsBytesSync())
            .toString();
        File(
          p.join(root.path, profilePath),
        ).writeAsStringSync(jsonEncode(profile));
        const pinsPath = 'lib/src/hook/native_release_pins.dart';
        File(pinsPath).copySync(p.join(root.path, pinsPath));
        manifest = {
          'schema_version': 1,
          'target': target['soc'],
          ...target['kit_lock'] as Map,
          'libraries': kitLibraries,
        };
        save();

        Future<Map<String, dynamic>> inspectPlacementKit() => inspectNpuInputs(
          root.path,
          profileId,
          kitPath: kit.path,
          modelPath: model.path,
        );
        final report = await inspectPlacementKit();
        expect(report['runtime_tag'], '0.21.0-3');
        expect(
          report['inputs_verified'],
          isTrue,
          reason: '${report['checks']}',
        );
        manifest['dispatch_source_sha256'] = '0' * 64;
        save();
        final tampered = await inspectPlacementKit();
        expect(tampered['inputs_verified'], isFalse);
        expect(status(tampered, 'kit_identity'), 'NOT_RUN');
        manifest['dispatch_source_sha256'] = archiveHash;
        save();
        final dispatchFile = File(p.join(kit.path, dispatchName));
        final dispatchBytes = dispatchFile.readAsBytesSync();
        dispatchFile.writeAsBytesSync([...dispatchBytes]..[20] ^= 1);
        final tamperedDispatch = await inspectPlacementKit();
        expect(tamperedDispatch['inputs_verified'], isFalse);
        expect(status(tamperedDispatch, 'library:$dispatchName'), 'NOT_RUN');
        dispatchFile.writeAsBytesSync(dispatchBytes);

        const manifestPath =
            'example/chat_app/android/app/src/main/AndroidManifest.xml';
        File(p.join(root.path, manifestPath))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('<application>\n</application>');
        final stage = Directory(p.join(root.path, 'placement-stage'))
          ..createSync();
        final staged = await stageNpuAndroid(
          root.path,
          profileId,
          model.path,
          kit.path,
          stage,
        );
        expect(staged['model_delivery'], appPrivateStage);
        expect(staged['device_model'], isNull);
        expect(
          Directory(
            p.join(stage.path, 'assets/llamadart_npu'),
          ).listSync().map((file) => p.basename(file.path)),
          unorderedEquals(['profile.json', 'npu-kit.json']),
        );
        expect(
          Directory(
            p.join(stage.path, 'jniLibs/arm64-v8a'),
          ).listSync().map((file) => p.basename(file.path)),
          unorderedEquals(libraries.keys),
        );
        final xml = File(
          p.join(stage.path, 'AndroidManifest.xml'),
        ).readAsStringSync();
        expect(
          RegExp(
            r'<uses-native-library android:name="([^"]+)" android:required="false"/>',
          ).allMatches(xml).map((match) => match[1]),
          unorderedEquals(systemLibraries),
        );

        await expectLater(
          buildValidationBundle(
            root.path,
            'android',
            p.join(root.path, 'placement-bundle'),
            profile: profileId,
            npuKit: kit.path,
            model: model.path,
            executionPath: 'native_c_api',
            execute: (_, _, {directory, timeout, environment}) async =>
                fail('must refuse before running a command'),
          ),
          throwsA(
            isFormatException.having(
              (error) => error.message,
              'message',
              'placement_abi_1 requires public_api',
            ),
          ),
        );
      },
    );
  }

  group('Tensor G6', () {
    const g6 = 'npu-tensor-g6';
    const dispatchName = 'libLiteRtDispatch_GoogleTensor.so';
    late Map<String, dynamic> g6Profile;
    late File g6File;
    late Map<String, dynamic> g6Kit;
    late Map<String, dynamic> g5Kit;
    late File pins;

    void saveG6() {
      g6File.writeAsStringSync(jsonEncode(g6Profile));
      File(
        p.join(kit.path, 'npu-kit.json'),
      ).writeAsStringSync(jsonEncode(g6Kit));
    }

    Future<Map<String, dynamic>> inspectG6() => inspectNpuInputs(
      root.path,
      g6,
      kitPath: kit.path,
      modelPath: model.path,
    );

    setUp(() {
      g6Profile =
          jsonDecode(
                File(
                  'packages/llamadart_validation/assets/profiles/$g6.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      g6File = File(
        p.join(
          root.path,
          'packages/llamadart_validation/assets/profiles/$g6.json',
        ),
      );
      pins = File(p.join(root.path, 'lib/src/hook/native_release_pins.dart'));
      pins.writeAsStringSync(
        File('lib/src/hook/native_release_pins.dart').readAsStringSync(),
      );
      final target = g6Profile['npu_target'] as Map;
      final modelLock = g6Profile['model'] as Map;
      expect(
        modelLock['sha256'],
        'd6cbe8d625f4965a8c32565f65ae774d19598d0d967a4c2101a7e04988daaf58',
      );
      expect(
        target['libraries'][dispatchName]['sha256'],
        'c46a85d4362d77d1ce81eec8d990a2597372a30f874b78b1ad2b2d72d2a4874b',
      );
      modelLock['bytes'] = model.lengthSync();
      modelLock['sha256'] = sha256.convert(model.readAsBytesSync()).toString();
      target['libraries'][dispatchName]['sha256'] = sha256
          .convert(dispatch.readAsBytesSync())
          .toString();
      g5Kit = Map.of(manifest);
      g6Kit = {
        'schema_version': 1,
        'target': target['soc'],
        ...target['kit_lock'] as Map<String, dynamic>,
        'libraries': manifest['libraries'],
      };
      saveG6();
    });

    test('preflight verifies the one-library kit and runtime pin', () async {
      final report = await inspectG6();
      expect(report['inputs_verified'], isTrue);
      expect(report['runtime_tag'], '0.21.0-3');
      expect(report['evidence'], 'placement_abi_1');
      expect(report['model_delivery'], 'app_private_stage');
      expect(report['libraries'], contains(dispatchName));
      expect(report['dispatch_allowed'], isFalse);
    });

    test('G5 pin drift and swapped G5/G6 identities are rejected', () async {
      expect(status(await inspect(), 'runtime_pin'), 'NOT_RUN');
      expect(status(await inspect(), 'kit_identity'), 'NOT_RUN');
      File(
        p.join(kit.path, 'npu-kit.json'),
      ).writeAsStringSync(jsonEncode(g5Kit));
      expect(status(await inspectG6(), 'kit_identity'), 'NOT_RUN');
    });

    test('wrong or missing dispatch-source hash is rejected', () async {
      g6Kit['dispatch_source_sha256'] = '0' * 64;
      saveG6();
      expect(status(await inspectG6(), 'kit_identity'), 'NOT_RUN');
      g6Kit.remove('dispatch_source_sha256');
      saveG6();
      expect(status(await inspectG6(), 'kit_identity'), 'NOT_RUN');
    });

    test(
      'G6 stages dispatcher only and legacy G5 still stages its asset',
      () async {
        const manifestPath =
            'example/chat_app/android/app/src/main/AndroidManifest.xml';
        File(p.join(root.path, manifestPath))
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(File(manifestPath).readAsStringSync());
        final destination = Directory(p.join(root.path, 'g6-stage'))
          ..createSync();
        final result = await stageNpuAndroid(
          root.path,
          g6,
          model.path,
          kit.path,
          destination,
        );
        expect(result['model_delivery'], 'app_private_stage');
        expect(
          File(
            p.join(destination.path, 'assets/llamadart_npu/model.litertlm'),
          ).existsSync(),
          isFalse,
        );
        expect(
          File(
            p.join(destination.path, 'jniLibs/arm64-v8a', dispatchName),
          ).existsSync(),
          isTrue,
        );
        final androidManifest = File(
          p.join(destination.path, 'AndroidManifest.xml'),
        ).readAsStringSync();
        expect(androidManifest, contains('libedgetpu_litert.so'));
        expect(androidManifest, contains('libedgetpu_util.so'));

        pins.writeAsStringSync("const liteRtLmVersion = '$npuRuntimeTag';");
        save();
        final legacy = Directory(p.join(root.path, 'g5-stage'))..createSync();
        await stageNpuAndroid(root.path, id, model.path, kit.path, legacy);
        expect(
          File(
            p.join(legacy.path, 'assets/llamadart_npu/model.litertlm'),
          ).readAsBytesSync(),
          model.readAsBytesSync(),
        );
      },
    );

    test(
      'G6 bundles stage a sidecar and refuse native C API before commands',
      () async {
        final out = p.join(root.path, 'g6-bundle');
        var calls = 0;
        await expectLater(
          buildValidationBundle(
            root.path,
            'android',
            out,
            profile: g6,
            npuKit: kit.path,
            model: model.path,
            executionPath: 'native_c_api',
            execute: (_, _, {directory, timeout, environment}) async {
              calls++;
              throw StateError('must not execute');
            },
          ),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              contains('placement_abi_1'),
            ),
          ),
        );
        expect(calls, 0);

        for (final path in [
          '.flutter-version',
          'hook/build.dart',
          'scripts/fetch_webgpu_bridge_assets.sh',
          'packages/llamadart_validation/pubspec.lock',
          'example/chat_app/pubspec.lock',
          'example/chat_app/android/app/src/main/AndroidManifest.xml',
        ]) {
          final target = File(p.join(root.path, path));
          target.parent.createSync(recursive: true);
          File(path).copySync(target.path);
        }
        final javaHome = p.join(root.path, 'jdk');
        File(p.join(javaHome, 'bin', 'java')).createSync(recursive: true);
        final appOutputs = p.join(
          root.path,
          'example/chat_app/build/app/outputs',
        );
        final bundle = await buildValidationBundle(
          root.path,
          'android',
          out,
          profile: g6,
          npuKit: kit.path,
          model: model.path,
          environment: {'JAVA_HOME': javaHome},
          execute: (binary, args, {directory, timeout, environment}) async {
            if (binary == 'git') {
              return CommandResult(
                0,
                args.first == 'rev-parse' ? 'a' * 40 : '',
                '',
              );
            }
            if (binary == 'flutter' && args.first == '--version') {
              return CommandResult(
                0,
                jsonEncode({
                  'frameworkVersion': File(
                    '.flutter-version',
                  ).readAsStringSync().trim(),
                  'dartSdkVersion': Platform.version.split(' ').first,
                }),
                '',
              );
            }
            if (binary == 'flutter' && args.first == 'config') {
              return CommandResult(0, jsonEncode({'jdk-dir': javaHome}), '');
            }
            if (binary == 'flutter' && args.first == 'build') {
              File(
                p.join(appOutputs, 'flutter-apk/app-debug.apk'),
              ).createSync(recursive: true);
            }
            if (binary.contains('gradlew')) {
              File(
                p.join(
                  appOutputs,
                  'apk/androidTest/debug/app-debug-androidTest.apk',
                ),
              ).createSync(recursive: true);
            }
            return const CommandResult(0, '', '');
          },
        );
        expect(
          File(p.join(bundle.path, 'staged-model.litertlm')).readAsBytesSync(),
          model.readAsBytesSync(),
        );
        final result = await verifyBundle(bundle);
        expect(result['android_staged_model'], isTrue);
        expect(
          result['npu'],
          containsPair('model_delivery', 'app_private_stage'),
        );
      },
      skip: Platform.isWindows ? 'NPU APK builder needs macOS/Linux' : false,
    );
  });
}
