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
    'test/fixtures/decision/letter_code_decision_llama_cpp_7b923e60_reference.json';

typedef _Json = Map<String, Object?>;

void main() {
  final path = Platform.environment['LLAMADART_LETTER_CODE_MODEL_PATH'];
  final backend =
      Platform.environment['LLAMADART_LETTER_CODE_BACKEND'] ?? 'cpu';

  test(
    'matches backend-specific llama-server answers through DecisionEngine',
    () async {
      expect(backend, anyOf('cpu', 'metal'));
      final digest = (await sha256.bind(File(path!).openRead()).single)
          .toString();
      final fixture =
          jsonDecode(File(_fixturePath).readAsStringSync()) as _Json;
      final runs = (fixture['runs'] as List).cast<_Json>();
      final run = runs.singleWhere(
        (run) => run['sha256'] == digest && run['backend'] == backend,
        orElse: () =>
            throw StateError('No $backend reference for SHA-256 $digest'),
      );
      final cases = run['cases'] as _Json;
      final model = DecisionModel.gguf(ModelSource.path(path));
      final params = DecisionModelParams(
        device: backend == 'cpu' ? ComputeDevice.cpu : ComputeDevice.gpu,
        threads: 2,
        maxInputTokens: 4096,
      );
      final engine = await DecisionEngine.load(model, params: params);
      addTearDown(engine.dispose);
      expect(engine.info.family, run['family']);
      expect(engine.info.deviceName.toLowerCase(), contains(backend));

      var maxDelta = 0.0;
      void compareNumbers(Object? observed, num reference, String label) {
        final delta = ((observed as num) - reference).abs().toDouble();
        maxDelta = math.max(maxDelta, delta);
        expect(delta, lessThanOrEqualTo(_tolerance), reason: label);
      }

      void compare(DecisionResult observed, _Json expected, String label) {
        expect(observed.usage.toJson(), expected['usage'], reason: label);
        final answers = expected['answers'] as _Json;
        expect(observed.answers.keys, answers.keys, reason: label);
        for (final MapEntry(key: id, value: reference) in answers.entries) {
          final answer = observed.answers[id]!;
          expect(answer.actProbability, isNull, reason: label);
          if (answer is NoulAnswer) {
            expect(answer.confidence, math.max(answer.noul, 1 - answer.noul));
          }
          final encoded = answer.toJson();
          final fields = reference as _Json;
          expect(
            encoded.keys,
            unorderedEquals(fields.keys),
            reason: '$label/$id',
          );
          for (final MapEntry(key: field, value: value) in fields.entries) {
            final reason = '$label/$id/$field';
            if (field == 'probabilities') {
              final expectedProbabilities = value as _Json;
              final actualProbabilities = encoded[field] as Map<String, double>;
              expect(
                actualProbabilities.keys,
                expectedProbabilities.keys,
                reason: reason,
              );
              for (final entry in expectedProbabilities.entries) {
                compareNumbers(
                  actualProbabilities[entry.key],
                  entry.value as num,
                  '$reason/${entry.key}',
                );
              }
            } else if (value is num) {
              compareNumbers(encoded[field], value, reason);
            } else {
              expect(encoded[field], value, reason: reason);
            }
          }
        }
      }

      var rejected = 0;
      for (final MapEntry(key: name, value: entry) in cases.entries) {
        final row = entry as _Json;
        final request = row['request'] as _Json;
        final questions = (request['questions'] as _Json).map(
          (id, question) =>
              MapEntry(id, DecisionQuestion.fromJson(question as _Json)),
        );
        if (row['status'] == 400) {
          await expectLater(
            engine.systemOne(state: request['state'], questions: questions),
            throwsA(
              isA<LlamaDecisionException>().having(
                (error) => error.message,
                'message',
                contains('instructions'),
              ),
            ),
            reason: name,
          );
          rejected++;
          continue;
        }
        final result = await engine.systemOne(
          state: request['state'],
          questions: questions,
        );
        compare(result, row['response'] as _Json, name);
      }
      for (final count in [1, 11]) {
        await expectLater(
          engine.systemOne(
            state: 'state',
            questions: {
              'score': ScoreQuestion(
                'Rate?',
                levels: List.filled(count, 'level'),
              ),
            },
          ),
          throwsA(isA<LlamaDecisionException>()),
        );
      }
      if (engine.info.family == 'pplx-decider') {
        await expectLater(
          engine.systemOne(
            state: null,
            questions: {'ready': NoulQuestion('Ready?')},
          ),
          throwsA(isA<LlamaDecisionException>()),
        );
      }
      print(
        'RESULT letter-code model=${run['id']} backend=$backend '
        'device=${engine.info.deviceName} cases=${cases.length - rejected} '
        'rejected=$rejected maxDelta=$maxDelta',
      );
    },
    skip: path == null ? 'Set LLAMADART_LETTER_CODE_MODEL_PATH.' : false,
  );
}
