import 'dart:async';

import 'package:llamadart/llamadart.dart';

/// Records the template renders of each chat-session request, in call order,
/// as the K01 journal entries `validSessionClockCaseEvidence`
/// checks.
final class SessionClockJournal {
  /// Runs [send] as one request whose journal is the list it receives. The
  /// journal follows [send]'s asynchronous context, so work it started that
  /// renders only after the next request opened still lands here; calls
  /// made outside every request are not recorded.
  Future<R> request<R>(
    Future<R> Function(List<Map<String, Object?>> renders) send,
  ) {
    final renders = <Map<String, Object?>>[];
    return runZoned(() => send(renders), zoneValues: {this: renders});
  }

  List<Map<String, Object?>>? get _renders =>
      Zone.current[this] as List<Map<String, Object?>>?;

  /// Runs a budget [render] at [now] and records its [prompt] in the journal
  /// of the request that started it. The entry is reserved before the render
  /// awaits, so a render that settles after the next request opened cannot
  /// land in that request's journal; until it settles, it has no prompt.
  Future<T> budget<T>(
    DateTime? now,
    Future<T> Function() render,
    String Function(T result) prompt,
  ) async {
    final entry = <String, Object?>{
      'kind': 'budget',
      'template_now': now?.toIso8601String(),
    };
    _renders?.add(entry);
    final result = await render();
    entry['prompt'] = prompt(result);
    return result;
  }

  /// Records a public `create` call at [now].
  void generation(DateTime? now) => _renders?.add({
    'kind': 'generation',
    'template_now': now?.toIso8601String(),
  });
}

/// Records the template renders of a chat session's requests and runs a
/// one-shot hook at the context-size read that starts context preparation.
final class SessionClockLlamaEngine extends LlamaEngine {
  SessionClockLlamaEngine([LlamaBackend? backend])
    : super(backend ?? LlamaBackend());

  void Function()? beforeContextSize;
  final journal = SessionClockJournal();

  @override
  Future<int> getContextSize() {
    final hook = beforeContextSize;
    beforeContextSize = null;
    hook?.call();
    return super.getContextSize();
  }

  @override
  Future<LlamaChatTemplateResult> chatTemplate(
    List<LlamaChatMessage> messages, {
    bool addAssistant = true,
    Map<String, dynamic>? jsonSchema,
    List<ToolDefinition>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? customTemplate,
    String? sourceLangCode,
    String? targetLangCode,
    bool includeTokenCount = true,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    return journal.budget(templateNow, () {
      _rejectDeprecated(jsonSchema, sourceLangCode, targetLangCode);
      return super.chatTemplate(
        messages,
        addAssistant: addAssistant,
        tools: tools,
        toolChoice: toolChoice,
        parallelToolCalls: parallelToolCalls,
        enableThinking: enableThinking,
        responseFormat: responseFormat,
        customTemplate: customTemplate,
        includeTokenCount: includeTokenCount,
        chatTemplateKwargs: chatTemplateKwargs,
        templateNow: templateNow,
      );
    }, (result) => result.prompt);
  }

  @override
  Stream<LlamaCompletionChunk> create(
    List<LlamaChatMessage> messages, {
    GenerationParams? params,
    List<ToolDefinition>? tools,
    ToolChoice? toolChoice,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? responseFormat,
    String? sourceLangCode,
    String? targetLangCode,
    Map<String, dynamic>? chatTemplateKwargs,
    DateTime? templateNow,
  }) {
    journal.generation(templateNow);
    _rejectDeprecated(null, sourceLangCode, targetLangCode);
    return super.create(
      messages,
      params: params,
      tools: tools,
      toolChoice: toolChoice,
      parallelToolCalls: parallelToolCalls,
      enableThinking: enableThinking,
      responseFormat: responseFormat,
      chatTemplateKwargs: chatTemplateKwargs,
      templateNow: templateNow,
    );
  }

  /// Runs after the call is recorded: a rejected call still crossed the
  /// public boundary, so it stays in the journal as a promptless budget or an
  /// extra generation.
  static void _rejectDeprecated(
    Object? jsonSchema,
    Object? source,
    Object? target,
  ) {
    if (jsonSchema != null || source != null || target != null) {
      throw ArgumentError('The clock engine takes no deprecated arguments');
    }
  }
}
