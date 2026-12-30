@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/model_load_options.dart';
import 'package:llamadart/src/platform/io/model_cache_read_lease.dart';
import 'package:llamadart/src/platform/io/model_cache_verification.dart';
import 'package:llamadart/src/platform/io/model_file_sha256.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late File file;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cache_verification_');
    addTearDown(() => root.delete(recursive: true));
    file = File(p.join(root.path, 'entry', 'model.gguf'));
    await file.create(recursive: true);
    await file.writeAsBytes([1, 2]);
  });

  Future<CachedModelReadLease> createLease() async {
    await Directory(p.join(root.path, '.locks')).create();
    final lease = (await CachedModelReadLease.create(file.parent))!;
    addTearDown(lease.dispose);
    final hash = modelDownloadFileSha256;
    addTearDown(() => modelDownloadFileSha256 = hash);
    return lease;
  }

  Future<VerifiedCachedFile> verifyWithLease(
    CachedModelReadLease lease, {
    ModelDownloadCancelToken? cancelToken,
  }) async {
    final snapshot = (await CachedFileSnapshot.read(file))!;
    return withCachedFileVerification(
      (verified) async {
        if (verified != null) return verified;
        throw CachedFileNeedsLockFreeVerification(
          file,
          request: (snapshot: snapshot, lease: lease, lockedResult: null),
        );
      },
      cancelToken: cancelToken,
      changedMessage: 'The cached model changed.',
    );
  }

  test('renews the read lease while a long verification is hashing', () async {
    final lease = await createLease();
    final notice = cachedModelReadLeases(file.parent).listSync().single as File;
    final digest = sha256.convert([1, 2]).toString();
    modelDownloadFileSha256 = (_, {cancelToken}) async {
      // Age the initial notice past its lifetime without waiting a minute.
      notice.setLastModifiedSync(
        DateTime.now().subtract(const Duration(minutes: 2)),
      );
      final aged = notice.lastModifiedSync();
      final deadline = Stopwatch()..start();
      while (notice.lastModifiedSync() == aged &&
          deadline.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(await hasActiveCachedModelReadLease(file.parent), isTrue);
      return digest;
    };

    final verified = await runZoned(
      () => verifyWithLease(lease),
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (_, parent, zone, _, callback) =>
            parent.createPeriodicTimer(
              zone,
              const Duration(milliseconds: 10),
              callback,
            ),
      ),
    );
    expect(verified.sha256, digest);
  });

  test('drops the read lease when hashing is cancelled', () async {
    final lease = await createLease();
    final cancel = ModelDownloadCancelToken();
    final hash = modelDownloadFileSha256;
    modelDownloadFileSha256 = (candidate, {cancelToken}) async {
      expect(await hasActiveCachedModelReadLease(file.parent), isTrue);
      cancel.cancel();
      return hash(candidate, cancelToken: cancelToken);
    };

    await expectLater(
      verifyWithLease(lease, cancelToken: cancel),
      throwsA(isA<LlamaStateException>()),
    );
    expect(await hasActiveCachedModelReadLease(file.parent), isFalse);
  });

  test('a digest belongs to the observed path and publication', () async {
    final snapshot = (await CachedFileSnapshot.read(file))!;
    final verified = await verifyCachedFile(snapshot);
    expect(verified.sha256, sha256.convert([1, 2]).toString());
    final other = await file.copy(p.join(root.path, 'other.gguf'));
    expect(await verified.snapshot.unchangedStat(other), isNull);
    expect(await verified.snapshot.unchangedStat(file), isNotNull);
    final publication = cachedFilePublication(file);
    await publication.create(recursive: true);
    await publication.writeAsString('0' * 32);
    expect(await verified.snapshot.unchangedStat(file), isNull);
  });

  test('a symlink to the same bytes invalidates the verified path', () async {
    final snapshot = (await CachedFileSnapshot.read(file))!;
    final target = await file.rename(p.join(root.path, 'target.gguf'));
    await Link(file.path).create(target.path);
    expect(await snapshot.unchangedStat(file), isNull);
    expect((await verifyCachedFile(snapshot)).hasOutcome, isFalse);
  }, testOn: '!windows');
}
