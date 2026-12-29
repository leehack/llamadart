@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../support/dart_script_snapshot.dart';
import '../../support/runtime_bundle_cache_worker.dart' as fixture;

const _workerTimeout = Duration(seconds: 30);

void main() {
  late String workerScript;
  setUpAll(() async {
    workerScript = await compileDartScript(
      'test/support/runtime_bundle_cache_worker.dart',
    );
  });

  for (final kind in ['llama_cpp', 'litert_lm', 'stable_diffusion']) {
    group(kind, () {
      late Directory root;
      late _BundleServer bundle;

      setUp(() async {
        root = await Directory.systemTemp.createTemp('hook-cache-');
        addTearDown(() => root.delete(recursive: true));
        bundle = await _BundleServer.start(kind, root, workerScript);
        addTearDown(bundle.close);
      });

      test('shares an empty cache across two build processes', () async {
        final first = await bundle.startWorker();
        final partial = await bundle.waitForPartialDownload();
        expect(path.basename(partial.path), 'a');
        expect(bundle.archiveFile.existsSync(), isFalse);
        final second = await bundle.startWorker();
        await Future.any([
          bundle.secondDownload.future.then((_) => second.done),
          second.waitingForCache.future,
          second.done,
        ]).timeout(_workerTimeout);
        bundle.finishFirstDownload.complete();
        final firstPath = await bundle.expectComplete(first);
        if (!Platform.isWindows) {
          final extracted = Directory(firstPath);
          expect(
            extracted.statSync().modeString(),
            extracted.parent.statSync().modeString(),
          );
        }
        expect(await bundle.expectComplete(second), firstPath);
        expect(second.output, isNot(contains('Extracted ')));
        expect(
          await bundle.expectComplete(await bundle.startWorker()),
          firstPath,
        );
        expect(bundle.downloads, 1);
        if (kind == 'llama_cpp') {
          expect(bundle.checksumRequests, 1);
          expect(bundle.manifestRequests, 1);
        }
      }, timeout: const Timeout(Duration(seconds: 90)));

      test('recovers after the writer is killed during download', () async {
        final first = await bundle.startWorker();
        final abandonedStage = (await bundle.waitForPartialDownload()).parent;
        final otherStage = await abandonedStage.parent.createTemp('.s-');
        File(path.join(otherStage.path, 'k')).writeAsStringSync('file:other');
        final second = await bundle.startWorker();
        await second.waitingForCache.future.timeout(_workerTimeout);
        expect(first.process.kill(ProcessSignal.sigkill), isTrue);
        expect(await first.done.timeout(_workerTimeout), isNot(0));
        bundle.finishFirstDownload.complete();

        await bundle.expectComplete(second);
        expect(bundle.downloads, 2);
        expect(abandonedStage.existsSync(), isFalse);
        expect(otherStage.existsSync(), isTrue);
      }, timeout: const Timeout(Duration(seconds: 90)));

      test('rejects corrupted bytes and leaves the cache usable', () async {
        bundle.corrupt = true;
        bundle.finishFirstDownload.complete();
        final corrupted = await bundle.startWorker();
        expect(await corrupted.done.timeout(_workerTimeout), isNot(0));
        expect(corrupted.output, contains('NativeArchiveDigestException'));
        expect(corrupted.output, contains(bundle.archiveName));
        expect(bundle.stages, isEmpty);
        expect(
          bundle.files.where(
            (file) => path.basename(file.path) == bundle.archiveName,
          ),
          isEmpty,
        );

        bundle.corrupt = false;
        await bundle.expectComplete(await bundle.startWorker());
        expect(bundle.downloads, 2);
      }, timeout: const Timeout(Duration(seconds: 90)));
    });
  }

  group('bundle lock lifetime', () {
    late _BundleServer bundle;
    setUp(() async {
      final root = await Directory.systemTemp.createTemp('hook-cache-');
      addTearDown(() => root.delete(recursive: true));
      bundle = await _BundleServer.start('llama_cpp', root, workerScript);
      addTearDown(bundle.close);
    });

    test('a verified warm cache bypasses a held lock', () async {
      bundle.finishFirstDownload.complete();
      final extracted = await bundle.expectComplete(await bundle.startWorker());
      final marker = File('$extracted.json');
      final initialMarker = marker.readAsStringSync();
      bundle.archiveFile.setLastModifiedSync(DateTime.utc(2000));
      final lock = await acquireModelCacheEntryLock(
        '${bundle.archiveFile.parent.path}.acquire.lock',
        throwIfCancelled: () => fail('The fixture lock was unexpectedly held.'),
      );
      expect(lock, isNotNull);
      addTearDown(lock!.release);

      final warm = await bundle.startWorker(mode: 'short-wait');
      expect(await bundle.expectComplete(warm), extracted);
      expect(warm.output, isNot(contains('Waiting for native cache')));
      expect(marker.readAsStringSync(), initialMarker);
      expect(bundle.downloads, 1);
    });

    test('refreshes the marker of a restored archive once', () async {
      bundle.finishFirstDownload.complete();
      final extracted = await bundle.expectComplete(await bundle.startWorker());
      final marker = File('$extracted.json');
      final initialMarker = marker.readAsStringSync();
      final restored = DateTime.utc(2000);
      bundle.archiveFile.setLastModifiedSync(restored);

      final builds = await Future.wait([
        bundle.startWorker(),
        bundle.startWorker(),
      ]);
      for (final build in builds) {
        expect(await bundle.expectComplete(build), extracted);
        expect(build.output, isNot(contains('Waiting for native cache')));
      }
      final updated =
          jsonDecode(marker.readAsStringSync()) as Map<String, dynamic>;
      expect(updated['archive']['modified'], restored.millisecondsSinceEpoch);
      expect(
        updated['files'],
        (jsonDecode(initialMarker) as Map<String, dynamic>)['files'],
      );
      expect(File('$extracted.json.tmp').existsSync(), isFalse);
      expect(bundle.downloads, 1);
    });

    test(
      'uses an opted-in legacy bundle without a writable cache path',
      () async {
        final legacy = Directory(
          path.join(
            bundle.root.path,
            'third_party',
            'bin',
            fixture.fixtureBundle,
          ),
        );
        await legacy.create(recursive: true);
        for (final MapEntry(:key, :value) in bundle.libraries.entries) {
          await File(path.join(legacy.path, key)).writeAsBytes(value);
        }
        final blocked = File(path.join(bundle.root.path, '.dart_tool'));
        await blocked.writeAsString('Cache creation is blocked');

        expect(
          await bundle.expectComplete(
            await bundle.startWorker(allowLegacy: true),
          ),
          legacy.path,
        );
        expect(blocked.readAsStringSync(), 'Cache creation is blocked');
        expect(bundle.downloads, 0);
      },
    );

    test('an active cold writer causes a bounded wait', () async {
      final first = await bundle.startWorker();
      final partial = await bundle.waitForPartialDownload();
      final waiter = await bundle.startWorker(mode: 'short-wait');
      await waiter.waitingForCache.future.timeout(_workerTimeout);
      expect(await waiter.done.timeout(const Duration(seconds: 5)), isNot(0));
      expect(waiter.output, contains('Timed out waiting for native cache'));
      expect(bundle.downloads, 1);
      expect(partial.existsSync(), isTrue);
      bundle.finishFirstDownload.complete();
      await bundle.expectComplete(first);
    });

    test(
      'releases the lock while the successful writer remains alive',
      () async {
        bundle.finishFirstDownload.complete();
        final writer = await bundle.startWorker(mode: 'hold-open');
        final extracted = await writer.acquired.future.timeout(_workerTimeout);
        File(path.join(extracted, fixture.llamaLibraries.first)).deleteSync();

        final next = await bundle.startWorker(mode: 'short-wait');
        expect(await bundle.expectComplete(next), extracted);
        expect(bundle.downloads, 1);
        writer.process.stdin.writeln('done');
        await writer.process.stdin.close();
        await bundle.expectComplete(writer);
      },
    );
  });

  test('does not publish an incomplete LiteRT-LM extraction', () async {
    final root = await Directory.systemTemp.createTemp('hook-cache-');
    addTearDown(() => root.delete(recursive: true));
    final bundle = await _BundleServer.start(
      'litert_lm',
      root,
      workerScript,
      omit: 'libLiteRtGpuAccelerator.so',
    );
    addTearDown(bundle.close);
    bundle.finishFirstDownload.complete();

    final worker = await bundle.startWorker();
    expect(await worker.done.timeout(_workerTimeout), isNot(0));
    expect(worker.output, contains('is missing required libraries'));
    expect(bundle.stages, isEmpty);
    expect(bundle.archiveFile.existsSync(), isTrue);
    expect(
      Directory(
        path.join(bundle.archiveFile.parent.path, 'linux', 'arm64'),
      ).existsSync(),
      isFalse,
    );
  });

  test('different bundles share the override release manifest cache', () async {
    final root = await Directory.systemTemp.createTemp('hook-cache-');
    addTearDown(() => root.delete(recursive: true));
    final bundle = await _BundleServer.start('llama_cpp', root, workerScript);
    addTearDown(bundle.close);
    bundle.pauseManifest = true;
    bundle.finishFirstDownload.complete();

    final first = await bundle.startWorker();
    await bundle.firstManifestRequest.future.timeout(_workerTimeout);
    final second = await bundle.startWorker(target: 'linux-x64');
    await Future.any([
      second.waitingForCache.future,
      bundle.secondManifestRequest.future,
    ]).timeout(_workerTimeout);
    bundle.finishManifestRequest.complete();

    final firstPath = await bundle.expectComplete(first);
    expect(await bundle.expectComplete(second), isNot(firstPath));
    expect(bundle.manifestRequests, 1);
    expect(bundle.checksumRequests, 2);
    expect(bundle.downloads, 2);
  });

  test('serializes cold writers when the cache cannot be locked', () async {
    final root = await Directory.systemTemp.createTemp('hook-cache-');
    addTearDown(() => root.delete(recursive: true));
    final bundle = await _BundleServer.start('llama_cpp', root, workerScript);
    // Make the shared lock location unopenable without changing cache writes.
    final entry = '${bundle.archiveFile.parent.path}.acquire';
    final lockPath = '$entry.lock';
    await bundle.archiveFile.parent.create(recursive: true);
    if (Platform.isWindows) {
      await Directory(lockPath).create();
    } else {
      await Link(lockPath).create(path.join(root.path, 'missing', 'lock'));
    }
    final canonical = path.join(
      await Directory(path.dirname(entry)).resolveSymbolicLinks(),
      path.basename(entry),
    );
    final key = sha256.convert(
      utf8.encode(Platform.isWindows ? canonical.toLowerCase() : canonical),
    );
    final fallback = File(
      path.join(
        Platform.isWindows
            ? Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path
            : '/tmp',
        'llamadart-native-$key.lock',
      ),
    );
    addTearDown(() async {
      if (await fallback.exists()) await fallback.delete();
    });
    addTearDown(bundle.close);

    final first = await bundle.startWorker();
    await bundle.waitForPartialDownload();
    final second = await bundle.startWorker();
    await second.waitingForCache.future.timeout(_workerTimeout);
    bundle.finishFirstDownload.complete();

    final extracted = await bundle.expectComplete(first);
    expect(await bundle.expectComplete(second), extracted);
    expect(second.output, contains('using a host-local lock'));
    expect(bundle.downloads, 1);

    final restored = DateTime.utc(2000);
    bundle.archiveFile.setLastModifiedSync(restored);
    final warm = await bundle.startWorker();
    expect(await bundle.expectComplete(warm), extracted);
    expect(warm.output, isNot(contains('using a host-local lock')));
    final marker =
        jsonDecode(File('$extracted.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(marker['archive']['modified'], restored.millisecondsSinceEpoch);
    expect(bundle.downloads, 1);
  }, timeout: const Timeout(Duration(seconds: 90)));
}

class _BundleServer {
  _BundleServer(
    this.root,
    this.server,
    this.kind,
    this.libraries,
    this.archive,
    this.workerScript,
  );

  final Directory root;
  final HttpServer server;
  final String kind;
  final Map<String, List<int>> libraries;
  final List<int> archive;
  final String workerScript;
  final finishFirstDownload = Completer<void>();
  final sentPrefix = Completer<void>();
  final secondDownload = Completer<void>();
  final firstManifestRequest = Completer<void>();
  final secondManifestRequest = Completer<void>();
  final finishManifestRequest = Completer<void>();
  final workers = <_Worker>[];
  var downloads = 0;
  var checksumRequests = 0;
  var manifestRequests = 0;
  var corrupt = false;
  var pauseManifest = false;

  String get archiveName => switch (kind) {
    'llama_cpp' =>
      'llamadart-native-${fixture.fixtureBundle}-${fixture.fixtureTag}.tar.gz',
    'litert_lm' =>
      'litert-lm-native-runtime-${fixture.fixtureBundle}-$liteRtLmReleaseTag.tar.gz',
    _ =>
      'stable-diffusion-native-runtime-${fixture.fixtureBundle}-$stableDiffusionReleaseTag.tar.gz',
  };
  String get digest => sha256.convert(archive).toString();
  String get alternateArchive =>
      'llamadart-native-linux-x64-${fixture.fixtureTag}.tar.gz';
  Iterable<File> get files => root.listSync(recursive: true).whereType<File>();
  Iterable<Directory> get stages => root
      .listSync(recursive: true, followLinks: false)
      .whereType<Directory>()
      .where((entry) => path.basename(entry.path).startsWith('.s-'));
  File get archiveFile => File(
    path.join(root.path, '.dart_tool', 'llamadart', switch (kind) {
      'llama_cpp' => path.join(
        'native_bundles_v2',
        fixture.fixtureTag,
        fixture.fixtureBundle,
      ),
      'litert_lm' => path.join('litert_lm', liteRtLmVersion),
      _ => path.join('stable_diffusion', stableDiffusionVersion),
    }, archiveName),
  );

  static Future<_BundleServer> start(
    String kind,
    Directory root,
    String workerScript, {
    String? omit,
  }) async {
    final (names, prefix) = switch (kind) {
      'llama_cpp' => (fixture.llamaLibraries, ''),
      'litert_lm' => (fixture.liteRtLibraries, 'linux/arm64/'),
      _ => (fixture.stableDiffusionLibraries, 'lib/'),
    };
    final random = Random(3467);
    final payload = {
      for (final name in names)
        name: List.generate(128 * 1024, (_) => random.nextInt(256)),
    };
    final tar = Archive();
    for (final MapEntry(:key, :value) in payload.entries) {
      if (key == omit) continue;
      tar.addFile(ArchiveFile('$prefix$key', value.length, value));
    }
    final bundle = _BundleServer(
      root,
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      kind,
      payload,
      GZipEncoder().encode(TarEncoder().encode(tar)),
      workerScript,
    );
    bundle.server.listen(bundle.serve);
    return bundle;
  }

  Future<void> serve(HttpRequest request) async {
    final name = request.uri.pathSegments.last;
    final response = request.response;
    if (name == 'SHA256SUMS') {
      checksumRequests++;
      response.write('$digest  $archiveName\n');
      if (kind == 'llama_cpp') response.write('$digest  $alternateArchive\n');
    } else if (name == archiveName ||
        (kind == 'llama_cpp' && name == alternateArchive)) {
      downloads++;
      if (downloads == 1 && !finishFirstDownload.isCompleted) {
        final split = archive.length ~/ 2;
        response.add(archive.sublist(0, split));
        await response.flush();
        sentPrefix.complete();
        await finishFirstDownload.future;
        response.add(archive.sublist(split));
      } else {
        if (downloads == 2) secondDownload.complete();
        response.add(corrupt ? [0, ...archive.skip(1)] : archive);
      }
    } else {
      if (name == 'assets.json') {
        manifestRequests++;
        if (manifestRequests == 1) {
          firstManifestRequest.complete();
          if (pauseManifest) await finishManifestRequest.future;
        } else if (manifestRequests == 2) {
          secondManifestRequest.complete();
        }
      }
      response.statusCode = HttpStatus.notFound;
    }
    try {
      await response.close();
    } on SocketException {
      // The process in the killed-writer case closed the socket.
    }
  }

  Future<_Worker> startWorker({
    String target = fixture.fixtureBundle,
    String mode = '',
    bool allowLegacy = false,
  }) async {
    final worker = _Worker(
      await Process.start(
        Platform.resolvedExecutable,
        [
          workerScript,
          kind,
          root.path,
          'http://127.0.0.1:${server.port}/',
          digest,
          target,
          mode,
        ],
        environment: {
          'LLAMADART_ALLOW_LEGACY_LOCAL_BUNDLES': allowLegacy ? '1' : '0',
        },
      ),
    );
    workers.add(worker);
    return worker;
  }

  Future<File> waitForPartialDownload() async {
    await sentPrefix.future.timeout(_workerTimeout);
    final timer = Stopwatch()..start();
    while (true) {
      for (final file in files) {
        final name = path.basename(file.path);
        if ((name == 'a' && path.basename(file.parent.path).startsWith('.s-') ||
                name.startsWith(archiveName)) &&
            file.statSync().size > 0) {
          return file;
        }
      }
      if (timer.elapsed >= _workerTimeout) {
        fail('The first build never wrote a partial $archiveName.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<String> expectComplete(_Worker worker) async {
    expect(await worker.done.timeout(_workerTimeout), 0, reason: worker.output);
    final line = worker.output
        .split('\n')
        .singleWhere((line) => line.startsWith('ACQUIRED '));
    final directory = line.substring('ACQUIRED '.length).trimRight();
    for (final MapEntry(:key, :value) in libraries.entries) {
      expect(
        sha256.convert(File(path.join(directory, key)).readAsBytesSync()),
        sha256.convert(value),
        reason: key,
      );
    }
    return directory;
  }

  Future<void> close() async {
    if (!finishFirstDownload.isCompleted) finishFirstDownload.complete();
    if (!finishManifestRequest.isCompleted) finishManifestRequest.complete();
    await server.close(force: true);
    for (final worker in workers) {
      worker.process.kill();
      await worker.done.timeout(_workerTimeout);
    }
  }
}

class _Worker {
  _Worker(this.process) {
    final stdoutDone = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach((line) {
          _output.writeln(line);
          if (line.startsWith('ACQUIRED ')) {
            acquired.complete(line.substring('ACQUIRED '.length));
          }
          if (line.startsWith('Waiting for native cache') &&
              !waitingForCache.isCompleted) {
            waitingForCache.complete();
          }
        });
    final stderrDone = process.stderr
        .transform(utf8.decoder)
        .forEach(_output.write);
    done = process.exitCode.then((code) async {
      await Future.wait([stdoutDone, stderrDone]);
      return code;
    });
  }

  final Process process;
  final _output = StringBuffer();
  final waitingForCache = Completer<void>();
  final acquired = Completer<String>();
  late final Future<int> done;

  String get output => _output.toString();
}
