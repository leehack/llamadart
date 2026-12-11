import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/config/control_vector_config.dart';
import 'package:test/test.dart';

void main() {
  test('takes finite strengths and ordered int32 bounds', () {
    checkControlVectorArguments(const [1, -0.5, 0]);
    checkControlVectorArguments(const [1], layerStart: 2, layerEnd: 2);
    checkControlVectorArguments(const [1], layerStart: 1, layerEnd: 2147483647);
    checkControlVectorArguments(const []);
  });

  test('names the argument it refuses', () {
    void refuses(
      String name,
      List<double> strengths, {
      int? layerStart,
      int? layerEnd,
    }) => expect(
      () => checkControlVectorArguments(
        strengths,
        layerStart: layerStart,
        layerEnd: layerEnd,
      ),
      throwsA(
        isA<LlamaArgumentException>().having(
          (error) => error.name,
          'name',
          name,
        ),
      ),
      reason: '$strengths $layerStart $layerEnd',
    );

    refuses('vectors', [double.nan]);
    refuses('vectors', [1, double.negativeInfinity]);
    for (final bound in [-1, 0, 2147483648]) {
      refuses('layerStart', [1], layerStart: bound);
      refuses('layerEnd', [1], layerEnd: bound);
    }
    refuses('layerStart', [1], layerStart: 3, layerEnd: 2);
    refuses('layerStart', [], layerStart: 1);
    refuses('layerEnd', [], layerEnd: 1);
  });
}
