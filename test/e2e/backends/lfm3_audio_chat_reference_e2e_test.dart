@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 4))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/lfm3_audio_chat_fixture.dart';

void main() {
  test('LFM3-Audio native CPU reference', () async {
    final engine = LlamaEngine(LlamaBackend());
    addTearDown(engine.dispose);
    final watch = Stopwatch()..start();
    await engine.loadModel(
      '$lfm3AudioFixtureDirectory/$lfm3AudioModelFilename',
      modelParams: const ModelParams(
        device: ComputeDevice.cpu,
        gpuLayers: 0,
        contextSize: 2048,
        batchSize: 256,
        microBatchSize: 128,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    final modelMs = watch.elapsedMilliseconds;
    watch.reset();
    await engine.loadMultimodalProjectorSource(
      ModelSource.path(
        '$lfm3AudioFixtureDirectory/$lfm3AudioProjectorFilename',
      ),
    );
    final projectorMs = watch.elapsedMilliseconds;
    expect((await engine.capabilities).supportsAudio, isTrue);

    final wav = await File(
      '$lfm3AudioFixtureDirectory/fixture.wav',
    ).readAsBytes();
    final result = await engine.complete(
      lfm3AudioMessages(wav),
      params: lfm3AudioGenerationParams,
      enableThinking: false,
    );
    print(
      'LFM3_NATIVE ${jsonEncode({'backend': await engine.getBackendName(), 'wavSha256': '${sha256.convert(wav)}', 'text': result.text, 'modelMs': modelMs, 'projectorMs': projectorMs, 'dartMaxRssBytes': ProcessInfo.maxRss})}',
    );
    expect(result.text.trim(), lfm3AudioFixtureTranscript);
  });
}
