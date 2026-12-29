import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:llamadart_model_store/platform_transfers.dart';

/// For process-death checks by hand: ensures `E2E_URL` on every launch and
/// logs what it finds.
Future<void> main() async {
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text('model store e2e')),
    ),
  );
  void log(String message) {
    developer.log(message, name: 'e2e');
    // ignore: avoid_print
    print('E2E $message');
  }

  final executor = await PlatformBackgroundTransferExecutor.create();
  for (final transfer in await executor.statuses()) {
    log('found ${transfer.state.name} at ${transfer.receivedBytes}');
  }
  final store = await ModelStore.open(
    directory: '${Directory.systemTemp.path}/store',
    appId: 'e2e',
    backgroundDownloads: executor,
  );
  var logged = 0;
  try {
    final entry = await store.ensure(
      LlamaModel(ModelSource.parse(const String.fromEnvironment('E2E_URL'))),
      onProgress: (progress) {
        if (progress.receivedBytes - logged >= 4 << 20) {
          logged = progress.receivedBytes;
          log('received ${progress.receivedBytes}/${progress.totalBytes}');
        }
      },
    );
    log('done ${await File(entry.model.filePath).length()} bytes');
  } on LlamaException catch (error) {
    log('failed $error');
  }
}
