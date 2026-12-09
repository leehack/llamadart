import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import '../../core/exceptions.dart';
import '../../core/models/model_format.dart';
import 'litert_lm_cache.dart';

/// Creates [link] pointing at [target].
typedef LiteRtLmLinkCreator = Future<Link> Function(Link link, String target);

/// A `.litertlm` symbolic link that hands the LiteRT-LM runtime a bundle named
/// without that extension.
///
/// The runtime picks a bundle's format from a path's extension, matched case
/// sensitively, and opens the path lazily at engine creation. The link lives
/// in its own new directory, so no other user can plant, swap, list or block
/// it before the runtime opens it. On POSIX the directory comes from
/// `mkdtemp(3)`, which creates it atomically with mode 0700 whatever the
/// process umask, and the link is created only after `stat` confirms no group
/// or other permission bit is set. On Windows it comes from
/// [Directory.createTemp] and inherits the access control list of the
/// per-user temp directory. [dispose] deletes that directory.
///
/// The runtime names weight and program caches after the path's base name and
/// deletes same-named caches it finds stale, so the link name keeps the
/// bundle's own name plus a digest of its absolute path: two files with the
/// same name do not evict each other's caches. Without a configured cache
/// directory the runtime would write those caches next to the link, so the
/// caller passes [runtimeCacheDirectory] instead, which keeps them next to
/// the bundle where reloading the same file reuses them.
class LiteRtLmModelLink {
  LiteRtLmModelLink._(this._directory, this.path, this._bundleDirectory);

  final Directory _directory;

  /// The `.litertlm` path to hand the runtime.
  final String path;

  final String _bundleDirectory;

  /// The cache directory to hand the runtime when none is configured: the
  /// directory of the linked bundle, or [liteRtLmNoCacheDirectory] when the
  /// runtime would refuse that directory as not writable.
  ///
  /// From LiteRT-LM v0.18 the runtime creates no engine with a cache
  /// directory it refuses, and without one it would write the caches next to
  /// the link, where [dispose] deletes them. A bundle in a read-only
  /// directory therefore runs uncached, unless the caller substitutes a
  /// writable one.
  String runtimeCacheDirectory() =>
      _runtimeAcceptsCacheDirectory(_bundleDirectory)
      ? _bundleDirectory
      : liteRtLmNoCacheDirectory;

  /// Links the bundle at [modelPath] under a new private directory in
  /// [parent] (default: the system temp directory), or returns null when
  /// [modelPath] already ends in `.litertlm`.
  ///
  /// Throws [LlamaModelException] when [parent] does not allow creating the
  /// private directory, and [LlamaUnsupportedException] when the platform
  /// cannot create the link. [createLink] replaces [Link.create] in tests.
  static Future<LiteRtLmModelLink?> create(
    String modelPath, {
    Directory? parent,
    LiteRtLmLinkCreator? createLink,
  }) async {
    if (modelPath.endsWith(ModelFormat.liteRtLm.extension)) return null;

    final Directory directory;
    try {
      directory = await _createPrivateDirectory(parent ?? Directory.systemTemp);
    } on FileSystemException catch (error) {
      throw LlamaModelException(
        'Could not create a private directory for the .litertlm link that '
        'LiteRT-LM needs for a model file named without that extension '
        '(${error.osError?.message ?? error.message}). Check that the '
        'temporary directory is writable, or rename the file to end in '
        '.litertlm.',
      );
    }

    final target = File(modelPath).absolute;
    try {
      final link = await (createLink ?? _createLink)(
        Link(
          '${directory.path}${Platform.pathSeparator}'
          '${_linkName(target.path)}',
        ),
        target.path,
      );
      return LiteRtLmModelLink._(directory, link.path, target.parent.path);
    } on FileSystemException catch (error) {
      _deleteQuietly(directory);
      throw LlamaUnsupportedException(
        'LiteRT-LM needs a .litertlm file name, and this platform could not '
        'link one to a model file named without it '
        '(${error.osError?.message ?? error.message}). Rename the file to end '
        'in .litertlm, or pass a ModelSource fileName that does.',
      );
    }
  }

  static const String _directoryPrefix = 'llamadart_litert_lm_link_';

