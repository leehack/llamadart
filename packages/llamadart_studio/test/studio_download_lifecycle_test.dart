import 'package:flutter/foundation.dart';
// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

import 'studio_widget_test_helpers.dart';

void main() {
  testWidgets('two pinned files keep the service alive through verification', (
    tester,
  ) async {
    const channel = MethodChannel('llamadart_studio/model_downloads');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <Map<Object?, Object?>>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setActive');
      calls.add(call.arguments as Map<Object?, Object?>);
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    final storage = ControllableDownloadStoragePort();
    final deps = await buildTestDeps(isMobile: true, storagePort: storage);
    addTearDown(deps.dispose);
    await _mountShell(tester, deps);

    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'cache-verification',
        stage: ModelDownloadTaskStage.verifying,
        userInitiated: true,
      ),
    );
    await tester.pump();
    expect(calls.single, _activity(true, 1));
    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'cache-verification',
        stage: ModelDownloadTaskStage.ready,
      ),
    );
    await tester.pump();
    calls.clear();

    for (final (stage, bytes) in const [
      (ModelDownloadTaskStage.downloading, 25),
      (ModelDownloadTaskStage.verifying, 50),
      (ModelDownloadTaskStage.downloading, 75),
      (ModelDownloadTaskStage.verifying, 100),
      (ModelDownloadTaskStage.ready, 100),
    ]) {
      storage.emitProgress(
        StudioModelDownloadProgress(
          modelId: 'pinned-model-with-companion',
          stage: stage,
          receivedBytes: bytes,
          totalBytes: 100,
          userInitiated: true,
        ),
      );
      await tester.pump();
    }
    expect(calls.map((call) => call['count']), <int>[1, 1, 1, 1, 0]);
    expect(calls.map((call) => call['hasDownloadingTransfer']), <bool>[
      true,
      false,
      true,
      false,
      false,
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Android tracks and cancels active user-started transfers', (
    tester,
  ) async {
    const channel = MethodChannel('llamadart_studio/model_downloads');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <Object?>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setActive');
      calls.add(call.arguments);
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    final storage = ControllableDownloadStoragePort();
    final deps = await buildTestDeps(isMobile: true, storagePort: storage);
    addTearDown(deps.dispose);
    await _mountShell(tester, deps);
    expect(calls, isEmpty);

    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'automatic',
        stage: ModelDownloadTaskStage.downloading,
        receivedBytes: 10,
        totalBytes: 100,
      ),
    );
    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'first',
        stage: ModelDownloadTaskStage.checkingCache,
        userInitiated: true,
      ),
    );
    await tester.pump();
    expect(calls, <Object?>[_activity(true, 0)]);

    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'first',
        stage: ModelDownloadTaskStage.downloading,
        receivedBytes: 20,
        totalBytes: 100,
        userInitiated: true,
      ),
    );
    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'second',
        stage: ModelDownloadTaskStage.downloading,
        userInitiated: true,
      ),
    );
    await tester.pump();
    expect(calls, <Object?>[
      _activity(true, 0),
      _activity(true, 1, percent: 20, hasDownloadingTransfer: true),
      _activity(true, 2, hasDownloadingTransfer: true),
    ]);

    await _sendAndroidAction(tester, channel, 'timedOut');
    expect(
      deps.modelHubController.state.downloadsByModelId['first']!.interrupted,
      isTrue,
    );
    expect(
      deps
          .modelHubController
          .state
          .downloadsByModelId['automatic']!
          .interrupted,
      isFalse,
    );
    expect(storage.cancelledModelIds, isEmpty);

    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'first',
        stage: ModelDownloadTaskStage.verifying,
        userInitiated: true,
      ),
    );
    await tester.pump();
    expect(calls.last, _activity(true, 2, hasDownloadingTransfer: true));

    await _sendAndroidAction(tester, channel, 'cancel');
    expect(storage.cancelledModelIds, <String>['first', 'second']);

    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'second',
        stage: ModelDownloadTaskStage.cancelled,
      ),
    );
    await tester.pump();
    expect(calls.last, _activity(true, 1));
    for (final id in <String>['automatic', 'first']) {
      storage.emitProgress(
        StudioModelDownloadProgress(
          modelId: id,
          stage: ModelDownloadTaskStage.ready,
        ),
      );
    }
    await tester.pump();
    expect(calls.last, _activity(false, 0));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Android emits one update per rounded download percentage', (
    tester,
  ) async {
    const channel = MethodChannel('llamadart_studio/model_downloads');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <Object?>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setActive');
      calls.add(call.arguments);
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    void emit(ControllableDownloadStoragePort storage, int bytes) {
      storage.emitProgress(
        StudioModelDownloadProgress(
          modelId: 'active-model',
          stage: ModelDownloadTaskStage.downloading,
          receivedBytes: bytes,
          totalBytes: 10000,
          userInitiated: true,
        ),
      );
    }

    final storage = ControllableDownloadStoragePort();
    final deps = await buildTestDeps(isMobile: true, storagePort: storage);
    addTearDown(deps.dispose);
    await _mountShell(tester, deps);
    for (final bytes in [2490, 2500, 2549]) {
      emit(storage, bytes);
      await tester.pump();
    }

    final replacement = ControllableDownloadStoragePort();
    final replacementDeps = await buildTestDeps(
      isMobile: true,
      storagePort: replacement,
    );
    addTearDown(replacementDeps.dispose);
    emit(replacement, 2549);
    await tester.pump();
    await _mountShell(tester, replacementDeps);

    for (final bytes in [2550, 2599]) {
      emit(replacement, bytes);
      await tester.pump();
    }
    expect(calls, [
      _activity(true, 1, percent: 25, hasDownloadingTransfer: true),
      _activity(true, 1, percent: 26, hasDownloadingTransfer: true),
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('non-Android Studio sends no download channel calls', (
    tester,
  ) async {
    const channel = MethodChannel('llamadart_studio/model_downloads');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    final storage = ControllableDownloadStoragePort();
    final deps = await buildTestDeps(isMobile: true, storagePort: storage);
    addTearDown(deps.dispose);
    await _mountShell(tester, deps);
    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'user-transfer',
        stage: ModelDownloadTaskStage.downloading,
        userInitiated: true,
      ),
    );
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(calls, isEmpty);
  });

  testWidgets('resuming Studio retries an interruption from the background', (
    tester,
  ) async {
    final storage = _ResumableStorage();
    final deps = await buildTestDeps(storagePort: storage);
    addTearDown(deps.dispose);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _mountShell(tester, deps);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'interrupted',
        stage: ModelDownloadTaskStage.failed,
        interrupted: true,
      ),
    );
    await tester.pump();
    expect(storage.resumed, isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(storage.resumed, <String>['interrupted']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

Map<String, Object?> _activity(
  bool keepScreenOn,
  int count, {
  int? percent,
  bool hasDownloadingTransfer = false,
}) => <String, Object?>{
  'keepScreenOn': keepScreenOn,
  'count': count,
  'percent': percent,
  'hasDownloadingTransfer': hasDownloadingTransfer,
};

Future<void> _sendAndroidAction(
  WidgetTester tester,
  MethodChannel channel,
  String method,
) => tester.binding.defaultBinaryMessenger.handlePlatformMessage(
  channel.name,
  channel.codec.encodeMethodCall(MethodCall(method)),
  null,
);

Future<void> _mountShell(WidgetTester tester, StudioDependencies deps) =>
    tester.pumpWidget(
      StudioScope(
        deps: deps,
        child: MaterialApp(
          theme: StudioTheme.dark(),
          home: const StudioShellScreen(),
        ),
      ),
    );

class _ResumableStorage extends ControllableDownloadStoragePort
    implements StudioResumableModelStoragePort {
  final resumed = <String>[];

  @override
  Future<ResolvedModelAssets?> resumeInterruptedDownload(String modelId) async {
    resumed.add(modelId);
    return null;
  }
}
