@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/core/template/chat_format.dart';
import 'package:test/test.dart';

import '../../../support/chat_format_triggers.dart';

void main() {
  group('ChatFormat detection boundaries', () {
    test('keeps fallback formats for incomplete or generic markers', () {
      const cases = <(String, ChatFormat)>[
        ('<additional_tools>', ChatFormat.contentOnly),
        ('<tool_call><additional_tools>', ChatFormat.hermes),
        ('<tool_call><function=<parameter=', ChatFormat.hermes),
        ('<function={function-name}>', ChatFormat.contentOnly),
        ('<tool_call><function={function-name}>', ChatFormat.hermes),
        (
          '{%- set keep_past_thinking = true -%}<|im_start|>user\nhi<|im_end|>',
          ChatFormat.contentOnly,
        ),
        ('functools[{"name": "search"}]', ChatFormat.contentOnly),
        ('<|open|><|close|>', ChatFormat.contentOnly),
        ('<|im_start|>user\nhi<|im_end|>', ChatFormat.contentOnly),
        ('<|user|>hi<|end|><|assistant|>', ChatFormat.contentOnly),
        (
          '<minimax:tool_call><invoke name="x"></invoke>',
          ChatFormat.contentOnly,
        ),
      ];
      for (final (source, expected) in cases) {
        expect(detectChatFormat(source), expected, reason: source);
      }

      const unclosedToolList =
          'List of tools: [{"name":"search"}]<|tool_list_start|><|im_end|>';
      expect(detectChatFormat(unclosedToolList), isNot(ChatFormat.lfm2));
    });

    test('detects Granite 4.1 XML tool-call template through Hermes path', () {
      const source =
          '<|start_of_role|>assistant<|end_of_role|>'
          '<tool_call>{"name": "search", "arguments": {}}</tool_call>';
      final format = detectChatFormat(source);
      expect(format, equals(ChatFormat.hermes));
    });

    test('keeps Qwen3 Coder XML detection when think tag is present', () {
      const source =
          '<tool_call><function><function=test><parameters><parameter=a>1</parameter></function></tool_call><think>';
      final format = detectChatFormat(source);
      expect(format, equals(ChatFormat.qwen3CoderXml));
    });

    test('detects Qwen4 XML tool instructions', () {
      expect(
        detectChatFormat('<tool_call><function={function-name}><parameter='),
        ChatFormat.qwen3CoderXml,
      );
    });

    test('detects unsloth Ministral 3 reasoning template markers', () {
      const source =
          '[SYSTEM_PROMPT]x[/SYSTEM_PROMPT]'
          '[AVAILABLE_TOOLS][][/AVAILABLE_TOOLS]'
          '[THINK]plan[/THINK]'
          '[TOOL_CALLS]get_weather[ARGS]{"city":"Seoul"}';
      final format = detectChatFormat(source);
      expect(format, equals(ChatFormat.ministral));
    });
  });

  group('ChatFormat detection precedence', () {
    final golden =
        jsonDecode(File(_detectionGoldenPath).readAsStringSync())
            as Map<String, dynamic>;

    test('each trigger alone detects its own format', () {
      for (final MapEntry(key: name, value: trigger)
          in chatFormatTriggers.entries) {
        expect(
          detectChatFormat(trigger.source).name,
          trigger.format.name,
          reason: name,
        );
      }
    });

    test('every detectable format has a trigger', () {
      expect(
        chatFormatTriggers.values.map((trigger) => trigger.format).toSet(),
        ChatFormat.values.toSet().difference(_undetectedFormats)
          ..add(ChatFormat.contentOnly),
      );
    });

    test('trigger pairs keep the pinned winner', () {
      _expectPinned(_detectPairs(), golden['pairs'] as Map<String, dynamic>);
    });

    test('template corpus keeps its pinned formats', () {
      final pinned = golden['templates'] as Map<String, dynamic>;
      _expectPinned({
        for (final path in pinned.keys)
          path: detectChatFormat(File(path).readAsStringSync()).name,
      }, pinned);
    });
  });
}

const String _detectionGoldenPath = 'test/fixtures/chat_format_detection.json';

/// Formats the engine selects itself; no template source detects them.
const Set<ChatFormat> _undetectedFormats = {
  ChatFormat.contentOnly,
  ChatFormat.generic,
  ChatFormat.llama3BuiltinTools,
  ChatFormat.pegSimple,
  ChatFormat.pegNative,
  ChatFormat.pegConstructed,
};

/// Detects every ordered pair of distinct triggers joined by a newline.
Map<String, String> _detectPairs() => {
  for (final first in chatFormatTriggers.keys)
    for (final second in chatFormatTriggers.keys)
      if (first != second)
        '$first+$second': detectChatFormat(
          '${chatFormatTriggers[first]!.source}\n${chatFormatTriggers[second]!.source}',
        ).name,
};

/// Fails with each changed winner and, for a new trigger, the golden lines
/// to add.
void _expectPinned(Map<String, String> actual, Map<String, dynamic> pinned) {
  final changed = [
    for (final MapEntry(:key, :value) in actual.entries)
      if (pinned.containsKey(key) && pinned[key] != value)
        '$key: ${pinned[key]} -> $value',
  ];
  final unpinned = [
    for (final MapEntry(:key, :value) in actual.entries)
      if (!pinned.containsKey(key)) '${jsonEncode(key)}: ${jsonEncode(value)},',
  ];
  final stale = pinned.keys.where((key) => !actual.containsKey(key)).toList();
  expect(
    [...changed, ...unpinned, ...stale],
    isEmpty,
    reason:
        'Changed: $changed\nAdd to $_detectionGoldenPath:\n'
        '${unpinned.join('\n')}\nStale: $stale',
  );
}