  static Future<Directory> _createPrivateDirectory(Directory parent) async {
    if (Platform.isWindows) return parent.createTemp(_directoryPrefix);

    final mkdtemp = _mkdtemp;
    if (mkdtemp == null) {
      throw LlamaUnsupportedException(
        'LiteRT-LM needs a .litertlm file name, and this platform has no '
        'mkdtemp to create a private directory for a link to a model file '
        'named without it. Rename the file to end in .litertlm.',
      );
    }
    final template = '${parent.path}/${_directoryPrefix}XXXXXX'.toNativeUtf8();
    final Directory directory;
    try {
      final created = mkdtemp(template);
      if (created == nullptr) {
        throw FileSystemException(
          'Cannot create a private directory',
          parent.path,
          _lastOsError(),
        );
      }
      directory = Directory(created.toDartString());
    } finally {
      malloc.free(template);
    }

    final mode = (await directory.stat()).mode;
    if (mode & 0x3f != 0 || mode & 0x1c0 != 0x1c0) {
      _deleteQuietly(directory);
      throw LlamaModelException(
        'The private directory for the .litertlm link that LiteRT-LM needs '
        'was created with mode ${(mode & 0x1ff).toRadixString(8)} instead of '
        '700, so other users could reach it. Rename the model file to end in '
        '.litertlm.',
      );
    }
    return directory;
  }

  static Future<Link> _createLink(Link link, String target) =>
      link.create(target);

  static String _linkName(String target) {
    var name = target
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    // Keeps the name under the 255-byte file name limit.
    if (name.length > 100) name = name.substring(0, 100);
    final digest = sha256.convert(utf8.encode(target)).toString();
    return '$name-${digest.substring(0, 12)}${ModelFormat.liteRtLm.extension}';
  }

  /// Deletes the link and its directory, never the linked bundle.
  void dispose() => _deleteQuietly(_directory);

  static void _deleteQuietly(Directory directory) {
    try {
      directory.deleteSync(recursive: true);
    } on FileSystemException {
      // The private directory holds only the link; the runtime keeps its
      // caches in [runtimeCacheDirectory].
    }
  }
}

/// The cache directory to hand the runtime for a bundle named `.litertlm`
/// when none is configured: `null`, so the runtime caches next to
/// [modelPath], or [liteRtLmNoCacheDirectory] when the runtime would have to
/// write its caches in a directory the process cannot write.
///
/// Without a cache directory the GPU backend fails engine creation when it
/// cannot write its caches next to the model. The CPU backend runs without an
/// XNNPACK weight cache instead, and packs one copy of the weights per
/// signature of the bundle
/// ([#3014](https://github.com/leehack/llamadart/issues/3014)); callers
/// replace [liteRtLmNoCacheDirectory] with a writable directory for a CPU
/// engine. Caches already there are only read, so a [textOnly] GPU engine
/// keeps them when both GPU caches of this model file exist, and a CPU engine
/// keeps its XNNPACK weight cache.
String? liteRtLmUnlinkedCacheDirectory(
  String modelPath, {
  required bool gpu,
  required bool textOnly,
}) {
  final model = File(modelPath).absolute;
  if (_runtimeAcceptsCacheDirectory(model.parent.path)) return null;
  if (!gpu) {
    return _hasXnnpackWeightCache(model) ? null : liteRtLmNoCacheDirectory;
  }
  return textOnly && _hasGpuTextCaches(model) ? null : liteRtLmNoCacheDirectory;
}

/// Whether the XNNPACK weight cache of [model] is next to it, named as the
/// runtime names it: the model path, `_<mtime in seconds>_<size>` and a
/// suffix.
bool _hasXnnpackWeightCache(File model) {
  final stat = model.statSync();
  if (stat.type != FileSystemEntityType.file) return false;
  final seconds = stat.modified.millisecondsSinceEpoch ~/ 1000;
  return FileSystemEntity.typeSync(
        '${model.path}_${seconds}_${stat.size}$liteRtLmXnnpackCacheSuffix',
      ) ==
      FileSystemEntityType.file;
}

/// Whether the GPU caches of the text model are next to [model], named as
/// LiteRT-LM v0.18 names them: the model path, `_<mtime in seconds>_<size>`
/// and a suffix. The caches of an earlier version of the file have other
/// names. The runtime does not document the names of the vision, audio and
/// drafter caches.
bool _hasGpuTextCaches(File model) {
  final stat = model.statSync();
  if (stat.type != FileSystemEntityType.file) return false;
  final seconds = stat.modified.millisecondsSinceEpoch ~/ 1000;
  final prefix = '${model.path}_${seconds}_${stat.size}';
  return [liteRtLmProgramCacheSuffix, liteRtLmGpuWeightCacheSuffix].every(
    (suffix) =>
        FileSystemEntity.typeSync('$prefix$suffix') ==
        FileSystemEntityType.file,
  );
}

