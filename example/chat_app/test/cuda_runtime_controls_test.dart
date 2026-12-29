import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_controller.dart';
import 'package:llamadart_chat_example/widgets/cuda_runtime_controls.dart';

import 'support/fake_cuda_runtime.dart';

void main() {
  testWidgets('shows why CUDA is unavailable and can check again', (
    tester,
  ) async {
    final runtime = FakeCudaRuntime()
      ..hostError = LlamaUnsupportedException('No NVIDIA GPU was found.');
    await _showControls(tester, runtime);
    expect(find.text('Unavailable. No NVIDIA GPU was found.'), findsOneWidget);
    expect(find.text('Download CUDA runtime'), findsNothing);
    expect(runtime.installs, 0);

    runtime.hostError = null;
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(find.text('Available to download (768.0 MiB).'), findsOneWidget);
    expect(runtime.installs, 0);
  });

  testWidgets('consent precedes download and typed failures offer retry', (
    tester,
  ) async {
    final runtime = FakeCudaRuntime();
    Uri? launched;
    await _showControls(
      tester,
      runtime,
      openLicense: (uri) async {
        launched = uri;
        return true;
      },
    );

    await tester.tap(find.text('Download CUDA runtime'));
    await tester.pumpAndSettle();
    expect(find.text(runtime.download.licenseNotice), findsOneWidget);
    expect(find.text('NVIDIA CUDA Toolkit EULA'), findsOneWidget);
    expect(runtime.installs, 0);
    await tester.tap(find.text('NVIDIA CUDA Toolkit EULA'));
    await tester.pump();
    expect(launched, runtime.download.licenseUrl);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(runtime.installs, 0);

    await _confirm(tester, 'Download CUDA runtime');
    expect(runtime.installs, 1);
    expect(find.text('Downloading CUDA runtime…'), findsOneWidget);
    runtime.report(LlamaCppCudaRuntimeStage.downloading);
    await tester.pump();
    expect(find.text('Downloading CUDA runtime 50%'), findsOneWidget);
    runtime.report(LlamaCppCudaRuntimeStage.extracting);
    await tester.pump();
    expect(find.text('Extracting CUDA runtime 50%'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.5,
    );

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(runtime.token!.isCancelled, isTrue);
    expect(find.text('Cancelling…'), findsOneWidget);
    runtime.pending!.completeError(LlamaStateException('Cancelled'));
    await tester.pumpAndSettle();
    expect(find.text('Available to download (768.0 MiB).'), findsOneWidget);

    await _confirm(tester, 'Download CUDA runtime');
    runtime.pending!.completeError(
      LlamaCppCudaRuntimeException(
        'Network error',
        reason: LlamaCppCudaRuntimeFailure.network,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Check your network connection and retry'),
      findsOneWidget,
    );
    await _confirm(tester, 'Retry');
    expect(runtime.installs, 3);
    runtime.pending!.complete(FakeCudaRuntime.installation);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Installed (1.00 GiB). Choose CUDA'),
      findsOneWidget,
    );
    expect(find.textContaining('load or reload a GGUF model'), findsOneWidget);
  });

  testWidgets('installed runtime shows in-use failure and retries removal', (
    tester,
  ) async {
    final runtime = FakeCudaRuntime()
      ..stored = FakeCudaRuntime.installation
      ..removeError = LlamaCppCudaRuntimeException(
        'Runtime in use',
        reason: LlamaCppCudaRuntimeFailure.inUse,
      );
    await _showControls(tester, runtime);
    expect(find.textContaining('Installed (1.00 GiB)'), findsOneWidget);
    await _openRemoval(tester, 'Remove CUDA runtime');
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(runtime.removes, 0);
    await _openRemoval(tester, 'Remove CUDA runtime');
    expect(runtime.removes, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(runtime.removes, 0);
    await _openRemoval(tester, 'Remove CUDA runtime');
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.textContaining('The CUDA runtime is in use'), findsOneWidget);
    expect(find.textContaining('restart this app'), findsOneWidget);
    expect(runtime.stored, FakeCudaRuntime.installation);

    runtime.removeError = null;
    await _openRemoval(tester, 'Retry');
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Available to download (768.0 MiB).'), findsOneWidget);
    expect(runtime.stored, isNull);
    expect(runtime.installs, 0);
  });

  testWidgets('bundled CUDA hides download and older runtimes can be removed', (
    tester,
  ) async {
    final runtime = FakeCudaRuntime()
      ..bundled = true
      ..older.add(FakeCudaRuntime.olderInstallation);
    await _showControls(tester, runtime);
    expect(
      find.textContaining('uses the bundled CUDA runtime'),
      findsOneWidget,
    );
    expect(find.text('Download CUDA runtime'), findsNothing);
    expect(
      find.text('Older CUDA runtime older-tag (768.0 MiB).'),
      findsOneWidget,
    );
    await _openRemoval(tester, 'Remove older-tag');
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(runtime.older, isEmpty);
    expect(find.text('Remove older-tag'), findsNothing);
    expect(runtime.checks, 0);
  });

  testWidgets('an in-use older runtime leaves the current download available', (
    tester,
  ) async {
    final runtime = FakeCudaRuntime()
      ..older.add(FakeCudaRuntime.olderInstallation)
      ..removeError = LlamaCppCudaRuntimeException(
        'Runtime in use',
        reason: LlamaCppCudaRuntimeFailure.inUse,
      );
    await _showControls(tester, runtime);
    await _openRemoval(tester, 'Remove older-tag');
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Download CUDA runtime'), findsOneWidget);
    expect(find.text('Available to download (768.0 MiB).'), findsOneWidget);
  });

  testWidgets(
    'confirming download waits for a check that started with the dialog open',
    (tester) async {
      final runtime = FakeCudaRuntime();
      final controller = await _showControls(tester, runtime);
      await tester.tap(find.text('Download CUDA runtime'));
      await tester.pumpAndSettle();
      runtime.hostWait = Completer<void>();
      final checking = controller.refresh();
      await tester.tap(find.text('Download'));
      await tester.pumpAndSettle();
      expect(runtime.installs, 0);
      expect(find.text('Checking CUDA availability…'), findsOneWidget);
      runtime.hostWait!.complete();
      await checking;
      await tester.pump();
      expect(runtime.installs, 1);
      runtime.pending!.complete(FakeCudaRuntime.installation);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'confirming removal waits for a check that started with the dialog open',
    (tester) async {
      final runtime = FakeCudaRuntime()..stored = FakeCudaRuntime.installation;
      final controller = await _showControls(tester, runtime);
      await _openRemoval(tester, 'Remove CUDA runtime');
      runtime.hostWait = Completer<void>();
      final checking = controller.refresh();
      await tester.tap(find.text('Remove'));
      await tester.pumpAndSettle();
      expect(runtime.removes, 0);
      expect(find.text('Checking CUDA availability…'), findsOneWidget);
      runtime.hostWait!.complete();
      await checking;
      await tester.pumpAndSettle();
      expect(runtime.removes, 1);
      expect(runtime.stored, isNull);
    },
  );
}

Future<CudaRuntimeController> _showControls(
  WidgetTester tester,
  FakeCudaRuntime runtime, {
  Future<bool> Function(Uri)? openLicense,
}) async {
  final controller = runtime.createController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: openLicense == null
            ? CudaRuntimeControls(controller: controller)
            : CudaRuntimeControls(
                controller: controller,
                openLicense: openLicense,
              ),
      ),
    ),
  );
  if (runtime.bundled != true) {
    final status = find.ancestor(
      of: find.text('Checking CUDA availability…'),
      matching: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.liveRegion == true,
      ),
    );
    expect(status, findsOneWidget);
  }
  await controller.ready;
  await tester.pumpAndSettle();
  return controller;
}

Future<void> _openRemoval(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
  expect(
    find.textContaining('Other llamadart apps on this PC share'),
    findsOneWidget,
  );
}

Future<void> _confirm(WidgetTester tester, String openLabel) async {
  await tester.tap(find.text(openLabel));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Download'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}
