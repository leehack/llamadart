import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../../core/exceptions.dart';
import '../../core/models/download/model_download_manager_base.dart';
import '../../platform/io/mobile_app_cache_directory.dart';
import '../../platform/io/model_cache_entry_lock.dart';

/// The extracted Google Tensor library subject to the Android firmware gate.
const liteRtLmGoogleTensorDispatcher = 'libLiteRtDispatch_GoogleTensor.so';

typedef _GetProperty = Int Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _GetPropertyDart = int Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _FindProperty = Pointer<Void> Function(Pointer<Utf8>);
typedef _PropertyCallback =
    Void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>, Uint32);
typedef _ReadProperty =
    Void Function(
      Pointer<Void>,
      Pointer<NativeFunction<_PropertyCallback>>,
      Pointer<Void>,
    );
typedef _ReadPropertyDart =
    void Function(
      Pointer<Void>,
      Pointer<NativeFunction<_PropertyCallback>>,
      Pointer<Void>,
    );

final _getShortProperty = Platform.isAndroid
    ? DynamicLibrary.process().lookupFunction<_GetProperty, _GetPropertyDart>(
        '__system_property_get',
      )
    : null;

final _systemProperties = Platform.isAndroid
    ? (
        find: DynamicLibrary.process()
            .lookupFunction<_FindProperty, _FindProperty>(
              '__system_property_find',
            ),
        read: DynamicLibrary.process()
            .lookupFunction<_ReadProperty, _ReadPropertyDart>(
              '__system_property_read_callback',
            ),
      )
    : null;

/// Reads an Android build property from the same source used by Android Build.
String? readLiteRtLmAndroidProperty(String name) {
  final get = _getShortProperty;
  if (get == null) return null;
  return using((arena) {
    final nativeName = name.toNativeUtf8(allocator: arena);
    if (name != 'ro.build.fingerprint') {
      // The API floor must also work on Android versions before API 26.
      final bytes = arena<Uint8>(92).cast<Utf8>();
      final length = get(nativeName, bytes);
      return length > 0 ? bytes.toDartString(length: length) : null;
    }
    final properties = _systemProperties!;
    final property = properties.find(nativeName);
    if (property == nullptr) return null;
    String? value;
    void receiveProperty(
      Pointer<Void> cookie,
      Pointer<Utf8> key,
      Pointer<Utf8> bytes,
      int serial,
    ) {
      value = bytes.toDartString();
    }

    final callback = NativeCallable<_PropertyCallback>.isolateLocal(
      receiveProperty,
    );
    try {
      // Read-only fingerprints can exceed the legacy property buffer.
      properties.read(property, callback.nativeFunction, nullptr);
      return value;
    } finally {
      callback.close();
    }
  });
}

/// Releases an attempt marker only after the Dart caller confirms settlement.
final class LiteRtLmTensorNpuAttempt {
  LiteRtLmTensorNpuAttempt._(this._marker, this._lock);

  final File _marker;
  final ModelCacheEntryLock _lock;

  /// Keeps the marker on inconclusive failures and releases only ownership.
  Future<void> finish({required bool clear}) async {
    try {
      if (clear && _marker.existsSync()) _marker.deleteSync();
    } on FileSystemException {
      throw _storageRefusal();
    } finally {
      await _lock.release();
    }
  }
}

/// Stores Tensor attempt markers in the app's persistent private storage.
final class LiteRtLmTensorNpuGuard {
  /// The hooks let VM fixtures supply Android build facts and app data.
  const LiteRtLmTensorNpuGuard({
    String? Function(String) readProperty = readLiteRtLmAndroidProperty,
    String? Function() appData = _androidAppData,
  }) : _readProperty = readProperty,
       _appData = appData;

  final String? Function(String) _readProperty;
  final String? Function() _appData;

