@Tags(<String>['local-only'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

// Keep Material types compatible with flutter_markdown (see README).
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio/llamadart_studio.dart';
import 'package:llamadart_studio/src/workspaces/chat/message_turn_card.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:path_provider/path_provider.dart';

import '../test/studio_widget_test_helpers.dart';
import 'support/fixture_text_input.dart';
import 'support/gemma4_ttft_harness.dart';

const _enabled = bool.fromEnvironment('STUDIO_GEMMA4_TTFT_BENCHMARK');
const _sourceCommit = String.fromEnvironment('STUDIO_CLOUD_SOURCE_COMMIT');
const _modelSha256 = String.fromEnvironment('STUDIO_CLOUD_MODEL_SHA256');
const _modelId = 'gemma-4-e2b-it-q4-k-s';
const _modelFilename = 'gemma-4-E2B-it-Q4_K_S.gguf';
const _modelBytes = 3043932288;

class _StagedModelStorage extends FakeStoragePort {
  _StagedModelStorage(this.source);

  final ModelSource source;

  @override
  List<StudioModelDescriptor> get discoveredLocalModels => const [];

  @override
  Future<List<StudioModelDescriptor>> refreshLocalModels({
    List<String> extraDirectories = const [],
  }) async => const [];

  @override
  Future<bool> isCached(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
  }) async => descriptor.id == _modelId;

  @override
  Future<ResolvedModelAssets> ensureDownloaded(
    StudioModelDescriptor descriptor, {
    required bool isWeb,
    String? bearerToken,
    bool userInitiated = false,
  }) async {
    if (descriptor.id != _modelId) {
      throw StateError('Only the staged Gemma 4 GGUF is available');
    }
    return ResolvedModelAssets(descriptor: descriptor, primarySource: source);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Android Studio Gemma 4 time to first text',
    (tester) async {
      registerFixtureTextInput(tester);
      expect(Platform.isAndroid, isTrue);
      expect(RegExp(r'^[a-f0-9]{40}$').hasMatch(_sourceCommit), isTrue);
      expect(RegExp(r'^[a-f0-9]{64}$').hasMatch(_modelSha256), isTrue);

      final cache = await getTemporaryDirectory();
      final staged = File('${cache.path}/firebase-model.gguf');
      expect(await staged.length(), _modelBytes);
      expect(
        (await sha256.bind(staged.openRead()).single).toString(),
        _modelSha256,
      );

      final external = (await getExternalStorageDirectory())!;
      final run = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
      final directory = Directory(
        '${external.path}/studio-acceptance/$run-gemma4-ttft',
      );
      await directory.create(recursive: true);
      final journal = File('${directory.path}/events.jsonl');
      final events = <Map<String, Object?>>[];
      void record(Map<String, Object?> event) {
        journal.writeAsStringSync(
          '${jsonEncode(event)}\n',
          mode: FileMode.append,
          flush: true,
        );
        events.add(event);
      }

      final identity = {
        'source_commit': _sourceCommit,
        'model': _modelFilename,
        'model_bytes': _modelBytes,
        'model_sha256': _modelSha256,
      };
      record({'type': 'verified_model', ...identity});

      final kv = InMemoryKeyValueStore();
      final temp = await Directory('${cache.path}/gemma4-ttft-workspace')
          .createTemp();
      addTearDown(() => temp.delete(recursive: true));
      final direct = DirectLlamaInferencePort();
      final observer = Gemma4TtftObserver(
        direct,
        readPerf: direct.engine.getPerformanceContext,
      );
      final deps = await StudioDependencies.fromPorts(
        keyValueStore: kv,
        conversationStore: createDefaultConversationStore(
          fallbackKeyValueStore: kv,
          directoryPath: temp.path,
        ),
        storagePort: _StagedModelStorage(ModelSource.path(staged.path)),
        inferencePort: observer,
        speechPort: FakeSpeechPort(),
        imagePort: FakeImagePort(),
        playgroundPort: FakePlaygroundPort(),
        isMobile: true,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await deps.dispose();
      });
      await tester.pumpWidget(LlamadartStudioApp(dependencies: deps));
      await tester.pumpAndSettle();

      Future<void> send(String prompt, void Function() start) async {
        await tester.pumpAndSettle();
        await enterFixtureText(
          tester,
          find.byKey(const Key('chat_composer_input')),
          prompt,
        );
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        final button = find.byKey(const Key('chat_send_button'));
        expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
        final streamingMarkdown = find.descendant(
          of: find.byType(ActiveStreamingTurnCard),
          matching: find.byWidgetPredicate(
            (widget) => widget is MarkdownBody && widget.data.trim().isNotEmpty,
          ),
        );
        start();
        await tester.tap(button);
        final deadline = Stopwatch()..start();
        var rendered = false;
        final chat = deps.chatController;
        while (deadline.elapsed < const Duration(seconds: 90)) {
          await tester.pump();
          if (!rendered && streamingMarkdown.evaluate().isNotEmpty) {
            observer.markRendered();
            rendered = true;
          }
          final branch = chat.state.activeConversation!.activeBranch;
          if (!chat.state.isSubmitting &&
              !chat.activeStreamStore.state.isGenerating &&
              branch.lastOrNull?.role == StudioRole.assistant) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 8));
        }
        throw StateError('Timed out waiting for the measured Studio Chat turn');
      }

      var completed = false;
      try {
        await runGemma4TtftBenchmark(
          deps: deps,
          inference: observer,
          model: StudioModelDescriptor(
            id: _modelId,
            name: 'Gemma 4 E2B it',
            description: 'Staged text-only model for the TTFT benchmark',
            category: StudioModelCategory.chat,
            filename: _modelFilename,
            sourceUri: staged.path,
            sizeBytes: _modelBytes,
            sha256: _modelSha256,
            supportsThinking: true,
          ),
          send: send,
          record: record,
        );
        completed = true;
      } finally {
        await File('${directory.path}/summary.json').writeAsString(
          const JsonEncoder.withIndent('  ').convert({
            'schema': 1,
            ...identity,
            'completed': completed,
            'turns': events.where((event) => event['type'] == 'turn').toList(),
            'observations': events
                .where(
                  (event) =>
                      event['type'] == 'post_fallback_prewarm_not_dispatched',
                )
                .toList(),
          }),
          flush: true,
        );
      }
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 14)),
  );
}
