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
  testWidgets('Android keeps the screen on until all downloads settle', (
    tester,
  ) async {
    const channel = MethodChannel('llamadart_studio/model_downloads');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <bool>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setActive');
      calls.add(call.arguments as bool);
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
        modelId: 'first',
        stage: ModelDownloadTaskStage.downloading,
      ),
    );
    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'second',
        stage: ModelDownloadTaskStage.checkingCache,
      ),
    );
    await tester.pump();
    expect(calls, <bool>[true]);

    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'first',
        stage: ModelDownloadTaskStage.ready,
      ),
    );
    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'second',
        stage: ModelDownloadTaskStage.verifying,
      ),
    );
    await tester.pump();
    expect(calls, <bool>[true]);

    storage.emitProgress(
      const StudioModelDownloadProgress(
        modelId: 'second',
        stage: ModelDownloadTaskStage.cancelled,
      ),
    );
    await tester.pump();
    expect(calls, <bool>[true, false]);
    await tester.pumpWidget(const SizedBox.shrink());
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
