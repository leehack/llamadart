import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/session_clock_evidence.dart';
import 'package:llamadart_validation/src/session_clock_journal.dart';
import 'package:test/test.dart';

import 'state_pack_test.dart' show UnsupportedBackend;
import 'validation_test.dart' as harness;

const cpuDiagnostics = {
  'backend_name': 'CPU',
  'context_size': 1024,
  'reported_gpu_layers': 0,
};

ValidationProfile profile([String id = 'clock-gguf-cpu']) =>
    ValidationProfile.fromJson(
      jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
          as Map<String, dynamic>,
    );

String _date(DateTime time) => time.toIso8601String().substring(0, 10);

String _prompt(DateTime time) =>
    "<|im_start|>system\nToday's date is ${_date(time)}.";

/// A session that answers with the date its template rendered; [fault]
/// breaks one template-clock contract.
class ClockSession implements ValidationClockSession {
  ClockSession(this.templateNow, this.fault, this.engine)
    : handoff = handoffModes.contains(fault) ? Handoff(fault!) : null;
  final Handoff? handoff;
  @override
  DateTime? templateNow;
  final String? fault;
  final ClockEngine engine;
  var turns = 0;
  @override
  int get historyLength => turns * 2;
  @override
  void reset() {
    if (fault != 'history_retained') turns = 0;
    if (fault == 'reset_clears_clock') templateNow = null;
  }

  @override
  Future<({String text, List<Map<String, Object?>> renders})> send(
    String question, {
    required int maxTokens,
    void Function()? beforeListen,
    void Function()? onContextPreparation,
  }) => engine.journal.request((renders) async {
    final journal = engine.journal;
    final late = engine.lateBudget;
    final deferred = engine.deferredContextSize;
    if (late != null || deferred != null) {
      engine.lateBudget = engine.deferredContextSize = null;
      late?.complete(_prompt(templateNow!));
      deferred?.complete();
      await Future<void>.delayed(Duration.zero);
    }
    final queued = engine.queuedJob;
    engine.queuedJob = null;
    await queued?.call();
    final early = templateNow;
    beforeListen?.call();
    final captured = fault == 'early_capture' ? early : templateNow;
    final wall = DateTime.now();
    if (fault != 'no_change') onContextPreparation?.call();
    DateTime? render(String leak) => fault == leak ? templateNow : captured;
    final budget = render('budget_live');
    final generation = render('leak');
    await journal.budget<String>(
      budget,
      () async => _prompt(budget ?? wall),
      (p) => p,
    );
    journal.generation(generation);
    final handoff = this.handoff;
    if (handoff != null && engine.clockRequests == 0) {
      await handoff.submit(() async {
        await journal.budget<String>(
          templateNow,
          () async => _prompt(templateNow!),
          (p) => p,
        );
        journal.generation(templateNow);
      });
    }
    if (fault == 'queued_budget' && engine.clockRequests == 0) {
      // Work turn one queues, as an `onMessageAdded` callback can, for the
      // session's next request to run.
      engine.queuedJob = () => journal.budget<String>(
        templateNow,
        () async => '${_prompt(templateNow!)} QUEUED-BY-TURN-ONE',
        (p) => p,
      );
    }
    if (closeCallbackModes.contains(fault) && engine.clockRequests == 0) {
      // A callback turn one submits that calls the engine from outside
      // every request when it completes.
      final now = templateNow;
      engine.callback = () => Zone.root.run(() => journal.generation(now));
    }
    if (fault == 'callback_before_snapshot' && engine.clockRequests == 2) {
      engine.callback!();
    }
    if (fault == 'late_budget' && engine.clockRequests == 0) {
      // A budget started after decoding that settles only once the next
      // request has opened its journal.
      final pending = engine.lateBudget = Completer<String>();
      unawaited(
        journal.budget<String>(templateNow, () => pending.future, (p) => p),
      );
    }
    if (fault == 'abandoned_budget' && engine.clockRequests == 0) {
      unawaited(
        journal.budget<String>(
          templateNow,
          () => Completer<String>().future,
          (p) => p,
        ),
      );
    }
    if (fault == 'deferred_budget' && engine.clockRequests == 0) {
      // Work this request starts before it finishes, held at a context-size
      // read until the next request has opened, then budgets.
      final contextSize = engine.deferredContextSize = Completer<void>();
      unawaited(() async {
        await contextSize.future;
        await journal.budget<String>(
          templateNow,
          () async => _prompt(templateNow!),
          (p) => p,
        );
      }());
    }
    turns++;
    engine.clockRequests++;
    return (
      text: _date(generation ?? wall),
      renders: fault == 'generation_first'
          ? renders.reversed.toList()
          : renders,
    );
  });
}

