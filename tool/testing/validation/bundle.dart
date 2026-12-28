import 'dart:convert';
import 'dart:io';
import 'dart:ffi' show Abi;

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/case_catalog.dart';

// The root orchestrator shares policy with the private, unpublished harness;
// adding a root package dependency would create a dependency cycle.
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/runtime_environment.dart';

import 'android_consumer.dart';
import 'process.dart';
import 'image_profile.dart';
import 'internal_diagnostic.dart';
import 'npu.dart';
import 'runtime_bundle.dart';
import 'speech_profile.dart';

const androidStagedModelPayload = 'staged-model.litertlm';
const androidStagedGgufPayload = 'staged-model.gguf';
const androidStagedModelPayloads = [
  androidStagedModelPayload,
  androidStagedGgufPayload,
];

/// The shell-owned path instrumentation reads the pushed payload from.
String androidStagedModelDevicePath(String payload) =>
    '/data/local/tmp/llamadart-validation-model.${payload.split('.').last}';

const iosValidationBundleId = 'com.example.llamaDartChatExample';
const iosValidationRunsDevicePath =
    '$iosValidationBundleId:/Documents/validation/runs';

/// The app-readable push path, separate from the app-owned journal directory.
String iosStagedModelDevicePath(Map<dynamic, dynamic> model) =>
    '$iosValidationBundleId:/Documents/llamadart-staged/'
    '${model['sha256']}/${model['filename']}';

/// The bundle payload for a locked model, chosen by its file extension.
String androidStagedModelPayloadFor(Map<dynamic, dynamic> model) =>
    (model['filename'] as String).endsWith('.gguf')
    ? androidStagedGgufPayload
    : androidStagedModelPayload;

bool _stagesPrivateNpuModel(Map profile) =>
    profile['backend'] == 'npu' &&
    npuModelDelivery(profile['npu_target'] as Map) == appPrivateStage;

Map<String, dynamic> _androidStagedModelLock(Map<String, dynamic> profile) {
  final litert =
      profile['runtime'] == 'litert' &&
      (const ['cpu', 'gpu', 'auto'].contains(profile['backend']) ||
          _stagesPrivateNpuModel(profile));
  final gguf =
      profile['runtime'] == 'gguf' &&
      const ['cpu', 'vulkan'].contains(profile['backend']) &&
      !profile.containsKey('projector');
  return _lockedStagedModel(
    profile,
    litert: litert,
    gguf: gguf,
    platform: 'Android',
  );
}

Map<String, dynamic> _iosStagedModelLock(Map<String, dynamic> profile) {
  final litert =
      profile['runtime'] == 'litert' &&
      const ['cpu', 'gpu', 'auto'].contains(profile['backend']);
  final gguf =
      profile['runtime'] == 'gguf' &&
      const ['cpu', 'metal'].contains(profile['backend']) &&
      !profile.containsKey('projector') &&
      !profile.containsKey('lora');
  return _lockedStagedModel(
    profile,
    litert: litert,
    gguf: gguf,
    platform: 'iOS',
  );
}

Map<String, dynamic> _lockedStagedModel(
  Map<String, dynamic> profile, {
  required bool litert,
  required bool gguf,
  required String platform,
}) {
  final model = profile['model'];
  if (!(litert || gguf) ||
      model is! Map<String, dynamic> ||
      model['kind'] != 'chat' ||
      model['filename'] is! String ||
      !RegExp(
        litert
            ? r'^[A-Za-z0-9][A-Za-z0-9._-]{0,118}\.litertlm$'
            : r'^[A-Za-z0-9][A-Za-z0-9._-]{0,118}\.gguf$',
      ).hasMatch(model['filename'] as String) ||
      model['sha256'] is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(model['sha256'] as String) ||
      model['bytes'] is! int ||
      (model['bytes'] as int) <= 0) {
    throw StateError(
      '$platform staged models require a locked LiteRT or GGUF chat profile',
    );
  }
  return model;
}

Future<void> _stageModel(
  String source,
  Directory destination,
  Map<String, Object?> lock,
  String platform, {
  String? payload,
}) async {
  try {
    final input = File(source);
    if (await input.length() != lock['bytes']) {
      throw StateError('$platform staged model has the wrong byte size');
    }
    await destination.create(recursive: true);
    final copy = await input.copy(
      p.join(destination.path, payload ?? androidStagedModelPayloadFor(lock)),
    );
    if (await copy.length() != lock['bytes'] ||
        (await sha256.bind(copy.openRead()).first).toString() !=
            lock['sha256']) {
      throw StateError(
        '$platform staged model does not match the profile SHA256 and size',
      );
    }
  } on FileSystemException {
    throw StateError('Cannot read or copy the $platform staged model');
  }
}

