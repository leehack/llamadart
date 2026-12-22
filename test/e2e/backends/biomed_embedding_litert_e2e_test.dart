@TestOn('vm')
@Tags(<String>['local-only', 'e2e'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_embedding.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';
import 'multimodal_embedding_litert_inputs.dart';

const _query = 'task: search result | query: reading a chest radiograph';
const _related =
    'title: Chest radiograph | text: Identifying structures on a chest X-ray.';
const _unrelated =
    'title: Software build | text: Updating dependencies and running unit tests.';
const _cell =
    'Expressed genes: 2. Expression histogram (log1p, bin=0.5): 7.5:2. '
    'Genes: 8.52: ACTB, GAPDH';

void main() {
  final temp = useSuiteSystemTemp();
  for (final (model, image, audio) in [
    ('TEXT_270M', false, false),
    ('TEXT_VISION_440M', true, false),
    ('740M', true, true),
  ]) {
    final variable = 'LITERT_LM_BIOMED_$model';
    final path = Platform.environment[variable] ?? '';
    final missingPath = 'Set $variable to a local bundle path.';
    test('$model CPU embedding contract', () async {
      if (path.isEmpty) fail(missingPath);
      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      await engine.setModel(
        LlamaModel(ModelSource.path(path)),
        params: LiteRtLmModelParams(
          embeddingEngine: true,
          device: ComputeDevice.cpu,
          contextSize: 1024,
          numberOfThreads: 2,
          cacheDir: temp().path,
        ),
      );

      final capabilities = await engine.embeddingCapabilities;
      expect(capabilities.text, isTrue);
      expect(capabilities.image, image);
      expect(capabilities.audio, audio);

      final media = liteRtEmbeddingInputs();
      final inputs = <String, LlamaEmbeddingInput>{
        'query': LlamaEmbeddingInput(const [LlamaTextContent(_query)]),
        'related': LlamaEmbeddingInput(const [LlamaTextContent(_related)]),
        'unrelated': LlamaEmbeddingInput(const [LlamaTextContent(_unrelated)]),
        'cell': LlamaEmbeddingInput(const [LlamaTextContent(_cell)]),
        if (image) ...{
          'image': media['checker']!,
          'mixed': LlamaEmbeddingInput([
            ...media['black']!.parts,
            const LlamaTextContent('Synthetic two-view image.'),
            ...media['checker']!.parts,
          ]),
        },
        if (audio) 'generalAudio': media['tone']!,
      };
      final ordered = inputs.values.toList();
      final raw = await engine.embedContentBatch(ordered, normalize: false);
      final repeated = await engine.embedContentBatch(
        ordered,
        normalize: false,
      );
      final normalized = await engine.embedContentBatch(ordered);
      expect(repeated, raw);

      final evidence = <String, Object>{};
      for (final (index, entry) in inputs.entries.indexed) {
        final vector = raw[index];
        expect(vector, hasLength(768), reason: entry.key);
        expect(vector.every((value) => value.isFinite), isTrue);
        expect(normalized[index], hasLength(768));
        expect(_norm(normalized[index]), closeTo(1, 1e-5), reason: entry.key);
        expect(
          embeddingDistance(vector, normalized[index]).cosine,
          closeTo(1, 1e-8),
        );
        evidence[entry.key] = {
          'parts': [
            for (final part in prepareLiteRtLmEmbedding(entry.value))
              {'type': part.type, 'bytes': base64Encode(part.bytes)},
          ],
          'raw': vector,
          'normalized': normalized[index],
        };
      }

      expect(await engine.embed(_cell, normalize: false), raw[3]);
      for (final width in [768, 512, 256, 128]) {
        final embedder = LlamaTextEmbedder(
          engine,
          profile: LlamaEmbeddingProfile.embeddingGemma2,
          dimensions: width,
        );
        final vectors = await embedder.embedBatch(const [
          LlamaEmbeddingText.prepared(_query),
          LlamaEmbeddingText.prepared(_related),
          LlamaEmbeddingText.prepared(_unrelated),
          LlamaEmbeddingText.prepared(_cell),
        ]);
        for (final (index, vector) in vectors.indexed) {
          expect(vector, hasLength(width));
          expect(_norm(vector), closeTo(1, 1e-6));
          final prefix = raw[index].sublist(0, width);
          final norm = _norm(prefix);
          expect(
            embeddingDistance([
              for (final value in prefix) value / norm,
            ], vector).relL2,
            lessThan(1e-6),
          );
        }
        final related = embeddingDistance(vectors[0], vectors[1]).cosine;
        final unrelated = embeddingDistance(vectors[0], vectors[2]).cosine;
        expect(related, greaterThan(unrelated), reason: '$width dimensions');
        evidence['text$width'] = {
          'vectors': vectors,
          'related': related,
          'unrelated': unrelated,
        };
      }

      for (final input in [
        if (!image) media['checker']!,
        if (!audio) media['tone']!,
      ]) {
        await expectLater(
          engine.embedContentBatch([ordered.first, input]),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      }

      final output = Platform.environment['LITERT_LM_BIOMED_OUTPUT'];
      if (output != null) {
        final dir = Directory(output)..createSync(recursive: true);
        File(
          '${dir.path}/dart-$model.json',
        ).writeAsStringSync(jsonEncode(evidence));
      }
    }, skip: path.isEmpty ? missingPath : false);
  }
}

double _norm(List<double> vector) =>
    math.sqrt(vector.fold<double>(0, (sum, value) => sum + value * value));
