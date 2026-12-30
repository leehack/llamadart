@TestOn('vm')
library;

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/platform/io/model_cache_verification.dart';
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

  test('a digest belongs to the observed path and publication', () async {
    final snapshot = (await CachedFileSnapshot.read(file))!;
    final verified = await verifyCachedFileOutsideLock(snapshot);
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
    expect((await verifyCachedFileOutsideLock(snapshot)).hasOutcome, isFalse);
  }, testOn: '!windows');
}
