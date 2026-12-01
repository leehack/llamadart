import 'dart:ffi';
import 'dart:mirrors';

import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';

void main(List<String> args) {
  final [mode, assetPath] = args;
  final isWindows = mode == 'windows-wrapper';
  final service = reflect(LlamaCppService(isWindows: isWindows));
  final library = reflectClass(LlamaCppService).owner as LibraryMirror;
  final resolver = MirrorSystem.getSymbol(
    '_resolveReasoningBudgetApi',
    library,
  );
  final api = service.invoke(resolver, const [], {
    #candidates: const <String>[],
  });
  if (api.getField(#init).reflectee is! Function) {
    throw StateError('Unresolved required reasoning-budget binding');
  }

  final multi = api.getField(#initMulti).reflectee != null;
  final asset = DynamicLibrary.open(assetPath);
  for (final name in [
    'llama_dart_sampler_init_reasoning_budget',
    if (multi) 'llama_dart_sampler_init_reasoning_budget_multi',
  ]) {
    final resolved =
        library
                .invoke(
                  MirrorSystem.getSymbol(
                    '_reasoningBudgetAssetSymbol',
                    library,
                  ),
                  [name],
                  {#isWindows: isWindows},
                )
                .reflectee
            as Pointer<NativeType>;
    final expected = asset.lookup<NativeType>(name);
    if (resolved.address != expected.address) {
      throw StateError(
        '$name bound to ${resolved.address}, expected ${expected.address}',
      );
    }
  }
  if (multi) {
    service.invoke(resolver, const [], {#requireMultiEnd: true});
  }
  print('REASONING_BUDGET_ASSET_DISCOVERY $mode multi=$multi pinned=true');
}
