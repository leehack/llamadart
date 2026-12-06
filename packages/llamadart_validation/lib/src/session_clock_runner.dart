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

  /// Opens a `TemplateTimeChatSession` on the clock engine.
  ValidationClockSession clockSession(DateTime? templateNow);

  /// Public clock-engine calls made after the first send began that belong
  /// to no request's journal. Read after [closeClockEngine] completes, so a
  /// call made during teardown counts; once closed it reports the last
  /// clock engine's count. K01 instruments only this engine: public calls on
  /// any other engine instance or isolate are outside its accounting.
  int get unattributedClockCalls;

  /// Disposes the clock engine, if open.
  Future<void> closeClockEngine();
}

/// The `TemplateTimeChatSession` operations the pack exercises.
abstract interface class ValidationClockSession {
  DateTime? get templateNow;
  set templateNow(DateTime? value);
  int get historyLength;
  void reset();

  /// Sends [question] and returns the reply with the request's journal, in
  /// call order: each public `chatTemplate` budget render, with its prompt,
  /// and the one public `LlamaEngine.create` call the session delegated to,
  /// as `generation`. Each entry holds its `template_now`. The journal proves
  /// one `create` per turn, not how many times the engine rendered or decoded
  /// inside it. Calls from work the request started belong to it even when
  /// they come after it returned, and a rejected call still counts. Work
  /// started after the first send must stay attributable to a request: a
  /// call it makes from a zone outside every request, such as a callback
  /// registered before the send, is counted as unattributed and fails K01.
  /// [beforeListen] runs after the request is created and before its stream
  /// is listened to; [onContextPreparation] runs once, when the request reads
  /// the context size to budget its prompt.
  Future<({String text, List<Map<String, Object?>> renders})> send(
    String question, {
    required int maxTokens,
    void Function()? beforeListen,
    void Function()? onContextPreparation,
  });
}

final class _PublicClockSession implements ValidationClockSession {
  _PublicClockSession(this._engine, DateTime? templateNow)
    : _session = TemplateTimeChatSession(_engine, templateNow: templateNow);
  final SessionClockLlamaEngine _engine;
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
  Future<({String text, List<Map<String, Object?>> renders})> send(
    String question, {
    required int maxTokens,
    void Function()? beforeListen,
    void Function()? onContextPreparation,
  }) async {
    _engine.beforeContextSize = onContextPreparation;
    try {
      return await _engine.journal.request((renders) async {
        final reply = _session.create(
          [LlamaTextContent(question)],
          params: GenerationParams(
            maxTokens: maxTokens,
            temp: 0,
            seed: 1,
            topK: 1,
            penalty: 1,
          ),
          enableThinking: false,
        );
        beforeListen?.call();
        return (text: (await reply.collect()).text, renders: renders);
      });
    } finally {
      _engine.beforeContextSize = null;
    }
  }
}

mixin _PublicSessionClockValidation implements SessionClockValidationEngine {
  SessionClockLlamaEngine? _clockEngine;
  SessionClockJournal? _clockJournal;

  SessionClockLlamaEngine get _openClockEngine =>
      _clockEngine ?? (throw StateError('Clock engine is not open'));

  @override
  Future<void> openClockEngine(
    String location,
    ValidationProfile profile,
    String template,
  ) async {
    await closeClockEngine();
    final engine = _clockEngine = SessionClockLlamaEngine();
    _clockJournal = engine.journal;
    await engine.setModel(
      LlamaModel(ModelSource.parse(location)),
      params: profile.loadParams.copyWith(chatTemplate: template),
    );
  }

  @override
  ValidationClockSession clockSession(DateTime? templateNow) =>
      _PublicClockSession(_openClockEngine, templateNow);

  @override
  int get unattributedClockCalls =>
      (_clockJournal ?? (throw StateError('Clock engine was never opened')))
          .unattributed;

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
    evidence['unattributed_calls'] = adapter.unattributedClockCalls;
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
    _operationPhase = 'session_clock.turns';
    final session = adapter.clockSession(second);
    var listened = false;
    var changed = false;
    final firstReply = await _checked(
      () => session.send(
        question,
        maxTokens: maxTokens,
        beforeListen: () {
          session.templateNow = first;
          listened = true;
        },
        onContextPreparation: () {
          session.templateNow = second;
          changed = true;
        },
      ),
    );
    evidence['first'] = firstReply.text;
    evidence['first_renders'] = firstReply.renders;
    evidence['changed_before_listen'] = listened;
    evidence['changed_before_generation'] = changed;
    evidence['template_now_after_first'] = session.templateNow
        ?.toIso8601String();
    session.reset();
    evidence['template_now_after_reset'] = session.templateNow
        ?.toIso8601String();
    evidence['history_after_reset'] = session.historyLength;
    final secondReply = await _checked(
      () => session.send(question, maxTokens: maxTokens),
    );
    evidence['second'] = secondReply.text;
    evidence['second_renders'] = secondReply.renders;
    _operationPhase = 'session_clock.wall';
    final before = DateTime.now();
    final wall = await _checked(
      () => adapter.clockSession(null).send(question, maxTokens: maxTokens),
    );
    final after = DateTime.now();
    evidence['wall'] = wall.text;
    evidence['wall_renders'] = wall.renders;
    evidence['wall_candidates'] = {
      for (final time in [before, after]) ...[
        _calendarDate(time),
        _calendarDate(time.toUtc()),
      ],
    }.toList();
  }
}
