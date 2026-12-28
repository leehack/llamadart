import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/runtime/llama_cpp_cuda_runtime.dart';
import 'package:test/test.dart';

void main() {
  test('progress reports a clamped fraction only with a known total', () {
    double? fraction(int completed, int? total) => LlamaCppCudaRuntimeProgress(
      stage: LlamaCppCudaRuntimeStage.downloading,
      completedBytes: completed,
      totalBytes: total,
    ).fraction;

    expect(fraction(1, 4), 0.25);
    expect(fraction(5, 4), 1);
    expect(fraction(1, null), isNull);
    expect(fraction(1, 0), isNull);
  });

  test('a runtime failure is a LlamaException that names its reason', () {
    final error = LlamaCppCudaRuntimeException(
      'Disk full.',
      reason: LlamaCppCudaRuntimeFailure.storage,
      details: 'errno = 28',
    );

    expect(error, isA<LlamaException>());
    expect(error.reason, LlamaCppCudaRuntimeFailure.storage);
    expect(error.toString(), contains('Disk full. (errno = 28)'));
  });
}
