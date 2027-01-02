#!/usr/bin/env dart

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/web_setup/web_bridge_setup.dart';
import 'package:path/path.dart' as p;

import '../../test/support/lfm3_audio_chat_assets.dart';
import '../../test/support/speech_to_text_smoke_fixture.dart';
import 'validation/hexagon.dart' show androidHexagonArchiveName;

const defaultSpeechToTextSmokeAudioPath = defaultSpeechSmokeAudioPath;
const defaultSpeechToTextSmokeExpectedText = defaultSpeechSmokeExpectedText;

/// Result returned by [runLocalE2e].
class LocalE2eResult {
  const LocalE2eResult(this.exitCode, {this.stdout = '', this.stderr = ''});

  final int exitCode;
  final String stdout;
  final String stderr;
}

enum LocalE2eScenarioGroup {
  dartLocalOnly('Dart local-only'),
  flutterDevice('Flutter device'),
  androidDevice('Android instrumentation'),
  webSmoke('Web smoke');

  const LocalE2eScenarioGroup(this.label);

  final String label;
}

class LocalE2eCommandStep {
  const LocalE2eCommandStep({
    required this.workingDirectory,
    required this.executable,
    required this.arguments,
    required this.description,
    this.environment = const {},
    this.background = false,
    this.inheritStdio = false,
    this.isolateSystemTemp = false,
    this.waitForPort,
    this.foregroundStdoutEncoding = systemEncoding,
  });

  final String workingDirectory;
  final String executable;
  final List<String> arguments;
  final Map<String, String> environment;
  final String description;
  final bool background;
  final bool inheritStdio;
  final bool isolateSystemTemp;
  final int? waitForPort;

  /// Codec for foreground stdout; controlled Dart protocols can opt into
  /// strict [utf8]. The default retains the platform's output encoding, with
  /// replacement characters for malformed UTF-8 diagnostics.
  final Encoding foregroundStdoutEncoding;

  /// Renders this step as a copy-pasteable command for [shell].
  String toDisplayString({LocalE2eDisplayShell? shell}) {
    return switch (shell ?? LocalE2eDisplayShell.host) {
      LocalE2eDisplayShell.posix => _toPosixDisplayString(),
      LocalE2eDisplayShell.powerShell => _toPowerShellDisplayString(),
    };
  }

  String _toPosixDisplayString() {
    final envPrefix = environment.entries
        .map((entry) => '${entry.key}=${_shellQuote(entry.value)}')
        .join(' ');
    final command = [executable, ...arguments].map(_shellQuote).join(' ');
    final rendered = envPrefix.isEmpty ? command : '$envPrefix $command';
    final suffix = background ? ' &' : '';
    return 'cd ${_shellQuote(workingDirectory)} && $rendered$suffix';
  }

  String _toPowerShellDisplayString() {
    final statements = [
      'Set-Location -LiteralPath ${_powerShellQuote(workingDirectory)}',
      for (final entry in environment.entries)
        '\$env:${entry.key} = ${_powerShellQuote(entry.value)}',
    ];
    if (background) {
      final argumentList = arguments.isEmpty
          ? ''
          : ' -ArgumentList ${arguments.map(_powerShellQuote).join(',')}';
      statements.add(
        'Start-Process -NoNewWindow -FilePath '
        '${_powerShellQuote(executable)}$argumentList',
      );
    } else {
      final quotedExecutable = _powerShellQuote(executable);
      // A quoted string at command position is an expression in PowerShell,
      // so it needs the call operator to run.
      final invocation = quotedExecutable == executable
          ? executable
          : '& $quotedExecutable';
      statements.add(
        [invocation, ...arguments.map(_powerShellQuote)].join(' '),
      );
    }
    return statements.join('; ');
  }
}

/// Shell syntax used when `--dry-run` prints scenario commands.
enum LocalE2eDisplayShell {
  /// POSIX `sh` syntax for macOS and Linux.
  posix,

  /// PowerShell syntax for Windows.
  powerShell;

  /// The shell matching the platform running the tool.
  static LocalE2eDisplayShell get host =>
      Platform.isWindows ? powerShell : posix;
}

class _BackgroundProcess {
  const _BackgroundProcess({
    required this.process,
    required this.stdoutSubscription,
    required this.stderrSubscription,
  });

  final Process process;
  final StreamSubscription<String> stdoutSubscription;
  final StreamSubscription<String> stderrSubscription;
}

class LocalE2eRunContext {
  const LocalE2eRunContext({
    required this.projectRoot,
    required this.device,
    required this.port,
    required this.python,
    required this.modelPath,
    this.kitPath,
    required this.tokenizerPath,
    required this.modelPreset,
    required this.draftModelPath,
    required this.mmprojPath,
    required this.imagePath,
    required this.audioPath,
    required this.headPath,
    required this.configPath,
    required this.modelUrl,
    required this.mmprojUrl,
    required this.backend,
    required this.backendProvided,
    required this.speculativeCases,
    required this.benchmarkGpuLayers,
    required this.benchmarkMaxTokens,
    required this.benchmarkRuns,
    required this.benchmarkWarmups,
    required this.draftTokenMaxList,
    required this.ngramSize,
    required this.browser,
    required this.ngramSizeM,
    required this.ngramTokenMax,
    required this.ngramCacheStaticPath,
    required this.ngramCacheDynamicPath,
    required this.ngramCacheBuildStaticPath,
    required this.ngramCacheBuildText,
    required this.expect,
    required this.expectProvided,
    required this.allowAnyResponse,
    required this.skipBuild,
    this.serveOnly = false,
    this.host,
    this.tlsCert,
    this.tlsKey,
    Map<String, String>? environment,
  }) : _environment = environment;

  final String projectRoot;
  final String device;
  final int port;
  final String python;
  final String? modelPath;
  final String? kitPath;
  final String? tokenizerPath;
  final String modelPreset;
  final String? draftModelPath;
  final String? mmprojPath;
  final String? imagePath;
  final String? audioPath;
  final String? headPath;
  final String? configPath;
  final String? modelUrl;
  final String? mmprojUrl;
  final String backend;
  final bool backendProvided;
  final String speculativeCases;
  final String benchmarkGpuLayers;
  final String benchmarkMaxTokens;
  final String benchmarkRuns;
  final String benchmarkWarmups;
  final String draftTokenMaxList;
  final String? ngramSize;
  final String? browser;
  final String? ngramSizeM;
  final String? ngramTokenMax;
  final String? ngramCacheStaticPath;
  final String? ngramCacheDynamicPath;
  final String? ngramCacheBuildStaticPath;
  final String? ngramCacheBuildText;
  final String expect;
  final bool expectProvided;
  final bool allowAnyResponse;
  final bool skipBuild;
  final bool serveOnly;
  final String? host;
  final String? tlsCert;
  final String? tlsKey;
  final Map<String, String>? _environment;

  /// Whether `--backend webgpu` asked the Web smoke for the WebGPU backend with
  /// 99 GPU layers and an active-GPU check.
  bool get webgpuRequested => backendProvided && backend == 'webgpu';

  /// The process environment scenarios read, or what a test injected.
  Map<String, String> get environment => _environment ?? Platform.environment;

  String get chatAppDir => '$projectRoot/example/chat_app';
  String get webBuildUrl =>
      'http://127.0.0.1:$port/example/chat_app/build/web/';
  String get defaultModelUrl =>
      'http://127.0.0.1:$port/example/llamadart_server/models/Qwen3.5-0.8B-Q4_K_M.gguf';
  String get defaultLiteRtLmWebModelUrl =>
      'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it-web.litertlm?download=true';
  String get defaultGemma4WebGpuModelUrl =>
      'http://127.0.0.1:$port/example/llamadart_server/models/gemma-4-E2B-it-Q4_K_S.gguf';
  String get defaultQwen3AsrWebModelUrl =>
      'https://huggingface.co/ggml-org/Qwen3-ASR-0.6B-GGUF/resolve/928ab958557df9aa2ef1c93e0e83c7ad0933fae2/Qwen3-ASR-0.6B-Q8_0.gguf';
  String get defaultQwen3AsrWebMmprojUrl =>
      'https://huggingface.co/ggml-org/Qwen3-ASR-0.6B-GGUF/resolve/928ab958557df9aa2ef1c93e0e83c7ad0933fae2/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf';
  String get defaultQwen3TtsWebModelUrl =>
      'https://huggingface.co/ggml-org/Qwen3-TTS-12Hz-1.7B-Base-GGUF/resolve/ca27d74bc954b73dadab5b71ca265d87fc861a7c/Qwen3-TTS-12Hz-1.7B-Base-Q4_K_M.gguf';
  String get defaultQwen3TtsWebMmprojUrl =>
      'https://huggingface.co/ggml-org/Qwen3-TTS-12Hz-1.7B-Base-GGUF/resolve/ca27d74bc954b73dadab5b71ca265d87fc861a7c/mmproj-Qwen3-TTS-12Hz-1.7B-Base-Q8_0.gguf';
}

class LocalE2eScenario {
  const LocalE2eScenario({
    required this.name,
    required this.group,
    required this.description,
    required this.requiresDevice,
    required this.stepsBuilder,
  });

  final String name;
  final LocalE2eScenarioGroup group;
  final String description;
  final bool requiresDevice;
  final List<LocalE2eCommandStep> Function(LocalE2eRunContext context)
  stepsBuilder;

  List<LocalE2eCommandStep> steps(LocalE2eRunContext context) {
    final steps = stepsBuilder(context);
    if (group != LocalE2eScenarioGroup.flutterDevice ||
        !requiresDevice ||
        context.device != 'macos') {
      return steps;
    }
    return [
      for (final step in steps)
        step.executable == 'flutter' ? _withoutAppNap(step, context) : step,
    ];
  }
}

const _tensorG6NpuScenario = 'android-litert-npu-tensor-g6';
const _androidHexagonScenario = 'android-llama-cpp-hexagon';
const _studioGemma4TtftScenario = 'android-studio-gemma4-ttft';
const _tensorG6NpuProfile = 'npu-tensor-g6';
const _safariCacheWarmReload = 'web-safari-cache-warm-reload';

const String _chatAppMacOsBundleId = 'com.example.llamaDartChatExample';

/// Runs [step] with App Nap disabled for the chat app: the test app is often
/// not foregrounded, and a napped app on a busy host can miss startup
/// deadlines (#1674).
LocalE2eCommandStep _withoutAppNap(
  LocalE2eCommandStep step,
  LocalE2eRunContext context,
) => LocalE2eCommandStep(
  workingDirectory: step.workingDirectory,
  executable: '${context.projectRoot}/tool/testing/without_app_nap.sh',
  arguments: [_chatAppMacOsBundleId, step.executable, ...step.arguments],
  environment: step.environment,
  description: step.description,
  background: step.background,
  inheritStdio: step.inheritStdio,
  isolateSystemTemp: step.isolateSystemTemp,
  waitForPort: step.waitForPort,
  foregroundStdoutEncoding: step.foregroundStdoutEncoding,
);

LocalE2eCommandStep _prepareValidationPackage(LocalE2eRunContext context) =>
    LocalE2eCommandStep(
      workingDirectory: '${context.projectRoot}/packages/llamadart_validation',
      executable: 'dart',
      arguments: const ['pub', 'get'],
      description: 'Prepare private suite',
    );

List<LocalE2eCommandStep> _androidHexagonSteps(LocalE2eRunContext context) {
  const target = 'integration_test/android_hexagon_qualification_test.dart';
  final stage = p.join(
    context.projectRoot,
    '.dart_tool',
    _androidHexagonScenario,
  );
  final archive = p.join(
    p.absolute(context.kitPath ?? '<sidecar-directory>'),
    androidHexagonArchiveName,
  );
  final environment = {'LLAMADART_VALIDATION_HEXAGON_STAGE': stage};
  return [
    LocalE2eCommandStep(
      workingDirectory: context.projectRoot,
      executable: 'dart',
      arguments: [
        'run',
        'tool/testing/validation/hexagon.dart',
        archive,
        stage,
        '--replace',
      ],
      description: 'Stage the verified Android arm64 Hexagon sidecar',
    ),
    LocalE2eCommandStep(
      workingDirectory: context.chatAppDir,
      executable: 'flutter',
      arguments: const [
        'build',
        'apk',
        '--debug',
        '--target',
        target,
        '--target-platform',
        'android-arm64',
      ],
      environment: environment,
      description: 'Build the arm64 Flutter qualification APK',
    ),
    LocalE2eCommandStep(
      workingDirectory: p.join(context.chatAppDir, 'android'),
      executable: './gradlew',
      arguments: const [
        'app:assembleAndroidTest',
        '-Ptarget=$target',
        '-Ptarget-platform=android-arm64',
      ],
      environment: environment,
      description: 'Build the DDP instrumentation APK',
    ),
  ];
}

List<LocalE2eCommandStep> _studioGemma4TtftSteps(
  LocalE2eRunContext context,
) => [
  LocalE2eCommandStep(
    workingDirectory: context.projectRoot,
    executable: context.python,
    arguments: [
      'packages/llamadart_studio/tool/build_android_release_acceptance.py',
      '--flutter-sdk',
      context.environment['STUDIO_FLUTTER_SDK'] ?? '<studio-flutter-sdk>',
      '--android-sdk',
      context.environment['ANDROID_HOME'] ?? '<android-sdk>',
      '--suite',
      'gemma4-ttft',
      '--model-sha256',
      '0a2fac16f388b4839f075dedb681357aec3e73a96bd66b413e462b6853550c99',
      '--output',
      p.join(context.projectRoot, '.dart_tool', _studioGemma4TtftScenario),
    ],
    description:
        'Build the Studio release app and Gemma 4 TTFT instrumentation APKs',
    environment: const {
      'ORG_GRADLE_PROJECT_studioAllowDebugSigningForQualification': 'true',
    },
  ),
];

List<LocalE2eCommandStep> _tensorG6NpuSteps(LocalE2eRunContext context) {
  final profile =
      jsonDecode(
            File(
              p.join(
                context.projectRoot,
                'packages/llamadart_validation/assets/profiles',
                '$_tensorG6NpuProfile.json',
              ),
            ).readAsStringSync(),
          )
          as Map;
  final model = profile['model'] as Map;
  final modelPath = context.modelPath ?? '<local-${model['filename']}>';
  final kitPath = context.kitPath ?? '<audited-tensor-g6-kit>';
  final serial = context.device == 'macos' ? '<adb-serial>' : context.device;
  const cli = 'tool/testing/validation.dart';
  const bundle = '.dart_tool/validation/tensor-g6-bundle';
  const packageId = 'com.example.llamadart_chat_example';
  const deviceModel = '/data/local/tmp/llamadart-validation-model.litertlm';
  LocalE2eCommandStep command(
    String executable,
    List<String> arguments,
    String description,
  ) => LocalE2eCommandStep(
    workingDirectory: context.projectRoot,
    executable: executable,
    arguments: arguments,
    description: description,
  );
  LocalE2eCommandStep adb(List<String> arguments, String description) =>
      command('adb', ['-s', serial, ...arguments], description);
  return [
    command(
      'dart',
      [
        'run',
        cli,
        'npu-preflight',
        '--profile',
        _tensorG6NpuProfile,
        '--model',
        modelPath,
        '--kit',
        kitPath,
      ],
      'Verify locked inputs; continue only with inputs_verified: true (exit 1 is expected)',
    ),
    command(
      'dart',
      [
        'run',
        cli,
        'build',
        '--target',
        'android',
        '--profile',
        _tensorG6NpuProfile,
        '--model',
        modelPath,
        '--kit',
        kitPath,
        '--out',
        bundle,
      ],
      'Build the matched APK pair and verified model sidecar in a new directory',
    ),
    adb(['install', '-r', '$bundle/app.apk'], 'Install the validation app'),
    adb([
      'install',
      '-r',
      '-t',
      '$bundle/test.apk',
    ], 'Install its instrumentation'),
    adb([
      'push',
      '$bundle/staged-model.litertlm',
      deviceModel,
    ], 'Stage the verified sidecar for the instrumentation process'),
    adb(
      [
        'shell',
        'am',
        'instrument',
        '-w',
        '-r',
        '-e',
        'class',
        '$packageId.MainActivityTest',
        '-e',
        'validationStageModelName',
        model['filename'] as String,
        '-e',
        'validationStageModelSha256',
        model['sha256'] as String,
        '-e',
        'validationStageModelBytes',
        '${model['bytes']}',
        '$packageId.test/androidx.test.runner.AndroidJUnitRunner',
      ],
      'Run public API validation with an 18-minute test timeout and record the run ID',
    ),
    adb(
      [
        'pull',
        '/sdcard/Android/data/$packageId/files/validation/runs/<run-id>',
        '$bundle/journal',
      ],
      'Collect the exact run journal; replace <run-id> with the new device run ID',
    ),
    adb([
      'shell',
      'rm',
      '-f',
      deviceModel,
    ], 'Remove the shell staging copy, including after a failed run'),
    adb(
      [
        'shell',
        'run-as',
        packageId,
        'rm',
        '-rf',
        "files/validation/models/${model['sha256']}",
      ],
      'Remove this profile’s private staged copies, including after a failed run',
    ),
  ];
}

List<LocalE2eCommandStep> _webRealModelSmokeSteps(
  LocalE2eRunContext context,
  List<String> extraSmokeArguments, {
  String? defaultExpect,
}) {
  // Safari and Firefox are cross-origin isolated only under require-corp.
  final webDriverBrowser = _isWebDriverBrowser(context.browser);
  return [
    _prepareChatAppWebBuild(context),
    LocalE2eCommandStep(
      workingDirectory: context.projectRoot,
      executable: 'dart',
      arguments: [
        'tool/testing/serve_static_with_headers.dart',
        '--directory',
        '.',
        '--port',
        '${context.port}',
        if (webDriverBrowser) ...['--coep', 'require-corp'],
      ],
      description: 'Serve repo root with COOP/COEP headers',
      background: true,
      waitForPort: context.port,
    ),
    LocalE2eCommandStep(
      workingDirectory: context.projectRoot,
      executable: context.python,
      arguments: [
        'tool/testing/playwright_chat_app_real_model_smoke.py',
        context.webBuildUrl,
        '--model-url',
        context.modelUrl ?? context.defaultModelUrl,
        '--expect',
        context.expectProvided
            ? context.expect
            : defaultExpect ?? context.expect,
        if (context.allowAnyResponse) '--allow-any-response',
        ...extraSmokeArguments,
        if (context.webgpuRequested) ...[
          '--backend-index',
          '0',
          '--gpu-layers',
          '99',
          '--expect-gpu-active',
          'true',
        ],
        if (webDriverBrowser) ...['--browser', context.browser!],
      ],
      description: 'Run Playwright real-model chat app smoke',
    ),
  ];
}

LocalE2eCommandStep _serveRepoRoot(LocalE2eRunContext context) =>
    LocalE2eCommandStep(
      workingDirectory: context.projectRoot,
      executable: 'dart',
      arguments: [
        'tool/testing/serve_static_with_headers.dart',
        '--directory',
        '.',
        '--port',
        '${context.port}',
      ],
      description: 'Serve repo root with COOP/COEP headers',
      background: true,
      waitForPort: context.port,
    );

/// The Qwen3-ASR Web speech smoke. A WAV `--expect` is the whole transcript:
/// the fake microphone is scored against it by word error rate.
List<LocalE2eCommandStep> _webSpeechToTextSteps(
  LocalE2eRunContext context,
  List<String> runtimeArguments,
) => [
  _prepareChatAppWebBuild(context),
  _serveRepoRoot(context),
  LocalE2eCommandStep(
    workingDirectory: context.projectRoot,
    executable: context.python,
    arguments: [
      'tool/testing/playwright_chat_app_real_model_smoke.py',
      context.webBuildUrl,
      '--model-url',
      context.modelUrl ?? context.defaultQwen3AsrWebModelUrl,
      '--mmproj-url',
      context.mmprojUrl ?? context.defaultQwen3AsrWebMmprojUrl,
      '--speech-audio-path',
      context.audioPath!,
      if (context.audioPath!.toLowerCase().endsWith('.wav')) ...[
        '--speech-microphone',
        '--microphone-max-wer',
        '0.1',
      ],
      '--expect',
      context.expect,
      ...runtimeArguments,
      '--context-size',
      '4096',
      '--max-tokens',
      '512',
      '--load-timeout-ms',
      '${40 * 60 * 1000}',
      '--response-timeout-ms',
      '${10 * 60 * 1000}',
    ],
    description: 'Run Playwright Qwen3-ASR Web speech smoke',
  ),
];

bool _isWebDriverBrowser(String? browser) =>
    browser == 'safari' || browser == 'firefox';

LocalE2eCommandStep _prepareChatAppWebBuild(
  LocalE2eRunContext context, {
  bool image = false,
}) => LocalE2eCommandStep(
  workingDirectory: context.projectRoot,
  executable: 'bash',
  arguments: [
    context.skipBuild
        ? 'scripts/validate_chat_app_web_build.sh'
        : 'scripts/build_chat_app_web.sh',
    if (image) '--image',
  ],
  environment: context.skipBuild
      ? const {}
      : const {'CHAT_APP_BASE_HREF': '/example/chat_app/build/web/'},
  description: context.skipBuild
      ? 'Validate existing Flutter web chat app build'
      : 'Build and validate Flutter web chat app',
);

/// Scenarios that run the Qwen3-ASR Web speech smoke and need its fixture and
/// transcript.
const Set<String> _webSpeechToTextScenarios = {
  'chat-app-web-speech-to-text-smoke',
  'chat-app-web-speech-to-text-webgpu-smoke',
  'chat-app-web-speech-to-text-mem64-smoke',
  'chat-app-web-speech-to-text-webgpu-mem64-smoke',
  'chat-app-web-microphone-lifecycle',
};

/// The FLUX.1 Kontext component paths `image-reference-editing` reads.
const List<String> _referenceEditComponentVariables = [
  'LLAMADART_REFERENCE_EDIT_VAE',
  'LLAMADART_REFERENCE_EDIT_CLIP_L',
  'LLAMADART_REFERENCE_EDIT_T5XXL',
];

const _chromaComponentVariables = [
  'LLAMADART_CHROMA_T5XXL',
  'LLAMADART_CHROMA_VAE',
];

const _chromaOptionalVariables = [
  'LLAMADART_CHROMA_WRONG_T5',
  'LLAMADART_CHROMA_NON_T5_ENCODER',
  'LLAMADART_CHROMA_MISMATCHED_DECODER',
];

const _pixArtComponentVariables = [
  'LLAMADART_PIXART_T5XXL',
  'LLAMADART_PIXART_VAE',
];

const _pixArtOptionalVariables = [
  'LLAMADART_PIXART_WRONG_T5',
  'LLAMADART_PIXART_MISMATCHED_DECODER',
];

const _ernieComponentVariables = [
  'LLAMADART_ERNIE_LLM',
  'LLAMADART_ERNIE_VAE',
  'LLAMADART_ERNIE_WRONG_LLM',
];

const _ernieOptionalVariables = [
  'LLAMADART_ERNIE_QWEN_LLM',
  'LLAMADART_ERNIE_WRONG_VAE',
  'LLAMADART_ERNIE_WRONG_TAESD',
];

const _qwenTurboComponentVariables = [
  'LLAMADART_QWEN_TURBO_LLM',
  'LLAMADART_QWEN_TURBO_VAE',
  'LLAMADART_QWEN_TURBO_WRONG_LLM',
];

const _qwenTurboOptionalVariables = [
  'LLAMADART_QWEN_TURBO_QWEN_LLM',
  'LLAMADART_QWEN_TURBO_WRONG_VAE',
  'LLAMADART_QWEN_TURBO_WRONG_TAESD',
  'LLAMADART_QWEN_TURBO_LARGE',
];

const _nucleusComponentVariables = [
  'LLAMADART_NUCLEUS_LLM',
  'LLAMADART_NUCLEUS_VAE',
];

const _nucleusOptionalDecoderVariables = [
  'LLAMADART_NUCLEUS_MISMATCHED_DECODER',
  'LLAMADART_NUCLEUS_WRONG_VAE',
];

const _flux2KleinComponentVariables = [
  'LLAMADART_FLUX2_KLEIN_LLM',
  'LLAMADART_FLUX2_KLEIN_VAE',
  'LLAMADART_FLUX2_KLEIN_WRONG_LLM',
];

const _flux2KleinReferenceVariables = [
  'LLAMADART_FLUX2_KLEIN_LLM',
  'LLAMADART_FLUX2_KLEIN_VAE',
];

const _ernieOracleDir = 'LLAMADART_ERNIE_NATIVE_DIR';
const _kleinOracleDir = 'LLAMADART_FLUX2_KLEIN_REFERENCE_NATIVE_DIR';
const _kleinOracleBundle = 'LLAMADART_FLUX2_KLEIN_REFERENCE_BUNDLE';
const _ernieSkip1024 = 'LLAMADART_ERNIE_SKIP_1024';
const _kleinReferenceScenario = 'image-flux2-klein-reference-editing';
const _kleinTimingScenario = 'image-flux2-klein-reference-1024-timing';

List<String> _missingRecipeFiles(Map<String, String?> files) => [
  for (final MapEntry(key: name, value: path) in files.entries)
    if (path == null || path.trim().isEmpty || !File(path).existsSync()) name,
];

Map<String, String?> _recipeFilesInDirectory(
  Map<String, String> environment,
  String key,
  List<String> names,
) {
  final path = environment[key];
  return {
    for (final name in names)
      '$key/$name': path == null || path.trim().isEmpty
          ? null
          : p.join(path, name),
  };
}

const _flux2KleinOptionalVariables = [
  'LLAMADART_FLUX2_KLEIN_OTHER_LLM',
  'LLAMADART_FLUX2_KLEIN_WRONG_VAE',
  'LLAMADART_FLUX2_KLEIN_WRONG_TAESD',
  'LLAMADART_FLUX2_KLEIN_DECODER_ONLY',
  'LLAMADART_FLUX2_KLEIN_SMALL_DECODER',
];

