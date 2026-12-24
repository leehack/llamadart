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

  test('real dyld leaves an invalid quarantine-named library unclassified', () {
    final dir = Directory.systemTemp.createTempSync('loader_reason_');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final name in ['control.dylib', "quarantine ü's.dylib"]) {
      final file = File('${dir.path}/$name')
        ..writeAsStringSync('invalid binary');
      try {
        DynamicLibrary.open(file.path);
        fail('invalid fixture did not reach dyld');
      } on ArgumentError catch (error) {
        expect(error.toString(), contains('is not valid mach-o file'));
        expect(
          classifyNativeLoaderFailure(
            error,
            os: 'macos',
            artifact: file.path,
          ).code,
          'LOADER_FAILED',
        );
      }
    }
  }, skip: !Platform.isMacOS);
}
