import 'dart:io';

import 'package:llamadart/llamadart.dart';

Future<void> main(List<String> args) async {
  if (args.length != 4) {
    stderr.writeln(
      'Usage: dart run bin/llamadart_whole_file_asr_example.dart '
      '<voxtral|granite-speech> <model.gguf> <mmproj.gguf> <audio.wav>',
    );
    exitCode = 64;
    return;
  }
  final adapter = switch (args[0]) {
    'voxtral' => const VoxtralAsrAdapter(),
    'granite-speech' => const GraniteSpeechAsrAdapter(),
    _ => throw ArgumentError.value(args[0], 'adapter', 'Unknown model family'),
  };
  final recognizer = await SpeechToTextEngine.load(
    SpeechToTextModel(
      ModelSource.path(args[1]),
      projector: ModelSource.path(args[2]),
      adapter: adapter,
    ),
  );
  try {
    final result = await recognizer.transcribeOnce(
      SpeechToTextRequest(audio: SpeechAudioFileInput(args[3])),
    );
    stdout.writeln(result.text);
  } finally {
    await recognizer.dispose();
  }
}
