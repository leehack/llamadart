import 'dart:async';
import 'dart:math' as math;

import 'package:llamadart/llamadart.dart';

import '../models/chat_settings.dart';

class GenerationStreamUpdate {
  final String cleanText;
  final String fullThinking;
  final bool shouldNotify;
  final int generatedTokenDelta;

  const GenerationStreamUpdate({
    required this.cleanText,
    required this.fullThinking,
    required this.shouldNotify,
    this.generatedTokenDelta = 0,
  });
}

class GenerationStreamResult {
  final String fullResponse;
  final String fullThinking;
  final int generatedTokens;
  final int? firstTokenLatencyMs;
  final int elapsedMs;
  final int decodeElapsedMs;
  final LlamaGenerationUsage? usage;

  /// Whether the reply ended at a token limit (finish reason `length`).
  final bool reachedTokenLimit;

  const GenerationStreamResult({
    required this.fullResponse,
    required this.fullThinking,
    required this.generatedTokens,
    required this.firstTokenLatencyMs,
    required this.elapsedMs,
    required this.decodeElapsedMs,
    this.usage,
    this.reachedTokenLimit = false,
  });
}

/// Capabilities reported before a model loads.
const LlamaEngineCapabilities noEngineCapabilities = LlamaEngineCapabilities(
  isSupported: false,
);

class ChatGenerationService {
  const ChatGenerationService();

  static const int _streamTickIntervalMs = 8;
  static const int _minRevealWindowMs = 16;
  static const int _maxRevealWindowMs = 608;
  static const int _firstRevealWindowMs = 128;
  static const int _streamFlushBudgetMs = 220;
  static const int _tokenDeltaFlushBatchSize = 8;

  /// Sends only the sampling options the loaded runtime applies, so a runtime
  /// such as LiteRT-LM does not reject the request.
  GenerationParams buildParams(
    ChatSettings settings, {
    required LlamaEngineCapabilities capabilities,
  }) {
    const defaults = GenerationParams();
    // Native LiteRT-LM streams through a worker; flush every token so the UI
    // reveals text as it arrives.
    final flushEveryToken =
        capabilities.runtime == LlamaRuntime.liteRtLm &&
        capabilities.supportsStreamBatching;
    return GenerationParams(
      maxTokens: settings.maxTokens,
      temp: settings.temperature,
      topK: settings.topK,
      topP: settings.topP,
      minP: capabilities.supportsMinP ? settings.minP : defaults.minP,
      penalty: _appliesPenalty(settings.penalty, capabilities)
          ? settings.penalty
          : defaults.penalty,
      stopSequences: const <String>[],
      streamBatchTokenThreshold: flushEveryToken
          ? 1
          : defaults.streamBatchTokenThreshold,
    );
  }

  // LiteRT-LM rejects repetition penalties below 1.0 instead of raising them.
  static bool _appliesPenalty(
    double penalty,
    LlamaEngineCapabilities capabilities,
  ) =>
      capabilities.supportsPenalty &&
      (capabilities.runtime != LlamaRuntime.liteRtLm || penalty >= 1.0);

  List<LlamaContentPart> buildChatParts({
    required String text,
    List<LlamaContentPart>? stagedParts,
  }) {
    return <LlamaContentPart>[
      ...?stagedParts,
      if (text.isNotEmpty) LlamaTextContent(text),
    ];
  }

