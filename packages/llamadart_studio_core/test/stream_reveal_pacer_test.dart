import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:llamadart_studio_core/src/controllers/stream_reveal_pacer.dart';
import 'package:test/test.dart';

ActiveTurnStreamState _state({String text = '', String thinking = ''}) =>
    ActiveTurnStreamState(
      isGenerating: true,
      text: text,
      thinkingText: thinking,
    );

void main() {
  group('StreamRevealPacer', () {
    late List<ActiveTurnStreamState> published;
    late StreamRevealPacer pacer;

    setUp(() {
      published = <ActiveTurnStreamState>[];
      pacer = StreamRevealPacer(published.add);
    });

    tearDown(() => pacer.reset());

    void tickUntil(String text) {
      for (var i = 0; i < 200 && published.last.text != text; i++) {
        pacer.tick();
      }
      expect(published.last.text, text);
    }

    List<int> steps() => <int>[
      published.first.text.length,
      for (var i = 1; i < published.length; i++)
        published[i].text.length - published[i - 1].text.length,
    ];

    test('reveals one burst in small steps', () {
      final burst = 'a' * 40;
      pacer.push(_state(text: burst));
      expect(published.single.text, isNotEmpty);
      expect(published.single.text.length, lessThan(10));

      tickUntil(burst);

      expect(published.length, greaterThanOrEqualTo(6));
      expect(steps().every((int step) => step > 0 && step < 10), isTrue);
      expect(published.every((s) => burst.startsWith(s.text)), isTrue);
    });

    test('spreads a burst over the gap since the previous one', () {
      final first = 'a' * 40;
      pacer.push(_state(text: first));
      for (var i = 0; i < 20; i++) {
        pacer.tick();
      }
      published.clear();
      final second = '$first${'b' * 40}';
      pacer.push(_state(text: second));
      published.add(_state(text: first));
      tickUntil(second);

      expect(published.length, greaterThanOrEqualTo(15));
      expect(steps().skip(1).every((int step) => step <= 3), isTrue);
    });

    test('reveals reasoning before the answer', () {
      pacer.push(_state(thinking: 'r' * 20, text: 'a' * 20));
      for (var i = 0; i < 200 && published.last.text.length < 20; i++) {
        pacer.tick();
      }
      final firstAnswer = published.firstWhere((s) => s.text.isNotEmpty);
      expect(firstAnswer.thinkingText, 'r' * 20);
      expect(published.last.text, 'a' * 20);
    });

    test('keeps surrogate pairs whole', () {
      final text = '😀' * 12;
      pacer.push(_state(text: text));
      tickUntil(text);

      for (final state in published) {
        expect(state.text.length.isEven, isTrue, reason: state.text);
      }
    });

    test('an immediate state is shown whole with its tool calls', () {
      pacer.push(_state(text: 'a' * 40));
      const call = StudioToolInvocation(
        id: 'call_1',
        name: 'getWeather',
        argumentsJson: '{}',
      );
      pacer.push(
        ActiveTurnStreamState(
          isGenerating: true,
          text: 'a' * 80,
          toolInvocations: const <StudioToolInvocation>[call],
        ),
        immediate: true,
      );

      expect(published.last.text, 'a' * 80);
      expect(published.last.toolInvocations.single.id, 'call_1');
    });

    test('reset stops revealing', () {
      pacer.push(_state(text: 'a' * 40));
      pacer.reset();
      published.clear();
      pacer.tick();

      expect(published, isEmpty);
    });
  });
}
