@TestOn('vm')
library;

import 'dart:io';
import 'dart:isolate';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_tensor_npu_guard.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

LiteRtLmTensorNpuGuard guard(
  String app, {
  String? soc = 'Tensor G5',
  String? fingerprint = 'google/tensor/Android16/example',
}) => LiteRtLmTensorNpuGuard(
  appData: () => app,
  readProperty: (name) => switch (name) {
    'ro.soc.model' => soc,
    'ro.build.fingerprint' => fingerprint,
    _ => null,
  },
);

void main() {
  late Directory app;
  late Directory dispatch;
  late File dispatcher;
  late File model;

  setUp(() {
    app = Directory.systemTemp.createTempSync('tensor_npu_attempt_');
    addTearDown(() => app.deleteSync(recursive: true));
    dispatch = Directory(p.join(app.path, 'lib'))..createSync();
    dispatcher = File(p.join(dispatch.path, liteRtLmGoogleTensorDispatcher))
      ..writeAsStringSync('dispatcher');
    model = File(p.join(app.path, 'model.litertlm'))
      ..writeAsStringSync('model header');
  });

  Future<LiteRtLmTensorNpuAttempt> arm({
    LiteRtLmTensorNpuGuard? withGuard,
    String? cacheDir,
    bool retry = false,
  }) => (withGuard ?? guard(app.path)).arm(
    dispatchLibDir: dispatch.path,
    modelPath: model.path,
    cacheDir: cacheDir,
    retry: retry,
  );

  Iterable<File> markers(String directory) => Directory(directory)
      .listSync(recursive: true)
      .whereType<File>()
      .where((file) => file.path.endsWith('.pending'));

  test(
    'only one isolate can own a given attempt, including on retry',
    () async {
      final initial = await arm();
      try {
        final appPath = app.path;
        final dispatchPath = dispatch.path;
        final modelPath = model.path;
        final result = await Isolate.run(() async {
          try {
            final concurrent = await guard(appPath).arm(
              dispatchLibDir: dispatchPath,
              modelPath: modelPath,
              cacheDir: null,
              retry: true,
            );
            await concurrent.finish(clear: false);
            return null;
          } on LlamaUnsupportedException catch (error) {
            return error.message;
          }
        });
        expect(result, contains('already running'));
        expect(markers(app.path), hasLength(1));
      } finally {
        await initial.finish(clear: true);
      }
      final subsequent = await arm();
      await subsequent.finish(clear: true);
      expect(markers(app.path), isEmpty);
    },
    testOn: '!windows',
  );

  test(
    'a pending marker refuses until removed or explicit retry settles',
    () async {
      final cache = Directory(p.join(app.path, 'persistent'))..createSync();
      final attempt = await arm(cacheDir: cache.path);
      await attempt.finish(clear: false);
      final marker = markers(cache.path).single;
      expect(marker.lengthSync(), 0);
      await expectLater(
        arm(cacheDir: cache.path),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      final allowed = await arm(cacheDir: cache.path, retry: true);
      await allowed.finish(clear: false);
      expect(markers(cache.path).single.path, marker.path);
      marker.deleteSync();
      final fresh = await arm(cacheDir: cache.path);
      await fresh.finish(clear: true);
      expect(markers(cache.path), isEmpty);
    },
  );

  test(
    'partitions markers by SoC, firmware, model, and dispatcher bytes',
    () async {
      final old = await arm();
      await old.finish(clear: false);
      final original = markers(app.path).single.path;

      Future<void> check(LiteRtLmTensorNpuAttempt distinct) async {
        expect(markers(app.path), hasLength(2));
        await distinct.finish(clear: true);
        expect(markers(app.path).single.path, original);
      }

      await check(await arm(withGuard: guard(app.path, soc: 'Tensor G6')));
      await check(
        await arm(withGuard: guard(app.path, fingerprint: 'other firmware')),
      );
      final mtime = model.lastModifiedSync();
      model.writeAsStringSync('other model!');
      model.setLastModifiedSync(mtime);
      await check(await arm());
      model.writeAsStringSync('model header');
      model.setLastModifiedSync(mtime);
      dispatcher.writeAsStringSync('other dispatcher');
      await check(await arm());
    },
  );

  test('refuses before writing markers outside persistent app data', () async {
    final external = Directory.systemTemp.createTempSync(
      'tensor_npu_external_',
    );
    addTearDown(() => external.deleteSync(recursive: true));
    final volatile = Directory(p.join(app.path, 'code_cache'))..createSync();
    for (final cacheDir in [external.path, volatile.path]) {
      await expectLater(
        arm(cacheDir: cacheDir),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('persistent app-private'),
              isNot(contains(cacheDir)),
            ),
          ),
        ),
      );
    }
    expect(markers(app.path), isEmpty);
    expect(external.listSync(), isEmpty);
  });

  test(
    'refuses an app-private symlink to a directory outside the app',
    () async {
      final external = Directory.systemTemp.createTempSync(
        'tensor_npu_external_',
      );
      addTearDown(() => external.deleteSync(recursive: true));
      final linked = Link(p.join(app.path, 'persistent'))
        ..createSync(external.path);
      await expectLater(
        arm(cacheDir: linked.path),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(external.listSync(), isEmpty);
    },
    testOn: '!windows',
  );

  test('missing firmware identity cannot create an unkeyed marker', () async {
    for (final missing in [
      guard(app.path, soc: null),
      guard(app.path, fingerprint: null),
    ]) {
      await expectLater(
        arm(withGuard: missing),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    }
    expect(markers(app.path), isEmpty);
  });

  test('on the host Android system properties are unavailable', () {
    if (!Platform.isAndroid) {
      expect(readLiteRtLmAndroidProperty('ro.build.id'), isNull);
    }
  });
}
