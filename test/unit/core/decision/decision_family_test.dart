import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/decision/decision_family.dart';
import 'package:test/test.dart';

void main() {
  const meta = {
    'general.architecture': 'lfm3',
    'general.name': 'd1-2B',
    'lfm3.decision.type': 'lfm3-d1',
    'tokenizer.chat_template.systemone': '{{ instructions }}',
  };

  test(
    'reads name, template and temperatures in the declared architecture',
    () {
      final family = DecisionFamily.fromMetadata({
        ...meta,
        'lfm3.decision.temperature.noul.2': '1.3373984',
        'lfm3.decision.temperature.noul': '2',
        'wrong.decision.temperature.choice': '3',
      });
      expect(family.type, 'lfm3-d1');
      expect(family.name, 'd1-2B');
      expect(family.template, '{{ instructions }}');
      expect(family.temperatures, {'noul.2': 1.3373984098434448, 'noul': 2.0});
    },
  );

  test('admits Clef-Flash and refuses unqualified Clef architectures', () {
    for (final arch in ['clef', 'clef2', 'clef-omni']) {
      DecisionFamily load() => DecisionFamily.fromMetadata({
        'general.architecture': arch,
        '$arch.decision.type': 'clef',
        'tokenizer.chat_template.systemone': '{{ state }}',
      });
      if (arch == 'clef') {
        expect(load().type, 'clef');
      } else {
        expect(
          load,
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              contains('not qualified'),
            ),
          ),
        );
      }
    }
  });

  test('reads the optional Nemotron state-end token id', () {
    final family = DecisionFamily.fromMetadata({
      ...meta,
      'lfm3.decision.type': 'nvidia-nemotron-decision',
      'lfm3.decision.state_end_token_id': '21',
    });
    expect(family.stateEndTokenId, 21);
  });

  test('suggests the encoder-and-head route for a GGUF without a type', () {
    expect(
      () =>
          DecisionFamily.fromMetadata({'general.architecture': 'modern-bert'}),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          contains('DecisionModel(encoder:, head:)'),
        ),
      ),
    );
  });

  for (final type in ['vllm-d3', 'pplx-decider']) {
    test(
      'admits $type and applies its score bias restriction only to scores',
      () {
        final family = DecisionFamily.fromMetadata({
          'general.architecture': 'qwen35',
          'qwen35.decision.type': type,
          'qwen35.decision.temperature.choice.3_5': '1.33029604',
          'qwen35.decision.score_bias.2.0': '0.1',
          'tokenizer.chat_template.systemone': '{{ instructions }}',
        });
        expect(family.type, type);
        expect(family.temperatures['choice.3_5'], 1.3302960395812988);
        family.checkQuestion(DecisionQuestion.noul('Ready?'));
        expect(
          () => family.checkQuestion(
            DecisionQuestion.score('Ready?', levels: ['no', 'yes']),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      },
    );
  }

  for (final type in [
    'lfm3-d1-omni',
    'lfm2-d1',
    'vllm-decision2',
    'granite-switch',
    'clef',
    'cloudflare-clef-omni',
  ]) {
    test('refuses $type', () {
      expect(
        () =>
            DecisionFamily.fromMetadata({...meta, 'lfm3.decision.type': type}),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains(type),
              contains('lfm3-d1'),
              contains('vllm-d3'),
              contains('pplx-decider'),
            ),
          ),
        ),
      );
    });
  }

  test('requires the System One template', () {
    expect(
      () => DecisionFamily.fromMetadata(
        {...meta}..remove('tokenizer.chat_template.systemone'),
      ),
      throwsA(isA<LlamaModelException>()),
    );
  });

  for (final value in [
    '0',
    '-1',
    'NaN',
    'Infinity',
    '1e-100',
    '1e100',
    'invalid',
  ]) {
    test('refuses temperature $value', () {
      expect(
        () => DecisionFamily.fromMetadata({
          ...meta,
          'lfm3.decision.temperature.score': value,
        }),
        throwsA(isA<LlamaModelException>()),
      );
    });
  }

  test('a score bias table blocks only score questions', () {
    final family = DecisionFamily.fromMetadata({
      ...meta,
      'lfm3.decision.score_bias.2': '[0, 1]',
    });
    expect(
      () => family.checkQuestion(DecisionQuestion.noul('Ready?')),
      returnsNormally,
    );
    expect(
      () => family.checkQuestion(
        DecisionQuestion.score('Ready?', levels: ['no', 'yes']),
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });
}