/// Scenarios whose Dart tests run under `dart test -p chrome*`; those pages are
/// not served with COOP/COEP headers.
const Set<String> _dartWebE2eScenarios = {
  'decision-model-web-smoke',
  'web-lazy-grammar',
  'web-reranking',
  'web-sampler-controls',
  'web-caller-model-source',
  'web-tool-choice-grammar',
  'web-tool-result-image',
  'web-lfm3-audio-chat',
  'web-speech-task-cancel',
  'web-model-load-cancel',
  'web-multimodal-embeddings',
  'web-multimodal-embeddings-webgpu',
  'web-webgpu-generation',
  'web-bos-eos-prompt-tokens',
};

List<LocalE2eCommandStep> _webJsBackedStagingSteps(
  LocalE2eRunContext context,
  String script, {
  bool forwardOptions = true,
}) => [
  LocalE2eCommandStep(
    workingDirectory: context.projectRoot,
    executable: 'bash',
    arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
    environment: {
      'WEBGPU_BRIDGE_OUT_DIR':
          '${context.projectRoot}/build/web_js_backed_model_staging/bridge',
    },
    description: 'Fetch pinned WebGPU bridge assets',
  ),
  LocalE2eCommandStep(
    workingDirectory: context.projectRoot,
    executable: 'dart',
    arguments: const [
      'compile',
      'js',
      'test/e2e/webgpu/fixtures/js_backed_model_staging.dart',
      '-o',
      'build/web_js_backed_model_staging/js_backed_model_staging.js',
    ],
    description: 'Compile the public Dart GGUF load fixture',
  ),
  LocalE2eCommandStep(
    workingDirectory: context.projectRoot,
    executable: 'dart',
    arguments: [
      'tool/testing/serve_static_with_headers.dart',
      '--port',
      '${context.port}',
      '--directory',
      context.projectRoot,
      '--coep',
      'require-corp',
    ],
    description: 'Serve the model and bridge files',
    background: true,
    waitForPort: context.port,
  ),
  LocalE2eCommandStep(
    workingDirectory: context.projectRoot,
    executable: context.python,
    arguments: [
      script,
      'http://127.0.0.1:${context.port}',
      if (forwardOptions) ...[
        if (context.modelUrl case final url?) ...['--model-url', url],
        if (context.mmprojUrl case final url?) ...['--mmproj-url', url],
        if (context.webgpuRequested) '--gpu',
      ],
    ],
    description: 'Verify staging, generation and typed refusals',
  ),
];

