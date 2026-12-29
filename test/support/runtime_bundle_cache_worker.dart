import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:logging/logging.dart';

import '../../hook/build.dart' as hook;

const fixtureBundle = 'linux-arm64';
const fixtureTag = 'v9.9.9';

const llamaLibraries = {
  'libllamadart.so',
  'libmtmd.so',
  'libllama.so',
  'libllama-common.so',
  'libggml.so',
  'libggml-base.so',
  'libggml-cpu.so',
};
const liteRtLibraries = {'libLiteRtLm.so', 'libLiteRtGpuAccelerator.so'};
const stableDiffusionLibraries = {'libstable-diffusion.so'};

void main(List<String> args) async {
  final [kind, packageRoot, serverUrl, digest, bundle, mode] = args;
  final records = Logger.root.onRecord.listen((record) {
    stdout.writeln(record.message);
  });
  try {
    final log = Logger('hook cache fixture');
    Future<Directory> acquire() => hook.withRuntimeBundleHttpClientForTesting(
      () => _LocalClient(Uri.parse(serverUrl)),
      () => switch (kind) {
        'llama_cpp' => hook.acquireNativeBundleForTesting(
          packageRoot: packageRoot,
          bundle: bundle,
          tag: fixtureTag,
          log: log,
        ),
        'litert_lm' => hook.acquireLiteRtLmBundleForTesting(
          packageRoot: packageRoot,
          bundleSpec: LiteRtLmBundleSpec(
            bundle,
            sha256: digest,
            requiredLibraries: liteRtLibraries,
          ),
          log: log,
        ),
        'stable_diffusion' => hook.acquireStableDiffusionBundleForTesting(
          packageRoot: packageRoot,
          bundleSpec: StableDiffusionBundleSpec(
            bundle,
            sha256: digest,
            requiredLibraries: stableDiffusionLibraries,
          ),
          log: log,
        ),
        _ => throw ArgumentError.value(kind),
      },
    );
    final extractedDir = mode == 'short-wait'
        ? await hook.withNativeCacheLockTimeoutForTesting(
            const Duration(milliseconds: 500),
            acquire,
          )
        : await acquire();
    stdout.writeln('ACQUIRED ${extractedDir.path}');
    if (mode == 'hold-open') {
      await stdin.transform(utf8.decoder).first;
    }
  } finally {
    await records.cancel();
  }
}

class _LocalClient extends http.BaseClient {
  _LocalClient(this.server);
  final Uri server;
  final _client = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => _client.send(
    http.Request(request.method, server.resolve(request.url.path)),
  );

  @override
  void close() => _client.close();
}
