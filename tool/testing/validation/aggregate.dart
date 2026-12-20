import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/manifest.dart';

enum _Status {
  qualified('qualified', 'Qualified'),
  functional('functional', 'Functional with a named gap'),
  failed('failed', 'Failed'),
  notRun('not_run', 'Not run'),
  exempt('exempt', 'Exempt');

  const _Status(this.id, this.label);
  final String id;
  final String label;
}

/// Joins retained validation reports to the same rows emitted by coverage.
void aggregateValidation({
  required String repository,
  required Directory runs,
  required Directory output,
  required List<Map<String, Object?>> plannedRows,
}) {
  if (!runs.existsSync()) throw const FormatException('Run root is missing');
  final input = runs.resolveSymbolicLinksSync();
  if (!output.parent.existsSync() ||
      FileSystemEntity.typeSync(output.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
    throw const FormatException(
      'Output must be a new directory with an existing parent',
    );
  }
  final destination = p.join(
    output.parent.resolveSymbolicLinksSync(),
    p.basename(output.path),
  );
  if (p.isWithin(input, destination)) {
    throw const FormatException('Output must be outside the run root');
  }

  final profiles = <String, String>{};
  final rowsByProfileAndPlatform = <(Object?, Object?), String>{};
  for (final row in plannedRows) {
    final profile = row['profile'];
    if (profile is! String) continue;
    profiles.putIfAbsent(profile, () {
      final asset = File(
        p.join(
          repository,
          'packages',
          'llamadart_validation',
          'assets',
          'profiles',
          '$profile.json',
        ),
      );
      return _profileKey(_readObject(asset));
    });
    rowsByProfileAndPlatform[(profile, row['platform'])] = row['id'] as String;
  }

  final runsByRow = <String, List<Map<String, Object?>>>{};
  final unmatched = <Map<String, String>>[];
  final directories =
      Directory(
          input,
        ).listSync(followLinks: false).whereType<Directory>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final run in directories) {
    final directory = p.basename(run.path);
    try {
      final evidence = _Run.read(run);
      final row =
          rowsByProfileAndPlatform[(evidence.profile['id'], evidence.platform)];
      if (row == null ||
          _profileKey(evidence.profile) != profiles[evidence.profile['id']]) {
        throw const FormatException(
          'no_exact_planned_profile_and_platform_match',
        );
      }
      (runsByRow[row] ??= []).add(evidence.toJson(directory));
    } on FormatException catch (error) {
      unmatched.add({'directory': directory, 'reason': error.message});
    } on FileSystemException {
      unmatched.add({
        'directory': directory,
        'reason': 'unreadable_run_evidence',
      });
    }
  }

  final rows = [
    for (final row in plannedRows)
      _aggregateRow(row, runsByRow[row['id']] ?? const []),
  ];
  final staged = output.parent.createTempSync('.coverage-');
  try {
    File(p.join(staged.path, 'coverage.json')).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert({'schema_version': 1, 'kind': 'validation_coverage_aggregate', 'rows': rows, 'unmatched_runs': unmatched})}\n',
    );
    File(
      p.join(staged.path, 'coverage.html'),
    ).writeAsStringSync(renderValidationHeatmap(rows, unmatched));
    if (FileSystemEntity.typeSync(destination, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw const FormatException(
        'Output directory appeared during aggregation',
      );
    }
    staged.renameSync(destination);
  } finally {
    if (staged.existsSync()) staged.deleteSync(recursive: true);
  }
}

Map<String, Object?> _aggregateRow(
  Map<String, Object?> planned,
  List<Map<String, Object?>> runs,
) {
  final status = _Status.values.firstWhere(
    (status) => runs.any((run) => run['status'] == status.id),
    orElse: () => planned['issue'] is String ? _Status.exempt : _Status.notRun,
  );
  return {
    ...planned,
    'planned_status': planned['status'],
    'status': status.id,
    'runs': runs,
  };
}

Map<String, dynamic> _readObject(File file) {
  try {
    final json = jsonDecode(file.readAsStringSync());
    if (json is Map<String, dynamic>) return json;
  } on FormatException {
    // A parser exception can include report contents.
  }
  throw const FormatException('invalid_run_json');
}