List<LocalE2eScenario> buildLocalE2eScenarios({String? projectRoot}) {
  return [
    LocalE2eScenario(
      name: 'native-default-consumer-aot',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Explicit macOS/Windows default-hook consumer and distributed AOT qualification; native v0.8.0-2 is pipeline-only.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: context.python,
          arguments: [
            'test/fixtures/native_default_consumer_qualification/qualify.py',
            '--core-root',
            context.projectRoot,
            '--expected-core-sha',
            context.environment['LLAMADART_DEFAULT_AOT_EXPECTED_SHA'] ??
                '<LLAMADART_DEFAULT_AOT_EXPECTED_SHA>',
            '--expected-native-tag',
            context.environment['LLAMADART_DEFAULT_AOT_EXPECTED_NATIVE_TAG'] ??
                '<LLAMADART_DEFAULT_AOT_EXPECTED_NATIVE_TAG>',
            '--model',
            context.environment['LLAMADART_DEFAULT_AOT_MODEL_PATH'] ??
                '<LLAMADART_DEFAULT_AOT_MODEL_PATH>',
            '--output',
            context.environment['LLAMADART_DEFAULT_AOT_OUTPUT_ROOT'] ??
                '<LLAMADART_DEFAULT_AOT_OUTPUT_ROOT>',
          ],
          environment: const {'PYTHONDONTWRITEBYTECODE': '1'},
          description:
              'Run the maintained real consumer/provider/AOT driver; expected tag verifies the source pin and never overrides it.',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'ci-selection',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'CI trigger selection and aggregate workflow wiring contracts.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: Platform.isWindows ? 'python' : 'python3',
          arguments: const [
            '-m',
            'unittest',
            'discover',
            '-s',
            'test/ci',
            '-p',
            'test_*.py',
          ],
          description:
              'Git change inventory, dependency selection and aggregate behavior',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            'test/unit/tooling/ci_workflow_selection_test.dart',
          ],
          description: 'Actual workflow target, event and aggregate wiring',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'validation-harness',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Model-free validation runner, bundle and provider lifecycle checks.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        _prepareValidationPackage(context),
        LocalE2eCommandStep(
          workingDirectory:
              '${context.projectRoot}/packages/llamadart_validation',
          executable: 'dart',
          arguments: const ['test'],
          description: 'Shared suite regressions',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            'test/unit/tooling/validation_android_staged_model_test.dart',
            'test/unit/tooling/validation_ios_staged_model_test.dart',
            'test/unit/tooling/validation_remote_test.dart',
            'test/unit/tooling/validation_image_profile_test.dart',
            'test/unit/tooling/validation_embedding_profile_test.dart',
            'test/unit/tooling/validation_npu_test.dart',
          ],
          description:
              'Provider safety, bundle identity, image grading and NPU input checks',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: Platform.isWindows ? 'python' : 'python3',
          arguments: const [
            '-m',
            'unittest',
            'discover',
            '-s',
            'tool/testing/validation',
            '-p',
            'test_npu_apk.py',
          ],
          description: 'Embedded NPU model/library integrity checks',
        ),
      ],
    ),
    LocalE2eScenario(
      name: _tensorG6NpuScenario,
      group: LocalE2eScenarioGroup.androidDevice,
      description:
          'Print local Tensor G6 NPU instrumentation, sidecar and journal commands.',
      requiresDevice: true,
      stepsBuilder: _tensorG6NpuSteps,
    ),
    LocalE2eScenario(
      name: 'android-model-store-transfers',
      group: LocalE2eScenarioGroup.androidDevice,
      description:
          'Run the model store background transfer checks on an Android 14+ '
          'emulator or device.',
      requiresDevice: true,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'run',
            'tool/testing/model_store_android_e2e.dart',
            '--device',
            context.device == 'macos' ? '<adb-serial>' : context.device,
          ],
          description: 'Build a throwaway app, test transfers and Kotlin units',
        ),
      ],
    ),
    LocalE2eScenario(
      name: _androidHexagonScenario,
      group: LocalE2eScenarioGroup.androidDevice,
      description: 'Build the DDP llama.cpp Hexagon CPU/HTP0 and refusal test.',
      requiresDevice: false,
      stepsBuilder: _androidHexagonSteps,
    ),
    LocalE2eScenario(
      name: _studioGemma4TtftScenario,
      group: LocalE2eScenarioGroup.androidDevice,
      description:
          'Build the DDP Studio Gemma 4 CPU time-to-first-text benchmark.',
      requiresDevice: false,
      stepsBuilder: _studioGemma4TtftSteps,
    ),
    LocalE2eScenario(
      name: 'root-template-e2e',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description: 'Run local-only upstream/template parity E2E tests.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/template/llama_cpp_chat_tests_e2e_test.dart',
          ],
          description: 'Upstream llama.cpp chat tests (builds the validator)',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const [
            'tool/testing/build_llama_cpp_runtime_gbnf_validator.sh',
          ],
          description: 'GBNF validator for the shipped llama.cpp runtime',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/template/specialized_tool_grammar_validation_e2e_test.dart',
          ],
          environment: {
            'LLAMA_CPP_GBNF_VALIDATOR':
                '${Platform.environment['LLAMA_CPP_RUNTIME_BUILD_DIR'] ?? '${context.projectRoot}/.dart_tool/llama_cpp_runtime_build'}'
                '/bin/test-gbnf-validator',
          },
          description: 'Compiled tool-grammar acceptance',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/template/lfm2_quoted_tool_delimiter_e2e_test.dart',
          ],
          description: 'LFM2 quoted delimiter with existing affected weights',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/template/lfm2_schema_qualification_e2e_test.dart',
          ],
          description: 'LFM2 schema parsing with existing affected weights',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/template/lfm3_deferred_tools_e2e_test.dart',
          ],
          description: 'LFM3 deferred tools with existing affected weights',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/template/qwen_xml_none_tools_e2e_test.dart',
          ],
          description: 'LFM3 tools under ToolChoice.none with existing weights',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'qwen35-multimodal-macos-repro',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run the macOS-only Qwen3.5 multimodal native repro harness.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/tooling/qwen35_multimodal_macos_repro_e2e_test.dart',
          ],
          description: 'Qwen3.5 multimodal macOS repro E2E',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'rpc-offload-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description: 'Verify single and split llama.cpp RPC offload on loopback.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final buildDir = p.absolute(
          context.projectRoot,
          context.environment['LLAMADART_RPC_BUILD_DIR'] ??
              '.dart_tool/rpc-smoke',
        );
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'bash',
            arguments: [
              'tool/testing/build_llama_cpp_rpc_smoke.sh',
              context.environment['LLAMADART_LLAMA_CPP_SRC'] ?? '',
              buildDir,
            ],
            description: 'Build the pinned RPC module and CPU worker',
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: const [
              'test',
              '-p',
              'vm',
              '--reporter',
              'expanded',
              '--run-skipped',
              '-t',
              'local-only',
              'test/e2e/backends/llama_cpp_rpc_e2e_test.dart',
            ],
            environment: {
              'LLAMADART_RPC_BUILD_DIR': buildDir,
              if (context.modelPath != null)
                'LLAMADART_RPC_MODEL': context.modelPath!,
            },
            isolateSystemTemp: true,
            description: 'Verify worker traffic and greedy output parity',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'gguf-stop-sequences',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description: 'Verify public GGUF caller stop suppression and recovery.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '--run-skipped',
            'test/e2e/backends/gguf_stop_sequences_e2e_test.dart',
          ],
          environment: {
            if (context.modelPath != null)
              'GGUF_STOP_MODEL': context.modelPath!,
            if (context.backendProvided) 'GGUF_STOP_BACKEND': context.backend,
          },
          description: 'GGUF public stop-sequence regression',
        ),
      ],
    ),
    for (final media in ['image', 'audio'])
      LocalE2eScenario(
        name: 'tool-result-$media-smoke',
        group: LocalE2eScenarioGroup.dartLocalOnly,
        description:
            'Qualify $media tool results on a real GGUF and projector '
            'through native llama.cpp.',
        requiresDevice: false,
        stepsBuilder: (context) => [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'test',
              '-p',
              'vm',
              '--run-skipped',
              '-t',
              'local-only',
              if (media == 'audio')
                'test/e2e/backends/tool_result_audio_e2e_test.dart'
              else
                'test/e2e/backends/tool_result_media_e2e_test.dart',
            ],
            environment: {
              'LLAMADART_TOOL_MEDIA_MODEL': context.modelPath!,
              'LLAMADART_TOOL_MEDIA_MMPROJ': context.mmprojPath!,
              if (context.backendProvided)
                'LLAMADART_TOOL_MEDIA_BACKEND': context.backend,
              'LLAMADART_TOOL_MEDIA_CHAT_TEMPLATE':
                  ?context.environment['LLAMADART_TOOL_MEDIA_CHAT_TEMPLATE'],
            },
            description: 'Tool-result $media E2E',
          ),
        ],
      ),
    LocalE2eScenario(
      name: 'native-prompt-cancel',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Cancel native GGUF generations during a ~1,600-token prompt and '
          'report cancel latency.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-p',
            'vm',
            '-j',
            '1',
            '-t',
            'local-only',
            'test/e2e/backends/prompt_cancel_e2e_test.dart',
          ],
          environment: {
            'PROMPT_CANCEL_MODEL': context.modelPath!,
            'PROMPT_CANCEL_BACKEND': context.backend,
          },
          description: 'Native prompt-evaluation cancel',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'native-parallel-generation',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run ModelParams.maxParallelGenerations on a real GGUF chat model: '
          'concurrent completions, cancel isolation, the overflow refusal and '
          'co-batched throughput.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-p',
            'vm',
            '-j',
            '1',
            '-t',
            'local-only',
            'test/e2e/backends/llama_cpp_parallel_generation_e2e_test.dart',
          ],
          environment: {
            'PARALLEL_GENERATION_MODEL': context.modelPath!,
            'PARALLEL_GENERATION_BACKEND': context.backend,
          },
          description: 'Native parallel generation',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'native-exit-teardown',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Check macOS Metal exit teardown and Linux cooperative worker '
          'shutdown before C exit, including three parallel generations, '
          'plus raw Linux hardware GPU exit on supporting runtimes.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-p',
            'vm',
            '-j',
            '1',
            '-t',
            'local-only',
            'test/e2e/backends/llama_cpp_exit_teardown_e2e_test.dart',
          ],
          environment: {
            'EXIT_TEARDOWN_MODEL': context.modelPath!,
            if (Platform.isLinux) 'EXIT_TEARDOWN_BACKEND': context.backend,
          },
          description: 'Native exit teardown',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'gguf-chat-features-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run real GGUF chat, thinking-budget/suppression, tool-call, and optional image path/bytes smoke.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final arguments = <String>['run', 'tool/gguf_chat_features_smoke.dart'];
        if (context.modelPath != null) {
          arguments.add(context.modelPath!);
          arguments.add(context.backend);
          if (context.mmprojPath != null) {
            arguments.add(context.mmprojPath!);
          }
          if (context.imagePath != null) {
            arguments.add(context.imagePath!);
          }
        }
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: arguments,
            environment: const {
              'GGUF_AUDIO_PATH': '',
              'GGUF_AUDIO_EXPECTED_TEXT': '',
            },
            description: 'GGUF chat feature smoke',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'gguf-audio-chat-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run exact-answer byte-backed audio chat through native llama.cpp.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'run',
            'tool/gguf_chat_features_smoke.dart',
            context.modelPath!,
            context.backend,
            context.mmprojPath!,
          ],
          environment: {
            'GGUF_AUDIO_PATH': context.audioPath!,
            'GGUF_AUDIO_EXPECTED_TEXT': context.expect,
          },
          description: 'GGUF exact-answer audio chat smoke',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'desktop-video-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description: 'Gemma 4 video file and byte parity on desktop llama.cpp.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/llama_cpp/desktop_video_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_VIDEO_MODEL': context.modelPath!,
            'LLAMADART_VIDEO_PROJECTOR': context.mmprojPath!,
          },
          description: 'Generate a local clip and compare native video inputs',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'validation-multimodal-chat',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description: 'Locked Gemma 4 CPU image/audio chat and projector refusal.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final root = context.projectRoot;
        final validation = '$root/.dart_tool/validation';
        final run =
            '$validation/runs/multimodal-chat-${DateTime.now().microsecondsSinceEpoch}';
        final bundle = '$run/desktop';
        return [
          LocalE2eCommandStep(
            workingDirectory: root,
            executable: 'dart',
            arguments: [
              'run',
              'tool/testing/validation.dart',
              'build',
              '--target',
              'desktop',
              '--profile',
              'multimodal-chat-gemma4-cpu',
              '--out',
              bundle,
            ],
            description:
                'Build the portable validation runner with runtime inventory',
          ),
          LocalE2eCommandStep(
            workingDirectory: root,
            executable:
                '$bundle/bin/llamadart-validate${Platform.isWindows ? '.exe' : ''}',
            // Dart's JIT launcher supplies its own native asset search path.
            environment: const {'LD_LIBRARY_PATH': ''},
            arguments: [
              '--profile',
              'multimodal-chat-gemma4-cpu',
              '--cache',
              '$validation/model-cache',
              '--out',
              '$run/evidence',
              if (context.modelPath != null) ...['--model', context.modelPath!],
              if (context.mmprojPath != null) ...[
                '--projector',
                context.mmprojPath!,
              ],
            ],
            description:
                'Run the native CPU pack with verified model and media inputs',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'validation-voice-round-trip',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description: 'Locked file STT -> Gemma 4 CPU -> TTS WAV round trip.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        _prepareValidationPackage(context),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'run',
            'tool/testing/validation.dart',
            'voice',
            '--out',
            '${context.projectRoot}/.dart_tool/validation/runs/voice-${DateTime.now().microsecondsSinceEpoch}',
            if (context.modelPath != null) ...[
              '--chat-model',
              context.modelPath!,
            ],
          ],
          description:
              'Voice pipeline; physical microphone/playback remains separate.',
        ),
      ],
    ),
    for (final pack in [
      'stt',
      'voxtral-stt',
      'granite-speech-stt',
      'nemotron-omni-stt',
      'tts',
      'litert-asr',
    ])
      LocalE2eScenario(
        name: 'validation-speech-$pack',
        group: LocalE2eScenarioGroup.dartLocalOnly,
        description:
            'Locked GGUF $pack pack with lifecycle and speech metrics.',
        requiresDevice: false,
        stepsBuilder: (context) => [
          _prepareValidationPackage(context),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'run',
              'tool/testing/validation.dart',
              'speech',
              '--pack',
              pack,
              '--backend',
              pack == 'nemotron-omni-stt' ? 'metal' : 'cpu',
              '--out',
              '${context.projectRoot}/.dart_tool/validation/runs/$pack-${DateTime.now().microsecondsSinceEpoch}',
              if (context.modelPath != null) ...['--model', context.modelPath!],
              if (pack == 'litert-asr' && context.tokenizerPath != null) ...[
                '--tokenizer',
                context.tokenizerPath!,
              ],
              if (pack != 'litert-asr' && context.mmprojPath != null) ...[
                '--projector',
                context.mmprojPath!,
              ],
            ],
            description:
                'Run $pack with verified model/projector inputs; no cloud resources.',
          ),
        ],
      ),
    LocalE2eScenario(
      name: 'speech-to-text-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run native Qwen3-ASR transcription, cancellation and recovery '
          'with the default LibriSpeech clip or a paired audio/transcript override.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/speech_to_text_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_STT_MODEL_PATH': context.modelPath!,
            'LLAMADART_STT_MMPROJ_PATH': context.mmprojPath!,
            'LLAMADART_STT_AUDIO_PATH':
                context.audioPath ?? defaultSpeechToTextSmokeAudioPath,
            'LLAMADART_STT_EXPECTED_TEXT': context.expectProvided
                ? context.expect
                : defaultSpeechToTextSmokeExpectedText,
          },
          description: 'Typed speech-to-text real-model smoke',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'speech-to-text-stream-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run typed native llama.cpp live PCM streaming ASR (Voxtral Realtime, '
          'LFM3-Audio, Qwen3 refusal, 300s bounds in fresh processes per leg; '
          'set LLAMADART_STT_STREAM_VOXTRAL_MODEL_PATH / _MMPROJ_PATH, '
          'LLAMADART_STT_STREAM_LFM3_MODEL_PATH / _MMPROJ_PATH, '
          'LLAMADART_STT_STREAM_QWEN_MODEL_PATH / _MMPROJ_PATH, optional '
          'LLAMADART_STT_STREAM_AUDIO_PATH, LLAMADART_STT_LIVE_PACED=1, and '
          'LLAMADART_STT_STREAM_QUALIFY=1 with --backend cpu|cuda).',
      requiresDevice: false,
      stepsBuilder: (context) {
        final qualify =
            context.environment['LLAMADART_STT_STREAM_QUALIFY'] == '1';
        final runPaced =
            qualify || context.environment['LLAMADART_STT_LIVE_PACED'] == '1';
        final receiptDir = context
            .environment['LLAMADART_STT_STREAM_RECEIPT_DIR']
            ?.trim();
        final resolvedReceiptDir = (receiptDir != null && receiptDir.isNotEmpty)
            ? receiptDir
            : '${context.projectRoot}/build/speech-to-text-stream-smoke';
        final forwardedEnv = <String, String>{
          for (final key in const [
            'LLAMADART_STT_LIVE_PACED',
            'LLAMADART_STT_STREAM_QUALIFY',
            'LLAMADART_STT_STREAM_COLLECT_BASELINE',
            'LLAMADART_STT_STREAM_VOXTRAL_MODEL_PATH',
            'LLAMADART_STT_STREAM_VOXTRAL_MMPROJ_PATH',
            'LLAMADART_STT_STREAM_LFM3_MODEL_PATH',
            'LLAMADART_STT_STREAM_LFM3_MMPROJ_PATH',
            'LLAMADART_STT_STREAM_QWEN_MODEL_PATH',
            'LLAMADART_STT_STREAM_QWEN_MMPROJ_PATH',
            'LLAMADART_STT_STREAM_AUDIO_PATH',
            'LLAMADART_STT_MODEL_PATH',
            'LLAMADART_STT_MMPROJ_PATH',
          ])
            if (context.environment[key] != null)
              key: context.environment[key]!,
          'LLAMADART_STT_STREAM_BACKEND': context.backend,
          'LLAMADART_STT_STREAM_RECEIPT_DIR': resolvedReceiptDir,
        };

        LocalE2eCommandStep legStep(String nameFilter, String description) {
          return LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'test',
              '--run-skipped',
              '-t',
              'local-only',
              'test/e2e/backends/speech_to_text_stream_e2e_test.dart',
              '--name',
              nameFilter,
            ],
            environment: forwardedEnv,
            description: description,
          );
        }

        return [
          if (qualify)
            LocalE2eCommandStep(
              workingDirectory: context.projectRoot,
              executable: 'dart',
              arguments: const [
                'run',
                'tool/testing/verify_speech_stream_qualification.dart',
                '--preflight',
              ],
              environment: forwardedEnv,
              description:
                  'Preflight all 6 speech-stream model/projector paths and WAV digest',
            ),
          legStep(
            'Voxtral Realtime short parity',
            'Voxtral Realtime short parity, truncation, paused consumer and cancel/reuse',
          ),
          legStep(
            'Voxtral Realtime 300s fast-producer',
            'Voxtral Realtime 300s fast-producer memory and throughput',
          ),
          if (runPaced)
            legStep(
              'Voxtral Realtime 300s live-paced',
              'Voxtral Realtime 300s live-paced memory and throughput',
            ),
          legStep(
            'LFM3-Audio 2048 floor',
            'LFM3-Audio 2048 floor restart, chunking parity and cancel/reuse',
          ),
          legStep(
            'LFM3-Audio 300s fast-producer',
            'LFM3-Audio 300s fast-producer memory and throughput',
          ),
          if (runPaced)
            legStep(
              'LFM3-Audio 300s live-paced',
              'LFM3-Audio 300s live-paced memory and throughput',
            ),
          legStep(
            'Qwen3-ASR projector refuses',
            'Qwen3-ASR projector refusal on LlamaCppLiveAsrAdapter',
          ),
          if (qualify)
            LocalE2eCommandStep(
              workingDirectory: context.projectRoot,
              executable: 'dart',
              arguments: [
                'run',
                'tool/testing/verify_speech_stream_qualification.dart',
                '--evaluate',
                '--receipt-dir',
                resolvedReceiptDir,
                '--backend',
                context.backend,
              ],
              environment: forwardedEnv,
              description:
                  'Evaluate speech-stream qualification receipts and memory ceilings',
            ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'speech-to-text-windowed-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run opt-in Qwen3-ASR windowed live PCM E2E (44s repetition, '
          'boundaries, LibriSpeech WER, quiet noise/speech, 300s sustained run; set '
          'LLAMADART_STT_STREAM_QWEN_MODEL_PATH / _MMPROJ_PATH).',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/qwen_windowed_asr_e2e_test.dart',
          ],
          environment: {
            for (final key in const [
              'LLAMADART_STT_LIVE_PACED',
              'LLAMADART_STT_STREAM_QWEN_MODEL_PATH',
              'LLAMADART_STT_STREAM_QWEN_MMPROJ_PATH',
              'LLAMADART_STT_STREAM_AUDIO_PATH',
              'LLAMADART_STT_WINDOWED_SECOND_AUDIO_PATH',
              'LLAMADART_STT_MODEL_PATH',
              'LLAMADART_STT_MMPROJ_PATH',
            ])
              if (Platform.environment[key] != null)
                key: Platform.environment[key]!,
          },
          description: 'Opt-in Qwen3-ASR windowed live PCM E2E',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'macos-mic-asr',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Classify one macOS microphone/model pair or replay a paced fixture.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: [
            'run',
            'bin/llamadart_macos_mic_asr.dart',
            '--profile',
            context.modelPreset,
            '--model',
            _projectPath(context.projectRoot, context.modelPath!),
            '--mmproj',
            _projectPath(context.projectRoot, context.mmprojPath!),
            if (context.audioPath case final audioPath?) ...[
              '--audio',
              _projectPath(context.projectRoot, audioPath),
              '--expect',
              context.expect,
            ],
          ],
          environment: {
            'LLAMADART_MIC_RECEIPT_DIR':
                '${context.projectRoot}/build/macos-mic-asr',
          },
          inheritStdio: context.audioPath == null,
          description: 'macOS live ASR finish, cancel and restart',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-asr-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run the public dedicated LiteRT-LM speech engine against a known PCM16 fixture.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'run',
            'tool/litert_lm_asr_smoke.dart',
            context.modelPath!,
            context.tokenizerPath!,
            context.audioPath!,
            context.modelPreset,
            context.expect,
          ],
          description: 'Public LiteRT-LM speech engine real-model smoke',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-asr-preservation',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Preserve hash-bound Whisper Tiny CPU transcription, silence, cancellation and reuse through the public engine.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/litert_lm_asr_preservation_e2e_test.dart',
          ],
          environment: {
            'LITERT_LM_ASR_MODEL': context.modelPath!,
            'LITERT_LM_ASR_TOKENIZER': context.tokenizerPath!,
            'LITERT_LM_ASR_AUDIO': context.audioPath!,
          },
          description: 'Public CPU ASR preservation with fixed fixture hashes',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'text-to-speech-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run typed native Qwen3-TTS synthesis and write a playable WAV.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/text_to_speech_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_TTS_MODEL_PATH': context.modelPath!,
            'LLAMADART_TTS_MMPROJ_PATH': context.mmprojPath!,
            'LLAMADART_TTS_OUTPUT_PATH':
                '${context.projectRoot}/build/text-to-speech-smoke.wav',
          },
          description: 'Typed text-to-speech real-model smoke',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'text-to-speech-models-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run typed native LFM3-Audio, Soprano, Chatterbox, Pocket TTS, '
          'Gradium Phonon, Kokoro and VoxCPM2 synthesis with voices, speaker '
          'references, languages, refusals, seed repeats and an ASR round trip '
          'for each model whose '
          'LLAMADART_TTS_<MODEL>_MODEL_PATH and _MMPROJ_PATH are set.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/text_to_speech_models_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_TTS_OUTPUT_DIR':
                '${context.projectRoot}/build/text-to-speech-models',
          },
          description: 'Typed text-to-speech model family smoke',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-generation-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run experimental ImageGenerationEngine on SDXS through the opt-in '
          'stable_diffusion runtime, including CPU/automatic-device '
          'conditioning-cache parity, hits, eviction, cancellation/reuse and '
          'reload; SD-Turbo with and without VAE tiling when '
          'LLAMADART_SD_TURBO_MODEL is set, SDXL-Lightning when '
          'LLAMADART_SDXL_LIGHTNING_MODEL is set, and SDXS from its pinned '
          'Hugging Face file when LLAMADART_IMAGE_HF_CACHE '
          'names a model cache directory, and a split model from files in '
          'any order when LLAMADART_IMAGE_SPLIT_MODEL lists them.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_generation_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_SDXS_MODEL': context.modelPath!,
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-generation-smoke',
          },
          description: 'Image generation real-model smoke',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-sampling-selectors',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description: 'Compare native image selectors with the pinned sd-cli.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '-j',
            '1',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_sampling_selectors_e2e_test.dart',
          ],
          environment: {'LLAMADART_IMAGE_SELECTOR_MODEL': context.modelPath!},
          description: 'Image sampler and scheduler RGB parity',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-custom-sigmas',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare native custom sigma schedules with the pinned sd-cli.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '-j',
            '1',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_custom_sigmas_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_IMAGE_CUSTOM_SIGMAS_MODEL': context.modelPath!,
            'LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI':
                ?context.environment['LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI'],
          },
          description: 'Image custom sigma RGB parity',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-sampling-previews',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Check RGB sampling previews, cancellation and same-seed final '
          'image parity on SDXS and SD Turbo over CPU and Metal or Vulkan.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '-j',
            '1',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_sampling_previews_e2e_test.dart',
          ],
          environment: {'LLAMADART_SDXS_MODEL': context.modelPath!},
          description: 'Sampling preview parity and cancellation',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-container-formats',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare complete byte-equivalent SD-Turbo checkpoint containers '
          'through automatic/explicit public roles against direct-C CPU RGB; '
          '--model-path names the hashed local model-set manifest and '
          'LLAMADART_IMAGE_CONTAINER_REFERENCES names independent PPM files.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_generation_e2e_test.dart',
            '--name',
            r'^checkpoint containers preserve CPU pixels$',
          ],
          environment: {
            'LLAMADART_IMAGE_CONTAINER_SET': context.modelPath!,
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-container-formats',
          },
          description: 'Complete image checkpoint container parity on CPU',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-original-containers',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run the six hash-bound original SD24 native/public diagnostic cases '
          'with external TAESD, cache4 and diffusion flash attention; '
          '--model-path is the independently admitted local plan.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: context.python,
          arguments: [
            'packages/llamadart_validation/native/sd_original_mode/run.py',
            '--plan',
            context.modelPath!,
            '--out',
            '${context.projectRoot}/build/image-original-containers',
            '--execute',
          ],
          description:
              'Bounded original-mode diagnostic, not release qualification',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-seamless-textures',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify the bounded SDXS 512-square circular texture recipe: '
          'CPU and actual Metal, X/Y seam quality, repeat PNGs, off-after-on, '
          'cancellation/reuse and optional exact native-reference pixels.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_seamless_textures_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_SDXS_MODEL': context.modelPath!,
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-seamless-textures',
          },
          description: 'SDXS circular axes and decoder quality qualification',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-local-checkpoint-sets',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify the bounded complete SD-Turbo F16/F32 local index/directory recipe on macOS CPU, owned snapshots, aggregate accounting, cache reuse, source-removal lifetime, cancellation and reference parity.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/split_local_checkpoint.dart',
            context.modelPath!,
            '${context.projectRoot}/build/local-image-set-fixture',
          ],
          description:
              'Build the owned, content-verified two-shard qualification fixture',
        ),
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/local_image_set_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_LOCAL_SET_FIXTURES':
                '${context.projectRoot}/build/local-image-set-fixture',
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/local-image-sets',
          },
          description:
              'Public complete-checkpoint directory/index qualification',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-local-diffusers',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify local SDXS 512-DS and SD 1.5 directories against direct-C '
          'and single-file controls on macOS arm64, Linux x64 and Windows x64.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        if (Platform.isLinux || Platform.isWindows)
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: const [
              'test',
              '-p',
              'vm',
              '-j',
              '1',
              'test/unit/platform/io/local_diffusers_io_test.dart',
              'test/integration/image_model_formats_test.dart',
            ],
            description:
                'Filesystem confinement and pre-load identity rechecks',
          ),
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/local_diffusers_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_DIFFUSERS_MODELS': context.modelPath!,
            'LLAMADART_DIFFUSERS_BACKEND': context.backend,
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-local-diffusers',
          },
          description:
              'Public Diffusers directory and single-file pixel comparisons',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-local-diffusers-sd2',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare SD 2.x epsilon and v-prediction Diffusers directories with direct C on macOS arm64, Linux x64 and Windows x64.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            '-r',
            'expanded',
            'test/local_diffusers_sd2_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_DIFFUSERS_MODELS': context.modelPath!,
            'LLAMADART_DIFFUSERS_BACKEND': context.backend,
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-local-diffusers-sd2',
          },
          description:
              'Public SD 2.x Diffusers directory and direct-C RGB comparisons',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-local-diffusers-sdxl',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare the Animagine XL 3.1 Diffusers directory with direct C on macOS arm64, Linux x64 and Windows x64.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            '-r',
            'expanded',
            'test/local_diffusers_sdxl_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_DIFFUSERS_MODELS': context.modelPath!,
            'LLAMADART_DIFFUSERS_BACKEND': context.backend,
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-local-diffusers-sdxl',
          },
          description:
              'Public SDXL Diffusers directory and direct-C RGB comparison',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-local-diffusers-fp16',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare fp16 and mixed Diffusers directories with direct C on macOS arm64 CPU/Metal and Linux/Windows x64 CPU/Vulkan.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            '-r',
            'expanded',
            'test/local_diffusers_fp16_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_DIFFUSERS_MODELS': context.modelPath!,
            'LLAMADART_DIFFUSERS_BACKEND': context.backend,
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-local-diffusers-fp16',
          },
          description:
              'Public fp16 Diffusers directory and direct-C RGB comparison',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-editing',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify full-VAE SD 1.5 or SD-Turbo image editing on macOS CPU and '
          'Metal, and Windows x64 and Linux x64 CPU and Vulkan.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            '-r',
            'expanded',
            'test/image_editing_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_IMAGE_EDITING_MODEL': context.modelPath!,
            'LLAMADART_IMAGE_EDITING_BACKEND': context.backend,
            'LLAMADART_IMAGE_EDITING_CLI':
                ?context.environment['LLAMADART_IMAGE_EDITING_CLI'],
            'LLAMADART_IMAGE_OUTPUT_DIR':
                context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                '${context.projectRoot}/build/image-editing',
          },
          inheritStdio: true,
          description:
              'Bounded image-editing qualification with optional sd-cli parity',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-upscaling',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify ESRGAN and PixelShuffle MoSR upscaling against sd-cli '
          'on macOS arm64 CPU/Metal and Linux or Windows x64 CPU/Vulkan.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            '-r',
            'expanded',
            'test/image_upscaling_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_UPSCALE_MODEL': context.modelPath!,
            'LLAMADART_UPSCALE_FAMILY':
                ?context.environment['LLAMADART_UPSCALE_FAMILY'],
            'LLAMADART_UPSCALE_ESRGAN':
                ?context.environment['LLAMADART_UPSCALE_ESRGAN'],
            'LLAMADART_UPSCALE_BACKEND': context.backend,
            'LLAMADART_UPSCALE_CLI':
                ?context.environment['LLAMADART_UPSCALE_CLI'],
            'LLAMADART_UPSCALE_LARGE_MODEL':
                ?context.environment['LLAMADART_UPSCALE_LARGE_MODEL'],
            'LLAMADART_UPSCALE_MOSR':
                ?context.environment['LLAMADART_UPSCALE_MOSR'],
            'LLAMADART_UPSCALE_TRUNCATED':
                ?context.environment['LLAMADART_UPSCALE_TRUNCATED'],
            'LLAMADART_UPSCALE_CRC_ERROR':
                ?context.environment['LLAMADART_UPSCALE_CRC_ERROR'],
            'LLAMADART_UPSCALE_OUTPUT':
                context.environment['LLAMADART_UPSCALE_OUTPUT'] ??
                '${context.projectRoot}/build/image-upscaling',
          },
          inheritStdio: true,
          description: 'Upscaling parity, cancellation and exit',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-controlnet',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify an SD 1.x checkpoint plus original-layout SD 1.x ControlNet '
          'on macOS CPU: control image and strength effects, strength-0 and '
          'reset equivalence, direct-C parity, cancellation and reload; '
          'LLAMADART_SD15_CONTROLNET names the ControlNet.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_controlnet_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_SD15_MODEL': context.modelPath!,
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-controlnet',
          },
          description: 'Bounded SD 1.x ControlNet CPU qualification',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-controlnet-sdxl-union',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify six-type SDXL ControlNet Union on macOS arm64: Canny, '
          'wrong-type control, sd-cli parity, cancellation, reload and Metal exit.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            '-j',
            '1',
            '-r',
            'expanded',
            'test/image_controlnet_union_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_SDXL_MODEL': context.modelPath!,
            'LLAMADART_SDXL_CONTROLNET_UNION':
                context.environment['LLAMADART_SDXL_CONTROLNET_UNION']!,
            'LLAMADART_CONTROLNET_UNION_CLI':
                context.environment['LLAMADART_CONTROLNET_UNION_CLI']!,
            'LLAMADART_CONTROLNET_UNION_BACKEND': context.backend,
            'LLAMADART_CONTROLNET_UNION_CANNY_ONLY':
                ?context.environment['LLAMADART_CONTROLNET_UNION_CANNY_ONLY'],
            'LLAMADART_CONTROLNET_UNION_OUTPUT':
                context.environment['LLAMADART_CONTROLNET_UNION_OUTPUT'] ??
                '${context.projectRoot}/build/image-controlnet-sdxl-union',
          },
          inheritStdio: true,
          description: 'SDXL ControlNet Union RGB parity, lifecycle and exit',
        ),
      ],
    ),
    for (final plus in [false, true])
      LocalE2eScenario(
        name: plus ? 'image-ip-adapter-plus' : 'image-ip-adapter',
        group: LocalE2eScenarioGroup.dartLocalOnly,
        description:
            'Exercise ${plus ? 'Plus' : 'classic'} SD 1.5 IP-Adapter on '
            'macOS arm64 CPU or Metal, or Linux x64 and Windows x64 CPU or Vulkan. '
            'Set LLAMADART_SD15_IP_ADAPTER, LLAMADART_SD15_CLIP_VISION, '
            '${plus ? 'LLAMADART_SD15_IP_ADAPTER_PLUS, ' : ''}'
            'and LLAMADART_IP_ADAPTER_NATIVE_RGB for direct C parity.',
        requiresDevice: false,
        stepsBuilder: (context) => [
          LocalE2eCommandStep(
            workingDirectory: '${context.projectRoot}/example/basic_app',
            executable: 'dart',
            arguments: const [
              'test',
              '--configuration',
              'test/image_generation_smoke.yaml',
              '-t',
              'local-only',
              'test/image_ip_adapter_e2e_test.dart',
            ],
            environment: {
              'LLAMADART_SD15_MODEL': File(context.modelPath!).absolute.path,
              for (final key in _ipAdapterFileVariables(plus))
                key: File(context.environment[key]!).absolute.path,
              'LLAMADART_IP_ADAPTER_DEVICE': context.backend,
              'LLAMADART_IP_ADAPTER_VARIANT': plus ? 'plus' : 'classic',
            },
            inheritStdio: true,
            description: 'Bounded SD 1.5 IP-Adapter qualification',
          ),
        ],
      ),
    LocalE2eScenario(
      name: 'image-lora',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify LoRA adapters with an SD 1.x full-VAE checkpoint on macOS '
          'arm64 CPU/Metal and Linux or Windows x64 CPU/Vulkan: effect, scale, '
          'reset, cancellation, reload, optional sd-cli parity and active exit '
          'on Linux Vulkan and Windows. '
          'Set LLAMADART_SD15_LORA, LLAMADART_LORA_DEVICE (cpu, gpu, auto) '
          'and optionally LLAMADART_LORA_CLI.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_lora_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_SD15_MODEL': context.modelPath!,
            'LLAMADART_SD15_LORA': context.environment['LLAMADART_SD15_LORA']!,
            'LLAMADART_LORA_DEVICE':
                ?context.environment['LLAMADART_LORA_DEVICE'],
            'LLAMADART_LORA_CLI': ?context.environment['LLAMADART_LORA_CLI'],
            'LLAMADART_IMAGE_OUTPUT_DIR':
                context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                '${context.projectRoot}/build/image-lora',
          },
          inheritStdio: true,
          description: 'Bounded SD 1.x LoRA desktop qualification',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-hires-fix',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify the bounded two-pass hires fix with an SD 1.x or SD 2.x '
          'full-VAE checkpoint on macOS CPU or Metal: final size, direct-C '
          'parity, one-pass reset, composition, second-pass cancellation and '
          'reload; LLAMADART_HIRES_RECIPE (sd15, turbo) and '
          'LLAMADART_HIRES_DEVICE (cpu, gpu) pick the recipe and device.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_hires_fix_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_HIRES_MODEL': context.modelPath!,
            'LLAMADART_HIRES_RECIPE':
                context.environment['LLAMADART_HIRES_RECIPE'] ?? 'sd15',
            'LLAMADART_HIRES_DEVICE':
                context.environment['LLAMADART_HIRES_DEVICE'] ?? 'cpu',
            'LLAMADART_IMAGE_OUTPUT_DIR':
                '${context.projectRoot}/build/image-hires-fix',
          },
          description: 'Bounded hires-fix qualification',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-chroma',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify Chroma1-HD Q4_K_M text-to-image on macOS arm64 Metal. '
          '--model-path is the transformer. See doc/image_chroma.md for '
          'the pinned files and negative probes.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '--reporter',
            'expanded',
            '-t',
            'local-only',
            'test/image_chroma_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_CHROMA_DIFFUSION': context.modelPath!,
            'LLAMADART_CHROMA_DEVICE':
                context.environment['LLAMADART_CHROMA_DEVICE']!,
            for (final name in _chromaComponentVariables)
              name: context.environment[name]!,
            for (final name in _chromaOptionalVariables)
              name: ?context.environment[name],
            'LLAMADART_IMAGE_OUTPUT_DIR':
                context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                '${context.projectRoot}/build/image-chroma',
          },
          description: 'Chroma1-HD text-to-image qualification',
          inheritStdio: true,
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-pixart',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify PixArt-Sigma XL 2 1024-MS text-to-image on macOS arm64 Metal. '
          '--model-path is the transformer. See doc/image_pixart.md for '
          'the pinned files and negative probes.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '--reporter',
            'expanded',
            '-t',
            'local-only',
            'test/image_pixart_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_PIXART_DIFFUSION': context.modelPath!,
            'LLAMADART_PIXART_DEVICE':
                context.environment['LLAMADART_PIXART_DEVICE']!,
            for (final name in _pixArtComponentVariables)
              name: context.environment[name]!,
            for (final name in _pixArtOptionalVariables)
              name: ?context.environment[name],
            'LLAMADART_IMAGE_OUTPUT_DIR':
                context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                '${context.projectRoot}/build/image-pixart',
          },
          description: 'PixArt-Sigma text-to-image qualification',
          inheritStdio: true,
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-ernie',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Check ERNIE-Image-Turbo Q4_K_M text-to-image with --backend metal|vulkan. '
          '--model-path is the transformer. See doc/image_ernie.md for the '
          'pinned files and negative probes.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '--reporter',
            'expanded',
            '-t',
            'local-only',
            'test/image_ernie_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_ERNIE_DIFFUSION': File(context.modelPath!).absolute.path,
            'LLAMADART_ERNIE_DEVICE': context.backendProvided
                ? context.backend
                : 'metal',
            for (final name in _ernieComponentVariables)
              name: File(context.environment[name]!).absolute.path,
            for (final name in _ernieOptionalVariables)
              if (context.environment[name] case final path?)
                name: File(path).absolute.path,
            if (context.backend == 'vulkan') ...{
              _ernieOracleDir: Directory(
                context.environment[_ernieOracleDir]!,
              ).absolute.path,
              _ernieSkip1024: context.environment[_ernieSkip1024] ?? '0',
            },
            'LLAMADART_IMAGE_OUTPUT_DIR': Directory(
              context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                  '${context.projectRoot}/build/image-ernie',
            ).absolute.path,
          },
          description: 'ERNIE-Image-Turbo text-to-image qualification',
          inheritStdio: true,
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-qwen-turbo',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify Qwen Image 2.1 Turbo Q8_0 text-to-image on macOS arm64 Metal. '
          '--model-path is the checkpoint. See doc/image_qwen_turbo.md for the '
          'pinned files and negative probes.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '--reporter',
            'expanded',
            '-t',
            'local-only',
            'test/image_qwen_turbo_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_QWEN_TURBO_DIFFUSION': context.modelPath!,
            'LLAMADART_QWEN_TURBO_DEVICE':
                context.environment['LLAMADART_QWEN_TURBO_DEVICE']!,
            for (final name in _qwenTurboComponentVariables)
              name: context.environment[name]!,
            for (final name in _qwenTurboOptionalVariables)
              name: ?context.environment[name],
            'LLAMADART_IMAGE_OUTPUT_DIR':
                context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                '${context.projectRoot}/build/image-qwen-turbo',
          },
          description: 'Qwen Image 2.1 Turbo text-to-image qualification',
          inheritStdio: true,
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-nucleus',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify Nucleus-Image text-to-image, cancellation, reload and '
          'split-weight refusals on macOS CPU or Metal. --model-path is the '
          'transformer. See doc/image_nucleus.md for the other files.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '--reporter',
            'expanded',
            '-t',
            'local-only',
            'test/image_nucleus_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_NUCLEUS_DIFFUSION': context.modelPath!,
            'LLAMADART_NUCLEUS_DEVICE':
                context.environment['LLAMADART_NUCLEUS_DEVICE']!,
            for (final name in _nucleusComponentVariables)
              name: context.environment[name]!,
            for (final name in _nucleusOptionalDecoderVariables)
              name: ?context.environment[name],
            'LLAMADART_IMAGE_OUTPUT_DIR':
                context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                '${context.projectRoot}/build/image-nucleus',
          },
          description: 'Nucleus-Image text-to-image qualification',
          inheritStdio: true,
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-flux2-klein',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify FLUX.2 klein 4B distilled and Base on macOS arm64 Metal. '
          '--model-path is the distilled transformer. '
          'See doc/image_flux2_klein.md for the other files.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        for (final (variant, model) in [
          ('distilled', context.modelPath!),
          ('base', context.environment['LLAMADART_FLUX2_KLEIN_BASE']!),
        ])
          LocalE2eCommandStep(
            workingDirectory: '${context.projectRoot}/example/basic_app',
            executable: 'dart',
            arguments: const [
              'test',
              '--configuration',
              'test/image_generation_smoke.yaml',
              '--reporter',
              'expanded',
              '-t',
              'local-only',
              'test/image_flux2_klein_e2e_test.dart',
            ],
            environment: {
              'LLAMADART_FLUX2_KLEIN_VARIANT': variant,
              'LLAMADART_FLUX2_KLEIN_MODEL': model,
              for (final name in _flux2KleinComponentVariables)
                name: context.environment[name]!,
              if (variant == 'distilled')
                for (final name in _flux2KleinOptionalVariables)
                  name: ?context.environment[name],
              'LLAMADART_IMAGE_OUTPUT_DIR':
                  context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                  '${context.projectRoot}/build/image-flux2-klein',
            },
            description: 'FLUX.2 klein 4B $variant text-to-image qualification',
            inheritStdio: true,
          ),
      ],
    ),
    for (final timing in [false, true])
      LocalE2eScenario(
        name: timing ? _kleinTimingScenario : _kleinReferenceScenario,
        group: LocalE2eScenarioGroup.dartLocalOnly,
        description: timing
            ? 'Time one 1024×1024 FLUX.2 klein reference on Linux x64 Vulkan.'
            : 'Check 1 to 4 FLUX.2 klein 4B references with --backend metal|vulkan '
                  'against the published native runtime. See doc/image_reference_editing.md.',
        requiresDevice: false,
        stepsBuilder: (context) => [
          LocalE2eCommandStep(
            workingDirectory: '${context.projectRoot}/example/basic_app',
            executable: 'dart',
            arguments: [
              'test',
              '--configuration',
              'test/image_generation_smoke.yaml',
              '-r',
              'expanded',
              '-t',
              'local-only',
              '--name',
              timing
                  ? r'^FLUX[.]2 klein 1024 Vulkan timing$'
                  : '^FLUX.2 klein 4B reference editing',
              'test/image_flux2_klein_reference_e2e_test.dart',
            ],
            environment: {
              'LLAMADART_FLUX2_KLEIN_MODEL': File(
                context.modelPath!,
              ).absolute.path,
              'LLAMADART_FLUX2_KLEIN_REFERENCE_DEVICE': context.backendProvided
                  ? context.backend
                  : 'metal',
              for (final name in _flux2KleinReferenceVariables)
                name: File(context.environment[name]!).absolute.path,
              if (context.backend != 'vulkan')
                _kleinOracleBundle: Directory(
                  context.environment[_kleinOracleBundle]!,
                ).absolute.path,
              if (context.backend == 'vulkan' && !timing)
                _kleinOracleDir: Directory(
                  context.environment[_kleinOracleDir]!,
                ).absolute.path,
              'LLAMADART_FLUX2_KLEIN_TIMING_1024': timing ? '1' : '0',
              'LLAMADART_IMAGE_OUTPUT_DIR': Directory(
                context.environment['LLAMADART_IMAGE_OUTPUT_DIR'] ??
                    '${context.projectRoot}/build/${timing ? _kleinTimingScenario : _kleinReferenceScenario}',
              ).absolute.path,
            },
            description: timing
                ? 'FLUX.2 klein one-reference Vulkan timing'
                : 'FLUX.2 klein reference editing and native RGB parity',
            inheritStdio: true,
          ),
        ],
      ),
    LocalE2eScenario(
      name: 'image-reference-editing',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Verify that v0.4.0 refuses FLUX.1 Kontext [dev] reference editing '
          'after the model loads on macOS Metal; --model-path is the '
          'transformer and LLAMADART_REFERENCE_EDIT_VAE, _CLIP_L and _T5XXL '
          'its components.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--configuration',
            'test/image_generation_smoke.yaml',
            '-t',
            'local-only',
            'test/image_reference_editing_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_REFERENCE_EDIT_DIFFUSION': context.modelPath!,
            for (final name in _referenceEditComponentVariables)
              name: context.environment[name]!,
          },
          description: 'FLUX.1 Kontext reference-editing refusal on v0.4.0',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'image-exit-teardown',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Check macOS Metal image exit teardown and Linux cooperative '
          'worker shutdown; compare image batch progress events.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: '${context.projectRoot}/example/basic_app',
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/image_exit_teardown_e2e_test.dart',
          ],
          environment: {
            'IMAGE_EXIT_MODEL': context.modelPath!,
            if (Platform.isLinux) 'IMAGE_EXIT_BACKEND': context.backend,
            if (Platform.isLinux) 'IMAGE_EXIT_CHAT_BACKEND': context.backend,
          },
          description: 'Image model exit teardown',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'decision-model-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run the Laya parity fixture through a real ModernBERT GGUF and '
          'decision head: exact token ids, raw logits and answers.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/decision_engine_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_DECISION_MODEL_PATH': context.modelPath!,
            'LLAMADART_DECISION_HEAD_PATH': context.headPath!,
            if (context.configPath != null)
              'LLAMADART_DECISION_CONFIG_PATH': context.configPath!,
            if (context.backendProvided)
              'LLAMADART_DECISION_BACKEND': context.backend,
          },
          description: 'Decision model real-model parity smoke',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'lfm3-d1-decision-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare text decision logits and answers with backend-matched '
          'llama-server references for a pinned LFM3 d1 GGUF.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/lfm3_d1_decision_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_D1_MODEL_PATH': context.modelPath!,
            'LLAMADART_D1_BACKEND': context.backendProvided
                ? context.backend
                : 'cpu',
          },
          description: 'LFM3 d1 single-question backend parity',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'nemotron-decision-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare Nemotron decision GGUF answers with pinned Metal llama-server references.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/nemotron_decision_e2e_test.dart',
          ],
          environment: {'LLAMADART_NEMOTRON_MODEL_PATH': context.modelPath!},
          description: 'Nemotron decision GGUF Metal parity',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'clef-decision-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare Clef-Flash GGUF answers with pinned Metal llama-server references.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/joint_span_decision_e2e_test.dart',
          ],
          environment: {'LLAMADART_CLEF_MODEL_PATH': context.modelPath!},
          description: 'Clef-Flash GGUF Metal parity',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'letter-code-decision-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare text decision logits and answers with backend-matched '
          'llama-server references for pinned vLLM d3 and pplx-decider GGUFs.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/letter_code_decision_e2e_test.dart',
          ],
          environment: {
            'LLAMADART_LETTER_CODE_MODEL_PATH': context.modelPath!,
            'LLAMADART_LETTER_CODE_BACKEND': context.backendProvided
                ? context.backend
                : 'cpu',
          },
          description: 'Letter-code decision GGUF backend parity',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'decision-model-web-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Run the Laya parity fixture on Web through LlamaBackend and the '
          'pinned WebGPU bridge: exact token ids, raw logits and answers.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/decision_web_e2e/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets for the test server',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/decision_engine_web_e2e_test.dart',
          ],
          description: 'Web decision model real-model parity smoke',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-reranking',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check public Web CPU Wasm reranking against the pinned F32 oracle '
          'and exercise WebGPU and old-asset refusal.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        if (context.environment['LLAMADART_WEB_RERANK_LOCAL_BRIDGE'] != '1')
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'bash',
            arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
            environment: {
              'WEBGPU_BRIDGE_OUT_DIR':
                  '${context.projectRoot}/build/web_reranking/bridge',
            },
            description: 'Fetch pinned Web reranking assets',
          ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_ASSETS_TAG': File(
              '${context.projectRoot}/test/fixtures/web_reranking/legacy_assets_tag.txt',
            ).readAsStringSync().trim(),
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/web_reranking/legacy',
          },
          description: 'Fetch assets for the legacy reranking refusal control',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            '-j',
            '1',
            '-r',
            'expanded',
            'test/e2e/webgpu/reranking_e2e_test.dart',
          ],
          description: 'Compare CPU Wasm scores and exercise runtime refusals',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-lazy-grammar',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check pinned-asset lazy grammar activation, custom roots, '
          'thinking-budget grammar and typed rejection/reuse in direct and '
          'worker CPU Wasm runtimes, plus app-owned worker caching and '
          'repeated forced fetch-backed loads.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/web_lazy_grammar/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets for the test server',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'compile',
            'js',
            'test/e2e/webgpu/fixtures/worker_model_cache.dart',
            '-o',
            'build/web_lazy_grammar/worker_model_cache.js',
          ],
          description: 'Compile the app-owned worker model load probe',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/lazy_grammar_e2e_test.dart',
            'test/e2e/webgpu/prompt_penalty_grammar_e2e_test.dart',
            'test/e2e/webgpu/thinking_budget_grammar_e2e_test.dart',
            'test/e2e/webgpu/worker_model_cache_e2e_test.dart',
          ],
          description:
              'Web lazy grammar, prompt penalties, thinking-budget grammar '
              'and app-owned worker model loads',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-sampler-controls',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check sampler effects, typed request errors and older core '
          'refusals in direct and worker CPU Wasm runtimes.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/sampler_controls_e2e_test.dart',
          ],
          description: 'Web extended sampler controls with staged fixtures',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-caller-model-source',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Load browser-held GGUF files, shards and companions in direct '
          'and worker CPU Wasm, including an older-worker probe.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        for (final (directory, version) in [
          ('bridge', webBridgeAssetsTag),
          ('legacy-worker', 'v0.1.105'),
        ])
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'bash',
            arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
            environment: {
              'WEBGPU_BRIDGE_ASSETS_TAG': version,
              'WEBGPU_BRIDGE_OUT_DIR':
                  '${context.projectRoot}/build/web_caller_model_source/$directory',
            },
            description: 'Fetch $version bridge assets',
          ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '-j',
            '1',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/caller_model_source_e2e_test.dart',
          ],
          description: 'Caller-held model files through the public engine',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-state-bytes-reload',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Restore a GGUF prompt across a Chromium page reload using IndexedDB '
          'and OPFS in both direct and worker CPU Wasm.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/web_state_bytes_reload/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'compile',
            'js',
            'test/e2e/webgpu/fixtures/state_bytes_reload.dart',
            '-o',
            'build/web_state_bytes_reload/state_bytes_reload.js',
          ],
          description: 'Compile the Dart state bytes fixture',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/serve_static_with_headers.dart',
            '--port',
            '${context.port}',
            '--directory',
            context.projectRoot,
            '--coep',
            'require-corp',
          ],
          description: 'Serve the fixture and bridge assets',
          background: true,
          waitForPort: context.port,
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: context.python,
          arguments: [
            'tool/testing/playwright_web_state_bytes_reload.py',
            'http://127.0.0.1:${context.port}',
            if (context.modelPath case final path?) ...['--model-path', path],
          ],
          description: 'Verify persistent bytes and continuation across reload',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-single-thread-core',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check direct and worker single-thread wasm32 and memory64 loads '
          'on a non-isolated page, a one-time warning, opt-out and old-asset guards, and '
          'threaded controls on an isolated page.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/web_single_thread_core/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'compile',
            'js',
            'test/e2e/webgpu/fixtures/single_thread_core.dart',
            '-o',
            'build/web_single_thread_core/single_thread_core.js',
          ],
          description: 'Compile the public Dart GGUF load fixture',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/serve_static_with_headers.dart',
            '--port',
            '${context.port}',
            '--directory',
            context.projectRoot,
            '--coep',
            'require-corp',
          ],
          description: 'Serve the model and bridge files',
          background: true,
          waitForPort: context.port,
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: context.python,
          arguments: [
            'tool/testing/playwright_web_single_thread_core.py',
            'http://127.0.0.1:${context.port}',
            if (context.modelUrl case final url?) ...['--model-url', url],
            if (context.webgpuRequested) '--gpu',
          ],
          description: 'Verify single-thread selection and threaded controls',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-js-backed-model-staging',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Compare standard and JS-backed GGUF staging in direct and worker '
          'runtimes, including version-skew refusals.',
      requiresDevice: false,
      stepsBuilder: (context) => _webJsBackedStagingSteps(
        context,
        'tool/testing/playwright_web_js_backed_model_staging.py',
      ),
    ),
    LocalE2eScenario(
      name: 'web-memory64-staging-ceiling',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Load split and single-file GGUFs with a 4 GiB + 128 KiB tensor in '
          'Chromium memory64 with accurate and underreported size hints and '
          'with explicit staging in direct and worker runtimes. Set '
          'LLAMADART_CHROMIUM_EXECUTABLE to pick the browser.',
      requiresDevice: false,
      stepsBuilder: (context) => _webJsBackedStagingSteps(
        context,
        'tool/testing/playwright_web_memory64_staging_ceiling.py',
        forwardOptions: false,
      ),
    ),
    LocalE2eScenario(
      name: 'web-image-generation',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Generate with SDXS on pinned-asset WebGPU in an isolated Chromium '
          'page through ImageGenerationEngine: the vendored image bootstrap, '
          'pixels against a native Metal reference from the same model, seed '
          'and steps, cancel between sampling steps, reload from OPFS, and an '
          'unsupported non-isolated launch that requests no image model or '
          'core; --model-path names the SDXS GGUF and needs a WebGPU adapter.',
      requiresDevice: false,
      stepsBuilder: (context) {
        const build = 'build/web_image_generation';
        const fullVaeReference = '$build/reference_sd_turbo_full_vae.ppm';
        const taesdReference = '$build/reference_sd_turbo_taesd.ppm';
        const staleBridgeDir = '$build/stale_v0199_bridge';
        final sdTurboPath =
            context.environment['LLAMADART_SD_TURBO_MODEL']?.trim() ?? '';
        final taesdPath = context.environment['LLAMADART_TAESD']?.trim() ?? '';
        LocalE2eCommandStep sdTurboReference(String output, String taesd) =>
            LocalE2eCommandStep(
              workingDirectory: '${context.projectRoot}/example/basic_app',
              executable: 'dart',
              arguments: const [
                'test',
                '--configuration',
                'test/image_generation_smoke.yaml',
                '-t',
                'local-only',
                'test/image_generation_e2e_test.dart',
                '--name',
                'writes the SD-Turbo 512 pixels the web image scenario '
                    'compares against',
              ],
              environment: {
                'LLAMADART_SD_TURBO_MODEL': sdTurboPath,
                'LLAMADART_IMAGE_WEB_REFERENCE_OUT':
                    '${context.projectRoot}/$output',
                'LLAMADART_IMAGE_WEB_REFERENCE_STEPS': '4',
                'LLAMADART_IMAGE_WEB_REFERENCE_TAESD': taesd,
              },
              description: 'Write the native Metal SD-Turbo reference pixels',
            );
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'bash',
            arguments: const [
              '-c',
              'mkdir -p $build/models && '
                  'cp test/e2e/webgpu/fixtures/image_generation_index.html '
                  '$build/index.html',
            ],
            description: 'Stage the page the image bootstrap is added to',
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: const [
              'run',
              'llamadart:web_setup',
              '--image',
              '--web-dir',
              build,
            ],
            description: 'Vendor and verify the pinned image bridge assets',
          ),
          LocalE2eCommandStep(
            workingDirectory: '${context.projectRoot}/example/basic_app',
            executable: 'dart',
            arguments: const [
              'test',
              '--configuration',
              'test/image_generation_smoke.yaml',
              '-t',
              'local-only',
              'test/image_generation_e2e_test.dart',
              '--name',
              'writes the SDXS 512 pixels the web image scenario compares '
                  'against',
            ],
            environment: {
              'LLAMADART_SDXS_MODEL': context.modelPath!,
              'LLAMADART_IMAGE_WEB_REFERENCE_OUT':
                  '${context.projectRoot}/$build/reference.ppm',
            },
            description: 'Write the native Metal reference pixels',
          ),
          if (sdTurboPath.isNotEmpty) ...[
            sdTurboReference(fullVaeReference, ''),
            if (taesdPath.isNotEmpty)
              sdTurboReference(taesdReference, taesdPath),
            LocalE2eCommandStep(
              workingDirectory: context.projectRoot,
              executable: 'bash',
              arguments: const [
                'scripts/fetch_webgpu_bridge_assets.sh',
                '--image',
              ],
              environment: {
                'WEBGPU_BRIDGE_ASSETS_TAG': 'v0.1.99',
                'WEBGPU_BRIDGE_OUT_DIR':
                    '${context.projectRoot}/$staleBridgeDir',
              },
              description: 'Fetch bridge assets v0.1.99 for the refusal check',
            ),
          ],
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: const [
              'compile',
              'js',
              'test/e2e/webgpu/fixtures/image_generation.dart',
              '-o',
              '$build/image_generation.js',
            ],
            description: 'Compile the public Dart image generation fixture',
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'tool/testing/serve_static_with_headers.dart',
              '--port',
              '${context.port}',
              '--directory',
              context.projectRoot,
              '--coep',
              'require-corp',
            ],
            description: 'Serve the page, bridge files and model',
            background: true,
            waitForPort: context.port,
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: context.python,
            arguments: [
              'tool/testing/playwright_web_image_generation.py',
              'http://127.0.0.1:${context.port}',
              '--model-path',
              context.modelPath!,
              '--reference',
              '$build/reference.ppm',
              if (sdTurboPath.isNotEmpty) ...[
                '--sd-turbo-path',
                sdTurboPath,
                '--sd-turbo-reference',
                fullVaeReference,
                '--stale-bridge-dir',
                staleBridgeDir,
                if (taesdPath.isNotEmpty) ...[
                  '--taesd-path',
                  taesdPath,
                  '--sd-turbo-taesd-reference',
                  taesdReference,
                ],
              ],
            ],
            description:
                'Verify WebGPU pixels, cancel, reload and the unsupported '
                'launch',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: _safariCacheWarmReload,
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Verify a warm model and projector cache after a full Safari reload, '
          'with separate direct and worker origin GET counts.',
      requiresDevice: false,
      stepsBuilder: (context) {
        const build = 'build/web_safari_cache_warm_reload';
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'bash',
            arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
            environment: {
              'WEBGPU_BRIDGE_OUT_DIR':
                  '${context.projectRoot}/$build/webgpu_bridge',
              'WEBGPU_BRIDGE_ASSETS_REPO': webBridgeAssetsRepository,
              'WEBGPU_BRIDGE_ASSETS_TAG': webBridgeAssetsTag,
            },
            description: 'Fetch pinned WebGPU bridge assets',
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: const [
              'run',
              'llamadart:web_setup',
              '--check',
              '--no-index-html',
              '--web-dir',
              build,
            ],
            description: 'Verify the pinned manifest and bridge bytes',
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: const [
              'compile',
              'js',
              'test/e2e/webgpu/fixtures/safari_cache_warm_reload.dart',
              '-o',
              '$build/safari_cache_warm_reload.js',
            ],
            description: 'Compile the public Dart cache fixture',
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: context.python,
            arguments: [
              'tool/testing/safari_cache_warm_reload.py',
              '--port',
              '${context.port}',
              '--backend',
              context.webgpuRequested ? 'webgpu' : 'cpu',
              '--bridge-tag',
              webBridgeAssetsTag,
              '--manifest-sha256',
              webBridgeManifestSha256,
              if (context.modelPath case final path?) ...['--model-path', path],
              if (context.mmprojPath case final path?) ...[
                '--mmproj-path',
                path,
              ],
              if (context.modelUrl case final url?) ...['--model-url', url],
              if (context.mmprojUrl case final url?) ...['--mmproj-url', url],
              if (context.serveOnly) '--serve-only',
              if (context.host case final host?) ...['--host', host],
              if (context.tlsCert case final cert?) ...['--tls-cert', cert],
              if (context.tlsKey case final key?) ...['--tls-key', key],
            ],
            description: 'Count origin GETs during cold and warm Safari loads',
            inheritStdio: context.serveOnly,
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'web-webgpu-generation',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check pinned-asset text generation at full WebGPU offload against '
          'the CPU Wasm runtime in direct and worker runtimes; needs a WebGPU '
          'adapter and a staged build/webgpu_generation_e2e/config.json.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/webgpu_generation_e2e/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets for the test server',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/webgpu_generation_e2e_test.dart',
          ],
          description: 'Web full-offload WebGPU generation',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-bos-eos-prompt-tokens',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check pinned-asset BOS/EOS metadata and prompt tokens against '
          'llama-server in direct and worker runtimes; needs a staged '
          'build/web_bos_eos_prompt_tokens/config.json.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/web_bos_eos_prompt_tokens/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets for the test server',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/bos_eos_prompt_tokens_e2e_test.dart',
          ],
          description: 'Web BOS/EOS metadata and prompt tokenization',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-tool-choice-grammar',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check LFM2.5 ToolChoice text, none, required (with a grammar-strip '
          'control), incomplete and malformed output, plus auto, through the '
          'pinned bridge direct, worker and default routes, and the '
          'v0.1.81 assets refusing auto.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/web_tool_choice_grammar/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets for the test server',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_ASSETS_TAG': 'v0.1.81',
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/web_tool_choice_grammar/bridge_legacy',
          },
          description:
              'Fetch the v0.1.81 bridge assets for the version-skew control',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/tool_choice_grammar_e2e_test.dart',
          ],
          description: 'Web ToolChoice grammar enforcement on LFM2.5',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-lfm3-audio-chat',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Compare LFM3-Audio encoded WAV chat to native CPU across direct '
          'and worker Chrome runtimes, wasm32 and memory64, CPU and WebGPU.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/$lfm3AudioFixtureDirectory/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '-r',
            'expanded',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/lfm3_audio_chat_reference_e2e_test.dart',
          ],
          isolateSystemTemp: true,
          inheritStdio: true,
          description: 'Record the native CPU reference for the same WAV',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '-j',
            '1',
            '-r',
            'expanded',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/lfm3_audio_chat_e2e_test.dart',
          ],
          inheritStdio: true,
          description: 'Verify all eight placements and the request lifecycle',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-tool-result-image',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check Qwen3-VL image tool-result history and handler loops on the '
          'pinned bridge through direct and worker, CPU Wasm and WebGPU, '
          'wasm32 and memory64, plus typed refusal on v0.1.74.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        for (final (tag, directory) in [
          (webBridgeAssetsTag, 'bridge'),
          ('v0.1.74', 'bridge_legacy'),
        ])
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'bash',
            arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
            environment: {
              'WEBGPU_BRIDGE_ASSETS_TAG': tag,
              'WEBGPU_BRIDGE_OUT_DIR':
                  '${context.projectRoot}/build/web_tool_result_image/$directory',
            },
            description: 'Fetch WebGPU bridge assets $tag',
          ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            '-r',
            'expanded',
            'test/e2e/webgpu/tool_result_media_e2e_test.dart',
          ],
          description: 'Web image tool results on Qwen3-VL and legacy refusal',
          inheritStdio: true,
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-speech-task-cancel',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Check real STT/TTS task cancellation isolation and engine reuse '
          'through the direct and worker paths of the pinned WebGPU bridge.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
          environment: {
            'WEBGPU_BRIDGE_OUT_DIR':
                '${context.projectRoot}/build/web_speech_task_cancel/bridge',
          },
          description: 'Fetch pinned WebGPU bridge assets for the test server',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/speech_task_cancellation_e2e_test.dart',
          ],
          description: 'Web speech task cancellation isolation and reuse',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-model-load-cancel',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Cancel opt-in WasmFS (fetch-backed) GGUF loads while a HEAD, range '
          'body or second range is held, through the bridge-owned worker on '
          'wasm32 and memory64, plus the v0.1.98 version-skew warning.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        for (final (tag, directory) in [
          (webBridgeAssetsTag, 'bridge'),
          ('v0.1.98', 'bridge_legacy'),
        ])
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'bash',
            arguments: const ['scripts/fetch_webgpu_bridge_assets.sh'],
            environment: {
              'WEBGPU_BRIDGE_ASSETS_TAG': tag,
              'WEBGPU_BRIDGE_OUT_DIR':
                  '${context.projectRoot}/build/web_model_load_cancel/$directory',
            },
            description: 'Fetch WebGPU bridge assets $tag',
          ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/webgpu/model_load_cancellation_e2e_test.dart',
          ],
          environment: {'LLAMADART_WEB_LOAD_CANCEL_MODEL': context.modelPath!},
          description: 'Web fetch-backed model load cancellation',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'llama-cpp-speculative-benchmark',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Benchmark real GGUF llama.cpp speculative decoding strategies.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final arguments = <String>[
          'run',
          'tool/testing/llama_cpp_speculative_benchmark.dart',
          '--model',
          context.modelPath!,
          '--cases',
          context.speculativeCases,
          '--backend',
          context.backend,
          '--gpu-layers',
          context.benchmarkGpuLayers,
          '--max-tokens',
          context.benchmarkMaxTokens,
          '--runs',
          context.benchmarkRuns,
          '--draft-token-max',
          context.draftTokenMaxList,
          '--warmups',
          context.benchmarkWarmups,
        ];
        final draftModelPath = context.draftModelPath;
        if (draftModelPath != null) {
          arguments.addAll(['--draft-model', draftModelPath]);
        }
        final ngramSize = context.ngramSize;
        if (ngramSize != null) {
          arguments.addAll(['--ngram-size', ngramSize]);
        }
        final ngramSizeM = context.ngramSizeM;
        if (ngramSizeM != null) {
          arguments.addAll(['--ngram-size-m', ngramSizeM]);
        }
        final ngramTokenMax = context.ngramTokenMax;
        if (ngramTokenMax != null) {
          arguments.addAll(['--ngram-token-max', ngramTokenMax]);
        }
        final ngramCacheStaticPath = context.ngramCacheStaticPath;
        if (ngramCacheStaticPath != null) {
          arguments.addAll(['--ngram-cache-static-path', ngramCacheStaticPath]);
        }
        final ngramCacheDynamicPath = context.ngramCacheDynamicPath;
        if (ngramCacheDynamicPath != null) {
          arguments.addAll([
            '--ngram-cache-dynamic-path',
            ngramCacheDynamicPath,
          ]);
        }
        final ngramCacheBuildStaticPath = context.ngramCacheBuildStaticPath;
        if (ngramCacheBuildStaticPath != null) {
          arguments.addAll([
            '--ngram-cache-build-static-path',
            ngramCacheBuildStaticPath,
          ]);
        }
        final ngramCacheBuildText = context.ngramCacheBuildText;
        if (ngramCacheBuildText != null) {
          arguments.addAll(['--ngram-cache-build-text', ngramCacheBuildText]);
        }
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: arguments,
            description: 'llama.cpp speculative benchmark',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'gemma4-grammar-sampling',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare raw and routed strict and lazy grammar sampling on a local '
          'GGUF on CPU, with exact sampled-token parity.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--run-skipped',
            'test/e2e/backends/llama_cpp_grammar_top_k_e2e_test.dart',
            '--reporter',
            'expanded',
          ],
          environment: {
            'LLAMADART_GEMMA4_GRAMMAR_MODEL': context.modelPath!,
            'LLAMADART_GRAMMAR_BENCH_QWEN3':
                ?context.environment['LLAMADART_GRAMMAR_BENCH_QWEN3'],
            'LLAMADART_GRAMMAR_BENCH_THINKING':
                ?context.environment['LLAMADART_GRAMMAR_BENCH_THINKING'],
            if (context.environment['LLAMADART_GRAMMAR_BENCH_JSON']
                case final path? when path.isNotEmpty)
              'LLAMADART_GRAMMAR_BENCH_JSON': path,
          },
          isolateSystemTemp: true,
          description: 'Native CPU grammar benchmark',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'gemma4-mtp-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Print plain and MTP results with an external drafter or embedded MTP, '
          'and exit nonzero if the MTP turn fails.',
      requiresDevice: false,
      stepsBuilder: (context) {
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: <String>[
              'run',
              'tool/testing/gemma4_mtp_smoke.dart',
              context.modelPath!,
              context.draftModelPath ?? '-',
              context.benchmarkMaxTokens,
              context.draftTokenMaxList.split(',').first,
            ],
            description: 'Gemma 4 MTP smoke',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'web-multimodal-embeddings',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify direct/worker Web media embeddings against local native reference vectors; no downloads. See doc/multimodal_embeddings_web.md.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome',
            '--run-skipped',
            '--tags',
            'local-only',
            'test/e2e/backends/multimodal_embedding_web_e2e_test.dart',
          ],
          description:
              'Web media embedding reference qualification (local assets/weights required)',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'web-multimodal-embeddings-webgpu',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify direct/worker Web media embeddings on a WebGPU runtime (config gpuLayers above 0) against local native reference vectors; no downloads. See doc/multimodal_embeddings_web.md.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '--tags',
            'local-only',
            'test/e2e/backends/multimodal_embedding_web_e2e_test.dart',
          ],
          description:
              'Web media embedding WebGPU qualification (local assets/weights required)',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'native-multimodal-embeddings',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify EmbeddingGemma-2 mixed image/audio/text vectors against the pinned native reference (environment supplies local weights and reference JSON).',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--run-skipped',
            '--tags',
            'local-only',
            'test/e2e/backends/multimodal_embedding_native_e2e_test.dart',
          ],
          description:
              'Native CPU/Metal multimodal embedding qualification; no downloads',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'openvino-npu-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Linux x64 Intel NPU driver and opt-in OpenVINO sidecar, '
          'local GGUF, empty LLAMADART_OPENVINO_CACHE and pinned upstream '
          'token oracle LLAMADART_OPENVINO_ORACLE. See doc/testing_matrix.md.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        for (final phase in ['invalid-setting', 'cold', 'warm'])
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: const [
              'test',
              '-p',
              'vm',
              '-j',
              '1',
              '--run-skipped',
              '--tags',
              'local-only',
              'test/e2e/backends/llama_cpp_openvino_npu_e2e_test.dart',
            ],
            environment: {
              'LLAMADART_OPENVINO_PHASE': phase,
              'LLAMADART_OPENVINO_MODEL': context.modelPath ?? '<local.gguf>',
              'LLAMADART_OPENVINO_CACHE':
                  context.environment['LLAMADART_OPENVINO_CACHE'] ??
                  '<empty-absolute-directory>',
              'LLAMADART_OPENVINO_ORACLE':
                  context.environment['LLAMADART_OPENVINO_ORACLE'] ??
                  '<oracle.json>',
              'GGML_OPENVINO_LLAMADART_INVALID_TEST': phase == 'invalid-setting'
                  ? '1'
                  : '',
            },
            description: 'OpenVINO NPU $phase control in a fresh process',
          ),
      ],
    ),
    LocalE2eScenario(
      name: 'native-reranking',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify native reranking against pinned upstream full-class and server oracles with local Qwen3/Jina weights; see doc/native_reranking.md.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--run-skipped',
            '--tags',
            'local-only',
            'test/e2e/backends/native_reranking_e2e_test.dart',
          ],
          description:
              'Native reranking CPU/Metal reference qualification; no downloads',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'text-embedding-retrieval',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare EmbeddingGemma-2 text helpers at 768/512/256/128 dimensions with the official float32 CPU reference; no downloads. See doc/embedding_text_helpers.md.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--tags',
            'local-only',
            '--run-skipped',
            'test/e2e/backends/embeddinggemma2_retrieval_e2e_test.dart',
          ],
          description: 'Official EG2 text retrieval reference qualification',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'native-embedding-benchmark',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Compare sequential embedding calls against embedBatch throughput on '
          'a real GGUF model.',
      requiresDevice: false,
      stepsBuilder: (context) {
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: <String>[
              'run',
              'tool/testing/native_embedding_benchmark.dart',
              '--model',
              context.modelPath!,
              '--mode',
              'both',
              '--input-count',
              '8',
              '--max-seq',
              '8',
              '--runs',
              context.benchmarkRuns,
              '--warmup',
              context.benchmarkWarmups,
              '--gpu-layers',
              context.benchmarkGpuLayers,
            ],
            description: 'Native embedding sequential vs batch benchmark',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'native-embedding-sweep',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Sweep max-seq values and emit a CSV embedding speedup report.',
      requiresDevice: false,
      stepsBuilder: (context) {
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: <String>[
              'run',
              'tool/testing/native_embedding_benchmark.dart',
              '--model',
              context.modelPath!,
              '--max-seq-sweep',
              '--runs',
              context.benchmarkRuns,
              '--warmup',
              context.benchmarkWarmups,
              '--gpu-layers',
              context.benchmarkGpuLayers,
              '--csv-out',
              '${context.projectRoot}/build/embedding_speedup_sweep.csv',
            ],
            description: 'Native embedding max-seq sweep',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'llama-cpp-chat-template-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run real GGUF llama.cpp direct backend chat-template smoke.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final environment = <String, String>{};
        final modelPath = context.modelPath;
        if (modelPath != null) {
          environment['LLAMADART_LLAMA_CPP_TEMPLATE_MODEL_PATH'] = modelPath;
        }
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: const [
              'test',
              '--run-skipped',
              '-t',
              'local-only',
              'test/e2e/backends/llama_cpp_chat_template_backend_e2e_test.dart',
            ],
            environment: environment,
            description: 'llama.cpp chat-template backend smoke',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'litert-lm-web-text-history',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Compare ordered Web text history/system prompts with pinned JS and bypass controls using an existing local model.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/litert_text_history_web_e2e.dart',
            '--model-path',
            context.modelPath!,
            '--backend',
            context.backend,
            if (context.browser case final browser?) ...['--browser', browser],
          ],
          description:
              'LiteRT Web text history, direct-runtime controls, reset and cancellation (local port 5198)',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-web-thinking',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Compare default and disabled thinking on a local LiteRT-LM Web bundle whose template honors enable_thinking.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/litert_text_history_web_e2e.dart',
            '--model-path',
            context.modelPath!,
            '--backend',
            context.backend,
            '--suite',
            'thinking',
          ],
          description:
              'LiteRT-LM Web default and disabled thinking with the pinned runtime (local port 5198)',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-web-tool-calling',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Compare Web manual tool calls and tool results with pinned JS and a no-tools control using an existing local model.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/litert_text_history_web_e2e.dart',
            '--model-path',
            context.modelPath!,
            '--backend',
            context.backend,
            '--suite',
            'tool-calling',
          ],
          description:
              'LiteRT Web manual tool calls, results, direct-runtime controls, cancellation and reset (local port 5198)',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-web-truncation',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Compare Web token-limit reports and automatic tool loops with the pinned JS runtime token counts using an existing local model.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/litert_text_history_web_e2e.dart',
            '--model-path',
            context.modelPath!,
            '--backend',
            context.backend,
            '--suite',
            'truncation',
          ],
          description:
              'LiteRT Web maxTokens boundary, context fill and automatic tool loops against direct-runtime token counts (local port 5198)',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-web-media',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Test WebGPU media turns, history and recovery on a local bundle. '
          'Pass --audio-path for WAV, MP3, FLAC and mixed turns.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/litert_text_history_web_e2e.dart',
            '--model-path',
            context.modelPath!,
            '--backend',
            'gpu',
            '--suite',
            'media',
            if (context.audioPath case final audio?) ...['--audio-path', audio],
            if (context.expectProvided) ...[
              '--expect-unsupported',
              context.expect,
            ],
          ],
          description:
              'LiteRT-LM media input in headed Chrome (local port 5198)',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-web-speculative',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Compare WebGPU plain and MTP turns with the pinned JS runtime on '
          'a local drafter-bearing bundle, or test a load refusal with --expect.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/litert_text_history_web_e2e.dart',
            '--model-path',
            context.modelPath!,
            '--backend',
            'gpu',
            '--suite',
            'speculative',
            if (context.expectProvided) ...[
              '--expect-unsupported',
              context.expect,
            ],
          ],
          description: 'LiteRT-LM Web MTP, headed Chrome (local port 5198)',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-multimodal-embedding',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify embedding-only LiteRT-LM text, image, audio, mixed inputs and batch order.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-p',
            'vm',
            '-j',
            '1',
            '-t',
            'local-only',
            'test/e2e/backends/multimodal_embedding_litert_e2e_test.dart',
          ],
          environment: {
            'LITERT_LM_EMBEDDING_MODEL': context.modelPath!,
            'LITERT_LM_EMBEDDING_BACKEND': context.backend,
          },
          description: 'LiteRT-LM multimodal embedding qualification',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-utility-preservation',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify hash-pinned Qwen3 CPU public tokenizer, native benchmark metrics and client reuse; no downloads.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-p',
            'vm',
            '-j',
            '1',
            '-t',
            'local-only',
            'test/e2e/backends/litert_lm_utility_preservation_e2e_test.dart',
          ],
          environment: {'LITERT_LM_UTILITY_MODEL': context.modelPath!},
          description: 'Qwen3 CPU tokenizer and benchmark utility preservation',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-media-preservation',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify hash-pinned Qwen3.5 CPU image path/bytes, history, cancellation and reload; no downloads.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-p',
            'vm',
            '-j',
            '1',
            '-t',
            'local-only',
            'test/e2e/backends/litert_lm_media_preservation_e2e_test.dart',
          ],
          environment: {'LITERT_LM_VISION_MODEL': context.modelPath!},
          description: 'Qwen3.5 CPU generative image preservation',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-lifecycle',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Verify real LiteRT-LM reload, recovery, and timed-out cleanup in bounded child processes.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '--run-skipped',
            '-p',
            'vm',
            '-j',
            '1',
            '-t',
            'local-only',
            'test/e2e/backends/litert_lm_lifecycle_e2e_test.dart',
          ],
          environment: {
            'LITERT_LM_MODEL': context.modelPath!,
            'LITERT_LM_BACKEND': context.backend,
          },
          description: 'LiteRT-LM lifecycle and process cleanup',
        ),
      ],
    ),
    for (final route in const ['direct', 'service', 'speech'])
      LocalE2eScenario(
        name: 'litert-lm-v1-public-$route',
        group: LocalE2eScenarioGroup.dartLocalOnly,
        description:
            'Qualify the uninjected public $route path against hash-bound runtime/model/config bytes; disabled v1 refuses.',
        requiresDevice: false,
        stepsBuilder: (context) => [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'run',
              'test/fixtures/litert_lm_v1_public_qualification.dart',
              route,
              context.environment['LITERT_LM_V1_LIBRARY']!,
              context.environment['LITERT_LM_V1_LIBRARY_SHA256']!.toLowerCase(),
              context.modelPath!,
              context.environment['LITERT_LM_V1_MODEL_SHA256']!.toLowerCase(),
              context.environment['LITERT_LM_V1_RUNTIME_MANIFEST']!,
              context.environment['LITERT_LM_V1_RUNTIME_MANIFEST_SHA256']!
                  .toLowerCase(),
              context.environment['LITERT_LM_V1_PUBLIC_CONFIG']!,
              context.environment['LITERT_LM_V1_PUBLIC_CONFIG_SHA256']!
                  .toLowerCase(),
            ],
            description:
                'Bounded public LiteRT v1 $route qualification without injected factories',
          ),
        ],
      ),
    LocalE2eScenario(
      name: 'qwen3-litert-cpu-unicode',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Check known Qwen3 artifact split-token Unicode and CPU chat.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'run',
            'tool/litert_lm_chat_features_smoke.dart',
            context.modelPath!,
            'cpu',
          ],
          environment: const {
            'LITERT_LM_TOKENIZER_FIXTURE': 'qwen3-0.6b',
            'LITERT_LM_AUDIO_PATH': '',
            'LITERT_LM_AUDIO_EXPECTED_TEXT': '',
            'LITERT_LM_IMAGE_PATH': '',
          },
          description: 'Qwen3 exact Unicode decode and CPU chat campaign',
          foregroundStdoutEncoding: utf8,
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'qwen3-litert-gpu-unicode',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Check known Qwen3 artifacts for split-token decoding and first-request GPU Unicode.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        _prepareValidationPackage(context),
        LocalE2eCommandStep(
          workingDirectory:
              '${context.projectRoot}/packages/llamadart_validation',
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '-r',
            'expanded',
            'test/qwen3_litert_gpu_unicode_test.dart',
          ],
          environment: {
            'LITERT_LM_QWEN3_UNICODE_MODEL': _projectPath(
              context.projectRoot,
              context.modelPath!,
            ),
          },
          description:
              'Qwen3 exact split-token decode and first-request Unicode generation',
          foregroundStdoutEncoding: utf8,
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-json-schema',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Qualify native JSON Schema chat on a fixed Qwen3 or Gemma 4 model with --backend cpu or gpu.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/litert_lm_json_schema_e2e_test.dart',
          ],
          environment: {
            'LITERT_LM_MODEL': context.modelPath ?? '',
            'LITERT_LM_BACKEND': context.backend,
          },
          description: 'Native schema enforcement, contract and lifecycle',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-tool-constraints',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Verify probe-gated native tool-call constraints on Gemma 4 E2B and Qwen3 with --backend cpu or gpu.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: const [
            'test',
            '-p',
            'vm',
            '-j',
            '1',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/litert_lm_tool_constraints_e2e_test.dart',
          ],
          environment: {
            'LITERT_LM_MODEL': context.modelPath ?? '',
            'LITERT_LM_BACKEND': context.backend,
          },
          description: 'Probe-gated native tool-call constraints and refusals',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'litert-lm-chat-features-smoke',
      group: LocalE2eScenarioGroup.dartLocalOnly,
      description:
          'Run real LiteRT-LM chat, thinking, tool-call, and optional media smoke.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final arguments = <String>[
          'run',
          'tool/litert_lm_chat_features_smoke.dart',
        ];
        if (context.modelPath != null) {
          arguments.add(context.modelPath!);
          arguments.add(context.backend);
        }
        return [
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: arguments,
            environment: {
              'LITERT_LM_AUDIO_PATH': context.audioPath ?? '',
              'LITERT_LM_AUDIO_EXPECTED_TEXT':
                  context.audioPath != null && context.expectProvided
                  ? context.expect
                  : '',
            },
            description: 'LiteRT-LM chat feature smoke',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'chat-app-model-cache',
      group: LocalE2eScenarioGroup.flutterDevice,
      description: 'Run chat app model/mmproj download-cache-load E2E.',
      requiresDevice: true,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'integration_test/model_cache_mmproj_e2e_test.dart',
            '-d',
            context.device,
          ],
          description: 'Flutter chat app model cache E2E',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-litert-reload-memory',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Log per-step memory across LiteRT-LM engine create/delete loops '
          'and fail when deletes leave memory that accumulates.',
      requiresDevice: true,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'integration_test/litert_lm_reload_memory_e2e_test.dart',
            '-d',
            context.device,
            if (context.modelPath != null)
              '--dart-define=LITERT_RELOAD_MODEL=${context.modelPath}',
          ],
          description: 'Flutter chat app LiteRT-LM reload memory E2E',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-litert-json-schema',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Qualify native LiteRT-LM JSON Schema output on a device with a '
          'fixed Qwen3 or Gemma 4 model; --model-path is a path the app can '
          'read or an http(s) URL it downloads.',
      requiresDevice: true,
      stepsBuilder: (context) {
        final model = context.modelPath!;
        final remote = _isRemoteModel(model);
        return [
          LocalE2eCommandStep(
            workingDirectory: context.chatAppDir,
            executable: 'flutter',
            arguments: [
              'test',
              '--run-skipped',
              '-t',
              'local-only',
              'integration_test/litert_lm_json_schema_e2e_test.dart',
              '-d',
              context.device,
              '--dart-define=${remote ? 'LITERT_LM_MODEL_URL' : 'LITERT_LM_MODEL'}=$model',
              '--dart-define=LITERT_LM_BACKEND=${context.backend}',
            ],
            description: 'Flutter chat app native JSON Schema E2E',
          ),
        ];
      },
    ),
    LocalE2eScenario(
      name: 'chat-app-litert-usage',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Qualify native LiteRT-LM per-request usage with the pinned Gemma 4 '
          'E2B model on CPU and Android GPU. Confirm OpenCL in the native '
          'log. getBackendName() reports only the selected backend.',
      requiresDevice: true,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'integration_test/litert_lm_usage_e2e_test.dart',
            '-d',
            context.device,
            if (context.modelPath != null)
              '--dart-define=LITERT_LM_MODEL=${context.modelPath}',
          ],
          description: 'LiteRT-LM CPU and GPU usage E2E',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-litert-read-only-bundle',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Load a LiteRT-LM bundle from a mode-555 directory with no cache '
          'directory configured, named with and without .litertlm, and '
          'require that nothing is written there.',
      requiresDevice: true,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'integration_test/litert_lm_read_only_bundle_e2e_test.dart',
            '-d',
            context.device,
            if (context.modelPath != null)
              '--dart-define=LITERT_READ_ONLY_MODEL=${context.modelPath}',
          ],
          description: 'Flutter chat app LiteRT-LM read-only bundle E2E',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-text-image-coexistence',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Generate llama.cpp text, a stable_diffusion image, the same text '
          'and the same image again in one process, and require the reply '
          'and the image to be unchanged.',
      requiresDevice: true,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'integration_test/text_image_coexistence_e2e_test.dart',
            '-d',
            context.device,
          ],
          description: 'Flutter chat app text and image coexistence E2E',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-image-settings-comparison',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Time and measure the peak memory of SDXS and SD-Turbo (with and '
          'without TAESD) images with the automatic attention and VAE '
          'settings and with them turned off, in one process (#805).',
      requiresDevice: true,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'integration_test/image_settings_comparison_e2e_test.dart',
            '-d',
            context.device,
          ],
          description: 'Flutter chat app image settings comparison',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-micro-batch-sweep',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Answer history and tool prompts at the default and at explicit '
          'micro-batch sizes in one process, and record the Android Vulkan '
          'prompt cap decision with the Vulkan device facts.',
      requiresDevice: true,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'integration_test/micro_batch_sweep_e2e_test.dart',
            '-d',
            context.device,
            if (context.modelPath != null)
              '--dart-define=MICRO_BATCH_SWEEP_MODEL=${context.modelPath}',
          ],
          description: 'Flutter chat app micro-batch sweep E2E',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-macos-quit',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Quit the macOS chat app Runner through each AppKit path with '
          'models loaded on Metal and nothing disposed, and after a hot '
          'restart, and require exit status 0 and no crash report.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/macos_quit_e2e_test.dart',
          ],
          environment: {'MACOS_QUIT_CHAT_MODEL': context.modelPath!},
          description: 'Flutter macOS quit with models loaded',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-flutter-active-shutdown',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Quit a real macOS or Linux Flutter engine during native load and '
          'generation; verify native call completion, host callbacks and C output.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: const [
            'test',
            '--run-skipped',
            '-t',
            'local-only',
            'test/flutter_shutdown_e2e_test.dart',
          ],
          environment: {'MACOS_QUIT_CHAT_MODEL': context.modelPath!},
          description: 'Flutter host shutdown during active native work',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-flutter-image-shutdown',
      group: LocalE2eScenarioGroup.flutterDevice,
      description:
          'Quit a real macOS or Linux Flutter engine during image load and '
          'sampling; await image startup/disposal, host callbacks and C output.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.chatAppDir,
          executable: 'flutter',
          arguments: const [
            'test',
            '--no-pub',
            '--run-skipped',
            '-t',
            'local-only',
            'test/flutter_image_shutdown_e2e_test.dart',
          ],
          environment: {'MACOS_QUIT_CHAT_MODEL': context.modelPath!},
          description: 'Flutter host shutdown during image load and sampling',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-web-production-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Test the exact production-root build with mock and real GGUF smokes.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'bash',
          arguments: [
            context.skipBuild
                ? 'scripts/validate_chat_app_web_build.sh'
                : 'scripts/build_chat_app_web.sh',
          ],
          environment: const {'CHAT_APP_BASE_HREF': '/'},
          description: 'Build or validate the production-root artifact',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/serve_static_with_headers.dart',
            '--directory',
            'example/chat_app/build/web',
            '--port',
            '${context.port}',
            '--coep',
            'require-corp',
          ],
          description: 'Serve the unchanged production artifact at root',
          background: true,
          waitForPort: context.port,
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/serve_static_with_headers.dart',
            '--directory',
            '.',
            '--port',
            '${context.port + 1}',
            '--cors-origin',
            'http://127.0.0.1:${context.port}',
          ],
          description:
              'Serve the tiny test model separately from deployable files',
          background: true,
          waitForPort: context.port + 1,
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: context.python,
          arguments: [
            'tool/testing/playwright_chat_app_mock_smoke.py',
            'http://127.0.0.1:${context.port}/?llamadart_mock_bridge=echo',
          ],
          description: 'Run deterministic mock smoke on the production layout',
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: context.python,
          arguments: [
            'tool/testing/playwright_chat_app_real_model_smoke.py',
            'http://127.0.0.1:${context.port}/',
            '--model-url',
            context.modelUrl ??
                'http://127.0.0.1:${context.port + 1}/.dart_tool/test_models/stories15M.gguf',
            '--allow-any-response',
            '--expect-penalty-prompt-tokens-probe',
            '--expect-penalty-prompt-tokens-option',
            'absent',
          ],
          description:
              'Run real worker/GGUF smoke on the same production artifact',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-web-real-model-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Build chat_app web and run the real-model Playwright smoke; '
          'plain chat must run without a penaltyPromptTokens option and the '
          'probe must report it.',
      requiresDevice: false,
      stepsBuilder: (context) => _webRealModelSmokeSteps(context, const [
        '--expect-penalty-prompt-tokens-probe',
        '--expect-penalty-prompt-tokens-option',
        'absent',
      ]),
    ),
    LocalE2eScenario(
      name: 'chat-app-web-tool-penalty-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Build chat_app web and run a ToolChoice.auto weather chat on a '
          'tool-capable --model-url; the app must call getWeather for Paris '
          'and return the result to the model, and the completion must carry '
          'an eager grammar with no triggers and omit penaltyPromptTokens.',
      requiresDevice: false,
      stepsBuilder: (context) => _webRealModelSmokeSteps(context, const [
        '--tools',
        '--prompt',
        'What is the weather in Paris right now?',
        '--max-tokens',
        '128',
        '--context-size',
        '2048',
        '--expect-tool-call',
        'getWeather',
        '--expect-tool-argument',
        'city=Paris',
        '--expect-tool-result',
        'thunderstorms',
        '--expect-penalty-prompt-tokens-probe',
        '--expect-penalty-prompt-tokens-option',
        'absent',
        '--expect-eager-grammar',
      ], defaultExpect: '12'),
    ),
    LocalE2eScenario(
      name: 'chat-app-web-speech-to-text-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Build chat_app web and transcribe a selected WAV, MP3 or FLAC with '
          'Qwen3-ASR; a WAV also drives the fake microphone.',
      requiresDevice: false,
      stepsBuilder: (context) =>
          _webSpeechToTextSteps(context, const ['--gpu-layers', '0']),
    ),
    LocalE2eScenario(
      name: 'chat-app-web-speech-to-text-webgpu-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Transcribe with Qwen3-ASR on the WebGPU backend; isGpuActive() '
          'must report true.',
      requiresDevice: false,
      stepsBuilder: (context) => _webSpeechToTextSteps(context, const [
        '--backend-index',
        '0',
        '--gpu-layers',
        '99',
        '--expect-gpu-active',
        'true',
      ]),
    ),
    LocalE2eScenario(
      name: 'chat-app-web-speech-to-text-mem64-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Transcribe with Qwen3-ASR on the CPU backend and the mem64 core; '
          'the loaded core must be wasm64.',
      requiresDevice: false,
      stepsBuilder: (context) => _webSpeechToTextSteps(context, const [
        '--gpu-layers',
        '0',
        '--mem64',
        '--expect-gpu-active',
        'false',
        '--expect-core-variant',
        'wasm64',
      ]),
    ),
    LocalE2eScenario(
      name: 'chat-app-web-speech-to-text-webgpu-mem64-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Transcribe with Qwen3-ASR on the WebGPU backend and the mem64 '
          'core; isGpuActive() must report true and the core wasm64.',
      requiresDevice: false,
      stepsBuilder: (context) => _webSpeechToTextSteps(context, const [
        '--backend-index',
        '0',
        '--gpu-layers',
        '99',
        '--mem64',
        '--expect-gpu-active',
        'true',
        '--expect-core-variant',
        'wasm64',
      ]),
    ),
    LocalE2eScenario(
      name: 'chat-app-web-microphone-lifecycle',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Drive the Web microphone recorder through a denied permission, '
          'discard, a too-short take and an ended track; each case must show '
          'its message and release the microphone.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        _prepareChatAppWebBuild(context),
        _serveRepoRoot(context),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: context.python,
          arguments: [
            'tool/testing/playwright_chat_app_microphone_lifecycle.py',
            context.webBuildUrl,
            '--model-url',
            context.modelUrl ?? context.defaultQwen3AsrWebModelUrl,
            '--mmproj-url',
            context.mmprojUrl ?? context.defaultQwen3AsrWebMmprojUrl,
            '--speech-audio-path',
            context.audioPath!,
            '--reference',
            context.expect,
            '--load-timeout-ms',
            '${40 * 60 * 1000}',
            '--response-timeout-ms',
            '${10 * 60 * 1000}',
          ],
          description: 'Run Playwright Web microphone lifecycle checks',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-web-text-to-speech-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Build chat_app web, synthesize Qwen3-TTS audio, autoplay it, and '
          'export a validated WAV.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final steps = <LocalE2eCommandStep>[_prepareChatAppWebBuild(context)];
        steps.addAll([
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'tool/testing/serve_static_with_headers.dart',
              '--directory',
              '.',
              '--port',
              '${context.port}',
            ],
            description: 'Serve repo root with COOP/COEP headers',
            background: true,
            waitForPort: context.port,
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: context.python,
            arguments: [
              'tool/testing/playwright_chat_app_text_to_speech_smoke.py',
              context.webBuildUrl,
              '--model-url',
              context.modelUrl ?? context.defaultQwen3TtsWebModelUrl,
              '--mmproj-url',
              context.mmprojUrl ?? context.defaultQwen3TtsWebMmprojUrl,
              if (context.audioPath != null) ...[
                '--speaker-audio-path',
                context.audioPath!,
              ],
            ],
            description: 'Run Playwright Qwen3-TTS Web speech smoke',
          ),
        ]);
        return steps;
      },
    ),
    LocalE2eScenario(
      name: 'chat-app-web-image-generation',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Build chat_app web with the opt-in image assets (--image), open '
          'its image screen on WebGPU in a cross-origin isolated Chromium '
          'page and generate SDXS images; --model-path serves the SDXS GGUF '
          'in place of its Hugging Face URL and needs a WebGPU adapter.',
      requiresDevice: false,
      stepsBuilder: (context) => [
        _prepareChatAppWebBuild(context, image: true),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: 'dart',
          arguments: [
            'tool/testing/serve_static_with_headers.dart',
            '--directory',
            '.',
            '--port',
            '${context.port}',
            '--coep',
            'require-corp',
            '--cors-origin',
            '*',
          ],
          description: 'Serve repo root with COOP/COEP headers',
          background: true,
          waitForPort: context.port,
        ),
        LocalE2eCommandStep(
          workingDirectory: context.projectRoot,
          executable: context.python,
          arguments: [
            'tool/testing/playwright_chat_app_image_generation.py',
            context.webBuildUrl,
            '--model-path',
            context.modelPath!,
          ],
          description: 'Generate SDXS images through the chat app image screen',
        ),
      ],
    ),
    LocalE2eScenario(
      name: 'chat-app-web-mock-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Build chat_app web and run the deterministic mock-bridge smoke.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final steps = <LocalE2eCommandStep>[_prepareChatAppWebBuild(context)];
        final smokeArguments = <String>[
          'tool/testing/playwright_chat_app_mock_smoke.py',
          '${context.webBuildUrl}?llamadart_mock_bridge=echo',
        ];
        if (context.modelUrl != null) {
          smokeArguments.addAll(['--model-url', context.modelUrl!]);
        }
        steps.addAll([
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'tool/testing/serve_static_with_headers.dart',
              '--directory',
              '.',
              '--port',
              '${context.port}',
            ],
            description: 'Serve repo root with COOP/COEP headers',
            background: true,
            waitForPort: context.port,
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: context.python,
            arguments: smokeArguments,
            description: 'Run Playwright mock-bridge chat app smoke',
          ),
        ]);
        return steps;
      },
    ),
    LocalE2eScenario(
      name: 'chat-app-web-litert-gemma4-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description: 'Build chat_app web and run Gemma 4 through LiteRT-LM JS.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final steps = <LocalE2eCommandStep>[_prepareChatAppWebBuild(context)];
        steps.addAll([
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'tool/testing/serve_static_with_headers.dart',
              '--directory',
              '.',
              '--port',
              '${context.port}',
            ],
            description: 'Serve repo root with COOP/COEP headers',
            background: true,
            waitForPort: context.port,
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: context.python,
            arguments: [
              'tool/testing/playwright_chat_app_real_model_smoke.py',
              context.webBuildUrl,
              '--model-url',
              context.modelUrl ?? context.defaultLiteRtLmWebModelUrl,
              '--prompt',
              'What is 2+2? Answer with only the number.',
              '--expect',
              context.expect,
              '--response-source',
              'litert',
              '--backend-index',
              '2',
              '--gpu-layers',
              '999',
              '--context-size',
              '8192',
              '--max-tokens',
              '16',
              '--penalty',
              '1.1',
              '--load-timeout-ms',
              '${40 * 60 * 1000}',
              '--response-timeout-ms',
              '${10 * 60 * 1000}',
              if (context.browser == 'safari') ...['--browser', 'safari'],
            ],
            description: 'Run Playwright Gemma 4 LiteRT-LM web smoke',
          ),
        ]);
        return steps;
      },
    ),
    LocalE2eScenario(
      name: 'chat-app-web-gemma4-webgpu-smoke',
      group: LocalE2eScenarioGroup.webSmoke,
      description:
          'Build chat_app web and run Gemma 4 E2B (text-only) through '
          'WebGPU/llama.cpp with the mem64 core.',
      requiresDevice: false,
      stepsBuilder: (context) {
        final steps = <LocalE2eCommandStep>[_prepareChatAppWebBuild(context)];
        steps.addAll([
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: 'dart',
            arguments: [
              'tool/testing/serve_static_with_headers.dart',
              '--directory',
              '.',
              '--port',
              '${context.port}',
            ],
            description: 'Serve repo root with COOP/COEP headers',
            background: true,
            waitForPort: context.port,
          ),
          LocalE2eCommandStep(
            workingDirectory: context.projectRoot,
            executable: context.python,
            arguments: [
              'tool/testing/playwright_chat_app_real_model_smoke.py',
              context.webBuildUrl,
              '--model-url',
              context.modelUrl ?? context.defaultGemma4WebGpuModelUrl,
              '--prompt',
              'What is 2+2? Answer with only the number.',
              '--expect',
              context.expect,
              // WebGPU/llama.cpp backend (LiteRT-LM is index 2).
              '--backend-index',
              '1',
              '--gpu-layers',
              '0',
              // Bounded context for the large model per AGENTS.md guidance.
              '--context-size',
              '2048',
              '--max-tokens',
              '16',
              // Force the mem64 core: Gemma 4 E2B exceeds the wasm32 ceiling.
              '--mem64',
              '--load-timeout-ms',
              '${40 * 60 * 1000}',
              '--response-timeout-ms',
              '${10 * 60 * 1000}',
            ],
            description: 'Run Playwright Gemma 4 WebGPU (mem64) web smoke',
          ),
        ]);
        return steps;
      },
    ),
  ];
}

