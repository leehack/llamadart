import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:llamadart_model_store/src/transfer_job.dart';

import 'fake_transfer_executor.dart';

Future<void> main(List<String> args) async {
  stdout.writeln('ready');
  await stdout.flush();
  final [directory, appId, url, stagingPath, data, pin, mode] = args;
  final model = LlamaModel(ModelSource.parse(url));
  final staging = Directory(stagingPath);
  final executor = FakeTransferExecutor(staging);
  executor.stage(model.source.cacheKey, base64Decode(data));
  final store = await ModelStore.open(
    directory: directory,
    appId: appId,
    backgroundDownloads: executor,
  );
  final pause = mode == 'pause-staging';
  if (pause) {
    final chmod = await Process.run('chmod', ['a-w', staging.path]);
    if (chmod.exitCode != 0) throw StateError('${chmod.stderr}');
    TransferJob.stageImport = (copy) async {
      await copy();
      stdout.writeln('staged');
      await stdout.flush();
      await stdin.transform(utf8.decoder).transform(const LineSplitter()).first;
    };
  }
  try {
    final result = await store.ensure(
      model,
      options: ModelLoadOptions(
        cachePolicy: ModelCachePolicy.refresh,
        sha256: pin.isEmpty ? null : pin,
      ),
    );
    stdout.writeln(
      jsonEncode({'bytes': result.model.bytes, 'sha256': result.model.sha256}),
    );
  } on LlamaModelException catch (error) {
    stdout.writeln(jsonEncode({'rejected': error.message}));
  } finally {
    if (pause) await Process.run('chmod', ['u+w', staging.path]);
    await executor.close();
  }
}
