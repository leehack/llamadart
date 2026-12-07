import 'dart:convert';
import 'dart:io';

import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/placement.dart';
import 'package:test/test.dart';

void main() {
  final profile = ValidationProfile.fromJson(
    jsonDecode(
          File('assets/profiles/qwen3vl-gguf-metal.json').readAsStringSync(),
        )
        as Map<String, dynamic>,
  );
  final manifest = <String, dynamic>{
    'schema_version': 2,
    'profile': profile.toJson(),
    'catalog': {'version': validationCatalogVersion},
  };
  final cases = [
    for (final id in ['C01.load', 'C09.reload', 'C12.recovery'])
      {
        'case_id': id,
        'status': 'PASS',
        'diagnostics': {'backend_name': 'Metal'},
      },
  ];
  final metal = File(
    'test/fixtures/tool_result_media_placement/metal.txt',
  ).readAsStringSync();
  bool verified(String log) =>
      inspectPlacement(manifest, cases, log)['verified'] == true;

  test('real log counts one llama and one CLIP buffer for each load', () {
    final result = inspectPlacement(manifest, cases, metal);
    expect(result['verified'], isTrue, reason: '$result');
    expect(result['compute_records'], hasLength(6));
    expect(result['offload_records'], hasLength(3));
  });

  final negatives = <String, String>{
    'CPU fallback': metal.replaceAll('MTL0', 'CPU'),
    'missing projector buffer': metal.replaceFirst(
      RegExp(r'reserve_compute_meta:\s*MTL0 compute buffer size[^\n]*\n'),
      '',
    ),
    'missing projector backend': metal.replaceFirst(
      'clip_ctx: CLIP using MTL0 backend',
      'clip_ctx: CLIP using CPU backend',
    ),
    'wrong projector type': metal.replaceFirst('qwen3vl_merger', 'gemma4v'),
    'extra allocation':
        '$metal'
        'sched_reserve:       MTL0 compute buffer size =     1.00 MiB\n',
    'zero projector buffer': metal.replaceFirst('459.11', '0.00'),
  };
  for (final entry in negatives.entries) {
    test('rejects ${entry.key}', () => expect(verified(entry.value), isFalse));
  }

  group('llama.cpp a591cbe17 shared projector context', () {
    final shared = File(
      'test/fixtures/tool_result_media_placement/metal-mtmd.txt',
    ).readAsStringSync();
    final sharedCpu = File(
      'test/fixtures/tool_result_media_placement/cpu-mtmd.txt',
    ).readAsStringSync();
    const projector =
        'load_hparams: projector:          qwen3vl_merger\n'
        'mtmd_backends: using MTL0 backend\n'
        'reserve_compute_meta: graph splits = 1, nodes = 766\n'
        'mtmd_context:       MTL0 compute buffer size =   459.11 MiB\n'
        'mtmd_context:        CPU compute buffer size =    24.93 MiB\n';
    final reservation = RegExp(
      r'sched_reserve: reserving \.\.\.[\s\S]*?sched_reserve: reserve took[^\r\n]*\n',
    );
    final llamaBuffer = RegExp(
      r'^sched_reserve:\s*MTL0 compute buffer.*\n',
      multiLine: true,
    );
    test('fixture sanity', () {
      expect(projector.allMatches(shared), hasLength(3));
      expect(reservation.allMatches(shared), hasLength(3));
    });
    test('real log gives each load one llama and one projector buffer', () {
      final result = inspectPlacement(manifest, cases, shared);
      expect(result['verified'], isTrue, reason: '$result');
      expect(result['compute_records'], hasLength(6));
      expect(result['offload_records'], hasLength(3));
    });
    final block = reservation.firstMatch(shared)![0]!;
    final negatives = <String, String>{
      'CPU run': sharedCpu,
      'all MTL0 renamed CPU': shared.replaceAll('MTL0', 'CPU'),
      // Six MTL0 records and three projectors remain, as the global counts of
      // the legacy rule required; one load has no buffer of its own.
      'projector buffer standing in for a load buffer': shared
          .replaceFirst(llamaBuffer, '')
          .replaceFirst(
            'mtmd_context:        CPU',
            'mtmd_context:       MTL0 compute buffer size =   459.11 MiB\nmtmd_context:        CPU',
          ),
      'projector moved to another load': () {
        final first = shared.indexOf(projector);
        final moved = shared.replaceFirst(projector, '');
        final next = moved.indexOf(projector, first);
        return moved.replaceRange(next, next, projector);
      }(),
      'reservation moved to another load': () {
        final moved = shared.replaceFirst(block, '');
        final next = moved.indexOf('sched_reserve: reserving ...');
        return moved.replaceRange(next, next, block);
      }(),
      'no llama reservations': shared.replaceAll(reservation, ''),
      'one load without a llama reservation': shared.replaceFirst(
        reservation,
        '',
      ),
      'one load without a llama Metal buffer': shared.replaceFirst(
        llamaBuffer,
        '',
      ),
      'one load without a projector': shared.replaceFirst(projector, ''),
      'missing projector buffer': shared.replaceFirst(
        RegExp(r'^mtmd_context:\s*MTL0 compute buffer.*\n', multiLine: true),
        '',
      ),
      'projector on CPU': shared.replaceFirst(
        'mtmd_backends: using MTL0 backend',
        'mtmd_backends: using CPU backend',
      ),
      'wrong projector type': shared.replaceFirst('qwen3vl_merger', 'gemma4v'),
      'second reservation in a load': shared.replaceFirst(
        block,
        '$block$block',
      ),
      'extra allocation':
          '${shared}sched_reserve:       MTL0 compute buffer size =     1.00 MiB\n',
      'zero projector buffer': shared.replaceFirst('459.11', '0.00'),
      'projector on another Metal device': shared
          .replaceFirst(
            'mtmd_backends: using MTL0',
            'mtmd_backends: using MTL1',
          )
          .replaceFirst('mtmd_context:       MTL0', 'mtmd_context:       MTL1'),
      'load on another Metal device': shared.replaceFirst(
        'sched_reserve:       MTL0',
        'sched_reserve:       MTL1',
      ),
      'fourth load':
          '$shared${shared.substring(0, shared.indexOf('load_tensors', 1))}',
      'two loads': shared.substring(0, shared.lastIndexOf('load_tensors')),
      'mixed with a legacy CLIP context':
          '${shared}clip_ctx: CLIP using MTL0 backend\n',
      'legacy log with a shared-context CPU buffer':
          '${metal}mtmd_context:        CPU compute buffer size =    24.93 MiB\n',
    };
    for (final entry in negatives.entries) {
      test('rejects ${entry.key}', () {
        expect(entry.value, isNot(shared));
        expect(verified(entry.value), isFalse);
      });
    }
    test('a profile without a projector rejects projector-owned buffers', () {
      final plain = <String, dynamic>{
        ...manifest,
        'profile': ValidationProfile.fromJson(
          jsonDecode(
                File(
                  'assets/profiles/gemma4-gguf-metal.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>,
        ).toJson(),
      };
      bool plainVerified(String log) =>
          inspectPlacement(plain, cases, log)['verified'] == true;
      final own = shared.replaceAll(
        RegExp(r'^mtmd_context:.*\n', multiLine: true),
        '',
      );
      final projectorOnly = shared.replaceAll(llamaBuffer, '');
      expect('MTL0 compute buffer size'.allMatches(own), hasLength(3));
      expect(
        'MTL0 compute buffer size'.allMatches(projectorOnly),
        hasLength(3),
      );
      expect(plainVerified(own), isTrue);
      expect(plainVerified(projectorOnly), isFalse);
      expect(plainVerified(shared), isFalse);
    });
  });
}