/// Runs a foreground step without letting malformed diagnostics hide its exit
/// code. Explicit stdout codecs remain strict for controlled output protocols.
Future<ProcessResult> runLocalE2eForegroundStep(
  LocalE2eCommandStep step,
) async {
  final temp = step.isolateSystemTemp
      ? await Directory.systemTemp.createTemp('llamadart_local_e2e_')
      : null;
  final environment = {
    ...step.environment,
    if (temp != null)
      if (Platform.isWindows) ...{
        'TEMP': temp.path,
        'TMP': temp.path,
      } else
        'TMPDIR': temp.path,
  };
  try {
    if (step.inheritStdio) {
      final process = await Process.start(
        step.executable,
        step.arguments,
        workingDirectory: step.workingDirectory,
        environment: environment.isEmpty ? null : environment,
        mode: ProcessStartMode.inheritStdio,
      );
      return ProcessResult(process.pid, await process.exitCode, '', '');
    }
    final diagnostics = Platform.isWindows
        ? systemEncoding
        : const Utf8Codec(allowMalformed: true);
    return await Process.run(
      step.executable,
      step.arguments,
      workingDirectory: step.workingDirectory,
      environment: environment.isEmpty ? null : environment,
      runInShell: false,
      stdoutEncoding: step.foregroundStdoutEncoding == systemEncoding
          ? diagnostics
          : step.foregroundStdoutEncoding,
      stderrEncoding: diagnostics,
    );
  } finally {
    await temp?.delete(recursive: true);
  }
}

