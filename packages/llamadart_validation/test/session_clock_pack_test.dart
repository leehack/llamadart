import 'dart:convert';
import 'dart:io';

import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/session_clock_evidence.dart';
import 'package:test/test.dart';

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

/// A session that answers with the date its template rendered; [fault]
/// breaks one template-clock contract.
class ClockSession implements ValidationClockSession {
  ClockSession(this.templateNow, this.fault);
  @override
  DateTime? templateNow;
  final String? fault;
  var turns = 0;
  @override
  int get historyLength => turns * 2;
  @override
  void reset() {
    if (fault != 'history_retained') turns = 0;
    if (fault == 'reset_clears_clock') templateNow = null;
  }

  @override
  Future<String> send(
    String question, {
    required int maxTokens,
    void Function()? onContextPreparation,
  }) async {
    final snapshot = templateNow ?? DateTime.now();
    if (fault != 'no_change') onContextPreparation?.call();
    turns++;
    return _date(fault == 'leak' ? templateNow ?? snapshot : snapshot);
  }
}

class ClockEngine extends harness.FakeEngine
    implements SessionClockValidationEngine {
  ClockEngine() {
    backendName = 'CPU';
  }

  String? fault;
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
  Future<void> closeClockEngine() async => closed++;

  @override
  Future<String> renderClockPrompt(
    String question,
    DateTime templateNow,
  ) async =>
      "<|im_start|>system\nToday's date is "
      '${fault == 'render' ? '2000-01-01' : _date(templateNow)}.<|im_end|>\n'
      '<|im_start|>user\n$question<|im_end|>\n';

  @override
  ValidationClockSession clockSession(DateTime? templateNow) =>
      ClockSession(templateNow, fault);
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
      'render',
    ]) {
      final events = await runClock(fault: fault);
      expect(record(events)['status'], 'FAIL', reason: fault);
      expect(report(events).qualified, false, reason: fault);
    }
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
