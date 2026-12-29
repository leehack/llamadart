import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart'
    show
        GpuBackend,
        LlamaEngineCapabilities,
        LlamaModelException,
        LlamaRuntime,
        ModelCacheEntryInUseException,
        ModelDownloadTaskStage;
import 'package:llamadart_chat_example/models/chat_settings.dart';
import 'package:llamadart_chat_example/models/downloadable_model.dart';
import 'package:llamadart_chat_example/providers/chat_provider.dart';
import 'package:llamadart_chat_example/screens/manage_models_screen.dart';
import 'package:llamadart_chat_example/services/chat_service.dart';
import 'package:llamadart_chat_example/services/model_download_ui_controller.dart';
import 'package:llamadart_chat_example/services/model_service_base.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mocks.dart';
import 'support/fake_cuda_runtime.dart';

// Web caches models in the browser with its own catalog, platform filter and
// labels, so tests of the native download flow skip there.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('backend settings hide the CUDA download without a runtime', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await _pumpScreen(tester, modelService: _HoldingModelService(), models: []);
    await _tapVisible(tester, find.text('Model parameters'));
    await tester.pumpAndSettle();
    expect(find.text('Preferred backend'), findsOneWidget);
    expect(find.text('CUDA runtime'), findsNothing);
    expect(_backendChoices(tester), isNot(contains(GpuBackend.cuda)));
  });

  testWidgets(
    'backend settings offer CUDA only after the runtime is installed',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final runtime = FakeCudaRuntime();
      final controller = runtime.createController();
      final provider = ChatProvider(
        chatService: ChatService(
          engine: MockLlamaEngine(),
          cudaRuntime: controller,
        ),
        settingsService: MockSettingsService(),
      );
      addTearDown(provider.dispose);
      await _pumpScreen(
        tester,
        modelService: _HoldingModelService(),
        models: [],
        provider: provider,
      );
      await _tapVisible(tester, find.text('Model parameters'));
      await tester.pumpAndSettle();
      expect(find.text('CUDA runtime'), findsOneWidget);
      expect(_backendChoices(tester), isNot(contains(GpuBackend.cuda)));

      final installing = controller.install();
      runtime.pending!.complete(FakeCudaRuntime.installation);
      await installing;
      await tester.pumpAndSettle();
      expect(_backendChoices(tester), contains(GpuBackend.cuda));
      await provider.updatePreferredBackend(GpuBackend.cuda);
      await tester.pumpAndSettle();
      expect(_backendDropdown(tester).value, GpuBackend.cuda);

      await controller.remove();
      await tester.pumpAndSettle();
      expect(provider.preferredBackend, GpuBackend.cuda);
      expect(_backendDropdown(tester).value, GpuBackend.cuda);
      expect(
        _backendDropdown(
          tester,
        ).items!.singleWhere((item) => item.value == GpuBackend.cuda).enabled,
        isFalse,
      );
      await tester.pump(const Duration(milliseconds: 250));
    },
  );

  group('ManageModelsScreen deferred bridge cache scan', () {
    testWidgets('shows models before readiness and rescans once', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final model = _remoteModel();
      final service = _DeferredBridgeModelService();

      await _pumpScreen(tester, modelService: service, models: [model]);

      expect(find.text(model.name), findsOneWidget);
      expect(find.text('Downloaded'), findsNothing);
      expect(service.scans, 1);
      expect(service.waits, 1);

      service.downloadedFiles.add(model.filename);
      service.readiness.complete(true);
      await tester.pumpAndSettle();

      expect(service.scans, 2);
      expect(service.waits, 1);
      expect(find.text('Downloaded'), findsOneWidget);
    }, skip: kIsWeb);

    for (final disposeBeforeReady in [false, true]) {
      testWidgets(
        disposeBeforeReady
            ? 'does not rescan after disposal'
            : 'does not rescan when bridge loading fails',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final service = _DeferredBridgeModelService();
          await _pumpScreen(
            tester,
            modelService: service,
            models: [_remoteModel()],
          );
          expect(service.waits, 1);
          if (disposeBeforeReady) {
            await tester.pumpWidget(const SizedBox());
          }

          service.readiness.complete(disposeBeforeReady);
          await tester.pumpAndSettle();

          expect(service.scans, 1);
          expect(tester.takeException(), isNull);
        },
        skip: kIsWeb,
      );
    }
  });

  group('ManageModelsScreen model download controller wiring', () {
    testWidgets('focus request reveals and highlights the active model', (
      tester,
    ) async {
      final model = _remoteModel();
      SharedPreferences.setMockInitialValues({});

      await _pumpScreen(
        tester,
        modelService: _HoldingModelService(),
        models: [model],
        showModelLibraryInitially: false,
        focusModelFilename: model.filename,
        focusRequestId: 1,
      );

      expect(find.text('Model library'), findsOneWidget);
      final highlightedCard = find.byKey(
        ValueKey('model-card-highlight-${model.filename}'),
      );
      expect(highlightedCard, findsOneWidget);
      final container = tester.widget<AnimatedContainer>(highlightedCard);
      final decoration = container.decoration! as BoxDecoration;
      expect(decoration.border, isNotNull);
    });

    testWidgets('uncached custom model can be removed from library', (
      tester,
    ) async {
      final model = _remoteModel();
      SharedPreferences.setMockInitialValues({
        'custom_hf_models_v1': [
          jsonEncode({
            'name': model.name,
            'description': model.description,
            'url': model.url,
            'filename': model.filename,
            'sizeBytes': model.sizeBytes,
          }),
        ],
      });

      await _pumpScreen(
        tester,
        modelService: _HoldingModelService(),
        models: const [],
      );

      expect(find.text(model.name), findsOneWidget);
      await tester.tap(find.byTooltip('Model actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from library'));
      await tester.pumpAndSettle();

      expect(find.text('Remove from library?'), findsOneWidget);
      expect(find.text('Delete files & remove'), findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();

      expect(find.text(model.name), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('custom_hf_models_v1'), isEmpty);
    });

    testWidgets('built-in ASR replaces a stale custom entry by filename', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final asr = DownloadableModel.defaultModels.singleWhere(
          (model) => model.name == 'Qwen3-ASR 0.6B',
        );
        SharedPreferences.setMockInitialValues({
          'custom_hf_models_v1': <String>[
            jsonEncode(<String, Object>{
              'name': 'Old custom ASR',
              'description': 'Temporary entry used before the built-in preset.',
              'url': 'https://example.com/old-asr.gguf',
              'filename': asr.filename,
              'sizeBytes': asr.sizeBytes,
            }),
          ],
        });

        await _pumpScreen(
          tester,
          modelService: _HoldingModelService(
            downloadedFiles: <String>{asr.filename},
          ),
          models: <DownloadableModel>[asr],
        );

        expect(find.text(asr.name), findsOneWidget);
        expect(find.text('Old custom ASR'), findsNothing);
        expect(find.text('Downloaded'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }, skip: kIsWeb);

    for (final platform in <TargetPlatform>[
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.linux,
    ]) {
      testWidgets('Qwen3-ASR is available on native ${platform.name}', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = platform;
        try {
          final asr = DownloadableModel.defaultModels.singleWhere(
            (model) => model.name == 'Qwen3-ASR 0.6B',
          );
          SharedPreferences.setMockInitialValues({});

          await _pumpScreen(
            tester,
            modelService: _HoldingModelService(),
            models: <DownloadableModel>[asr],
          );

          expect(find.text(asr.name), findsOneWidget);
          expect(find.text('All platforms'), findsOneWidget);
          expect(find.text('Download Model + Projector'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }, skip: kIsWeb);
    }

    testWidgets('selected multimodal model waits for models directory', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final directory = Completer<String>();
      final model = _remoteVisionModel();
      final provider = ChatProvider(
        chatService: MockChatService(),
        settingsService: MockSettingsService(),
        modelService: _HoldingModelService(),
        initialSettings: ChatSettings(modelPath: '/models/${model.filename}'),
      );
      addTearDown(provider.dispose);

      await _pumpScreen(
        tester,
        modelService: _HoldingModelService(
          modelsDirectoryFuture: directory.future,
        ),
        models: [model],
        provider: provider,
        settle: false,
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      directory.complete('/models');
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text(model.name), findsOneWidget);
    }, skip: kIsWeb);

    testWidgets('desktop-only presets are hidden on mobile', (tester) async {
      final mobileModel = _remoteModel();
      const desktopModel = DownloadableModel(
        name: 'Desktop Test Model',
        description: 'Large fake desktop model.',
        url: 'https://example.com/desktop.gguf',
        filename: 'desktop.gguf',
        sizeBytes: 20,
        availability: ModelAvailability.nativeDesktop,
      );

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        SharedPreferences.setMockInitialValues({});
        await _pumpScreen(
          tester,
          modelService: _HoldingModelService(),
          models: [mobileModel, desktopModel],
        );

        expect(find.text(mobileModel.name), findsOneWidget);
        expect(find.text(desktopModel.name), findsNothing);

        await tester.tap(find.widgetWithText(ChoiceChip, 'Desktop'));
        await tester.pumpAndSettle();
        expect(find.text(desktopModel.name), findsOneWidget);
        expect(find.text('Available on desktop'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        await _pumpScreen(
          tester,
          modelService: _HoldingModelService(),
          models: [mobileModel, desktopModel],
        );

        expect(find.text(desktopModel.name), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }, skip: kIsWeb);

    testWidgets('downloaded models are promoted ahead of catalog order', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final available = _remoteModel();
      final downloaded = _secondRemoteModel();

      await _pumpScreen(
        tester,
        modelService: _HoldingModelService(
          downloadedFiles: {downloaded.filename},
        ),
        models: [available, downloaded],
      );

      expect(find.text('1 downloaded · 2 total'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(downloaded.name)).dy,
        lessThan(tester.getTopLeft(find.text(available.name)).dy),
      );
      expect(find.text('Downloaded'), findsOneWidget);
    }, skip: kIsWeb);

    testWidgets('platform and capability search narrow the model library', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        SharedPreferences.setMockInitialValues({});
        final general = _remoteModel();
        final vision = _remoteVisionModel();
        const native = DownloadableModel(
          name: 'Native Specialist',
          description: 'Native-only model.',
          url: 'https://example.com/native.gguf',
          filename: 'native.gguf',
          sizeBytes: 20,
          availability: ModelAvailability.native,
        );
        const desktop = DownloadableModel(
          name: 'Desktop Specialist',
          description: 'Large desktop-only model.',
          url: 'https://example.com/desktop.gguf',
          filename: 'desktop.gguf',
          sizeBytes: 20,
          availability: ModelAvailability.nativeDesktop,
        );

        await _pumpScreen(
          tester,
          modelService: _HoldingModelService(),
          models: [general, vision, native, desktop],
        );

        expect(find.widgetWithText(ChoiceChip, 'All'), findsOneWidget);
        expect(find.widgetWithText(ChoiceChip, 'Mobile'), findsOneWidget);
        expect(find.widgetWithText(ChoiceChip, 'Web'), findsOneWidget);
        expect(find.widgetWithText(ChoiceChip, 'Desktop'), findsOneWidget);
        expect(find.text(native.name), findsOneWidget);
        expect(find.text(desktop.name), findsOneWidget);

        await tester.tap(find.widgetWithText(ChoiceChip, 'Web'));
        await tester.pumpAndSettle();
        expect(find.text(general.name), findsOneWidget);
        expect(find.text(native.name), findsNothing);
        expect(find.text(desktop.name), findsNothing);

        await tester.tap(find.widgetWithText(ChoiceChip, 'Mobile'));
        await tester.pumpAndSettle();
        expect(find.text(native.name), findsOneWidget);
        expect(find.text(desktop.name), findsNothing);

        await tester.tap(find.widgetWithText(ChoiceChip, 'Desktop'));
        await tester.pumpAndSettle();
        expect(find.text(native.name), findsOneWidget);
        expect(find.text(desktop.name), findsOneWidget);

        await tester.tap(find.widgetWithText(ChoiceChip, 'Mobile'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).first, 'vision');
        await tester.pump();
        expect(find.text(vision.name), findsOneWidget);
        expect(find.text(general.name), findsNothing);

        await tester.tap(find.byTooltip('Clear model search'));
        await tester.pump();
        expect(find.text(general.name), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }, skip: kIsWeb);

    testWidgets('desktop search uses native capability profile', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      const desktopAudio = DownloadableModel(
        name: 'Desktop Audio Model',
        description: 'Desktop model with native-only audio.',
        url: 'https://example.com/desktop-audio.gguf',
        filename: 'desktop-audio.gguf',
        sizeBytes: 20,
        availability: ModelAvailability.nativeDesktop,
        supportsAudio: true,
        webSupportsAudio: false,
      );
      const desktopAsr = DownloadableModel(
        name: 'Desktop ASR Model',
        description: 'Desktop model with speech recognition.',
        url: 'https://example.com/desktop-asr.gguf',
        filename: 'desktop-asr.gguf',
        sizeBytes: 20,
        availability: ModelAvailability.nativeDesktop,
        supportsAudio: true,
        supportsSpeechToText: true,
      );
      const desktopTts = DownloadableModel(
        name: 'Desktop TTS Model',
        description: 'Desktop model with speech synthesis.',
        url: 'https://example.com/desktop-tts.gguf',
        filename: 'desktop-tts.gguf',
        sizeBytes: 20,
        availability: ModelAvailability.nativeDesktop,
        supportsTextToSpeech: true,
      );

      await _pumpScreen(
        tester,
        modelService: _HoldingModelService(),
        models: const [desktopAudio, desktopAsr, desktopTts],
      );

      await tester.tap(find.widgetWithText(ChoiceChip, 'Desktop'));
      await tester.enterText(find.byType(TextField).first, 'audio');
      await tester.pump();

      expect(find.text(desktopAudio.name), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'stt');
      await tester.pump();

      expect(find.text(desktopAsr.name), findsOneWidget);
      expect(find.text(desktopAudio.name), findsNothing);

      await tester.enterText(find.byType(TextField).first, 'speech-to-text');
      await tester.pump();
      expect(find.text(desktopAsr.name), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'speech to text');
      await tester.pump();
      expect(find.text(desktopAsr.name), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'text-to-speech');
      await tester.pump();
      expect(find.text(desktopTts.name), findsOneWidget);
      expect(find.text(desktopAsr.name), findsNothing);

      await tester.enterText(find.byType(TextField).first, 'tts');
      await tester.pump();
      expect(find.text(desktopTts.name), findsOneWidget);
    });

    testWidgets('pause button cancels the active controller download', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteModel();
        final modelService = _HoldingModelService();

        await _pumpScreen(tester, modelService: modelService, models: [model]);

        expect(find.text(model.name), findsOneWidget);
        expect(find.text('Download'), findsOneWidget);

        await _tapVisible(tester, find.text('Download'));
        await modelService.downloadStarted.future.timeout(_testTimeout);
        await tester.pump();

        expect(modelService.downloadCalls, 1);
        expect(find.text('Downloading model'), findsOneWidget);
        expect(find.text('25%'), findsOneWidget);
        expect(find.textContaining('Keep the app open'), findsOneWidget);

        await _tapVisible(tester, find.byTooltip('Pause Download'));
        await tester.pump(const Duration(milliseconds: 150));
        await modelService.downloadCancelled.future.timeout(_testTimeout);
        await tester.pump();

        expect(modelService.lastCancelToken?.isCancelled, isTrue);
        expect(find.text('Paused'), findsOneWidget);
        expect(find.text('25%'), findsOneWidget);
        expect(find.text('Resume Download'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }, skip: kIsWeb);

    testWidgets(
      'mobile lifecycle pause does not deliberately cancel downloads',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteModel();
        final modelService = _HoldingModelService();

        await _pumpScreen(tester, modelService: modelService, models: [model]);

        await _tapVisible(tester, find.text('Download'));
        await modelService.downloadStarted.future.timeout(_testTimeout);
        await tester.pump();

        final state = tester.state(find.byType(ManageModelsScreen)) as dynamic;
        state.didChangeAppLifecycleState(AppLifecycleState.paused);
        await tester.pump(const Duration(milliseconds: 150));

        expect(modelService.lastCancelToken?.isCancelled, isFalse);
        expect(modelService.downloadCancelled.isCompleted, isFalse);
        expect(find.text('Downloading model'), findsOneWidget);
        expect(find.text('25%'), findsOneWidget);

        state.didChangeAppLifecycleState(AppLifecycleState.hidden);
        await tester.pump(const Duration(milliseconds: 150));

        expect(modelService.lastCancelToken?.isCancelled, isFalse);
        expect(modelService.downloadCancelled.isCompleted, isFalse);
        expect(find.text('Downloading model'), findsOneWidget);
        expect(find.text('25%'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 150));
        await modelService.downloadCancelled.future.timeout(_testTimeout);
      },
      skip: kIsWeb,
    );

    testWidgets('mobile download guidance is hidden on desktop platforms', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteModel();
        final modelService = _HoldingModelService();

        await _pumpScreen(tester, modelService: modelService, models: [model]);

        await _tapVisible(tester, find.text('Download'));
        await modelService.downloadStarted.future.timeout(_testTimeout);
        await tester.pump();

        expect(find.text('Downloading model'), findsOneWidget);
        expect(find.text('25%'), findsOneWidget);
        expect(find.textContaining('Keep the app open'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 150));
        await modelService.downloadCancelled.future.timeout(_testTimeout);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }, skip: kIsWeb);

    testWidgets('cancel and discard reports a paused cancellation', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final model = _remoteModel();
      final modelService = _HoldingModelService();

      await _pumpScreen(tester, modelService: modelService, models: [model]);

      await _tapVisible(tester, find.text('Download'));
      await modelService.downloadStarted.future.timeout(_testTimeout);
      await tester.pump();

      await _tapVisible(tester, find.byTooltip('Cancel & Discard'));
      await tester.pump(const Duration(milliseconds: 150));
      await modelService.downloadCancelled.future.timeout(_testTimeout);
      await tester.pump();

      expect(modelService.lastCancelToken?.isCancelled, isTrue);
      expect(find.text('Download paused: ${model.name}'), findsOneWidget);
      expect(find.text('Download failed. Please retry.'), findsNothing);
    }, skip: kIsWeb);

    testWidgets('disposing the screen cancels active controller downloads', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final modelService = _HoldingModelService();

      await _pumpScreen(
        tester,
        modelService: modelService,
        models: [_remoteModel()],
      );

      await _tapVisible(tester, find.text('Download'));
      await modelService.downloadStarted.future.timeout(_testTimeout);
      await tester.pump();

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 150));
      await modelService.downloadCancelled.future.timeout(_testTimeout);

      expect(modelService.lastCancelToken?.isCancelled, isTrue);
    }, skip: kIsWeb);

    testWidgets(
      'app-owned download continues when the transient screen is replaced',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteModel();
        final modelService = _HoldingModelService();
        final downloadUi = ModelDownloadUiController();
        addTearDown(downloadUi.dispose);

        await _pumpScreen(
          tester,
          modelService: modelService,
          models: [model],
          downloadUiController: downloadUi,
        );

        await _tapVisible(tester, find.text('Download'));
        await modelService.downloadStarted.future.timeout(_testTimeout);
        await tester.pump();

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 150));

        expect(modelService.lastCancelToken?.isCancelled, isFalse);
        expect(modelService.downloadCancelled.isCompleted, isFalse);

        await _pumpScreen(
          tester,
          modelService: modelService,
          models: [model],
          downloadUiController: downloadUi,
        );

        expect(find.text('Downloading model'), findsOneWidget);
        expect(find.text('25%'), findsOneWidget);

        String? finishedFilename;
        final finishedSubscription = downloadUi.downloadsFinished.listen(
          (filename) => finishedFilename = filename,
        );
        addTearDown(finishedSubscription.cancel);
        await _tapVisible(tester, find.byTooltip('Pause Download'));
        await tester.pump(const Duration(milliseconds: 150));
        await modelService.downloadCancelled.future.timeout(_testTimeout);
        expect(finishedFilename, model.filename);
      },
      skip: kIsWeb,
    );

    testWidgets(
      'replacement screen refreshes when app-owned download completes',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteModel();
        final modelService = _HoldingModelService();
        final downloadUi = ModelDownloadUiController();
        addTearDown(downloadUi.dispose);

        await _pumpScreen(
          tester,
          modelService: modelService,
          models: [model],
          downloadUiController: downloadUi,
        );

        await _tapVisible(tester, find.text('Download'));
        await modelService.downloadStarted.future.timeout(_testTimeout);
        await tester.pump();

        await _pumpScreen(
          tester,
          modelService: modelService,
          models: [model],
          downloadUiController: downloadUi,
        );
        expect(find.text('Downloading model'), findsOneWidget);

        String? finishedFilename;
        final finishedSubscription = downloadUi.downloadsFinished.listen(
          (filename) => finishedFilename = filename,
        );
        addTearDown(finishedSubscription.cancel);
        modelService.completeDownload();
        await tester.pump(const Duration(milliseconds: 20));
        await modelService.downloadCompleted.future.timeout(_testTimeout);
        await tester.pump(const Duration(milliseconds: 300));

        expect(finishedFilename, model.filename);
        expect(find.text('Use this model'), findsOneWidget);
        expect(find.text('Downloading model'), findsNothing);
      },
      skip: kIsWeb,
    );

    testWidgets(
      'anchors and highlights completed model card across download reorder',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final firstModel = _remoteModel();
        final secondModel = _secondRemoteModel();
        final modelService = _HoldingModelService();
        final downloadUi = ModelDownloadUiController();
        addTearDown(downloadUi.dispose);

        await _pumpScreen(
          tester,
          modelService: modelService,
          models: [firstModel, secondModel],
          downloadUiController: downloadUi,
        );

        final downloadButtons = find.widgetWithText(OutlinedButton, 'Download');
        expect(downloadButtons, findsNWidgets(2));

        // Start downloading the second model
        await _tapVisible(tester, downloadButtons.last);
        await modelService.downloadStarted.future.timeout(_testTimeout);
        await tester.pump();

        final highlightedCard = find.byKey(
          ValueKey('model-card-highlight-${secondModel.filename}'),
        );
        final scrollable = tester.state<ScrollableState>(
          find
              .ancestor(of: highlightedCard, matching: find.byType(Scrollable))
              .first,
        );
        final scrollController = scrollable.widget.controller!;
        final currentTop = tester.getTopLeft(highlightedCard).dy;
        scrollController.jumpTo(
          (scrollController.position.pixels + currentTop - 140).clamp(
            scrollController.position.minScrollExtent,
            scrollController.position.maxScrollExtent,
          ),
        );
        await tester.pump();
        final beforeTop = tester.getTopLeft(highlightedCard).dy;

        // Complete the download
        modelService.completeDownload();
        await tester.pump(const Duration(milliseconds: 20));
        await modelService.downloadCompleted.future.timeout(_testTimeout);
        await tester.pumpAndSettle();

        // The second model was reordered to downloaded, and should be highlighted & visible
        expect(highlightedCard, findsOneWidget);
        expect(tester.getTopLeft(highlightedCard).dy, closeTo(beforeTop, 6));
        expect(highlightedCard.hitTestable(), findsOneWidget);
        final container = tester.widget<AnimatedContainer>(highlightedCard);
        final decoration = container.decoration! as BoxDecoration;
        expect(decoration.border, isNotNull);
        expect(find.text(secondModel.name), findsOneWidget);

        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        final clearedContainer = tester.widget<AnimatedContainer>(
          highlightedCard,
        );
        final clearedDecoration = clearedContainer.decoration! as BoxDecoration;
        expect(clearedDecoration.border, isNull);
      },
      skip: kIsWeb,
    );

    testWidgets('second model waits while first download is active', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final firstModel = _remoteModel();
      final secondModel = _secondRemoteModel();
      final modelService = _HoldingModelService();
      final downloadUi = ModelDownloadUiController();
      addTearDown(downloadUi.dispose);

      await _pumpScreen(
        tester,
        modelService: modelService,
        models: [firstModel, secondModel],
        downloadUiController: downloadUi,
      );

      final downloadButtons = find.widgetWithText(OutlinedButton, 'Download');
      expect(downloadButtons, findsNWidgets(2));
      await _tapVisible(tester, downloadButtons.first);
      await modelService.downloadStarted.future.timeout(_testTimeout);
      await tester.pump();

      final secondDownloadButton = find.widgetWithText(
        OutlinedButton,
        'Download',
      );
      expect(secondDownloadButton, findsOneWidget);
      await tester.ensureVisible(secondDownloadButton);
      await tester.pump();
      await tester.tap(secondDownloadButton);
      await tester.pump(const Duration(milliseconds: 50));

      expect(modelService.downloadCalls, 1);
      final queuedLabel = find.text('Queued for download • Position 1');
      await tester.ensureVisible(queuedLabel);
      await tester.pump();
      expect(queuedLabel, findsOneWidget);

      downloadUi.cancel(secondModel.filename);
      downloadUi.cancel(firstModel.filename);
      await tester.pump(const Duration(milliseconds: 150));
      await modelService.downloadCancelled.future.timeout(_testTimeout);
      for (var i = 0; i < 20 && downloadUi.hasPendingDownloads; i += 1) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(modelService.downloadCalls, 1);
      expect(downloadUi.hasPendingDownloads, isFalse);
    }, skip: kIsWeb);

    testWidgets(
      'selection warns when runtime lacks advertised vision support',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteVisionModel();
        final modelService = _HoldingModelService(
          downloadedFiles: {model.filename},
        );
        final provider = ChatProvider(
          chatService: MockChatService(engine: _NoVisionEngine()),
          settingsService: MockSettingsService(),
          modelService: modelService,
        );
        addTearDown(provider.dispose);

        await _pumpScreen(
          tester,
          modelService: modelService,
          models: [model],
          provider: provider,
        );

        expect(find.text('Use this model'), findsOneWidget);

        await tester.ensureVisible(find.text('Use this model'));
        await tester.pump();
        await tester.tap(find.text('Use this model'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.textContaining(
            'active runtime/projector did not report vision support',
          ),
          findsOneWidget,
        );
      },
      skip: kIsWeb,
    );

    testWidgets('shared model card lists apps and releases the entry', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final model = _remoteModel();
      const sharedPath = '/shared/files/tiny/tiny.gguf';
      final modelService = _HoldingModelService(
        downloadedFiles: {model.filename},
        sharedPath: sharedPath,
      );
      final provider = ChatProvider(
        chatService: MockChatService(),
        settingsService: MockSettingsService(),
        modelService: modelService,
      );
      addTearDown(provider.dispose);
      await _pumpScreen(
        tester,
        modelService: modelService,
        models: [model],
        provider: provider,
      );
      provider.updateModelPath(sharedPath);
      await tester.pumpAndSettle();

      expect(
        find.text('Referenced by com.example.chat, com.example.peer'),
        findsOneWidget,
      );
      expect(find.byTooltip('Delete Model'), findsNothing);
      await tester.tap(find.byTooltip('Release shared model'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 250));

      expect(modelService.deleteCalls, 1);
      expect(provider.modelPath, isEmpty);
      expect(find.byTooltip('Release shared model'), findsNothing);
    }, skip: kIsWeb);

    testWidgets(
      'selecting a shared pair loads the shared model and projector',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteVisionModel();
        final sharedPath = p.absolute(p.join('shared', model.filename));
        final projectorPath = p.absolute(
          p.join('shared', model.mmprojFilename!),
        );
        final modelService = _HoldingModelService(
          downloadedFiles: {model.filename},
          sharedPath: sharedPath,
          sharedProjectorPath: projectorPath,
        );
        final engine = MockLlamaEngine();
        final provider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: MockSettingsService(),
          modelService: modelService,
        );
        addTearDown(provider.dispose);
        await _pumpScreen(
          tester,
          modelService: modelService,
          models: [model],
          provider: provider,
        );

        await _tapVisible(tester, find.text('Use this model'));
        await tester.pumpAndSettle();

        expect(provider.modelPath, sharedPath);
        expect(provider.settings.mmprojPath, projectorPath);
        expect(engine.lastLoadedMmprojPath, projectorPath);
      },
      skip: kIsWeb,
    );

    for (final sharesModel in [true, false]) {
      testWidgets(
        'release unloads a selected shared ${sharesModel ? 'pair' : 'projector'}',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final model = _remoteVisionModel();
          final sharedPath = p.absolute(p.join('shared', model.filename));
          final projectorPath = p.absolute(
            p.join('shared', model.mmprojFilename!),
          );
          final modelService = _HoldingModelService(
            downloadedFiles: {model.filename},
            sharedPath: sharesModel ? sharedPath : null,
            sharedProjectorPath: projectorPath,
          );
          final engine = MockLlamaEngine();
          final provider = ChatProvider(
            chatService: MockChatService(engine: engine),
            settingsService: MockSettingsService(),
            modelService: modelService,
          );
          final currentModelPath = sharesModel
              ? sharedPath
              : p.absolute('other.gguf');
          provider.updateModelPath(currentModelPath);
          provider.updateMmprojPath(projectorPath);
          await provider.loadModel();
          addTearDown(provider.dispose);
          await _pumpScreen(
            tester,
            modelService: modelService,
            models: [model],
            provider: provider,
          );

          expect(
            find.text('Referenced by com.example.chat, com.example.peer'),
            findsOneWidget,
          );
          await _tapVisible(tester, find.byTooltip('Release shared model'));
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 250));

          expect(modelService.deleteCalls, 1);
          expect(provider.isLoaded, isFalse);
          expect(provider.modelPath, sharesModel ? isEmpty : currentModelPath);
          expect(provider.settings.mmprojPath, isEmpty);
          expect(find.byTooltip('Release shared model'), findsNothing);
        },
        skip: kIsWeb,
      );
    }

    const secret = 'private-token';
    const hiddenDetails = 'https://example.com/model.gguf?token=$secret';
    for (final (label, error, message) in [
      (
        'disk full',
        LlamaModelException(
          'Failed to write $hiddenDetails',
          'HttpException: FileSystemException: No space left on device, errno = 28',
        ),
        'Not enough disk space to download Tiny Test Model. Free space and retry.',
      ),
      (
        'disk full on Windows',
        const FileSystemException(
          'Cannot write',
          hiddenDetails,
          OSError('Write failed', 112),
        ),
        'Not enough disk space to download Tiny Test Model. Free space and retry.',
      ),
      (
        'permission denied',
        const FileSystemException(
          'Cannot write',
          hiddenDetails,
          OSError('Access is denied', 5),
        ),
        'Cannot write to the model directory (permission denied). Check folder permissions and retry.',
      ),
      (
        'in use',
        ModelCacheEntryInUseException(
          hiddenDetails,
          entryDirectories: [hiddenDetails],
        ),
        'Model files are currently in use by another app. Retry once the other operation finishes.',
      ),
      (
        'generic filesystem error',
        const FileSystemException('I/O error', hiddenDetails),
        'Download failed. Please retry.',
      ),
      (
        'a shared PIN conflict',
        SharedModelIntegrityException(
          'The requested SHA-256 differs from the shared file "tiny.gguf".',
        ),
        'The requested SHA-256 differs from the shared file "tiny.gguf".',
      ),
    ]) {
      testWidgets('shared download shows safe guidance for $label', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = label.endsWith('Windows')
            ? TargetPlatform.windows
            : TargetPlatform.linux;
        try {
          SharedPreferences.setMockInitialValues({});
          final model = _remoteModel();
          final downloadUi = ModelDownloadUiController();
          addTearDown(downloadUi.dispose);
          final state = downloadUi.listenableFor(model.filename);
          final publishedErrors = <String?>[];
          state.addListener(() {
            if (state.value.task?.stage == ModelDownloadTaskStage.failed) {
              publishedErrors.add(state.value.task?.errorMessage);
            }
          });
          await _pumpScreen(
            tester,
            modelService: _HoldingModelService(
              downloadError: error,
              downloadsToSharedStore: label != 'generic filesystem error',
            ),
            models: [model],
            downloadUiController: downloadUi,
          );
          await _tapVisible(tester, find.text('Download'));
          await tester.pumpAndSettle();
          expect(find.text(message), findsOneWidget);
          expect(find.textContaining(secret), findsNothing);
          expect(publishedErrors, isEmpty);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      }, skip: kIsWeb);
    }

    for (final (error, message) in [
      (
        ModelCacheEntryInUseException(
          hiddenDetails,
          entryDirectories: [hiddenDetails],
        ),
        'Could not fully remove Tiny Test Model. Its files are in use by another app.',
      ),
      (
        const FileSystemException('Cannot delete', hiddenDetails),
        'Could not fully remove Tiny Test Model. Check folder permissions and retry.',
      ),
    ]) {
      testWidgets(
        'shared release refreshes the card after ${error.runtimeType}',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final model = _remoteModel();
          await _pumpScreen(
            tester,
            modelService: _HoldingModelService(
              downloadedFiles: {model.filename},
              sharedPath: p.absolute(p.join('shared', model.filename)),
              deleteError: error,
            ),
            models: [model],
          );
          await _tapVisible(tester, find.byTooltip('Release shared model'));
          await tester.pumpAndSettle();
          expect(find.text(message), findsOneWidget);
          expect(find.textContaining(secret), findsNothing);
          expect(find.byTooltip('Release shared model'), findsNothing);
          expect(find.text('Download'), findsOneWidget);
        },
        skip: kIsWeb,
      );
    }

    testWidgets('a busy model selection does not announce success', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final model = _remoteModel();
      final service = _HoldingModelService(downloadedFiles: {model.filename});
      final chat = _HoldingInitializationChatService();
      final provider = ChatProvider(
        chatService: chat,
        settingsService: MockSettingsService(),
        modelService: service,
        initialSettings: const ChatSettings(modelPath: 'already-loading.gguf'),
      );
      addTearDown(provider.dispose);
      final loading = provider.loadModel();
      try {
        await _pumpScreen(
          tester,
          modelService: service,
          models: [model],
          provider: provider,
        );
        expect(chat.started.isCompleted, isTrue);
        await _tapVisible(tester, find.text('Use this model'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('${model.name} loaded successfully.'), findsNothing);
        expect(find.text(model.name), findsOneWidget);
      } finally {
        chat.finish.complete();
        await loading;
      }
    }, skip: kIsWeb);

    testWidgets('failed shared verification refreshes the card for download', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final model = _remoteModel();
      final modelService = _HoldingModelService(
        downloadedFiles: {model.filename},
        sharedPath: p.absolute(p.join('shared', model.filename)),
        verificationError: SharedModelIntegrityException(
          'The shared file failed its recorded SHA-256 check.',
        ),
      );
      final engine = MockLlamaEngine();
      final provider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: MockSettingsService(),
        modelService: modelService,
      );
      addTearDown(provider.dispose);
      await _pumpScreen(
        tester,
        modelService: modelService,
        models: [model],
        provider: provider,
      );
      await _tapVisible(tester, find.text('Use this model'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 250));

      expect(engine.lastLoadedModelPath, isNull);
      expect(
        find.text('The shared file failed its recorded SHA-256 check.'),
        findsOneWidget,
      );
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Use this model'), findsNothing);
      expect(find.byTooltip('Release shared model'), findsOneWidget);
    }, skip: kIsWeb);

    testWidgets(
      'manual Load mmproj shows its shared integrity error and refreshes the card',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteVisionModel();
        final main = p.absolute(p.join('shared', model.filename));
        final projector = p.absolute(p.join('shared', model.mmprojFilename!));
        const message =
            'The shared projector failed its recorded SHA-256 check.';
        final service = _HoldingModelService(
          downloadedFiles: {model.filename},
          sharedPath: main,
          sharedProjectorPath: projector,
          verificationError: SharedModelIntegrityException(message),
          verificationOnlyForProjector: true,
        );
        final engine = MockLlamaEngine();
        final provider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: MockSettingsService(),
          modelService: service,
          initialSettings: ChatSettings(modelPath: main),
        );
        addTearDown(provider.dispose);
        await provider.loadModel();
        provider.updateMmprojPath(projector);
        await _pumpScreen(
          tester,
          modelService: service,
          models: [model],
          provider: provider,
          showModelLibraryInitially: false,
        );
        await _tapVisible(tester, find.text('Model parameters'));
        await tester.pumpAndSettle();
        final cacheReads = service.cacheReads;
        await _tapVisible(tester, find.text('Load mmproj'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 250));

        expect(engine.loadMultimodalProjectorCalls, 0);
        expect(find.byType(SnackBar), findsOneWidget);
        expect(find.text(message), findsOneWidget);
        expect(service.downloadedFiles, isEmpty);
        expect(service.cacheReads, greaterThan(cacheReads));
      },
      skip: kIsWeb,
    );

    testWidgets(
      'remove all requests both copies and refreshes after one model fails',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final first = _remoteModel();
        final second = _secondRemoteModel();
        final service = _HoldingModelService(
          downloadedFiles: {first.filename, second.filename},
          deleteError: const FileSystemException(
            'Access denied',
            hiddenDetails,
          ),
          deleteErrorFor: first.filename,
        );
        final provider = ChatProvider(
          chatService: _FailingUnloadChatService(),
          settingsService: MockSettingsService(),
          modelService: service,
          initialSettings: ChatSettings(modelPath: p.absolute(first.filename)),
        );
        addTearDown(provider.dispose);
        await provider.loadModel();
        expect(provider.isLoaded, isTrue);
        await _pumpScreen(
          tester,
          modelService: service,
          models: [first, second],
          provider: provider,
        );
        await _tapVisible(tester, find.byTooltip('Model library actions'));
        await tester.pumpAndSettle();
        await _tapVisible(tester, find.text('Remove all models'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Remove all'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 250));

        expect(service.allCopyDeletes, [first.filename, second.filename]);
        expect(
          find.text(
            'Could not unload the active model. Could not fully remove 1 model.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining(secret), findsNothing);
        expect(find.text('Downloaded'), findsOneWidget);
        expect(find.text('Download'), findsOneWidget);
      },
      skip: kIsWeb,
    );

    testWidgets(
      'remove all unloads a model that finishes loading during the deletes',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final model = _remoteModel();
        final provider = ChatProvider(
          chatService: MockChatService(),
          settingsService: MockSettingsService(),
          modelService: _HoldingModelService(),
          initialSettings: const ChatSettings(),
        );
        addTearDown(provider.dispose);
        final service = _LoadsDuringDeleteModelService(
          provider,
          downloadedFiles: {model.filename},
        );
        await _pumpScreen(
          tester,
          modelService: service,
          models: [model],
          provider: provider,
        );
        await _tapVisible(tester, find.byTooltip('Model library actions'));
        await tester.pumpAndSettle();
        await _tapVisible(tester, find.text('Remove all models'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, 'Remove all'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 250));

        expect(service.loadedDuringDelete, isTrue);
        expect(provider.isLoaded, isFalse);
        expect(provider.modelPath, isEmpty);
      },
      skip: kIsWeb,
    );

    testWidgets('delete refreshes other profiles that share cached assets', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final sharedMmproj = const RemoteModelAssetSource(
        url: 'https://example.com/shared-mmproj.gguf',
        filename: 'shared-mmproj.gguf',
      );
      final first = DownloadableModel.fromSources(
        id: 'first-vlm',
        name: 'First VLM',
        description: 'First profile with shared projector.',
        modelSource: const RemoteModelAssetSource(
          url: 'https://example.com/first.gguf',
          filename: 'first.gguf',
        ),
        multimodalProjectorSource: sharedMmproj,
        supportsVision: true,
      );
      final second = DownloadableModel.fromSources(
        id: 'second-vlm',
        name: 'Second VLM',
        description: 'Second profile with shared projector.',
        modelSource: const RemoteModelAssetSource(
          url: 'https://example.com/second.gguf',
          filename: 'second.gguf',
        ),
        multimodalProjectorSource: sharedMmproj,
        supportsVision: true,
      );
      final modelService = _HoldingModelService(
        cachedAssetKeys: {
          (first.modelSource as RemoteModelAssetSource).cacheKey,
          (second.modelSource as RemoteModelAssetSource).cacheKey,
          sharedMmproj.cacheKey,
        },
      );

      await _pumpScreen(
        tester,
        modelService: modelService,
        models: [first, second],
      );

      expect(find.text('First VLM'), findsOneWidget);
      expect(find.text('Second VLM'), findsOneWidget);
      expect(
        find.text(
          'Model cached; mmproj missing. Download will fetch only missing assets.',
        ),
        findsNothing,
      );

      await tester.tap(find.byTooltip('Delete model and mmproj').first);
      await tester.pumpAndSettle();

      expect(modelService.deleteCalls, 1);
      expect(
        find.text(
          'Model cached; mmproj missing. Download will fetch only missing assets.',
        ),
        findsOneWidget,
      );
    }, skip: kIsWeb);

    testWidgets('signed custom URLs require confirmation before saving', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final modelService = _HoldingModelService();

      await _pumpScreen(tester, modelService: modelService, models: []);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Add model'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'GGUF URL (Hugging Face)'),
        'https://huggingface.co/owner/repo/resolve/main/model.gguf?token=secret',
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Add model'));
      await tester.pumpAndSettle();

      expect(find.text('Save credentialed URL?'), findsOneWidget);
      final warningDialog = find.ancestor(
        of: find.text('Save credentialed URL?'),
        matching: find.byType(AlertDialog),
      );
      expect(
        find.descendant(
          of: warningDialog,
          matching: find.textContaining('token=secret'),
        ),
        findsNothing,
      );

      await tester.tap(find.text('Review URL'));
      await tester.pumpAndSettle();

      var prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('custom_hf_models_v1'), isNull);
      expect(find.text('Add Hugging Face GGUF'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Add model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save anyway'));
      await tester.pumpAndSettle();

      prefs = await SharedPreferences.getInstance();
      final entries = prefs.getStringList('custom_hf_models_v1');
      expect(entries, hasLength(1));
      final saved = jsonDecode(entries!.single) as Map<String, dynamic>;
      expect(
        saved['url'],
        'https://huggingface.co/owner/repo/resolve/main/model.gguf?token=secret',
      );
      expect(find.text('Added model.gguf'), findsOneWidget);
    });
  });

  group('ManageModelsScreen Min-P control', () {
    Slider minPSlider(WidgetTester tester) => tester.widget<Slider>(
      find.descendant(
        of: find
            .ancestor(of: find.text('Min-P'), matching: find.byType(Column))
            .first,
        matching: find.byType(Slider),
      ),
    );

    for (final (supported, loaded, note) in <(bool, bool, String?)>[
      (true, true, null),
      (
        false,
        true,
        'The loaded runtime does not apply Min-P to chat, so chat uses 0.',
      ),
      (true, false, 'Load a model to set Min-P.'),
    ]) {
      testWidgets(
        'Min-P is ${supported && loaded ? 'enabled' : 'disabled'} when '
        'support is $supported and a model is ${loaded ? '' : 'not '}loaded',
        (tester) async {
          SharedPreferences.setMockInitialValues({});
          final engine = MockLlamaEngine()
            ..loadedCapabilities = LlamaEngineCapabilities(
              isSupported: true,
              supportsMinP: supported,
            );
          final provider = ChatProvider(
            chatService: MockChatService(engine: engine),
            settingsService: MockSettingsService(),
            initialSettings: const ChatSettings(
              modelPath: 'test_model.gguf',
              minP: 0.2,
            ),
          );
          addTearDown(provider.dispose);
          if (loaded) {
            await provider.loadModel();
          }

          await _pumpScreen(
            tester,
            modelService: _HoldingModelService(),
            models: [_remoteModel()],
            provider: provider,
            showModelLibraryInitially: false,
          );
          await _tapVisible(tester, find.text('Inference parameters'));
          await tester.pumpAndSettle();

          expect(minPSlider(tester).onChanged == null, note != null);
          expect(minPSlider(tester).value, 0.2);
          if (note != null) {
            expect(find.text(note), findsOneWidget);
          }
        },
      );
    }
  });
  group('ManageModelsScreen thinking controls', () {
    for (final (name, runtime, supported, switchValue, budgetEnabled) in [
      (
        'LiteRT-LM Web with thinking off',
        LlamaRuntime.liteRtLm,
        true,
        false,
        false,
      ),
      ('legacy LiteRT-LM Web', LlamaRuntime.liteRtLm, false, true, false),
      ('llama.cpp', LlamaRuntime.llamaCpp, true, false, true),
    ]) {
      testWidgets('reflects $name in the switch and slider', (tester) async {
        SharedPreferences.setMockInitialValues({});
        final engine = _ThinkingControlsEngine(supported)
          ..loadedCapabilities = LlamaEngineCapabilities(
            isSupported: true,
            runtime: runtime,
            supportsMultiTurnChat: supported,
          );
        final provider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: MockSettingsService(),
          initialSettings: const ChatSettings(
            modelPath: 'test_model.gguf',
            thinkingEnabled: false,
            thinkingBudgetTokens: 256,
          ),
        );
        addTearDown(provider.dispose);
        await provider.loadModel();
        await _pumpScreen(
          tester,
          modelService: _HoldingModelService(),
          models: [_remoteModel()],
          provider: provider,
          showModelLibraryInitially: false,
        );
        await _tapVisible(tester, find.text('Inference parameters'));
        await tester.pumpAndSettle();

        final thinkingSwitch = tester.widget<SwitchListTile>(
          find.ancestor(
            of: find.text(
              runtime == LlamaRuntime.liteRtLm
                  ? 'Use model default thinking'
                  : 'Enable thinking output',
            ),
            matching: find.byType(SwitchListTile),
          ),
        );
        expect(thinkingSwitch.value, switchValue);
        expect(thinkingSwitch.onChanged != null, supported);
        final slider = tester.widget<Slider>(
          find.descendant(
            of: find
                .ancestor(
                  of: find.text('Thinking budget'),
                  matching: find.byType(Column),
                )
                .first,
            matching: find.byType(Slider),
          ),
        );
        expect(slider.onChanged != null, budgetEnabled);
        expect(provider.settings.thinkingEnabled, isFalse);
        expect(provider.thinkingBudgetTokens, 256);
      }, skip: runtime == LlamaRuntime.liteRtLm && !kIsWeb);
    }
  });
}

