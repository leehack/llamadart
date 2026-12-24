@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/validation/host.dart';
import 'package:llamadart_validation/llamadart_validation.dart';

void main() {
  test('publishes run boundaries and a complete journal snapshot', () async {
    final console = globalContext.getProperty<JSObject>('console'.toJS);
    final log = console.getProperty<JSFunction>('log'.toJS);
    final messages = <String>[];
    console.setProperty(
      'log'.toJS,
      ((JSString value) {
        messages.add(value.toDart);
      }).toJS,
    );
    addTearDown(() => console.setProperty('log'.toJS, log));
    final host = createValidationHost();
    final journal = host as ValidationJournalExport;
    Object? snapshot() => globalContext
        .getProperty<JSObject>('__llamadartValidationLastRun'.toJS)
        .dartify();

    await host.start('app-123');
    expect(journal.hasJournal, isFalse);
    expect(snapshot(), {'runId': 'app-123', 'finished': false, 'journal': ''});
    await host.emit({'type': 'run_end', 'sequence': 0, 'cancelled': false});
    await host.finish();
    const event = '{"type":"run_end","sequence":0,"cancelled":false}';
    expect(journal.hasJournal, isTrue);
    expect(snapshot(), {
      'runId': 'app-123',
      'finished': true,
      'journal': event,
    });
    expect(messages, [
      'LLAMADART_VALIDATION_RUN_START app-123',
      'LLAMADART_VALIDATION $event',
      'LLAMADART_VALIDATION_RUN_END app-123',
    ]);
  });

  test('the Web host rejects decision profiles off WebGPU before any '
      'download', () async {
    for (final backend in ['cpu', 'metal']) {
      final id = 'decision-gguf-$backend';
      final profile = ValidationProfile.fromJson(<String, dynamic>{
        'schema_version': 1,
        'id': id,
        'runtime': 'gguf',
        'backend': backend,
        'model': {
          'id': 'laya-f16',
          'kind': 'decision',
          'filename': 'laya-F16.gguf',
          'revision': 'ce2afdc0a8766af56a29a22dcf4a781e1f5c7d3c',
          'url':
              'https://huggingface.co/fr0stbit3/laya-gguf/resolve/ce2afdc0a8766af56a29a22dcf4a781e1f5c7d3c/laya-F16.gguf',
          'sha256':
              'f10551bbe259518d7b00f2b9e5d101a1d6ac557e3f977322bfa875149dd5ddc9',
          'bytes': 791461088,
          'quantization': 'F16',
        },
        'decision': {
          'head': {
            'filename': 'laya-head.safetensors',
            'revision': 'ce2afdc0a8766af56a29a22dcf4a781e1f5c7d3c',
            'url':
                'https://huggingface.co/fr0stbit3/laya-gguf/resolve/ce2afdc0a8766af56a29a22dcf4a781e1f5c7d3c/laya-head.safetensors',
            'sha256':
                'c1ec428e034614c9373ebcf3fdc255d8eafcc04be9b2f0c2ffeef92bb1361b83',
            'bytes': 106052840,
          },
        },
        'selection': 'quick',
        'context_size': 512,
        'threads': 4,
      });
      await expectLater(
        createValidationHost().prepare(profile),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('decision-gguf-webgpu'),
          ),
        ),
        reason: id,
      );
    }
  });

  group('catalog 28 Web pack profiles', () {
    const litertRevision = 'e6687177e00897731e7716267eebd4eba0dde7c2';
    const vlRevision = 'ea6a11058182570be6436b9a2e4ee7f7b49f908d';
    Map<String, dynamic> lock(
      String revision,
      String filename,
      String sha256,
      int bytes, {
      String host = 'https://huggingface.co/locked',
    }) => {
      'filename': filename,
      'revision': revision,
      'sha256': sha256,
      'bytes': bytes,
      'url': '$host/resolve/$revision/$filename',
    };
    Map<String, dynamic> litert(String backend, {String? host}) => {
      'schema_version': 1,
      'id': 'chat-litert-$backend',
      'runtime': 'litert',
      'backend': backend,
      'model': {
        ...lock(
          litertRevision,
          'Qwen3-0.6B.litertlm',
          'c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108',
          613722264,
          host: host ?? 'https://huggingface.co/locked',
        ),
        'kind': 'chat',
      },
      if (const ['web_cpu', 'web_gpu'].contains(backend)) ...{
        'selection': 'focused',
        'focus_features': ['history', 'tools'],
        'enable_thinking': backend == 'web_cpu',
      },
    };
    Map<String, dynamic> vision(String backend, {String? host}) => {
      'schema_version': 1,
      'id': 'qwen3vl-gguf-$backend',
      'runtime': 'gguf',
      'backend': backend,
      'model': {
        ...lock(
          vlRevision,
          'Qwen3-VL-2B-Instruct-Q8_0.gguf',
          'b7802e29f71a9e5b5e3f83f613df898a2204342dcea71a231ea501d481813c39',
          1834427296,
          host: host ?? 'https://huggingface.co/locked',
        ),
        'kind': 'chat',
      },
      'projector': lock(
        vlRevision,
        'mmproj-Qwen3-VL-2B-Instruct-Q8_0.gguf',
        '69066c8f279ec85ff48ab4059f6ebba0d2932ca57667f2bbdac7d9805bca9e7b',
        445053056,
        host: host ?? 'https://huggingface.co/locked',
      ),
      'selection': 'focused',
      'focus_features': ['tool_result_media'],
      'context_size': 4096,
    };

    test('native LiteRT-LM and native media profiles stay refused', () async {
      await expectLater(
        createValidationHost().prepare(
          ValidationProfile.fromJson(litert('cpu')),
        ),
        throwsA(isA<UnsupportedError>()),
      );
      await expectLater(
        createValidationHost().prepare(
          ValidationProfile.fromJson(vision('cpu')),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    for (final (label, json) in [
      ('LiteRT-LM Web CPU', litert('web_cpu', host: 'https://127.0.0.1:1')),
      ('LiteRT-LM Web GPU', litert('web_gpu', host: 'https://127.0.0.1:1')),
      ('WebGPU media', vision('webgpu', host: 'https://127.0.0.1:1')),
    ]) {
      test('$label reaches locked-download verification', () async {
        Object? error;
        try {
          await createValidationHost().prepare(
            ValidationProfile.fromJson(json),
          );
        } catch (caught) {
          error = caught;
        }
        expect(error, isNotNull);
        expect(error, isNot(isA<UnsupportedError>()));
        expect(error, isNot(isA<LlamaUnsupportedException>()));
      });
    }
  });
}
