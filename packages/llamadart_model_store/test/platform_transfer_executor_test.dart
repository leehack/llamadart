@TestOn('vm')
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:llamadart_model_store/platform_transfers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const methods = MethodChannel('llamadart_model_store/transfers');
  const events = EventChannel('llamadart_model_store/transfer_events');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  PlatformException? failure;
  var supported = true;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    calls.clear();
    failure = null;
    supported = true;
    messenger.setMockMethodCallHandler(methods, (call) async {
      calls.add(call);
      if (call.method == 'isSupported') return supported;
      if (failure case final error?) throw error;
      if (call.method == 'statuses') {
        return [
          {
            'id': 'a',
            'state': 'completed',
            'receivedBytes': 3,
            'totalBytes': 3,
            'filePath': '/staged',
            'etag': '"v"',
            'lastModified': 'today',
          },
          {
            'id': 'b',
            'state': 'paused',
            'httpStatusCode': 401,
            'failureReason': 'why',
          },
        ];
      }
      return null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(methods, null);
    messenger.setMockStreamHandler(events, null);
  });

  test('is supported only where the platform says so', () async {
    expect(
      (await PlatformBackgroundTransferExecutor.create()).isSupported,
      isTrue,
    );
    supported = false;
    expect(
      (await PlatformBackgroundTransferExecutor.create()).isSupported,
      isFalse,
    );
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(
      (await PlatformBackgroundTransferExecutor.create()).isSupported,
      isFalse,
    );
    expect(calls, isEmpty);
  });

  test('passes the request to the platform', () async {
    final executor = await PlatformBackgroundTransferExecutor.create(
      requiresUnmeteredNetwork: true,
    );
    calls.clear();
    await executor.start(
      BackgroundTransferRequest(
        id: 'a',
        url: Uri.parse('https://models.test/m.gguf'),
        fileName: 'm.gguf',
        bearerToken: 'tok',
        headers: {'x': 'y'},
      ),
    );
    await executor.cancel('a');
    await executor.discard('a');
    expect(calls.map((c) => c.method), ['start', 'cancel', 'discard']);
    expect(calls.first.arguments, {
      'id': 'a',
      'url': 'https://models.test/m.gguf',
      'fileName': 'm.gguf',
      'bearerToken': 'tok',
      'headers': {'x': 'y'},
      'unmetered': true,
    });
  });

  test('maps statuses, with an unrecognized state as unknown', () async {
    final statuses = await (await PlatformBackgroundTransferExecutor.create())
        .statuses();
    expect(statuses.first.state, BackgroundTransferState.completed);
    expect(statuses.first.totalBytes, 3);
    expect(statuses.first.filePath, '/staged');
    expect(statuses.first.etag, '"v"');
    expect(statuses.first.lastModified, 'today');
    expect(statuses.last.state, BackgroundTransferState.unknown);
    expect(statuses.last.httpStatusCode, 401);
    expect(statuses.last.failureReason, 'why');
  });

  test('maps events to updates', () async {
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (_, sink) => sink.success(<String, Object?>{
          'id': 'a',
          'state': 'running',
          'receivedBytes': 7,
        }),
      ),
    );
    final executor = await PlatformBackgroundTransferExecutor.create();
    final status = await executor.updates.first;
    expect(status.state, BackgroundTransferState.running);
    expect(status.receivedBytes, 7);
  });

  test('executors share one event stream, in any order', () async {
    MockStreamHandlerEventSink? sink;
    var cancels = 0;
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (_, events) => sink = events,
        onCancel: (_) {
          cancels++;
          sink = null;
        },
      ),
    );
    final first = await PlatformBackgroundTransferExecutor.create();
    final second = await PlatformBackgroundTransferExecutor.create();
    Future<void> emit(int received) async {
      sink?.success(<String, Object?>{
        'id': 'a',
        'state': 'running',
        'receivedBytes': received,
      });
      await pumpEventQueue();
    }

    for (final (earlier, later) in [(first, second), (second, first)]) {
      final seen = <int>[];
      final alsoSeen = <int>[];
      final one = earlier.updates.listen((s) => seen.add(s.receivedBytes));
      final two = later.updates.listen((s) => alsoSeen.add(s.receivedBytes));
      await pumpEventQueue();
      await emit(1);
      expect(seen, [1]);
      expect(alsoSeen, [1]);
      // The other keeps receiving whichever stops listening first.
      await (earlier == first ? two : one).cancel();
      await emit(2);
      expect(earlier == first ? seen : alsoSeen, [1, 2]);
      await (earlier == first ? one : two).cancel();
      await pumpEventQueue();
    }
    expect(cancels, 2);
  });

  test('maps platform errors to llamadart exceptions', () async {
    final executor = await PlatformBackgroundTransferExecutor.create();
    failure = PlatformException(code: 'unsupported', message: 'no cleartext');
    await expectLater(
      executor.cancel('a'),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    failure = PlatformException(code: 'state', message: 'not visible');
    await expectLater(
      executor.cancel('a'),
      throwsA(isA<LlamaStateException>()),
    );
    failure = PlatformException(code: 'failed');
    await expectLater(executor.cancel('a'), throwsA(isA<PlatformException>()));
  });
}