const closeCallbackModes = {
  'callback_before_snapshot',
  'callback_during_close',
};

const handoffModes = {'pre_stream', 'pre_timer', 'pre_port', 'root_zone'};

/// Runs work a request submits on a callback registered before the request,
/// in the registering zone, as a stream listener, a periodic timer, a
/// receive-port listener or an explicit root-zone run does.
final class Handoff {
  Handoff(this.mode) {
    switch (mode) {
      case 'pre_stream':
        _jobs.stream.listen((job) => _done.complete(job()));
      case 'pre_timer':
        Timer.periodic(const Duration(milliseconds: 1), (timer) {
          final job = _queued;
          if (job == null) return;
          timer.cancel();
          _done.complete(job());
        });
      case 'pre_port':
        final port = _port = ReceivePort();
        port.listen((_) {
          port.close();
          _done.complete(_queued!());
        });
    }
  }

  final String mode;
  final _jobs = StreamController<Future<void> Function()>();
  final _done = Completer<void>();
  Future<void> Function()? _queued;
  ReceivePort? _port;

  Future<void> submit(Future<void> Function() job) async {
    switch (mode) {
      case 'pre_stream':
        _jobs.add(job);
      case 'pre_timer':
        _queued = job;
      case 'pre_port':
        _queued = job;
        _port!.sendPort.send(null);
      case 'root_zone':
        _done.complete(Zone.root.run(job));
    }
    await _done.future;
  }
}

class ClockEngine extends harness.FakeEngine
    implements SessionClockValidationEngine {
  ClockEngine() {
    backendName = 'CPU';
  }

  String? fault;
  final journal = SessionClockJournal();
  Completer<String>? lateBudget;
  Completer<void>? deferredContextSize;
  Future<void> Function()? queuedJob;
  void Function()? callback;
  var clockRequests = 0;
  String? openedLocation;
  String? openedTemplate;
  var closed = 0;

  @override
  Future<Map<String, dynamic>> diagnostics() async => {...cpuDiagnostics};

  @override
  Future<void> openClockEngine(
    String location,
    ValidationProfile profile,
    String template,
  ) async {
    openedLocation = location;
    openedTemplate = template;
  }

  @override
  Future<void> closeClockEngine() async {
    if (fault == 'callback_during_close') callback!();
    closed++;
  }

  @override
  int get unattributedClockCalls => journal.unattributed;

  @override
  ValidationClockSession clockSession(DateTime? templateNow) =>
      ClockSession(templateNow, fault, this);
}

Future<List<Map<String, dynamic>>> runClock({
  String? fault,
  bool adapter = true,
  ClockEngine? clock,
}) async {
  final engine = (clock ?? ClockEngine())..fault = fault;
  final events = <Map<String, dynamic>>[];
  await ValidationRunner(
    profile: profile(),
    engine: adapter ? engine : harness.FakeEngine(),
    emit: (event) async => events.add(event),
  ).run(
    'model.gguf',
    runId: 'clock-test',
    environment: {
      'source_commit': 'a' * 40,
      'source_dirty': false,
      'hook_sha256': 'b' * 64,
      'native_tag': 'v0.7.0-2',
    },
  );
  return events;
}

Map<String, dynamic> record(List<Map<String, dynamic>> events) =>
    events.firstWhere(
      (e) => e['case_id'] == 'K01.template_clock' && e['type'] == 'case',
    );
