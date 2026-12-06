import 'dart:math' as math;

import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:test/test.dart';

import 'lora_pack_test.dart'
    show RecordingCpuEngine, readProfile, caseRecord, importEvents;

class _TextEngine extends RecordingCpuEngine {
  _TextEngine({this.bad128Retrieval = false});

  final bool bad128Retrieval;
  final inputs = <(String, bool)>[];

  List<double> _embed(String text, bool normalize) {
    inputs.add((text, normalize));
    final queries = (textEmbeddingValidationFixture['queries'] as List)
        .cast<Map>();
    final documents = (textEmbeddingValidationFixture['documents'] as List)
        .cast<Map>();
    var row = queries.indexWhere(
      (item) => text == 'task: search result | query: ${item['text']}',
    );
    var leading = row;
    if (row == -1) {
      row = documents.indexWhere(
        (item) =>
            text == "title: ${item['title'] ?? 'none'} | text: ${item['text']}",
      );
      leading = bad128Retrieval && row >= 0 && row < 2 ? 1 - row : row;
    }
    final output = List<double>.filled(768, 0);
    output[leading == -1 ? 5 : leading] = 2;
    output[row == -1 ? 133 : 128 + row] = 4;
    if (!normalize) return output;
    return [for (final value in output) value / math.sqrt(20)];
  }

  @override
  Future<List<double>> embed(String text, {bool normalize = true}) async {
    expect(ready, isTrue);
    calls.add('embed');
    return _embed(text, normalize);
  }

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    bool normalize = true,
  }) async {
    expect(ready, isTrue);
    calls.add('embedBatch:${texts.length}');
    return [for (final text in texts) _embed(text, normalize)];
  }
}

Future<List<Map<String, dynamic>>> _embeddingEvents(_TextEngine engine) async {
  final profile = readProfile('text-embedder-gguf-cpu');
  final events = <Map<String, dynamic>>[];
  await ValidationRunner(
    profile: profile,
    engine: PublicValidationEngine(engineFactory: () => engine),
    emit: (event) async => events.add(event),
  ).run(profile.filename, runId: 'text-embedding-test', environment: {});
  return events;
}

const _removed = Object();