void _requireStagedModel(
  Directory directory,
  Map<String, dynamic> manifest,
  Map<String, dynamic> files,
) {
  final payloads = androidStagedModelPayloads
      .where(files.containsKey)
      .toList(growable: false);
  final android = manifest.containsKey('android_staged_model');
  final ios = manifest.containsKey('ios_staged_model');
  if (!android && !ios && payloads.isEmpty) return;

  final platform = ios ? 'iOS' : 'Android';
  if ((android && ios) ||
      (ios
          ? manifest['target'] != 'ios' || manifest['ios_staged_model'] != true
          : manifest['target'] != 'android' ||
                manifest['android_staged_model'] != true) ||
      payloads.length != 1 ||
      files[payloads.single] is! Map ||
      !files.containsKey('profile.json')) {
    throw StateError('Invalid $platform staged model bundle');
  }
  final model = files[payloads.single] as Map;
  final profile =
      jsonDecode(
            File(p.join(directory.path, 'profile.json')).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final consumer = androidConsumerVariant(manifest['profile'] as String? ?? '');
  final lock = consumer != null
      ? consumerModelLock(consumer)
      : ios
      ? _iosStagedModelLock(profile)
      : _androidStagedModelLock(profile);
  if (payloads.single != androidStagedModelPayloadFor(lock) ||
      model['bytes'] != lock['bytes'] ||
      model['sha256'] != lock['sha256']) {
    throw StateError(
      '$platform staged model inventory disagrees with the profile lock',
    );
  }
}

/// Reads committed source and runtime identities for local runs and bundles.
Future<Map<String, dynamic>> readValidationProvenance(
  String root, {
  CommandExecutor execute = executeCommand,
}) async {
  requireValidationRuntimeEnvironment();
  for (final directory in [
    '',
    'packages/llamadart_validation',
    'example/chat_app',
  ]) {
    if (File(p.join(root, directory, 'pubspec_overrides.yaml')).existsSync()) {
      throw StateError(
        'Validation builds require manifests without local pub overrides',
      );
    }
  }
  final revision = await execute('git', ['rev-parse', 'HEAD'], directory: root);
  final source = revision.output.trim();
  final status = await execute('git', [
    'status',
    '--porcelain',
  ], directory: root);
  if (revision.code != 0 ||
      status.code != 0 ||
      !RegExp(r'^[a-f0-9]{40}$').hasMatch(source)) {
    throw StateError('Cannot establish source revision and working-tree state');
  }
  final hook = File(p.join(root, 'hook', 'build.dart')).readAsStringSync();
  final pins = File(
    p.join(root, 'lib/src/hook/native_release_pins.dart'),
  ).readAsStringSync();
  String? pin(String key) =>
      RegExp("const $key = '([^']+)'").firstMatch(pins)?.group(1);
  final bridgeScript = File(
    p.join(root, 'scripts', 'fetch_webgpu_bridge_assets.sh'),
  ).readAsStringSync();
  final bridgeTag = RegExp(
    r'WEBGPU_BRIDGE_ASSETS_TAG:-([^}]+)',
  ).firstMatch(bridgeScript)?.group(1);
  if (pin('llamaCppTag') == null ||
      pin('liteRtLmVersion') == null ||
      bridgeTag == null) {
    throw StateError('Cannot establish runtime pins');
  }
  return {
    'source_commit': source,
    'source_dirty': status.output.isNotEmpty,
    'native_tag': pin('llamaCppTag'),
    'litert_tag': pin('liteRtLmVersion'),
    'bridge_tag': bridgeTag,
    'hook_sha256': sha256.convert(utf8.encode(hook)).toString(),
  };
}

/// Resolves the JDK Flutter builds Android with, so the direct Gradle step
/// uses the same one. Like Flutter, it replaces any `JAVA_HOME` that differs.
///
/// Order: `flutter config --jdk-dir`, then the `Java binary at:` line of
/// `flutter doctor -v` (which covers the Android Studio JBR), then
/// `JAVA_HOME`. Throws a [StateError] naming the fix when none is a JDK home.
Future<String> resolveAndroidJavaHome({
  CommandExecutor execute = executeCommand,
  Map<String, String>? environment,
}) async {
  bool isJdk(String home) => File(
    p.join(home, 'bin', Platform.isWindows ? 'java.exe' : 'java'),
  ).existsSync();
  final config = await execute('flutter', [
    'config',
    '--machine',
  ], timeout: const Duration(minutes: 2));
  if (config.code == 0) {
    final start = config.output.indexOf('{');
    try {
      final settings = start < 0
          ? null
          : jsonDecode(config.output.substring(start));
      final jdkDir = settings is Map ? settings['jdk-dir'] : null;
      if (jdkDir is String && jdkDir.isNotEmpty && isJdk(jdkDir)) {
        return jdkDir;
      }
    } on FormatException {
      // Fall through to doctor output.
    }
  }
  final doctor = await execute('flutter', [
    'doctor',
    '-v',
  ], timeout: const Duration(minutes: 5));
  final javaBinary = RegExp(
    r'Java binary at: (.+)$',
    multiLine: true,
  ).firstMatch(doctor.output)?.group(1)?.trim();
  if (doctor.code == 0 && javaBinary != null && javaBinary.isNotEmpty) {
    final home = p.dirname(p.dirname(javaBinary));
    if (isJdk(home)) return home;
  }
  final javaHome = (environment ?? Platform.environment)['JAVA_HOME'];
  if (javaHome != null && javaHome.isNotEmpty && isJdk(javaHome)) {
    return javaHome;
  }
  throw StateError(
    'Android bundles need a JDK for ./gradlew: Flutter reported none and '
    'JAVA_HOME is unset or not a JDK. Run `flutter doctor -v`, then '
    '`flutter config --jdk-dir=<jdk>` or set JAVA_HOME.',
  );
}

const _mavenRateLimitBackoff = [
  Duration(seconds: 30),
  Duration(seconds: 60),
  Duration(seconds: 120),
];

Future<void> _sleep(Duration duration) => Future<void>.delayed(duration);

/// Creates a portable bundle and an exhaustive checksum inventory, or checks
/// desktop build inputs without building when [dryRun] is set.
Future<Directory> buildValidationBundle(
  String root,
  String target,
  String output, {
  String profile = 'tiny-gguf-cpu',
  String mode = 'debug',
  String? team,
  String? npuKit,
  String? model,
  String? projector,
  String? tokenizer,
  String executionPath = 'public_api',
  String? internalDiagnosticRunId,
  bool dryRun = false,
  CommandExecutor execute = executeCommand,
  Map<String, String>? environment,
  Future<void> Function(Duration) delay = _sleep,
}) async {
  if (dryRun && target != 'desktop') {
    throw const FormatException('--dry-run requires --target desktop');
  }
  if (internalDiagnosticRunId != null && target != 'android') {
    throw const FormatException('Internal diagnostic reports require Android');
  }
  if (model != null && target != 'android' && target != 'ios') {
    throw const FormatException(
      '--model staging is supported only for android and ios bundles',
    );
  }
  final destination = Directory(output).absolute;
  if (destination.existsSync()) {
    throw StateError('Bundle destination already exists');
  }
  if (!RegExp(r'^[a-z][a-z0-9-]{0,63}$').hasMatch(profile)) {
    throw const FormatException('Invalid profile');
  }
  final package = p.join(root, 'packages', 'llamadart_validation');
  final selectedProfile =
      jsonDecode(validationProfileFile(package, profile).readAsStringSync())
          as Map<String, dynamic>;
  if ((selectedProfile['focus_features'] as List?)?.contains('desktop_video') ==
          true &&
      (target != 'desktop' ||
          !desktopVideoHosts.contains(Abi.current().toString()))) {
    throw UnsupportedError(
      'The video profile requires a supported desktop ABI.',
    );
  }
  final speech = isSpeechProfile(selectedProfile);
  List<SpeechArtifact> speechArtifacts = const [];
  List<int>? speechLockBytes;
  final speechInputs = {
    'model': model,
    'projector': projector,
    'tokenizer': tokenizer,
  };
  if (speech) {
    final speechProfile = requireSpeechProfile(selectedProfile, target);
    if (internalDiagnosticRunId != null ||
        npuKit != null ||
        executionPath != 'public_api') {
      throw const FormatException(
        'Speech bundles require the shared speech test',
      );
    }
    final pack = speechProfile.pack;
    speechLockBytes = File(
      p.join(package, 'assets', 'speech', '$pack.json'),
    ).readAsBytesSync();
    speechArtifacts = speechArtifactLocks(
      jsonDecode(utf8.decode(speechLockBytes)) as Map,
      pack: pack,
    );
    final supplied = speechInputs.entries.where((entry) => entry.value != null);
    if (supplied.isNotEmpty &&
        (supplied.length != speechArtifacts.length ||
            !speechArtifacts.every(
              (artifact) => speechInputs[artifact.role] != null,
            ))) {
      throw const FormatException(
        'Speech staging requires both locked artifacts',
      );
    }
  } else if (tokenizer != null) {
    throw const FormatException(
      'Bundle tokenizer input requires a speech profile',
    );
  }
  final speechStaged = speech && model != null;
  final image = isImageGenerationProfile(selectedProfile);
  if (image) {
    requireImageGenerationProfile(selectedProfile, target);
    if (internalDiagnosticRunId != null || npuKit != null || model != null) {
      throw const FormatException(
        'Image-generation bundles take no diagnostic, kit or model inputs',
      );
    }
  }
  final testTarget = speech
      ? speechValidationTestTarget
      : image
      ? imageProfileTestTarget(selectedProfile)
      : 'integration_test/validation_test.dart';
  final npu = selectedProfile['backend'] == 'npu';
  final privateNpuModel = _stagesPrivateNpuModel(selectedProfile);
  final androidStagedModel =
      !speech &&
          target == 'android' &&
          (!npu || privateNpuModel) &&
          model != null
      ? _androidStagedModelLock(selectedProfile)
      : null;
  final iosStagedModel = !speech && target == 'ios' && model != null
      ? _iosStagedModelLock(selectedProfile)
      : null;
  if (androidStagedModel != null && internalDiagnosticRunId != null) {
    throw const FormatException(
      'Android staged models require the shared validation instrumentation target',
    );
  }
  if (!speech) {
    requireExecutableValidationProfile(
      selectedProfile,
      supportsLocalModelPath: target == 'desktop',
      web: target == 'web',
      verifiedAndroidKit:
          npu && target == 'android' && npuKit != null && model != null,
    );
  }
  if (executionPath == 'native_c_api' &&
      npu &&
      npuEvidenceKind(selectedProfile['npu_target'] as Map) == placementAbi1) {
    throw const FormatException('placement_abi_1 requires public_api');
  }
  if (!['public_api', 'native_c_api'].contains(executionPath) ||
      (executionPath == 'native_c_api' && !npu)) {
    throw const FormatException('native_c_api requires an Android NPU kit');
  }
  if (npu && Platform.isWindows) {
    throw UnsupportedError(
      'NPU APK builder currently uses a macOS/Linux build host',
    );
  }
  if (dryRun) return destination;
  final app = p.join(root, 'example', 'chat_app');
  final sourceIdentity = await readValidationProvenance(root, execute: execute);
  final source = sourceIdentity['source_commit'] as String;
  final scratch = Directory(
    p.join(
      root,
      '.dart_tool',
      'validation',
      'build-${DateTime.now().microsecondsSinceEpoch}',
    ),
  )..createSync(recursive: true);
  try {
    if (speechLockBytes != null) {
      await destination.create();
      await File(
        p.join(destination.path, speechLockFile),
      ).writeAsBytes(speechLockBytes);
      if (speechStaged) {
        for (final artifact in speechArtifacts) {
          await _stageModel(
            speechInputs[artifact.role]!,
            destination,
            artifact.lock,
            target,
            payload: artifact.payload,
          );
        }
      }
    }
    if (iosStagedModel != null) {
      await _stageModel(model!, destination, iosStagedModel, 'iOS');
    }
    final sdkResult = await execute('flutter', [
      '--version',
      '--machine',
    ], directory: root);
    final sdkJsonMatch = sdkResult.code == 0
        ? RegExp(r'^[ \t]*\{', multiLine: true).firstMatch(sdkResult.output)
        : null;
    final sdk = jsonObject(
      sdkJsonMatch == null
          ? sdkResult
          : CommandResult(
              sdkResult.code,
              sdkResult.output.substring(sdkJsonMatch.end - 1),
              sdkResult.error,
            ),
    );
    final expectedFlutter = File(
      p.join(root, '.flutter-version'),
    ).readAsStringSync().trim();
    if (sdk['frameworkVersion'] != expectedFlutter ||
        !(sdk['dartSdkVersion'] as String? ?? '').startsWith(
          Platform.version.split(' ').first,
        )) {
      throw StateError(
        'Build requires the repository-pinned Flutter and matching Dart SDK',
      );
    }
    final provenance = <String, dynamic>{
      ...sourceIdentity,
      'build_os': Platform.operatingSystem,
      'build_abi': Abi.current().toString(),
      'dart_sdk': Platform.version,
      'flutter_sdk': sdk['frameworkVersion'],
      'target': target,
      'profile': profile,
      'execution_path': executionPath,
      'mode': ['desktop', 'web', 'ios'].contains(target) ? 'release' : mode,
      if (androidStagedModel != null || speechStaged && target == 'android')
        'android_staged_model': true,
      if (iosStagedModel != null || speechStaged && target == 'ios')
        'ios_staged_model': true,
      if (speechLockBytes != null) ...{
        'test_target': testTarget,
        'speech_lock_sha256': sha256.convert(speechLockBytes).toString(),
      },
      if (image) ...{
        'test_target': testTarget,
        'stable_diffusion_tag': readStableDiffusionTag(root),
      },
    };
    final defines = [
      'VALIDATION_PROFILE=$profile',
      'VALIDATION_EXECUTION_PATH=$executionPath',
      'VALIDATION_COMMIT=$source',
      'VALIDATION_SOURCE_DIRTY=${provenance['source_dirty']}',
      'VALIDATION_NATIVE_TAG=${provenance['native_tag']}',
      'VALIDATION_LITERT_TAG=${provenance['litert_tag']}',
      'VALIDATION_BRIDGE_TAG=${provenance['bridge_tag']}',
      'VALIDATION_HOOK_SHA256=${provenance['hook_sha256']}',
      if (image) ...imageProfileDefines(selectedProfile),
      if (speech)
        'VALIDATION_SPEECH_LOCK_SHA256=${provenance['speech_lock_sha256']}',
    ];
    if (internalDiagnosticRunId != null) {
      final contract = await deriveInternalDiagnosticContract(
        root,
        internalDiagnosticRunId,
        selectedProfile,
        executionPath,
        provenance,
        execute: execute,
      );
      defines.addAll(contract.defines);
      provenance['internal_diagnostic'] = contract.binding;
    }
    String? npuStage;
    Future<void> command(
      String binary,
      List<String> args,
      String cwd, {
      Map<String, String> environment = const {},
      bool retryMavenRateLimit = false,
    }) async {
      Future<CommandResult> run() => execute(
        binary,
        args,
        directory: cwd,
        timeout: const Duration(minutes: 30),
        environment: {
          'LLAMADART_VALIDATION_NPU_STAGE': ?npuStage,
          ...environment,
        },
      );

      var result = await run();
      for (
        var retry = 0;
        retryMavenRateLimit &&
            retry < _mavenRateLimitBackoff.length &&
            isMavenCentralRateLimit(result);
        retry++
      ) {
        stderr.writeln(
          'Maven Central returned HTTP 429 for $binary; retrying in '
          '${_mavenRateLimitBackoff[retry].inSeconds}s '
          '(${retry + 1}/${_mavenRateLimitBackoff.length}).',
        );
        await delay(_mavenRateLimitBackoff[retry]);
        result = await run();
      }
      if (result.code != 0) {
        stdout.write(result.output);
        stderr.write(result.error);
        throw StateError('Bundle build failed: $binary (${result.code})');
      }
    }

    if (npu) {
      final stage = Directory(p.join(scratch.path, 'npu'));
      provenance['npu'] = await stageNpuAndroid(
        root,
        profile,
        model,
        npuKit,
        stage,
      );
      npuStage = stage.path;
    }
    if (androidStagedModel != null) {
      await _stageModel(model!, destination, androidStagedModel, 'Android');
    }
    if (target == 'desktop') {
      await command(Platform.resolvedExecutable, ['pub', 'get'], package);
      await command(Platform.resolvedExecutable, [
        'build',
        'cli',
        '-t',
        'bin/run.dart',
        '-o',
        scratch.path,
      ], package);
      copyDirectory(Directory(p.join(scratch.path, 'bundle')), destination);
      final executable = File(
        p.join(destination.path, 'bin', Platform.isWindows ? 'run.exe' : 'run'),
      );
      executable.renameSync(
        p.join(
          executable.parent.path,
          Platform.isWindows ? 'llamadart-validate.exe' : 'llamadart-validate',
        ),
      );
      final reportBuild = p.join(scratch.path, 'report');
      await command(Platform.resolvedExecutable, [
        'build',
        'cli',
        '-t',
        'bin/report.dart',
        '-o',
        reportBuild,
      ], package);
      File(
        p.join(
          reportBuild,
          'bundle',
          'bin',
          Platform.isWindows ? 'report.exe' : 'report',
        ),
      ).copySync(
        p.join(
          destination.path,
          'bin',
          Platform.isWindows ? 'llamadart-report.exe' : 'llamadart-report',
        ),
      );
      final reportLibraries = Directory(p.join(reportBuild, 'bundle', 'lib'));
      if (reportLibraries.existsSync()) {
        for (final file in reportLibraries.listSync().whereType<File>()) {
          final existing = File(
            p.join(destination.path, 'lib', p.basename(file.path)),
          );
          if (existing.existsSync() &&
              (await sha256.bind(existing.openRead()).first) !=
                  (await sha256.bind(file.openRead()).first)) {
            throw StateError('Runner and reporter native code assets disagree');
          }
          existing.parent.createSync(recursive: true);
          file.copySync(existing.path);
        }
      }
      requireDesktopBackendModules(destination);
      copyDirectory(
        Directory(p.join(package, 'assets')),
        Directory(p.join(destination.path, 'assets')),
      );
      await bundleLiteRtRuntime(
        root,
        destination,
        scratch,
        provenance,
        execute: execute,
      );
      for (final name in ['run-remote.sh', 'run-remote.ps1']) {
        File(
          p.join(root, 'tool', 'testing', 'validation', name),
        ).copySync(p.join(destination.path, name));
      }
    } else if (target == 'android') {
      if (mode != 'debug') {
        throw const FormatException(
          'Android instrumentation currently uses debug; performance is labelled separately',
        );
      }
      final javaHome = await resolveAndroidJavaHome(
        execute: execute,
        environment: environment,
      );
      await command('flutter', ['pub', 'get'], app);
      destination.createSync(recursive: true);
      // The interactive app runs text profiles only.
      if (!image && !speech) {
        await command(
          'flutter',
          [
            'build',
            'apk',
            '--debug',
            '--target',
            'lib/validation_main.dart',
            '--target-platform',
            'android-arm64',
            ...defines.map((value) => '--dart-define=$value'),
          ],
          app,
          retryMavenRateLimit: true,
        );
        File(
          p.join(
            app,
            'build',
            'app',
            'outputs',
            'flutter-apk',
            'app-debug.apk',
          ),
        ).copySync(p.join(destination.path, 'qa-app.apk'));
      }
      if (androidStagedModel != null || speechStaged) {
        defines.add('VALIDATION_ANDROID_STAGED_MODEL=true');
      }
      await command(
        'flutter',
        [
          'build',
          'apk',
          '--debug',
          '--target',
          testTarget,
          '--target-platform',
          'android-arm64',
          ...defines.map((value) => '--dart-define=$value'),
        ],
        app,
        retryMavenRateLimit: true,
      );
      final gradlew = Platform.isWindows ? 'gradlew.bat' : './gradlew';
      await command(
        gradlew,
        [
          'app:assembleAndroidTest',
          '-Ptarget=$testTarget',
          '-Ptarget-platform=android-arm64',
          '-Pdart-defines=${defines.map((value) => base64Encode(utf8.encode(value))).join(',')}',
        ],
        p.join(app, 'android'),
        environment: {'JAVA_HOME': javaHome},
        retryMavenRateLimit: true,
      );
      destination.createSync(recursive: true);
      File(
        p.join(app, 'build', 'app', 'outputs', 'flutter-apk', 'app-debug.apk'),
      ).copySync(p.join(destination.path, 'app.apk'));
      File(
        p.join(
          app,
          'build',
          'app',
          'outputs',
          'apk',
          'androidTest',
          'debug',
          'app-debug-androidTest.apk',
        ),
      ).copySync(p.join(destination.path, 'test.apk'));
    } else if (target == 'web') {
      // The maintained builder owns bridge staging and header/base-href checks.
      await command('bash', [
        p.join(root, 'scripts', 'build_chat_app_web.sh'),
        '--validation',
        ...defines.map((value) => '--dart-define=$value'),
      ], root);
      copyDirectory(Directory(p.join(app, 'build', 'web')), destination);
    } else if (target == 'ios') {
      if (iosStagedModel != null || speechStaged) {
        defines.add('VALIDATION_IOS_STAGED_MODEL=true');
      }
      final configuredTeams = RegExp(r'DEVELOPMENT_TEAM = ([A-Z0-9]{10});')
          .allMatches(
            File(
              p.join(app, 'ios/Runner.xcodeproj/project.pbxproj'),
            ).readAsStringSync(),
          )
          .map((m) => m[1]!)
          .toSet();
      final signingTeam =
          team ?? (configuredTeams.length == 1 ? configuredTeams.single : null);
      if (signingTeam == null ||
          !RegExp(r'^[A-Z0-9]{10}$').hasMatch(signingTeam)) {
        throw StateError(
          'Set --team to an existing configured Apple development team',
        );
      }
      if (!Platform.isMacOS) {
        throw StateError('Signing XCTest requires macOS/Xcode');
      }
      await command('flutter', ['pub', 'get'], app);
      await command('flutter', [
        'build',
        'ios',
        '--config-only',
        '--release',
        '--target',
        testTarget,
        ...defines.map((value) => '--dart-define=$value'),
      ], app);
      await command('xcodebuild', [
        '-workspace',
        'Runner.xcworkspace',
        '-scheme',
        'Runner',
        '-configuration',
        'Release',
        '-sdk',
        'iphoneos',
        '-destination',
        'generic/platform=iOS',
        '-derivedDataPath',
        scratch.path,
        'build-for-testing',
        'DEVELOPMENT_TEAM=$signingTeam',
      ], p.join(app, 'ios'));
      final products = p.join(scratch.path, 'Build', 'Products');
      if (speech) {
        await command('python3', ['-c', _speechXctestEnvironment], products);
      }
      destination.createSync(recursive: true);
      await command('zip', [
        '-r',
        p.join(destination.path, 'tests.zip'),
        '.',
      ], products);
    } else if (target == 'ios-inputs') {
      destination.createSync(recursive: true);
      // Source inputs have no signing keys and are reproducible from the commit.
      await command('git', [
        'archive',
        '--format=tar',
        '-o',
        p.join(destination.path, 'source.tar'),
        'HEAD',
      ], root);
      if (provenance['source_dirty'] == true) {
        throw StateError(
          'iOS source input bundles require a committed source revision',
        );
      }
    } else {
      throw const FormatException(
        'Target must be desktop, android, web, ios or ios-inputs',
      );
    }
    final finalRevision = await execute('git', [
      'rev-parse',
      'HEAD',
    ], directory: root);
    final finalStatus = await execute('git', [
      'status',
      '--porcelain',
    ], directory: root);
    if (finalRevision.code != 0 ||
        finalStatus.code != 0 ||
        finalRevision.output.trim() != source ||
        (provenance['source_dirty'] == false &&
            finalStatus.output.isNotEmpty)) {
      throw StateError('Source revision changed during the build');
    }
    if (internalDiagnosticRunId != null) {
      final finalContract = await deriveInternalDiagnosticContract(
        root,
        internalDiagnosticRunId,
        selectedProfile,
        executionPath,
        provenance,
        execute: execute,
      );
      if (jsonEncode(finalContract.binding) !=
          jsonEncode(provenance['internal_diagnostic'])) {
        throw StateError('Diagnostic source bytes changed during the build');
      }
    }
    provenance['source_dirty'] =
        provenance['source_dirty'] == true || finalStatus.output.isNotEmpty;
    if (!speech) selectedProfile['execution_path'] = executionPath;
    File(
      p.join(destination.path, 'profile.json'),
    ).writeAsStringSync(jsonEncode(selectedProfile));
    if (npu) {
      File(
        p.join(npuKit!, 'npu-kit.json'),
      ).copySync(p.join(destination.path, 'npu-kit.json'));
      await verifyNpuApks(root, destination, execute: execute);
    }
    File(
      p.join(package, 'pubspec.lock'),
    ).copySync(p.join(destination.path, 'validation-pubspec.lock'));
    if (target != 'desktop') {
      File(
        p.join(app, 'pubspec.lock'),
      ).copySync(p.join(destination.path, 'app-pubspec.lock'));
    }
    File(
      p.join(destination.path, 'environment.json'),
    ).writeAsStringSync(jsonEncode(provenance));
    File(p.join(destination.path, 'RUN.txt')).writeAsStringSync(
      'llamadart validation bundle\nTarget: $target\nSource: $source\n'
      'Desktop: bin/llamadart-validate --profile $profile --environment-file environment.json --out results\n'
      '${speechStaged
          ? 'Both locked speech artifacts are staged outside the app and test archives.'
          : privateNpuModel
          ? 'The verified NPU model sidecar requires local Android instrumentation and app-private staging. '
                'See ${profile == tensorG6NpuProfile ? tensorG6NpuScenario : 'NPU input preparation in the cross-platform validation runbook'}.'
          : npu
          ? 'NPU model and licensed vendor libraries are embedded and SHA256-verified.'
          : androidStagedModel != null
          ? 'The private model sidecar is SHA256-verified and sent with the instrumentation pair. The interactive app uses the download path.'
          : iosStagedModel != null
          ? 'DDP pushes the SHA256-verified model sidecar before XCTest. tests.zip contains no model weights.'
          : 'Models are downloaded and SHA256-verified; weights are not in this bundle.'}\n'
      '${speech
          ? 'Speech: app.apk plus test.apk (or tests.zip) run $testTarget.'
          : image
          ? 'Image generation: app.apk plus test.apk (or tests.zip) run $testTarget; there is no qa-app.apk.'
          : privateNpuModel
          ? 'Android: install the matched app.apk and test.apk instrumentation pair.'
          : 'Android: install qa-app.apk for interactive use; app.apk plus test.apk are a matched instrumentation pair.'}\n'
      'iOS: build/sign XCTest on a Mac. Web: serve with required isolation headers.\n',
    );
    await writeBundleManifest(destination, provenance);
    return destination;
  } catch (_) {
    // Incomplete outputs must never be confused with a usable bundle.
    if (destination.existsSync()) destination.deleteSync(recursive: true);
    rethrow;
  } finally {
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  }
}