ValidationReport report(List<Map<String, dynamic>> events) =>
    ValidationReport.parse(events.map(jsonEncode).join('\n'));

void main() {
  test('catalog 24 selects K01 only for the clock profile', () {
    final selected = profile();
    expect(selected.caseIds, contains('K01.template_clock'));
    expect(() => selected.catalogForVersion(23), throwsFormatException);
    final chat = profile('chat-gguf-cpu');
    expect(chat.caseIds, isNot(contains('K01.template_clock')));
    for (var version = 1; version <= 23; version++) {
      expect(
        chat.catalogForVersion(version)['features'],
        isNot(contains('session_clock')),
      );
    }
  });

  test('K01 loads the locked template only in its own engine', () async {
    final selected = profile();
    final template =
        (selected.fixtures['session_clock'] as Map)['template'] as String;
    expect(template, contains("strftime_now('%Y-%m-%d')"));
    expect(selected.loadParams.chatTemplate, isNull);
    final clock = ClockEngine();
    await runClock(clock: clock);
    expect(clock.openedLocation, 'model.gguf');
    expect(clock.openedTemplate, template);
    expect(clock.closed, 1);
  });

  test('a profile cannot override the shared clock fixture', () {
    final data = profile().toJson();
    (data['fixtures'] as Map)['session_clock'] = {'question': 'other'};
    expect(() => ValidationProfile.fromJson(data), throwsFormatException);
  });

  test('a complete proof passes and the importer rechecks it', () async {
    final events = await runClock();
    expect(
      record(events)['status'],
      'PASS',
      reason: jsonEncode(record(events)),
    );
    expect(report(events).problems, isEmpty);
  });

  test('each broken template-clock contract fails K01', () async {
    for (final fault in [
      'leak',
      'no_change',
      'history_retained',
      'reset_clears_clock',
      'budget_live',
      'early_capture',
      'generation_first',
    ]) {
      final events = await runClock(fault: fault);
      expect(record(events)['status'], 'FAIL', reason: fault);
      expect(report(events).qualified, false, reason: fault);
    }
  });

  test('a budget that settles after the next request opened stays in its own '
      'request', () async {
    final events = await runClock(fault: 'late_budget');
    final first = record(events)['first_renders'] as List;
    expect(first.map((r) => r['kind']), ['budget', 'generation', 'budget']);
    expect(first.last['template_now'], '2026-07-04T12:00:00.000Z');
    expect(first.last['prompt'], contains('2026-07-04'));
    expect((record(events)['second_renders'] as List).map((r) => r['kind']), [
      'budget',
      'generation',
    ]);
    expect(record(events)['status'], 'FAIL');
    expect(report(events).qualified, false);
  });

  test('a budget whose render never settles stays in its request', () async {
    final events = await runClock(fault: 'abandoned_budget');
    final first = record(events)['first_renders'] as List;
    expect(first.map((r) => r['kind']), ['budget', 'generation', 'budget']);
    expect(first.last.containsKey('prompt'), false);
    expect(record(events)['status'], 'FAIL');
    expect(report(events).qualified, false);
  });

  test(
    'work a request starts before it finishes budgets in that request',
    () async {
      final events = await runClock(fault: 'deferred_budget');
      final first = record(events)['first_renders'] as List;
      expect(first.map((r) => r['kind']), ['budget', 'generation', 'budget']);
      expect(first.last['prompt'], contains('2026-07-04'));
      expect((record(events)['second_renders'] as List).map((r) => r['kind']), [
        'budget',
        'generation',
      ]);
      expect(record(events)['status'], 'FAIL');
      expect(report(events).qualified, false);
    },
  );

  test('a caught rejected public call stays in its request', () async {
    final now = DateTime.utc(2024, 2, 29, 12);
    final engine = SessionClockLlamaEngine(UnsupportedBackend());
    final messages = [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'date?'),
    ];
    final renders = await engine.journal.request((renders) async {
      await expectLater(
        Future(
          () => engine.chatTemplate(
            messages,
            sourceLangCode: 'en',
            templateNow: now,
          ),
        ),
        throwsArgumentError,
      );
      expect(
        () => engine.create(messages, targetLangCode: 'en', templateNow: now),
        throwsArgumentError,
      );
      engine.create(messages, templateNow: now);
      return renders;
    });
    expect(renders, [
      {'kind': 'budget', 'template_now': '2024-02-29T12:00:00.000Z'},
      for (var i = 0; i < 2; i++)
        {'kind': 'generation', 'template_now': '2024-02-29T12:00:00.000Z'},
    ]);
    await engine.dispose();
  });

  test('importer rejects a turn with a rejected budget or create', () async {
    final complete = jsonEncode(await runClock());
    for (final (name, extra) in [
      (
        'budget',
        {'kind': 'budget', 'template_now': '2024-02-29T12:00:00.000Z'},
      ),
      (
        'generation',
        {'kind': 'generation', 'template_now': '2024-02-29T12:00:00.000Z'},
      ),
    ]) {
      final events = (jsonDecode(complete) as List)
          .cast<Map<String, dynamic>>();
      final renders = record(events)['first_renders'] as List;
      renders.insert(name == 'budget' ? 0 : renders.length, extra);
      expect(
        report(events).problems,
        contains('Invalid catalog 24 case evidence: K01.template_clock'),
        reason: name,
      );
    }
  });

  for (final mode in handoffModes) {
    test('work handed to a $mode callback registered before send fails '
        'K01', () async {
      final events = await runClock(fault: mode);
      expect(record(events)['status'], 'FAIL');
      expect(report(events).qualified, false);
      expect((record(events)['first_renders'] as List).map((r) => r['kind']), [
        'budget',
        'generation',
      ]);
      expect(record(events)['unattributed_calls'], 2);
    });
  }

  test('a budget turn one queues for turn two fails K01', () async {
    final events = await runClock(fault: 'queued_budget');
    final second = record(events)['second_renders'] as List;
    expect(second.map((r) => r['kind']), ['budget', 'budget', 'generation']);
    expect(second.first['prompt'], contains('QUEUED-BY-TURN-ONE'));
    expect(record(events)['unattributed_calls'], 0);
    expect(record(events)['status'], 'FAIL');
    expect(report(events).qualified, false);
  });

  test('importer rejects a turn with more than one budget', () async {
    final complete = jsonEncode(await runClock());
    for (final turn in ['first_renders', 'second_renders', 'wall_renders']) {
      final events = (jsonDecode(complete) as List)
          .cast<Map<String, dynamic>>();
      final renders = record(events)[turn] as List;
      renders.insert(0, {...renders.first as Map});
      expect(
        report(events).problems,
        contains('Invalid catalog 24 case evidence: K01.template_clock'),
        reason: turn,
      );
    }
  });

  for (final mode in closeCallbackModes) {
    test('a turn-one callback completing via $mode fails K01', () async {
      final clock = ClockEngine();
      final events = await runClock(fault: mode, clock: clock);
      expect(clock.closed, 1);
      expect(clock.journal.unattributed, 1);
      expect(record(events)['unattributed_calls'], 1);
      expect(record(events)['status'], 'FAIL');
      expect(report(events).qualified, false);
    });
  }

  test('journal counts calls outside every request only after the first '
      'request opened', () async {
    final journal = SessionClockJournal();
    final now = DateTime.utc(2024, 2, 29, 12);
    await journal.budget<String>(now, () async => 'before', (p) => p);
    journal.generation(now);
    expect(journal.unattributed, 0);
    final renders = await journal.request((renders) async {
      await Zone.root.run(
        () => journal.budget<String>(now, () async => 'outside', (p) => p),
      );
      Zone.root.run(() => journal.generation(now));
      journal.generation(now);
      return renders;
    });
    expect(renders.map((r) => r['kind']), ['generation']);
    expect(journal.unattributed, 2);
  });

  test('importer rejects unattributed or unrecorded public calls', () async {
    final complete = jsonEncode(await runClock());
    for (final (name, edit) in <(String, void Function(Map))>[
      ('one', (r) => r['unattributed_calls'] = 1),
      ('absent', (r) => r.remove('unattributed_calls')),
      ('null', (r) => r['unattributed_calls'] = null),
    ]) {
      final events = (jsonDecode(complete) as List)
          .cast<Map<String, dynamic>>();
      edit(record(events));
      expect(
        report(events).problems,
        contains('Invalid catalog 24 case evidence: K01.template_clock'),
        reason: name,
      );
    }
    final handed =
        (jsonDecode(jsonEncode(await runClock(fault: 'pre_stream'))) as List)
            .cast<Map<String, dynamic>>();
    record(handed)['status'] = 'PASS';
    expect(
      report(handed).problems,
      contains('Invalid catalog 24 case evidence: K01.template_clock'),
    );
  });

  test('a host without the adapter leaves K01 NOT_RUN', () async {
    final events = await runClock(adapter: false);
    expect(record(events)['status'], 'NOT_RUN');
    expect(record(events)['reason'], 'session_clock_adapter_unavailable');
  });

  test('importer rejects a forged clock answer', () async {
    final events = (jsonDecode(jsonEncode(await runClock())) as List)
        .cast<Map<String, dynamic>>();
    record(events)['second'] = '2024-02-29';
    expect(
      report(events).problems,
      contains('Invalid catalog 24 case evidence: K01.template_clock'),
    );
  });

  test(
    'importer rejects a clock change made outside context preparation',
    () async {
      final events = (jsonDecode(jsonEncode(await runClock())) as List)
          .cast<Map<String, dynamic>>();
      record(events)['changed_before_generation'] = false;
      expect(
        report(events).problems,
        contains('Invalid catalog 24 case evidence: K01.template_clock'),
      );
    },
  );

  test('importer rejects any turn generated before its budget', () async {
    final complete = jsonEncode(await runClock());
    for (final turn in ['first_renders', 'second_renders', 'wall_renders']) {
      final events = (jsonDecode(complete) as List)
          .cast<Map<String, dynamic>>();
      final renders = record(events)[turn] as List;
      final generation = renders.singleWhere((r) => r['kind'] == 'generation');
      renders
        ..remove(generation)
        ..insert(0, generation);
      expect(
        report(events).problems,
        contains('Invalid catalog 24 case evidence: K01.template_clock'),
        reason: turn,
      );
    }
  });

  test('importer requires every render to record its template clock', () async {
    final complete = jsonEncode(await runClock());
    for (final (turn, value, valid) in [
      ('first_renders', null, false),
      ('wall_renders', null, true),
    ]) {
      for (final absent in [true, false]) {
        for (final kind in ['budget', 'generation']) {
          final events = (jsonDecode(complete) as List)
              .cast<Map<String, dynamic>>();
          final render =
              (record(events)[turn] as List).firstWhere(
                    (r) => r['kind'] == kind,
                  )
                  as Map;
          if (absent) {
            render.remove('template_now');
          } else {
            render['template_now'] = value;
          }
          final reason = '$turn $kind ${absent ? 'absent' : 'null'}';
          expect(
            report(events).problems,
            !absent && valid
                ? isEmpty
                : contains(
                    'Invalid catalog 24 case evidence: K01.template_clock',
                  ),
            reason: reason,
          );
        }
      }
    }
  });

  test('oracle accepts only the sealed native CPU configuration', () {
    final selected = profile();
    expect(
      expectedSessionClockProfile(
        selected,
        web: false,
        diagnostics: cpuDiagnostics,
      ),
      isTrue,
    );
    expect(
      expectedSessionClockProfile(
        selected,
        web: true,
        diagnostics: cpuDiagnostics,
      ),
      isFalse,
    );
    expect(
      expectedSessionClockProfile(
        selected,
        web: false,
        diagnostics: {...cpuDiagnostics, 'backend_name': 'Metal'},
      ),
      isFalse,
    );
  });
}