  Future<GenerationStreamResult> consumeStream({
    required Stream<LlamaCompletionChunk> stream,
    required bool thinkingEnabled,
    required int uiNotifyIntervalMs,
    required String Function(String) cleanResponse,
    required bool Function() shouldContinue,
    required void Function(GenerationStreamUpdate update) onUpdate,
    Duration? stallTimeout,
  }) async {
    final stopwatch = Stopwatch()..start();

    var fullResponse = '';
    var fullThinking = '';
    var visibleCleanText = '';
    var cleanTarget = '';
    var generatedTokens = 0;
    var sawFirstToken = false;
    var reachedTokenLimit = false;
    int? firstTokenLatencyMs;
    LlamaGenerationUsage? usage;

    final effectiveNotifyIntervalMs = uiNotifyIntervalMs <= 0
        ? 0
        : uiNotifyIntervalMs;
    var lastUpdateAt = DateTime.fromMillisecondsSinceEpoch(0);
    var lastNotifiedCleanText = '';
    var lastNotifiedThinking = '';
    var streamCancelled = false;
    var pendingTokenDelta = 0;
    var lastArrivalMs = 0;
    double? arrivalGapMs;

    void emitUpdate({bool forceNotify = false, bool flushTokenDelta = false}) {
      final now = DateTime.now();
      final hasVisibleDelta =
          visibleCleanText != lastNotifiedCleanText ||
          fullThinking != lastNotifiedThinking;

      final shouldNotify =
          forceNotify ||
          (hasVisibleDelta &&
              (effectiveNotifyIntervalMs == 0 ||
                  now.difference(lastUpdateAt).inMilliseconds >=
                      effectiveNotifyIntervalMs));

      final shouldFlushTokenDelta =
          pendingTokenDelta > 0 &&
          (forceNotify ||
              flushTokenDelta ||
              shouldNotify ||
              pendingTokenDelta >= _tokenDeltaFlushBatchSize);

      if (!shouldNotify && !shouldFlushTokenDelta) {
        return;
      }

      if (shouldNotify) {
        lastUpdateAt = now;
        lastNotifiedCleanText = visibleCleanText;
        lastNotifiedThinking = fullThinking;
      }

      final generatedTokenDelta = shouldFlushTokenDelta ? pendingTokenDelta : 0;
      if (shouldFlushTokenDelta) {
        pendingTokenDelta = 0;
      }

      onUpdate(
        GenerationStreamUpdate(
          cleanText: visibleCleanText,
          fullThinking: fullThinking,
          shouldNotify: shouldNotify,
          generatedTokenDelta: generatedTokenDelta,
        ),
      );
    }

    void advanceVisibleTextAndEmit({int? flushRemainingMs}) {
      if (!shouldContinue()) {
        streamCancelled = true;
        return;
      }

      final elapsedSinceArrivalMs =
          stopwatch.elapsedMilliseconds - lastArrivalMs;
      final windowMs = (arrivalGapMs ?? _firstRevealWindowMs).clamp(
        _minRevealWindowMs,
        _maxRevealWindowMs,
      );
      final remainingMs = math.max(
        _streamTickIntervalMs,
        windowMs - elapsedSinceArrivalMs,
      );
      // Reveal the backlog over the expected time until the next burst.
      final steps =
          (math.min(remainingMs, flushRemainingMs ?? remainingMs) /
                  _streamTickIntervalMs)
              .ceil();
      final backlog = cleanTarget.length - visibleCleanText.length;
      visibleCleanText = _advanceVisibleText(
        currentText: visibleCleanText,
        targetText: cleanTarget,
        characters: (backlog / steps).ceil(),
      );
      emitUpdate();
    }

    final revealTicker = Timer.periodic(
      const Duration(milliseconds: _streamTickIntervalMs),
      (_) {
        if (!streamCancelled &&
            (visibleCleanText != cleanTarget ||
                visibleCleanText != lastNotifiedCleanText)) {
          advanceVisibleTextAndEmit();
        }
      },
    );

    try {
      final effectiveStream = stallTimeout == null
          ? stream
          : stream.timeout(
              stallTimeout,
              onTimeout: (sink) {
                sink.addError(
                  TimeoutException(
                    'Generation stalled waiting for output.',
                    stallTimeout,
                  ),
                );
              },
            );

      await for (final chunk in effectiveStream) {
        if (!shouldContinue()) {
          streamCancelled = true;
          break;
        }

        usage = chunk.usage ?? usage;
        final content = chunk.text;
        final thinking = thinkingEnabled ? chunk.thinking : '';
        if (chunk.choices.firstOrNull?.finishReason == 'length') {
          reachedTokenLimit = true;
        }

        if (!sawFirstToken &&
            (content.isNotEmpty ||
                thinking.isNotEmpty ||
                chunk.toolCalls.isNotEmpty)) {
          firstTokenLatencyMs = stopwatch.elapsedMilliseconds;
          sawFirstToken = true;
        }

        fullResponse += content;
        fullThinking += thinking
            .replaceAll(r'\n', '\n')
            .replaceAll(r'\r', '\r');
        // The whitespace that ends a reply arrives as a chunk of its own
        // after the text; counting it would raise this chunk-count fallback
        // by one for the same reply.
        final isWhitespaceOnly =
            content.isNotEmpty &&
            content.trim().isEmpty &&
            thinking.trim().isEmpty &&
            chunk.toolCalls.isEmpty;
        final isUsageOnly =
            chunk.usage != null &&
            content.isEmpty &&
            chunk.thinking.isEmpty &&
            chunk.toolCalls.isEmpty;
        if (!isWhitespaceOnly && !isUsageOnly) {
          generatedTokens++;
          pendingTokenDelta += 1;
        }

        final nextTarget = cleanResponse(fullResponse);
        if (nextTarget != cleanTarget) {
          final arrivalMs = stopwatch.elapsedMilliseconds;
          if (cleanTarget.isNotEmpty && nextTarget.startsWith(cleanTarget)) {
            final gapMs = math.min(
              arrivalMs - lastArrivalMs,
              _maxRevealWindowMs,
            );
            final average = arrivalGapMs;
            arrivalGapMs = average == null
                ? gapMs.toDouble()
                : average * 0.7 + gapMs * 0.3;
          }
          lastArrivalMs = arrivalMs;
          cleanTarget = nextTarget;
          if (visibleCleanText.isEmpty ||
              !cleanTarget.startsWith(visibleCleanText)) {
            visibleCleanText = _advanceVisibleText(
              currentText: visibleCleanText,
              targetText: cleanTarget,
              characters: 1,
            );
          }
        }

        emitUpdate();
      }
    } finally {
      revealTicker.cancel();
    }

    var streamElapsedMs = stopwatch.elapsedMilliseconds;
    final flushDeadlineMs = streamElapsedMs + _streamFlushBudgetMs;
    while (!streamCancelled && visibleCleanText != cleanTarget) {
      await Future<void>.delayed(
        const Duration(milliseconds: _streamTickIntervalMs),
      );
      advanceVisibleTextAndEmit(
        flushRemainingMs: math.max(
          _streamTickIntervalMs,
          flushDeadlineMs - stopwatch.elapsedMilliseconds,
        ),
      );
    }

    if (!streamCancelled && shouldContinue()) {
      if (visibleCleanText != lastNotifiedCleanText ||
          fullThinking != lastNotifiedThinking) {
        emitUpdate(forceNotify: true, flushTokenDelta: true);
      } else if (pendingTokenDelta > 0) {
        emitUpdate(flushTokenDelta: true);
      }
    }

    stopwatch.stop();
    if (streamElapsedMs <= 0) {
      streamElapsedMs = stopwatch.elapsedMilliseconds;
    }
    final safeFirstTokenLatencyMs = firstTokenLatencyMs ?? 0;
    final decodeElapsedMs = streamElapsedMs > safeFirstTokenLatencyMs
        ? streamElapsedMs - safeFirstTokenLatencyMs
        : 0;

    return GenerationStreamResult(
      fullResponse: fullResponse,
      fullThinking: fullThinking,
      generatedTokens: generatedTokens,
      firstTokenLatencyMs: firstTokenLatencyMs,
      elapsedMs: streamElapsedMs,
      decodeElapsedMs: decodeElapsedMs,
      usage: usage,
      reachedTokenLimit: reachedTokenLimit,
    );
  }