/// Admits a prebuilt release pair without invoking the shared debug builder.
Future<Directory> admitAndroidConsumerBundle(
  String repository,
  String output, {
  required String variant,
  required String appApk,
  required String testApk,
  required String prepared,
  required String launchReceipt,
  required String launchInstrumentLog,
  required String model,
  required String apkanalyzer,
  CommandExecutor execute = executeCommand,
}) async {
  final profile = consumerBundleProfile(variant);
  final destination = Directory(p.absolute(output));
  // Publish only after all copied inputs pass admission.
  final parent = destination.parent;
  parent.createSync(recursive: true);
  if (FileSystemEntity.typeSync(destination.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw StateError('Consumer bundle output already exists');
  }
  final scratch = parent.createTempSync('.android-consumer-');
  try {
    final stage = p.join(
      prepared,
      'stage/assets/llamadart_android_qualification',
    );
    Directory(p.join(scratch.path, 'consumer')).createSync();
    for (final (input, member) in [
      (appApk, 'app.apk'),
      (testApk, 'test.apk'),
      (p.join(stage, 'binding.json'), 'consumer/binding.json'),
      (p.join(stage, 'plan.json'), 'consumer/plan.json'),
      (
        p.join(prepared, 'source-inventory.json'),
        'consumer/source-inventory.json',
      ),
      (launchReceipt, 'consumer/launch.json'),
      (launchInstrumentLog, 'consumer/launch-instrument.log'),
    ]) {
      File(input).copySync(p.join(scratch.path, member));
    }
    File(
      p.join(scratch.path, 'profile.json'),
    ).writeAsStringSync(jsonEncode(profile));
    final apk = await verifyConsumerApkPair(
      repository,
      scratch,
      apkanalyzer,
      execute: execute,
    );
    File(
      p.join(scratch.path, 'consumer/apk-verification.json'),
    ).writeAsStringSync(jsonEncode(apk));
    await _stageModel(
      model,
      scratch,
      consumerModelLock(variant),
      'Android consumer',
    );
    await writeBundleManifest(
      scratch,
      consumerBundleProvenance(scratch, variant),
    );
    if (FileSystemEntity.typeSync(destination.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw StateError('Consumer bundle output already exists');
    }
    return scratch.renameSync(destination.path);
  } finally {
    if (scratch.existsSync()) scratch.deleteSync(recursive: true);
  }
}

/// Copies regular files only; symlinks are not portable artifact inputs.
void copyDirectory(Directory source, Directory destination) {
  destination.createSync(recursive: true);
  for (final entity in source.listSync(followLinks: false)) {
    final target = p.join(destination.path, p.basename(entity.path));
    if (entity is File) {
      entity.copySync(target);
    } else if (entity is Directory) {
      copyDirectory(entity, Directory(target));
    } else {
      throw StateError('Symlink in bundle inputs: ${entity.path}');
    }
  }
}

const _speechXctestEnvironment = r'''
import pathlib, plistlib
files = list(pathlib.Path('.').glob('*.xctestrun'))
if not files:
    raise SystemExit('Missing XCTest run configuration')
for path in files:
    run = plistlib.loads(path.read_bytes())
    if 'TestConfigurations' in run:
        targets = [target for config in run['TestConfigurations']
                   for target in config['TestTargets']]
    else:
        targets = [target for name, target in run.items()
                   if not name.startswith('__') and isinstance(target, dict)]
    if not targets:
        raise SystemExit('Missing XCTest targets')
    for target in targets:
        target.setdefault('EnvironmentVariables', {})['MallocLargeCache'] = '0'
    path.write_bytes(plistlib.dumps(run))
''';

void _requireBundleStaging(
  Directory directory,
  Map<String, dynamic> manifest,
  Map<String, dynamic> files,
) {
  if (files.containsKey(speechLockFile) ||
      manifest.containsKey('speech_lock_sha256') ||
      isMobileSpeechProfileId(manifest['profile'] as String? ?? '') ||
      manifest['test_target'] == speechValidationTestTarget) {
    final profile =
        jsonDecode(
              File(p.join(directory.path, 'profile.json')).readAsStringSync(),
            )
            as Map;
    requireSpeechBundle(directory, manifest, files, profile);
  } else {
    _requireStagedModel(directory, manifest, files);
  }
}

/// Records every shipped file, including native code assets.
Future<void> writeBundleManifest(
  Directory directory,
  Map<String, dynamic> provenance,
) async {
  final inventory = <String, dynamic>{};
  for (final entity in directory.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is Link) throw StateError('Symlink in bundle');
    if (entity is! File || p.basename(entity.path) == 'bundle-manifest.json') {
      continue;
    }
    inventory[p
        .relative(entity.path, from: directory.path)
        .replaceAll('\\', '/')] = {
      'sha256': (await sha256.bind(entity.openRead()).first).toString(),
      'bytes': await entity.length(),
    };
  }
  _requireBundleStaging(directory, provenance, inventory);
  _requireConsumerBundle(directory, provenance, inventory);
  File(p.join(directory.path, 'bundle-manifest.json')).writeAsStringSync(
    const JsonEncoder.withIndent(
      '  ',
    ).convert({'schema_version': 1, ...provenance, 'files': inventory}),
    flush: true,
  );
}

/// Rejects missing, altered, unexpected or escaping bundle members before upload.
Future<Map<String, dynamic>> verifyBundle(Directory directory) async {
  final manifest =
      jsonDecode(
            File(
              p.join(directory.path, 'bundle-manifest.json'),
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  if (manifest['schema_version'] != 1) {
    throw const FormatException('Unsupported bundle schema');
  }
  final files = manifest['files'] as Map<String, dynamic>;
  if (files.isEmpty) throw const FormatException('Empty bundle');
  final actual = <String>{};
  for (final entity in directory.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is Link) throw StateError('Symlink in bundle');
    if (entity is File) {
      actual.add(
        p.relative(entity.path, from: directory.path).replaceAll('\\', '/'),
      );
    }
  }
  actual.remove('bundle-manifest.json');
  if (actual.length != files.length || !actual.containsAll(files.keys)) {
    throw const FormatException('Bundle file inventory mismatch');
  }
  for (final entry in files.entries) {
    if (p.posix.isAbsolute(entry.key) ||
        entry.key.split('/').any((s) => s == '..' || s.isEmpty) ||
        entry.key.contains('\\')) {
      throw const FormatException('Invalid bundle member path');
    }
    final file = File(p.join(directory.path, entry.key));
    final expected = entry.value as Map;
    if (await file.length() != expected['bytes'] ||
        (await sha256.bind(file.openRead()).first).toString() !=
            expected['sha256']) {
      throw FormatException('Bundle checksum mismatch: ${entry.key}');
    }
  }
  _requireBundleStaging(directory, manifest, files);
  _requireConsumerBundle(directory, manifest, files);
  return manifest;
}

void _requireConsumerBundle(Directory directory, Map manifest, Map files) {
  final consumer = androidConsumerVariant(manifest['profile'] as String? ?? '');
  if (consumer != null) {
    requireConsumerReceipts(directory, manifest, files, consumer);
  } else if (manifest.containsKey(consumerBundleField)) {
    throw StateError('Consumer release bundle requires a consumer profile');
  }
}