final _safariProbeAuthority = RegExp(
  r'^https?://([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(?::([0-9]{1,5}))?(?=[/?]|$)',
  caseSensitive: false,
);
final _forbiddenSafariProbeUrlCharacter = RegExp(r'[^!-~]|[@#\\]');
final _overlongSafariProbeIpv6Group = RegExp(r'[0-9A-Fa-f]{5,}');
final _paddedSafariProbeIpv4Octet = RegExp(r'[:.]0[0-9]+(?=\.|\])');

bool _isAllowedSafariCacheProbeUrl(String value) {
  // Match the original text so URI normalization cannot hide a forbidden
  // character or turn an encoded query into an allowlisted one.
  if (_forbiddenSafariProbeUrlCharacter.hasMatch(value)) return false;
  final authority = _safariProbeAuthority.firstMatch(value);
  if (authority == null) return false;
  final host = authority[1]!;
  if (host.startsWith('[')) {
    if (_overlongSafariProbeIpv6Group.hasMatch(host) ||
        (host.contains('.') && _paddedSafariProbeIpv4Octet.hasMatch(host))) {
      return false;
    }
    // The Dart parser keeps the decision independent of the host OS.
    try {
      Uri.parseIPv6Address(host.substring(1, host.length - 1));
    } on FormatException {
      return false;
    } on ArgumentError {
      // Too many IPv6 groups around "::" can trigger a RangeError.
      return false;
    }
  }
  if (authority[2] case final port?) {
    final number = int.parse(port);
    if (number < 1 || number > 65535) return false;
  }
  final queryStart = value.indexOf('?', authority.end);
  return queryStart < 0 ||
      const {
        'download=true',
        'download=1',
      }.contains(value.substring(queryStart + 1).toLowerCase());
}

