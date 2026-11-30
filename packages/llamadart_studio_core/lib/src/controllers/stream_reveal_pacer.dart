import 'dart:async';
import 'dart:math' as math;

import 'chat/chat_workspace_controller.dart';

/// Reveals streamed text at a steady rate between runtime deltas.
///
/// Runtimes deliver text in bursts: llama.cpp flushes eight tokens at a time
/// and the chat parser groups pieces. Each burst is spread over the interval
/// expected before the next one, so the display lags by at most one burst.
class StreamRevealPacer {
  /// Creates a pacer that passes each revealed state to [publish].
  StreamRevealPacer(void Function(ActiveTurnStreamState state) publish)
    : _publish = publish;

  /// Interval between reveal steps.
  static const Duration tickInterval = Duration(milliseconds: 16);

  static const double _minWindowTicks = 4;
  static const double _maxWindowTicks = 38;
  static const double _firstWindowTicks = 8;

  final void Function(ActiveTurnStreamState state) _publish;
  Timer? _timer;
  ActiveTurnStreamState? _target;
  int _shownThinking = 0;
  int _shownText = 0;
  int _ticksSinceArrival = 0;
  double? _arrivalGapTicks;
  bool _unpublished = false;

  /// Sets the latest runtime state; [immediate] reveals all of it at once.
  void push(ActiveTurnStreamState target, {bool immediate = false}) {
    final previous = _target;
    _target = target;
    _unpublished = true;
    if (immediate) {
      _shownThinking = target.thinkingText.length;
      _shownText = target.text.length;
      _emit(target);
      return;
    }
    if (previous != null && _length(target) > _length(previous)) {
      final gap = _ticksSinceArrival.toDouble();
      final average = _arrivalGapTicks;
      _arrivalGapTicks = average == null ? gap : average * 0.7 + gap * 0.3;
      _ticksSinceArrival = 0;
    }
    if (_timer == null) {
      _timer = Timer.periodic(tickInterval, (_) => tick());
      tick();
    }
  }

  /// Advances the reveal by one step.
  void tick() {
    final target = _target;
    if (target == null) {
      return;
    }
    _shownThinking = math.min(_shownThinking, target.thinkingText.length);
    _shownText = math.min(_shownText, target.text.length);
    final thinkingBacklog = target.thinkingText.length - _shownThinking;
    final backlog = thinkingBacklog + target.text.length - _shownText;
    if (backlog > 0) {
      final window = (_arrivalGapTicks ?? _firstWindowTicks).clamp(
        _minWindowTicks,
        _maxWindowTicks,
      );
      final remaining = math.max(1.0, window - _ticksSinceArrival);
      final step = (backlog / remaining).ceil();
      final thinkingStep = math.min(step, thinkingBacklog);
      _shownThinking = _boundary(
        target.thinkingText,
        _shownThinking + thinkingStep,
      );
      _shownText = _boundary(target.text, _shownText + step - thinkingStep);
      _unpublished = true;
    }
    _ticksSinceArrival++;
    if (_unpublished) {
      _emit(target);
    }
  }

  /// Stops revealing and forgets the current turn.
  void reset() {
    _timer?.cancel();
    _timer = null;
    _target = null;
    _shownThinking = 0;
    _shownText = 0;
    _ticksSinceArrival = 0;
    _arrivalGapTicks = null;
    _unpublished = false;
  }

  void _emit(ActiveTurnStreamState target) {
    _unpublished = false;
    _publish(
      ActiveTurnStreamState(
        isGenerating: target.isGenerating,
        conversationId: target.conversationId,
        parentMessageId: target.parentMessageId,
        text: target.text.substring(0, _shownText),
        thinkingText: target.thinkingText.substring(0, _shownThinking),
        toolInvocations: target.toolInvocations,
        tokensGenerated: target.tokensGenerated,
        elapsedMs: target.elapsedMs,
        statusLabel: target.statusLabel,
      ),
    );
  }

  static int _length(ActiveTurnStreamState state) =>
      state.text.length + state.thinkingText.length;

  // Keeps a surrogate pair together so a half character is never shown.
  static int _boundary(String text, int end) {
    if (end <= 0 || end >= text.length) {
      return math.min(end, text.length);
    }
    final isSplitPair =
        (text.codeUnitAt(end - 1) & 0xFC00) == 0xD800 &&
        (text.codeUnitAt(end) & 0xFC00) == 0xDC00;
    return isSplitPair ? end + 1 : end;
  }
}