  String _advanceVisibleText({
    required String currentText,
    required String targetText,
    required int characters,
  }) {
    if (currentText == targetText) {
      return targetText;
    }

    final canPrefixAdvance =
        targetText.length > currentText.length &&
        targetText.startsWith(currentText);
    if (!canPrefixAdvance) {
      return targetText;
    }

    var nextLength = currentText.length + characters;
    if (nextLength >= targetText.length) {
      return targetText;
    }

    nextLength = _alignToUtf16Boundary(targetText, nextLength);
    if (nextLength >= targetText.length) {
      return targetText;
    }

    return targetText.substring(0, nextLength);
  }

  int _alignToUtf16Boundary(String text, int end) {
    if (end <= 0 || end >= text.length) {
      return end;
    }

    final previousCodeUnit = text.codeUnitAt(end - 1);
    final nextCodeUnit = text.codeUnitAt(end);
    if (_isLeadingSurrogate(previousCodeUnit) &&
        _isTrailingSurrogate(nextCodeUnit)) {
      return end + 1;
    }

    return end;
  }

  bool _isLeadingSurrogate(int codeUnit) {
    return codeUnit >= 0xD800 && codeUnit <= 0xDBFF;
  }

  bool _isTrailingSurrogate(int codeUnit) {
    return codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;
  }
}
