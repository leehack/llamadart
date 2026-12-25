import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:genkit_llamadart/genkit_llamadart.dart';

const crossProcessPrompt =
    'Once upon a time, in a quiet village near the mountains';

LlamaModelDefinition crossProcessModel(String path, {int contextSize = 512}) =>
    LlamaModelDefinition(
      name: 'cache-proof',
      modelPath: path,
      modelParams: ModelParams(
        device: ComputeDevice.cpu,
        contextSize: contextSize,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
        batchSize: 1,
        microBatchSize: 1,
      ),
    );

Future<void> main(List<String> args) async {
  final pool = LlamaDartRuntimePool(
    model: crossProcessModel(args[0]),
    enablePromptCache: true,
    enablePromptCacheExport: true,
  );
  try {
    final owner = await pool.open();
    final cache = await owner.cachePrompt(crossProcessPrompt);
    await owner.close();
    final bytes = cache.exportBytes();
    if (latin1.decode(bytes).contains(crossProcessPrompt)) {
      throw StateError('The envelope contains a raw prompt string.');
    }
    final metadataEnd = 44 + ByteData.sublistView(bytes).getUint32(40);
    final metadata =
        jsonDecode(utf8.decode(bytes.sublist(44, metadataEnd)))
            as Map<String, dynamic>;
    final stateStart = metadataEnd + 4 * cache.tokenCount + 4;
    final stateHeader = ByteData.sublistView(bytes, stateStart);
    stdout.writeln(
      jsonEncode({
        'pid': pid,
        'modelSha256': metadata['modelSha256'],
        'runtimeBuild': metadata['runtimeBuild'],
        'sessionFormatVersion': stateHeader.getUint32(4, Endian.little),
        'tokenCount': stateHeader.getUint32(8, Endian.little),
        'stateBytes': bytes.length - stateStart,
        'envelopeBytes': bytes.length,
      }),
    );
    await File(args[1]).writeAsBytes(bytes, flush: true);
  } finally {
    await pool.close();
  }
}
