import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

const kleinEditPrompt =
    'Change the red circle to blue. Keep the gray background and the dark bar.';
const kleinOrderPrompt =
    'Place the shape from the first image on the left side and the shape from '
    'the second image on the right side, side by side on a white background.';

ImageEditingPixels kleinFixture(
  (int, int, int) Function(int, int) color, {
  int side = 512,
}) {
  final pixels = Uint8List(side * side * 3);
  for (var y = 0; y < side; y++) {
    for (var x = 0; x < side; x++) {
      final (r, g, b) = color(x, y);
      final i = (y * side + x) * 3;
      pixels[i] = r;
      pixels[i + 1] = g;
      pixels[i + 2] = b;
    }
  }
  return ImageEditingPixels.rgb(width: side, height: side, pixels: pixels);
}

int _square(int value) => value * value;

(int, int, int) _circleBar(int x, int y) {
  if (_square(x - 256) + _square(y - 224) <= _square(120)) return (200, 30, 30);
  if (x >= 64 && x < 448 && y >= 432 && y < 464) return (40, 40, 40);
  return (225, 225, 225);
}

ImageEditingPixels kleinLargeCircleBar() =>
    kleinFixture((x, y) => _circleBar(x ~/ 2, y ~/ 2), side: 1024);

Map<String, ImageEditingPixels> kleinOracleInputs() => {
  'circle-bar': kleinFixture(_circleBar),
  'red': kleinFixture(
    (x, y) => _square(x - 256) + _square(y - 256) <= _square(128)
        ? (215, 30, 30)
        : (240, 240, 240),
  ),
  'blue': kleinFixture(
    (x, y) => x >= 128 && x < 384 && y >= 128 && y < 384
        ? (25, 65, 220)
        : (240, 240, 240),
  ),
};

Future<void> main(List<String> arguments) async {
  if (arguments.length != 1) {
    stderr.writeln(
      'Usage: dart run image_flux2_klein_reference_inputs.dart OUTPUT_DIR',
    );
    exitCode = 64;
    return;
  }
  final directory = await Directory(arguments.single).create(recursive: true);
  for (final MapEntry(:key, :value) in kleinOracleInputs().entries) {
    await File('${directory.path}/$key.rgb').writeAsBytes(value.pixels);
  }
}
