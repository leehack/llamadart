import 'dart:ffi';

import '../../core/exceptions.dart';
import '../../hook/native_release_pins.dart';
import 'build_identity.dart';

export '../../hook/native_release_pins.dart'
    show
        admittedLlamaCppCommit,
        admittedLlamaCppRelease,
        admitsRuntimeBuildIdentity;

/// The refusal for a runtime that [admitsRuntimeBuildIdentity] rejects.
LlamaUnsupportedException runtimeNotAdmitted({
  required String capability,
  required String? identity,
}) {
  final reported = identity == null
      ? 'no build identity (it predates llama_dart_build_identity)'
      : identity.isEmpty
      ? 'an empty build identity'
      : 'the build identity "$identity"';
  return LlamaUnsupportedException(
    '$capability needs a llamadart-native runtime built from llama.cpp '
    '$admittedLlamaCppRelease ($admittedLlamaCppCommit), and the loaded '
    'runtime reports $reported. Use the llamadart-native '
    '$llamaCppTag release and remove any native release override.',
  );
}

/// Refuses [library] unless it reports an admitted build identity.
///
/// A library without the export is refused too, unless [identityOptional]
/// marks it as a sibling of a runtime that was already admitted.
void requireAdmittedLibrary(
  DynamicLibrary library, {
  required String capability,
  bool identityOptional = false,
}) {
  final identity = readLibraryBuildIdentity(library);
  if (identity == null && identityOptional) return;
  if (!admitsRuntimeBuildIdentity(identity)) {
    throw runtimeNotAdmitted(capability: capability, identity: identity);
  }
}

/// Refuses the runtime the native assets resolve to unless it reports an
/// admitted build identity.
void requireAdmittedPrimaryRuntime({
  required bool isWindows,
  required String capability,
}) {
  final identity = readNativeBuildIdentity(isWindows: isWindows);
  if (!admitsRuntimeBuildIdentity(identity)) {
    throw runtimeNotAdmitted(capability: capability, identity: identity);
  }
}