Future<LocalE2eResult> runLocalE2e(
  List<String> args, {
  String? projectRoot,
  Map<String, String>? environment,
  Future<void> Function(int port)? portAvailabilityCheck,
  Future<void> Function(int port, Process owner)? portReadinessWait,
  Future<ProcessResult> Function(LocalE2eCommandStep step)? foregroundStepRun,
  LocalE2eDisplayShell? displayShell,
}) async {
  final parsed = _ParsedArgs.parse(args);
  if (parsed.help) {
    return LocalE2eResult(0, stdout: _usage());
  }

  final root = projectRoot ?? Directory.current.path;
  final scenarios = buildLocalE2eScenarios(projectRoot: root);
  if (parsed.list) {
    return LocalE2eResult(0, stdout: _formatScenarioList(scenarios));
  }

  final scenarioName = parsed.scenario;
  if (scenarioName == null || scenarioName.isEmpty) {
    return LocalE2eResult(
      64,
      stderr: 'Missing --scenario. Use --list to inspect scenarios.\n',
    );
  }

  final scenario = scenarios.cast<LocalE2eScenario?>().firstWhere(
    (candidate) => candidate?.name == scenarioName,
    orElse: () => null,
  );
  if (scenario == null) {
    return LocalE2eResult(
      64,
      stderr:
          'Unknown local E2E scenario: $scenarioName\nUse --list to inspect scenarios.\n',
    );
  }
  if (scenario.name == _tensorG6NpuScenario && !parsed.dryRun) {
    return const LocalE2eResult(
      64,
      stderr:
          'Use --dry-run with --device <adb-serial>, --model-path <locked-model> '
          'and --kit <audited-kit> to print the local Tensor G6 procedure. '
          'Run the printed commands on an API 37+ Tensor G6 device.\n',
    );
  }
  if (scenario.name == _androidHexagonScenario &&
      !parsed.dryRun &&
      parsed.kitPath == null) {
    return const LocalE2eResult(
      64,
      stderr:
          'Supply --kit <directory containing the pinned Hexagon archive>.\n',
    );
  }
  if (scenario.name == _studioGemma4TtftScenario && !parsed.dryRun) {
    final env = environment ?? Platform.environment;
    if ([
      'STUDIO_FLUTTER_SDK',
      'ANDROID_HOME',
    ].any((name) => env[name]?.trim().isNotEmpty != true)) {
      return const LocalE2eResult(
        64,
        stderr:
            'Set STUDIO_FLUTTER_SDK to the pinned Studio Flutter SDK and ANDROID_HOME to the Android SDK.\n',
      );
    }
  }
  if (scenario.name == 'openvino-npu-smoke' && !parsed.dryRun) {
    if (!Platform.isLinux || Abi.current() != Abi.linuxX64) {
      return const LocalE2eResult(
        64,
        stderr: 'openvino-npu-smoke requires Linux x64.\n',
      );
    }
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        !File(parsed.modelPath!).existsSync() ||
        !Directory(env['LLAMADART_OPENVINO_CACHE'] ?? '').existsSync() ||
        !File(env['LLAMADART_OPENVINO_ORACLE'] ?? '').existsSync()) {
      return const LocalE2eResult(
        64,
        stderr:
            'openvino-npu-smoke requires a local --model-path, '
            'LLAMADART_OPENVINO_CACHE and LLAMADART_OPENVINO_ORACLE.\n',
      );
    }
  }
  if (scenario.name == 'native-default-consumer-aot' && !parsed.dryRun) {
    final env = environment ?? Platform.environment;
    final sha = env['LLAMADART_DEFAULT_AOT_EXPECTED_SHA'] ?? '';
    final tag = env['LLAMADART_DEFAULT_AOT_EXPECTED_NATIVE_TAG'];
    const supportedTags = [
      'v0.8.0-2',
      'v0.8.0-3',
      'v0.9.0',
      'v1.0.0',
      'v1.0.0-1',
      'v1.0.0-2',
      'v1.0.0-3',
      'v1.0.0-4',
      'v1.1.0',
      'v1.1.0-1',
      'v1.1.0-2',
      'v1.1.0-3',
      'v1.1.0-4',
      'v1.1.0-5',
      'v1.1.0-6',
      'v1.1.1',
      'v1.1.1-1',
      'v1.1.1-2',
      'v1.1.1-3',
      'v1.1.1-4',
      'v1.1.1-5',
      'v1.1.1-6',
      'v1.2.0',
      'v1.2.0-1',
      'v1.2.0-2',
      'v1.2.0-3',
      'v1.2.0-5',
      'v1.2.0-6',
      'v1.2.0-7',
      'v1.2.0-8',
      'v1.3.0',
    ];
    if (sha.length != 40 ||
        !RegExp(r'^[0-9a-f]{40}$').hasMatch(sha) ||
        sha == '0000000000000000000000000000000000000000' ||
        !supportedTags.contains(tag) ||
        (env['LLAMADART_DEFAULT_AOT_MODEL_PATH'] ?? '').trim().isEmpty ||
        (env['LLAMADART_DEFAULT_AOT_OUTPUT_ROOT'] ?? '').trim().isEmpty) {
      return LocalE2eResult(
        64,
        stderr:
            'native-default-consumer-aot requires '
            'LLAMADART_DEFAULT_AOT_EXPECTED_SHA (full lowercase commit), '
            'LLAMADART_DEFAULT_AOT_EXPECTED_NATIVE_TAG (${supportedTags.join(', ')}), '
            'LLAMADART_DEFAULT_AOT_MODEL_PATH and '
            'LLAMADART_DEFAULT_AOT_OUTPUT_ROOT (fresh output). '
            'The expected tag must match the checked-in pin. '
            'v0.8.0-2 is pipeline-only.\n',
      );
    }
  }
  if (parsed.browser case final browser? when _isWebDriverBrowser(browser)) {
    if (_dartWebE2eScenarios.contains(scenario.name)) {
      return LocalE2eResult(
        64,
        stderr:
            '--browser $browser is not supported by ${scenario.name}: '
            'package:test pages are never cross-origin isolated, so the '
            'WebGPU bridge cannot load its pthread core in $browser. Use '
            'chat-app-web-real-model-smoke, which serves '
            'Cross-Origin-Embedder-Policy: require-corp.\n',
      );
    }
  }
  if (parsed.browser case final browser?
      when !const [
            'litert-lm-web-text-history',
            'chat-app-web-litert-gemma4-smoke',
            'chat-app-web-real-model-smoke',
          ].contains(scenario.name) ||
          !const ['chrome', 'safari', 'firefox'].contains(browser) ||
          (browser == 'firefox' &&
              scenario.name != 'chat-app-web-real-model-smoke')) {
    return const LocalE2eResult(
      64,
      stderr:
          '--browser chrome or safari applies only to litert-lm-web-text-history '
          'and chat-app-web-litert-gemma4-smoke; chat-app-web-real-model-smoke '
          'also accepts firefox.\n',
    );
  }
  const webGpuSmokeScenarios = {
    'chat-app-web-real-model-smoke',
    'web-single-thread-core',
    'web-js-backed-model-staging',
    _safariCacheWarmReload,
  };
  if (webGpuSmokeScenarios.contains(scenario.name) &&
      parsed.backendProvided &&
      !const ['cpu', 'webgpu'].contains(parsed.backend)) {
    return LocalE2eResult(
      64,
      stderr: '${scenario.name} requires --backend cpu or webgpu.\n',
    );
  }
  if (!webGpuSmokeScenarios.contains(scenario.name) &&
      parsed.backend == 'webgpu') {
    return LocalE2eResult(
      64,
      stderr:
          '--backend webgpu applies only to chat-app-web-real-model-smoke, '
          'web-single-thread-core, web-js-backed-model-staging and '
          '$_safariCacheWarmReload; '
          '${scenario.name} does not accept it.\n',
    );
  }
  if (const [
        'litert-lm-web-text-history',
        'litert-lm-web-thinking',
        'litert-lm-web-tool-calling',
        'litert-lm-web-truncation',
      ].contains(scenario.name) &&
      !const ['cpu', 'gpu'].contains(parsed.backend)) {
    return LocalE2eResult(
      64,
      stderr: '--backend cpu or gpu is required for ${scenario.name}.\n',
    );
  }
  if (scenario.name == 'litert-lm-web-media') {
    if (parsed.backend != 'gpu') {
      return const LocalE2eResult(
        64,
        stderr: '--backend gpu is required for litert-lm-web-media.\n',
      );
    }
    if (parsed.expectProvided &&
        !const [
          'text-only',
          'old-runtime',
          'old-runtime-0.20.0',
          'audio-text-only',
          'audio-old-runtime',
          'audio-old-runtime-0.20.0',
          'audio-cpu-only',
        ].contains(parsed.expect)) {
      return const LocalE2eResult(
        64,
        stderr:
            '--expect must be text-only, old-runtime, old-runtime-0.20.0, '
            'audio-text-only, audio-old-runtime, audio-old-runtime-0.20.0 '
            'or audio-cpu-only for litert-lm-web-media.\n',
      );
    }
    if (parsed.audioPath case final audio?
        when !audio.endsWith('.wav') || parsed.expectProvided) {
      return const LocalE2eResult(
        64,
        stderr:
            'litert-lm-web-media needs a WAV --audio-path without --expect.\n',
      );
    }
  }
  if (scenario.name == 'litert-lm-web-speculative' && parsed.backend != 'gpu') {
    return const LocalE2eResult(
      64,
      stderr: '--backend gpu is required for litert-lm-web-speculative.\n',
    );
  }
  final hasSafariServerOptions =
      parsed.serveOnly ||
      parsed.host != null ||
      parsed.tlsCert != null ||
      parsed.tlsKey != null;
  if (scenario.name == _safariCacheWarmReload) {
    final paths = [parsed.modelPath, parsed.mmprojPath];
    final urls = [parsed.modelUrl, parsed.mmprojUrl];
    final bothPaths =
        paths.every((path) => path?.isNotEmpty == true) &&
        urls.every((url) => url == null);
    final bothUrls =
        urls.every((url) => url?.isNotEmpty == true) &&
        paths.every((path) => path == null);
    if (!bothPaths && !bothUrls) {
      return const LocalE2eResult(
        64,
        stderr:
            'Provide --model-path and --mmproj-path, or '
            '--model-url and --mmproj-url.\n',
      );
    }
    if (bothUrls) {
      for (final value in urls) {
        if (!_isAllowedSafariCacheProbeUrl(value!)) {
          return const LocalE2eResult(
            64,
            stderr:
                'Safari cache probe URLs must be public HTTP(S) URLs '
                'without credentials or fragments. The only allowed query '
                'is ?download=true or ?download=1.\n',
          );
        }
      }
    }
    if (hasSafariServerOptions && !parsed.serveOnly ||
        (parsed.tlsCert == null) != (parsed.tlsKey == null)) {
      return const LocalE2eResult(
        64,
        stderr:
            '--host, --tls-cert and --tls-key require --serve-only. '
            'Pass both TLS options together.\n',
      );
    }
  } else if (hasSafariServerOptions) {
    return const LocalE2eResult(
      64,
      stderr:
          '--serve-only, --host, --tls-cert and --tls-key apply only to '
          '$_safariCacheWarmReload.\n',
    );
  }
  if (parsed.mmprojPath != null && parsed.modelPath == null) {
    return LocalE2eResult(64, stderr: '--mmproj-path requires --model-path.\n');
  }
  if (parsed.imagePath != null && parsed.mmprojPath == null) {
    return LocalE2eResult(64, stderr: '--image-path requires --mmproj-path.\n');
  }
  if (parsed.configPath != null && parsed.headPath == null) {
    return LocalE2eResult(64, stderr: '--config-path requires --head-path.\n');
  }
  if (parsed.headPath != null && scenario.name != 'decision-model-smoke') {
    return LocalE2eResult(
      64,
      stderr: '--head-path is not supported by ${scenario.name}.\n',
    );
  }
  if (scenario.name == 'validation-multimodal-chat' &&
      parsed.backendProvided &&
      parsed.backend != 'cpu') {
    return const LocalE2eResult(
      64,
      stderr: 'validation-multimodal-chat requires the locked CPU backend.\n',
    );
  }
  if (scenario.name == 'validation-speech-nemotron-omni-stt' &&
      parsed.backendProvided &&
      parsed.backend != 'metal') {
    return const LocalE2eResult(
      64,
      stderr: 'validation-speech-nemotron-omni-stt requires --backend metal.\n',
    );
  }
  if ((scenario.name == 'desktop-video-smoke' ||
          scenario.name == 'tool-result-image-smoke' ||
          scenario.name == 'tool-result-audio-smoke') &&
      (parsed.modelPath == null || parsed.mmprojPath == null)) {
    return LocalE2eResult(
      64,
      stderr:
          '--model-path and --mmproj-path are required for ${scenario.name}.\n',
    );
  }
  if (scenario.name == 'decision-model-smoke' &&
      (parsed.modelPath == null || parsed.headPath == null)) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path and --head-path are required for decision-model-smoke.\n',
    );
  }
  if (scenario.name == 'nemotron-decision-smoke' ||
      scenario.name == 'clef-decision-smoke') {
    if (parsed.modelPath == null) {
      return LocalE2eResult(
        64,
        stderr: '--model-path is required for ${scenario.name}.\n',
      );
    }
    if (parsed.backendProvided && parsed.backend != 'metal') {
      return LocalE2eResult(
        64,
        stderr: '${scenario.name} requires --backend metal.\n',
      );
    }
  }
  if (scenario.name == 'lfm3-d1-decision-smoke' ||
      scenario.name == 'letter-code-decision-smoke') {
    if (parsed.modelPath == null) {
      return LocalE2eResult(
        64,
        stderr: '--model-path is required for ${scenario.name}.\n',
      );
    }
    if (parsed.backendProvided &&
        !const ['cpu', 'metal'].contains(parsed.backend)) {
      return LocalE2eResult(
        64,
        stderr: '${scenario.name} requires --backend cpu or metal.\n',
      );
    }
  }
  if ((scenario.name == 'litert-lm-json-schema' ||
          scenario.name == 'litert-lm-tool-constraints' ||
          scenario.name == 'chat-app-litert-json-schema') &&
      parsed.modelPath == null) {
    return LocalE2eResult(
      64,
      stderr: '--model-path is required for ${scenario.name}.\n',
    );
  }
  // The URL is printed and compiled into the app, so it must carry no secret;
  // a URL that does not parse cannot be checked, so it is refused too.
  if (scenario.name == 'chat-app-litert-json-schema' &&
      _isRemoteModel(parsed.modelPath!)) {
    final modelUrl = Uri.tryParse(parsed.modelPath!);
    if (modelUrl == null ||
        modelUrl.userInfo.isNotEmpty ||
        modelUrl.hasQuery ||
        modelUrl.hasFragment) {
      return LocalE2eResult(
        64,
        stderr:
            '${scenario.name} accepts a model URL without credentials, query or '
            'fragment; serve the bundle from a plain URL.\n',
      );
    }
  }
  if ((scenario.name == 'litert-lm-json-schema' ||
          scenario.name == 'litert-lm-tool-constraints' ||
          scenario.name == 'chat-app-litert-json-schema') &&
      (!parsed.backendProvided ||
          (parsed.backend != 'cpu' && parsed.backend != 'gpu'))) {
    return LocalE2eResult(
      64,
      stderr: '${scenario.name} requires --backend cpu or gpu.\n',
    );
  }
  if ((scenario.name == 'qwen3-litert-cpu-unicode' ||
          scenario.name == 'litert-lm-media-preservation' ||
          scenario.name == 'litert-lm-utility-preservation') &&
      parsed.backendProvided &&
      parsed.backend != 'cpu') {
    return LocalE2eResult(
      64,
      stderr: '${scenario.name} requires --backend cpu.\n',
    );
  }
  if (scenario.name == 'qwen3-litert-gpu-unicode' &&
      parsed.backendProvided &&
      parsed.backend != 'gpu') {
    return LocalE2eResult(
      64,
      stderr: '${scenario.name} requires --backend gpu.\n',
    );
  }
  if (scenario.name == 'gguf-chat-features-smoke' && parsed.audioPath != null) {
    return const LocalE2eResult(
      64,
      stderr:
          '--audio-path uses the dedicated gguf-audio-chat-smoke scenario.\n',
    );
  }
  if (scenario.name == 'speech-to-text-stream-smoke' &&
      (environment ?? Platform.environment)['LLAMADART_STT_STREAM_QUALIFY'] ==
          '1' &&
      !const ['cpu', 'cuda'].contains(parsed.backend)) {
    return const LocalE2eResult(
      64,
      stderr:
          'speech-to-text-stream-smoke qualification requires --backend cpu or cuda.\n',
    );
  }
  if (scenario.name == 'macos-mic-asr') {
    if (parsed.modelPath == null ||
        parsed.mmprojPath == null ||
        !const ['voxtral', 'lfm3', 'qwen'].contains(parsed.modelPreset) ||
        (parsed.backendProvided && parsed.backend != 'cpu')) {
      return const LocalE2eResult(
        64,
        stderr:
            'macos-mic-asr requires --model-path, --mmproj-path and '
            '--model-preset voxtral|lfm3|qwen (CPU only).\n',
      );
    }
    if ((parsed.audioPath != null &&
            (!parsed.expectProvided || parsed.expect.trim().isEmpty)) ||
        (parsed.audioPath == null && parsed.expectProvided)) {
      return const LocalE2eResult(
        64,
        stderr:
            'macos-mic-asr accepts --audio-path and --expect together '
            'for simulated replay. Physical capture uses the prompted phrase.\n',
      );
    }
  }
  const audioPathScenarios = <String>{
    'macos-mic-asr',
    'gguf-audio-chat-smoke',
    'speech-to-text-smoke',
    'litert-lm-asr-smoke',
    'litert-lm-asr-preservation',
    'litert-lm-chat-features-smoke',
    'litert-lm-web-media',
    ..._webSpeechToTextScenarios,
    'chat-app-web-text-to-speech-smoke',
  };
  if (parsed.audioPath != null && !audioPathScenarios.contains(scenario.name)) {
    return LocalE2eResult(
      64,
      stderr: '--audio-path is not supported by ${scenario.name}.\n',
    );
  }
  if (scenario.name == 'speech-to-text-smoke') {
    final hasAudioPath = parsed.audioPath?.trim().isNotEmpty ?? false;
    if (parsed.audioPath != null &&
        (!parsed.expectProvided || parsed.expect.trim().isEmpty)) {
      return const LocalE2eResult(
        64,
        stderr: '--audio-path requires a nonempty --expect.\n',
      );
    }
    if (!hasAudioPath && parsed.expectProvided) {
      return const LocalE2eResult(
        64,
        stderr:
            'For speech-to-text-smoke, pass --audio-path with --expect or omit both.\n',
      );
    }
    if (parsed.modelPath == null || parsed.mmprojPath == null) {
      return const LocalE2eResult(
        64,
        stderr:
            '--model-path and --mmproj-path are required for speech-to-text-smoke.\n',
      );
    }
  }
  if (_webSpeechToTextScenarios.contains(scenario.name) &&
      (parsed.audioPath == null ||
          !parsed.expectProvided ||
          parsed.expect.trim().isEmpty)) {
    return LocalE2eResult(
      64,
      stderr:
          '--audio-path and a nonempty --expect are required for '
          '${scenario.name}.\n',
    );
  }
  if (scenario.name == 'chat-app-web-microphone-lifecycle' &&
      !(parsed.audioPath?.toLowerCase().endsWith('.wav') ?? false)) {
    return const LocalE2eResult(
      64,
      stderr:
          'chat-app-web-microphone-lifecycle requires a WAV --audio-path.\n',
    );
  }
  if (scenario.name == 'litert-lm-asr-preservation' &&
      (parsed.modelPath == null ||
          parsed.tokenizerPath == null ||
          parsed.audioPath == null)) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path, --tokenizer-path and --audio-path are required for '
          'litert-lm-asr-preservation.\n',
    );
  }
  if (scenario.name == 'litert-lm-asr-preservation' &&
      parsed.backendProvided &&
      parsed.backend != 'cpu') {
    return const LocalE2eResult(
      64,
      stderr: 'litert-lm-asr-preservation requires --backend cpu.\n',
    );
  }
  if (scenario.name == 'litert-lm-asr-smoke' &&
      (parsed.modelPath == null ||
          parsed.tokenizerPath == null ||
          parsed.audioPath == null ||
          !parsed.expectProvided ||
          parsed.expect.trim().isEmpty)) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path, --tokenizer-path, --audio-path, and a nonempty '
          '--expect are required for litert-lm-asr-smoke.\n',
    );
  }
  if (scenario.name == 'chat-app-web-tool-penalty-smoke' &&
      parsed.allowAnyResponse) {
    return const LocalE2eResult(
      64,
      stderr:
          '--allow-any-response is not supported by '
          'chat-app-web-tool-penalty-smoke: it must observe the tool call.\n',
    );
  }
  if (scenario.name == 'chat-app-web-tool-penalty-smoke' &&
      parsed.modelUrl == null) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-url <tool-capable.gguf> is required for '
          'chat-app-web-tool-penalty-smoke.\n',
    );
  }
  if (scenario.name == 'image-sampling-selectors' && parsed.modelPath == null) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path <checkpoint> is required for image-sampling-selectors.\n',
    );
  }
  if (scenario.name == 'image-custom-sigmas' && parsed.modelPath == null) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path <checkpoint> is required for image-custom-sigmas.\n',
    );
  }
  if (scenario.name == 'image-editing') {
    if (parsed.modelPath == null) {
      return const LocalE2eResult(
        64,
        stderr:
            '--model-path <sd15-or-sd-turbo> is required for image-editing.\n',
      );
    }
    if (!const {'auto', 'cpu', 'metal', 'vulkan'}.contains(parsed.backend)) {
      return const LocalE2eResult(
        64,
        stderr:
            '--backend must be auto, cpu, metal or vulkan for image-editing.\n',
      );
    }
  }
  if ((scenario.name == 'image-generation-smoke' ||
          scenario.name == 'image-sampling-previews' ||
          scenario.name == 'image-seamless-textures' ||
          scenario.name == 'web-image-generation' ||
          scenario.name == 'chat-app-web-image-generation') &&
      parsed.modelPath == null) {
    return LocalE2eResult(
      64,
      stderr: '--model-path <sdxs.gguf> is required for ${scenario.name}.\n',
    );
  }
  if (scenario.name == 'image-local-diffusers') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        env['LLAMADART_DIFFUSERS_SDXS_GGUF']?.trim().isNotEmpty != true ||
        env['LLAMADART_DIFFUSERS_REFERENCE_DIR']?.trim().isNotEmpty != true ||
        env['LLAMADART_DIFFUSERS_NATIVE_RUNTIME']?.trim().isNotEmpty != true ||
        env['LLAMADART_DIFFUSERS_VPRED_DIR']?.trim().isNotEmpty != true ||
        !const {'auto', 'cpu', 'metal', 'vulkan'}.contains(parsed.backend)) {
      return const LocalE2eResult(
        64,
        stderr:
            'image-local-diffusers requires --model-path <model-pair-root>, '
            '--backend auto|cpu|metal|vulkan, LLAMADART_DIFFUSERS_SDXS_GGUF and '
            'LLAMADART_DIFFUSERS_REFERENCE_DIR, LLAMADART_DIFFUSERS_NATIVE_RUNTIME and '
            'LLAMADART_DIFFUSERS_VPRED_DIR. See doc/local_diffusers_directories.md.\n',
      );
    }
  }
  if (scenario.name == 'image-local-diffusers-sd2') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        env['LLAMADART_DIFFUSERS_NATIVE_RUNTIME']?.trim().isNotEmpty != true ||
        env['LLAMADART_DIFFUSERS_SD_TURBO_GGUF']?.trim().isNotEmpty != true ||
        env['LLAMADART_DIFFUSERS_SD2_VPRED_DIR']?.trim().isNotEmpty != true ||
        !const {'auto', 'cpu', 'metal', 'vulkan'}.contains(parsed.backend)) {
      return const LocalE2eResult(
        64,
        stderr:
            'image-local-diffusers-sd2 requires --model-path <sd-turbo-directory>, '
            '--backend auto|cpu|metal|vulkan, LLAMADART_DIFFUSERS_NATIVE_RUNTIME, '
            'LLAMADART_DIFFUSERS_SD_TURBO_GGUF and LLAMADART_DIFFUSERS_SD2_VPRED_DIR. '
            'See doc/local_diffusers_directories.md.\n',
      );
    }
  }
  if (scenario.name == 'image-local-diffusers-sdxl') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        env['LLAMADART_DIFFUSERS_NATIVE_RUNTIME']?.trim().isNotEmpty != true ||
        !const {'auto', 'cpu', 'metal', 'vulkan'}.contains(parsed.backend)) {
      return const LocalE2eResult(
        64,
        stderr:
            'image-local-diffusers-sdxl requires --model-path <animagine-directory>, '
            '--backend auto|cpu|metal|vulkan and LLAMADART_DIFFUSERS_NATIVE_RUNTIME.\n',
      );
    }
  }
  if (scenario.name == 'image-local-diffusers-fp16') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        !const {'auto', 'cpu', 'metal', 'vulkan'}.contains(parsed.backend) ||
        (!parsed.dryRun &&
            (env['LLAMADART_DIFFUSERS_NATIVE_RUNTIME']?.trim().isNotEmpty !=
                    true ||
                env['LLAMADART_DIFFUSERS_FP16_MANIFEST']?.trim().isNotEmpty !=
                    true ||
                !const {
                  'sd15',
                  'sdxs',
                  'sd2',
                  'sdxl',
                }.contains(env['LLAMADART_DIFFUSERS_FP16_RECIPE'])))) {
      return const LocalE2eResult(
        64,
        stderr:
            'image-local-diffusers-fp16 requires --model-path <directory>, '
            '--backend auto|cpu|metal|vulkan, LLAMADART_DIFFUSERS_NATIVE_RUNTIME, '
            'LLAMADART_DIFFUSERS_FP16_MANIFEST and '
            'LLAMADART_DIFFUSERS_FP16_RECIPE=sd15|sdxs|sd2|sdxl.\n',
      );
    }
  }
  if (scenario.name == 'image-upscaling') {
    if (parsed.modelPath == null) {
      return const LocalE2eResult(
        64,
        stderr: '--model-path <weights.pth> is required for image-upscaling.\n',
      );
    }
    if (!const {'auto', 'cpu', 'metal', 'vulkan'}.contains(parsed.backend)) {
      return const LocalE2eResult(
        64,
        stderr:
            '--backend must be auto, cpu, metal or vulkan for '
            'image-upscaling.\n',
      );
    }
  }
  if (scenario.name == 'image-controlnet' &&
      (parsed.modelPath == null ||
          (environment ?? Platform.environment)['LLAMADART_SD15_CONTROLNET']
                  ?.trim()
                  .isNotEmpty !=
              true)) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path <sd15-checkpoint> and LLAMADART_SD15_CONTROLNET are '
          'required for image-controlnet; see doc/image_controlnet.md.\n',
    );
  }
  if (scenario.name == 'image-controlnet-sdxl-union') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        env['LLAMADART_SDXL_CONTROLNET_UNION']?.trim().isNotEmpty != true ||
        env['LLAMADART_CONTROLNET_UNION_CLI']?.trim().isNotEmpty != true ||
        !const {'auto', 'cpu', 'metal'}.contains(parsed.backend)) {
      return const LocalE2eResult(
        64,
        stderr:
            '--model-path <sdxl-base>, LLAMADART_SDXL_CONTROLNET_UNION, '
            'LLAMADART_CONTROLNET_UNION_CLI and --backend auto|cpu|metal are '
            'required for image-controlnet-sdxl-union; see doc/image_controlnet.md.\n',
      );
    }
  }
  if (scenario.name == 'image-ip-adapter' ||
      scenario.name == 'image-ip-adapter-plus') {
    final env = environment ?? Platform.environment;
    final files = {
      '--model-path': parsed.modelPath,
      for (final key in _ipAdapterFileVariables(
        scenario.name == 'image-ip-adapter-plus',
      ))
        key: env[key],
    };
    final missing = [
      for (final MapEntry(key: name, value: path) in files.entries)
        if (path == null || path.trim().isEmpty || !File(path).existsSync())
          name,
    ];
    if (missing.isNotEmpty) {
      return LocalE2eResult(
        64,
        stderr:
            '${scenario.name} requires existing files for '
            '${missing.join(', ')}. See doc/image_ip_adapter.md.\n',
      );
    }
    if (!const {'cpu', 'metal', 'vulkan'}.contains(parsed.backend)) {
      return LocalE2eResult(
        64,
        stderr: '${scenario.name} requires --backend cpu|metal|vulkan.\n',
      );
    }
  }
  if (scenario.name == 'image-lora' &&
      (parsed.modelPath == null ||
          (environment ?? Platform.environment)['LLAMADART_SD15_LORA']
                  ?.trim()
                  .isNotEmpty !=
              true)) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path <sd15-checkpoint> and LLAMADART_SD15_LORA are '
          'required for image-lora; see doc/image_lora.md.\n',
    );
  }
  if (scenario.name == 'image-chroma') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath?.trim().isNotEmpty != true) {
      return const LocalE2eResult(
        64,
        stderr:
            '--model-path <Chroma1-HD transformer> is required for image-chroma.\n',
      );
    }
    for (final name in _chromaComponentVariables) {
      if (env[name]?.trim().isNotEmpty != true) {
        return LocalE2eResult(
          64,
          stderr: '$name is required for image-chroma.\n',
        );
      }
    }
    if (env['LLAMADART_CHROMA_DEVICE'] != 'gpu') {
      return const LocalE2eResult(
        64,
        stderr: 'LLAMADART_CHROMA_DEVICE=gpu is required for image-chroma.\n',
      );
    }
    for (final name in [
      ..._chromaOptionalVariables,
      'LLAMADART_IMAGE_OUTPUT_DIR',
    ]) {
      if (env[name]?.trim().isEmpty == true) {
        return LocalE2eResult(
          64,
          stderr: '$name must not be blank for image-chroma.\n',
        );
      }
    }
  }
  if (scenario.name == 'image-pixart') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath?.trim().isNotEmpty != true) {
      return const LocalE2eResult(
        64,
        stderr:
            '--model-path <PixArt-Sigma transformer> is required for image-pixart.\n',
      );
    }
    for (final name in _pixArtComponentVariables) {
      if (env[name]?.trim().isNotEmpty != true) {
        return LocalE2eResult(
          64,
          stderr: '$name is required for image-pixart.\n',
        );
      }
    }
    if (env['LLAMADART_PIXART_DEVICE'] != 'gpu') {
      return const LocalE2eResult(
        64,
        stderr: 'LLAMADART_PIXART_DEVICE=gpu is required for image-pixart.\n',
      );
    }
    for (final name in [
      ..._pixArtOptionalVariables,
      'LLAMADART_IMAGE_OUTPUT_DIR',
    ]) {
      if (env[name]?.trim().isEmpty == true) {
        return LocalE2eResult(
          64,
          stderr: '$name must not be blank for image-pixart.\n',
        );
      }
    }
  }
  if (scenario.name == 'image-ernie') {
    final env = environment ?? Platform.environment;
    final vulkan = parsed.backendProvided && parsed.backend == 'vulkan';
    if (parsed.backendProvided
        ? !const {'metal', 'vulkan'}.contains(parsed.backend)
        : env['LLAMADART_ERNIE_DEVICE'] != 'gpu') {
      return const LocalE2eResult(
        64,
        stderr:
            'image-ernie requires --backend metal|vulkan. '
            'Legacy Metal runs can set LLAMADART_ERNIE_DEVICE=gpu.\n',
      );
    }
    final skip = env[_ernieSkip1024] ?? '0';
    if (!const {'0', '1'}.contains(skip) || (skip == '1' && !vulkan)) {
      return const LocalE2eResult(
        64,
        stderr:
            'LLAMADART_ERNIE_SKIP_1024=1 requires Vulkan and confirms a 1024 OOM.\n',
      );
    }
    final missing = _missingRecipeFiles({
      '--model-path': parsed.modelPath,
      for (final name in _ernieComponentVariables) name: env[name],
      for (final name in _ernieOptionalVariables)
        if (env.containsKey(name)) name: env[name],
      if (vulkan)
        ..._recipeFilesInDirectory(env, _ernieOracleDir, [
          'oracle-fox.rgb',
          if (skip != '1') 'oracle-cat.rgb',
        ]),
    });
    if (missing.isNotEmpty) {
      return LocalE2eResult(
        64,
        stderr:
            'image-ernie requires existing files for ${missing.join(', ')}. '
            'See doc/image_ernie.md.\n',
      );
    }
    if (env['LLAMADART_IMAGE_OUTPUT_DIR']?.trim().isEmpty == true) {
      return const LocalE2eResult(
        64,
        stderr:
            'LLAMADART_IMAGE_OUTPUT_DIR must not be blank for image-ernie.\n',
      );
    }
  }
  if (scenario.name == 'image-qwen-turbo') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath?.trim().isNotEmpty != true) {
      return const LocalE2eResult(
        64,
        stderr:
            '--model-path <Qwen Image 2.1 Turbo checkpoint> is required for image-qwen-turbo.\n',
      );
    }
    for (final name in _qwenTurboComponentVariables) {
      if (env[name]?.trim().isNotEmpty != true) {
        return LocalE2eResult(
          64,
          stderr: '$name is required for image-qwen-turbo.\n',
        );
      }
    }
    if (env['LLAMADART_QWEN_TURBO_DEVICE'] != 'gpu') {
      return const LocalE2eResult(
        64,
        stderr:
            'LLAMADART_QWEN_TURBO_DEVICE=gpu is required for image-qwen-turbo.\n',
      );
    }
    for (final name in [
      ..._qwenTurboOptionalVariables,
      'LLAMADART_IMAGE_OUTPUT_DIR',
    ]) {
      if (env[name]?.trim().isEmpty == true) {
        return LocalE2eResult(
          64,
          stderr: '$name must not be blank for image-qwen-turbo.\n',
        );
      }
    }
    if (env['LLAMADART_QWEN_TURBO_LARGE'] case final large? when large != '1') {
      return const LocalE2eResult(
        64,
        stderr:
            'LLAMADART_QWEN_TURBO_LARGE must be 1 when set for image-qwen-turbo.\n',
      );
    }
  }
  if (scenario.name == 'image-nucleus') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        _nucleusComponentVariables.any(
          (name) => env[name]?.trim().isNotEmpty != true,
        ) ||
        !const {'cpu', 'gpu'}.contains(env['LLAMADART_NUCLEUS_DEVICE'])) {
      return LocalE2eResult(
        64,
        stderr:
            '--model-path <Nucleus-Image transformer>, '
            '${_nucleusComponentVariables.join(', ')} and '
            'LLAMADART_NUCLEUS_DEVICE=cpu|gpu are required for image-nucleus. '
            'See doc/image_nucleus.md.\n',
      );
    }
  }
  if (scenario.name == 'image-flux2-klein') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        env['LLAMADART_FLUX2_KLEIN_BASE']?.trim().isNotEmpty != true ||
        _flux2KleinComponentVariables.any(
          (name) => env[name]?.trim().isNotEmpty != true,
        )) {
      return LocalE2eResult(
        64,
        stderr:
            '--model-path <FLUX.2 klein 4B distilled transformer>, '
            'LLAMADART_FLUX2_KLEIN_BASE and '
            '${_flux2KleinComponentVariables.join(', ')} are required for '
            'image-flux2-klein. See doc/image_flux2_klein.md.\n',
      );
    }
  }
  if (scenario.name == _kleinReferenceScenario ||
      scenario.name == _kleinTimingScenario) {
    final timing = scenario.name == _kleinTimingScenario;
    final env = environment ?? Platform.environment;
    final vulkan = parsed.backendProvided && parsed.backend == 'vulkan';
    if (parsed.backendProvided &&
        !const {'metal', 'vulkan'}.contains(parsed.backend)) {
      return const LocalE2eResult(
        64,
        stderr:
            'image-flux2-klein-reference-editing requires --backend metal|vulkan.\n',
      );
    }
    if (timing && !vulkan) {
      return const LocalE2eResult(
        64,
        stderr:
            'image-flux2-klein-reference-1024-timing requires --backend vulkan.\n',
      );
    }
    final missing = _missingRecipeFiles({
      '--model-path': parsed.modelPath,
      for (final name in _flux2KleinReferenceVariables) name: env[name],
      if (vulkan && !timing)
        ..._recipeFilesInDirectory(env, _kleinOracleDir, [
          'circle-bar.rgb',
          'red.rgb',
          'blue.rgb',
          'oracle-one.rgb',
          'oracle-two.rgb',
        ]),
      if (!vulkan)
        ..._recipeFilesInDirectory(env, _kleinOracleBundle, [
          'include/stable-diffusion.h',
          'include/sd_dart_wrapper.h',
          'lib/libstable-diffusion.dylib',
        ]),
    });
    if (missing.isNotEmpty) {
      return LocalE2eResult(
        64,
        stderr:
            '${scenario.name} requires existing files for '
            '${missing.join(', ')}. See doc/image_reference_editing.md.\n',
      );
    }
    if (env['LLAMADART_IMAGE_OUTPUT_DIR']?.trim().isEmpty == true) {
      return LocalE2eResult(
        64,
        stderr:
            'LLAMADART_IMAGE_OUTPUT_DIR must not be blank for ${scenario.name}.\n',
      );
    }
  }
  if (scenario.name == 'image-reference-editing') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        _referenceEditComponentVariables.any(
          (name) => (env[name] ?? '').isEmpty,
        )) {
      return LocalE2eResult(
        64,
        stderr:
            '--model-path <flux1-kontext-dev transformer> and '
            '${_referenceEditComponentVariables.join(', ')} are required for '
            'the image-reference-editing refusal scenario. '
            'See doc/image_reference_editing.md.\n',
      );
    }
  }
  if (scenario.name == 'image-hires-fix') {
    final env = environment ?? Platform.environment;
    if (parsed.modelPath == null ||
        !const {
          'sd15',
          'turbo',
        }.contains(env['LLAMADART_HIRES_RECIPE'] ?? 'sd15') ||
        !const {
          'cpu',
          'gpu',
        }.contains(env['LLAMADART_HIRES_DEVICE'] ?? 'cpu')) {
      return const LocalE2eResult(
        64,
        stderr:
            '--model-path <sd15-or-sd2-checkpoint> is required for '
            'image-hires-fix; LLAMADART_HIRES_RECIPE is sd15 or turbo and '
            'LLAMADART_HIRES_DEVICE cpu or gpu. See doc/image_hires_fix.md.\n',
      );
    }
  }
  if (scenario.name == 'image-original-containers' &&
      parsed.modelPath == null) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path <independently-admitted-plan.json> is required for '
          'image-original-containers; see doc/image_weight_formats.md.\n',
    );
  }
  if (scenario.name == 'image-container-formats' &&
      (parsed.modelPath == null ||
          (environment ??
                      Platform
                          .environment)['LLAMADART_IMAGE_CONTAINER_REFERENCES']
                  ?.trim()
                  .isNotEmpty !=
              true)) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path <manifest.json> and '
          'LLAMADART_IMAGE_CONTAINER_REFERENCES are required for '
          'image-container-formats; see doc/image_weight_formats.md.\n',
    );
  }
  if (scenario.name == 'image-local-checkpoint-sets' &&
      parsed.modelPath == null) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path <complete-sd-turbo.safetensors> is required for image-local-checkpoint-sets.\n',
    );
  }
  if (scenario.name == 'text-to-speech-smoke' &&
      (parsed.modelPath == null || parsed.mmprojPath == null)) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path and --mmproj-path are required for text-to-speech-smoke.\n',
    );
  }
  if (scenario.name == 'gguf-audio-chat-smoke' &&
      (parsed.modelPath == null ||
          parsed.mmprojPath == null ||
          parsed.audioPath == null ||
          !parsed.expectProvided ||
          parsed.expect.trim().isEmpty)) {
    return const LocalE2eResult(
      64,
      stderr:
          '--model-path, --mmproj-path, --audio-path, and a nonempty --expect '
          'are required for gguf-audio-chat-smoke.\n',
    );
  }
  if (scenario.name == 'gguf-audio-chat-smoke' && parsed.imagePath != null) {
    return const LocalE2eResult(
      64,
      stderr: '--image-path is not supported by gguf-audio-chat-smoke.\n',
    );
  }
  if (scenario.name == 'litert-lm-chat-features-smoke' &&
      parsed.audioPath != null &&
      (!parsed.expectProvided || parsed.expect.trim().isEmpty)) {
    return const LocalE2eResult(
      64,
      stderr:
          'A nonempty --expect is required when --audio-path is set for '
          'litert-lm-chat-features-smoke.\n',
    );
  }
  if ((scenario.name == 'llama-cpp-speculative-benchmark' ||
          scenario.name == 'llama-cpp-chat-template-smoke' ||
          scenario.name == 'litert-lm-lifecycle' ||
          scenario.name == 'litert-lm-media-preservation' ||
          scenario.name == 'litert-lm-utility-preservation' ||
          scenario.name == 'litert-lm-json-schema' ||
          scenario.name == 'litert-lm-tool-constraints' ||
          scenario.name == 'litert-lm-multimodal-embedding' ||
          scenario.name == 'litert-lm-web-text-history' ||
          scenario.name == 'litert-lm-web-thinking' ||
          scenario.name == 'litert-lm-web-tool-calling' ||
          scenario.name == 'litert-lm-web-truncation' ||
          scenario.name == 'litert-lm-web-speculative' ||
          scenario.name == 'litert-lm-web-media' ||
          scenario.name == 'litert-lm-chat-features-smoke' ||
          scenario.name == 'qwen3-litert-cpu-unicode' ||
          scenario.name == 'qwen3-litert-gpu-unicode' ||
          scenario.name == 'native-prompt-cancel' ||
          scenario.name == 'native-parallel-generation' ||
          scenario.name == 'web-model-load-cancel' ||
          scenario.name == 'native-exit-teardown' ||
          scenario.name == 'image-exit-teardown' ||
          scenario.name == 'chat-app-macos-quit' ||
          scenario.name == 'chat-app-flutter-active-shutdown' ||
          scenario.name == 'chat-app-flutter-image-shutdown' ||
          scenario.name == 'gemma4-mtp-smoke' ||
          scenario.name == 'gemma4-grammar-sampling' ||
          scenario.name == 'native-embedding-benchmark' ||
          scenario.name == 'native-embedding-sweep') &&
      parsed.modelPath == null) {
    return LocalE2eResult(
      64,
      stderr: '--model-path is required for ${scenario.name}.\n',
    );
  }

  if (scenario.name.startsWith('litert-lm-v1-public-')) {
    if (parsed.modelPath == null || parsed.backend != 'cpu') {
      return const LocalE2eResult(
        64,
        stderr:
            'Public v1 qualification requires --model-path and --backend cpu.\n',
      );
    }
    final env = environment ?? Platform.environment;
    for (final name in const [
      'LITERT_LM_V1_LIBRARY',
      'LITERT_LM_V1_LIBRARY_SHA256',
      'LITERT_LM_V1_MODEL_SHA256',
      'LITERT_LM_V1_RUNTIME_MANIFEST',
      'LITERT_LM_V1_RUNTIME_MANIFEST_SHA256',
      'LITERT_LM_V1_PUBLIC_CONFIG',
      'LITERT_LM_V1_PUBLIC_CONFIG_SHA256',
    ]) {
      final value = env[name]?.trim() ?? '';
      if (value.isEmpty ||
          (name.endsWith('SHA256') &&
              !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value))) {
        return LocalE2eResult(
          64,
          stderr: '$name is required for public v1 qualification.\n',
        );
      }
    }
  }

  if (scenario.name == 'text-embedding-retrieval') {
    for (final name in const [
      'LLAMADART_EMBEDDINGGEMMA2_MODEL_PATH',
      'LLAMADART_EG2_RETRIEVAL_REFERENCE',
    ]) {
      if ((environment ?? Platform.environment)[name]?.trim().isNotEmpty !=
          true) {
        return LocalE2eResult(
          64,
          stderr:
              '$name is required for text-embedding-retrieval; see doc/embedding_text_helpers.md.\n',
        );
      }
    }
  }

  if (scenario.name == 'web-webgpu-generation' &&
      !parsed.dryRun &&
      !File('$root/build/webgpu_generation_e2e/config.json').existsSync()) {
    return const LocalE2eResult(
      64,
      stderr:
          'web-webgpu-generation requires build/webgpu_generation_e2e/config.json '
          'with {"assets":"bridge/","model":"models/<gguf>"} beside a model '
          'that WebGPU does not cap (not Qwen3.5-0.8B); see '
          'test/e2e/webgpu/webgpu_generation_e2e_test.dart.\n',
    );
  }

  if (scenario.name == 'web-bos-eos-prompt-tokens' &&
      !parsed.dryRun &&
      !File('$root/build/web_bos_eos_prompt_tokens/config.json').existsSync()) {
    return const LocalE2eResult(
      64,
      stderr:
          'web-bos-eos-prompt-tokens requires build/web_bos_eos_prompt_tokens/config.json '
          'with {"assets":"bridge/","models":["models/<gguf>"]} beside GGUFs '
          'from test/fixtures/bos_eos_prompt_tokens_upstream.json; see '
          'test/e2e/webgpu/bos_eos_prompt_tokens_e2e_test.dart.\n',
    );
  }

  if (scenario.name == 'web-lfm3-audio-chat' && !parsed.dryRun) {
    final fixtureDirectory = '$root/$lfm3AudioFixtureDirectory';
    for (final (name, bytes, digest) in const [
      (
        lfm3AudioModelFilename,
        lfm3AudioModelBytes,
        '9a773289bd321ed879cd3a76545f6aca506e403851a45fb315420aee45625be2',
      ),
      (
        lfm3AudioProjectorFilename,
        lfm3AudioProjectorBytes,
        '2b6648b1fd48af16aa0877b0592b144d15070783673e038a379fdbc51d40e365',
      ),
    ]) {
      final file = File('$fixtureDirectory/$name');
      if (!file.existsSync() ||
          file.lengthSync() != bytes ||
          '${await sha256.bind(file.openRead()).first}' != digest) {
        return LocalE2eResult(
          64,
          stderr:
              'NOT_RUN: stage the pinned $name under $lfm3AudioFixtureDirectory '
              '(see doc/testing_matrix.md).\n',
        );
      }
    }
    if (!File('$fixtureDirectory/fixture.wav').existsSync()) {
      return const LocalE2eResult(
        64,
        stderr:
            'NOT_RUN: stage fixture.wav under $lfm3AudioFixtureDirectory '
            '(see doc/testing_matrix.md).\n',
      );
    }
  }

  if (scenario.name == 'web-tool-result-image' && !parsed.dryRun) {
    final profile =
        jsonDecode(
              File(
                '$root/packages/llamadart_validation/assets/profiles/qwen3vl-gguf-cpu.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    for (final key in ['model', 'projector']) {
      final fixture = profile[key] as Map<String, dynamic>;
      final filename = fixture['filename'];
      final model = File('$root/build/web_tool_result_image/models/$filename');
      if (!model.existsSync() ||
          model.lengthSync() != fixture['bytes'] ||
          '${await sha256.bind(model.openRead()).first}' != fixture['sha256']) {
        return LocalE2eResult(
          64,
          stderr:
              'NOT_RUN: stage the pinned $filename under '
              'build/web_tool_result_image/models/ (see doc/testing_matrix.md).\n',
        );
      }
    }
  }

  if (scenario.name == 'web-multimodal-embeddings-webgpu' && !parsed.dryRun) {
    final configFile = File('$root/build/webgpu_embeddings_e2e/config.json');
    Object? gpuLayers;
    if (configFile.existsSync()) {
      try {
        final decoded = jsonDecode(configFile.readAsStringSync());
        if (decoded is Map) gpuLayers = decoded['gpuLayers'];
      } on FormatException {
        // Reported below as a missing gpuLayers.
      }
    }
    if (gpuLayers is! int || gpuLayers <= 0) {
      return const LocalE2eResult(
        64,
        stderr:
            'web-multimodal-embeddings-webgpu requires build/webgpu_embeddings_e2e/config.json '
            'with gpuLayers above 0; gpuLayers 0 runs on CPU. See doc/multimodal_embeddings_web.md.\n',
      );
    }
  }

  if (scenario.name == 'native-multimodal-embeddings') {
    for (final name in const [
      'LLAMADART_EMBEDDING_MODELS_DIR',
      'LLAMADART_EMBEDDING_REFERENCE_CPU',
      'LLAMADART_EMBEDDING_REFERENCE_METAL',
    ]) {
      if ((environment ?? Platform.environment)[name]?.trim().isNotEmpty !=
          true) {
        return LocalE2eResult(
          64,
          stderr:
              '$name is required for native-multimodal-embeddings; see doc/multimodal_embeddings_native.md.\n',
        );
      }
    }
  }

  if ((scenario.name == 'chat-app-flutter-active-shutdown' ||
          scenario.name == 'chat-app-flutter-image-shutdown') &&
      (environment ?? Platform.environment)['FLUTTER_SHUTDOWN_HEADERS']
              ?.trim()
              .isNotEmpty !=
          true) {
    return const LocalE2eResult(
      64,
      stderr:
          'FLUTTER_SHUTDOWN_HEADERS must name the exact runtime header bundle '
          'for the active Flutter shutdown scenarios.\n',
    );
  }

  if (scenario.name == 'gemma4-grammar-sampling' && !parsed.dryRun) {
    final model = Directory(root).absolute.uri.resolveUri(
      Uri.file(parsed.modelPath!, windows: Platform.isWindows),
    );
    if (!File.fromUri(model).existsSync()) {
      return const LocalE2eResult(
        64,
        stderr: '--model-path must name an existing GGUF file.\n',
      );
    }
  }

  final context = LocalE2eRunContext(
    projectRoot: root,
    device: parsed.device,
    port: parsed.port,
    python: parsed.pythonProvided ? parsed.python : _defaultPython(root),
    modelPath: parsed.modelPath,
    kitPath: parsed.kitPath,
    tokenizerPath: parsed.tokenizerPath,
    modelPreset: parsed.modelPreset,
    draftModelPath: parsed.draftModelPath,
    mmprojPath: parsed.mmprojPath,
    imagePath: parsed.imagePath,
    audioPath: parsed.audioPath,
    headPath: parsed.headPath,
    configPath: parsed.configPath,
    modelUrl: parsed.modelUrl,
    mmprojUrl: parsed.mmprojUrl,
    backend: parsed.backend,
    backendProvided: parsed.backendProvided,
    speculativeCases: parsed.speculativeCases,
    benchmarkGpuLayers: parsed.benchmarkGpuLayers,
    benchmarkMaxTokens: parsed.benchmarkMaxTokens,
    benchmarkRuns: parsed.benchmarkRuns,
    benchmarkWarmups: parsed.benchmarkWarmups,
    draftTokenMaxList: parsed.draftTokenMaxList,
    ngramSize: parsed.ngramSize,
    browser: parsed.browser,
    ngramSizeM: parsed.ngramSizeM,
    ngramTokenMax: parsed.ngramTokenMax,
    ngramCacheStaticPath: parsed.ngramCacheStaticPath,
    ngramCacheDynamicPath: parsed.ngramCacheDynamicPath,
    ngramCacheBuildStaticPath: parsed.ngramCacheBuildStaticPath,
    ngramCacheBuildText: parsed.ngramCacheBuildText,
    expect: parsed.expect,
    expectProvided: parsed.expectProvided,
    allowAnyResponse: parsed.allowAnyResponse,
    skipBuild: parsed.skipBuild,
    serveOnly: parsed.serveOnly,
    host: parsed.host,
    tlsCert: parsed.tlsCert,
    tlsKey: parsed.tlsKey,
    environment: environment,
  );
  final steps = scenario.steps(context);

  if (parsed.dryRun) {
    return LocalE2eResult(
      0,
      stdout: _formatDryRun(scenario, steps, displayShell),
    );
  }

  final buffer = StringBuffer()
    ..writeln('Running local E2E scenario: ${scenario.name}');
  final backgroundProcesses = <_BackgroundProcess>[];
  try {
    for (final step in steps) {
      buffer.writeln('[local-e2e] ${step.description}');
      if (step.background) {
        final port = step.waitForPort;
        if (port != null) {
          await (portAvailabilityCheck ?? _ensurePortAvailable)(port);
        }
        final process = await Process.start(
          step.executable,
          step.arguments,
          workingDirectory: step.workingDirectory,
          environment: step.environment.isEmpty ? null : step.environment,
          runInShell: false,
        );
        final stdoutSubscription = process.stdout
            .transform(systemEncoding.decoder)
            .listen(buffer.write);
        final stderrSubscription = process.stderr
            .transform(systemEncoding.decoder)
            .listen(buffer.write);
        backgroundProcesses.add(
          _BackgroundProcess(
            process: process,
            stdoutSubscription: stdoutSubscription,
            stderrSubscription: stderrSubscription,
          ),
        );
        if (port != null) {
          await (portReadinessWait ?? _waitForPort)(port, process);
        }
        continue;
      }

      final result = await (foregroundStepRun ?? runLocalE2eForegroundStep)(
        step,
      );
      buffer
        ..write(result.stdout)
        ..write(result.stderr);
      if (result.exitCode != 0) {
        return LocalE2eResult(result.exitCode, stdout: buffer.toString());
      }
    }
    return LocalE2eResult(0, stdout: buffer.toString());
  } on Object catch (error) {
    return LocalE2eResult(1, stdout: buffer.toString(), stderr: '$error\n');
  } finally {
    for (final background in backgroundProcesses.reversed) {
      background.process.kill();
      await background.process.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          background.process.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
      await background.stdoutSubscription.cancel();
      await background.stderrSubscription.cancel();
    }
  }
}

