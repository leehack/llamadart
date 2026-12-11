import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/engine/chat_completion_stream_parser.dart';
import 'package:test/test.dart';

import 'gbnf_recognizer.dart';

/// Checks that [output] satisfies [rendered]'s grammar when [acceptedByGrammar]
/// is true, parses to the expected reply, and streams identically at every split.
Future<void> expectFramedReplyRoundTrip(
  LlamaChatTemplateResult rendered,
  String output, {
  required String content,
  String reasoning = '',
  List<ToolDefinition>? tools,
  List<String> calls = const [],
  bool acceptedByGrammar = true,
}) async {
  if (acceptedByGrammar) {
    expect(
      GbnfRecognizer(rendered.grammar!).accepts(output),
      isTrue,
      reason: output,
    );
  }

  final parsed = ChatTemplateEngine.parseRendered(
    rendered,
    output,
    parseToolCalls: tools != null,
    tools: tools,
  );
  expect(parsed.content, content, reason: output);
  expect(parsed.reasoningContent ?? '', reasoning, reason: output);
  expect(
    parsed.toolCalls.map(
      (call) => '${call.function?.name} ${call.function?.arguments}',
    ),
    calls,
    reason: output,
  );
  for (final tokens in [
    output.split(''),
    for (var i = 0; i <= output.length; i++)
      [output.substring(0, i), output.substring(i)],
  ]) {
    final streamed = await ChatCompletionStreamParser.parse(
      tokenStream: Stream.fromIterable(tokens),
      templateResult: rendered,
      parseToolCallsEnabled: tools != null,
      tools: tools,
      enableThinking: true,
      modelName: 'framed-json',
      completionId: 'framed-json',
    ).collect();
    expect(streamed.text, parsed.content, reason: '$tokens');
    expect(streamed.thinking, parsed.reasoningContent ?? '', reason: '$tokens');
    expect(
      streamed.toolCalls.map((call) => '${call.name} ${call.rawJson}'),
      calls,
      reason: '$tokens',
    );
  }
}
