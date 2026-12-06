import 'package:llamadart/llamadart.dart';
import 'package:llamadart_server/llamadart_server.dart';
import 'package:test/test.dart';

void main() {
  group('parseChatCompletionRequest', () {
    test('parses a request with explicit sampling overrides', () {
      final request = parseChatCompletionRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'system', 'content': 'You are concise.'},
          <String, dynamic>{'role': 'user', 'content': 'Say hello.'},
        ],
        'max_tokens': 64,
        'temperature': 0.2,
        'top_p': 0.8,
        'frequency_penalty': 0.75,
        'presence_penalty': -0.25,
        'logit_bias': {'97': 12, '12': -2.5},
        'seed': 42,
        'stop': <String>['END'],
        'enable_thinking': true,
        'parallel_tool_calls': true,
      }, configuredModelId: 'llamadart-local');

      expect(request.stream, isFalse);
      expect(request.messages, hasLength(2));
      expect(request.params.maxTokens, 64);
      expect(request.params.temp, 0.2);
      expect(request.params.topP, 0.8);
      expect(request.params.frequencyPenalty, 0.75);
      expect(request.params.presencePenalty, -0.25);
      expect(request.params.logitBias, {97: 12.0, 12: -2.5});
      expect(request.params.penalty, 1.0);
      expect(request.params.seed, 42);
      expect(request.params.stopSequences, <String>['END']);
      expect(request.enableThinking, isTrue);
      expect(request.parallelToolCalls, isTrue);
    });

    test('maps logprobs and top_logprobs to topLogprobs', () {
      Map<String, dynamic> body(Map<String, dynamic> extra) => {
        'model': 'llamadart-local',
        'messages': [
          {'role': 'user', 'content': 'Hello'},
        ],
        ...extra,
      };
      int? topLogprobs(Map<String, dynamic> extra) =>
          parseChatCompletionRequest(
            body(extra),
            configuredModelId: 'llamadart-local',
          ).params.topLogprobs;

      expect(topLogprobs({}), isNull);
      expect(topLogprobs({'logprobs': false}), isNull);
      expect(topLogprobs({'logprobs': true}), 0);
      expect(topLogprobs({'logprobs': true, 'top_logprobs': 5}), 5);
      expect(topLogprobs({'logprobs': true, 'top_logprobs': 20}), 20);
    });

    test('rejects invalid logprobs requests with a 400 response', () {
      for (final extra in <Map<String, dynamic>>[
        {'top_logprobs': 2},
        {'logprobs': false, 'top_logprobs': 2},
        {'logprobs': true, 'top_logprobs': 21},
        {'logprobs': true, 'top_logprobs': -1},
        {'logprobs': 'yes'},
      ]) {
        expect(
          () => parseChatCompletionRequest(<String, dynamic>{
            'model': 'llamadart-local',
            'messages': [
              {'role': 'user', 'content': 'Hello'},
            ],
            ...extra,
          }, configuredModelId: 'llamadart-local'),
          throwsA(
            isA<OpenAiHttpException>().having(
              (error) => error.statusCode,
              'statusCode',
              400,
            ),
          ),
          reason: '$extra',
        );
      }
    });

    test('rejects invalid logit_bias with a 400 response', () {
      for (final bias in [
        false,
        {'10': false},
        {'word': 4},
        {'10': double.negativeInfinity},
        {'+5': 1},
        {' 5': 1},
        {'5 ': 1},
        {'05': 1},
        {'-0': 1},
        {'5.0': 1},
        {'99999999999999999999': 1},
      ]) {
        expect(
          () => parseChatCompletionRequest(<String, dynamic>{
            'model': 'llamadart-local',
            'messages': [
              {'role': 'user', 'content': 'Hello'},
            ],
            'logit_bias': bias,
          }, configuredModelId: 'llamadart-local'),
          throwsA(
            isA<OpenAiHttpException>()
                .having((error) => error.statusCode, 'statusCode', 400)
                .having((error) => error.param, 'param', 'logit_bias'),
          ),
        );
      }
    });

    test('uses the Qwen non-thinking profile by default', () {
      final request = parseChatCompletionRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'Say hello.'},
        ],
      }, configuredModelId: 'llamadart-local');

      expect(request.enableThinking, isFalse);
      expect(request.parallelToolCalls, isFalse);
      expect(request.params.temp, 0.7);
      expect(request.params.topK, 20);
      expect(request.params.topP, 0.8);
      expect(request.params.minP, 0.0);
      expect(request.params.penalty, 1.0);
    });

    test('uses the Qwen thinking profile when enabled', () {
      final request = parseChatCompletionRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'Think carefully.'},
        ],
        'enable_thinking': true,
      }, configuredModelId: 'llamadart-local');

      expect(request.enableThinking, isTrue);
      expect(request.params.temp, 1.0);
      expect(request.params.topK, 20);
      expect(request.params.topP, 0.95);
      expect(request.params.minP, 0.0);
      expect(request.params.penalty, 1.0);
    });

    test('parses llama.cpp thinking budget tokens', () {
      final request = parseChatCompletionRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'Think briefly.'},
        ],
        'enable_thinking': true,
        'thinking_budget_tokens': 128,
      }, configuredModelId: 'llamadart-local');

      expect(request.params.thinkingBudget?.maxTokens, 128);
      expect(request.params.thinkingBudget?.startTag, isNull);
      expect(request.params.thinkingBudget?.endTag, isNull);
    });

    test('accepts a zero thinking budget', () {
      final request = parseChatCompletionRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'Do not think.'},
        ],
        'enable_thinking': true,
        'thinking_budget_tokens': 0,
      }, configuredModelId: 'llamadart-local');

      expect(request.params.thinkingBudget?.maxTokens, 0);
    });

    test('rejects invalid thinking budget requests', () {
      final withoutThinking = <String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'Say hello.'},
        ],
        'thinking_budget_tokens': 64,
      };
      final negative = <String, dynamic>{
        ...withoutThinking,
        'enable_thinking': true,
        'thinking_budget_tokens': -1,
      };
      final overflow = <String, dynamic>{
        ...withoutThinking,
        'enable_thinking': true,
        'thinking_budget_tokens': 2147483648,
      };

      for (final request in <Map<String, dynamic>>[
        withoutThinking,
        negative,
        overflow,
      ]) {
        expect(
          () => parseChatCompletionRequest(
            request,
            configuredModelId: 'llamadart-local',
          ),
          throwsA(
            isA<OpenAiHttpException>().having(
              (OpenAiHttpException error) => error.param,
              'param',
              'thinking_budget_tokens',
            ),
          ),
        );
      }
    });

    test('rejects a non-boolean thinking control', () {
      expect(
        () => parseChatCompletionRequest(<String, dynamic>{
          'model': 'llamadart-local',
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': 'Say hello.'},
          ],
          'enable_thinking': 'false',
        }, configuredModelId: 'llamadart-local'),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.param,
            'param',
            'enable_thinking',
          ),
        ),
      );
    });

    test('parses tools and required tool choice', () {
      final request = parseChatCompletionRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'content': 'What is weather in Seoul?',
          },
        ],
        'tools': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'function',
            'function': <String, dynamic>{
              'name': 'get_weather',
              'description': 'Get weather by city',
              'parameters': <String, dynamic>{
                'type': 'object',
                'properties': <String, dynamic>{
                  'city': <String, dynamic>{'type': 'string'},
                },
                'required': <String>['city'],
              },
            },
          },
        ],
        'tool_choice': 'required',
      }, configuredModelId: 'llamadart-local');

      expect(request.tools, isNotNull);
      expect(request.tools, hasLength(1));
      expect(request.tools!.first.name, 'get_weather');
      expect(request.toolChoice, ToolChoice.required);
    });

    test('honors a named function tool choice', () {
      final request = parseChatCompletionRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'Tell me the time.'},
        ],
        'tools': <Map<String, dynamic>>[
          _toolDefinition('get_weather'),
          _toolDefinition('get_time'),
        ],
        'tool_choice': <String, dynamic>{
          'type': 'function',
          'function': <String, dynamic>{'name': 'get_time'},
        },
      }, configuredModelId: 'llamadart-local');

      expect(request.toolChoice, ToolChoice.required);
      expect(request.tools, hasLength(1));
      expect(request.tools!.single.name, 'get_time');
    });

    test('rejects a named function choice that is not in tools', () {
      expect(
        () => parseChatCompletionRequest(<String, dynamic>{
          'model': 'llamadart-local',
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': 'Tell me the time.'},
          ],
          'tools': <Map<String, dynamic>>[_toolDefinition('get_weather')],
          'tool_choice': <String, dynamic>{
            'type': 'function',
            'function': <String, dynamic>{'name': 'get_time'},
          },
        }, configuredModelId: 'llamadart-local'),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.param,
            'param',
            'tool_choice.function.name',
          ),
        ),
      );
    });

    test('preserves a standard client-managed tool transcript', () {
      final request = parseChatCompletionRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'content': 'What is the weather in Seoul?',
          },
          <String, dynamic>{
            'role': 'assistant',
            'content': null,
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'call_weather_1',
                'type': 'function',
                'function': <String, dynamic>{
                  'name': 'get_weather',
                  'arguments': '{"location":"Seoul"}',
                },
              },
            ],
          },
          <String, dynamic>{
            'role': 'tool',
            'tool_call_id': 'call_weather_1',
            'content': '{"condition":"sunny","temperature_c":23}',
          },
        ],
        'tools': <Map<String, dynamic>>[_toolDefinition('get_weather')],
        'tool_choice': 'none',
      }, configuredModelId: 'llamadart-local');

      final assistant = request.messages[1].toJson();
      final toolCalls = assistant['tool_calls'] as List<dynamic>;
      final toolCall = toolCalls.single as Map<String, dynamic>;
      final function = toolCall['function'] as Map<String, dynamic>;
      final toolResult = request.messages[2].toJson();

      expect(assistant['content'], isNull);
      expect(toolCall['id'], 'call_weather_1');
      expect(function['arguments'], '{"location":"Seoul"}');
      expect(toolResult['tool_call_id'], 'call_weather_1');
      expect(toolResult['name'], 'get_weather');
      expect(toolResult['content'], '{"condition":"sunny","temperature_c":23}');
    });

    group('deferred tools', () {
      Map<String, dynamic> deferred(String name) {
        final tool = _toolDefinition(name);
        (tool['function'] as Map<String, dynamic>)['defer_loading'] = true;
        return tool;
      }

      Map<String, dynamic> requestWith({
        required Object? toolContent,
        List<Map<String, dynamic>>? tools,
      }) => <String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'Buy the blue one'},
          <String, dynamic>{
            'role': 'assistant',
            'content': null,
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'c0',
                'type': 'function',
                'function': <String, dynamic>{
                  'name': 'tool_search',
                  'arguments': '{}',
                },
              },
            ],
          },
          <String, dynamic>{
            'role': 'tool',
            'tool_call_id': 'c0',
            'content': toolContent,
          },
        ],
        'tools':
            tools ??
            <Map<String, dynamic>>[
              _toolDefinition('tool_search'),
              deferred('buy'),
            ],
      };

      Matcher invalid(String param) => throwsA(
        isA<OpenAiHttpException>()
            .having((error) => error.statusCode, 'statusCode', 400)
            .having((error) => error.param, 'param', param),
      );

      test('maps defer_loading and tool_reference parts', () {
        final input = requestWith(
          toolContent: <Map<String, dynamic>>[
            <String, dynamic>{'type': 'tool_reference', 'name': 'buy'},
          ],
        );
        final request = parseChatCompletionRequest(
          input,
          configuredModelId: 'llamadart-local',
        );

        expect(request.tools!.map((tool) => tool.deferLoading), [false, true]);
        expect(
          request.tools!.map((tool) => tool.toJson()).toList(),
          input['tools'],
        );
        final result = request.messages.last.parts
            .whereType<LlamaToolResultContent>()
            .single;
        expect(result.toolReferences, ['buy']);
        expect(result.result, isNull);
        expect(
          request.messages.last.toJson()['content'],
          (input['messages'] as List).last['content'],
        );
      });

      test('maps defer_loading beside type and text before references', () {
        final tool = _toolDefinition('buy')..['defer_loading'] = true;
        final request = parseChatCompletionRequest(
          requestWith(
            toolContent: <Map<String, dynamic>>[
              <String, dynamic>{'type': 'text', 'text': 'Found:'},
              <String, dynamic>{'type': 'tool_reference', 'name': 'buy'},
            ],
            tools: <Map<String, dynamic>>[_toolDefinition('tool_search'), tool],
          ),
          configuredModelId: 'llamadart-local',
        );

        expect(request.tools!.last.deferLoading, isTrue);
        final result = request.messages.last.parts
            .whereType<LlamaToolResultContent>()
            .single;
        expect(result.toolReferences, ['buy']);
        expect(result.content.map((part) => part.toJson()), [
          <String, dynamic>{'type': 'text', 'text': 'Found:'},
        ]);
      });

      test('rejects payloads the API cannot carry', () {
        for (final (tools, content, param) in [
          (
            <Map<String, dynamic>>[
              _toolDefinition('tool_search'),
              deferred('buy')..['function']['defer_loading'] = 'yes',
            ],
            <Map<String, dynamic>>[
              <String, dynamic>{'type': 'tool_reference', 'name': 'buy'},
            ],
            'tools.function.defer_loading',
          ),
          (
            null,
            <Map<String, dynamic>>[
              <String, dynamic>{'type': 'tool_reference'},
            ],
            'messages.content.name',
          ),
          (
            null,
            <Map<String, dynamic>>[
              <String, dynamic>{'type': 'tool_reference', 'name': 'buy'},
              <String, dynamic>{'type': 'text', 'text': 'after'},
            ],
            'messages.content',
          ),
          (
            null,
            <Map<String, dynamic>>[
              <String, dynamic>{
                'type': 'image_url',
                'image_url': <String, dynamic>{'url': 'data:,'},
              },
              <String, dynamic>{'type': 'tool_reference', 'name': 'buy'},
            ],
            'messages.content',
          ),
        ]) {
          expect(
            () => parseChatCompletionRequest(
              requestWith(toolContent: content, tools: tools),
              configuredModelId: 'llamadart-local',
            ),
            invalid(param),
            reason: '$content',
          );
        }
      });

      test('validates each defer_loading before the one in function wins', () {
        const absent = Object();
        List<ToolDefinition>? parse(Object? inFunction, Object? besideType) {
          final tool = _toolDefinition('buy');
          if (!identical(inFunction, absent)) {
            (tool['function'] as Map<String, dynamic>)['defer_loading'] =
                inFunction;
          }
          if (!identical(besideType, absent)) {
            tool['defer_loading'] = besideType;
          }
          return parseChatCompletionRequest(
            requestWith(
              toolContent: 'ok',
              tools: <Map<String, dynamic>>[
                _toolDefinition('tool_search'),
                tool,
              ],
            ),
            configuredModelId: 'llamadart-local',
          ).tools;
        }

        for (final (inFunction, besideType, deferred) in [
          (absent, absent, false),
          (true, absent, true),
          (absent, true, true),
          (false, true, false),
          (true, false, true),
        ]) {
          expect(
            parse(inFunction, besideType)!.last.deferLoading,
            deferred,
            reason: '$inFunction $besideType',
          );
        }
        for (final (inFunction, besideType, param) in [
          (true, 'yes', 'tools.defer_loading'),
          (false, 'yes', 'tools.defer_loading'),
          ('yes', true, 'tools.function.defer_loading'),
          (1, absent, 'tools.function.defer_loading'),
          (null, absent, 'tools.function.defer_loading'),
          (absent, null, 'tools.defer_loading'),
          (true, null, 'tools.defer_loading'),
        ]) {
          expect(
            () => parse(inFunction, besideType),
            invalid(param),
            reason: '$inFunction $besideType',
          );
        }
      });
    });

    test('rejects incomplete or unlinked tool result messages', () {
      final request = <String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'What is the weather?'},
          <String, dynamic>{
            'role': 'assistant',
            'content': null,
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'call_weather_1',
                'type': 'function',
                'function': <String, dynamic>{
                  'name': 'get_weather',
                  'arguments': '{"location":"Seoul"}',
                },
              },
            ],
          },
          <String, dynamic>{
            'role': 'tool',
            'tool_call_id': 'call_missing',
            'content': 'No result',
          },
        ],
      };

      expect(
        () => parseChatCompletionRequest(
          request,
          configuredModelId: 'llamadart-local',
        ),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.param,
            'param',
            'messages.tool_call_id',
          ),
        ),
      );
    });

    test('rejects transcripts with unresolved tool calls', () {
      final request = <String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'What is the weather?'},
          <String, dynamic>{
            'role': 'assistant',
            'content': null,
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'call_weather_1',
                'type': 'function',
                'function': <String, dynamic>{
                  'name': 'get_weather',
                  'arguments': '{"location":"Seoul"}',
                },
              },
              <String, dynamic>{
                'id': 'call_weather_2',
                'type': 'function',
                'function': <String, dynamic>{
                  'name': 'get_weather',
                  'arguments': '{"location":"Tokyo"}',
                },
              },
            ],
          },
          <String, dynamic>{
            'role': 'tool',
            'tool_call_id': 'call_weather_1',
            'content': 'Sunny',
          },
        ],
      };

      expect(
        () => parseChatCompletionRequest(
          request,
          configuredModelId: 'llamadart-local',
        ),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.param,
            'param',
            'messages.tool_call_id',
          ),
        ),
      );
    });

    test('rejects tool call IDs reused after their results', () {
      final request = <String, dynamic>{
        'model': 'llamadart-local',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'user', 'content': 'What is the weather?'},
          <String, dynamic>{
            'role': 'assistant',
            'content': null,
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'call_weather_1',
                'type': 'function',
                'function': <String, dynamic>{
                  'name': 'get_weather',
                  'arguments': '{"location":"Seoul"}',
                },
              },
            ],
          },
          <String, dynamic>{
            'role': 'tool',
            'tool_call_id': 'call_weather_1',
            'content': 'Sunny',
          },
          <String, dynamic>{
            'role': 'assistant',
            'content': null,
            'tool_calls': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'call_weather_1',
                'type': 'function',
                'function': <String, dynamic>{
                  'name': 'get_weather',
                  'arguments': '{"location":"Tokyo"}',
                },
              },
            ],
          },
        ],
      };

      expect(
        () => parseChatCompletionRequest(
          request,
          configuredModelId: 'llamadart-local',
        ),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.param,
            'param',
            'messages.tool_calls.id',
          ),
        ),
      );
    });

    test('rejects assistant tool calls without an ID', () {
      expect(
        () => parseChatCompletionRequest(<String, dynamic>{
          'model': 'llamadart-local',
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{
              'role': 'user',
              'content': 'What is the weather?',
            },
            <String, dynamic>{
              'role': 'assistant',
              'content': null,
              'tool_calls': <Map<String, dynamic>>[
                <String, dynamic>{
                  'type': 'function',
                  'function': <String, dynamic>{
                    'name': 'get_weather',
                    'arguments': '{"location":"Seoul"}',
                  },
                },
              ],
            },
          ],
        }, configuredModelId: 'llamadart-local'),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.param,
            'param',
            'messages.tool_calls.id',
          ),
        ),
      );
    });

    test('throws for n > 1', () {
      expect(
        () => parseChatCompletionRequest(<String, dynamic>{
          'model': 'llamadart-local',
          'messages': <Map<String, dynamic>>[
            <String, dynamic>{'role': 'user', 'content': 'hi'},
          ],
          'n': 2,
        }, configuredModelId: 'llamadart-local'),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.statusCode,
            'statusCode',
            400,
          ),
        ),
      );
    });
  });

  group('parseEmbeddingsRequest', () {
    test('parses single-string input with default encoding format', () {
      final request = parseEmbeddingsRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'input': 'hello world',
      }, configuredModelId: 'llamadart-local');

      expect(request.model, 'llamadart-local');
      expect(request.inputs, <String>['hello world']);
      expect(request.encodingFormat, 'float');
    });

    test('parses array input with explicit float format', () {
      final request = parseEmbeddingsRequest(<String, dynamic>{
        'model': 'llamadart-local',
        'input': <String>['hello', 'world'],
        'encoding_format': 'float',
      }, configuredModelId: 'llamadart-local');

      expect(request.inputs, <String>['hello', 'world']);
      expect(request.encodingFormat, 'float');
    });

    test('throws for unsupported encoding format', () {
      expect(
        () => parseEmbeddingsRequest(<String, dynamic>{
          'model': 'llamadart-local',
          'input': 'hello',
          'encoding_format': 'base64',
        }, configuredModelId: 'llamadart-local'),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.param,
            'param',
            'encoding_format',
          ),
        ),
      );
    });

    test('throws when input is not string or string array', () {
      expect(
        () => parseEmbeddingsRequest(<String, dynamic>{
          'model': 'llamadart-local',
          'input': 123,
        }, configuredModelId: 'llamadart-local'),
        throwsA(
          isA<OpenAiHttpException>().having(
            (OpenAiHttpException error) => error.param,
            'param',
            'input',
          ),
        ),
      );
    });
  });

  group('toOpenAiChatCompletionChunk', () {
    test('includes assistant role on first chunk', () {
      final chunk = LlamaCompletionChunk(
        id: 'chatcmpl-123',
        object: 'chat.completion.chunk',
        created: 123,
        model: 'ignored',
        choices: <LlamaCompletionChunkChoice>[
          LlamaCompletionChunkChoice(
            index: 0,
            delta: LlamaCompletionChunkDelta(content: 'Hello'),
          ),
        ],
      );

      final json = toOpenAiChatCompletionChunk(
        chunk,
        model: 'llamadart-local',
        includeRole: true,
      );

      final choices = json['choices'] as List<dynamic>;
      final choice = choices.first as Map<String, dynamic>;
      final delta = choice['delta'] as Map<String, dynamic>;

      expect(json['model'], 'llamadart-local');
      expect(delta['role'], 'assistant');
      expect(delta['content'], 'Hello');
      expect(choice['finish_reason'], isNull);
    });

    test(
      'defaults content to empty string on first chunk with empty content',
      () {
        final chunk = LlamaCompletionChunk(
          id: 'chatcmpl-123',
          object: 'chat.completion.chunk',
          created: 123,
          model: 'ignored',
          choices: <LlamaCompletionChunkChoice>[
            LlamaCompletionChunkChoice(
              index: 0,
              delta: LlamaCompletionChunkDelta(),
            ),
          ],
        );

        final json = toOpenAiChatCompletionChunk(
          chunk,
          model: 'llamadart-local',
          includeRole: true,
        );

        final choices = json['choices'] as List<dynamic>;
        final choice = choices.first as Map<String, dynamic>;
        final delta = choice['delta'] as Map<String, dynamic>;

        expect(delta['role'], 'assistant');
        expect(delta['content'], '');
      },
    );

    test('includes reasoning_content when thinking delta is present', () {
      final chunk = LlamaCompletionChunk(
        id: 'chatcmpl-456',
        object: 'chat.completion.chunk',
        created: 456,
        model: 'ignored',
        choices: <LlamaCompletionChunkChoice>[
          LlamaCompletionChunkChoice(
            index: 0,
            delta: LlamaCompletionChunkDelta(thinking: 'I should call a tool.'),
          ),
        ],
      );

      final json = toOpenAiChatCompletionChunk(
        chunk,
        model: 'llamadart-local',
        includeRole: false,
      );

      final choices = json['choices'] as List<dynamic>;
      final choice = choices.first as Map<String, dynamic>;
      final delta = choice['delta'] as Map<String, dynamic>;

      expect(delta['reasoning_content'], 'I should call a tool.');
      expect(delta.containsKey('content'), isFalse);
    });
  });

  group('logprobs responses', () {
    final entry = LlamaGeneratedTokenLogprobs(
      sampled: LlamaTokenLogprob(token: 7, bytes: const [72], logprob: -0.5),
      top: [
        LlamaTokenLogprob(token: 8, bytes: const [73], logprob: -1.5),
      ],
    );
    final expected = {
      'content': [
        {
          'token': 'H',
          'id': 7,
          'logprob': -0.5,
          'bytes': [72],
          'top_logprobs': [
            {
              'token': 'I',
              'id': 8,
              'logprob': -1.5,
              'bytes': [73],
            },
          ],
        },
      ],
    };

    LlamaCompletionChunk chunk({List<LlamaGeneratedTokenLogprobs>? logprobs}) =>
        LlamaCompletionChunk(
          id: 'chatcmpl-123',
          object: 'chat.completion.chunk',
          created: 123,
          model: 'ignored',
          choices: [
            LlamaCompletionChunkChoice(
              index: 0,
              delta: LlamaCompletionChunkDelta(content: 'H'),
              logprobs: logprobs,
            ),
          ],
        );

    test('streaming chunks carry the logprobs of their tokens', () {
      final withLogprobs = toOpenAiChatCompletionChunk(
        chunk(logprobs: [entry]),
        model: 'llamadart-local',
        includeRole: false,
      );
      final without = toOpenAiChatCompletionChunk(
        chunk(),
        model: 'llamadart-local',
        includeRole: false,
      );

      expect((withLogprobs['choices'] as List).first['logprobs'], expected);
      expect((without['choices'] as List).first, isNot(contains('logprobs')));
    });

    test('the non-stream response concatenates them', () {
      final accumulator = OpenAiChatCompletionAccumulator()
        ..addChunk(chunk(logprobs: [entry]))
        ..addChunk(chunk(logprobs: [entry]));
      final response = accumulator.toResponseJson(
        id: 'chatcmpl-123',
        created: 123,
        model: 'llamadart-local',
        promptTokens: 1,
        completionTokens: 2,
      );
      final choice = (response['choices'] as List).first as Map;

      expect((choice['logprobs'] as Map)['content'], [
        ...expected['content']!,
        ...expected['content']!,
      ]);
    });

    test('the non-stream response has no logprobs unless requested', () {
      final accumulator = OpenAiChatCompletionAccumulator()..addChunk(chunk());
      final response = accumulator.toResponseJson(
        id: 'chatcmpl-123',
        created: 123,
        model: 'llamadart-local',
        promptTokens: 1,
        completionTokens: 2,
      );

      expect((response['choices'] as List).first, isNot(contains('logprobs')));
    });
  });

  group('OpenAiChatCompletionAccumulator', () {
    test('merges tool call argument fragments', () {
      final accumulator = OpenAiChatCompletionAccumulator();

      accumulator.addChunk(
        LlamaCompletionChunk(
          id: 'chatcmpl-123',
          object: 'chat.completion.chunk',
          created: 123,
          model: 'ignored',
          choices: <LlamaCompletionChunkChoice>[
            LlamaCompletionChunkChoice(
              index: 0,
              delta: LlamaCompletionChunkDelta(
                toolCalls: <LlamaCompletionChunkToolCall>[
                  LlamaCompletionChunkToolCall(
                    index: 0,
                    id: 'call_abc',
                    type: 'function',
                    function: LlamaCompletionChunkFunction(
                      name: 'get_weather',
                      arguments: '{"city":"Se',
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

      accumulator.addChunk(
        LlamaCompletionChunk(
          id: 'chatcmpl-123',
          object: 'chat.completion.chunk',
          created: 123,
          model: 'ignored',
          choices: <LlamaCompletionChunkChoice>[
            LlamaCompletionChunkChoice(
              index: 0,
              delta: LlamaCompletionChunkDelta(
                toolCalls: <LlamaCompletionChunkToolCall>[
                  LlamaCompletionChunkToolCall(
                    index: 0,
                    function: LlamaCompletionChunkFunction(arguments: 'oul"}'),
                  ),
                ],
              ),
              finishReason: 'tool_calls',
            ),
          ],
        ),
      );

      final response = accumulator.toResponseJson(
        id: 'chatcmpl-123',
        created: 123,
        model: 'llamadart-local',
        promptTokens: 10,
        completionTokens: 5,
      );

      final choices = response['choices'] as List<dynamic>;
      final choice = choices.first as Map<String, dynamic>;
      final message = choice['message'] as Map<String, dynamic>;
      final toolCalls = message['tool_calls'] as List<dynamic>;
      final toolCall = toolCalls.first as Map<String, dynamic>;
      final function = toolCall['function'] as Map<String, dynamic>;

      expect(choice['finish_reason'], 'tool_calls');
      expect(function['name'], 'get_weather');
      expect(function['arguments'], '{"city":"Seoul"}');
      expect(message['content'], isNull);
    });

    test('preserves assistant content alongside tool calls', () {
      final accumulator = OpenAiChatCompletionAccumulator();

      accumulator.addChunk(
        LlamaCompletionChunk(
          id: 'chatcmpl-content-and-tool',
          object: 'chat.completion.chunk',
          created: 123,
          model: 'ignored',
          choices: <LlamaCompletionChunkChoice>[
            LlamaCompletionChunkChoice(
              index: 0,
              delta: LlamaCompletionChunkDelta(
                content: 'I will check the weather. ',
                toolCalls: <LlamaCompletionChunkToolCall>[
                  LlamaCompletionChunkToolCall(
                    index: 0,
                    id: 'call_weather_1',
                    type: 'function',
                    function: LlamaCompletionChunkFunction(
                      name: 'get_weather',
                      arguments: '{"location":"Seoul"}',
                    ),
                  ),
                ],
              ),
              finishReason: 'tool_calls',
            ),
          ],
        ),
      );

      final response = accumulator.toResponseJson(
        id: 'chatcmpl-content-and-tool',
        created: 123,
        model: 'llamadart-local',
        promptTokens: 10,
        completionTokens: 5,
      );

      final choice =
          (response['choices'] as List<dynamic>).single as Map<String, dynamic>;
      final message = choice['message'] as Map<String, dynamic>;

      expect(choice['finish_reason'], 'tool_calls');
      expect(message['content'], 'I will check the weather. ');
      expect(message['tool_calls'], isNotEmpty);
    });

    test('preserves reasoning_content in non-stream response payload', () {
      final accumulator = OpenAiChatCompletionAccumulator();

      accumulator.addChunk(
        LlamaCompletionChunk(
          id: 'chatcmpl-789',
          object: 'chat.completion.chunk',
          created: 789,
          model: 'ignored',
          choices: <LlamaCompletionChunkChoice>[
            LlamaCompletionChunkChoice(
              index: 0,
              delta: LlamaCompletionChunkDelta(
                thinking: 'Reasoning step.',
                content: 'Final answer.',
              ),
              finishReason: 'stop',
            ),
          ],
        ),
      );

      final response = accumulator.toResponseJson(
        id: 'chatcmpl-789',
        created: 789,
        model: 'llamadart-local',
        promptTokens: 4,
        completionTokens: 3,
      );

      final choices = response['choices'] as List<dynamic>;
      final choice = choices.first as Map<String, dynamic>;
      final message = choice['message'] as Map<String, dynamic>;

      expect(message['content'], 'Final answer.');
      expect(message['reasoning_content'], 'Reasoning step.');
    });

    test('does not infer tool calls from content-only text', () {
      final accumulator = OpenAiChatCompletionAccumulator();

      accumulator.addChunk(
        LlamaCompletionChunk(
          id: 'chatcmpl-101',
          object: 'chat.completion.chunk',
          created: 101,
          model: 'ignored',
          choices: <LlamaCompletionChunkChoice>[
            LlamaCompletionChunkChoice(
              index: 0,
              delta: LlamaCompletionChunkDelta(
                content:
                    "```tool_code\nget_weather(city='Seoul', unit='celsius')\n```",
              ),
              finishReason: 'stop',
            ),
          ],
        ),
      );

      final response = accumulator.toResponseJson(
        id: 'chatcmpl-101',
        created: 101,
        model: 'llamadart-local',
        promptTokens: 10,
        completionTokens: 5,
      );

      final choice =
          (response['choices'] as List<dynamic>).first as Map<String, dynamic>;
      final message = choice['message'] as Map<String, dynamic>;

      expect(choice['finish_reason'], 'stop');
      expect(message.containsKey('tool_calls'), isFalse);
      expect(
        message['content'],
        "```tool_code\nget_weather(city='Seoul', unit='celsius')\n```",
      );
    });
  });

  group('SSE helpers', () {
    test('encodes data and done markers', () {
      expect(encodeSseData(<String, dynamic>{'x': 1}), 'data: {"x":1}\n\n');
      expect(encodeSseDone(), 'data: [DONE]\n\n');
    });
  });
}

Map<String, dynamic> _toolDefinition(String name) {
  return <String, dynamic>{
    'type': 'function',
    'function': <String, dynamic>{
      'name': name,
      'description': 'Test tool $name.',
      'parameters': <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'location': <String, dynamic>{'type': 'string'},
        },
      },
    },
  };
}
