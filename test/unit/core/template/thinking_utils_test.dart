import 'package:llamadart/src/core/models/chat/chat_template_result.dart';
import 'package:llamadart/src/core/template/template_internal_metadata.dart';
import 'package:llamadart/src/core/template/thinking_utils.dart';
import 'package:test/test.dart';

void main() {
  test('extractThinking separates reasoning and content', () {
    final result = extractThinking('<think>Reason</think>Answer');
    expect(result.reasoning, 'Reason');
    expect(result.content, 'Answer');
  });

  test('extractThinking strips multiple think blocks', () {
    final result = extractThinking(
      '<think>first</think>A<think>second</think>B',
    );
    expect(result.content, 'AB');
    expect(result.reasoning, 'first\nsecond');
  });

  test('extractThinking preserves whitespace between stripped blocks', () {
    final result = extractThinking(
      'Hello<think>x</think> world<think>y</think>!',
    );
    expect(result.content, 'Hello world!');
    expect(result.reasoning, 'x\ny');
  });

  test('extractThinking handles pre-opened reasoning', () {
    final result = extractThinking('\nI am thinking\n</think>\nHello!');

    expect(result.content, 'Hello!');
    expect(result.reasoning, 'I am thinking');
  });

  test('extractThinking handles open reasoning without an end tag', () {
    final result = extractThinking('<think>\nStill thinking');

    expect(result.content, '');
    expect(result.reasoning, 'Still thinking');
  });

  test('extractThinking treats forced-open output as reasoning', () {
    final result = extractThinking('Still thinking', thinkingForcedOpen: true);

    expect(result.content, '');
    expect(result.reasoning, 'Still thinking');
  });

  test('extractThinking unescapes reasoning unless told not to', () {
    for (final (text, forced) in const [
      (r'a\nb', true),
      (r'a\rb</think>c', false),
      (r'<think>a\nb', false),
      (r'x</think>y<think>a\nb</think>', false),
      (r'<think>x</think>y<think>a\nb</think>', false),
    ]) {
      final reasoning = extractThinking(
        text,
        thinkingForcedOpen: forced,
      ).reasoning!;
      final literal = extractThinking(
        text,
        thinkingForcedOpen: forced,
        unescape: false,
      ).reasoning!;
      expect(reasoning, isNot(contains('\\')), reason: text);
      expect(literal, contains(r'a\'), reason: text);
      expect(
        literal.replaceAll(r'\n', '\n').replaceAll(r'\r', '\r'),
        reasoning,
      );
    }
  });

  test('isThinkingForcedOpen detects trailing think tag', () {
    expect(isThinkingForcedOpen('<think>\n'), isTrue);
    expect(isThinkingForcedOpen('hello'), isFalse);
  });

  // llama.cpp skips only what C `isspace` accepts.
  test('trimLeftAsciiSpace keeps Unicode whitespace', () {
    expect(trimLeftAsciiSpace(' \t\n\v\f\rx '), 'x ');
    for (final space in const ['\u00a0', '\u3000', '\u2028', '\u0085']) {
      expect(trimLeftAsciiSpace(' ${space}x'), '${space}x');
    }
    expect(trimLeftAsciiSpace(' \n'), '');
  });

  group('extractForcedOpenThoughtVerbatim', () {
    test('splits at the first end tag and keeps both parts as generated', () {
      expect(
        extractForcedOpenThoughtVerbatim(
          r' <think>Plan \n x. </think> A</think>B<think>X</think>C ',
        ),
        (
          reasoning: r'<think>Plan \n x.',
          content: 'A</think>B<think>X</think>C',
        ),
      );
    });

    test('keeps a thought that never ends as reasoning', () {
      expect(extractForcedOpenThoughtVerbatim(r'Plan \n more'), (
        reasoning: r'Plan \n more',
        content: '',
      ));
    });

    test('reports an empty thought as no reasoning', () {
      expect(extractForcedOpenThoughtVerbatim(' </think>Sure'), (
        reasoning: null,
        content: 'Sure',
      ));
      expect(extractForcedOpenThoughtVerbatim(''), (
        reasoning: null,
        content: '',
      ));
    });

    test('uses the given end tag', () {
      expect(extractForcedOpenThoughtVerbatim('Plan[/T]Sure', endTag: '[/T]'), (
        reasoning: 'Plan',
        content: 'Sure',
      ));
    });

    test('keeps the start of an end tag that a finished output ends in', () {
      expect(
        extractForcedOpenThoughtVerbatim('Plan it </thi', isPartial: true),
        (reasoning: 'Plan it', content: ''),
      );
      expect(extractForcedOpenThoughtVerbatim('Plan it </thi'), (
        reasoning: 'Plan it </thi',
        content: '',
      ));
      expect(extractForcedOpenThoughtVerbatim('Plan.</think>Ans </thi'), (
        reasoning: 'Plan.',
        content: 'Ans </thi',
      ));
    });

    test('ends the thought at a content opening that comes first', () {
      const openings = ['<tool_call>'];
      expect(
        extractForcedOpenThoughtVerbatim(
          'Plan <tool_call>x</tool_call></think>A',
          contentOpenings: openings,
        ),
        (reasoning: 'Plan', content: '<tool_call>x</tool_call></think>A'),
      );
      expect(
        extractForcedOpenThoughtVerbatim(
          'Plan</think><tool_call>x</tool_call>',
          contentOpenings: openings,
        ),
        (reasoning: 'Plan', content: '<tool_call>x</tool_call>'),
      );
      expect(
        extractForcedOpenThoughtVerbatim(
          'Plan <tool',
          contentOpenings: openings,
        ),
        (reasoning: 'Plan <tool', content: ''),
      );
      expect(
        extractForcedOpenThoughtVerbatim(
          'Plan <tool',
          contentOpenings: openings,
          isPartial: true,
        ),
        (reasoning: 'Plan', content: ''),
      );
    });
  });

  group('withoutTrailingTagPrefix', () {
    test('drops the longest ending that starts one of the tags', () {
      expect(withoutTrailingTagPrefix('a </thi', ['</think>']), 'a ');
      expect(
        withoutTrailingTagPrefix('a <', ['<tool_call>', '</think>']),
        'a ',
      );
      expect(
        withoutTrailingTagPrefix('a <tool', ['</think>', '<tool_call>']),
        'a ',
      );
      // Both `a` and `aba` start the tag.
      expect(withoutTrailingTagPrefix('x aba', ['abab']), 'x ');
    });

    test('keeps a whole tag and text that ends no tag', () {
      expect(
        withoutTrailingTagPrefix('a </think>', ['</think>']),
        'a </think>',
      );
      expect(withoutTrailingTagPrefix('x < y', ['</think>']), 'x < y');
      expect(withoutTrailingTagPrefix('', ['</think>']), '');
    });
  });

  group('withThoughtOnlyAtReplyStart', () {
    ThinkingExtraction leading(
      String text, {
      bool thinkingForcedOpen = false,
      bool exact = false,
      bool isPartial = false,
      String startTag = '<think>',
      String endTag = '</think>',
    }) => withThoughtOnlyAtReplyStart(
      () => extractThinking(
        text,
        thinkingForcedOpen: thinkingForcedOpen,
        startTag: startTag,
        endTag: endTag,
        isPartial: isPartial,
      ),
      exact: exact,
    );

    test('takes only a thought that starts the text', () {
      for (final (text, content, reasoning) in const [
        ('<think>Plan.</think>Answer.', 'Answer.', 'Plan.'),
        (' \n<think> Plan. </think> A</think>B', 'A</think>B', 'Plan.'),
        (
          '<think>Plan.</think>A<think>X</think>C',
          'A<think>X</think>C',
          'Plan.',
        ),
        ('<think>Plan </thi', '', 'Plan </thi'),
        ('<think></think>A</think>B', 'A</think>B', null),
        ('Plan.</think>Answer.', 'Plan.</think>Answer.', null),
        (
          'Answer <think>X</think> more.',
          'Answer <think>X</think> more.',
          null,
        ),
        ('Answer <think>X', 'Answer <think>X', null),
        ('\u00a0<think>X</think>Y', '<think>X</think>Y', null),
      ]) {
        final result = leading(text);
        expect(result.content, content, reason: text);
        expect(result.reasoning, reasoning, reason: text);
      }
    });

    test('with exact, takes no thought after whitespace and drops a leading '
        'end tag', () {
      for (final (text, content, reasoning) in const [
        (
          '<think>Plan.</think>A<think>X</think>C',
          'A<think>X</think>C',
          'Plan.',
        ),
        ('<think>Plan', '', 'Plan'),
        (' <think>Plan.</think>A', '<think>Plan.</think>A', null),
        ('\n<think>Plan.</think>A', '<think>Plan.</think>A', null),
        ('</think>', '', null),
        ('</think>Answer.', 'Answer.', null),
        ('</think><think>X</think>A', '<think>X</think>A', null),
        (' </think> Answer.', '</think> Answer.', null),
        ('Plan.</think>Answer.', 'Plan.</think>Answer.', null),
        ('Answer <think>X</think>', 'Answer <think>X</think>', null),
      ]) {
        final result = leading(text, exact: true);
        expect(result.content, content, reason: text);
        expect(result.reasoning, reasoning, reason: text);
      }
      expect(
        leading(
          '</think>Plan.</think>A',
          exact: true,
          thinkingForcedOpen: true,
        ),
        leading('</think>Plan.</think>A', thinkingForcedOpen: true),
      );
    });

    test('unescapes the thought and uses the given tags', () {
      final result = leading(
        r'<|inner_prefix|>a\nb<|inner_suffix|>c<|inner_suffix|>',
        startTag: '<|inner_prefix|>',
        endTag: '<|inner_suffix|>',
      );
      expect(result.reasoning, 'a\nb');
      expect(result.content, 'c<|inner_suffix|>');
    });

    test(
      'partial exact thoughts hold a prefix only where a tag can complete',
      () {
        for (final (text, content, reasoning) in const [
          ('<thi', '', null),
          ('</thi', '', null),
          (' <thi', '<thi', null),
          ('<thiX', '<thiX', null),
          ('<think>Plan</thi', '', 'Plan'),
          ('<think>Plan</thiX', '', 'Plan</thiX'),
          ('<think>Plan<thi', '', 'Plan<thi'),
          ('<think>Plan</think>Answer</thi', 'Answer</thi', 'Plan'),
          ('</think>Answer<thi', 'Answer<thi', null),
        ]) {
          expect(leading(text, exact: true, isPartial: true), (
            content: content,
            reasoning: reasoning,
          ), reason: text);
        }
      },
    );

    test(
      'partial legacy parsing still strips both trailing prefixes in order',
      () {
        expect(extractThinking('Answer<thi</thi', isPartial: true), (
          content: 'Answer',
          reasoning: null,
        ));
      },
    );

    test('leaves a forced-open thought and other parses as they were', () {
      expect(
        leading('Plan.</think>A<think>X</think>C', thinkingForcedOpen: true),
        (content: 'AC', reasoning: 'Plan.\nX'),
      );
      expect(extractThinking('Answer <think>X</think> more.'), (
        content: 'Answer  more.',
        reasoning: 'X',
      ));
    });
  });

  group('withForcedThoughtVerbatim', () {
    ThinkingExtraction verbatim(
      String text, {
      bool thinkingForcedOpen = true,
      bool isPartial = false,
      bool trimContent = true,
    }) => withForcedThoughtVerbatim(
      () => extractThinking(
        text,
        thinkingForcedOpen: thinkingForcedOpen,
        trimContent: trimContent,
      ),
      isPartial: isPartial,
    );

    test('ends the thought at the first end tag and keeps it as generated', () {
      for (final (text, content, reasoning) in const [
        ('Plan.</think>Answer.', 'Answer.', 'Plan.'),
        (r'Plan \n x.</think>Answer.', 'Answer.', r'Plan \n x.'),
        ('<think>Plan.</think>Answer.', 'Answer.', '<think>Plan.'),
        (
          'Plan.</think>A</think>B<think>X</think>C',
          'A</think>B<think>X</think>C',
          'Plan.',
        ),
        ('A<think>X</think>B', 'B', 'A<think>X'),
        ('</think>A<think>X</think>B', 'A<think>X</think>B', null),
        ('Plan.</think></think>A', '</think>A', 'Plan.'),
        ('Plan', '', 'Plan'),
        ('', '', null),
      ]) {
        final result = verbatim(text);
        expect(result.content, content, reason: text);
        expect(result.reasoning, reasoning, reason: text);
      }
    });

    test('keeps a trailing end-tag prefix when finished, drops it when '
        'partial', () {
      expect(verbatim('Plan </thi').reasoning, 'Plan </thi');
      expect(verbatim('Plan </thi', isPartial: true).reasoning, 'Plan');
      expect(verbatim('Plan </think', isPartial: true).reasoning, 'Plan');
      expect(verbatim('x <', isPartial: true).reasoning, 'x');
      expect(verbatim('Plan.</think>A </thi', isPartial: true), (
        content: 'A </thi',
        reasoning: 'Plan.',
      ));
    });

    test('keeps the content whitespace unless it is trimmed', () {
      expect(
        verbatim('Plan.</think>\n\nA\n', trimContent: false).content,
        '\n\nA\n',
      );
      expect(verbatim('Plan.</think>\n\nA\n').content, 'A');
    });

    test('applies only to a forced-open thought', () {
      expect(
        verbatim(
          '<think>Plan.</think>A<think>X</think>B',
          thinkingForcedOpen: false,
        ),
        extractThinking('<think>Plan.</think>A<think>X</think>B'),
      );
    });

    test('is scoped to the parse it wraps', () {
      withForcedThoughtVerbatim(() => 0, isPartial: false);
      expect(
        extractThinking('<think>Plan.</think>A', thinkingForcedOpen: true),
        (content: 'A', reasoning: 'Plan.'),
      );
    });
  });

  group('endsUnopenedThought', () {
    test('is true for an end tag before any start tag', () {
      expect(endsUnopenedThought('Plan.</think>Answer.'), isTrue);
      expect(endsUnopenedThought('</think>'), isTrue);
      expect(endsUnopenedThought('A</think>B<think>X</think>C'), isTrue);
      expect(
        endsUnopenedThought(
          'Plan</seed:think>Sunny.',
          startTag: '<seed:think>',
          endTag: '</seed:think>',
        ),
        isTrue,
      );
    });

    test('is false without an end tag or after a start tag', () {
      expect(endsUnopenedThought('Plan. Answer.'), isFalse);
      expect(endsUnopenedThought('Plan </thin'), isFalse);
      expect(endsUnopenedThought('<think>Plan.</think>A</think>'), isFalse);
      expect(endsUnopenedThought('A <think>X</think> B'), isFalse);
      expect(endsUnopenedThought(''), isFalse);
    });
  });

  group('isThinkingForcedClosed', () {
    test('is true for a prompt that ends with an empty thought', () {
      for (final prompt in [
        'assistant\n<think>\n\n</think>\n\n',
        '<｜Assistant｜><think></think>',
        'ai<|START_THINKING|> <|END_THINKING|>',
      ]) {
        expect(
          isThinkingForcedClosed(
            prompt,
            startTag: prompt.contains('START')
                ? '<|START_THINKING|>'
                : '<think>',
            endTag: prompt.contains('START') ? '<|END_THINKING|>' : '</think>',
          ),
          isTrue,
          reason: prompt,
        );
      }
    });

    test('is false without an empty thought at the end', () {
      for (final prompt in [
        'assistant\n',
        'assistant\n<think>\n',
        '<|Bot|></think>',
        '<think>Plan</think>',
        '<think></think>Answer',
      ]) {
        expect(isThinkingForcedClosed(prompt), isFalse, reason: prompt);
      }
    });
  });

  group('withThinkingForcedClosed', () {
    test('marks only the result it is given, and only when closed', () {
      LlamaChatTemplateResult result() =>
          LlamaChatTemplateResult(prompt: 'assistant\n<think></think>\n');
      final marked = withThinkingForcedClosed(result(), closed: true);
      expect(thinkingForcedClosedOf(marked), isTrue);
      expect(
        thinkingForcedClosedOf(
          withThinkingForcedClosed(result(), closed: false),
        ),
        isFalse,
      );
      expect(thinkingForcedClosedOf(result()), isFalse);
    });
  });

  group('withThoughtClosedForThinkingOff', () {
    test('marks only the result it is given, and only when closed', () {
      LlamaChatTemplateResult result() =>
          LlamaChatTemplateResult(prompt: 'assistant\n<think></think>\n');
      final marked = withThoughtClosedForThinkingOff(result(), closed: true);
      expect(thoughtClosedForThinkingOffOf(marked), isTrue);
      expect(thinkingForcedClosedOf(marked), isFalse);
      expect(
        thoughtClosedForThinkingOffOf(
          withThoughtClosedForThinkingOff(result(), closed: false),
        ),
        isFalse,
      );
      expect(thoughtClosedForThinkingOffOf(result()), isFalse);
    });
  });

  group('withThoughtMarksOf', () {
    test('copies framed response metadata', () {
      LlamaChatTemplateResult result() => LlamaChatTemplateResult(prompt: 'p');
      for (final framed in [false, true]) {
        final source = withFramedJsonResponse(result(), framed: framed);
        expect(
          framedJsonResponseOf(withThoughtMarksOf(result(), source)),
          framed,
        );
      }
    });

    test('copies each thought mark of the source', () {
      LlamaChatTemplateResult result() =>
          LlamaChatTemplateResult(prompt: 'assistant\n<think></think>\n');
      for (final templateClosed in const [false, true]) {
        for (final handlerClosed in const [false, true]) {
          final source = withThoughtClosedForThinkingOff(
            withThinkingForcedClosed(result(), closed: templateClosed),
            closed: handlerClosed,
          );
          final copy = withThoughtMarksOf(result(), source);
          final reason = '$templateClosed $handlerClosed';
          expect(thinkingForcedClosedOf(copy), templateClosed, reason: reason);
          expect(
            thoughtClosedForThinkingOffOf(copy),
            handlerClosed,
            reason: reason,
          );
        }
      }
    });
  });

  group('withTemplateOpenedThought', () {
    LlamaChatTemplateResult result(String prompt, {bool forcedOpen = false}) =>
        LlamaChatTemplateResult(
          prompt: prompt,
          format: 0,
          grammar: 'root ::= "x"',
          thinkingForcedOpen: forcedOpen,
        );

    test('forces open a thought that ends the prompt in the start tag', () {
      final opened = withTemplateOpenedThought(
        result('look[THINK]\n'),
        startTag: '[THINK]',
      );
      expect(opened.prompt, 'look[THINK]\n');
      expect(opened.grammar, 'root ::= "x"');
      expect(opened.thinkingForcedOpen, isTrue);
    });

    test('leaves a prompt that does not end in the start tag', () {
      for (final prompt in ['look<think>', 'look[THINK][/THINK]']) {
        expect(
          withTemplateOpenedThought(
            result(prompt),
            startTag: '[THINK]',
          ).thinkingForcedOpen,
          isFalse,
        );
      }
    });

    test('keeps a thought the handler already tracks', () {
      final tracked = result('look', forcedOpen: true);
      expect(withTemplateOpenedThought(tracked, startTag: '<think>'), tracked);
    });
  });

  group('effectiveEnableThinking', () {
    test('a boolean enable_thinking kwarg overrides the flag', () {
      expect(effectiveEnableThinking(false, {'enable_thinking': true}), isTrue);
      expect(
        effectiveEnableThinking(true, {'enable_thinking': false}),
        isFalse,
      );
    });

    test('a boolean thinking kwarg applies without enable_thinking', () {
      expect(effectiveEnableThinking(false, {'thinking': true}), isTrue);
      expect(effectiveEnableThinking(true, {'thinking': false}), isFalse);
      expect(
        effectiveEnableThinking(false, {
          'enable_thinking': 'yes',
          'thinking': true,
        }),
        isTrue,
      );
    });

    test('enable_thinking wins over a conflicting thinking kwarg', () {
      expect(
        effectiveEnableThinking(true, {
          'enable_thinking': false,
          'thinking': true,
        }),
        isFalse,
      );
    });

    test('non-boolean values and absent kwargs keep the flag', () {
      for (final value in <Object?>['true', 'false', 1, 0, null, [], {}]) {
        for (final flag in [true, false]) {
          expect(
            effectiveEnableThinking(flag, {
              'enable_thinking': value,
              'thinking': value,
            }),
            flag,
            reason: '$value',
          );
        }
      }
      expect(effectiveEnableThinking(true, null), isTrue);
      expect(effectiveEnableThinking(false, const {}), isFalse);
    });
  });
}
