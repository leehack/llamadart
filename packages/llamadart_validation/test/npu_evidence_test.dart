import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/placement.dart';
import 'package:test/test.dart';

import 'support/legacy_npu_profile.dart';

void main() {
  test(
    'resolved-settings journal preserves option names and false overrides',
    () {
      const option = LiteRtLmNpuExecutorOption.handwrittenCacheUpdate;
      final evidence = npuResolvedSettingsEvidence(
        LiteRtLmNpuResolvedSettings(
          genericPluginPath: false,
          hasExecutorMetadata: true,
          hasNpuMetadata: false,
          usesRingbuffer: true,
          ringbufferForcedCacheUpdate: true,
          metadataOptions: const {},
          explicitOverrides: const {option: false},
          resolvedOptions: const {option},
        ),
      );
      expect(jsonDecode(jsonEncode(evidence)), {
        'available': true,
        'generic_plugin_path': false,
        'has_executor_metadata': true,
        'has_npu_metadata': false,
        'missing_npu_metadata': true,
        'uses_ringbuffer': true,
        'ringbuffer_forced_cache_update': true,
        'metadata_options': {},
        'explicit_overrides': {'handwrittenCacheUpdate': false},
        'resolved_options': ['handwrittenCacheUpdate'],
      });
      expect(
        npuResolvedSettingsEvidence(
          const LiteRtLmNpuResolvedSettings.unavailable(),
        ),
        {
          'available': false,
          'generic_plugin_path': false,
          'has_executor_metadata': false,
          'has_npu_metadata': false,
          'missing_npu_metadata': false,
          'uses_ringbuffer': false,
          'ringbuffer_forced_cache_update': false,
          'metadata_options': {},
          'explicit_overrides': {},
          'resolved_options': [],
        },
      );
    },
  );

  final profile = ValidationProfile.fromJson(
    jsonDecode(
          File('assets/profiles/npu-qualcomm-sm8650.json').readAsStringSync(),
        )
        as Map<String, dynamic>,
  );
  test(
    'NPU device guard rejects the wrong SoC, ABI and API before loading',
    () {
      final valid = <String, dynamic>{
        'soc_model': 'SM8650',
        'abi': 'arm64-v8a',
        'android_api': 36,
      };
      validateNpuDevice(profile, valid);
      for (final invalid in [
        {...valid, 'soc_model': 'Tensor G4'},
        {...valid, 'abi': 'x86_64'},
        {...valid, 'android_api': 30},
        {...valid, 'android_api': null},
      ]) {
        expect(() => validateNpuDevice(profile, invalid), throwsStateError);
      }
    },
  );
  test(
    'only completed synchronous work in this generation is positive proof',
    () {
      const before = [1, 10, 10, 0, 0, 0, 0];
      expect(
        npuGenerationEvidence(before, [1, 12, 12, 0, 0, 0, 0])['verified'],
        true,
      );
      for (final after in [
        before,
        [1, 12, 11, 1, 0, 0, 0],
        [1, 12, 12, 0, 0, 0, 1],
        [1, 0, 0, 0, 0, 0, 0],
        [1, 10, 10, 0, 1, 0, 0],
        [1, 10, 10, 0, 0, 1, 0],
        [2, 12, 12, 0, 0, 0, 0],
        [1],
      ]) {
        expect(
          npuGenerationEvidence(before, after)['verified'],
          false,
          reason: '$after',
        );
      }
    },
  );
  for (final native in [true, false]) {
    for (final focused in [false, true]) {
      test(
        'NPU proof requires all generations: native=$native focused=$focused',
        () {
          final data = legacyNpuProfile();
          if (native) data['execution_path'] = 'native_c_api';
          if (focused) {
            data['selection'] = 'focused';
            data['focus_features'] = ['lifecycle', 'streaming', 'guards'];
          }
          final target = data['npu_target'] as Map;
          final locks = target['libraries'] as Map;
          final manifest = <String, dynamic>{
            'schema_version': focused ? 2 : 1,
            if (focused) 'catalog': {'version': 3},
            'profile': data,
            'accelerator_evidence_required': true,
            'environment': {'litert_tag': '0.17.0-3'},
            'preparation': {
              'npu': {
                'device': {
                  'soc_model': 'SM8650',
                  'abi': 'arm64-v8a',
                  'verified': true,
                  'android_api': 36,
                },
                'kit': {
                  'schema_version': 1,
                  'litert_revision': '9fe5be45564c868408e6514c8aabb83e211a0911',
                  'dispatch_header_sha256':
                      '11dd4d98bd084157ac987b1ee1951f3f96e2b3ca6b51a27c10e645686bf0e3ee',
                  'target': target['soc'],
                  'runtime_tag': '0.17.0-3',
                  'libraries': {
                    for (final entry in locks.entries)
                      entry.key: {
                        'bytes': 1024,
                        'sha256':
                            (entry.value as Map)['sha256'] ??
                            List.filled(64, 'a').join(),
                      },
                  },
                },
              },
            },
          };
          final cases = <Map<String, dynamic>>[];
          var count = 0;
          for (final id in [
            if (!native) 'C03.raw',
            'C04.hello',
            'C04.arithmetic',
            'C06.history',
            if (native) ...[
              'C06.history.public_system_wire',
              'C06.history.no_system',
              'C06.history.combined',
            ],
            if (!native) 'C08.cancel',
            'C09.reload',
            if (!native) ...['C10.limit', 'C12.recovery'],
            'B01.warmup',
            'B01.1',
            'B01.2',
            'B01.3',
            if (focused && !native) ...['C10.stop', 'C12.guards'],
            if (focused) 'C09.reload.second',
          ]) {
            Map<String, dynamic> generation() {
              final before = [1, count, count, 0, 0, 0, 0];
              count++;
              return {
                'npu_execution': {
                  'before': before,
                  'after': [1, count, count, 0, 0, 0, 0],
                  'verified': true,
                },
              };
            }

            if (id == 'C10.stop' || id == 'C12.guards') {
              cases.add({
                'case_id': id,
                'status': 'PASS',
                if (id == 'C10.stop') ...{
                  'control': generation(),
                  'stopped': generation(),
                },
                'recovery': generation(),
              });
              continue;
            }
            final control = id == 'C08.cancel' ? generation() : null;
            final record = generation();
            cases.add({
              'case_id': id,
              'status': 'PASS',
              ...record,
              if (control != null) ...{
                'uncancelled_control': control,
                'recovery': generation(),
              },
            });
          }
          expect(inspectPlacement(manifest, cases, null)['verified'], true);
          if (focused && !native) {
            final extendedData = {
              ...data,
              'selection': 'focused',
              'focus_features': [
                'lifecycle',
                'streaming',
                'guards',
                'unicode',
                'thinking',
                'tools',
              ],
            };
            final extendedManifest = {
              ...manifest,
              'profile': extendedData,
              'catalog': {'version': 4},
            };
            final extendedCases = cases
                .map((c) => jsonDecode(jsonEncode(c)) as Map<String, dynamic>)
                .toList();
            extendedCases.addAll([
              {'case_id': 'C02.generate'},
              {
                'case_id': 'C05.thinking',
                'trials': [{}, {}],
              },
              {
                'case_id': 'C07.tools',
                'trials': [
                  {'tool_result_followup': {}},
                  {'tool_result_followup': {}},
                  {},
                ],
                'recovery': {},
              },
            ]);
            final ordered = ValidationProfile.fromJson(extendedData).caseIds;
            extendedCases.sort(
              (a, b) => ordered
                  .indexOf(a['case_id'])
                  .compareTo(ordered.indexOf(b['case_id'])),
            );
            final generations = <Map>[];
            final added = <Map>[];
            for (final record in extendedCases) {
              final id = record['case_id'];
              final parts = switch (id) {
                'C08.cancel' => [
                  record['uncancelled_control'],
                  record,
                  record['recovery'],
                ],
                'C10.stop' => [
                  record['control'],
                  record['stopped'],
                  record['recovery'],
                ],
                'C12.guards' => [record['recovery']],
                'C05.thinking' => record['trials'] as List,
                'C07.tools' => [
                  for (final trial in record['trials'] as List) ...[
                    trial,
                    if ((trial as Map).containsKey('tool_result_followup'))
                      trial['tool_result_followup'],
                  ],
                  record['recovery'],
                ],
                _ => [record],
              };
              generations.addAll(parts.cast<Map>());
              if (['C02.generate', 'C05.thinking', 'C07.tools'].contains(id)) {
                added.addAll(parts.cast<Map>());
              }
            }
            for (var i = 0; i < generations.length; i++) {
              generations[i]['npu_execution'] = {
                'before': [1, i, i, 0, 0, 0, 0],
                'after': [1, i + 1, i + 1, 0, 0, 0, 0],
              };
            }
            expect(
              inspectPlacement(
                extendedManifest,
                extendedCases,
                null,
              )['verified'],
              true,
            );
            for (final generation in added) {
              final saved = generation.remove('npu_execution');
              expect(
                inspectPlacement(
                  extendedManifest,
                  extendedCases,
                  null,
                )['verified'],
                false,
              );
              generation['npu_execution'] = {
                'before': [1, 0, 0, 0, 0, 0, 0],
                'after': [1, 0, 0, 0, 0, 0, 1],
              };
              expect(
                inspectPlacement(
                  extendedManifest,
                  extendedCases,
                  null,
                )['verified'],
                false,
              );
              generation['npu_execution'] = saved;
            }
          }
          expect(
            inspectPlacement(manifest, cases, null)['proven_generations'],
            (native ? 11 : 14) +
                (focused ? 1 : 0) +
                (focused && !native ? 4 : 0),
          );
          for (final missing in cases.map((record) => record['case_id'])) {
            expect(
              inspectPlacement(
                manifest,
                cases.where((record) => record['case_id'] != missing).toList(),
                null,
              )['verified'],
              false,
              reason: '$missing requires independent NPU proof',
            );
          }
          expect(
            inspectPlacement(manifest, cases.sublist(1), null)['verified'],
            false,
          );
          for (final record in cases.where(
            (r) => ['C10.stop', 'C12.guards'].contains(r['case_id']),
          )) {
            for (final key in ['control', 'stopped', 'recovery']) {
              if (record[key] is! Map) continue;
              final generation = record[key] as Map;
              final proof = generation.remove('npu_execution');
              expect(
                inspectPlacement(manifest, cases, null)['verified'],
                false,
                reason: '${record['case_id']} $key must prove NPU work',
              );
              generation['npu_execution'] = proof;
            }
          }
          final proof = cases.last.remove('npu_execution');
          expect(inspectPlacement(manifest, cases, null)['verified'], false);
          cases.last['npu_execution'] = proof;
          (cases.last['npu_execution'] as Map)['after'] = [1, 6, 6, 0, 1, 0, 0];
          expect(inspectPlacement(manifest, cases, null)['verified'], false);
        },
      );
    }
  }

  test('placement evidence uses terminal participation or requested abort', () {
    for (final turn in [
      'none',
      'participated',
      'cpuFallback',
      'pending',
      'aborted',
      'released',
      'unknown',
    ]) {
      for (final cancelled in [false, true]) {
        final evidence = npuPlacementEvidence(
          compatibility: 'compatible',
          engine: 'admitted',
          turn: turn,
          cancelRequested: cancelled,
          turnId: 2,
          previousTurnId: 1,
        );
        expect(
          evidence['verified'],
          turn == 'participated',
          reason: '$turn/$cancelled',
        );
        expect(
          evidence['consistent'],
          turn == 'participated' || (turn == 'aborted' && cancelled),
          reason: '$turn/$cancelled',
        );
      }
    }
  });

  test(
    'placement importer regrades every generation and device/kit identity',
    () {
      final (manifest, cases) = _placementFixture('npu-tensor-g6');
      Map grade() => inspectPlacement(manifest, cases, null);
      expect(grade()['verified'], isTrue);
      expect(grade()['proven_generations'], 14);
      final cancel = cases.singleWhere(
        (record) => record['case_id'] == 'C08.cancel',
      );
      cancel['cancel_requested'] = true;
      (cancel['npu_placement'] as Map)['turn'] = 'aborted';
      expect(grade()['verified'], isTrue);
      expect(grade()['proven_generations'], 13);

      final hello = cases.singleWhere(
        (record) => record['case_id'] == 'C04.hello',
      );
      final evidence = hello['npu_placement'] as Map;
      final identity = manifest['preparation']['npu'] as Map;
      for (final (record, key, value) in <(Map, String, Object?)>[
        for (final turn in [
          'cpuFallback',
          'none',
          'pending',
          'released',
          'aborted',
          'unknown',
        ])
          (evidence, 'turn', turn),
        (evidence, 'compatibility', 'incompatible'),
        (evidence, 'engine', 'resolvedElsewhere'),
        (evidence, 'abi', 2),
        (hello, 'npu_placement', null),
        (cancel, 'cancel_requested', false),
        (identity['device'] as Map, 'android_api', 36),
        (identity['device'] as Map, 'soc_model', 'Tensor G5'),
        (identity['kit'] as Map, 'dispatch_source_sha256', '0' * 64),
        (manifest['environment'] as Map, 'litert_tag', '0.17.0-6'),
      ]) {
        final previous = record[key];
        record[key] = value;
        expect(grade()['verified'], isFalse, reason: '$key=$value');
        record[key] = previous;
      }
      hello['cancel_requested'] = true;
      evidence['turn'] = 'aborted';
      expect(
        grade()['verified'],
        isFalse,
        reason: 'each case needs verified participation',
      );
    },
  );

  test('Tensor G6 early cancellation requires the uncancelled retry', () {
    final (manifest, cases) = _placementFixture('npu-tensor-g6');
    manifest['schema_version'] = 2;
    manifest['catalog'] = {'version': validationCatalogVersion};
    // Trimmed from the Pixel 11 Pro DDP journal for #2451.
    final earlyCancel =
        jsonDecode(
              File(
                'test/fixtures/npu_tensor_g6_early_cancel.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    cases.add(earlyCancel);

    Map<String, dynamic> grade() => inspectPlacement(manifest, cases, null);
    expect(grade()['verified'], isTrue);
    expect(grade()['proven_generations'], 15);

    final control = earlyCancel.remove('uncancelled_control') as Map;
    expect(grade()['verified'], isFalse);

    earlyCancel['uncancelled_control'] = earlyCancel['cancelled'];
    expect(grade()['verified'], isFalse);
    expect(grade()['proven_generations'], 14);

    earlyCancel.remove('uncancelled_control');
    earlyCancel['recovery'] = control;
    expect(grade()['verified'], isFalse);

    earlyCancel['uncancelled_control'] = {...control, 'npu_placement': null};
    expect(grade()['verified'], isFalse);
  });

  test('catalog 29 retains the Tensor G6 case inventory and fixtures', () {
    final (manifest, _) = _placementFixture('npu-tensor-g6');
    final profile = ValidationProfile.fromJson(
      manifest['profile'] as Map<String, dynamic>,
    );
    expect(validationCatalogVersion, greaterThanOrEqualTo(29));
    expect(profile.catalogForVersion(29), {
      ...profile.catalogForVersion(28),
      'version': 29,
    });
  });

  test('schema v2 requires fresh placement for cancellation and restart', () {
    final (manifest, cases) = _placementFixture('npu-tensor-g6');
    manifest['schema_version'] = 2;
    manifest['catalog'] = {'version': validationCatalogVersion};

    int? last;
    Map<String, dynamic> placement(String turn, int? id, int? previous) => {
      'schema_version': 2,
      'abi': 1,
      'compatibility': 'compatible',
      'engine': 'admitted',
      'turn': turn,
      'turn_id': id,
      'previous_turn_id': previous,
    };
    Map<String, dynamic> generation() {
      final previous = last;
      last = (last ?? 0) + 1;
      return {
        'cancel_requested': false,
        'npu_placement': placement('participated', last, previous),
      };
    }

    final early = <String, dynamic>{
      'cancel_requested': true,
      'cancel_on_listen': true,
      'chunks': 0,
    };
    final control = <String, dynamic>{};
    cases.insert(
      cases.indexWhere((record) => record['case_id'] == 'C09.reload'),
      {
        'case_id': 'C08.cancel.early',
        'status': 'PASS',
        'cancelled': early,
        'uncancelled_control': control,
      },
    );
    final first = <String, dynamic>{};
    final second = <String, dynamic>{};
    final restart = <String, dynamic>{
      'case_id': 'C08.cancel.restart',
      'status': 'PASS',
      'first': first,
      'second': second,
    };
    cases.insert(
      cases.indexWhere((record) => record['case_id'] == 'C09.reload'),
      restart,
    );
    int? previous;
    for (final record in cases) {
      final id = record['case_id'];
      if (id == 'C08.cancel.restart') {
        first.addAll(generation());
        first['cancel_requested'] = true;
        (first['npu_placement'] as Map)['turn'] = 'aborted';
        second.addAll(generation());
        continue;
      }
      if (id == 'C08.cancel.early') {
        previous = last;
        early['npu_placement'] = placement('none', null, previous);
        // Reserve a fresh ID for the forged record so duplicate-ID checks
        // cannot reject the otherwise valid control.
        last = previous! + 1;
        control.addAll(generation());
        continue;
      }
      if (id == 'C09.reload' || id == 'C12.recovery') last = null;
      if (id == 'C08.cancel') record['uncancelled_control'] = generation();
      record.addAll(generation());
      if (id == 'C08.cancel') record['recovery'] = generation();
    }
    Map<String, dynamic> grade() => inspectPlacement(manifest, cases, null);
    expect(grade()['verified'], isTrue);
    final firstPlacement = first['npu_placement'] as Map;
    final secondPlacement = second['npu_placement'] as Map;
    for (final (record, key, invalid) in <(Map, String, Object?)>[
      (firstPlacement, 'turn', 'pending'),
      (firstPlacement, 'turn_id', secondPlacement['turn_id']),
      (first, 'cancel_requested', false),
      (restart, 'first', null),
      (restart, 'second', null),
      (second, 'cancel_requested', true),
    ]) {
      final original = record[key];
      record[key] = invalid;
      expect(grade()['verified'], isFalse, reason: '$key=$invalid');
      record[key] = original;
    }
    final restartIndex = cases.indexOf(restart);
    cases.removeAt(restartIndex);
    expect(grade()['verified'], isFalse, reason: 'missing restart case');
    manifest['catalog'] = {'version': 28};
    final previousGrade = grade();

    // Placement fields from the catalog-28 Tensor G6 DDP journal for #3050.
    final historicalRestart =
        jsonDecode(
              File(
                'test/fixtures/npu_tensor_g6_catalog_28_restart.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    cases.insert(restartIndex, historicalRestart);
    final historicalGrade = grade();
    expect(historicalGrade['verified'], isTrue);
    expect(historicalGrade['proven_generations'], 15);
    expect(historicalGrade, previousGrade);

    manifest['catalog'] = {'version': 29};
    expect(grade()['verified'], isFalse, reason: 'duplicate restart turn IDs');
    cases[restartIndex] = restart;
    expect(grade()['verified'], isTrue);
    expect(grade()['proven_generations'], 16);

    early['npu_placement'] = placement('none', previous! + 1, previous);
    expect(grade()['verified'], isFalse, reason: 'no-send record with an ID');
    early['npu_placement'] = placement('none', null, previous);
    early['chunks'] = 1;
    expect(grade()['verified'], isFalse, reason: 'no-send record with output');
    // Trimmed from the unmodified Tensor G6 DDP journal for #3049.
    early.addAll(
      jsonDecode(
            File(
              'test/fixtures/npu_tensor_g6_early_cancel_terminal.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>,
    );
    expect(grade()['verified'], isTrue);
    expect(grade()['proven_generations'], 16);
    for (final (key, invalid) in <(String, Object)>[
      ('content', 'generated'),
      ('thinking', 'generated'),
      (
        'tool_call_deltas',
        [
          <String, dynamic>{'index': 0},
        ],
      ),
      ('finish_reasons', <String>[]),
      ('finish_reasons', ['stop', 'stop']),
      ('chunks', 2),
      ('chunks_before_cancel', 1),
      ('stream_completed', false),
      ('completion_order_valid', false),
    ]) {
      final original = early[key];
      early[key] = invalid;
      expect(grade()['verified'], isFalse, reason: '$key = $invalid');
      early[key] = original;
    }

    early['npu_placement'] = placement('participated', previous, previous);
    expect(grade()['verified'], isFalse, reason: 'stale cancelled turn');
    early['npu_placement'] = placement('participated', null, previous);
    expect(grade()['verified'], isFalse, reason: 'missing cancelled turn ID');
    early['npu_placement'] = placement('none', null, previous)
      ..['schema_version'] = 1;
    expect(grade()['verified'], isFalse, reason: 'mixed schemas');
    early['npu_placement'] = placement('none', null, previous);
    control['npu_placement'] = placement('participated', previous, null);
    expect(grade()['verified'], isFalse, reason: 'duplicate control turn ID');
  });

  test('schema v2 rejects a nonadvancing or missing send ID', () {
    for (final id in [null, 0, 1, 2]) {
      final report = npuPlacementEvidence(
        compatibility: 'compatible',
        engine: 'admitted',
        turn: 'participated',
        turnId: id,
        previousTurnId: 2,
        cancelRequested: true,
        allowAbsentOnEarlyCancel: true,
      );
      expect(report['consistent'], false, reason: 'turn ID $id');
      expect(report['verified'], false, reason: 'turn ID $id');
    }
  });

  test('NPU evidence kinds cannot stand in for each other', () {
    final (g6, placement) = _placementFixture('npu-tensor-g6');
    final (g5, counters) = _placementFixture('npu-tensor-g5', legacy: true);
    expect(inspectPlacement(g6, placement, null)['verified'], isTrue);
    expect(inspectPlacement(g5, counters, null)['verified'], isTrue);
    expect(inspectPlacement(g6, counters, null)['verified'], isFalse);
    expect(inspectPlacement(g5, placement, null)['verified'], isFalse);
  });

  test('historical placement uses the kit lock embedded in the journal', () {
    const id = 'npu-tensor-g6';
    final (manifest, cases) = _placementFixture(id, archivedTag: '0.20.1-5');
    expect(inspectPlacement(manifest, cases, null)['verified'], isTrue);

    manifest['profile'] = _npuProfile(id);
    expect(inspectPlacement(manifest, cases, null)['verified'], isFalse);
  });

  test('MediaTek admission requires MT6989, Android API 31 and arm64', () {
    final profile = ValidationProfile.fromJson(
      _npuProfile('npu-mediatek-mt6989'),
    );
    final valid = <String, dynamic>{
      'soc_model': 'MT6989',
      'abi': 'arm64-v8a',
      'android_api': 31,
    };
    validateNpuDevice(profile, valid);
    for (final invalid in [
      {...valid, 'soc_model': 'MT6991'},
      {...valid, 'soc_model': 'MT6993'},
      {...valid, 'android_api': 30},
      {...valid, 'abi': 'x86_64'},
    ]) {
      expect(() => validateNpuDevice(profile, invalid), throwsStateError);
    }
  });

  for (final (id, soc) in const [
    ('npu-qualcomm-sm8650', 'SM8650'),
    ('npu-tensor-g5', 'Tensor G5'),
    ('npu-mediatek-mt6989', 'MT6989'),
  ]) {
    test('$id verifies only a matching placement journal', () {
      final (manifest, cases) = _placementFixture(id);
      final profile = ValidationProfile.fromJson(
        manifest['profile'] as Map<String, dynamic>,
      );
      expect(profile.npuEvidence, 'placement_abi_1');
      final npu = manifest['preparation']['npu'] as Map;
      final device = npu['device'] as Map;
      device['soc_model'] = soc;
      expect(inspectPlacement(manifest, cases, null)['verified'], isTrue);
      device['soc_model'] = 'SM8850';
      expect(inspectPlacement(manifest, cases, null)['verified'], isFalse);
      device['soc_model'] = soc;
      (npu['kit'] as Map)['dispatch_source_sha256'] = '0' * 64;
      expect(inspectPlacement(manifest, cases, null)['verified'], isFalse);
    });
  }

  test('a bad NPU profile field grades unverified and names the field', () {
    for (final (field, value) in <(String, Object?)>[
      ('evidence', 'unknown'),
      ('kit_lock', {'runtime_tag': 1}),
      ('kit_lock', null),
    ]) {
      final (manifest, cases) = _placementFixture('npu-tensor-g6');
      (manifest['profile']['npu_target'] as Map)[field] = value;
      final grade = inspectPlacement(manifest, cases, null);
      expect(grade['verified'], isFalse, reason: '$field=$value');
      expect(
        grade['reason'],
        contains('npu_target.$field'),
        reason: '$field=$value',
      );
    }
  });
}

Map<String, dynamic> _npuProfile(String id) =>
    jsonDecode(File('assets/profiles/$id.json').readAsStringSync())
        as Map<String, dynamic>;

(Map<String, dynamic>, List<Map<String, dynamic>>) _placementFixture(
  String id, {
  bool legacy = false,
  String? archivedTag,
}) {
  final data = legacy ? legacyNpuProfile(id) : _npuProfile(id);
  final target = data['npu_target'] as Map;
  final usesPlacement = !legacy;
  final runtimeTag = usesPlacement
      ? archivedTag ?? (target['kit_lock'] as Map)['runtime_tag'] as String
      : '0.17.0-3';
  if (archivedTag != null) {
    (target['kit_lock'] as Map)['runtime_tag'] = archivedTag;
  }
  final manifest = <String, dynamic>{
    'schema_version': 1,
    'profile': data,
    'environment': {'litert_tag': runtimeTag},
    'preparation': {
      'npu': {
        'device': {
          'soc_model': (target['device_soc_models'] as List).single,
          'abi': 'arm64-v8a',
          'verified': true,
          'android_api': 37,
        },
        'kit': {
          'schema_version': 1,
          'target': target['soc'],
          'runtime_tag': runtimeTag,
          if (usesPlacement)
            ...target['kit_lock'] as Map
          else ...{
            'litert_revision': '9fe5be45564c868408e6514c8aabb83e211a0911',
            'dispatch_header_sha256':
                '11dd4d98bd084157ac987b1ee1951f3f96e2b3ca6b51a27c10e645686bf0e3ee',
          },
          'libraries': {
            for (final entry in (target['libraries'] as Map).entries)
              entry.key: {'bytes': 1024, 'sha256': entry.value['sha256']},
          },
        },
      },
    },
  };
  var count = 0;
  Map<String, dynamic> generation() {
    final before = count++;
    return {
      'cancel_requested': false,
      if (usesPlacement)
        'npu_placement': <String, dynamic>{
          'schema_version': 1,
          'abi': 1,
          'compatibility': 'compatible',
          'engine': 'admitted',
          'turn': 'participated',
          'verified': true,
          'consistent': true,
        }
      else
        'npu_execution': {
          'before': [1, before, before, 0, 0, 0, 0],
          'after': [1, count, count, 0, 0, 0, 0],
        },
    };
  }

  return (
    manifest,
    [
      for (final caseId in [
        'C03.raw',
        'C04.hello',
        'C04.arithmetic',
        'C06.history',
        'C08.cancel',
        'C09.reload',
        'C10.limit',
        'C12.recovery',
        'B01.warmup',
        'B01.1',
        'B01.2',
        'B01.3',
      ])
        {
          'case_id': caseId,
          'status': 'PASS',
          if (caseId == 'C08.cancel') 'uncancelled_control': generation(),
          ...generation(),
          if (caseId == 'C08.cancel') 'recovery': generation(),
        },
    ],
  );
}
