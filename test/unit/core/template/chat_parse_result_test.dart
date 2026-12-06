import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('ChatParseResult toAssistantMessage keeps content and reasoning', () {
    const result = ChatParseResult(
      content: 'final answer',
      reasoningContent: 'thoughts',
    );

    final message = result.toAssistantMessage();
    expect(message.role, LlamaChatRole.assistant);
    expect(message.parts, [
      isA<LlamaThinkingContent>(),
      isA<LlamaTextContent>(),
    ]);
    expect(message.content, 'final answer');
    expect(message.reasoning, 'thoughts');
  });
}