class _ThinkingControlsEngine extends MockLlamaEngine {
  _ThinkingControlsEngine(this.supported);

  final bool supported;

  @override
  Future<Map<String, String>> getMetadata() async => {
    'llamadart.litert_lm_web.thinking_off': '$supported',
  };
}

const _testTimeout = Duration(seconds: 2);

DropdownButton<GpuBackend> _backendDropdown(WidgetTester tester) =>
    tester.widget(find.byType(DropdownButton<GpuBackend>));

Iterable<GpuBackend?> _backendChoices(WidgetTester tester) =>
    _backendDropdown(tester).items!.map((item) => item.value);

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
}

Future<void> _pumpScreen(
  WidgetTester tester, {
  required _HoldingModelService modelService,
  required List<DownloadableModel> models,
  ChatProvider? provider,
  ModelDownloadUiController? downloadUiController,
  bool showModelLibraryInitially = true,
  String? focusModelFilename,
  int focusRequestId = 0,
  bool settle = true,
}) async {
  final effectiveProvider =
      provider ??
      ChatProvider(
        chatService: MockChatService(),
        settingsService: MockSettingsService(),
        modelService: modelService,
      );
  if (provider == null) {
    addTearDown(effectiveProvider.dispose);
  }

  await tester.pumpWidget(
    ChangeNotifierProvider<ChatProvider>.value(
      value: effectiveProvider,
      child: MaterialApp(
        home: Scaffold(
          body: ManageModelsScreen(
            embeddedPanel: true,
            modelService: modelService,
            initialModels: models,
            showModelLibraryInitially: showModelLibraryInitially,
            downloadUiController: downloadUiController,
            focusModelFilename: focusModelFilename,
            focusRequestId: focusRequestId,
          ),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

DownloadableModel _remoteModel() {
  return const DownloadableModel(
    name: 'Tiny Test Model',
    description: 'Small fake model for screen tests.',
    url: 'https://example.com/tiny.gguf',
    filename: 'tiny.gguf',
    sizeBytes: 10,
  );
}

DownloadableModel _remoteVisionModel() {
  return const DownloadableModel(
    name: 'Tiny Vision Model',
    description: 'Small fake VLM for screen tests.',
    url: 'https://example.com/tiny-vlm.gguf',
    filename: 'tiny-vlm.gguf',
    mmprojUrl: 'https://example.com/tiny-mmproj.gguf',
    mmprojFilename: 'tiny-mmproj.gguf',
    sizeBytes: 20,
    supportsVision: true,
  );
}

DownloadableModel _secondRemoteModel() {
  return const DownloadableModel(
    name: 'Second Test Model',
    description: 'Another fake model for queue tests.',
    url: 'https://example.com/second.gguf',
    filename: 'second.gguf',
    sizeBytes: 10,
  );
}

class _DeferredBridgeModelService extends _HoldingModelService
    implements WebCacheBridgeReadinessService {
  final readiness = Completer<bool>();
  int scans = 0;
  int waits = 0;

  @override
  bool get hasDeferredWebCacheBridgeScan => waits == 0;

  @override
  Future<bool> waitForDeferredWebCacheBridgeReady() {
    waits++;
    return readiness.future;
  }

  @override
  Future<Set<String>> getDownloadedModels(List<DownloadableModel> models) {
    scans++;
    return super.getDownloadedModels(models);
  }
}

class _LoadsDuringDeleteModelService extends _HoldingModelService {
  _LoadsDuringDeleteModelService(this._provider, {super.downloadedFiles});

  final ChatProvider _provider;
  bool loadedDuringDelete = false;

  @override
  Future<void> deleteModel(
    String modelsDir,
    DownloadableModel model, {
    bool removeAllCopies = false,
  }) async {
    _provider.updateModelPath(p.absolute(model.filename));
    await _provider.loadModel();
    loadedDuringDelete = _provider.isLoaded;
    await super.deleteModel(modelsDir, model, removeAllCopies: removeAllCopies);
  }
}

class _HoldingInitializationChatService extends MockChatService {
  final started = Completer<void>();
  final finish = Completer<void>();

  @override
  Future<void> init(
    ChatSettings settings, {
    void Function(double)? onProgress,
    String? liteRtLmCacheDir,
    bool eagerLoadMultimodalProjector = true,
    bool eagerWarmUpLiteRtLmRuntime = true,
  }) async {
    started.complete();
    await finish.future;
    await super.init(
      settings,
      onProgress: onProgress,
      liteRtLmCacheDir: liteRtLmCacheDir,
      eagerLoadMultimodalProjector: eagerLoadMultimodalProjector,
      eagerWarmUpLiteRtLmRuntime: eagerWarmUpLiteRtLmRuntime,
    );
  }
}

class _FailingUnloadChatService extends MockChatService {
  @override
  Future<void> unloadModel() async {
    throw const FileSystemException('Could not close the model.');
  }
}

class _HoldingModelService implements ModelService, SharedPinnedModelVerifier {
  _HoldingModelService({
    Set<String>? downloadedFiles,
    Set<String>? cachedAssetKeys,
    this.modelsDirectoryFuture,
    this.sharedPath,
    this.sharedProjectorPath,
    this.downloadsToSharedStore = false,
    this.downloadError,
    this.deleteError,
    this.deleteErrorFor,
    this.verificationError,
    this.verificationOnlyForProjector = false,
  }) : downloadedFiles = downloadedFiles ?? <String>{},
       cachedAssetKeys = cachedAssetKeys?.toSet();

  final Completer<void> downloadStarted = Completer<void>();
  final Completer<void> downloadCancelled = Completer<void>();
  final Completer<void> downloadCompleted = Completer<void>();
  final Completer<void> _finishDownload = Completer<void>();
  final Set<String> downloadedFiles;
  final Set<String>? cachedAssetKeys;
  final Future<String>? modelsDirectoryFuture;
  final String? sharedPath;
  final String? sharedProjectorPath;
  final bool downloadsToSharedStore;
  final Object? downloadError;
  final Object? deleteError;
  final String? deleteErrorFor;
  final SharedModelIntegrityException? verificationError;
  final bool verificationOnlyForProjector;
  int cacheReads = 0;
  final List<String> allCopyDeletes = [];

  int downloadCalls = 0;
  int deleteCalls = 0;
  CancelToken? lastCancelToken;

  void completeDownload() {
    if (!_finishDownload.isCompleted) {
      _finishDownload.complete();
    }
  }

  @override
  Future<String> getModelsDirectory() async =>
      await modelsDirectoryFuture ?? '/models';

  @override
  Future<String?> verifySharedPinnedAssets({
    String? modelPath,
    String? projectorPath,
    CancelToken? cancelToken,
  }) async {
    if (verificationOnlyForProjector && projectorPath == null) return null;
    if (verificationError case final error?) {
      downloadedFiles.clear();
      throw error;
    }
    return null;
  }

  @override
  Future<Set<String>> getDownloadedModels(
    List<DownloadableModel> models,
  ) async {
    return models.where(_isProfileReady).map((model) => model.filename).toSet();
  }

  @override
  Future<ModelProfileCacheState> getModelCacheState(
    DownloadableModel model,
  ) async {
    cacheReads++;
    final mmprojSource = model.multimodalProjectorSource;
    final hasModel = _isAssetAvailable(model, model.modelSource);
    return ModelProfileCacheState(
      model: ModelAssetCacheState(
        role: ModelAssetRole.model,
        label: model.modelSource.displayName,
        isAvailable: hasModel,
        sharedPath: hasModel || verificationError != null ? sharedPath : null,
        downloadsToSharedStore: downloadsToSharedStore,
        referencingApps: hasModel && sharedPath != null
            ? const ['com.example.chat', 'com.example.peer']
            : const [],
      ),
      multimodalProjector: mmprojSource == null
          ? null
          : ModelAssetCacheState(
              role: ModelAssetRole.multimodalProjector,
              label: mmprojSource.displayName,
              isAvailable: _isAssetAvailable(model, mmprojSource),
              sharedPath: hasModel ? sharedProjectorPath : null,
              referencingApps: hasModel && sharedProjectorPath != null
                  ? const ['com.example.chat', 'com.example.peer']
                  : const [],
            ),
    );
  }

  @override
  Future<void> downloadModel({
    required DownloadableModel model,
    required String modelsDir,
    required CancelToken cancelToken,
    required void Function(double progress) onProgress,
    Function(ModelDownloadProgress progress)? onProgressDetail,
    required Function(String filename) onSuccess,
    required Function(dynamic error) onError,
  }) async {
    downloadCalls += 1;
    lastCancelToken = cancelToken;
    if (downloadError case final error?) {
      onError(error);
      return;
    }
    onProgress(0.25);
    onProgressDetail?.call(
      ModelDownloadProgress(
        overallProgress: 0.25,
        downloadedBytes: 25,
        totalBytes: 100,
        stage: ModelDownloadStage.model,
        stageIndex: 1,
        stageCount: 1,
        stageDownloadedBytes: 25,
        stageTotalBytes: 100,
      ),
    );
    if (!downloadStarted.isCompleted) {
      downloadStarted.complete();
    }

    while (!cancelToken.isCancelled && !_finishDownload.isCompleted) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    if (_finishDownload.isCompleted && !cancelToken.isCancelled) {
      downloadedFiles.add(model.filename);
      onProgress(1);
      onSuccess(model.filename);
      if (!downloadCompleted.isCompleted) {
        downloadCompleted.complete();
      }
      return;
    }
    if (!downloadCancelled.isCompleted) {
      downloadCancelled.complete();
    }
    onError(
      DioException(
        requestOptions: RequestOptions(path: model.url),
        type: DioExceptionType.cancel,
        message: 'Download cancelled.',
      ),
    );
  }

  @override
  Future<void> deleteModel(
    String modelsDir,
    DownloadableModel model, {
    bool removeAllCopies = false,
  }) async {
    deleteCalls += 1;
    if (removeAllCopies) allCopyDeletes.add(model.filename);
    if (deleteErrorFor == model.filename && deleteError != null) {
      throw deleteError!;
    }
    final keys = cachedAssetKeys;
    if (keys == null) {
      downloadedFiles.remove(model.filename);
      if (deleteErrorFor == null && deleteError != null) throw deleteError!;
      return;
    }

    for (final source in _remoteSourcesFor(model)) {
      keys.remove(source.cacheKey);
    }
  }

  bool _isProfileReady(DownloadableModel model) {
    final keys = cachedAssetKeys;
    if (keys == null) {
      return downloadedFiles.contains(model.filename);
    }
    final sources = _assetSourcesFor(model);
    return sources.every(
      (source) =>
          source is RemoteModelAssetSource && keys.contains(source.cacheKey),
    );
  }

  bool _isAssetAvailable(DownloadableModel model, ModelAssetSource source) {
    final keys = cachedAssetKeys;
    if (keys == null) {
      return downloadedFiles.contains(model.filename);
    }
    return source is RemoteModelAssetSource && keys.contains(source.cacheKey);
  }

  List<ModelAssetSource> _assetSourcesFor(DownloadableModel model) {
    final mmprojSource = model.multimodalProjectorSource;
    return <ModelAssetSource>[model.modelSource, ?mmprojSource];
  }

  List<RemoteModelAssetSource> _remoteSourcesFor(DownloadableModel model) {
    return _assetSourcesFor(
      model,
    ).whereType<RemoteModelAssetSource>().toList(growable: false);
  }
}

class _NoVisionEngine extends MockLlamaEngine {
  @override
  Future<bool> get supportsVision async => false;

  @override
  Future<bool> get supportsAudio async => false;
}
