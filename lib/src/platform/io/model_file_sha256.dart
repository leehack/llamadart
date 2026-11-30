import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';

import '../../core/exceptions.dart';
import '../../core/models/model_load_options.dart';

/// Hashes model downloads, with a replaceable entry point for IO tests.
Future<String> Function(File, {ModelDownloadCancelToken? cancelToken})
modelDownloadFileSha256 = modelFileSha256;

/// The optional Android SHA-256 bindings, injectable in VM tests.
typedef AndroidFileSha256Bindings = ({
  int Function() version,
  _HashFile Function() resolveHash,
});

/// Verifies file contents off the caller isolate.
///
/// Uses the wrapper on Android and system SHA-256 on Apple when available.
Future<String> modelFileSha256(
  File file, {
  ModelDownloadCancelToken? cancelToken,
  bool usePlatformAcceleration = true,
  AndroidFileSha256Bindings? androidBindings,
}) async {
  if (cancelToken?.isCancelled ?? false) {
    throw _hashCancelled();
  }
  final bindings = usePlatformAcceleration
      ? androidBindings ?? (Platform.isAndroid ? _androidBindings : null)
      : null;
  final flag = bindings != null && cancelToken != null
      ? calloc<Int8>()
      : nullptr.cast<Int8>();
  final unsubscribe = flag == nullptr
      ? null
      : listenForModelDownloadCancellation(cancelToken!, () => flag.value = 1);
  try {
    final digest = await _hashInWorker(
      file.path,
      bindings,
      flag.address,
      usePlatformAcceleration,
    );
    if (cancelToken?.isCancelled ?? false) {
      throw _hashCancelled();
    }
    return digest;
  } finally {
    unsubscribe?.call();
    // Only the worker's completion proves native code has stopped reading it.
    if (flag != nullptr) calloc.free(flag);
  }
}

Future<String> _hashInWorker(
  String filePath,
  AndroidFileSha256Bindings? bindings,
  int flagAddress,
  bool usePlatformAcceleration,
) => Isolate.run(() async {
  if (bindings != null && !filePath.contains('\u0000')) {
    final flag = Pointer<Int8>.fromAddress(flagAddress);
    final digest = _tryAndroidHash(filePath, bindings, flag);
    if (flag != nullptr && flag.value != 0) throw _hashCancelled();
    if (digest != null) return digest;
  }
  final source = File(filePath);
  final native = usePlatformAcceleration ? _AppleSha256.tryCreate() : null;
  if (native != null) {
    return native.hash(source);
  }
  return (await sha256.bind(source.openRead()).first).toString();
});

typedef _HashFileNative =
    Int Function(Pointer<Utf8>, Pointer<Uint8>, Pointer<Int8>);
typedef _HashFile = int Function(Pointer<Utf8>, Pointer<Uint8>, Pointer<Int8>);
typedef _VersionNative = Uint32 Function();

const _androidBindings = (
  version: _fileSha256ApiVersion,
  resolveHash: _resolveAndroidFileSha256,
);

@Native<_VersionNative>(
  assetId: 'package:llamadart/llamadart',
  symbol: 'llama_dart_file_sha256_api_version',
)
external int _fileSha256ApiVersion();

@Native<_HashFileNative>(
  assetId: 'package:llamadart/llamadart',
  symbol: 'llama_dart_file_sha256',
)
external int _fileSha256(
  Pointer<Utf8> path,
  Pointer<Uint8> digest,
  Pointer<Int8> cancelFlag,
);

_HashFile _resolveAndroidFileSha256() =>
    Native.addressOf<NativeFunction<_HashFileNative>>(
      _fileSha256,
    ).asFunction<_HashFile>();

String? _tryAndroidHash(
  String filePath,
  AndroidFileSha256Bindings bindings,
  Pointer<Int8> flag,
) {
  final _HashFile hash;
  try {
    if (bindings.version() != 1) return null;
    hash = bindings.resolveHash();
  } on ArgumentError {
    return null;
  }

  return using((Arena arena) {
    final path = filePath.toNativeUtf8(allocator: arena);
    final digest = arena<Uint8>(32);
    final status = hash(path, digest, flag);
    if (status == 5) throw _hashCancelled();
    // The native ABI guarantees digest bytes only on status 0.
    if (status != 0) return null;
    return Digest(digest.asTypedList(32)).toString();
  });
}

LlamaStateException _hashCancelled() =>
    LlamaStateException('Model download was cancelled.');

// CommonDigest.h defines CC_SHA256_CTX as 26 CC_LONG (uint32_t) words.
final class _Sha256Context extends Struct {
  @Array(26)
  external Array<Uint32> words;
}

typedef _InitNative = Int32 Function(Pointer<_Sha256Context>);
typedef _Init = int Function(Pointer<_Sha256Context>);
typedef _UpdateNative =
    Int32 Function(Pointer<_Sha256Context>, Pointer<Uint8>, Uint32);
typedef _Update = int Function(Pointer<_Sha256Context>, Pointer<Uint8>, int);
typedef _FinalNative = Int32 Function(Pointer<Uint8>, Pointer<_Sha256Context>);
typedef _Final = int Function(Pointer<Uint8>, Pointer<_Sha256Context>);

final class _AppleSha256 {
  _AppleSha256(DynamicLibrary library)
    : _init = library.lookupFunction<_InitNative, _Init>('CC_SHA256_Init'),
      _update = library.lookupFunction<_UpdateNative, _Update>(
        'CC_SHA256_Update',
      ),
      _final = library.lookupFunction<_FinalNative, _Final>('CC_SHA256_Final');

  final _Init _init;
  final _Update _update;
  final _Final _final;

  static _AppleSha256? tryCreate() {
    if (!Platform.isMacOS && !Platform.isIOS) {
      return null;
    }
    try {
      return _AppleSha256(DynamicLibrary.open('/usr/lib/libSystem.B.dylib'));
    } on ArgumentError {
      return null;
    }
  }

  String hash(File file) {
    final context = calloc<_Sha256Context>();
    final buffer = calloc<Uint8>(1024 * 1024);
    final digest = calloc<Uint8>(32);
    RandomAccessFile? input;
    try {
      input = file.openSync();
      final bytes = buffer.asTypedList(1024 * 1024);
      _check(_init(context));
      while (true) {
        final count = input.readIntoSync(bytes);
        if (count == 0) {
          break;
        }
        _check(_update(context, buffer, count));
      }
      _check(_final(digest, context));
      return digest
          .asTypedList(32)
          .map((int byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
    } finally {
      try {
        input?.closeSync();
      } finally {
        calloc.free(context);
        calloc.free(buffer);
        calloc.free(digest);
      }
    }
  }

  static void _check(int result) {
    if (result != 1) {
      throw LlamaModelException('System SHA-256 verification failed.');
    }
  }
}
