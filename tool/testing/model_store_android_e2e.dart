import 'dart:io';

import 'package:path/path.dart' as p;

/// Builds a throwaway app around `llamadart_model_store` and, on `--device`,
/// runs its Kotlin unit tests and on-device transfer checks. Needs an Android
/// 14+ emulator or device that may be used for testing.
///
/// `--manual-url <url>` installs the app that ensures that URL on every launch,
/// for process-death checks, instead. `--keep` leaves the app for reuse.
Future<void> main(List<String> args) async {
  String? option(String name) {
    final index = args.indexOf(name);
    return index < 0 || index + 1 >= args.length ? null : args[index + 1];
  }

  final device = option('--device');
  if (device == null) {
    stderr.writeln('Pass --device <adb serial>.');
    exit(64);
  }
  final manualUrl = option('--manual-url');
  final root = Directory.current.path;
  final package = p.join(root, 'packages', 'llamadart_model_store');
  final sources = p.join(package, 'tool', 'android_e2e');
  final work = await Directory.systemTemp.createTemp('model_store_android_');
  final app = p.join(work.path, 'app');

  Future<void> run(
    String executable,
    List<String> arguments, {
    String? directory,
  }) async {
    stdout.writeln('\$ $executable ${arguments.join(' ')}');
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: directory ?? app,
      mode: ProcessStartMode.inheritStdio,
    );
    final code = await process.exitCode;
    if (code != 0) {
      throw ProcessException(executable, arguments, 'exit $code', code);
    }
  }

  try {
    await run('flutter', [
      'create',
      '--platforms=android',
      '--org=com.leehack.e2e',
      '--project-name=model_store_e2e',
      app,
    ], directory: work.path);
    await File(p.join(app, 'pubspec.yaml')).writeAsString('''
name: model_store_e2e
publish_to: none
environment:
  sdk: ^3.10.7
dependencies:
  flutter:
    sdk: flutter
  llamadart:
    path: ${_yaml(root)}
  llamadart_model_store:
    path: ${_yaml(package)}
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter
dependency_overrides:
  llamadart:
    path: ${_yaml(root)}
hooks:
  user_defines:
    llamadart:
      llamadart_native_runtimes: llama_cpp
''');
    await File(
      p.join(app, 'android', 'gradle.properties'),
    ).writeAsString('org.gradle.workers.max=2\n', mode: FileMode.append);
    final main = p.join(app, 'android', 'app', 'src', 'main');
    await Directory(p.join(main, 'res', 'xml')).create(recursive: true);
    await File(
      p.join(sources, 'network_security_config.xml'),
    ).copy(p.join(main, 'res', 'xml', 'network_security_config.xml'));
    final manifest = File(p.join(main, 'AndroidManifest.xml'));
    await manifest.writeAsString(
      (await manifest.readAsString()).replaceFirst(
        '<application',
        '<uses-permission android:name="android.permission.INTERNET"/>\n'
            '    <uses-permission '
            'android:name="android.permission.POST_NOTIFICATIONS"/>\n'
            '    <application\n'
            '        android:networkSecurityConfig="@xml/network_security_config"',
      ),
    );
    await File(
      p.join(sources, 'main.dart'),
    ).copy(p.join(app, 'lib', 'main.dart'));
    await Directory(p.join(app, 'test')).delete(recursive: true);
    await Directory(p.join(app, 'integration_test')).create();
    await File(
      p.join(sources, 'transfers_test.dart'),
    ).copy(p.join(app, 'integration_test', 'transfers_test.dart'));
    await run('flutter', ['pub', 'get']);

    if (manualUrl != null) {
      await run('flutter', [
        'build',
        'apk',
        '--debug',
        '--target-platform=android-arm64',
        '--dart-define=E2E_URL=$manualUrl',
      ]);
      await run('adb', [
        '-s',
        device,
        'install',
        '-r',
        p.join(app, 'build', 'app', 'outputs', 'flutter-apk', 'app-debug.apk'),
      ]);
    } else {
      await run('flutter', [
        'test',
        'integration_test/transfers_test.dart',
        '-d',
        device,
      ]);
      await run(p.join(app, 'android', 'gradlew'), [
        '--max-workers=2',
        ':llamadart_model_store:testDebugUnitTest',
      ], directory: p.join(app, 'android'));
    }
  } finally {
    if (args.contains('--keep')) {
      stdout.writeln('Kept $app');
    } else {
      await work.delete(recursive: true);
    }
  }
}

String _yaml(String path) => "'${path.replaceAll("'", "''")}'";
