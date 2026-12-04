@TestOn('vm && !windows')
@Tags(<String>['local-only', 'e2e'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

void main() {
  final systemTemp = useSuiteSystemTemp();
  final modelPath = Platform.environment['LITERT_LM_MODEL'];
  final skip = modelPath == null || !File(modelPath).existsSync()
      ? 'Set LITERT_LM_MODEL to a Gemma 4 E2B .litertlm bundle.'
      : false;

  test('streams thinking separately from content with a renamed Gemma 4 '
      'bundle', () async {
    final temp = systemTemp();
    final link = await Link(
      '${temp.path}/download.litertlm',
    ).create(File(modelPath!).absolute.path);
    final engine = LlamaEngine(LlamaBackend());
    addTearDown(engine.dispose);
    await engine.loadModel(
      link.path,
      modelParams: ModelParams(
        liteRtLmBackend: LiteRtLmBackendPreference.cpu,
        liteRtLmCacheDir: '${temp.path}/cache',
        contextSize: 1024,
        numberOfThreads: 2,
      ),
    );
    final thinking = StringBuffer();
    final content = StringBuffer();
    await for (final chunk in engine.create(
      const [
        LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: 'What is 2+2? Think briefly, then answer with the number.',
        ),
      ],
      enableThinking: true,
      params: const GenerationParams(maxTokens: 1024, temp: 0, seed: 1),
    )) {
      for (final choice in chunk.choices) {
        thinking.write(choice.delta.thinking ?? '');
        content.write(choice.delta.content ?? '');
      }
    }

    expect(
      content.toString(),
      isNot(contains(RegExp(r'<\|channel>|<channel\|>'))),
    );
    expect(thinking.toString().trim(), isNotEmpty);
    expect(content.toString().trim(), '4');
  }, skip: skip);
}