  /// Arms one attempt before the dispatcher can enter the native runtime.
  Future<LiteRtLmTensorNpuAttempt> arm({
    required String dispatchLibDir,
    required String modelPath,
    required String? cacheDir,
    required bool retry,
  }) async {
    final dispatcher = File(
      p.join(dispatchLibDir, liteRtLmGoogleTensorDispatcher),
    );

    try {
      final soc = _readProperty('ro.soc.model') ?? _readProperty('ro.hardware');
      final fingerprint = _readProperty('ro.build.fingerprint');
      if (soc == null || fingerprint == null) throw _storageRefusal();
      final model = File(modelPath);
      final stat = model.statSync();
      final handle = model.openSync();
      final Digest header;
      try {
        header = sha256.convert(handle.readSync(64 * 1024));
      } finally {
        handle.closeSync();
      }
      // The model header, size and mtime avoid rereading multi-GB bundles.
      // The much smaller dispatcher is hashed in full to distinguish builds.
      final dispatchHash = await sha256.bind(dispatcher.openRead()).single;
      final key = sha256.convert(
        utf8.encode(
          jsonEncode([
            soc,
            fingerprint,
            stat.size,
            stat.modified.microsecondsSinceEpoch,
            header.toString(),
            dispatchHash.toString(),
          ]),
        ),
      );
      final directory = _markerDirectory(cacheDir);
      final marker = File(p.join(directory, '$key.pending'));
      final lock = await acquireModelCacheEntryLock(
        p.join(directory, '$key.lock'),
        throwIfCancelled: () => throw LlamaUnsupportedException(
          'A LiteRT-LM Google Tensor NPU attempt is already running for '
          'this model and firmware. Wait for the other attempt to settle.',
        ),
      );
      if (lock == null) throw _storageRefusal();
      var armed = false;
      try {
        final markerType = FileSystemEntity.typeSync(
          marker.path,
          followLinks: false,
        );
        if (markerType == FileSystemEntityType.notFound) {
          marker.createSync(exclusive: true);
        } else {
          if (markerType != FileSystemEntityType.file) throw _storageRefusal();
          if (!retry) {
            final base = cacheDir == null
                ? 'the app-private no_backup directory'
                : 'LiteRtLmModelParams.cacheDir';
            throw LlamaUnsupportedException(
              'A previous LiteRT-LM Google Tensor NPU attempt for this model '
              'and firmware did not finish (suspected native fault). '
              'With the app stopped, delete $_markerFolder/${marker.uri.pathSegments.last} '
              'under $base to clear it, or explicitly pass '
              'LiteRtLmModelParams(retryUnfinishedNpuAttempt: true) to retry '
              'at the risk of another native fault.',
            );
          }
        }
        armed = true;
        return LiteRtLmTensorNpuAttempt._(marker, lock);
      } finally {
        if (!armed) await lock.release();
      }
    } on FileSystemException {
      throw _storageRefusal();
    }
  }

  String _markerDirectory(String? cacheDir) {
    final appDataPath = _appData();
    if (appDataPath == null) throw _storageRefusal();
    final app = Directory(appDataPath).resolveSymbolicLinksSync();
    final base = Directory(cacheDir ?? p.join(app, 'no_backup'));
    if (cacheDir == null) base.createSync();
    final canonical = base.resolveSymbolicLinksSync();
    if (!p.isWithin(app, canonical) ||
        ['cache', 'code_cache'].any((folder) {
          final transient = p.join(app, folder);
          return canonical == transient || p.isWithin(transient, canonical);
        })) {
      throw _storageRefusal();
    }
    final path = p.join(canonical, _markerFolder);
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      Directory(path).createSync();
    }
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw _storageRefusal();
    }
    return path;
  }
}

const _markerFolder = 'llamadart_npu_attempts';

String? _androidAppData() {
  final cache = hostMobileAppCacheDirectory(ModelCachePlatform.android);
  if (cache == null) return null;
  final app = Directory(p.dirname(cache)).resolveSymbolicLinksSync();
  return _privateAndroidData.hasMatch(app) ? app : null;
}

final _privateAndroidData = RegExp(
  r'^/(?:data/(?:data|user/[0-9]+|user_de/[0-9]+)|'
  r'mnt/expand/[^/]+/user(?:_de)?/[0-9]+)/[^/]+$',
);

LlamaUnsupportedException _storageRefusal() => LlamaUnsupportedException(
  'LiteRT-LM Google Tensor NPU requires identifiable Android firmware and '
  'a writable, persistent app-private attempt marker directory. Set '
  'LiteRtLmModelParams.cacheDir to a private directory that persists across '
  'app restarts, or leave it unset to use app-private no_backup storage.',
);