Future<void> _ensurePortAvailable(int port) async {
  ServerSocket? socket;
  try {
    socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
  } on SocketException catch (error) {
    throw StateError(
      'Port $port is already in use; stop the existing server or choose a different --port. $error',
    );
  } finally {
    await socket?.close();
  }
}

Future<void> _waitForPort(int port, Process owner) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  Object? lastError;
  while (DateTime.now().isBefore(deadline)) {
    final exitCode = await _pollExitCode(owner);
    if (exitCode != null) {
      throw StateError(
        'Background server exited before port $port became ready (exit code $exitCode).',
      );
    }
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 500),
      );
      await socket.close();
      final lateExitCode = await _pollExitCode(owner);
      if (lateExitCode != null) {
        throw StateError(
          'Background server exited after opening port $port (exit code $lateExitCode).',
        );
      }
      return;
    } on Object catch (error) {
      lastError = error;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
  throw StateError(
    'Timed out waiting for local server on port $port: $lastError',
  );
}

Future<int?> _pollExitCode(Process process) async {
  try {
    return await process.exitCode.timeout(Duration.zero);
  } on TimeoutException {
    return null;
  }
}

String _defaultPython(String projectRoot) {
  final localPython = Platform.isWindows
      ? '$projectRoot/.dart_tool/playwright-python/Scripts/python.exe'
      : '$projectRoot/.dart_tool/playwright-python/bin/python';
  if (File(localPython).existsSync()) {
    return localPython;
  }
  return 'python3';
}

