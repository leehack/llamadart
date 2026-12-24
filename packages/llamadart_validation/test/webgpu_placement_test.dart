import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart_validation/src/placement.dart';
import 'package:test/test.dart';

const _bridge = '/webgpu_bridge/llama_webgpu_bridge_worker.js';
const _adapter =
    'ggml_webgpu: adapter_info: vendor_id: 0 | vendor: apple | '
    'architecture: metal-3 | device_id: 0 | name: | device_desc:';
const _device =
    'llama_prepare_model_devices: using device WebGPU (WebGPU) '
    '(unknown id) - 0 MiB free';
const _offload = 'load_tensors: offloaded 2/25 layers to GPU';
const _buffer = 'sched_reserve:     WebGPU compute buffer size = 4.00 MiB';
const _head = 'WebGPU: WebGPU';

final class Scenario {
  Scenario(String profile, List<String> ids)
    : manifest = {
        'type': 'manifest',
        'schema_version': 3,
        'run_id': 'app-123',
        'profile': jsonDecode(
          File('assets/profiles/$profile.json').readAsStringSync(),
        ),
        'environment': {'web': true},
        'catalog': {'version': 31},
      } {
    var previousWorker = 'B1';
    for (final (index, id) in ids.indexed) {
      final worker = 'B${index + 1}';
      final start = {
        'type': 'case_start',
        'case_id': id,
        'sequence': 3 * index,
      };
      final end = <String, dynamic>{
        'type': 'case',
        'case_id': id,
        'sequence': 3 * index + 2,
        'status': 'PASS',
        'diagnostics': <String, dynamic>{'backend_name': 'WebGPU, CPU'},
        if (id == 'D01.head' || id == 'D03.logits') 'device_name': _head,
        if (id == 'D06.reload') ...{
          'head_reload': {'device_name': _head},
          'model_reload': {'device_name': _head},
        },
      };
      events.addAll([start, end]);
      cases.add(end);
      final load = id.startsWith('C') || id == 'D06.reload';
      final activeWorker = load ? worker : 'B1';
      lines.add(eventFrame(start));
      if (load) {
        if (index > 0) lines.add('WEB_WORKER_CLOSED $previousWorker $_bridge');
        previousWorker = worker;
        if (id == 'C12.recovery') {
          final phase = {
            'type': 'load_start',
            'case_id': id,
            'sequence': 3 * index + 1,
          };
          events.add(phase);
          lines.add(eventFrame(phase));
        }
        lines.add('WEB_WORKER_OPENED $worker $_bridge');
        for (final message in [_adapter, _device, _offload, _buffer]) {
          lines.add(bridge(worker, message));
        }
      }
      if (id == 'D06.reload') {
        // The head reload reserves against the previous model; the model
        // reload reserves against the new model.
        lines.insert(
          lines.indexOf('WEB_WORKER_CLOSED B1 $_bridge'),
          bridge('B1', _buffer),
        );
        lines.add(bridge(worker, _buffer));
      } else if (!load) {
        lines.add(bridge(activeWorker, _buffer));
      }
      lines.add(eventFrame(end));
    }
    lines.add(page('LLAMADART_VALIDATION_RUN_END app-123'));
  }

  final Map<String, dynamic> manifest;
  final cases = <Map<String, dynamic>>[];
  final events = <Map<String, dynamic>>[];
  final lines = [page('LLAMADART_VALIDATION_RUN_START app-123')];
  String get log => lines.join('\n');

  Map<String, dynamic> grade(String? log) =>
      inspectPlacement(manifest, cases, log, journalEvents: events);
}

String eventFrame(Map<String, dynamic> event) => page(
  'LLAMADART_VALIDATION_EVENT ${event['sequence']} '
  '${sha256.convert(utf8.encode(jsonEncode(event)))}',
);

String page(String message) => 'WEB_CONSOLE v1 page A1 log / | $message';
String bridge(String id, String message) =>
    'WEB_CONSOLE v1 worker $id log $_bridge | $message';

Scenario chat() =>
    Scenario('chat-gguf-webgpu', ['C01.load', 'C09.reload', 'C12.recovery']);
