import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/platform/io/model_file_sha256.dart';

final class FakeAndroidFileSha256 {
  const FakeAndroidFileSha256({
    this.version = 1,
    this.hasVersionSymbol = true,
    this.hasHashSymbol = true,
    this.status = 0,
    this.digestByte = 0xab,
    this.waitForCancel,
  });

  final int version;
  final bool hasVersionSymbol;
  final bool hasHashSymbol;
  final int status;
  final int digestByte;
  final SendPort? waitForCancel;

  AndroidFileSha256Bindings get bindings =>
      (version: _version, resolveHash: _resolveHash);

  int _version() {
    if (!hasVersionSymbol) throw ArgumentError('missing version symbol');
    return version;
  }

  int Function(Pointer<Utf8>, Pointer<Uint8>, Pointer<Int8>) _resolveHash() {
    if (!hasHashSymbol) throw ArgumentError('missing hash symbol');
    return _hash;
  }

  int _hash(Pointer<Utf8> path, Pointer<Uint8> digest, Pointer<Int8> cancel) {
    final filePath = path.toDartString();
    if (!File(filePath).existsSync()) {
      throw StateError('Expected a file at the UTF-8 path.');
    }
    if (waitForCancel case final port?) {
      if (cancel == nullptr) throw StateError('Expected a cancellation flag.');
      port.send(filePath);
      final timer = Stopwatch()..start();
      while (cancel.value == 0) {
        if (timer.elapsed > const Duration(seconds: 5)) {
          throw StateError('The hashing worker did not observe cancellation.');
        }
        sleep(const Duration(milliseconds: 1));
      }
    }
    digest.asTypedList(32).fillRange(0, 32, digestByte);
    return status;
  }
}
