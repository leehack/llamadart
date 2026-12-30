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
      await expectLater(
        lease.during(
          () async {
            final deadline = Stopwatch()..start();
            while (file.lastModifiedSync().toUtc() != now &&
                deadline.elapsed < const Duration(seconds: 5)) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            expect(file.lastModifiedSync().toUtc(), now);
            throw failure;
          },
          readClock: (_) async => now,
          interval: const Duration(milliseconds: 10),
        ),
        throwsA(same(failure)),
      );
      expect(file.existsSync(), isFalse);
    },
  );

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