Scenario decision() => Scenario('decision-gguf-webgpu', [
  'C01.load',
  'D01.head',
  'D03.logits',
  'D06.reload',
]);

void main() {
  for (final (profile, loads, layers) in [
    ('chat-gguf-webgpu', 3, '2/25'),
    ('decision-gguf-webgpu', 2, '29/29'),
  ]) {
    test('verifies the Chrome placement excerpt for $profile', () {
      final log = File(
        'test/fixtures/web_console/$profile.txt',
      ).readAsStringSync();
      const prefix = ' | LLAMADART_VALIDATION ';
      final lines = const LineSplitter().convert(log);
      final runId = lines
          .singleWhere(
            (line) => line.contains('LLAMADART_VALIDATION_RUN_START '),
          )
          .split(' ')
          .last;
      // The chat digest frames bind to the original JSONL bytes.
      final journalLines = profile == 'chat-gguf-webgpu'
          ? File(
              'test/fixtures/web_console/$profile.events.jsonl',
            ).readAsLinesSync()
          : [
              for (final line in lines)
                if (line.contains(prefix)) line.split(prefix).last,
            ];
      final events = [
        for (final line in journalLines)
          jsonDecode(line) as Map<String, dynamic>,
      ];
      final result = inspectPlacement(
        {
          'schema_version': 3,
          'run_id': runId,
          'environment': {'web': true},
          'profile': jsonDecode(
            File('assets/profiles/$profile.json').readAsStringSync(),
          ),
          'catalog': {'version': 31},
        },
        events.where((event) => event['type'] == 'case').toList(),
        lines
            .map(
              (line) => line.contains(prefix)
                  ? eventFrame(
                      jsonDecode(line.split(prefix).last)
                          as Map<String, dynamic>,
                    )
                  : line,
            )
            .join('\n'),
        journalEvents: events,
        journalEventDigests: {
          for (final (index, event) in events.indexed)
            event['sequence'] as int: sha256
                .convert(utf8.encode(journalLines[index]))
                .toString(),
        },
      );
      expect(result['verified'], isTrue, reason: '$result');
      expect(
        result['offload_records'],
        List.filled(loads, 'load_tensors: offloaded $layers layers to GPU'),
      );
    });
  }

  test('chat proves three WebGPU loads and reports partial offload', () {
    final run = chat();
    final placement = run.grade(run.log);
    expect(placement['verified'], isTrue, reason: '$placement');
    expect(placement['offload_records'], List.filled(3, _offload));
    expect(placement['adapter_vendors'], ['apple']);
  });

  test('decision proves both model loads and four head reservations', () {
    final run = decision();
    final placement = run.grade(run.log);
    expect(placement['verified'], isTrue, reason: '$placement');
  });

  for (final id in ['B1', 'B2', 'B3']) {
    test('rejects $id closing after compute and before its load case end', () {
      final run = chat();
      final closing = 'WEB_WORKER_CLOSED $id $_bridge';
      final log = run.log
          .replaceFirst(closing, '')
          .replaceFirst(
            bridge(id, _buffer),
            '${bridge(id, _buffer)}\n$closing',
          );
      expect(run.grade(log)['reason'], contains('was not open at the end'));
    });
  }

  test('rejects a replacement bridge worker with only a CPU buffer', () {
    final run = decision();
    final last = bridge('B4', _buffer);
    final index = run.lines.lastIndexOf(last);
    run.lines.insertAll(index + 1, [
      'WEB_WORKER_OPENED B5 $_bridge',
      bridge('B5', 'sched_reserve: CPU compute buffer size = 4.00 MiB'),
    ]);
    expect(
      run.grade(run.log)['reason'],
      contains('More than one bridge worker'),
    );
  });

  test('a late probe detach cannot contribute to the recovery load', () {
    final run = chat();
    final phase = run.events.singleWhere(
      (event) => event['type'] == 'load_start',
    );
    final index = run.lines.indexOf(eventFrame(phase));
    run.lines.insertAll(index, [
      'WEB_WORKER_OPENED B4 $_bridge',
      bridge('B4', _adapter),
    ]);
    run.lines.add('WEB_WORKER_CLOSED B4 $_bridge');
    expect(run.grade(run.log)['verified'], isTrue);
    run.lines.insert(index + 3, bridge('B4', _buffer));
    expect(
      run.grade(run.log)['reason'],
      contains('Missing-model probe produced'),
    );
  });

  for (final (marker, reason) in [
    ('WEB_MALFORMED_PLACEMENT', 'Malformed WebGPU placement'),
    ('WEB_RUNTIME_FAILURE', 'Web console reported fallback or device failure'),
  ]) {
    test('rejects a $marker frame even with complete placement', () {
      final run = chat();
      final index = run.lines.indexOf(bridge('B1', _buffer));
      run.lines.insert(index, bridge('B1', marker));
      expect(run.grade(run.log)['reason'], contains(reason));
    });
  }

  test('rejects journal event digests arriving out of order', () {
    final run = chat();
    final events = [
      {'type': 'cleanup', 'sequence': 99, 'status': 'PASS'},
      {'type': 'run_end', 'sequence': 100, 'cancelled': false},
    ];
    run.events.addAll(events);
    run.lines.insertAll(run.lines.length - 1, events.reversed.map(eventFrame));
    expect(
      run.grade(run.log)['reason'],
      contains('duplicated or out of order'),
    );
  });

  test('rejects overlapping case starts with increasing sequences', () {
    final run = chat();
    final reload = run.events.firstWhere(
      (event) =>
          event['case_id'] == 'C09.reload' && event['type'] == 'case_start',
    );
    final index = run.lines.indexOf(eventFrame(reload));
    final unclosed = {
      'type': 'case_start',
      'case_id': 'C08.cancel',
      'sequence': 3,
    };
    reload['sequence'] = 4;
    run.events.add(unclosed);
    run.lines.replaceRange(index, index + 1, [
      eventFrame(unclosed),
      eventFrame(reload),
    ]);
    expect(run.grade(run.log)['reason'], contains('case windows overlap'));
  });

  test('rejects a second missing-model probe before the recovery load', () {
    final run = chat();
    final phase = run.events.singleWhere(
      (event) => event['type'] == 'load_start',
    );
    final index = run.lines.indexOf(eventFrame(phase));
    run.lines.insertAll(index, [
      'WEB_WORKER_OPENED B4 $_bridge',
      'WEB_WORKER_CLOSED B4 $_bridge',
      'WEB_WORKER_OPENED B5 $_bridge',
      'WEB_WORKER_CLOSED B5 $_bridge',
    ]);
    expect(
      run.grade(run.log)['reason'],
      contains('More than one worker opened for the recovery probe'),
    );
  });

  test('rejects a recovery load_start during another case', () {
    final run = chat();
    final early = {
      'type': 'load_start',
      'case_id': 'C12.recovery',
      'sequence': 1,
    };
    run.events.add(early);
    run.lines.insert(
      run.lines.indexOf(eventFrame(run.cases.first)),
      eventFrame(early),
    );
    expect(
      run.grade(run.log)['reason'],
      contains('did not finish its missing-model probe'),
    );
  });

  test('rejects a case digest that contradicts the journal', () {
    final run = decision();
    final log = run.log;
    final digest = sha256.convert(utf8.encode(jsonEncode(run.events.first)));
    expect(run.grade(log)['verified'], isTrue);
    expect(
      run.grade(log.replaceFirst('$digest', '0' * 64))['reason'],
      contains('contradicts the journal'),
    );
  });

  test('rejects placement between cases even from an active bridge worker', () {
    final run = decision();
    final event = eventFrame(run.cases.first);
    final index = run.lines.indexOf(event);
    run.lines.insert(index + 1, bridge('B1', _buffer));
    expect(
      run.grade(run.log)['reason'],
      contains('outside its bridge worker and load window'),
    );
  });

  test('requires a finished decision-head case window in the capture', () {
    final run = decision();
    final start = run.events.firstWhere(
      (event) =>
          event['type'] == 'case_start' && event['case_id'] == 'D01.head',
    );
    final id = run.lines.indexOf(eventFrame(start));
    run.lines.removeRange(id, id + 3);
    expect(
      run.grade(run.log)['reason'],
      contains('every required case window'),
    );
  });

  test('requires load windows in profile order', () {
    final run = Scenario('chat-gguf-webgpu', [
      'C09.reload',
      'C01.load',
      'C12.recovery',
    ]);
    expect(run.grade(run.log)['reason'], contains('load order contradicts'));
  });

  test('rejects a previous head buffer delivered after its worker closed', () {
    final run = decision();
    final close = run.lines.indexOf('WEB_WORKER_CLOSED B1 $_bridge');
    expect(run.lines[close - 1], bridge('B1', _buffer));
    run.lines.insert(close + 1, run.lines.removeAt(close - 1));
    expect(
      run.grade(run.log)['reason'],
      contains('outside its bridge worker and load window'),
    );
  });

  test('projector placement requires separate model and projector buffers', () {
    final run = Scenario('qwen3vl-gguf-webgpu', [
      'C01.load',
      'C09.reload',
      'C12.recovery',
    ]);
    final log = run.log.replaceAllMapped(
      RegExp(
        r'(WEB_CONSOLE v1 worker B[123] log \S+ \| )sched_reserve:.*$',
        multiLine: true,
      ),
      (frame) => [
        'llama_context: constructing llama_context',
        'sched_reserve: reserving ...',
        _buffer,
        'sched_reserve: reserve took 1.00 ms',
        'load_hparams: projector: qwen3vl_merger',
        'mtmd_backends: using WebGPU: WebGPU backend',
        'mtmd_context: WebGPU compute buffer size = 8.00 MiB',
        'mtmd_context: CPU compute buffer size = 4.00 MiB',
      ].map((line) => '${frame[1]}$line').join('\n'),
    );
    final placement = run.grade(log);
    expect(placement['verified'], isTrue, reason: '$placement');
    expect(
      run.grade(
        log.replaceFirst(
          'mtmd_backends: using WebGPU: WebGPU',
          'mtmd_backends: using CPU',
        ),
      )['verified'],
      isFalse,
    );
  });
  final controls = <String, String Function(String)>{
    'empty log': (_) => '',
    'unframed native log': (_) => '$_adapter\n$_device\n$_offload\n$_buffer',
    'zero offload': (log) => log.replaceAll('2/25', '0/25'),
    'excess offload': (log) => log.replaceAll('2/25', '26/25'),
    'CPU-only buffers': (log) =>
        log.replaceAll('WebGPU compute', 'CPU compute'),
    'fallback warning': (log) =>
        '${page('WebGPU is unavailable; loading on the WebAssembly CPU runtime.')}\n$log'
            .replaceFirst(
              _offload,
              '$_offload\n${page('CPU fallback after WebGPU')}',
            ),
    'missing adapter': (log) => log
        .split('\n')
        .where((line) => !line.contains('adapter_info'))
        .join('\n'),
    'missing run end': (log) => log.substring(0, log.lastIndexOf('\n')),
    'cross-run capture': (log) => log.replaceAll('app-123', 'app-456'),
    'two concatenated runs': (log) => '$log\n$log',
    'out-of-window evidence': (log) => '${bridge('B1', _offload)}\n$log',
    'page spoof with matching worker URL': (log) =>
        log.replaceAll('v1 worker', 'v1 page'),
    'page message attempting newline injection': (log) =>
        log.replaceFirst(bridge('B1', _offload), page(bridge('B1', _offload))),
    'other worker': (log) => log.replaceAll(_bridge, '/other_worker.js'),
    'other origin': (log) => log.replaceAll(_bridge, '[external-origin]'),
    'zero buffer': (log) => log.replaceAll('4.00 MiB', '0.00 MiB'),
    'extra offload': (log) => log.replaceFirst(
      bridge('B1', _offload),
      '${bridge('B1', _offload)}\n${bridge('B1', _offload)}',
    ),
    'extra buffer': (log) => log.replaceFirst(
      bridge('B1', _buffer),
      '${bridge('B1', _buffer)}\n${bridge('B1', _buffer)}',
    ),
    'truncated case evidence': (log) =>
        log.replaceFirst(bridge('B3', _buffer), ''),
    'redistributed case evidence': (log) => log
        .replaceFirst(bridge('B3', _buffer), '')
        .replaceFirst(
          bridge('B1', _buffer),
          '${bridge('B1', _buffer)}\n${bridge('B1', _buffer)}',
        ),
    'contradictory journal event': (log) => log.replaceFirst(
      'LLAMADART_VALIDATION_EVENT 0 ',
      'LLAMADART_VALIDATION_EVENT 3 ',
    ),
    'lost case start': (log) => log
        .split('\n')
        .where((line) => !line.contains('LLAMADART_VALIDATION_EVENT 3 '))
        .join('\n'),
    'worker closes mid-load': (log) => log.replaceFirst(
      bridge('B3', _buffer),
      'WEB_WORKER_CLOSED B3 $_bridge',
    ),
  };
  for (final control in controls.entries) {
    test('rejects ${control.key}', () {
      final run = chat();
      expect(run.grade(control.value(run.log))['verified'], isFalse);
    });
  }

  for (final sentinel in [
    'WEB_CONSOLE_TRUNCATED 9000000',
    'WEB_CONSOLE_ERROR capture_failed',
  ]) {
    test('rejects $sentinel', () {
      final run = chat();
      final placement = run.grade('${run.log}\n$sentinel');
      expect(placement['verified'], isFalse);
      expect(
        placement['reason'],
        'Web console capture was truncated or failed',
      );
    });
  }

  for (final software in [
    'SwiftShader',
    'llvmpipe',
    'lavapipe',
    'Microsoft Basic Render Driver',
    'software',
    'virtual',
    'CPU',
  ]) {
    test('rejects a $software adapter even with a known vendor', () {
      final run = chat();
      final log = run.log.replaceFirst('metal-3', software);
      expect(run.grade(log)['verified'], isFalse);
    });
  }

  for (final note in [
    'gpu_unavailable:no_adapter',
    'generation_recovery_cpu_applied',
  ]) {
    test('rejects the runtime note $note', () {
      final run = chat();
      run.cases.first['diagnostics']['model_metadata'] = {
        'llamadart.webgpu.runtime_notes': note,
      };
      expect(
        run.grade(run.log)['reason'],
        contains('fallback or device failure'),
      );
    });
  }

  test('rejects an absent log, a native environment and CPU diagnostics', () {
    final run = chat();
    expect(run.grade(null)['verified'], isFalse);
    run.manifest['environment'] = {'web': false};
    expect(run.grade(run.log)['verified'], isFalse);
    run.manifest['environment'] = {'web': true};
    run.cases.first['diagnostics']['backend_name'] = 'WASM (Prototype bridge)';
    expect(run.grade(run.log)['reason'], contains('load diagnostics'));
  });

  test('rejects missing decision compute or a CPU decision head', () {
    final run = decision();
    final modelBuffersOnly = run.log
        .split('\n')
        .where((line) => !line.endsWith(_buffer))
        .join('\n')
        .replaceFirst(_offload, '$_offload\n${bridge('B1', _buffer)}')
        .replaceFirst(
          bridge('B4', _offload),
          '${bridge('B4', _offload)}\n${bridge('B4', _buffer)}',
        );
    expect(run.grade(modelBuffersOnly)['verified'], isFalse);
    run.cases[1]['device_name'] = 'CPU';
    expect(run.grade(run.log)['reason'], contains('Decision head'));
  });

  test('LiteRT-LM Web GPU has no placement proof', () {
    final run = chat();
    run.manifest['profile']['runtime'] = 'litert';
    run.manifest['profile']['backend'] = 'web_gpu';
    final placement = run.grade(run.log);
    expect(placement['placement'], 'unverified');
    expect(placement['verified'], isFalse);
    expect(
      placement['reason'],
      contains('LiteRT-LM Web exposes no native WebGPU placement log'),
    );
  });
}