String _profileKey(Map profile) => canonicalJson({
  ...profile,
  'execution_path': profile['execution_path'] ?? 'public_api',
});

String? _code(Object? value) =>
    value is String && RegExp(r'^[a-zA-Z0-9._-]{1,128}$').hasMatch(value)
    ? value
    : null;

class _Run {
  _Run(
    this.manifest,
    this.profile,
    this.environment,
    this.platform,
    this.status,
    this.gaps,
  );

  final Map manifest;
  final Map profile;
  final Map environment;
  final String platform;
  final _Status status;
  final Set<String> gaps;

  factory _Run.read(Directory run) {
    File file(String name) => File(p.join(run.path, name));
    final orchestration = file('orchestration.json');
    final collected = orchestration.existsSync();
    final plan = collected ? _readObject(orchestration)['plan'] : null;
    if (collected && (plan is! Map || plan['run_id'] != p.basename(run.path))) {
      throw const FormatException('unbound_remote_plan');
    }
    final report = file(plan == null ? 'results.json' : 'report/results.json');
    if (!report.existsSync()) {
      throw const FormatException('missing_results_json');
    }
    final results = _readObject(report);
    final manifest = results['manifest'];
    final summary = results['summary'];
    if (manifest is! Map ||
        manifest['profile'] is! Map ||
        manifest['environment'] is! Map ||
        summary is! Map ||
        summary['qualified'] is! bool ||
        summary['assertions_passed'] is! bool ||
        summary['qualification_gaps'] is! List ||
        !const [1, 2, 3].contains(results['schema_version'])) {
      throw const FormatException('invalid_run_report');
    }
    final profile = manifest['profile'] as Map;
    if (plan is Map && plan['profile'] != profile['id']) {
      throw const FormatException('report_profile_disagrees_with_plan');
    }
    final environment = manifest['environment'] as Map;
    final platform = _platform(
      environment,
      plan is Map ? plan['target'] : null,
    );
    if (platform == null) {
      throw const FormatException('unknown_or_conflicting_platform');
    }

    final gaps = <String>{
      for (final gap in summary['qualification_gaps'] as List)
        _code(gap) ?? 'unknown_report_gap',
    };
    if (plan is Map) {
      final receipt = file('remote-summary.json');
      if (receipt.existsSync()) {
        final remote = _readObject(receipt);
        if (remote['collection'] != 'COMPLETE') {
          gaps.add('collection_incomplete');
        }
        if (remote['cleanup'] != 'VERIFIED') gaps.add('cleanup_unverified');
        if (remote['provider_passed'] != true) {
          gaps.add('provider_result_unverified');
        }
        if (remote['assertions_passed'] != true) {
          gaps.add('collection_assessment_unqualified');
        }
        if (remote['device_hardware_type'] == 'VIRTUAL') {
          gaps.add('virtual_device');
        }
        if (remote['qualified'] != true) gaps.add('remote_run_unqualified');
        if (remote['error'] != null) gaps.add('remote_lifecycle_error');
      } else {
        gaps.add('missing_remote_summary');
      }
    }
    final _Status status;
    if (summary['assertions_passed'] == true) {
      if (summary['qualified'] != true && gaps.isEmpty) {
        gaps.add('run_unqualified');
      }
      status = gaps.isEmpty ? _Status.qualified : _Status.functional;
    } else if (gaps.contains('cases_not_run') &&
        !gaps.contains('assertion_failure') &&
        !gaps.contains('execution_error')) {
      status = _Status.notRun;
    } else {
      if (gaps.isEmpty) gaps.add('assertions_not_passing');
      status = _Status.failed;
    }
    return _Run(manifest, profile, environment, platform, status, gaps);
  }

  Map<String, Object?> toJson(String directory) => {
    'directory': directory,
    'run_id': _code(manifest['run_id']),
    'status': status.id,
    'gaps': gaps.toList()..sort(),
    'model_sha256': _code((profile['model'] as Map?)?['sha256']),
    'profile_hash': _code(manifest['profile_hash']),
    'config_hash': _code(manifest['config_hash']),
    'catalog_hash': _code(manifest['catalog_hash']),
    'source_commit': _code(environment['source_commit']),
    'runtime_tag': _code(
      environment[platform == 'web'
          ? 'bridge_tag'
          : profile['runtime'] == 'litert'
          ? 'litert_tag'
          : 'native_tag'],
    ),
    'runtime_bundle_sha256': _code(environment['runtime_bundle_sha256']),
  };
}

