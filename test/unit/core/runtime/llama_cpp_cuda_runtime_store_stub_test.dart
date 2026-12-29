import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/runtime/llama_cpp_cuda_runtime.dart';
import 'package:llamadart/src/core/runtime/llama_cpp_cuda_runtime_store_stub.dart';
import 'package:test/test.dart';

void main() {
  final store = LlamaCppCudaRuntimeStore(directory: 'unused');
  const variant = LlamaCppCudaVariant.cuda12;
  const installation = LlamaCppCudaRuntimeInstallation(
    variant: variant,
    nativeTag: 'v1.0.0',
    archiveSha256: '',
    directory: 'unused',
    sizeInBytes: 0,
    isCurrent: true,
  );
  final unsupported = throwsA(isA<LlamaUnsupportedException>());

  test('every method is unsupported', () async {
    expect(() => store.describe(variant), unsupported);
    await expectLater(store.checkHost(variant), unsupported);
    await expectLater(store.find(variant), unsupported);
    await expectLater(store.install(variant), unsupported);
    await expectLater(store.list(), unsupported);
    await expectLater(store.verify(installation), unsupported);
    await expectLater(store.remove(installation), unsupported);
  });
}
