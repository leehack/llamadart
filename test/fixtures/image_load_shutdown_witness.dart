// ignore_for_file: implementation_imports
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_bindings.dart'
    as sd;
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_log.dart';

/// Observes one image context creation in a fresh, isolated probe process.
final class ImageLoadShutdownWitness {
  ImageLoadShutdownWitness(String modelPath)
    : _modelName = File(modelPath).uri.pathSegments.last;

  final String _modelName;
  bool _enteredCreate = false;

  Future<void> waitForCreate(bool Function() loadReturned) async {
    final arena = Arena();
    try {
      final text = arena<Char>(sd.SD_DART_LOG_TEXT_SIZE);
      final level = arena<Int32>();
      final elapsed = Stopwatch()..start();
      var after = 0;
      while (!loadReturned() && elapsed.elapsed < const Duration(minutes: 1)) {
        for (var read = 0; read < 16; read++) {
          final sequence = sd.sd_dart_log_read(
            after,
            text,
            sd.SD_DART_LOG_TEXT_SIZE,
            level,
            nullptr,
          );
          if (sequence == 0) break;
          after = sequence;
          final message = stableDiffusionText(text, sd.SD_DART_LOG_TEXT_SIZE);
          // This record comes from inside native context creation, after the
          // runtime has inspected the checkpoint. The probe makes one load.
          if (message.startsWith('Detected model family: ') &&
              message.contains('($_modelName)')) {
            _enteredCreate = true;
            requireCreateInFlight(loadReturned());
            return;
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      throw StateError(
        'Native image create was not observed before load ended.',
      );
    } finally {
      arena.releaseAll();
    }
  }

  void requireCreateInFlight(bool loadReturned) {
    if (!_enteredCreate) {
      throw StateError('Shutdown requested before native image create began.');
    }
    // v0.5.0 registers a successful context before returning to the worker.
    // Check here too, since the Flutter host sends quit after seeing readiness.
    if (loadReturned || sd.sd_dart_exit_tracked_count() != 0) {
      throw StateError('Native image create finished before shutdown request.');
    }
  }
}
