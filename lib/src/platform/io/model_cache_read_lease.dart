import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'model_import_staging.dart';

const _leaseLifetime = Duration(minutes: 1);
const _renewalInterval = Duration(seconds: 10);
final _leaseName = RegExp(r'^[0-9a-f]{32}\.lease$');
final _random = Random.secure();

/// Windows may deny a rename while another process reads the model.
bool modelCacheWaitsForReaders = Platform.isWindows;

/// A short, stable name for records kept beside an entry's lock.
String cacheEntryRecordKey(String entryPath) =>
    sha256.convert(utf8.encode(path.basename(entryPath))).toString();

/// Directory for an entry's leases. Keep it outside the model directory so
/// heartbeats cannot change the entry's age or eligibility for removal.
Directory cachedModelReadLeases(Directory entry) => Directory(
  path.join(
    entry.parent.path,
    '.locks',
    '${cacheEntryRecordKey(entry.path)}.reads',
  ),
);

/// A best-effort notice that a verifier is reading an existing cache file.
final class CachedModelReadLease {
  CachedModelReadLease._(this._file);

  final File _file;

  /// Creates a lease while holding the entry lock. An unavailable lease
  /// directory must not make a readable cache unusable.
  static Future<CachedModelReadLease?> create(Directory entry) async {
    final directory = cachedModelReadLeases(entry);
    final id = List.generate(
      32,
      (_) => _random.nextInt(16).toRadixString(16),
    ).join();
    final file = File(path.join(directory.path, '$id.lease'));
    try {
      await directory.create();
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return null;
      }
      await file.create(exclusive: true);
    } on FileSystemException {
      return null;
    }
    return CachedModelReadLease._(file);
  }

  /// Renews the lease while [verify] runs, without holding the entry lock.
  Future<T> during<T>(
    Future<T> Function() verify, {
    Duration interval = _renewalInterval,
    Future<DateTime> Function(Directory) readClock = readModelCacheVolumeClock,
  }) async {
    Future<void>? renewing;
    final timer = Timer.periodic(interval, (_) {
      renewing ??= _renew(readClock).whenComplete(() => renewing = null);
    });
    try {
      return await verify();
    } finally {
      timer.cancel();
      await renewing;
      await dispose();
    }
  }

  Future<void> _renew(Future<DateTime> Function(Directory) readClock) async {
    try {
      final now = await readClock(_file.parent);
      final stat = await _file.stat();
      if (!_isFresh(stat, now)) return;
      // setLastModified does not recreate a lease that a remover swept.
      await _file.setLastModified(now);
    } on FileSystemException {
      // A failed heartbeat lets the lease expire.
    }
  }

  /// Drops the notice after the hash or when verification no longer needs it.
  Future<void> dispose() async {
    try {
      await _file.delete();
    } on FileSystemException {
      // A lease that cannot be deleted will expire.
    }
  }
}

bool _isFresh(FileStat stat, DateTime now) =>
    stat.type == FileSystemEntityType.file &&
    stat.modified.isAfter(now.subtract(_leaseLifetime));

/// Checks for active verification and collects expired leases. Call this
/// under the entry lock so a new verifier cannot join during removal.
Future<bool> hasActiveCachedModelReadLease(
  Directory entry, {
  Future<DateTime> Function(Directory) readClock = readModelCacheVolumeClock,
}) async {
  final directory = cachedModelReadLeases(entry);
  try {
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return false;
    }
    DateTime? now;
    var active = false;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File || !_leaseName.hasMatch(path.basename(entity.path))) {
        continue;
      }
      now ??= await readClock(directory);
      final stat = await entity.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      if (_isFresh(stat, now)) {
        active = true;
      } else {
        try {
          await entity.delete();
        } on FileSystemException {
          // An expired lease cannot block removal.
        }
      }
    }
    return active;
  } on FileSystemException {
    // The protection is best effort when the volume cannot be inspected.
    return false;
  }
}

/// Lets Windows publishers wait for readers before trying to rename the model.
/// Readers dispose their leases before they take the lock again.
Future<void> waitForCachedModelReaders(
  Directory entry,
  void Function() checkCancelled,
) async {
  while (await hasActiveCachedModelReadLease(entry)) {
    checkCancelled();
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
