import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import '../../core/exceptions.dart';
import 'model_import_staging.dart';

const _leaseLifetime = Duration(minutes: 1);
const _renewalInterval = Duration(seconds: 10);
const _clockProbeLifetime = Duration(days: 1);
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

  Timer? _heartbeat;
  Future<void>? _renewing;

  /// Renews the lease until [dispose], without taking the entry lock.
  void startRenewing({
    Duration interval = _renewalInterval,
    Future<DateTime> Function(Directory) readClock = readModelCacheVolumeClock,
  }) {
    _heartbeat ??= Timer.periodic(interval, (_) {
      _renewing ??= _renew(readClock).whenComplete(() => _renewing = null);
    });
  }

  Future<void> _renew(Future<DateTime> Function(Directory) readClock) async {
    try {
      final now = await _readClockOrHost(_file.parent, readClock);
      // setLastModified does not recreate a lease that a remover swept.
      await _file.setLastModified(now);
    } on FileSystemException {
      // A failed heartbeat lets the lease expire.
    }
  }

  /// Stops renewing and drops the notice once verification no longer needs it.
  Future<void> dispose() async {
    _heartbeat?.cancel();
    await _renewing;
    try {
      await _file.delete();
    } on FileSystemException {
      // A lease that cannot be deleted will expire.
    }
  }
}

bool _isFresh(FileStat stat, DateTime now) =>
    stat.type == FileSystemEntityType.file &&
    stat.modified.isAfter(now.subtract(_leaseLifetime)) &&
    !stat.modified.isAfter(now.add(_leaseLifetime));

Future<DateTime> _readClockOrHost(
  Directory directory,
  Future<DateTime> Function(Directory) readClock,
) async {
  try {
    return await readClock(directory);
  } on FileSystemException {
    // Probing creates a file. A full volume can still hold and renew leases.
    return DateTime.now();
  }
}

/// Checks for active verification and collects expired leases. Call this
/// under the entry lock so a new verifier cannot join during removal.
/// Throws [LlamaModelException] if the leases cannot be inspected.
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
    final hostCutoff = DateTime.now().subtract(_clockProbeLifetime);
    DateTime? now;
    var active = false;
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = path.basename(entity.path);
      final lease = _leaseName.hasMatch(name);
      final clockProbe = isModelCacheClockProbeName(name);
      if (!lease && !clockProbe) continue;
      final stat = await entity.stat();
      if (stat.type != FileSystemEntityType.file ||
          (clockProbe && !stat.modified.isBefore(hostCutoff))) {
        continue;
      }
      now ??= await _readClockOrHost(directory, readClock);
      if (lease && _isFresh(stat, now)) {
        active = true;
        continue;
      }
      if (lease || stat.modified.isBefore(now.subtract(_clockProbeLifetime))) {
        try {
          await entity.delete();
        } on FileSystemException {
          // An expired lease or probe cannot block removal.
        }
      }
    }
    return active;
  } on PathNotFoundException {
    return false;
  } on FileSystemException catch (error) {
    throw _ModelCacheReadLeaseException(error.osError);
  }
}

final class _ModelCacheReadLeaseException extends LlamaModelException
    implements FileSystemException {
  // Model Store uses details to distinguish an import I/O failure from a
  // rejected download whose staged file should be discarded.
  _ModelCacheReadLeaseException(this.osError)
    : super(
        'Cannot inspect model cache read leases.',
        'Check the cache directory permissions.'
            '${osError == null ? '' : ' $osError'}',
      );

  @override
  final OSError? osError;

  @override
  String? get path => null;
}

/// Lets Windows publishers wait for readers before trying to rename the model.
Future<void> waitForCachedModelReaders(
  Directory entry,
  void Function() checkCancelled,
) async {
  while (await hasActiveCachedModelReadLease(entry)) {
    checkCancelled();
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
