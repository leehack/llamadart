import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/local_diffusers_model.dart';
import 'package:llamadart/src/core/image/local_diffusers_stub.dart';
import 'package:test/test.dart';

void main() {
  test('the platform stub refuses without attempting resolution', () async {
    await expectLater(
      resolveLocalDiffusersDirectory(
        LocalDiffusersModel('/private/diffusers'),
        options: ModelLoadOptions.defaults,
        onProgress: (_) =>
            fail('The stub must refuse before reporting progress.'),
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          allOf(contains('filesystem'), isNot(contains('/private'))),
        ),
      ),
    );
  });
}