void main() {
  test('text embeddings are projector-free and catalog gated', () {
    final text = readProfile('text-embedder-gguf-cpu');
    final media = readProfile('embedding-gguf-cpu');
    expect(text.caseIds, [
      'C01.load',
      'X01.raw_and_profile',
      'X02.matryoshka',
      'X03.guards',
    ]);
    expect(text.isEmbedding, isFalse);
    expect(media.isEmbedding, isTrue);
    expect(media.caseIds, contains('E01.capabilities'));
    for (final version in [24, 25]) {
      for (final id in text.caseIds.skip(1)) {
        expect(catalogDeclaresCase(id, version), isFalse, reason: id);
      }
      expect(() => text.catalogForVersion(version), throwsFormatException);
      final catalog = media.catalogForVersion(version);
      expect(catalog['features'], isNot(contains('text_embedding_profiles')));
      expect(catalog['fixtures'], isNot(contains('text_embedding_profiles')));
    }
    for (final id in text.caseIds.skip(1)) {
      expect(catalogDeclaresCase(id, 26), isTrue, reason: id);
    }
    final catalog = text.catalogForVersion(26);
    expect(catalog['features'], contains('text_embedding_profiles'));
    expect(catalog['fixtures'], contains('text_embedding_profiles'));
    expect(text.effectiveConfig['matryoshka_case_timeout_ms'], 300000);
  });

  test(
    'text embedding runner sends the fixed tasks through single and batch APIs',
    () async {
      final engine = _TextEngine();
      final events = await _embeddingEvents(engine);
      expect(importEvents(events).problems, isEmpty);
      expect(
        events.where((e) => e['type'] == 'case').map((e) => e['status']),
        everyElement('PASS'),
      );
      final x02 = caseRecord(events, 'X02.matryoshka');
      expect((x02['trials'] as List).map((trial) => trial['width']), [
        768,
        512,
        256,
        128,
      ]);
      expect(engine.calls.where((op) => op == 'embedBatch:8'), hasLength(8));
      expect(engine.calls.where((op) => op == 'embed'), hasLength(72));
      expect(
        engine.inputs,
        contains((
          'title: none | text: Mars appears red because iron minerals in its soil oxidize. The planet has a thin atmosphere and two small moons.',
          false,
        )),
      );
    },
  );

  test(
    'bad retrieval at only 128 dimensions fails the Matryoshka case',
    () async {
      final events = await _embeddingEvents(_TextEngine(bad128Retrieval: true));
      expect(caseRecord(events, 'X02.matryoshka')['status'], 'FAIL');
      caseRecord(events, 'X02.matryoshka')['status'] = 'PASS';
      expect(
        importEvents(events).problems,
        contains(
          'Invalid LoRA or text embedding case evidence: X02.matryoshka',
        ),
      );
    },
  );

  test('import recomputes single versus batch vector parity', () async {
    final events = await _embeddingEvents(_TextEngine());
    final x02 = caseRecord(events, 'X02.matryoshka');
    final firstTrial = (x02['trials'] as List).first as Map;
    final single = (firstTrial['normalized_single'] as List).first as List;
    single[10] = 0.01;
    expect(
      importEvents(events).problems,
      contains('Invalid LoRA or text embedding case evidence: X02.matryoshka'),
    );
  });

  test(
    'import rejects missing task formatting and missing typed guards',
    () async {
      final events = await _embeddingEvents(_TextEngine());
      final raw = caseRecord(events, 'X01.raw_and_profile');
      raw['query'] = raw['prepared'] = (raw['engine_raw'] as List).first;
      final guards = caseRecord(events, 'X03.guards')
        ..remove('raw_document_batch');
      expect(guards['status'], 'PASS');
      expect(
        importEvents(events).problems,
        containsAll([
          'Invalid LoRA or text embedding case evidence: X01.raw_and_profile',
          'Invalid LoRA or text embedding case evidence: X03.guards',
        ]),
      );
    },
  );

  test('import rejects forged embedder getter evidence', () async {
    const invalidCase =
        'Invalid LoRA or text embedding case evidence: X01.raw_and_profile';
    final mutations = <(String, String, Object?)>[
      for (final group in ['raw_getters', 'profile_getters']) ...[
        (group, 'same_engine', false),
        (group, 'same_engine', null),
        (group, 'profile', 'wrong'),
        (group, 'profile', null),
        (group, 'dimensions', 768),
        (group, 'dimensions', _removed),
        (group, 'normalize', false),
        (group, 'normalize', null),
      ],
    ];
    for (final (group, field, value) in mutations) {
      final events = await _embeddingEvents(_TextEngine());
      final getters = caseRecord(events, 'X01.raw_and_profile')[group] as Map;
      expect(importEvents(events).problems, isEmpty);
      if (identical(value, _removed)) {
        getters.remove(field);
      } else {
        getters[field] = value;
      }
      expect(
        importEvents(events).problems,
        contains(invalidCase),
        reason: '$group.$field = $value',
      );
    }
  });

  test(
    'import rejects smaller Matryoshka widths that are not leading slices',
    () async {
      final events = await _embeddingEvents(_TextEngine());
      final x02 = caseRecord(events, 'X02.matryoshka');
      final trial = (x02['trials'] as List)[1] as Map;
      expect(trial['width'], 512);
      for (final key in ['unnormalized_batch', 'unnormalized_single']) {
        for (final row in trial[key] as List) {
          final vector = row as List;
          for (var i = 0; i < vector.length; i++) {
            vector[i] = (vector[i] as num) * 2;
          }
        }
      }
      expect(
        importEvents(events).problems,
        contains(
          'Invalid LoRA or text embedding case evidence: X02.matryoshka',
        ),
      );
    },
  );
}
