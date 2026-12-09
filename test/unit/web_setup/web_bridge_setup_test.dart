@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'package:llamadart/src/web_setup/web_bridge_setup.dart';

const String _flutterIndexHtml = '''
<!DOCTYPE html>
<html>
<head>
  <title>app</title>
</head>
<body>
  <!--
    You can customize the "flutter_bootstrap.js" script.
  -->
  <script src="flutter_bootstrap.js" async></script>
</body>
</html>
''';

const Map<String, Object?> _imageWorkerCapability = <String, Object?>{
  'advertised': true,
  'worker': true,
  'direct': false,
};

final class _FakeRelease {
  _FakeRelease({
    String repository = 'example/assets',
    String tag = 'v9.9.9',
    Map<String, List<int>>? files,
    bool image = false,
    Map<String, Object?>? imageCapability = _imageWorkerCapability,
  }) : files =
           files ??
           <String, List<int>>{
             for (final String name in <String>[
               ...webBridgeRuntimeFiles,
               if (image) ...webBridgeImageFiles,
             ])
               name: utf8.encode('contents of $name for $tag'),
           } {
    manifestBytes = utf8.encode(
      jsonEncode(<String, Object?>{
        'release_tag': tag,
        if (image && imageCapability != null)
          'capabilities': <String, Object?>{
            'image_generation': imageCapability,
          },
        'files': <String, Object?>{
          for (final MapEntry<String, List<int>> file in this.files.entries)
            file.key: <String, Object?>{
              'sha256': sha256.convert(file.value).toString(),
              'size_bytes': file.value.length,
            },
        },
      }),
    );
    pin = WebBridgePin(
      repository: repository,
      tag: tag,
      manifestSha256: sha256.convert(manifestBytes).toString(),
    );
  }

  final Map<String, List<int>> files;
  late final List<int> manifestBytes;
  late final WebBridgePin pin;

  /// Bodies served instead of the published bytes, keyed by file name.
  final Map<String, List<int>> served = <String, List<int>>{};
  final List<String> requests = <String>[];
  final List<Uri> urls = <Uri>[];

  Future<Stream<List<int>>> fetch(Uri url) async {
    final String name = url.pathSegments.last;
    urls.add(url);
    requests.add(name);
    final List<int>? body =
        served[name] ?? (name == 'manifest.json' ? manifestBytes : files[name]);
    if (body == null) throw const HttpException('404');
    return Stream<List<int>>.fromIterable(<List<int>>[
      body.sublist(0, body.length ~/ 2),
      body.sublist(body.length ~/ 2),
    ]);
  }
}

const String _manualLoaderHtml = '''
<!DOCTYPE html>
<html>
<head>
</head>
<body>
  <script type="module">
    try {
      const base = new URL('webgpu_bridge/', document.baseURI);
      const mod = await import(new URL('llama_webgpu_bridge.js', base).href);
      window.LlamaWebGpuBridge = mod.LlamaWebGpuBridge;
    } catch (error) {
      window.__llamadartBridgeLoadError = String(error);
    }
  </script>
  <script src="flutter_bootstrap.js" async></script>
</body>
</html>
''';

/// Flips the first byte of [file], keeping its size.
void _corruptKeepingSize(File file) {
  final List<int> bytes = file.readAsBytesSync();
  bytes[0] ^= 0xff;
  file.writeAsBytesSync(bytes);
}

