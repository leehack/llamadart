@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 15))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _tolerance = 1e-5;
const _fixturePath =
    'test/fixtures/decision/lfm3_d1_llama_cpp_7b923e60_reference.json';

typedef _Json = Map<String, Object?>;

void main() {
  final path = Platform.environment['LLAMADART_D1_MODEL_PATH'];
  final differential =
      Platform.environment['LLAMADART_D1_DIFFERENTIAL_REFERENCE'];

  Future<void> compareFixture(
    String fixturePath, {
    required bool seeded,
  }) async {
    final backend = Platform.environment['LLAMADART_D1_BACKEND'] ?? 'cpu';
    expect(backend, anyOf('cpu', 'metal'));
    final digest = (await sha256.bind(File(path!).openRead()).single)
        .toString();
    final fixture = jsonDecode(File(fixturePath).readAsStringSync()) as _Json;
    expect(
      fixture['llama_cpp_commit'],
      '7b923e60af99239b876f33c192b736623ab573cf',
    );
    final backends = fixture['backends'] as _Json;
    final models = (backends[backend] as _Json)['models'] as List;
    final model = models.cast<_Json>().singleWhere(
      (entry) => entry['sha256'] == digest,
      orElse: () =>
          throw StateError('No $backend reference for SHA-256 $digest'),
    );
    final cases = model['cases'] as _Json;

    final engine = await DecisionEngine.load(
      DecisionModel.gguf(ModelSource.path(path)),
      params: DecisionModelParams(
        device: backend == 'cpu' ? ComputeDevice.cpu : ComputeDevice.gpu,
        threads: 2,
        maxInputTokens: 4096,
      ),
    );
    addTearDown(engine.dispose);
    expect(engine.info.family, 'lfm3-d1');
    expect(engine.info.deviceName.toLowerCase(), contains(backend));
    double maxDelta = 0;

    void compare(DecisionResult actual, _Json expected, String name) {
      expect(actual.usage.toJson(), expected['usage'], reason: name);
      expect(actual.answers.keys, (expected['answers'] as _Json).keys);
      for (final entry in (expected['answers'] as _Json).entries) {
        final answer = actual.answers[entry.key]!;
        expect(answer.actProbability, isNull);
        final expectedAnswer = entry.value as _Json;
        final encoded = answer.toJson();
        expect(
          encoded.keys,
          unorderedEquals(expectedAnswer.keys),
          reason: name,
        );

        void compareValue(Object? observed, Object? reference, String field) {
          if (reference is Map<String, Object?> && field == 'probabilities') {
            final actualProbabilities = observed as Map<String, double>;
            expect(actualProbabilities.keys, unorderedEquals(reference.keys));
            for (final key in reference.keys) {
              final delta =
                  (actualProbabilities[key]! -
                          (reference[key] as num).toDouble())
                      .abs();
              maxDelta = math.max(maxDelta, delta);
              expect(
                delta,
                lessThanOrEqualTo(_tolerance),
                reason: '$name/$key',
              );
            }
          } else if (reference is num && field != 'score') {
            final delta = ((observed as num) - reference).abs().toDouble();
            maxDelta = math.max(maxDelta, delta);
            expect(
              delta,
              lessThanOrEqualTo(_tolerance),
              reason: '$name/$field',
            );
          } else {
            expect(observed, reference, reason: '$name/$field');
          }
        }

        for (final field in expectedAnswer.keys) {
          compareValue(encoded[field], expectedAnswer[field], field);
        }
        if (answer is NoulAnswer) {
          expect(answer.confidence, math.max(answer.noul, 1 - answer.noul));
        }
      }
    }

    DecisionRequest requestOf(_Json row) {
      final request = row['request'] as _Json;
      return DecisionRequest(
        state: request['state'],
        questions: (request['questions'] as _Json).map(
          (key, value) =>
              MapEntry(key, DecisionQuestion.fromJson(value as _Json)),
        ),
      );
    }

    for (final MapEntry(key: name, value: row) in cases.entries) {
      final caseData = row as _Json;
      final request = requestOf(caseData);
      final result = engine.systemOne(
        state: request.state,
        questions: request.questions,
      );
      if (caseData['status'] == 400) {
        final expected = name == 'audio_instructions'
            ? isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('audio instructions'),
              )
            : isA<LlamaDecisionException>().having(
                (error) => error.message,
                'message',
                contains('instructions'),
              );
        await expectLater(result, throwsA(expected), reason: name);
      } else {
        compare(await result, caseData['response'] as _Json, name);
      }
    }
    void report() => print(
      'RESULT d1 backend=$backend revision=${model['revision']} '
      'device=${engine.info.deviceName} cases=${cases.length} maxDelta=$maxDelta',
    );
    if (seeded) {
      expect(cases, hasLength(256));
      report();
      return;
    }

    final rows = [
      for (final name in ['noul_both', 'choice_descriptions', 'score_4'])
        cases[name] as _Json,
    ];
    final requests = rows.map(requestOf).toList();
    final results = await engine.systemOneBatch(requests);
    expect(results, hasLength(rows.length));
    for (var i = 0; i < rows.length; i++) {
      compare(results[i], rows[i]['response'] as _Json, 'batch/$i');
    }
    final together = await engine.systemOne(
      state: requests.first.state,
      questions: {for (final request in requests) ...request.questions},
    );
    final responses = rows.map((row) => row['response'] as _Json);
    compare(together, {
      'answers': {
        for (final response in responses) ...response['answers'] as _Json,
      },
      'usage': {
        'input_tokens': responses.fold(
          0,
          (total, response) =>
              total + ((response['usage'] as _Json)['input_tokens'] as int),
        ),
        'output_tokens': 0,
      },
    }, 'one request with three questions');
    report();
  }

  test(
    'matches the backend-specific llama-server reference',
    () => compareFixture(_fixturePath, seeded: false),
    skip: path == null ? 'Set LLAMADART_D1_MODEL_PATH.' : false,
  );
  if (differential != null) {
    test(
      'matches 256 seeded JSON requests from llama-server',
      () => compareFixture(differential, seeded: true),
      skip: path == null ? 'Set LLAMADART_D1_MODEL_PATH.' : false,
    );
  }
}
