@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:llamadart/src/platform/io/model_cache_read_lease.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory entry;
  late Directory leases;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('cache_read_lease_');
    addTearDown(() => root.delete(recursive: true));
    await Directory(p.join(root.path, '.locks')).create();
    entry = Directory(p.join(root.path, 'entry'));
    leases = cachedModelReadLeases(entry);
  });

  test('uses volume time and clears only an expired lease', () async {
    final now = DateTime.utc(2026, 1, 1);
    final first = (await CachedModelReadLease.create(entry))!;
    addTearDown(first.dispose);
    final stale = leases.listSync().whereType<File>().single
      ..setLastModifiedSync(now.subtract(const Duration(minutes: 2)));
    final second = (await CachedModelReadLease.create(entry))!;
    addTearDown(second.dispose);
    final active = leases.listSync().whereType<File>().singleWhere(
      (file) => file.path != stale.path,
    )..setLastModifiedSync(now.subtract(const Duration(seconds: 20)));
    expect(
      await hasActiveCachedModelReadLease(entry, readClock: (_) async => now),
      isTrue,
    );
    expect(stale.existsSync(), isFalse);
    expect(active.existsSync(), isTrue);

    expect(
      await hasActiveCachedModelReadLease(
        entry,
        readClock: (_) async => now.add(const Duration(minutes: 1)),
      ),
      isFalse,
    );
    expect(active.existsSync(), isFalse);
  });

  test(
    'renews on volume time and removes its lease when verification throws',
    () async {
      final now = DateTime.utc(2026, 1, 1);
      final lease = (await CachedModelReadLease.create(entry))!;
      final file = leases.listSync().whereType<File>().single
        ..setLastModifiedSync(now.subtract(const Duration(seconds: 20)));
      final failure = StateError('verification cancelled');
      lease.startRenewing(
        readClock: (_) async => now,
        interval: const Duration(milliseconds: 10),
      );
      await expectLater(() async {
        try {
          final deadline = Stopwatch()..start();
          while (file.lastModifiedSync().toUtc() != now &&
              deadline.elapsed < const Duration(seconds: 5)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(file.lastModifiedSync().toUtc(), now);
          throw failure;
        } finally {
          await lease.dispose();
        }
      }(), throwsA(same(failure)));
      expect(file.existsSync(), isFalse);
    },
  );

  test('a full volume cannot hide a fresh lease', () async {
    final lease = (await CachedModelReadLease.create(entry))!;
    addTearDown(lease.dispose);

    expect(
      await hasActiveCachedModelReadLease(entry, readClock: _fullVolume),
      isTrue,
    );
  });

  test('a full volume does not stop an existing lease heartbeat', () async {
    final lease = (await CachedModelReadLease.create(entry))!;
    final file = leases.listSync().whereType<File>().single;
    await file.setLastModified(
      DateTime.now().subtract(const Duration(seconds: 30)),
    );
    final threshold = (await file.lastModified()).add(
      const Duration(seconds: 1),
    );
    lease.startRenewing(
      readClock: _fullVolume,
      interval: const Duration(milliseconds: 10),
    );
    try {
      final deadline = Stopwatch()..start();
      while (!(await file.lastModified()).isAfter(threshold) &&
          deadline.elapsed < const Duration(seconds: 2)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect((await file.lastModified()).isAfter(threshold), isTrue);
    } finally {
      await lease.dispose();
    }
    expect(file.existsSync(), isFalse);
  });

  test('a lease scan clears only aged clock probes left by a crash', () async {
    final now = DateTime.now();
    leases.createSync();
    final stale = File(p.join(leases.path, '.clock-0000000000000000.tmp'))
      ..createSync()
      ..setLastModifiedSync(now.subtract(const Duration(days: 2)));
    final fresh = File(p.join(leases.path, '.clock-1111111111111111.tmp'))
      ..createSync();
    final unrelated = File(p.join(leases.path, 'other.tmp'))..createSync();
    expect(
      await hasActiveCachedModelReadLease(entry, readClock: (_) async => now),
      isFalse,
    );
    expect(stale.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
    expect(unrelated.existsSync(), isTrue);
  });

  test('a far-future lease is stale on the volume clock', () async {
    final lease = (await CachedModelReadLease.create(entry))!;
    addTearDown(lease.dispose);
    final now = DateTime.utc(2026, 1, 1);
    final file = leases.listSync().whereType<File>().single;
    await file.setLastModified(now.add(const Duration(minutes: 2)));
    expect(
      await hasActiveCachedModelReadLease(entry, readClock: (_) async => now),
      isFalse,
    );
    expect(file.existsSync(), isFalse);
  });

  test('waiting publishers resume after a lease is disposed', () async {
    final lease = (await CachedModelReadLease.create(entry))!;
    addTearDown(lease.dispose);
    final waiting = Completer<void>();
    var completed = false;
    final publication = waitForCachedModelReaders(entry, () {
      if (!waiting.isCompleted) waiting.complete();
    }).whenComplete(() => completed = true);
    await waiting.future.timeout(const Duration(seconds: 5));
    expect(completed, isFalse);
    await lease.dispose();
    await publication.timeout(const Duration(seconds: 5));
    expect(completed, isTrue);
  });
}

Future<DateTime> _fullVolume(Directory _) async =>
    throw const FileSystemException(
      'No space left on device',
      '',
      OSError('full volume', 28),
    );