void main() {
  late Directory tempDir;
  late Directory webDir;
  late File indexHtml;
  late _FakeRelease release;

  String assetPath(String name) =>
      p.join(webDir.path, webBridgeAssetsDirName, name);

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('web_bridge_setup_');
    webDir = Directory(p.join(tempDir.path, 'web'))..createSync();
    indexHtml = File(p.join(webDir.path, 'index.html'))
      ..writeAsStringSync(_flutterIndexHtml);
    release = _FakeRelease();
  });

  tearDown(() => tempDir.deleteSync(recursive: true));

  Future<WebSetupResult> runSetup({
    bool patchIndexHtml = true,
    bool includeImage = false,
  }) => setUpWebBridge(
    webDir: webDir,
    pin: release.pin,
    fetch: release.fetch,
    patchIndexHtml: patchIndexHtml,
    includeImage: includeImage,
  );

  test('fetches and verifies pinned assets through the npm dist URL', () async {
    release = _FakeRelease(
      repository: webBridgeAssetsRepository,
      tag: webBridgeAssetsTag,
    );
    final version = webBridgeAssetsTag.substring(1);
    final base = Uri.parse(
      'https://cdn.jsdelivr.net/npm/llama-web-bridge@$version/dist/',
    );

    final result = await runSetup();
    expect(release.urls, [
      base.resolve('manifest.json'),
      for (final file in webBridgeRuntimeFiles) base.resolve(file),
    ]);
    expect(result.downloaded, webBridgeRuntimeFiles);
    expect(
      await checkWebBridgeSetup(webDir: webDir, pin: release.pin),
      isEmpty,
    );

    final wasm = File(assetPath('llama_webgpu_core_st.wasm'));
    _corruptKeepingSize(wasm);
    release.served['llama_webgpu_core_st.wasm'] = wasm.readAsBytesSync();
    await expectLater(runSetup(), throwsA(isA<WebSetupException>()));
  });

  test('uses GitHub for different tags and custom asset repositories', () {
    for (final (repository, tag) in [
      (webBridgeAssetsRepository, 'v0.1.90'),
      (webBridgeAssetsRepository, '$webBridgeAssetsTag-preview'),
      (webBridgeAssetsRepository, 'v0.1.093'),
      (webBridgeAssetsRepository, 'main'),
      ('example/assets', webBridgeAssetsTag),
    ]) {
      final pin = _FakeRelease(repository: repository, tag: tag).pin;
      expect(
        pin.baseUri,
        Uri.parse('https://cdn.jsdelivr.net/gh/$repository@$tag/'),
      );
    }
  });

  test('maps the first published npm tag and later stable releases', () {
    for (final version in ['0.1.91', '0.1.100', '0.2.0', '1.0.0']) {
      final pin = _FakeRelease(
        repository: webBridgeAssetsRepository,
        tag: 'v$version',
      ).pin;
      expect(
        pin.baseUri,
        Uri.parse(
          'https://cdn.jsdelivr.net/npm/llama-web-bridge@$version/dist/',
        ),
      );
    }
  });

  test('pins, verifies and exposes both single-thread core variants', () async {
    await runSetup();
    final html = indexHtml.readAsStringSync();
    const files = <String, String>{
      'CoreModuleUrlSt': 'llama_webgpu_core_st.js',
      'WasmUrlSt': 'llama_webgpu_core_st.wasm',
      'CoreModuleUrlMem64St': 'llama_webgpu_core_mem64_st.js',
      'WasmUrlMem64St': 'llama_webgpu_core_mem64_st.wasm',
    };
    for (final entry in files.entries) {
      expect(File(assetPath(entry.value)).existsSync(), isTrue);
      expect(
        html,
        contains("__llamadartBridge${entry.key} = asset('${entry.value}')"),
      );
    }
    expect(html, isNot(contains('__llamadartBridgeAllowSingleThreadCore')));

    final corrupt = _FakeRelease();
    corrupt.served['llama_webgpu_core_mem64_st.wasm'] = <int>[42];
    File(assetPath('llama_webgpu_core_mem64_st.wasm')).deleteSync();
    await expectLater(
      setUpWebBridge(webDir: webDir, pin: corrupt.pin, fetch: corrupt.fetch),
      throwsA(
        isA<WebSetupException>().having(
          (error) => error.message,
          'message',
          contains('llama_webgpu_core_mem64_st.wasm'),
        ),
      ),
    );
  });

  test('vendors every verified asset and adds the bootstrap once', () async {
    final WebSetupResult result = await runSetup();

    expect(result.downloaded, webBridgeRuntimeFiles);
    expect(result.unchanged, isEmpty);
    expect(result.indexHtmlUpdated, isTrue);
    expect(release.urls, <Uri>[
      for (final String name in <String>[
        'manifest.json',
        ...webBridgeRuntimeFiles,
      ])
        Uri.parse('https://cdn.jsdelivr.net/gh/example/assets@v9.9.9/$name'),
    ]);
    for (final String name in webBridgeRuntimeFiles) {
      expect(File(assetPath(name)).readAsBytesSync(), release.files[name]);
    }
    expect(
      File(assetPath('manifest.json')).readAsBytesSync(),
      release.manifestBytes,
    );
    final String html = indexHtml.readAsStringSync();
    expect(
      html.indexOf("searchParams.set('v', 'v9.9.9')"),
      allOf(
        greaterThan(html.indexOf('</head>')),
        lessThan(html.indexOf('<script src="flutter_bootstrap.js"')),
      ),
    );
    expect(html, contains("import(asset('llama_webgpu_bridge.js'))"));
    expect(html, contains('window.__llamadartBridgeLoadError ='));
    expect(
      Directory(
        p.join(webDir.path, webBridgeAssetsDirName),
      ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
      unorderedEquals(<String>[...webBridgeRuntimeFiles, 'manifest.json']),
    );
  });

  test('a rerun fetches nothing and leaves index.html untouched', () async {
    await runSetup();
    final String html = indexHtml.readAsStringSync();
    final DateTime modified = indexHtml.lastModifiedSync();
    release.requests.clear();

    final WebSetupResult result = await runSetup();

    expect(release.requests, isEmpty);
    expect(result.downloaded, isEmpty);
    expect(result.unchanged, webBridgeRuntimeFiles);
    expect(result.indexHtmlUpdated, isFalse);
    expect(indexHtml.readAsStringSync(), html);
    expect(indexHtml.lastModifiedSync(), modified);
  });

  test('re-fetches only a file that no longer matches', () async {
    await runSetup();
    File(assetPath('llama_webgpu_core.js')).writeAsStringSync('edited');
    release.requests.clear();

    final WebSetupResult result = await runSetup();

    expect(release.requests, <String>['llama_webgpu_core.js']);
    expect(result.downloaded, <String>['llama_webgpu_core.js']);
    expect(
      File(assetPath('llama_webgpu_core.js')).readAsBytesSync(),
      release.files['llama_webgpu_core.js'],
    );
  });

  test('re-fetches an asset changed without changing its size', () async {
    await runSetup();
    final File core = File(assetPath('llama_webgpu_core.wasm'));
    _corruptKeepingSize(core);
    release.requests.clear();

    final WebSetupResult result = await runSetup();

    expect(release.requests, <String>['llama_webgpu_core.wasm']);
    expect(result.downloaded, <String>['llama_webgpu_core.wasm']);
    expect(core.readAsBytesSync(), release.files['llama_webgpu_core.wasm']);
  });

  test(
    're-fetches a local manifest changed without changing its size',
    () async {
      await runSetup();
      final File manifest = File(assetPath('manifest.json'));
      _corruptKeepingSize(manifest);
      release.requests.clear();

      final WebSetupResult result = await runSetup();

      expect(release.requests, <String>['manifest.json']);
      expect(result.downloaded, isEmpty);
      expect(manifest.readAsBytesSync(), release.manifestBytes);
    },
  );

  test(
    'refuses a page that already loads the bridge before downloading',
    () async {
      indexHtml.writeAsStringSync(_manualLoaderHtml);

      await expectLater(
        runSetup(),
        throwsA(
          isA<WebSetupException>().having(
            (WebSetupException e) => e.message,
            'message',
            allOf(
              contains("import(new URL('llama_webgpu_bridge.js', base).href)"),
              contains('Remove that loader'),
              contains('--no-index-html'),
            ),
          ),
        ),
      );
      expect(release.requests, isEmpty);
      expect(indexHtml.readAsStringSync(), _manualLoaderHtml);

      final WebSetupResult kept = await runSetup(patchIndexHtml: false);
      expect(kept.downloaded, webBridgeRuntimeFiles);
      expect(indexHtml.readAsStringSync(), _manualLoaderHtml);
    },
  );

  test('rejects a manifest whose bytes differ from the pin', () async {
    release.served['manifest.json'] = <int>[...release.manifestBytes, 0x20];

    await expectLater(
      runSetup(),
      throwsA(
        isA<WebSetupException>().having(
          (WebSetupException e) => e.message,
          'message',
          allOf(contains(release.pin.manifestSha256), contains('v9.9.9')),
        ),
      ),
    );
    expect(release.requests, <String>['manifest.json']);
    expect(Directory(assetPath('')).listSync(), isEmpty);
    expect(indexHtml.readAsStringSync(), _flutterIndexHtml);
  });

  test('a tampered asset never replaces the existing file', () async {
    await runSetup();
    final File core = File(assetPath('llama_webgpu_core.wasm'))
      ..writeAsStringSync('stale');
    final List<int> published = release.files['llama_webgpu_core.wasm']!;
    release.served['llama_webgpu_core.wasm'] = <int>[
      ...published.sublist(1),
      0,
    ];

    await expectLater(
      runSetup(),
      throwsA(
        isA<WebSetupException>().having(
          (WebSetupException e) => e.message,
          'message',
          allOf(contains('llama_webgpu_core.wasm'), contains('SHA-256')),
        ),
      ),
    );
    expect(core.readAsStringSync(), 'stale');
    expect(File('${core.path}.download').existsSync(), isFalse);
  });

  test('stops reading an asset larger than its manifest size', () async {
    final List<int> published = release.files['llama_webgpu_bridge.js']!;
    release.served['llama_webgpu_bridge.js'] = <int>[...published, 1, 2, 3];

    await expectLater(
      runSetup(),
      throwsA(
        isA<WebSetupException>().having(
          (WebSetupException e) => e.message,
          'message',
          contains('larger than the ${published.length} bytes'),
        ),
      ),
    );
    expect(File(assetPath('llama_webgpu_bridge.js')).existsSync(), isFalse);
    expect(
      File(assetPath('llama_webgpu_bridge.js.download')).existsSync(),
      isFalse,
    );
  });

  test('reports a transport failure with the URL', () async {
    final WebBridgePin pin = release.pin;
    Future<Stream<List<int>>> failing(Uri url) =>
        Future<Stream<List<int>>>.error(const SocketException('offline'));

    await expectLater(
      setUpWebBridge(webDir: webDir, pin: pin, fetch: failing),
      throwsA(
        isA<WebSetupException>().having(
          (WebSetupException e) => e.message,
          'message',
          allOf(contains('${pin.baseUri}manifest.json'), contains('offline')),
        ),
      ),
    );
  });

  test('rejects a manifest for another release or missing a file', () async {
    final _FakeRelease mislabeled = _FakeRelease(tag: 'v1.0.0');
    final WebBridgePin claimed = WebBridgePin(
      repository: mislabeled.pin.repository,
      tag: 'v9.9.9',
      manifestSha256: mislabeled.pin.manifestSha256,
    );
    await expectLater(
      setUpWebBridge(webDir: webDir, pin: claimed, fetch: mislabeled.fetch),
      throwsA(
        isA<WebSetupException>().having(
          (WebSetupException e) => e.message,
          'message',
          contains('does not describe release v9.9.9'),
        ),
      ),
    );

    final _FakeRelease partial = _FakeRelease(
      files: <String, List<int>>{
        'llama_webgpu_bridge.js': <int>[1],
      },
    );
    await expectLater(
      setUpWebBridge(webDir: webDir, pin: partial.pin, fetch: partial.fetch),
      throwsA(
        isA<WebSetupException>().having(
          (WebSetupException e) => e.message,
          'message',
          contains('llama_webgpu_bridge_worker.js'),
        ),
      ),
    );
  });

  test('requires the web directory and, unless skipped, index.html', () async {
    webDir.deleteSync(recursive: true);
    await expectLater(
      runSetup(),
      throwsA(
        isA<WebSetupException>().having(
          (WebSetupException e) => e.message,
          'message',
          contains('--web-dir'),
        ),
      ),
    );

    webDir.createSync();
    await expectLater(runSetup(), throwsA(isA<WebSetupException>()));

    final WebSetupResult result = await runSetup(patchIndexHtml: false);
    expect(result.downloaded, webBridgeRuntimeFiles);
    expect(result.indexHtmlUpdated, isFalse);
    expect(indexHtml.existsSync(), isFalse);
  });

  group('image generation opt-in', () {
    const version = '9.9.9';
    final Uri npmBase = Uri.parse(
      'https://cdn.jsdelivr.net/npm/llama-web-bridge@$version/dist/',
    );

    setUp(() {
      release = _FakeRelease(
        repository: webBridgeAssetsRepository,
        image: true,
      );
    });

    List<String> vendored() => Directory(
      p.join(webDir.path, webBridgeAssetsDirName),
    ).listSync().map((FileSystemEntity e) => p.basename(e.path)).toList();

    test('vendors and verifies the image files from the npm route', () async {
      final WebSetupResult result = await runSetup(includeImage: true);

      expect(release.urls, <Uri>[
        for (final String name in <String>[
          'manifest.json',
          ...webBridgeRuntimeFiles,
          ...webBridgeImageFiles,
        ])
          npmBase.resolve(name),
      ]);
      expect(result.downloaded, <String>[
        ...webBridgeRuntimeFiles,
        ...webBridgeImageFiles,
      ]);
      for (final String name in webBridgeImageFiles) {
        expect(File(assetPath(name)).readAsBytesSync(), release.files[name]);
      }
      expect(
        await checkWebBridgeSetup(
          webDir: webDir,
          pin: release.pin,
          includeImage: true,
        ),
        isEmpty,
      );
    });

    test('image files do not follow the GitHub fallback of baseUri', () async {
      release = _FakeRelease(
        repository: webBridgeAssetsRepository,
        tag: 'v0.1.50',
        image: true,
      );
      expect(
        release.pin.baseUri,
        Uri.parse(
          'https://cdn.jsdelivr.net/gh/$webBridgeAssetsRepository@v0.1.50/',
        ),
      );

      await runSetup(includeImage: true);

      final Uri gh = release.pin.baseUri;
      const version = '0.1.50';
      final Uri npm = Uri.parse(
        'https://cdn.jsdelivr.net/npm/llama-web-bridge@$version/dist/',
      );
      expect(release.urls, <Uri>[
        gh.resolve('manifest.json'),
        for (final String name in webBridgeRuntimeFiles) gh.resolve(name),
        for (final String name in webBridgeImageFiles) npm.resolve(name),
      ]);
    });

    test('the bootstrap names the image files without loading them', () async {
      await runSetup(includeImage: true);
      final String html = indexHtml.readAsStringSync();

      const globals = <String, String>{
        '__llamadartImageBridgeModuleUrl': 'llama_webgpu_image_bridge.js',
        '__llamadartImageBridgeWorkerUrl':
            'llama_webgpu_image_bridge_worker.js',
        '__llamadartImageBridgeCoreModuleUrl': 'sd_webgpu_core.js',
        '__llamadartImageBridgeWasmUrl': 'sd_webgpu_core.wasm',
      };
      for (final MapEntry<String, String> entry in globals.entries) {
        expect(html, contains("window.${entry.key} = asset('${entry.value}')"));
      }
      expect(html, isNot(contains("import(asset('llama_webgpu_image")));
      expect(html, contains("import(asset('llama_webgpu_bridge.js'))"));
      expect(
        html.indexOf('__llamadartImageBridgeWasmUrl'),
        lessThan(
          html.indexOf('window.LlamaWebGpuBridge = mod.LlamaWebGpuBridge'),
        ),
      );
    });

    test(
      'the default run fetches, writes and advertises no image file',
      () async {
        await runSetup();

        expect(release.requests, <String>[
          'manifest.json',
          ...webBridgeRuntimeFiles,
        ]);
        expect(
          vendored(),
          unorderedEquals(<String>[...webBridgeRuntimeFiles, 'manifest.json']),
        );
        expect(indexHtml.readAsStringSync(), isNot(contains('ImageBridge')));
        expect(
          await checkWebBridgeSetup(webDir: webDir, pin: release.pin),
          isEmpty,
        );
      },
    );

    test('a rerun fetches nothing, plain or with the flag', () async {
      await runSetup(includeImage: true);
      release.requests.clear();

      final WebSetupResult again = await runSetup(includeImage: true);
      expect(release.requests, isEmpty);
      expect(again.unchanged, [
        ...webBridgeRuntimeFiles,
        ...webBridgeImageFiles,
      ]);
      expect(again.indexHtmlUpdated, isFalse);

      final WebSetupResult plain = await runSetup();
      expect(release.requests, isEmpty);
      expect(plain.unchanged, again.unchanged);
      expect(plain.indexHtmlUpdated, isFalse);
    });

    test('a plain rerun keeps the image setup of the page', () async {
      await runSetup(includeImage: true);
      final String withImage = indexHtml.readAsStringSync();
      File(assetPath('sd_webgpu_core.wasm')).deleteSync();
      release.requests.clear();
      final messages = <String>[];

      final WebSetupResult plain = await setUpWebBridge(
        webDir: webDir,
        pin: release.pin,
        fetch: release.fetch,
        log: messages.add,
      );

      expect(plain.downloaded, ['sd_webgpu_core.wasm']);
      expect(File(assetPath('sd_webgpu_core.wasm')).existsSync(), isTrue);
      expect(indexHtml.readAsStringSync(), withImage);
      expect(messages.join('\n'), contains('keeping them'));
      expect(
        await checkWebBridgeSetup(
          webDir: webDir,
          pin: release.pin,
          includeImage: true,
        ),
        isEmpty,
      );
    });

    test(
      'a plain rerun fails instead of dropping the URLs when the release has no image files',
      () async {
        await runSetup(includeImage: true);
        final String withImage = indexHtml.readAsStringSync();
        release = _FakeRelease(repository: webBridgeAssetsRepository);

        await expectLater(runSetup(), throwsA(isA<WebSetupException>()));

        expect(indexHtml.readAsStringSync(), withImage);
      },
    );

    test('a plain rerun that skips index.html fetches no image file', () async {
      await runSetup(includeImage: true);
      release.requests.clear();

      final WebSetupResult plain = await runSetup(patchIndexHtml: false);

      expect(plain.unchanged, [...webBridgeRuntimeFiles]);
      expect(release.requests, isEmpty);
    });

    test('checks name image files only when asked', () async {
      await runSetup();
      Future<List<String>> check({required bool includeImage}) =>
          checkWebBridgeSetup(
            webDir: webDir,
            pin: release.pin,
            includeImage: includeImage,
          );

      expect(await check(includeImage: false), isEmpty);
      final List<String> problems = await check(includeImage: true);
      expect(problems, <Matcher>[
        for (final String name in webBridgeImageFiles)
          allOf(contains(name), contains('missing')),
        contains('index.html'),
      ]);

      await runSetup(includeImage: true);
      _corruptKeepingSize(File(assetPath('sd_webgpu_core.wasm')));
      expect(await check(includeImage: true), <Matcher>[
        allOf(contains('sd_webgpu_core.wasm'), contains('match')),
      ]);
    });

    test('a check without the flag follows an image setup', () async {
      await runSetup(includeImage: true);
      Future<List<String>> check() =>
          checkWebBridgeSetup(webDir: webDir, pin: release.pin);

      expect(await check(), isEmpty);
      expect(webBridgeSetupIncludesImage(webDir), isTrue);

      _corruptKeepingSize(File(assetPath('sd_webgpu_core.wasm')));
      expect(await check(), <Matcher>[
        allOf(contains('sd_webgpu_core.wasm'), contains('match')),
      ]);

      await runSetup();
      expect(webBridgeSetupIncludesImage(webDir), isTrue);
      expect(await check(), isEmpty);
    });

    test('an index.html without the bootstrap is no image setup', () async {
      await runSetup(includeImage: true);
      indexHtml.writeAsStringSync(_flutterIndexHtml);

      expect(webBridgeSetupIncludesImage(webDir), isFalse);
      expect(
        await checkWebBridgeSetup(webDir: webDir, pin: release.pin),
        <Matcher>[contains('index.html')],
      );
    });

    test(
      'a release without the image files fails before any download',
      () async {
        release = _FakeRelease(repository: webBridgeAssetsRepository);

        await expectLater(
          runSetup(includeImage: true),
          throwsA(
            isA<WebSetupException>().having(
              (WebSetupException e) => e.message,
              'message',
              allOf(
                contains('llama_webgpu_image_bridge.js'),
                contains('v9.9.9'),
              ),
            ),
          ),
        );
        expect(release.requests, <String>['manifest.json']);
        expect(vendored(), isEmpty);
        expect(indexHtml.readAsStringSync(), _flutterIndexHtml);
      },
    );

    test('a manifest without a worker image capability is refused', () async {
      for (final Map<String, Object?>? capability in <Map<String, Object?>?>[
        null,
        <String, Object?>{},
        <String, Object?>{'advertised': false, 'worker': true},
        <String, Object?>{'advertised': true, 'worker': false},
        <String, Object?>{'advertised': 'yes', 'worker': true},
      ]) {
        release = _FakeRelease(
          repository: webBridgeAssetsRepository,
          image: true,
          imageCapability: capability,
        );

        await expectLater(
          runSetup(includeImage: true),
          throwsA(
            isA<WebSetupException>().having(
              (WebSetupException e) => e.message,
              'message',
              contains('image generation'),
            ),
          ),
          reason: '$capability',
        );
        expect(release.requests, <String>['manifest.json']);
        expect(vendored(), isEmpty);
      }
    });

    test('a changed image file never replaces the existing one', () async {
      await runSetup(includeImage: true);
      final File wasm = File(assetPath('sd_webgpu_core.wasm'));
      final List<int> good = wasm.readAsBytesSync();
      wasm.writeAsStringSync('stale');
      final List<int> tampered = List<int>.of(good)..[0] ^= 0xff;
      release.served['sd_webgpu_core.wasm'] = tampered;

      await expectLater(
        runSetup(includeImage: true),
        throwsA(
          isA<WebSetupException>().having(
            (WebSetupException e) => e.message,
            'message',
            allOf(contains('sd_webgpu_core.wasm'), contains('SHA-256')),
          ),
        ),
      );
      expect(wasm.readAsStringSync(), 'stale');
      expect(vendored(), isNot(contains('sd_webgpu_core.wasm.download')));
    });

    test('an image file missing on the CDN names its URL', () async {
      release.files.remove('sd_webgpu_core.js');

      await expectLater(
        runSetup(includeImage: true),
        throwsA(
          isA<WebSetupException>().having(
            (WebSetupException e) => e.message,
            'message',
            allOf(contains(npmBase.resolve('sd_webgpu_core.js').toString())),
          ),
        ),
      );
      expect(File(assetPath('sd_webgpu_core.js')).existsSync(), isFalse);
    });

    test('only the official stable release has an image route', () async {
      for (final (repository, tag) in <(String, String)>[
        ('example/assets', 'v9.9.9'),
        (webBridgeAssetsRepository, 'v9.9.9-preview'),
        (webBridgeAssetsRepository, 'main'),
      ]) {
        release = _FakeRelease(repository: repository, tag: tag, image: true);
        expect(release.pin.imageBaseUri, isNull, reason: '$repository@$tag');
        await expectLater(
          runSetup(includeImage: true),
          throwsA(
            isA<WebSetupException>().having(
              (WebSetupException e) => e.message,
              'message',
              allOf(contains('npm'), contains('20 MB')),
            ),
          ),
        );
        expect(release.requests, isEmpty);
      }

      final WebBridgePin official = _FakeRelease(
        repository: webBridgeAssetsRepository,
        tag: webBridgeAssetsTag,
      ).pin;
      expect(
        official.imageBaseUri,
        Uri.parse(
          'https://cdn.jsdelivr.net/npm/llama-web-bridge@'
          '${webBridgeAssetsTag.substring(1)}/dist/',
        ),
      );
    });
  });

  group('checkWebBridgeSetup', () {
    Future<List<String>> check({bool checkIndexHtml = true}) =>
        checkWebBridgeSetup(
          webDir: webDir,
          pin: release.pin,
          checkIndexHtml: checkIndexHtml,
        );

    test('passes after setup without any network access', () async {
      await runSetup();
      expect(await check(), isEmpty);
    });

    test('names the missing manifest of a fresh app', () async {
      expect(await check(), <Matcher>[
        allOf(contains('manifest.json'), contains('v9.9.9')),
      ]);
    });

    test('names each missing or changed asset and a stale index', () async {
      await runSetup();
      File(assetPath('llama_webgpu_core.js')).deleteSync();
      File(assetPath('llama_webgpu_core_mem64.wasm')).writeAsStringSync('x');
      indexHtml.writeAsStringSync(_flutterIndexHtml);

      expect(await check(), <Matcher>[
        allOf(contains('llama_webgpu_core.js'), contains('missing')),
        allOf(contains('llama_webgpu_core_mem64.wasm'), contains('match')),
        contains('index.html'),
      ]);
      expect(await check(checkIndexHtml: false), hasLength(2));
    });

    test('names assets and a manifest changed in place', () async {
      await runSetup();
      _corruptKeepingSize(File(assetPath('llama_webgpu_bridge.js')));

      expect(await check(), <Matcher>[
        allOf(contains('llama_webgpu_bridge.js'), contains('match')),
      ]);

      _corruptKeepingSize(File(assetPath('manifest.json')));
      expect(await check(), <Matcher>[contains('manifest.json')]);
    });

    test('reports a page that also loads the bridge by hand', () async {
      await runSetup();
      indexHtml.writeAsStringSync(
        indexHtml.readAsStringSync().replaceFirst(
          '</body>',
          '<script>window.LlamaWebGpuBridge = window.Other;</script>\n</body>',
        ),
      );

      final List<String> problems = await check();

      expect(problems, hasLength(1));
      expect(problems.single, contains('window.LlamaWebGpuBridge'));
      expect(problems.single, contains('Remove that loader'));
      expect(problems.single, contains('--no-index-html'));
      expect(problems.single, isNot(contains('web_setup')));
      expect('index.html'.allMatches(problems.single), hasLength(1));
    });

    test('reports a manual loader after a self-closing SVG title', () async {
      await runSetup();
      indexHtml.writeAsStringSync(
        indexHtml.readAsStringSync().replaceFirst(
          '</body>',
          '<svg><title/></svg>\n'
              '<script src="webgpu_bridge/llama_webgpu_bridge.js"></script>\n'
              '</body>',
        ),
      );

      expect(await check(), [
        allOf(
          contains('also loads the WebGPU bridge by hand'),
          contains('webgpu_bridge/llama_webgpu_bridge.js'),
        ),
      ]);
    });

    test('quotes only a short excerpt of a single-line page', () async {
      await runSetup();
      indexHtml.writeAsStringSync(
        '<head>${'<meta name="x">' * 40}<script src="llama_webgpu_bridge.js">'
        '</script></head>',
      );

      final String problem = (await check()).single;

      expect(problem, startsWith(indexHtml.path));
      final String diagnostic = problem.substring(indexHtml.path.length);
      expect(diagnostic, contains('llama_webgpu_bridge.js'));
      expect(diagnostic, contains('...'));
      expect(diagnostic.length, lessThan(300));
    });
  });

  group('patchWebBridgeIndexHtml', () {
    final Matcher manualLoaderError = throwsA(
      isA<WebSetupException>().having(
        (e) => e.message,
        'message',
        contains('already loads the WebGPU bridge'),
      ),
    );

    for (final String markup in [
      '<svg><title/></svg>',
      '<svg><title id="logo" /></svg>',
      '<svg><svg></svg><title/></svg>',
      '<svg><style/></svg>',
      '<svg><script href="icon.js"/></svg>',
      '<math><title/></math>',
    ]) {
      test('rejects a manual loader after $markup', () {
        final String html =
            '<!DOCTYPE html><html><head><title>App</title></head><body>'
            '$markup<script src="webgpu_bridge/llama_webgpu_bridge.js"></script>'
            '<script src="flutter_bootstrap.js" async></script></body></html>';

        expect(
          () => patchWebBridgeIndexHtml(html, release.pin),
          manualLoaderError,
        );
      });
    }

    test('rejects a self-closing manual bridge script inside SVG', () {
      const String html =
          '<svg><script src="webgpu_bridge/llama_webgpu_bridge.js"/></svg>';

      expect(
        () => patchWebBridgeIndexHtml(html, release.pin),
        manualLoaderError,
      );
    });

    test('rejects an HTML manual bridge script inside an SVG title', () {
      const String html =
          '<svg><title><script src="webgpu_bridge/llama_webgpu_bridge.js">'
          '</script></title></svg>';

      expect(
        () => patchWebBridgeIndexHtml(html, release.pin),
        manualLoaderError,
      );
    });

    for (final (open, close) in [
      ('<svg><foreignObject>', '</foreignObject></svg>'),
      ('<svg><desc>', '</desc></svg>'),
      ('<svg><title>', '</title></svg>'),
      ('<math><mtext>', '</mtext></math>'),
      (
        '<math><annotation-xml encoding="TeXt/HtMl">',
        '</annotation-xml></math>',
      ),
      (
        "<math><annotation-xml encoding='Application/XHTML+XML'>",
        '</annotation-xml></math>',
      ),
    ]) {
      test('ignores Flutter bootstrap markup in an HTML title inside $open', () {
        const String realBootstrap =
            '<script src="flutter_bootstrap.js" async></script></body></html>';
        final String prefix =
            '<html><head></head><body>$open'
            '<title/>a </head> <script src="flutter_bootstrap.js">'
            'window.LlamaWebGpuBridge = window.Other;</script> b</title>$close';
        final String patched = patchWebBridgeIndexHtml(
          '$prefix$realBootstrap',
          release.pin,
        );

        expect(
          patched,
          startsWith('$prefix\n<!-- llamadart:web_setup:begin -->'),
        );
        expect(
          patched,
          endsWith('<!-- llamadart:web_setup:end -->\n$realBootstrap'),
        );
        expect(patchWebBridgeIndexHtml(patched, release.pin), patched);
      });
    }

    for (final String markup in [
      '<svg><foreignObject/><title/></svg>',
      '<svg><foreignObject></foreignObject><title/></svg>',
      '<svg><foreignObject><svg><title/></svg></foreignObject></svg>',
      '<math><annotation-xml encoding="application/xml"><title/>'
          '</annotation-xml></math>',
      '<math><mtext><mglyph><title/></mglyph></mtext></math>',
      '<svg><![CDATA[<foreignObject>]]><title/></svg>',
      '<svg><script src="flutter_bootstrap.js"/></svg>',
    ]) {
      test('finds the Flutter bootstrap after foreign markup in $markup', () {
        const String anchor = '<script src="flutter_bootstrap.js"></script>';
        final String patched = patchWebBridgeIndexHtml(
          '$markup$anchor',
          release.pin,
        );

        expect(
          patched,
          startsWith('$markup\n<!-- llamadart:web_setup:begin -->'),
        );
        expect(patched, endsWith('<!-- llamadart:web_setup:end -->\n$anchor'));
      });
    }

    test('uses HTML text rules after markup breaks out of SVG', () {
      const String prefix =
          '<svg><div><title/>a '
          '<script src="webgpu_bridge/llama_webgpu_bridge.js"></script>'
          ' b</title></div></svg>';
      const String anchor =
          '<script src="flutter_bootstrap.js" async></script>';
      final String patched = patchWebBridgeIndexHtml(
        '$prefix$anchor',
        release.pin,
      );

      expect(
        patched,
        startsWith('$prefix\n<!-- llamadart:web_setup:begin -->'),
      );
      expect(patched, endsWith('<!-- llamadart:web_setup:end -->\n$anchor'));
    });

    for (final (open, close) in [
      ('<svg/><title/>', '</title>'),
      ('<svg></svg><title/>', '</title>'),
      (
        '<svg><title data-url=https://example.com/><style/>',
        '</style></title></svg>',
      ),
      ('<svg><title / ><style/>', '</style></title></svg>'),
      ('<svg><title /foo><style/>', '</style></title></svg>'),
    ]) {
      test('ignores a bridge loader in HTML text after $open', () {
        const String anchor = '<script src="flutter_bootstrap.js"></script>';
        final String prefix =
            '$open<script src="webgpu_bridge/llama_webgpu_bridge.js"></script>'
            '$close';
        final String patched = patchWebBridgeIndexHtml(
          '$prefix$anchor',
          release.pin,
        );

        expect(
          patched,
          startsWith('$prefix\n<!-- llamadart:web_setup:begin -->'),
        );
        expect(patched, endsWith('<!-- llamadart:web_setup:end -->\n$anchor'));
      });
    }

    for (final (description, prefix, suffix) in [
      (
        'finds the Flutter bootstrap after a self-closing SVG title',
        '<head><title>App</title></head><body><svg><title id="logo" /></svg>',
        '<script src="flutter_bootstrap.js" async></script></body>',
      ),
      (
        'skips a closing head tag in a quoted value after spaces around =',
        '<head><meta content = "a></head>"><title>App</title>',
        '</head>',
      ),
      (
        'finds the Flutter bootstrap after = and a quote in an unquoted value',
        "<html>\n<head>\n  <meta name=x content=k='v>\n</head>\n<body>\n",
        '  <script src="flutter_bootstrap.js" async></script>\n</body>\n</html>\n',
      ),
    ]) {
      test(description, () {
        final String patched = patchWebBridgeIndexHtml(
          '$prefix$suffix',
          release.pin,
        );

        expect(patched, startsWith(prefix));
        expect(patched, endsWith('<!-- llamadart:web_setup:end -->\n$suffix'));
        expect(patchWebBridgeIndexHtml(patched, release.pin), patched);
      });
    }

    for (final String html in [
      '<title/>a </head> b</title>',
      '<svg/><title/>a </head> b</title>',
      '<svg></svg><title/>a </head> b</title>',
      '<svg><title data-url=https://example.com/>a </head> b</title></svg>',
      '<svg><title / >a </head> b</title></svg>',
      '<svg><title /foo>a </head> b</title></svg>',
    ]) {
      test('ignores a closing head tag inside the title in $html', () {
        expect(
          () => patchWebBridgeIndexHtml(html, release.pin),
          throwsA(
            isA<WebSetupException>().having(
              (e) => e.message,
              'message',
              contains('the bridge bootstrap has no place to go'),
            ),
          ),
        );
      });
    }

    for (final (kind, prefix, anchor) in [
      (
        'Flutter bootstrap',
        '<!doctype html><html><head><title>App</title></head><body>'
            '<script data-src="flutter_bootstrap.js"></script>',
        '<script src=flutter_bootstrap.js async></script></body></html>',
      ),
      (
        'closing head',
        '<!doctype html><html><head><meta content="</head>"><title>App</title>',
        '</head><body></body></html>',
      ),
    ]) {
      test('inserts before the $kind in single-line HTML', () {
        final String patched = patchWebBridgeIndexHtml(
          '$prefix$anchor',
          release.pin,
        );

        expect(
          patched,
          startsWith('$prefix\n<!-- llamadart:web_setup:begin -->'),
        );
        expect(patched, endsWith('<!-- llamadart:web_setup:end -->\n$anchor'));
        expect(patchWebBridgeIndexHtml(patched, release.pin), patched);
      });
    }

    test('replaces the block of an earlier release in place', () {
      final String older = patchWebBridgeIndexHtml(
        _flutterIndexHtml,
        _FakeRelease(tag: 'v1.0.0').pin,
      );

      final String upgraded = patchWebBridgeIndexHtml(older, release.pin);

      expect(upgraded, isNot(contains('v1.0.0')));
      expect(upgraded, patchWebBridgeIndexHtml(_flutterIndexHtml, release.pin));
    });

    test('falls back to </head> and keeps CRLF line endings', () {
      const String html = '<html>\r\n<head>\r\n</head>\r\n<body></body>\r\n';

      final String patched = patchWebBridgeIndexHtml(html, release.pin);

      expect(
        patched.indexOf('<script type="module">'),
        lessThan(patched.indexOf('</head>')),
      );
      expect(patched.replaceAll('\r\n', ''), isNot(contains('\n')));
      expect(patchWebBridgeIndexHtml(patched, release.pin), patched);
    });

    test('keeps markup before the begin marker exactly once', () {
      final String generated = patchWebBridgeIndexHtml(
        '<head>\n</head>\n',
        release.pin,
      );
      final String block = generated.substring(
        generated.indexOf('<!-- llamadart:web_setup:begin -->'),
        generated.indexOf('</head>'),
      );
      final String html =
          '<html>\n  <head><meta charset="UTF-8">${block.trimRight()}\n'
          '  </head>\n</html>\n';

      final String patched = patchWebBridgeIndexHtml(html, release.pin);

      expect(
        RegExp('<meta charset="UTF-8">').allMatches(patched),
        hasLength(1),
      );
      expect(patched, startsWith('<html>\n  <head><meta charset="UTF-8">\n'));
      expect(
        RegExp('llamadart:web_setup:begin').allMatches(patched),
        hasLength(1),
      );
      expect(patchWebBridgeIndexHtml(patched, release.pin), patched);
    });

    test('ignores a flutter_bootstrap.js script inside a comment', () {
      const String html =
          '<html>\n<head>\n</head>\n<body>\n  <!--\n'
          '  <script src="flutter_bootstrap.js" async></script>\n  -->\n'
          '  <script src="main.dart.js"></script>\n</body>\n</html>\n';

      final String patched = patchWebBridgeIndexHtml(html, release.pin);

      expect(
        patched.indexOf('<script type="module">'),
        lessThan(patched.indexOf('</head>')),
      );
      expect(
        patched.substring(patched.indexOf('</head>')),
        html.substring(html.indexOf('</head>')),
      );
    });

    test('ignores a bridge loader that is commented out', () {
      final String html = _manualLoaderHtml
          .replaceFirst(
            '  <script type="module">',
            '  <!--\n  <script type="module">',
          )
          .replaceFirst(
            '  </script>\n  <script src',
            '  </script>\n  -->\n  <script src',
          );

      final String patched = patchWebBridgeIndexHtml(html, release.pin);

      expect(patched, contains('llamadart:web_setup:begin'));
      expect(
        () => patchWebBridgeIndexHtml(_manualLoaderHtml, release.pin),
        throwsA(isA<WebSetupException>()),
      );
    });

    test('treats <!-- inside a script or style as text', () {
      const String html =
          '<html>\n<head>\n  <script>var a = "<!--";</script>\n'
          '  <style>/* <!-- */</style>\n</head>\n<body>\n'
          '  <script src="flutter_bootstrap.js" async></script>\n'
          '</body>\n</html>\n';

      final String patched = patchWebBridgeIndexHtml(html, release.pin);

      expect(
        patched.indexOf('llamadart:web_setup:begin'),
        greaterThan(patched.indexOf('</style>')),
      );
      expect(
        patched.indexOf('llamadart:web_setup:begin'),
        lessThan(patched.indexOf('flutter_bootstrap.js')),
      );
      expect(patchWebBridgeIndexHtml(patched, release.pin), patched);
    });

    test('still finds a loader after a script that holds <!--', () {
      const String html =
          '<head>\n<script>var a = "<!--";</script>\n'
          '<script src="webgpu_bridge/llama_webgpu_bridge.js"></script>\n'
          '</head>\n';

      expect(
        () => patchWebBridgeIndexHtml(html, release.pin),
        throwsA(isA<WebSetupException>()),
      );
    });

    test('an unclosed comment does not hide the rest of the page', () {
      const String html =
          '<html>\n<head>\n</head>\n<body>\n  <!-- never closed\n'
          '  <script src="flutter_bootstrap.js" async></script>\n'
          '</body>\n</html>\n';

      final String patched = patchWebBridgeIndexHtml(html, release.pin);

      expect(
        patched.indexOf('llamadart:web_setup:begin'),
        lessThan(patched.indexOf('flutter_bootstrap.js')),
      );
      expect(
        patched.indexOf('llamadart:web_setup:begin'),
        greaterThan(patched.indexOf('never closed')),
      );
    });

    test('skips a commented </head> for the real one', () {
      const String html =
          '<html>\n<head>\n<!--\n</head>\n-->\n<title>t</title>\n</head>\n'
          '<body></body>\n</html>\n';

      final String patched = patchWebBridgeIndexHtml(html, release.pin);

      expect(
        patched.indexOf('llamadart:web_setup:begin'),
        greaterThan(patched.indexOf('<title>')),
      );
      expect(
        patched.indexOf('llamadart:web_setup:begin'),
        lessThan(patched.lastIndexOf('</head>')),
      );
    });

    test('finds the Flutter bootstrap after an unquoted apostrophe', () {
      const String prefix =
          "<html>\n<head>\n  <meta name=x content=Don't>\n"
          '</head>\n<body>\n';
      const String anchor =
          '  <script src="flutter_bootstrap.js" async></script>\n';
      const String suffix = '</body>\n</html>\n';

      final String patched = patchWebBridgeIndexHtml(
        '$prefix$anchor$suffix',
        release.pin,
      );

      expect(
        patched,
        startsWith('$prefix  <!-- llamadart:web_setup:begin -->'),
      );
      expect(
        patched,
        endsWith('  <!-- llamadart:web_setup:end -->\n$anchor$suffix'),
      );
      expect(patchWebBridgeIndexHtml(patched, release.pin), patched);
    });

    test('refuses to use a closing head tag inside a title as an anchor', () {
      expect(
        () =>
            patchWebBridgeIndexHtml('<title>a </head> b</title>', release.pin),
        throwsA(
          isA<WebSetupException>().having(
            (e) => e.message,
            'message',
            contains('the bridge bootstrap has no place to go'),
          ),
        ),
      );
    });

    test('accepts mentions that do not load the bridge', () {
      for (final String markup in <String>[
        '<link rel="modulepreload" href="webgpu_bridge/llama_webgpu_bridge.js">',
        '<p>Uses llama_webgpu_bridge.js for WebGPU.</p>',
        '<script>const f = LlamaWebGpuBridge => 1;</script>',
        '<script>if (LlamaWebGpuBridge == null) {}</script>',
        '<script>if (LlamaWebGpuBridge === null) {}</script>',
        '<script>window.LlamaWebGpuBridge === undefined;</script>',
        '<script src="app_llama_webgpu_bridge_worker.js"></script>',
      ]) {
        final String html = '<head>\n$markup\n</head>\n';

        expect(
          patchWebBridgeIndexHtml(html, release.pin),
          contains('llamadart:web_setup:begin'),
          reason: markup,
        );
      }
    });

    test('refuses each real way of loading the bridge by hand', () {
      for (final String markup in <String>[
        '<script src="webgpu_bridge/llama_webgpu_bridge.js"></script>',
        "<script type=module src='llama_webgpu_bridge.js?v=1'></script>",
        '<script type="module">import "./llama_webgpu_bridge.js";</script>',
        '<script type="module">const m = await import("llama_webgpu_bridge.js");'
            '</script>',
        '<script>LlamaWebGpuBridge = window.Other;</script>',
        '<script>window.LlamaWebGpuBridge = window.Other;</script>',
        '<script>window["LlamaWebGpuBridge"] = window.Other;</script>',
        "<script>globalThis['LlamaWebGpuBridge']=window.Other;</script>",
      ]) {
        expect(
          () => patchWebBridgeIndexHtml(
            '<head>\n$markup\n</head>\n',
            release.pin,
          ),
          throwsA(isA<WebSetupException>()),
          reason: markup,
        );
      }
    });

    test('keeps a byte order mark before the begin marker', () {
      final String generated = patchWebBridgeIndexHtml(
        '<head>\n</head>\n',
        release.pin,
      );
      final String block = generated
          .substring(
            generated.indexOf('<!-- llamadart:web_setup:begin -->'),
            generated.indexOf('</head>'),
          )
          .trimRight();
      final String html = '\uFEFF$block\n</head>\n';

      expect(patchWebBridgeIndexHtml(html, release.pin), html);

      final String withMarkup = '\uFEFF<meta charset="UTF-8">$block\n</head>\n';
      final String patched = patchWebBridgeIndexHtml(withMarkup, release.pin);
      expect(patched, startsWith('\uFEFF<meta charset="UTF-8">\n'));
      expect(patchWebBridgeIndexHtml(patched, release.pin), patched);
    });

    test('refuses a page with no anchor or unbalanced markers', () {
      expect(
        () => patchWebBridgeIndexHtml('<body></body>', release.pin),
        throwsA(isA<WebSetupException>()),
      );
      expect(
        () => patchWebBridgeIndexHtml(
          '<head><!-- llamadart:web_setup:begin --></head>',
          release.pin,
        ),
        throwsA(isA<WebSetupException>()),
      );
    });
  });

  test(
    'vendors the pinned release from the CDN',
    () async {
      final WebSetupResult result = await setUpWebBridge(webDir: webDir);

      expect(result.downloaded, webBridgeRuntimeFiles);
      expect(await checkWebBridgeSetup(webDir: webDir), isEmpty);
    },
    tags: <String>['local-only'],
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'vendors the pinned image generation files from the npm package',
    () async {
      final WebSetupResult result = await setUpWebBridge(
        webDir: webDir,
        includeImage: true,
      );

      expect(result.downloaded, [
        ...webBridgeRuntimeFiles,
        ...webBridgeImageFiles,
      ]);
      expect(
        await checkWebBridgeSetup(webDir: webDir, includeImage: true),
        isEmpty,
      );
    },
    tags: <String>['local-only'],
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
