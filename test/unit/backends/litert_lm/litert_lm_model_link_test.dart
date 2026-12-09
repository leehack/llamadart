@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:llamadart/src/backends/litert_lm/litert_lm_cache.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_model_link.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../support/litert_lm_gpu_caches.dart';
import '../../../support/read_only_directory.dart';

void main() {
  late Directory tempDir;
  late Directory links;
  late File model;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('llamadart_link_');
    links = await Directory('${tempDir.path}/links').create();
    model = File('${tempDir.path}/download');
    await model.writeAsString('LITERTLM');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  String nameOf(String path) => path.split(Platform.pathSeparator).last;

  test('does not link a path ending in lowercase .litertlm', () async {
    expect(
      await LiteRtLmModelLink.create(
        '${tempDir.path}/model.litertlm',
        parent: links,
      ),
      isNull,
    );
    expect(links.listSync(), isEmpty);
  });

  for (final name in ['download', 'MODEL.LITERTLM', 'model.gguf']) {
    test('links $name in a new private directory', () async {
      final file = File('${tempDir.path}/$name');
      await file.writeAsString('LITERTLM');

      final link = (await LiteRtLmModelLink.create(file.path, parent: links))!;
      addTearDown(link.dispose);

      expect(nameOf(link.path), startsWith('$name-'));
      expect(link.path, endsWith('.litertlm'));
      expect(await Link(link.path).target(), file.absolute.path);
      expect(await File(link.path).readAsString(), 'LITERTLM');
      final directory = Directory(File(link.path).parent.path);
      expect(directory.parent.path, links.path);
      expect(directory.statSync().modeString(), 'rwx------');
    }, testOn: '!windows');
  }

  for (final mask in ['000', '022']) {
    test('creates a 0700 directory under umask $mask', () async {
      final packageConfig = await Isolate.packageConfig;
      // umask is process-wide, so it is set only in a child process.
      final result = await Process.run('sh', [
        '-c',
        'umask $mask && exec "\$0" --packages="\$1" "\$2" "\$3" "\$4"',
        Platform.resolvedExecutable,
        packageConfig!.toFilePath(),
        'test/fixtures/litert_lm_private_link_mode.dart',
        model.path,
        links.path,
      ]);

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect('${result.stdout}'.trim(), 'rwx------ 1');
      expect(links.listSync(), isEmpty);
    }, testOn: '!windows');
  }

  test(
    'gives every load its own directory and disposes only the link',
    () async {
      final first = (await LiteRtLmModelLink.create(
        model.path,
        parent: links,
      ))!;
      final second = (await LiteRtLmModelLink.create(
        model.path,
        parent: links,
      ))!;

      expect(
        File(first.path).parent.path,
        isNot(File(second.path).parent.path),
      );
      expect(nameOf(first.path), nameOf(second.path));

      first.dispose();
      expect(Directory(File(first.path).parent.path).existsSync(), isFalse);
      expect(Link(second.path).existsSync(), isTrue);
      second.dispose();
      first.dispose();
      expect(links.listSync(), isEmpty);
      expect(model.readAsStringSync(), 'LITERTLM');
    },
    testOn: '!windows',
  );

  test('names links of same-named files apart', () async {
    final other = File('${tempDir.path}/other/download');
    await other.create(recursive: true);

    final a = (await LiteRtLmModelLink.create(model.path, parent: links))!;
    final b = (await LiteRtLmModelLink.create(other.path, parent: links))!;
    addTearDown(a.dispose);
    addTearDown(b.dispose);

    expect(nameOf(a.path), startsWith('download-'));
    expect(nameOf(a.path), isNot(nameOf(b.path)));
  }, testOn: '!windows');

  test('never reuses a directory planted under the parent', () async {
    final planted = File('${tempDir.path}/attacker.gguf');
    await planted.writeAsString('GGUF');
    final first = (await LiteRtLmModelLink.create(model.path, parent: links))!;
    final plantedName = nameOf(first.path);
    first.dispose();
    for (var i = 0; i < 8; i++) {
      final dir = await Directory(
        '${links.path}/llamadart_litert_lm_link_planted$i',
      ).create();
      await Link('${dir.path}/$plantedName').create(planted.path);
    }

    final link = (await LiteRtLmModelLink.create(model.path, parent: links))!;
    addTearDown(link.dispose);

    expect(File(link.path).parent.path, isNot(contains('planted')));
    expect(await File(link.path).readAsString(), 'LITERTLM');
  }, testOn: '!windows');

  test('reports a parent it cannot write as a model error', () async {
    final blocker = File('${tempDir.path}/blocker');
    await blocker.writeAsString('not a directory');

    await expectLater(
      LiteRtLmModelLink.create(model.path, parent: Directory(blocker.path)),
      throwsA(
        isA<LlamaModelException>().having(
          (e) => e.message,
          'message',
          allOf(contains('writable'), isNot(contains(tempDir.path))),
        ),
      ),
    );
  });

  test('removes its directory when the link cannot be created', () async {
    await expectLater(
      LiteRtLmModelLink.create(
        model.path,
        parent: links,
        createLink: (link, target) =>
            throw FileSystemException('no links', link.path),
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          allOf(contains('could not link'), isNot(contains(tempDir.path))),
        ),
      ),
    );
    expect(links.listSync(), isEmpty);
  });

  test('links a relative path to its absolute target', () async {
    final relative = p.relative(model.path);
    expect(p.isAbsolute(relative), isFalse);

    final link = (await LiteRtLmModelLink.create(relative, parent: links))!;
    addTearDown(link.dispose);

    final target = await Link(link.path).target();
    expect(p.isAbsolute(target), isTrue);
    expect(p.equals(target, model.absolute.path), isTrue);
    expect(
      p.equals(link.runtimeCacheDirectory(), tempDir.absolute.path),
      isTrue,
    );
  }, testOn: '!windows');

  test('keeps the runtime caches next to a bundle only while the process '
      'can write there', () async {
    final models = await Directory('${tempDir.path}/models').create();
    final bundle = File('${models.path}/download');
    await bundle.writeAsString('LITERTLM');
    final link = (await LiteRtLmModelLink.create(bundle.path, parent: links))!;
    addTearDown(link.dispose);

    expect(link.runtimeCacheDirectory(), models.absolute.path);

    if (!makeReadOnly(models)) {
      markTestSkipped('This user writes a directory without write permission.');
      return;
    }
    expect(link.runtimeCacheDirectory(), ':nocache');
    expect(await File(link.path).readAsString(), 'LITERTLM');
    expect(models.listSync().map((entry) => entry.path), [bundle.path]);

    Process.runSync('chmod', ['u+w', models.path]);
    expect(link.runtimeCacheDirectory(), models.absolute.path);
  }, testOn: '!windows');

  group('the cache directory of an unlinked bundle', () {
    late Directory models;
    late File bundle;

    setUp(() async {
      models = await Directory('${tempDir.path}/models').create();
      bundle = File('${models.path}/model.litertlm');
      await bundle.writeAsString('LITERTLM');
    });

    String? cacheDir({required bool gpu, bool textOnly = true}) =>
        liteRtLmUnlinkedCacheDirectory(
          bundle.path,
          gpu: gpu,
          textOnly: textOnly,
        );

    test('is the runtime default while the process can write the bundle '
        'directory', () {
      expect(cacheDir(gpu: true), isNull);
      expect(cacheDir(gpu: true, textOnly: false), isNull);
      expect(cacheDir(gpu: false), isNull);
    });

    test('turns every engine uncached in a directory the process cannot '
        'write', () {
      if (!makeReadOnly(models)) {
        markTestSkipped(
          'This user writes a directory without write permission.',
        );
        return;
      }
      expect(cacheDir(gpu: true), ':nocache');
      expect(cacheDir(gpu: true, textOnly: false), ':nocache');
      expect(cacheDir(gpu: false), ':nocache');
      expect(cacheDir(gpu: false, textOnly: false), ':nocache');
      expect(models.listSync().map((entry) => entry.path), [bundle.path]);

      Process.runSync('chmod', ['u+w', models.path]);
      expect(cacheDir(gpu: true), isNull);
    }, testOn: '!windows');

    test('keeps the XNNPACK weight cache of this model file for a CPU engine '
        'in a directory the process cannot write', () {
      final stat = bundle.statSync();
      final seconds = stat.modified.millisecondsSinceEpoch ~/ 1000;
      File(
        '${bundle.path}_${seconds}_${stat.size}$liteRtLmXnnpackCacheSuffix',
      ).writeAsStringSync('cache');
      if (!makeReadOnly(models)) {
        markTestSkipped(
          'This user writes a directory without write permission.',
        );
        return;
      }
      expect(cacheDir(gpu: false), isNull);
      expect(cacheDir(gpu: true), ':nocache');
    }, testOn: '!windows');

    test('keeps the GPU caches of this model file in a directory the process '
        'cannot write for a text-only engine', () {
      writeLiteRtLmGpuTextCaches(bundle);
      if (!makeReadOnly(models)) {
        markTestSkipped(
          'This user writes a directory without write permission.',
        );
        return;
      }
      expect(cacheDir(gpu: true), isNull);
      expect(cacheDir(gpu: true, textOnly: false), ':nocache');

      bundle.setLastModifiedSync(
        bundle.lastModifiedSync().subtract(const Duration(minutes: 1)),
      );
      expect(cacheDir(gpu: true), ':nocache');
    }, testOn: '!windows');

    for (final suffix in [
      '_mldrift_program_cache.bin',
      '_mldrift_weight_cache.bin',
    ]) {
      test('turns a GPU engine uncached with only the $suffix cache in a '
          'directory the process cannot write', () {
        writeLiteRtLmGpuTextCaches(bundle, suffixes: [suffix]);
        if (!makeReadOnly(models)) {
          markTestSkipped(
            'This user writes a directory without write permission.',
          );
          return;
        }
        expect(cacheDir(gpu: true), ':nocache');
      }, testOn: '!windows');
    }
  });

  test('names the link from a sanitized bundle name', () async {
    final file = File('${tempDir.path}/my model \u00fc?.bin');
    await file.writeAsString('LITERTLM');

    final link = (await LiteRtLmModelLink.create(file.path, parent: links))!;
    addTearDown(link.dispose);

    expect(
      nameOf(link.path),
      matches(r'^my_model___\.bin-[0-9a-f]{12}\.litertlm$'),
    );
  }, testOn: '!windows');

  test('truncates a long bundle name under the file name limit', () async {
    final name = 'm' * 240;
    final file = File('${tempDir.path}/$name');
    await file.writeAsString('LITERTLM');

    final link = (await LiteRtLmModelLink.create(file.path, parent: links))!;
    addTearDown(link.dispose);

    expect(
      nameOf(link.path),
      '${'m' * 100}-${nameOf(link.path).substring(101)}',
    );
    expect(nameOf(link.path).length, 100 + 1 + 12 + '.litertlm'.length);
    expect(await File(link.path).readAsString(), 'LITERTLM');
  }, testOn: '!windows');

  test('pins the libc stat symbol and layout for each supported ABI', () {
    const layouts = {
      Abi.macosArm64: ('lstat', 144, 4, 2, null),
      Abi.macosX64: ('lstat\$INODE64', 144, 4, 2, null),
      Abi.iosArm64: ('lstat', 144, 4, 2, null),
      Abi.iosX64: ('lstat', 144, 4, 2, null),
      Abi.linuxX64: ('lstat', 144, 24, 4, 1),
      Abi.linuxArm64: ('lstat', 128, 16, 4, 0),
      Abi.linuxRiscv64: ('lstat', 128, 16, 4, 0),
      Abi.androidArm64: ('lstat', 128, 16, 4, null),
      Abi.androidX64: ('lstat', 144, 24, 4, null),
      Abi.androidArm: ('lstat', 104, 16, 4, null),
      Abi.androidIA32: ('lstat', 96, 16, 4, null),
      Abi.androidRiscv64: ('lstat', 128, 16, 4, null),
    };

    for (final abi in Abi.values) {
      final layout = liteRtLmPosixStatLayout(abi);
      expect(
        layout == null
            ? null
            : (
                layout.symbol,
                layout.size,
                layout.modeOffset,
                layout.modeWidth,
                layout.lxstatVersion,
              ),
        layouts[abi],
        reason: '$abi',
      );
    }
  });

  test('reuses an existing directory when there is no user id', () {
    final path = p.join(tempDir.path, 'llamadart_litert_lm');
    Directory(path).createSync();
    final result = prepareLiteRtLmFallbackCacheDirectory(
      tempDir,
      getuid: () => null,
      resolvePosixInspector: () => fail('must use the type-only check'),
    );

    expect(result, (path: path, rejectionReason: null));
  });

  group('prepareLiteRtLmFallbackCacheDirectory', () {
    late Directory temp;
    late String name;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('llamadart_fallback_');
      name = liteRtLmFallbackCacheDirectoryName();
    });

    tearDown(() {
      temp.deleteSync(recursive: true);
    });

    ({String? path, String? rejectionReason}) prepare({
      int? Function()? getuid,
      void Function()? beforeCreate,
      bool Function(String path)? isWritable,
      void Function(Directory staging, String path)? rename,
      LiteRtLmFallbackCacheInspector? inspectEntry,
    }) => prepareLiteRtLmFallbackCacheDirectory(
      temp,
      getuid: getuid,
      beforeCreate: beforeCreate,
      isWritable: isWritable,
      rename: rename,
      resolvePosixInspector: inspectEntry == null ? null : () => inspectEntry,
    );

    test('creates a private directory and leaves no staging directory', () {
      final inspections = <String>[];
      final inspectPosix = resolveLiteRtLmFallbackCacheInspector()!;
      LiteRtLmFallbackCacheEntry? inspect(String path) {
        inspections.add(path);
        return inspectPosix(path);
      }

      final result = prepare(inspectEntry: inspect);

      expect(result.path, '${temp.path}/$name');
      expect(result.rejectionReason, isNull);
      expect(inspections, [result.path, result.path]);
      expect(FileStat.statSync(result.path!).mode & 511, 448);
      expect(temp.listSync().map((e) => p.basename(e.path)), [name]);
      expect(prepare(), result);
    });

    test(
      'reads type and mode in a single inspection for an existing directory',
      () {
        final path = '${temp.path}/$name';
        Directory(path).createSync();
        expect(Process.runSync('chmod', ['0700', path]).exitCode, 0);
        final inspections = <String>[];
        final inspectPosix = resolveLiteRtLmFallbackCacheInspector()!;

        final result = prepare(
          inspectEntry: (candidate) {
            inspections.add(candidate);
            return inspectPosix(candidate);
          },
        );

        expect(result, (path: path, rejectionReason: null));
        expect(inspections, [path]);
      },
    );

    test(
      'rejects without creating when the POSIX inspector is unavailable',
      () {
        final result = prepareLiteRtLmFallbackCacheDirectory(
          temp,
          resolvePosixInspector: () => null,
          beforeCreate: () => fail('must not create without inspection'),
        );

        expect(result.path, isNull);
        expect(result.rejectionReason, contains('lstat is unavailable'));
        expect(temp.listSync(), isEmpty);
      },
    );

    test('rejects a pre-existing symlink', () {
      final target = Directory('${temp.path}/elsewhere')..createSync();
      Process.runSync('chmod', ['0700', target.path]);
      Link('${temp.path}/$name').createSync(target.path);

      final result = prepare();
      expect(result.path, isNull);
      expect(result.rejectionReason, contains('${temp.path}/$name'));
      expect(result.rejectionReason, contains('symbolic link'));
      expect(result.rejectionReason, contains('remove the link itself'));
      expect(FileSystemEntity.isLinkSync('${temp.path}/$name'), isTrue);
    });

    test('rejects a dangling symlink', () {
      final path = '${temp.path}/$name';
      Link(path).createSync('${temp.path}/missing-target');

      final result = prepare();

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('symbolic link'));
      expect(FileSystemEntity.isLinkSync(path), isTrue);
    });

    test('rejects a symlink planted during rename', () {
      final target = Directory('${temp.path}/elsewhere')..createSync();
      expect(Process.runSync('chmod', ['0700', target.path]).exitCode, 0);

      final result = prepare(
        rename: (staging, path) {
          Link(path).createSync(target.path);
          throw FileSystemException(
            'Cannot rename directory',
            staging.path,
            const OSError('File exists', 17),
          );
        },
      );

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('symbolic link'));
      expect(target.listSync(), isEmpty);
      expect(
        temp.listSync().map((entry) => p.basename(entry.path)),
        unorderedEquals([name, 'elsewhere']),
      );
    });

    test('rejects a symlink planted between the check and the create', () {
      final target = Directory('${temp.path}/elsewhere')..createSync();
      Process.runSync('chmod', ['0700', target.path]);

      final result = prepare(
        beforeCreate: () => Link('${temp.path}/$name').createSync(target.path),
      );

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('symbolic link'));
      expect(target.listSync(), isEmpty);
      expect(temp.listSync().map((e) => p.basename(e.path)).toSet(), {
        name,
        'elsewhere',
      });
    });

    test('does not follow a swapped symlink between type and mode checks', () {
      final target = Directory('${temp.path}/elsewhere')..createSync();
      expect(Process.runSync('chmod', ['0700', target.path]).exitCode, 0);
      final cachePath = '${temp.path}/$name';
      Directory(cachePath).createSync();
      expect(Process.runSync('chmod', ['0755', cachePath]).exitCode, 0);
      final overrides = _SwapDirectoryToLinkOnStat(cachePath, target.path);

      final result = IOOverrides.runWithIOOverrides(() => prepare(), overrides);

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('0755 instead of 0700'));
      expect(overrides.statSyncCalls, 0);
      expect(FileSystemEntity.isLinkSync(cachePath), isFalse);
    });

    test('rejects a directory open to other users', () {
      Directory('${temp.path}/$name').createSync();
      Process.runSync('chmod', ['0755', '${temp.path}/$name']);

      final result = prepare();
      expect(result.path, isNull);
      expect(result.rejectionReason, contains('${temp.path}/$name'));
      expect(result.rejectionReason, contains('0755 instead of 0700'));
      expect(result.rejectionReason, contains('remove it'));
      expect(FileStat.statSync('${temp.path}/$name').mode & 511, 493);
    });

    test('rejects a regular file', () {
      final file = File('${temp.path}/$name')..writeAsStringSync('keep');

      final result = prepare();
      expect(result.path, isNull);
      expect(result.rejectionReason, contains(file.path));
      expect(result.rejectionReason, contains('not a directory (file)'));
      expect(file.readAsStringSync(), 'keep');
    });

    test('rejects a named pipe (FIFO)', () {
      final path = '${temp.path}/$name';
      expect(Process.runSync('mkfifo', [path]).exitCode, 0);

      final result = prepare();

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('not a directory (pipe)'));
    });

    test('fails closed when POSIX inspection omits permission mode', () {
      final result = prepare(
        inspectEntry: (_) => (type: FileSystemEntityType.directory, mode: null),
        isWritable: (_) => true,
      );

      expect(result.path, isNull);
      expect(
        result.rejectionReason,
        contains('entry permissions are unavailable'),
      );
    });

    test(
      'rejects an unknown POSIX entity type without attempting creation',
      () {
        final result = prepare(
          inspectEntry: (_) => (type: FileSystemEntityType.notFound, mode: 0),
          beforeCreate: () => fail('must not create over an existing entry'),
        );

        expect(result.path, isNull);
        expect(
          result.rejectionReason,
          contains('not a directory (unknown entity)'),
        );
      },
    );

    test(
      'accepts a 0700 directory when extra special mode bits are masked out',
      () {
        final result = prepare(
          inspectEntry: (_) =>
              (type: FileSystemEntityType.directory, mode: 0x5c0),
          isWritable: (_) => true,
        );

        expect(result, (path: '${temp.path}/$name', rejectionReason: null));
      },
    );

    test('skips the fallback for root', () {
      final result = prepare(getuid: () => 0);
      expect(result.path, isNull);
      expect(
        result.rejectionReason,
        contains('${temp.path}/llamadart_litert_lm_0'),
      );
      expect(result.rejectionReason, contains('root (uid 0)'));
      expect(temp.listSync(), isEmpty);
    });

    test('rejects a private directory that fails the writability check', () {
      final path = '${temp.path}/$name';
      final result = prepare(
        isWritable: (candidate) {
          expect(candidate, path);
          return false;
        },
      );

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('$path is not writable'));
      expect(FileStat.statSync(path).mode & 511, 448);
    });

    test('reports the OS error when the temp parent is missing', () {
      final parent = Directory('${temp.path}/missing');
      final result = prepareLiteRtLmFallbackCacheDirectory(parent);

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('could not prepare'));
      expect(result.rejectionReason, contains('${parent.path}/$name'));
      expect(result.rejectionReason, contains('errno 2'));
      expect(parent.existsSync(), isFalse);
    });

    test('rejects an unsearchable temp parent after trying creation', () {
      if (name == 'llamadart_litert_lm_0') {
        markTestSkipped('Root can search directories without permission.');
        return;
      }
      final parent = Directory('${temp.path}/locked')..createSync();
      Directory('${parent.path}/$name').createSync();
      expect(Process.runSync('chmod', ['0000', parent.path]).exitCode, 0);

      try {
        var triedCreation = false;
        final result = prepareLiteRtLmFallbackCacheDirectory(
          parent,
          beforeCreate: () => triedCreation = true,
        );

        expect(triedCreation, isTrue);
        expect(result.path, isNull);
        expect(result.rejectionReason, startsWith('could not prepare '));
        expect(result.rejectionReason, contains('${parent.path}/$name'));
      } finally {
        expect(Process.runSync('chmod', ['0700', parent.path]).exitCode, 0);
      }
      expect(parent.listSync().map((entry) => p.basename(entry.path)), [name]);
    });

    test('preserves the rename error when the destination is absent', () {
      final result = prepare(
        rename: (staging, path) {
          expect(FileStat.statSync(staging.path).mode & 511, 448);
          expect(path, '${temp.path}/$name');
          throw const FileSystemException(
            'Cannot rename directory',
            'secret-staging-path',
            OSError('Operation not permitted', 1),
          );
        },
      );

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('${temp.path}/$name'));
      expect(result.rejectionReason, contains('rename'));
      expect(result.rejectionReason, contains('Operation not permitted'));
      expect(result.rejectionReason, contains('errno 1'));
      expect(result.rejectionReason, isNot(contains('secret-staging-path')));
      expect(temp.listSync(), isEmpty);
    });

    test('inspects the destination that appeared during a failed rename', () {
      final result = prepare(
        rename: (staging, path) {
          File(path).writeAsStringSync('keep');
          throw FileSystemException(
            'Cannot rename directory',
            staging.path,
            const OSError('File exists', 17),
          );
        },
      );

      expect(result.path, isNull);
      expect(result.rejectionReason, contains('not a directory (file)'));
      expect(result.rejectionReason, isNot(contains('File exists')));
      expect(temp.listSync().map((e) => p.basename(e.path)), [name]);
      expect(File('${temp.path}/$name').readAsStringSync(), 'keep');
    });

    test('names the directory after the user id', () {
      expect(
        liteRtLmFallbackCacheDirectoryName(getuid: () => 1234),
        'llamadart_litert_lm_1234',
      );
    });
  }, testOn: '!windows');
}

final class _SwapDirectoryToLinkOnStat extends IOOverrides {
  _SwapDirectoryToLinkOnStat(this.cachePath, this.targetPath);

  final String cachePath;
  final String targetPath;
  int statSyncCalls = 0;

  @override
  FileStat statSync(String path) {
    if (path == cachePath) {
      statSyncCalls++;
      Directory(cachePath).deleteSync();
      Link(cachePath).createSync(targetPath);
    }
    return super.statSync(path);
  }
}