/// Mirrors the cache directory check of LiteRT-LM v0.18: `access(2)` with
/// `W_OK`. On Windows that check passes every existing directory, so this
/// does too.
bool _runtimeAcceptsCacheDirectory(String directory) {
  final access = _access;
  if (access == null) return true;
  final path = directory.toNativeUtf8();
  try {
    return access(path, _writeOk) == 0;
  } finally {
    malloc.free(path);
  }
}

const int _writeOk = 2;

/// Name of the per-user fallback cache directory under the system temp
/// directory. The user id keeps users of a shared temp directory apart; it is
/// omitted where the platform has none.
String liteRtLmFallbackCacheDirectoryName({
  @visibleForTesting int? Function()? getuid,
}) {
  final uid = (getuid ?? _getuid)?.call();
  return uid == null ? 'llamadart_litert_lm' : 'llamadart_litert_lm_$uid';
}

/// Outcome of preparing the per-user temporary CPU cache directory.
typedef LiteRtLmFallbackCacheResult = ({String? path, String? rejectionReason});

/// Entry type and raw POSIX mode from the same no-follow snapshot.
typedef LiteRtLmFallbackCacheEntry = ({FileSystemEntityType type, int? mode});

/// Inspects an entry without following links and returns null if absent.
typedef LiteRtLmFallbackCacheInspector =
    LiteRtLmFallbackCacheEntry? Function(String path);

/// Returns the live POSIX inspector when its ABI and symbol are available.
@visibleForTesting
LiteRtLmFallbackCacheInspector? resolveLiteRtLmFallbackCacheInspector() =>
    _PosixLstat.instance?.inspect;

/// Returns the private fallback cache path under [systemTemp] or the reason
/// this process cannot use it.
///
/// The runtime loads the XNNPACK weight cache by a predictable name as
/// trusted packed weights, so a directory another user could write, a
/// symlink, or one the runtime would refuse as unwritable is rejected.
///
/// The directory is created with `mkdtemp(3)` (exclusive, mode 0700 whatever
/// the umask; [Directory.createTempSync] only does that from Dart 3.14) and
/// renamed to its final name, so no other user can write into it before it is
/// private, and a symlink planted at the name
/// makes the rename fail instead of being followed. On POSIX, each inspection
/// reads the entry type and mode together in one no-follow `lstat(2)` call.
/// Ownership is inferred from mode 0700 plus `access(2)`, which a root
/// process passes for any owner. The fallback is therefore skipped for uid 0.
LiteRtLmFallbackCacheResult prepareLiteRtLmFallbackCacheDirectory(
  Directory systemTemp, {
  @visibleForTesting int? Function()? getuid,
  @visibleForTesting void Function()? beforeCreate,
  @visibleForTesting bool Function(String path)? isWritable,
  @visibleForTesting void Function(Directory staging, String path)? rename,
  @visibleForTesting
  LiteRtLmFallbackCacheInspector? Function()? resolvePosixInspector,
}) {
  final uid = (getuid ?? _getuid)?.call();
  final name = liteRtLmFallbackCacheDirectoryName(getuid: () => uid);
  final path = '${systemTemp.path}${Platform.pathSeparator}$name';
  if (uid == 0) {
    return (
      path: null,
      rejectionReason: '$path is skipped when running as root (uid 0)',
    );
  }
  final inspect = uid == null
      ? _inspectFallbackCacheTypeOnly
      : (resolvePosixInspector ?? resolveLiteRtLmFallbackCacheInspector)();
  if (inspect == null) {
    return (
      path: null,
      rejectionReason: 'could not inspect $path because lstat is unavailable',
    );
  }
  Directory? staging;
  try {
    var entry = inspect(path);
    if (entry == null) {
      beforeCreate?.call();
      staging = _createPrivateStagingDirectory(systemTemp, '$name.');
      if (staging == null) {
        return (
          path: null,
          rejectionReason:
              'could not create $path because mkdtemp is unavailable',
        );
      }
      FileSystemException? renameError;
      try {
        if (rename == null) {
          staging.renameSync(path);
        } else {
          rename(staging, path);
        }
        staging = null;
      } on FileSystemException catch (error) {
        renameError = error;
      }
      entry = inspect(path);
      if (entry == null) {
        return (
          path: null,
          rejectionReason: renameError == null
              ? '$path disappeared after creation'
              : 'could not rename the staging directory to $path'
                    '${_fallbackCacheOsError(renameError)}',
        );
      }
    }
    final type = entry.type;
    if (type == FileSystemEntityType.link) {
      return (
        path: null,
        rejectionReason:
            '$path is a symbolic link. If you own it and it is '
            'safe to remove, remove the link itself to restore caching',
      );
    }
    if (type != FileSystemEntityType.directory) {
      final entity = switch (type) {
        FileSystemEntityType.file => 'file',
        FileSystemEntityType.unixDomainSock => 'Unix domain socket',
        FileSystemEntityType.pipe => 'pipe',
        _ => 'unknown entity',
      };
      return (
        path: null,
        rejectionReason:
            '$path is not a directory ($entity). If you own it '
            'and it is safe to remove, remove it to restore caching',
      );
    }
    if (uid != null) {
      final rawMode = entry.mode;
      if (rawMode == null) {
        return (
          path: null,
          rejectionReason:
              'could not inspect $path because entry permissions are unavailable',
        );
      }
      final mode = rawMode & _permissionMask;
      if (mode != _privateDirectoryMode) {
        final octal = mode.toRadixString(8).padLeft(3, '0');
        return (
          path: null,
          rejectionReason:
              '$path has mode 0$octal instead of 0700. If you '
              'own it and it is safe to remove, remove it so llamadart can '
              'recreate it privately',
        );
      }
    }
    if (!(isWritable ?? _runtimeAcceptsCacheDirectory)(path)) {
      return (
        path: null,
        rejectionReason: '$path is not writable by this process',
      );
    }
    return (path: path, rejectionReason: null);
  } on FileSystemException catch (error) {
    return (
      path: null,
      rejectionReason: 'could not prepare $path${_fallbackCacheOsError(error)}',
    );
  } finally {
    try {
      staging?.deleteSync();
    } on FileSystemException {
      // Best effort: an empty uniquely named directory is harmless.
    }
  }
}