String? _platform(Map environment, Object? target) {
  if (environment['web'] == true) return target == null ? 'web' : null;
  final expected = switch (target) {
    'firebase-android' || 'ddp-android' => 'android-arm64',
    'firebase-ios' || 'ddp-ios' => 'ios-arm64',
    'gce-linux-cuda' => 'linux-x64',
    'gce-linux-arm64-cpu' => 'linux-arm64',
    'gce-windows-cuda' => 'windows-x64',
    _ => null,
  };
  if (target != null && expected == null) return null;

  final os = environment['os'] ?? environment['platform'];
  final abi =
      environment['build_abi'] ??
      RegExp(r' on "([a-z0-9_]+)"$')
          .firstMatch(
            environment['dart'] is String ? environment['dart'] as String : '',
          )
          ?.group(1);
  if (expected != null && expected.split('-').first != os) return null;
  if (abi is String) {
    if (os is! String || !abi.startsWith('${os}_')) return null;
    final platform = abi.replaceFirst('_', '-');
    return expected == null || platform == expected ? platform : null;
  }
  // Device runs collected by these mobile targets use an arm64 app.
  return const ['android-arm64', 'ios-arm64'].contains(expected)
      ? expected
      : null;
}

String _escape(Object? value) =>
    const HtmlEscape().convert(value?.toString() ?? '');

/// Renders the aggregate report's coverage rows and unmatched evidence as HTML.
String renderValidationHeatmap(
  List<Map<String, Object?>> rows,
  List<Map<String, String>> unmatched,
) {
  final html = StringBuffer('''
<!doctype html>
<html lang="en">
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Validation coverage</title>
<style>
body{font:16px system-ui;margin:2rem;color:#152532}
table{border-collapse:collapse}th,td{border:1px solid #cfd8df;padding:.5rem;text-align:left;vertical-align:top}
.qualified{background:#c3ecd2}.functional{background:#ffebad}.failed{background:#ffc9c6}
.not_run{background:#edf0f3}.exempt{background:#e3dcfa}details{margin-top:.25rem}
</style>
<h1>Validation coverage</h1>
<table>
<thead><tr><th>Platform</th><th>Runtime</th><th>Backend</th><th>Model</th><th>Use case</th><th>Evidence</th></tr></thead>
<tbody>
''');
  for (final row in rows) {
    final status = _Status.values.singleWhere(
      (value) => value.id == row['status'],
    );
    final runs = (row['runs'] as List).cast<Map>();
    html.write('<tr>');
    for (final column in [
      'platform',
      'runtime',
      'backend',
      'model',
      'use_case',
    ]) {
      html.write('<td>${_escape(row[column])}</td>');
    }
    html.write('<td class="${status.id}"><strong>${status.label}</strong>');
    if (status == _Status.exempt) {
      final issue = const HtmlEscape(
        HtmlEscapeMode.attribute,
      ).convert(row['issue'] as String);
      html.write(' · <a href="$issue">Tracking issue</a>');
    }
    if (runs.isEmpty) {
      html.write('<br>${_escape(row['reason'])}');
    } else {
      html.write(
        '<details><summary>${runs.length} collected runs</summary><ul>',
      );
      for (final run in runs) {
        final gaps = (run['gaps'] as List).join(', ');
        html.write(
          '<li>${_escape(run['directory'])} · ${_escape(run['status'])}'
          '${gaps.isEmpty ? '' : ' · ${_escape(gaps)}'}</li>',
        );
      }
      html.write('</ul></details>');
    }
    html.write('</td></tr>');
  }
  html.write('</tbody></table>');
  if (unmatched.isNotEmpty) {
    html.write('<h2>Unmatched runs</h2><ul>');
    for (final run in unmatched) {
      html.write(
        '<li>${_escape(run['directory'])} · ${_escape(run['reason'])}</li>',
      );
    }
    html.write('</ul>');
  }
  html.write('</html>\n');
  return html.toString();
}
