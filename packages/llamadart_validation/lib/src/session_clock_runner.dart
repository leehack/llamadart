part of 'runner.dart';

/// Optional public template-clock API boundary for the session-clock pack.
/// The pack loads the model again with its locked template in a separate
/// engine, so the profile's other chat cases keep the model's own template.
abstract interface class SessionClockValidationEngine {
  /// Loads [location] with the profile's parameters and [template].
  Future<void> openClockEngine(
    String location,
    ValidationProfile profile,
    String template,
  );

  /// Renders [question] with the clock engine's template at [templateNow].
  Future<String> renderClockPrompt(String question, DateTime templateNow);

  /// Opens a `TemplateTimeChatSession` on the clock engine.
  ValidationClockSession clockSession(DateTime? templateNow);

  /// Disposes the clock engine, if open.
  Future<void> closeClockEngine();
}

/// The `TemplateTimeChatSession` operations the pack exercises.
abstract interface class ValidationClockSession {
  DateTime? get templateNow;
  set templateNow(DateTime? value);
  int get historyLength;
  void reset();

  /// Sends [question] and returns the reply; [onContextPreparation] runs
  /// once, when the request reads the context size to budget its prompt:
  /// after it captured its clock and before any template render.
  Future<String> send(
    String question, {
    required int maxTokens,
    void Function()? onContextPreparation,
  });
}

/// Runs a one-shot hook at the context-size read that starts a chat
/// session's context preparation.
final class _ClockLlamaEngine extends LlamaEngine {
  _ClockLlamaEngine() : super(LlamaBackend());

  void Function()? beforeContextSize;

  @override
  Future<int> getContextSize() {
    final hook = beforeContextSize;
    beforeContextSize = null;
    hook?.call();
    return super.getContextSize();
  }
}

final class _PublicClockSession implements ValidationClockSession {
  _PublicClockSession(this._engine, DateTime? templateNow)
    : _session = TemplateTimeChatSession(_engine, templateNow: templateNow);
  final _ClockLlamaEngine _engine;
  final TemplateTimeChatSession _session;
  @override
  DateTime? get templateNow => _session.templateNow;
  @override
  set templateNow(DateTime? value) => _session.templateNow = value;
  @override
  int get historyLength => _session.history.length;
  @override
  void reset() => _session.reset();

  @override
  Future<String> send(
    String question, {
    required int maxTokens,
    void Function()? onContextPreparation,
  }) async {
    _engine.beforeContextSize = onContextPreparation;
    try {
      return (await _session
              .create(
                [LlamaTextContent(question)],
                params: GenerationParams(
                  maxTokens: maxTokens,
                  temp: 0,
                  seed: 1,
                  topK: 1,
                  penalty: 1,
                ),
                enableThinking: false,
              )
              .collect())
          .text;
    } finally {
      _engine.beforeContextSize = null;
    }
  }
}

mixin _PublicSessionClockValidation implements SessionClockValidationEngine {
  _ClockLlamaEngine? _clockEngine;

  _ClockLlamaEngine get _openClockEngine =>
      _clockEngine ?? (throw StateError('Clock engine is not open'));

  @override
  Future<void> openClockEngine(
    String location,
    ValidationProfile profile,
    String template,
  ) async {
    await closeClockEngine();
    final engine = _clockEngine = _ClockLlamaEngine();
    await engine.setModel(
      LlamaModel(ModelSource.parse(location)),
      params: profile.loadParams.copyWith(chatTemplate: template),
    );
  }

  @override
  Future<String> renderClockPrompt(
    String question,
    DateTime templateNow,
  ) async => (await _openClockEngine.chatTemplate([
    LlamaChatMessage.fromText(role: LlamaChatRole.user, text: question),
  ], templateNow: templateNow)).prompt;

  @override
  ValidationClockSession clockSession(DateTime? templateNow) =>
      _PublicClockSession(_openClockEngine, templateNow);

  @override
  Future<void> closeClockEngine() async {
    final engine = _clockEngine;
    _clockEngine = null;
    await engine?.dispose();
  }
}

String _calendarDate(DateTime time) => time.toIso8601String().substring(0, 10);

extension _SessionClockValidation on ValidationRunner {
  Future<Map<String, dynamic>> _sessionClockCase(
    String id,
    String location,
  ) async {
    if (engine is! SessionClockValidationEngine) {
      return {
        'status': 'NOT_RUN',
        'reason': 'session_clock_adapter_unavailable',
      };
    }
    final adapter = engine as SessionClockValidationEngine;
    final diagnostics = await _checked(engine.diagnostics);
    final evidence = <String, dynamic>{
      'diagnostics': diagnostics,
      'web': engine.isWeb,
    };
    _partialCaseEvidence = evidence;
    if (!expectedSessionClockProfile(
      profile,
      web: engine.isWeb,
      diagnostics: diagnostics,
    )) {
      return {
        ...evidence,
        'status': 'NOT_RUN',
        'reason': 'session_clock_profile_or_host_unqualified',
      };
    }
    final fixture = profile.fixtures['session_clock'] as Map;
    _operationPhase = 'session_clock.load';
    try {
      await _checked(
        () => adapter.openClockEngine(
          location,
          profile,
          fixture['template'] as String,
        ),
      );
      await _clockTurns(evidence, adapter, fixture);
    } finally {
      await adapter.closeClockEngine();
    }
    return {
      ...evidence,
      'status':
          validSessionClockCaseEvidence(
            id,
            evidence,
            profile,
            web: engine.isWeb,
            diagnostics: diagnostics,
          )
          ? 'PASS'
          : 'FAIL',
    };
  }

  Future<void> _clockTurns(
    Map<String, dynamic> evidence,
    SessionClockValidationEngine adapter,
    Map fixture,
  ) async {
    final question = fixture['question'] as String;
    final maxTokens = fixture['max_tokens'] as int;
    final first = DateTime.parse(fixture['first_now'] as String);
    final second = DateTime.parse(fixture['second_now'] as String);
    _operationPhase = 'session_clock.render';
    evidence['rendered_first'] = await _checked(
      () => adapter.renderClockPrompt(question, first),
    );
    evidence['rendered_second'] = await _checked(
      () => adapter.renderClockPrompt(question, second),
    );
    _operationPhase = 'session_clock.turns';
    final session = adapter.clockSession(first);
    var changed = false;
    evidence['first'] = await _checked(
      () => session.send(
        question,
        maxTokens: maxTokens,
        onContextPreparation: () {
          session.templateNow = second;
          changed = true;
        },
      ),
    );
    evidence['changed_before_generation'] = changed;
    evidence['template_now_after_first'] = session.templateNow
        ?.toIso8601String();
    session.reset();
    evidence['template_now_after_reset'] = session.templateNow
        ?.toIso8601String();
    evidence['history_after_reset'] = session.historyLength;
    evidence['second'] = await _checked(
      () => session.send(question, maxTokens: maxTokens),
    );
    _operationPhase = 'session_clock.wall';
    final before = DateTime.now();
    final wall = await _checked(
      () => adapter.clockSession(null).send(question, maxTokens: maxTokens),
    );
    final after = DateTime.now();
    evidence['wall'] = wall;
    evidence['wall_candidates'] = {
      for (final time in [before, after]) ...[
        _calendarDate(time),
        _calendarDate(time.toUtc()),
      ],
    }.toList();
  }
}