String _fallbackCacheOsError(FileSystemException error) {
  final osError = error.osError;
  if (osError == null) return '';
  return ' (${osError.message}, errno ${osError.errorCode})';
}

Directory? _createPrivateStagingDirectory(Directory parent, String prefix) {
  if (Platform.isWindows) return parent.createTempSync(prefix);
  final mkdtemp = _mkdtemp;
  if (mkdtemp == null) return null;
  final template = '${parent.path}/${prefix}XXXXXX'.toNativeUtf8();
  try {
    final created = mkdtemp(template);
    if (created == nullptr) {
      throw FileSystemException(
        'Cannot create a private directory',
        parent.path,
        _lastOsError(),
      );
    }
    return Directory(created.toDartString());
  } finally {
    malloc.free(template);
  }
}

const int _privateDirectoryMode = 448;
const int _permissionMask = 511;

final int Function()? _getuid = () {
  final libc = DynamicLibrary.process();
  if (Platform.isWindows || !libc.providesSymbol('getuid')) return null;
  return libc.lookupFunction<Int Function(), int Function()>('getuid');
}();

final int Function(Pointer<Utf8>, int)? _access = () {
  final libc = DynamicLibrary.process();
  if (Platform.isWindows || !libc.providesSymbol('access')) return null;
  return libc.lookupFunction<
    Int Function(Pointer<Utf8>, Int),
    int Function(Pointer<Utf8>, int)
  >('access');
}();

final Pointer<Utf8> Function(Pointer<Utf8>)? _mkdtemp = () {
  final libc = DynamicLibrary.process();
  if (!libc.providesSymbol('mkdtemp')) return null;
  return libc.lookupFunction<
    Pointer<Utf8> Function(Pointer<Utf8>),
    Pointer<Utf8> Function(Pointer<Utf8>)
  >('mkdtemp');
}();

OSError? _lastOsError() {
  final libc = DynamicLibrary.process();
  for (final symbol in ['__errno_location', '__error', '__errno']) {
    if (!libc.providesSymbol(symbol)) continue;
    final code = libc
        .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
          symbol,
        )()
        .value;
    final message = libc
        .lookupFunction<
          Pointer<Utf8> Function(Int32),
          Pointer<Utf8> Function(int)
        >('strerror')(code)
        .toDartString();
    return OSError(message, code);
  }
  return null;
}

LiteRtLmFallbackCacheEntry? _inspectFallbackCacheTypeOnly(String path) {
  final type = FileSystemEntity.typeSync(path, followLinks: false);
  return type == FileSystemEntityType.notFound
      ? null
      : (type: type, mode: null);
}

/// Layout of the libc `struct stat` written by a no-follow stat symbol.
@visibleForTesting
final class LiteRtLmPosixStatLayout {
  const LiteRtLmPosixStatLayout._(
    this.size,
    this.modeOffset, {
    this.symbol = 'lstat',
    this.modeWidth = 4,
    this.lxstatVersion,
  });

