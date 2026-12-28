@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/platform/io/native_diagnostics_loader_errors.dart';
import 'package:test/test.dart';

void main() {
  for (final (os, text, code, dependency, version, osError) in [
    (
      'linux',
      'libvulkan.so.1: cannot open shared object file: No such file or directory',
      'VULKAN_LOADER_MISSING',
      'libvulkan.so.1',
      null,
      null,
    ),
    (
      'linux',
      'libcudart.so.12: cannot open shared object file: No such file or directory',
      'CUDA_RUNTIME_MISSING',
      'libcudart.so.12',
      null,
      null,
    ),
    (
      'linux',
      'libusername_canary.so: cannot open shared object file: No such file or directory',
      'DEPENDENCY_UNAVAILABLE',
      'other',
      null,
      null,
    ),
    (
      'linux',
      "/lib/libc.so.6: version `GLIBC_2.38' not found (required by /private/artifact.so)",
      'GLIBC_VERSION_MISMATCH',
      null,
      'GLIBC_2.38',
      null,
    ),
    (
      'linux',
      '/tmp/artifact: wrong ELF class: ELFCLASS32',
      'BINARY_INCOMPATIBLE',
      null,
      null,
      null,
    ),
    (
      'linux',
      '/tmp/artifact: failed to map segment from shared object',
      'PATH_BLOCKED_OR_PERMISSION_DENIED',
      null,
      null,
      null,
    ),
    (
      'windows',
      'The specified module could not be found. (error code: 126)',
      'VCRUNTIME_MISSING',
      'msvcp140.dll',
      null,
      126,
    ),
    ('windows', 'error code 193', 'BINARY_INCOMPATIBLE', null, null, 193),
    (
      'windows',
      'error code 5',
      'PATH_BLOCKED_OR_PERMISSION_DENIED',
      null,
      null,
      5,
    ),
    ('windows', 'error code 1114', 'LOADER_FAILED', null, null, 1114),
    (
      'macos',
      "dlopen(/tmp/artifact, 0x0001): tried: '/tmp/artifact' (library load disallowed by system policy)",
      'MACOS_CODESIGN_OR_QUARANTINE',
      null,
      null,
      null,
    ),
    (
      'macos',
      "dlopen(/tmp/artifact, 0x0001): tried: '/tmp/artifact' (mach-o file, but incompatible architecture (have 'x86_64', need 'arm64'))",
      'BINARY_INCOMPATIBLE',
      null,
      null,
      null,
    ),
    (
      'macos',
      "dlopen(/tmp/artifact, 0x0001): tried: '/tmp/artifact' (permission denied), '/tmp/artifact' (library load disallowed by system policy)",
      'LOADER_FAILED',
      null,
      null,
      null,
    ),
    (
      'macos',
      "dlopen(/tmp/artifact, 0x0001): tried: '/tmp/artifact' (slice is not valid mach-o file), '/tmp/other' (permission denied)",
      'LOADER_FAILED',
      null,
      null,
      null,
    ),
  ]) {
    test('$os classifies $code from loader evidence', () {
      final result = classifyNativeLoaderFailure(
        text,
        os: os,
        artifact: '/tmp/artifact',
        windowsDependencies: const ['msvcp140.dll'],
        missingWindowsLibraries: (names) => names,
      );
      expect(result, (
        code: code,
        dependency: dependency,
        version: version,
        osError: osError,
      ));
    });
  }

  test('Android errors retain only allowlisted linker evidence', () {
    const artifact = 'libllamadart.so';
    for (final (error, code, dependency) in [
      (
        'dlopen failed: library "libOpenCL.so" is not accessible for the '
            'namespace "PRIVATE_NAMESPACE"',
        'LINKER_NAMESPACE_BLOCKED',
        'libopencl.so',
      ),
      (
        'dlopen failed: library "libOpenCL.so" not found',
        'DEPENDENCY_UNAVAILABLE',
        'libopencl.so',
      ),
      (
        'dlopen failed: library "libusername_canary.so" not found',
        'DEPENDENCY_UNAVAILABLE',
        'other',
      ),
      (
        'dlopen failed: "/data/app/PRIVATE/libllamadart.so" is 32-bit instead of 64-bit',
        'BINARY_INCOMPATIBLE',
        null,
      ),
      (
        'dlopen failed: library "libllamadart.so" not found',
        'NOT_INSTALLED',
        null,
      ),
    ]) {
      final result = classifyNativeLoaderFailure(
        error,
        os: 'android',
        artifact: artifact,
      );
      expect(result.code, code, reason: error);
      expect(result.dependency, dependency);
    }
  });

  test('iOS reports a device signing refusal from dyld', () {
    const artifact = '/tmp/private/App.app/Frameworks/llama.framework/llama';
    expect(
      classifyNativeLoaderFailure(
        "dlopen($artifact, 0x0001): tried: '$artifact' "
        '(library load disallowed by system policy)',
        os: 'ios',
        artifact: artifact,
      ).code,
      'CODESIGN_OR_POLICY_BLOCKED',
    );
  });

  test('names and other unknown detail do not emit data or trigger advice', () {
    for (final keyword in [
      'quarantine',
      'malware',
      'permission denied',
      'GLIBC_2.38',
      'libvulkan.so.1',
    ]) {
      final filename = "$keyword-ünîco'de.dylib";
      final artifact = "/tmp/$keyword user/$filename";
      final error =
          "dlopen($artifact, 0x0006): tried: '$artifact' (slice is not valid mach-o file)";
      final mac = classifyNativeLoaderFailure(
        error,
        os: 'macos',
        artifact: artifact,
      );
      final linux = classifyNativeLoaderFailure(
        "Failed to load dynamic library '$artifact': unexpected error for $keyword and UNLABELLED_TOKEN",
        os: 'linux',
        artifact: artifact,
        privateNames: [keyword],
      );
      for (final result in [mac, linux]) {
        expect(result.code, 'LOADER_FAILED');
        expect(result.dependency, isNull);
        expect(result.version, isNull);
        expect(jsonEncode(result.code), isNot(contains('UNLABELLED_TOKEN')));
      }
    }
  });

  test('Windows numeric errors are independent of private names', () {
    for (final name in ['e', 'error', '126']) {
      final result = classifyNativeLoaderFailure(
        "Failed to load dynamic library 'probe.dll': The specified module could not be found. (error code: 126)",
        os: 'windows',
        artifact: 'probe.dll',
        privateNames: [name],
      );
      expect(result.code, 'DEPENDENCY_UNAVAILABLE');
      expect(result.osError, 126);
    }
  });

  for (final code in [225, 1260]) {
    test('Windows policy error $code is distinguished from unknown errors', () {
      expect(
        classifyNativeLoaderFailure(
          'error code $code',
          os: 'windows',
          artifact: 'probe.dll',
        ).code,
        'PATH_BLOCKED_OR_PERMISSION_DENIED',
      );
    });
  }

  test('macOS maps the signing reason about different Team IDs', () {
    const artifact = '/tmp/probe.dylib';
    final result = classifyNativeLoaderFailure(
      "dlopen($artifact, 0x0001): tried: '$artifact' "
      "(code signature in <UUID> '$artifact' rejected: "
      'mapping process and mapped file have different Team IDs)',
      os: 'macos',
      artifact: artifact,
    );
    expect(result.code, 'MACOS_CODESIGN_OR_QUARANTINE');
  });

  test('private fragments cannot manufacture a loader reason', () {
    const artifact = '/tmp/probe.dylib';
    for (final (reason, privateNames) in [
      ('permission denied is a private display name', ['permission denied']),
      ('"permission denied" is a quoted filename', <String>[]),
      ('code signature in /tmp/not valid (fixture name)', <String>[]),
      ('/tmp/permission denied', <String>[]),
    ]) {
      expect(
        classifyNativeLoaderFailure(
          "dlopen($artifact, 0x0001): tried: '$artifact' ($reason)",
          os: 'macos',
          artifact: artifact,
          privateNames: privateNames,
        ).code,
        'LOADER_FAILED',
      );
    }
  });

  for (final (kind, mainCode, expected) in [
    ('architecture', 'BINARY_INCOMPATIBLE', 'BINARY_INCOMPATIBLE'),
    ('dependency', 'DEPENDENCY_UNAVAILABLE', 'DEPENDENCY_UNAVAILABLE'),
    ('unreadable', 'LOADER_FAILED', 'PATH_BLOCKED_OR_PERMISSION_DENIED'),
    ('unsigned', 'LOADER_FAILED', 'MACOS_CODESIGN_OR_QUARANTINE'),
    ('truncated', 'LOADER_FAILED', 'LOADER_FAILED'),
  ]) {
    test('real dyld diagnoses a $kind library', () async {
      ProcessResult compiler;
      try {
        compiler = await Process.run('cc', ['--version']);
      } on ProcessException {
        markTestSkipped('Clang is unavailable on this macOS host.');
        return;
      }
      if (compiler.exitCode != 0) {
        markTestSkipped('The macOS command-line compiler is unavailable.');
        return;
      }
      final dir = Directory.systemTemp.createTempSync('loader_reason_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final c = File('${dir.path}/probe.c')
        ..writeAsStringSync('int probe(void) { return 17; }');
      final artifact = "${dir.path}/quarantine ü's.dylib";
      Future<void> command(String executable, List<String> arguments) async {
        final result = await Process.run(executable, arguments);
        expect(result.exitCode, 0, reason: '$executable: ${result.stderr}');
      }

      if (kind == 'architecture') {
        final other = Abi.current() == Abi.macosArm64 ? 'x86_64' : 'arm64';
        await command('cc', [
          '-arch',
          other,
          '-dynamiclib',
          c.path,
          '-o',
          artifact,
        ]);
      } else if (kind == 'dependency') {
        final dependency = '${dir.path}/libdiagnostic_missing.dylib';
        await command('cc', [
          '-dynamiclib',
          '-install_name',
          '@rpath/libdiagnostic_missing.dylib',
          c.path,
          '-o',
          dependency,
        ]);
        c.writeAsStringSync(
          'extern int probe(void); int outer(void) { return probe(); }',
        );
        await command('cc', [
          '-dynamiclib',
          c.path,
          dependency,
          '-Wl,-rpath,@loader_path',
          '-o',
          artifact,
        ]);
        File(dependency).deleteSync();
      } else {
        await command('cc', ['-dynamiclib', c.path, '-o', artifact]);
        switch (kind) {
          case 'unreadable':
            await command('chmod', ['000', artifact]);
          case 'unsigned':
            try {
              final tool = await Process.run('codesign', [
                '--remove-signature',
                artifact,
              ]);
              if (tool.exitCode != 0) {
                markTestSkipped(
                  'codesign could not remove the fixture signature.',
                );
                return;
              }
            } on ProcessException {
              markTestSkipped('codesign is unavailable on this macOS host.');
              return;
            }
          case 'truncated':
            final file = File(artifact);
            file.writeAsBytesSync(file.readAsBytesSync().take(64).toList());
        }
      }

      try {
        DynamicLibrary.open(artifact);
        if (kind == 'unsigned' || kind == 'unreadable') {
          markTestSkipped('This macOS process permits the $kind fixture.');
          return;
        }
        fail('Fixture did not reach the expected dyld error path.');
      } on ArgumentError catch (error) {
        final result = classifyNativeLoaderFailure(
          error,
          os: 'macos',
          artifact: artifact,
        );
        // This is main's loader classifier on the same live error, with paths
        // used only inside the test's fixtures.
        final raw = error.toString().toLowerCase();
        final baseline =
            RegExp(
              r'incompatible architecture|wrong elf class|invalid elf header|not a valid win32 application|error code:? 193\b',
            ).hasMatch(raw)
            ? 'BINARY_INCOMPATIBLE'
            : RegExp(
                r'library not loaded|cannot open shared object|error code:? 126\b',
              ).hasMatch(raw)
            ? 'DEPENDENCY_UNAVAILABLE'
            : 'LOADER_FAILED';
        if (Platform.environment.containsKey('DOCTOR_DYLD_EVIDENCE')) {
          print(
            '$kind: $baseline -> ${result.code}: ${error.message.toString().replaceAll(artifact, '<artifact>').replaceAll(dir.path, '<fixture-dir>')}',
          );
        }
        expect(baseline, mainCode);
        expect(result.code, expected);
        if (kind == 'dependency') expect(result.dependency, 'other');
      }
    }, skip: !Platform.isMacOS ? 'Requires the macOS dyld loader.' : false);
  }

  test('reads dyld resolved paths only when asked to', () {
    const artifact = 'llamadart.framework/llamadart';
    const resolved = '/app/Contents/Frameworks/$artifact';
    NativeLoaderFailure classify(String reason, {required bool search}) =>
        classifyNativeLoaderFailure(
          "dlopen($artifact, 0x0001): tried: '$artifact' (no such file), "
          "'$resolved' ($reason)",
          os: 'macos',
          artifact: artifact,
          acceptDyldSearch: search,
        );

    for (final reason in ['no such file', 'errno=13']) {
      expect(classify(reason, search: false).code, 'LOADER_FAILED');
    }
    expect(classify('no such file', search: true).code, 'ARTIFACT_MISSING');
    expect(
      classifyNativeLoaderFailure(
        "dlopen($artifact, 0x0001): tried: '/Bob's Mac/$artifact' (errno=13)",
        os: 'macos',
        artifact: artifact,
        acceptDyldSearch: true,
      ).code,
      'PATH_BLOCKED_OR_PERMISSION_DENIED',
    );
    expect(
      classify('errno=13', search: true).code,
      'PATH_BLOCKED_OR_PERMISSION_DENIED',
    );
    // An absolute path is still judged on its own entry alone.
    expect(
      classifyNativeLoaderFailure(
        "dlopen(/a/lib.dylib, 0x0001): tried: '/a/lib.dylib' (no such file), "
        "'/OS/a/lib.dylib' (errno=13)",
        os: 'macos',
        artifact: '/a/lib.dylib',
        acceptDyldSearch: true,
      ).code,
      'LOADER_FAILED',
    );
  });
}
