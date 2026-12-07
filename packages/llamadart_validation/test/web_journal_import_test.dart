@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:test/test.dart';

const _catalogProblem = 'Catalog does not match the executable profile';

void main() {
  final journal = File(
    'test/fixtures/web_journals/chat_litert_web_cpu_browser.jsonl',
  ).readAsStringSync();

  List<Map<String, dynamic>> events() => [
    for (final line in const LineSplitter().convert(journal))
      jsonDecode(line) as Map<String, dynamic>,
  ];

  ValidationReport parse(List<Map<String, dynamic>> events) {
    final manifest = events.first;
    manifest['catalog_hash'] = jsonHash(manifest['catalog']);
    return ValidationReport.parse(events.map(jsonEncode).join('\n'));
  }

  Map<String, dynamic> fixtures(List<Map<String, dynamic>> events) =>
      (events.first['catalog'] as Map)['fixtures'] as Map<String, dynamic>;

  test('browser journal with integer-encoded doubles imports on the VM', () {
    expect(journal, contains('"presence_penalty":2,'));
    expect(journal, isNot(contains('"presence_penalty":2.0')));
    final report = ValidationReport.parse(journal);
    expect(report.problems, isEmpty);
    expect(report.qualified, isTrue);
  });

  test('VM-encoded doubles in the catalog still import', () {
    final journalEvents = events();
    final manifest = journalEvents.first;
    final profile = ValidationProfile.fromJson(
      manifest['profile'] as Map<String, dynamic>,
    );
    manifest['catalog'] = jsonDecode(
      jsonEncode(profile.catalogForVersion(manifest['catalog']['version'])),
    );
    expect(jsonEncode(manifest['catalog']), contains('"presence_penalty":2.0'));
    expect(parse(journalEvents).problems, isEmpty);
  });

  group('catalog differences beyond number encoding are rejected', () {
    final mutations = <String, void Function(Map<String, dynamic>)>{
      'a different integral value': (f) =>
          f['sampler_controls']['presence_penalty'] = 3,
      'a fractional value': (f) =>
          f['sampler_controls']['presence_penalty'] = 2.5,
      'a tiny fractional offset': (f) =>
          f['sampler_controls']['presence_penalty'] = 2.0000001,
      'a string where a number belongs': (f) =>
          f['sampler_controls']['presence_penalty'] = '2',
      'a boolean where a number belongs': (f) =>
          f['sampler_controls']['presence_penalty'] = true,
      'a null where a number belongs': (f) =>
          f['sampler_controls']['presence_penalty'] = null,
      'a missing key': (f) => f['sampler_controls'].remove('presence_penalty'),
      'an extra key': (f) => f['sampler_controls']['extra'] = 1,
      'a fractional logit bias': (f) =>
          f['native_sampler_tokens']['logit_bias'] = 8.5,
    };
    for (final entry in mutations.entries) {
      test(entry.key, () {
        final journalEvents = events();
        entry.value(fixtures(journalEvents));
        expect(parse(journalEvents).problems, contains(_catalogProblem));
      });
    }
  });
}