  /// Allocation size in bytes, including fields we never read.
  final int size;

  /// Byte offset of `st_mode` in the buffer.
  final int modeOffset;

  /// Primary libc symbol that writes this layout.
  final String symbol;

  /// Width in bytes of the unsigned `st_mode` field.
  final int modeWidth;

  /// ABI version argument for the older glibc `__lxstat` fallback.
  final int? lxstatVersion;
}

/// Layout used for the no-follow stat call on [abi], if supported.
@visibleForTesting
LiteRtLmPosixStatLayout? liteRtLmPosixStatLayout(Abi abi) => switch (abi) {
  Abi.macosArm64 ||
  Abi.iosArm64 ||
  Abi.iosX64 => const LiteRtLmPosixStatLayout._(144, 4, modeWidth: 2),
  // The unversioned macOS x64 symbol uses the legacy 32-bit inode layout.
  Abi.macosX64 => const LiteRtLmPosixStatLayout._(
    144,
    4,
    symbol: 'lstat\$INODE64',
    modeWidth: 2,
  ),
  // glibc < 2.33 exports the versioned __lxstat entry point.
  Abi.linuxX64 => const LiteRtLmPosixStatLayout._(144, 24, lxstatVersion: 1),
  Abi.linuxArm64 || Abi.linuxRiscv64 => const LiteRtLmPosixStatLayout._(
    128,
    16,
    lxstatVersion: 0,
  ),
  Abi.androidX64 => const LiteRtLmPosixStatLayout._(144, 24),
  Abi.androidArm64 ||
  Abi.androidRiscv64 => const LiteRtLmPosixStatLayout._(128, 16),
  Abi.androidArm => const LiteRtLmPosixStatLayout._(104, 16),
  Abi.androidIA32 => const LiteRtLmPosixStatLayout._(96, 16),
  _ => null,
};

typedef _LstatNative = Int Function(Pointer<Utf8>, Pointer<Uint8>);
typedef _Lstat = int Function(Pointer<Utf8>, Pointer<Uint8>);
typedef _LxstatNative = Int Function(Int, Pointer<Utf8>, Pointer<Uint8>);
typedef _Lxstat = int Function(int, Pointer<Utf8>, Pointer<Uint8>);

final class _PosixLstat {
  _PosixLstat(this._layout, this._call);

  static final _PosixLstat? instance = _load();

  final LiteRtLmPosixStatLayout _layout;
  final _Lstat _call;

  static _PosixLstat? _load() {
    final layout = liteRtLmPosixStatLayout(Abi.current());
    if (layout == null) return null;

    try {
      final libc = DynamicLibrary.process();
      // Filesystem metadata reads can block, so these bindings are non-leaf.
      if (libc.providesSymbol(layout.symbol)) {
        return _PosixLstat(
          layout,
          libc.lookupFunction<_LstatNative, _Lstat>(layout.symbol),
        );
      }
      final version = layout.lxstatVersion;
      if (version == null || !libc.providesSymbol('__lxstat')) return null;
      final lxstat = libc.lookupFunction<_LxstatNative, _Lxstat>('__lxstat');
      return _PosixLstat(
        layout,
        (path, buffer) => lxstat(version, path, buffer),
      );
    } on ArgumentError {
      return null;
    }
  }

  LiteRtLmFallbackCacheEntry? inspect(String path) => using((arena) {
    final nativePath = path.toNativeUtf8(allocator: arena);
    final buffer = arena<Uint8>(_layout.size);
    if (_call(nativePath, buffer) != 0) {
      // Preserve the preexisting creation path when Dart cannot see an entry.
      if (_inspectFallbackCacheTypeOnly(path) == null) return null;
      throw FileSystemException(
        'Cannot inspect directory',
        path,
        _lastOsError(),
      );
    }

    final modeAddress = buffer + _layout.modeOffset;
    final mode = _layout.modeWidth == 2
        ? modeAddress.cast<Uint16>().value
        : modeAddress.cast<Uint32>().value;
    final type = switch (mode & 0xf000) {
      0x1000 => FileSystemEntityType.pipe,
      0x4000 => FileSystemEntityType.directory,
      0x8000 => FileSystemEntityType.file,
      0xa000 => FileSystemEntityType.link,
      0xc000 => FileSystemEntityType.unixDomainSock,
      _ => FileSystemEntityType.notFound,
    };
    return (type: type, mode: mode);
  });
}
