import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/image_preview_request.dart';
import 'package:test/test.dart';

void main() {
  test('opts into one projection per completed step by default', () {
    const request = PreviewImageGenerationRequest(prompt: 'a red fox');
    expect(request, isA<ImageGenerationRequest>());
    expect(request.preview.interval, 1);
    expect(request.prompt, 'a red fox');
  });

  test('validates the native preview interval before generation', () {
    for (final n in [0, -1, ImageGenerationRequest.maxSteps + 1]) {
      expect(
        () => validateImagePreviewOptions(ImagePreviewOptions(interval: n)),
        throwsA(isA<LlamaImageGenerationException>()),
      );
    }
    for (final n in [1, ImageGenerationRequest.maxSteps]) {
      expect(
        () => validateImagePreviewOptions(ImagePreviewOptions(interval: n)),
        returnsNormally,
      );
    }
  });
}