String _formatScenarioList(List<LocalE2eScenario> scenarios) {
  final buffer = StringBuffer()
    ..writeln('Local-only E2E scenarios:')
    ..writeln('');
  for (final group in LocalE2eScenarioGroup.values) {
    buffer.writeln('${group.label}:');
    for (final scenario in scenarios.where((item) => item.group == group)) {
      final deviceHint = scenario.requiresDevice ? ' --device <device>' : '';
      buffer.writeln('  ${scenario.name}$deviceHint');
      buffer.writeln('    ${scenario.description}');
    }
    buffer.writeln('');
  }
  buffer.writeln(
    'Run with: dart run tool/testing/run_local_e2e.dart --scenario <name> --dry-run',
  );
  return buffer.toString();
}

String _formatDryRun(
  LocalE2eScenario scenario,
  List<LocalE2eCommandStep> steps,
  LocalE2eDisplayShell? shell,
) {
  final buffer = StringBuffer()
    ..writeln('Scenario: ${scenario.name}')
    ..writeln('Group: ${scenario.group.label}')
    ..writeln('Description: ${scenario.description}')
    ..writeln('')
    ..writeln('Commands:');
  for (final step in steps) {
    buffer.writeln('- ${step.description}:');
    buffer.writeln('  ${step.toDisplayString(shell: shell)}');
    if (step.isolateSystemTemp) {
      buffer.writeln('  The runner gives this command a fresh temp directory.');
    }
  }
  return buffer.toString();
}

String _usage() {
  return '''Usage: dart run tool/testing/run_local_e2e.dart [options]

Options:
  --list                         List available local-only scenarios.
  --scenario <name>              Scenario to run or dry-run.
  --dry-run                      Print commands without executing them.
  --device <device>              Flutter device id for device scenarios (default: macos).
  --port <port>                  Local web server port (default: 7358).
  --python <path>                Python executable for helper scripts (default: repo Playwright venv, then python3).
  --model-path <path>            Local model path for local model scenarios.
  --kit <directory>              Audited Tensor G6 kit or pinned Hexagon sidecar directory.
  --tokenizer-path <path>        Local tokenizer JSON path for dedicated ASR scenarios.
  --model-preset <name>          Dedicated ASR preset (default: moonshine-tiny), or voxtral|lfm3|qwen for macos-mic-asr.
  --draft-model-path <path>      Optional draft GGUF model path for llama.cpp speculative benchmark.
  --mmproj-path <path>           Optional multimodal projector path for GGUF chat smoke.
  --image-path <path>            Optional image path for GGUF chat smoke multimodal variant.
  --audio-path <path>            Complete audio fixture for speech-to-text or native audio-chat smoke.
  --head-path <path>             Decision head safetensors for decision-model-smoke.
  --config-path <path>           Optional decision head config JSON for head files without laya.config metadata.
  --model-url <url>              Model URL for real-model web smoke.
  --mmproj-url <url>             Projector URL for real-model web smoke.
  --backend <name>               Backend for local model scenarios (default: auto; decision-model-smoke, lfm3-d1-decision-smoke and letter-code-decision-smoke: cpu;
                                 chat-app-web-real-model-smoke: cpu or webgpu: 99 GPU layers and isGpuActive() must be true).
  --browser <name>               LiteRT-LM Web history and Gemma 4 smoke browser: chrome (default) or safari (safaridriver);
                                 chat-app-web-real-model-smoke also accepts firefox (geckodriver, binary from FIREFOX_EXECUTABLE).
  --speculative-cases <list>     Benchmark cases for llama.cpp speculative benchmark.
  --benchmark-gpu-layers <n>     GPU layers for benchmark scenarios (default: 0).
  --benchmark-max-tokens <n>     Max tokens for benchmark scenarios (default: 128).
  --benchmark-runs <n>           Measured runs for benchmark scenarios (default: 3).
  --benchmark-warmups <n>        Warmup runs for benchmark scenarios (default: 1).
  --draft-token-max <list>       Draft-token sweep for speculative benchmark (default: 1,2).
  --ngram-size <n>               Optional n-gram size for speculative benchmark.
  --ngram-size-m <list>          Effective draft length sweep for ngram-simple/map benchmark cases.
  --ngram-token-max <n>          Optional ngram-mod token cap for speculative benchmark.
  --ngram-cache-static-path <p>  Optional ngram-cache static path for speculative benchmark.
  --ngram-cache-dynamic-path <p> Optional ngram-cache dynamic path for speculative benchmark.
  --ngram-cache-build-static-path <p>
                                 Build a static ngram-cache file before speculative benchmark.
  --ngram-cache-build-text <txt> Optional source text for generated ngram-cache static file
                                 (defaults to the resolved benchmark prompt).
  --expect <text>                Expected transcript, Web response, or MTP load refusal substring.
  --allow-any-response           Accept any non-empty real-model Web response.
  --serve-only                   Serve the Safari cache probe for a manual browser run.
  --host <bind-ip>                Bind address for the manual Safari cache probe (default: 127.0.0.1).
  --tls-cert <path>              Certificate for the manual Safari cache probe.
  --tls-key <path>               Private key for the manual Safari cache probe.
  --skip-build                   Reuse an existing Flutter web build where supported.
  -h, --help                     Show this help.

Direct environment for test/e2e/backends/prompt_cancel_e2e_test.dart:
  PROMPT_CANCEL_THREADS          CPU threads for the model (default: 4).

Direct environment for test/e2e/backends/llama_cpp_exit_teardown_e2e_test.dart:
  EXIT_TEARDOWN_RUNS             Runs of each exit scenario (default: 3).
  EXIT_TEARDOWN_MMPROJ           The model's projector; unset skips quit-projector and
                                 quit-disposing.
  EXIT_TEARDOWN_DECISION_MODEL   Encoder GGUF; unset, or without the head, skips
                                 quit-decision.
  EXIT_TEARDOWN_DECISION_HEAD    Decision head safetensors for that encoder.

Direct environment for example/basic_app/test/image_exit_teardown_e2e_test.dart:
  IMAGE_EXIT_RUNS                Runs of each exit scenario (default: 3).
  IMAGE_EXIT_GGUF                GGUF chat model; unset skips quit-both-loaded.

Direct environment for example/chat_app/test/macos_quit_e2e_test.dart:
  MACOS_QUIT_IMAGE_MODEL         Image checkpoint to load too; unset loads the chat
                                 model only.
  MACOS_QUIT_RUNS                Runs of each clean quit (default: 3).
  MACOS_QUIT_BUILD_MODES         Builds to quit (default: debug,release).

Direct environment for example/chat_app/test/flutter_shutdown_e2e_test.dart:
  FLUTTER_SHUTDOWN_HEADERS       Extracted header bundle matching the runtime.
  MACOS_QUIT_RUNS                Runs of each active quit (default: 3).
  MACOS_QUIT_BUILD_MODES         Builds to quit (default: debug,release).

Direct environment for tool/litert_lm_chat_features_smoke.dart:
  LITERT_LM_TOKENIZER_FIXTURE    qwen3-0.6b checks only the known Qwen artifacts.
  LITERT_LM_IMAGE_PATH           Optional local image fixture.
  LITERT_LM_AUDIO_PATH           Optional local encoded audio fixture.
  LITERT_LM_AUDIO_EXPECTED_TEXT  Required exact expected answer when audio is set.

Direct environment for tool/litert_lm_asr_smoke.dart:
  LLAMADART_LITERT_LM_LIBRARY_PATH
                                 Optional explicit bridge-enabled runtime library.

Direct environment for tool/gguf_chat_features_smoke.dart:
  GGUF_AUDIO_PATH                Optional local encoded WAV fixture.
  GGUF_AUDIO_EXPECTED_TEXT       Required exact expected answer when audio is set.

Direct environment for test/e2e/backends/decision_engine_e2e_test.dart:
  LLAMADART_DECISION_LOGIT_TOLERANCE
                                 Largest raw marker-logit difference (default: 0.25).
  LLAMADART_DECISION_PROB_TOLERANCE
                                 Largest probability, confidence and noul difference
                                 (default: 0.05); scores get twice this, and a choice
                                 may differ when Laya's top-2 gap is within it.
  LLAMADART_DECISION_ACT_LOGIT_TOLERANCE
                                 Largest raw action-logit difference relative to the
                                 row's largest reference action logit (default: 0.05).
''';
}

String _projectPath(String root, String path) =>
    File(path).isAbsolute ? path : '$root/$path';

String _shellQuote(String value) {
  if (value.isEmpty) {
    return "''";
  }
  final safe = RegExp(r'^[A-Za-z0-9_@%+=:,./-]+$');
  if (safe.hasMatch(value)) {
    return value;
  }
  return "'${value.replaceAll("'", "'\\''")}'";
}

String _powerShellQuote(String value) {
  // Excludes `,` and `@`, which PowerShell parses as array and splat syntax.
  final safe = RegExp(r'^[A-Za-z0-9_%+=:./\\-]+$');
  if (value.isNotEmpty && safe.hasMatch(value)) {
    return value;
  }
  return "'${value.replaceAll("'", "''")}'";
}

class _ParsedArgs {
  const _ParsedArgs({
    required this.list,
    required this.help,
    required this.dryRun,
    required this.device,
    required this.port,
    required this.python,
    required this.pythonProvided,
    required this.modelPreset,
    required this.backend,
    required this.backendProvided,
    required this.speculativeCases,
    required this.benchmarkGpuLayers,
    required this.benchmarkMaxTokens,
    required this.benchmarkRuns,
    required this.benchmarkWarmups,
    required this.draftTokenMaxList,
    required this.expect,
    required this.expectProvided,
    required this.allowAnyResponse,
    required this.skipBuild,
    this.serveOnly = false,
    this.host,
    this.tlsCert,
    this.tlsKey,
    this.scenario,
    this.modelPath,
    this.kitPath,
    this.tokenizerPath,
    this.draftModelPath,
    this.mmprojPath,
    this.imagePath,
    this.audioPath,
    this.headPath,
    this.configPath,
    this.modelUrl,
    this.mmprojUrl,
    this.ngramSize,
    this.browser,
    this.ngramSizeM,
    this.ngramTokenMax,
    this.ngramCacheStaticPath,
    this.ngramCacheDynamicPath,
    this.ngramCacheBuildStaticPath,
    this.ngramCacheBuildText,
  });

  final bool list;
  final bool help;
  final bool dryRun;
  final String? scenario;
  final String device;
  final int port;
  final String python;
  final bool pythonProvided;
  final String? modelPath;
  final String? kitPath;
  final String? tokenizerPath;
  final String modelPreset;
  final String? draftModelPath;
  final String? mmprojPath;
  final String? imagePath;
  final String? audioPath;
  final String? headPath;
  final String? configPath;
  final String? modelUrl;
  final String? mmprojUrl;
  final String backend;
  final bool backendProvided;
  final String speculativeCases;
  final String benchmarkGpuLayers;
  final String benchmarkMaxTokens;
  final String benchmarkRuns;
  final String benchmarkWarmups;
  final String draftTokenMaxList;
  final String? ngramSize;
  final String? browser;
  final String? ngramSizeM;
  final String? ngramTokenMax;
  final String? ngramCacheStaticPath;
  final String? ngramCacheDynamicPath;
  final String? ngramCacheBuildStaticPath;
  final String? ngramCacheBuildText;
  final String expect;
  final bool expectProvided;
  final bool allowAnyResponse;
  final bool skipBuild;
  final bool serveOnly;
  final String? host;
  final String? tlsCert;
  final String? tlsKey;

  factory _ParsedArgs.parse(List<String> args) {
    var list = false;
    var help = false;
    var dryRun = false;
    var device = 'macos';
    var port = 7358;
    var python = 'python3';
    var pythonProvided = false;
    var backend = 'auto';
    var backendProvided = false;
    var speculativeCases =
        'baseline,ngram-simple,ngram-map-k,ngram-map-k4v,ngram-mod,mixed-ngram';
    var benchmarkGpuLayers = '0';
    var benchmarkMaxTokens = '128';
    var benchmarkRuns = '3';
    var benchmarkWarmups = '1';
    var draftTokenMaxList = '1,2';
    var expect = '4';
    var expectProvided = false;
    var allowAnyResponse = false;
    var skipBuild = false;
    var serveOnly = false;
    String? host;
    String? tlsCert;
    String? tlsKey;
    var modelPreset = 'moonshine-tiny';
    String? scenario;
    String? modelPath;
    String? kitPath;
    String? tokenizerPath;
    String? draftModelPath;
    String? mmprojPath;
    String? imagePath;
    String? audioPath;
    String? headPath;
    String? configPath;
    String? modelUrl;
    String? mmprojUrl;
    String? ngramSize;
    String? browser;
    String? ngramSizeM;
    String? ngramTokenMax;
    String? ngramCacheStaticPath;
    String? ngramCacheDynamicPath;
    String? ngramCacheBuildStaticPath;
    String? ngramCacheBuildText;

    for (var index = 0; index < args.length; index++) {
      final arg = args[index];
      switch (arg) {
        case '--list':
          list = true;
        case '--help' || '-h':
          help = true;
        case '--dry-run':
          dryRun = true;
        case '--skip-build':
          skipBuild = true;
        case '--serve-only':
          serveOnly = true;
        case '--host':
          host = _readValue(args, ++index, arg);
        case '--tls-cert':
          tlsCert = _readValue(args, ++index, arg);
        case '--tls-key':
          tlsKey = _readValue(args, ++index, arg);
        case '--allow-any-response':
          allowAnyResponse = true;
        case '--scenario':
          scenario = _readValue(args, ++index, arg);
        case '--device':
          device = _readValue(args, ++index, arg);
        case '--port':
          port = int.parse(_readValue(args, ++index, arg));
        case '--python':
          python = _readValue(args, ++index, arg);
          pythonProvided = true;
        case '--model-path':
          modelPath = _readValue(args, ++index, arg);
        case '--kit':
          kitPath = _readValue(args, ++index, arg);
        case '--tokenizer-path':
          tokenizerPath = _readValue(args, ++index, arg);
        case '--model-preset':
          modelPreset = _readValue(args, ++index, arg);
        case '--draft-model-path':
          draftModelPath = _readValue(args, ++index, arg);
        case '--mmproj-path':
          mmprojPath = _readValue(args, ++index, arg);
        case '--image-path':
          imagePath = _readValue(args, ++index, arg);
        case '--audio-path':
          audioPath = _readValue(args, ++index, arg);
        case '--head-path':
          headPath = _readValue(args, ++index, arg);
        case '--config-path':
          configPath = _readValue(args, ++index, arg);
        case '--model-url':
          modelUrl = _readValue(args, ++index, arg);
        case '--mmproj-url':
          mmprojUrl = _readValue(args, ++index, arg);
        case '--backend':
          backend = _readValue(args, ++index, arg);
          backendProvided = true;
        case '--speculative-cases':
          speculativeCases = _readValue(args, ++index, arg);
        case '--benchmark-gpu-layers':
          benchmarkGpuLayers = _readValue(args, ++index, arg);
        case '--benchmark-max-tokens':
          benchmarkMaxTokens = _readValue(args, ++index, arg);
        case '--benchmark-runs':
          benchmarkRuns = _readValue(args, ++index, arg);
        case '--benchmark-warmups':
          benchmarkWarmups = _readValue(args, ++index, arg);
        case '--draft-token-max':
          draftTokenMaxList = _readValue(args, ++index, arg);
        case '--ngram-size':
          ngramSize = _readValue(args, ++index, arg);
        case '--browser':
          browser = _readValue(args, ++index, arg);
        case '--ngram-size-m':
          ngramSizeM = _readValue(args, ++index, arg);
        case '--ngram-token-max':
          ngramTokenMax = _readValue(args, ++index, arg);
        case '--ngram-cache-static-path':
          ngramCacheStaticPath = _readValue(args, ++index, arg);
        case '--ngram-cache-dynamic-path':
          ngramCacheDynamicPath = _readValue(args, ++index, arg);
        case '--ngram-cache-build-static-path':
          ngramCacheBuildStaticPath = _readValue(args, ++index, arg);
        case '--ngram-cache-build-text':
          ngramCacheBuildText = _readValue(args, ++index, arg);
        case '--expect':
          expect = _readValue(args, ++index, arg);
          expectProvided = true;
        default:
          throw ArgumentError('Unknown option: $arg');
      }
    }

    return _ParsedArgs(
      list: list,
      help: help,
      dryRun: dryRun,
      scenario: scenario,
      device: device,
      port: port,
      python: python,
      pythonProvided: pythonProvided,
      modelPath: modelPath,
      kitPath: kitPath,
      tokenizerPath: tokenizerPath,
      modelPreset: modelPreset,
      draftModelPath: draftModelPath,
      mmprojPath: mmprojPath,
      imagePath: imagePath,
      audioPath: audioPath,
      headPath: headPath,
      configPath: configPath,
      modelUrl: modelUrl,
      mmprojUrl: mmprojUrl,
      backend: backend,
      backendProvided: backendProvided,
      speculativeCases: speculativeCases,
      benchmarkGpuLayers: benchmarkGpuLayers,
      benchmarkMaxTokens: benchmarkMaxTokens,
      benchmarkRuns: benchmarkRuns,
      benchmarkWarmups: benchmarkWarmups,
      draftTokenMaxList: draftTokenMaxList,
      ngramSize: ngramSize,
      browser: browser,
      ngramSizeM: ngramSizeM,
      ngramTokenMax: ngramTokenMax,
      ngramCacheStaticPath: ngramCacheStaticPath,
      ngramCacheDynamicPath: ngramCacheDynamicPath,
      ngramCacheBuildStaticPath: ngramCacheBuildStaticPath,
      ngramCacheBuildText: ngramCacheBuildText,
      expect: expect,
      expectProvided: expectProvided,
      allowAnyResponse: allowAnyResponse,
      skipBuild: skipBuild,
      serveOnly: serveOnly,
      host: host,
      tlsCert: tlsCert,
      tlsKey: tlsKey,
    );
  }

  static String _readValue(List<String> args, int index, String option) {
    if (index >= args.length) {
      throw ArgumentError('Missing value for $option');
    }
    return args[index];
  }
}

List<String> _ipAdapterFileVariables(bool plus) => [
  'LLAMADART_SD15_IP_ADAPTER',
  'LLAMADART_SD15_CLIP_VISION',
  'LLAMADART_IP_ADAPTER_NATIVE_RGB',
  if (plus) 'LLAMADART_SD15_IP_ADAPTER_PLUS',
];

Future<void> main(List<String> args) async {
  LocalE2eResult result;
  try {
    result = await runLocalE2e(args);
  } on FormatException catch (error) {
    result = LocalE2eResult(64, stderr: '${error.message}\n');
  } on ArgumentError catch (error) {
    result = LocalE2eResult(64, stderr: '$error\n');
  }

  if (result.stdout.isNotEmpty) {
    stdout.write(result.stdout);
  }
  if (result.stderr.isNotEmpty) {
    stderr.write(result.stderr);
  }
  await stdout.flush();
  await stderr.flush();
  exit(result.exitCode);
}

bool _isRemoteModel(String model) =>
    RegExp(r'^https?://', caseSensitive: false).hasMatch(model);
