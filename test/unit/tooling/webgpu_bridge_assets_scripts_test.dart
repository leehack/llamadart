@TestOn('vm')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/bounded_process.dart';

// A made-up release past the npm-route floor: the scripts see fake assets only.
const String _fakeTag = 'v9.9.9';

const _imageFiles = [
  'llama_webgpu_image_bridge.js',
  'llama_webgpu_image_bridge_worker.js',
  'llama_webgpu_image_bridge.d.ts',
  'sd_webgpu_core.js',
  'sd_webgpu_core.wasm',
];

const _coreFiles = [
  'llama_webgpu_bridge.js',
  'llama_webgpu_bridge_worker.js',
  'llama_webgpu_core.js',
  'llama_webgpu_core.wasm',
  'llama_webgpu_core_mem64.js',
  'llama_webgpu_core_mem64.wasm',
];

void main() {
  late Directory root;
  late Directory bin;
  late Directory outDir;

  setUp(() {
    root = Directory.systemTemp.createTempSync('webgpu-assets-script-');
    bin = Directory(p.join(root.path, 'bin'))..createSync();
    outDir = Directory(p.join(root.path, 'webgpu_bridge'));
    final names = [..._coreFiles, ..._imageFiles].join(' ');
    _writeExecutable(p.join(bin.path, 'curl'), '''
#!/usr/bin/env bash
out=""; url=""; head=0
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    -o) out="\$2"; shift 2 ;;
    -I|-fsI) head=1; shift ;;
    -*) shift ;;
    *) url="\$1"; shift ;;
  esac
done
name="\${url##*/}"
case "\$name" in
  llama_webgpu_bridge.js|llama_webgpu_core.js|llama_webgpu_core.wasm|\\
  llama_webgpu_bridge_worker.js|llama_webgpu_core_mem64.js|\\
  llama_webgpu_core_mem64.wasm|llama_webgpu_image_bridge.js|\\
  llama_webgpu_image_bridge_worker.js|llama_webgpu_image_bridge.d.ts|\\
  sd_webgpu_core.js|sd_webgpu_core.wasm|manifest.json|sha256sums.txt) ;;
  *) exit 22 ;;
esac
[[ "\$head" == 1 ]] && exit 0
if [[ "\$name" == sha256sums.txt ]]; then
  for f in $names; do
    printf '%s  %s\\n' "\$(printf 'fake %s' "\$f" | shasum -a 256 | cut -d' ' -f1)" "\$f"
  done > "\$out"
else
  printf 'fake %s' "\$name" > "\$out"
fi
''');
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<ProcessResult> fetch([List<String> args = const []]) {
    return runBoundedProcess(
      'bash',
      ['scripts/fetch_webgpu_bridge_assets.sh', ...args],
      timeout: const Duration(seconds: 60),
      environment: {
        'PATH': '${bin.path}:${Platform.environment['PATH']}',
        'WEBGPU_BRIDGE_OUT_DIR': outDir.path,
        'WEBGPU_BRIDGE_ASSETS_TAG': _fakeTag,
      },
    );
  }

  Set<String> vendored() => outDir
      .listSync()
      .whereType<File>()
      .map((file) => p.basename(file.path))
      .toSet();

  group('fetch_webgpu_bridge_assets.sh', () {
    test('removes image files left by an earlier --image run', () async {
      final withImage = await fetch(['--image']);
      expect(withImage.exitCode, 0, reason: '${withImage.stderr}');
      expect(vendored(), containsAll(_imageFiles));

      final withoutImage = await fetch();
      expect(withoutImage.exitCode, 0, reason: '${withoutImage.stderr}');
      expect(vendored().intersection(_imageFiles.toSet()), isEmpty);
      final sums = File(p.join(outDir.path, 'sha256sums.txt'));
      expect(sums.readAsStringSync(), isNot(contains('image')));
      expect(sums.readAsStringSync(), contains('llama_webgpu_core.wasm'));
    });

    test('keeps image files for --image', () async {
      final result = await fetch(['--image']);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final sums = File(p.join(outDir.path, 'sha256sums.txt'));
      for (final name in _imageFiles) {
        expect(sums.readAsStringSync(), contains(name));
      }
    });
  }, skip: Platform.isWindows ? 'requires a POSIX Bash runtime' : false);

  group('validate_chat_app_web_build.sh', () {
    late Directory build;

    void writeSums(List<String> names) {
      final result = Process.runSync('shasum', [
        '-a',
        '256',
        ...names,
      ], workingDirectory: p.join(build.path, 'webgpu_bridge'));
      expect(result.exitCode, 0, reason: '${result.stderr}');
      File(
        p.join(build.path, 'webgpu_bridge', 'sha256sums.txt'),
      ).writeAsStringSync(result.stdout as String);
    }

    setUp(() {
      build = Directory(p.join(root.path, 'build'))..createSync();
      File(p.join(build.path, 'index.html')).writeAsStringSync(
        "  const defaultBridgeAssetsTag = '$_fakeTag';\n"
        "  const defaultBridgeLlamaCppTag = 'b1';\n",
      );
      for (final name in ['flutter_bootstrap.js', 'main.dart.js']) {
        File(p.join(build.path, name)).writeAsStringSync('x');
      }
      final bridge = Directory(p.join(build.path, 'webgpu_bridge'))
        ..createSync();
      for (final name in [..._coreFiles, ..._imageFiles]) {
        final file = File(p.join(bridge.path, name));
        if (name.endsWith('.wasm')) {
          file.writeAsBytesSync([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0]);
        } else {
          file.writeAsStringSync('fake $name');
        }
      }
      File(p.join(bridge.path, 'manifest.json')).writeAsStringSync(
        '{"bridge_assets_tag":"$_fakeTag","llama_cpp_tag":"b1"}',
      );
      writeSums(_coreFiles);
    });

    Future<ProcessResult> validate([List<String> args = const []]) {
      return runBoundedProcess('bash', [
        'scripts/validate_chat_app_web_build.sh',
        ...args,
        build.path,
      ], timeout: const Duration(seconds: 60));
    }

    test('rejects a bridge file missing from sha256sums.txt', () async {
      final result = await validate();
      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('not listed in sha256sums.txt: '));
    });

    test('accepts a build whose vendored files are all listed', () async {
      for (final name in _imageFiles) {
        File(p.join(build.path, 'webgpu_bridge', name)).deleteSync();
      }
      final result = await validate();
      expect(result.exitCode, 0, reason: '${result.stderr}');
    });

    test('accepts --image when the image files are listed', () async {
      writeSums([..._coreFiles, ..._imageFiles]);
      final result = await validate(['--image']);
      expect(result.exitCode, 0, reason: '${result.stderr}');
    });

    test('rejects a text-only build when image assets are required', () async {
      for (final name in _imageFiles) {
        File(p.join(build.path, 'webgpu_bridge', name)).deleteSync();
      }
      final result = await validate(['--image']);
      expect(result.exitCode, isNot(0));
      expect(
        result.stderr,
        contains(
          'missing or empty build asset: webgpu_bridge/llama_webgpu_image_bridge.js',
        ),
      );
    });
  }, skip: Platform.isWindows ? 'requires a POSIX Bash runtime' : false);

  test(
    'deployment verification checks each hosted image runtime asset',
    () async {
      _writeExecutable(p.join(root.path, 'curl'), r'''#!/usr/bin/env bash
case "$2" in
  */llamadart-build.json\?*) printf '%s\n' '{"commit":"expected-sha"}' ;;
  */"$MISSING_ASSET"\?*) exit 22 ;;
  */\?*) printf '%s\n' 'cross-origin-opener-policy: same-origin' 'cross-origin-embedder-policy: require-corp' ;;
esac
''');
      for (final name in [
        '',
        ..._imageFiles.where((file) => !file.endsWith('.d.ts')),
      ]) {
        final result = await runBoundedProcess(
          'bash',
          [
            'scripts/verify_chat_app_web_deployment.sh',
            'https://chat-app.example',
            'expected-sha',
          ],
          environment: {
            'PATH': '${root.path}:${Platform.environment['PATH']}',
            'MISSING_ASSET': name.isEmpty ? 'unused' : name,
            'CHAT_APP_DEPLOY_VERIFY_ATTEMPTS': '1',
            'CHAT_APP_DEPLOY_VERIFY_RETRY_SECONDS': '0',
          },
          timeout: const Duration(seconds: 15),
        );
        expect(
          result.exitCode,
          name.isEmpty ? 0 : 22,
          reason: '$name\n${result.stderr}',
        );
      }
    },
    skip: Platform.isWindows ? 'requires a POSIX Bash runtime' : false,
  );
}

void _writeExecutable(String path, String contents) {
  Directory(p.dirname(path)).createSync(recursive: true);
  File(path).writeAsStringSync(contents);
  final chmod = Process.runSync('chmod', ['+x', path]);
  expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
}
