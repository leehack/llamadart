import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../serve_static_with_headers.dart';
import 'bundle.dart';

Future<int> runWebValidation(
  String root,
  String package,
  Map<String, String> options,
) async {
  final bundlePath = options['bundle'];
  final outPath = options['out'];
  final port = int.tryParse(options['port'] ?? '0');
  if (bundlePath == null || outPath == null) {
    throw const FormatException('web requires --bundle and --out');
  }
  if (port == null || port < 0 || port > 65535) {
    throw const FormatException('Invalid Web validation port');
  }
  final bundle = Directory(p.absolute(bundlePath));
  final out = Directory(p.absolute(outPath));
  if (out.existsSync() || p.isWithin(bundle.path, out.path)) {
    throw const FormatException(
      'Web validation needs a new directory outside the bundle',
    );
  }
  final manifest = await verifyBundle(bundle);
  if (manifest['target'] != 'web') {
    throw const FormatException('Web validation requires a Web bundle');
  }
  final profile = options['profile'] ?? manifest['profile'];
  if (profile is! String ||
      !RegExp(r'^[a-z][a-z0-9-]{0,63}$').hasMatch(profile)) {
    throw const FormatException('Invalid Web validation profile');
  }
  final bundledProfile = File(
    p.join(
      bundle.path,
      'assets',
      'packages',
      'llamadart_validation',
      'assets',
      'profiles',
      '$profile.json',
    ),
  );
  if (!bundledProfile.existsSync()) {
    throw const FormatException(
      'Requested profile is absent from the Web bundle',
    );
  }
  final modelOption = options['local-model'];
  final localModel = modelOption == null ? null : File(modelOption);
  Uri? lockedUrl;
  if (localModel != null) {
    final data = jsonDecode(bundledProfile.readAsStringSync()) as Map;
    final lock = data['model'] as Map;
    if (!localModel.existsSync() ||
        await localModel.length() != lock['bytes'] ||
        (await sha256.bind(localModel.openRead()).first).toString() !=
            lock['sha256']) {
      throw const FormatException(
        'Local model does not match the bundled size and SHA256',
      );
    }
    lockedUrl = Uri.parse(lock['url'] as String);
  }
  final python = p.join(
    root,
    '.dart_tool',
    'playwright-python',
    Platform.isWindows ? 'Scripts' : 'bin',
    Platform.isWindows ? 'python.exe' : 'python',
  );
  if (!File(python).existsSync()) {
    throw const FormatException(
      'Install Playwright in .dart_tool/playwright-python first',
    );
  }
  final server = await bindCoiServer(
    port: port,
    handler: (request) {
      if (localModel != null &&
          request.uri.path ==
              '/_validation_model/${lockedUrl!.pathSegments.last}') {
        request.response.headers.set('Access-Control-Allow-Origin', '*');
        return serveStaticFile(request, localModel);
      }
      return serveDirectory(request, bundle);
    },
  );
  try {
    out.createSync(recursive: true);
    final origin = 'http://127.0.0.1:${server.port}';
    final capture = await Process.run(python, [
      p.join(root, 'tool', 'testing', 'playwright_validation_web.py'),
      '--url',
      '$origin/?profile=$profile',
      '--profile',
      profile,
      '--out',
      out.path,
      if (options.containsKey('headed')) '--headed',
      if (lockedUrl != null) ...['--model-url', lockedUrl.toString()],
    ]);
    if (capture.exitCode == 2) {
      stderr.writeln(
        'Install Playwright 1.66.1 or newer in .dart_tool/playwright-python '
        'for browser worker console attribution.',
      );
      return 1;
    }
    if (capture.exitCode == 3) {
      stderr.writeln('Install Google Chrome to run Web validation.');
      return 1;
    }
    if (capture.exitCode != 0) {
      stderr.writeln(
        'Chrome capture failed. Inspect the redacted console.log.',
      );
    }
    final browserVersion = capture.stdout.toString().trim();
    if (RegExp(
      r'^(?:Chrome|HeadlessChrome)/[0-9.]+$',
    ).hasMatch(browserVersion)) {
      stdout.writeln(browserVersion);
    }
    if (!File(p.join(out.path, 'events.jsonl')).existsSync()) return 1;
    final report = await Process.run(Platform.resolvedExecutable, [
      'run',
      'bin/report.dart',
      out.path,
      '--native-log',
      p.join(out.path, 'console.log'),
    ], workingDirectory: package);
    if (report.exitCode != 0) {
      stderr.writeln(
        'Web report did not qualify. Inspect the capture and report files.',
      );
    }
    return capture.exitCode == 0 ? report.exitCode : 1;
  } finally {
    await server.close(force: true);
  }
}
