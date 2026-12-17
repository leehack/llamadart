import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../../core/exceptions.dart';
import '../../core/models/model_source.dart';
import 'interop.dart';
import 'webgpu_errors.dart';

/// Keeps browser objects intact across the Dart-to-JavaScript boundary.
JSObject webGpuCallerSource(WebModelSource source) {
  try {
    if (source.files.length == 1) {
      return JSObject.fromInteropObject(source.files.single);
    }
    return source.files.map(JSObject.fromInteropObject).toList().toJS;
  } on TypeError {
    throw LlamaArgumentException(
      'Pass browser Blob, File or FileSystemFileHandle objects.',
      name: 'source',
    );
  }
}

/// Checks the selected core and, in worker mode, its handshake.
Future<void> requireWebGpuCallerSource(
  LlamaWebGpuBridge bridge, {
  required bool companions,
}) async {
  final JSAny? raw;
  try {
    raw = await bridge.preflightCore()?.toDart;
  } catch (error) {
    if (webGpuCoreAssetError(error)?.code == 'CORE_ASSET_UNAVAILABLE' ||
        webGpuCrossOriginIsolationError(error) != null) {
      rethrow;
    }
    throw webGpuCallerSourceUnsupported(companions);
  }
  if (raw.isA<JSObject>()) {
    final result = raw as WebGpuCorePreflightResult;
    final flag = companions
        ? result.callerModelSourceListsAndCompanions
        : result.callerModelSource;
    if (flag.isA<JSBoolean>() && (flag as JSBoolean).toDart) return;
  }
  throw webGpuCallerSourceUnsupported(companions);
}

/// Reports the bridge capability required by a browser file operation.
LlamaUnsupportedException webGpuCallerSourceUnsupported(bool companions) {
  final capability = companions
      ? 'caller-held GGUF shards, projectors and drafts '
            '(callerModelSourceListsAndCompanions)'
      : 'a single caller-held GGUF (callerModelSource)';
  return LlamaUnsupportedException(
    'The selected llama.cpp Web core or bridge worker does not report '
    'support for $capability. Install matching bridge, worker and core '
    'assets v0.1.106+ with dart run llamadart:web_setup.',
  );
}

/// Translates caller-file failures without disclosing the browser's filename.
LlamaException webGpuCallerSourceError(
  Object error, {
  required String asset,
  required bool companions,
}) {
  if (error is LlamaException) return error;
  final unloaded = webGpuModelUnloadedError(error);
  if (unloaded != null) return unloaded;
  String? code;
  try {
    final value = (error as JSObject)['code'];
    if (value.isA<JSString>()) code = (value as JSString).toDart;
  } catch (_) {
    // Browser errors may have no bridge error code.
  }
  return switch (code) {
    'MODEL_SOURCE_UNSUPPORTED' => webGpuCallerSourceUnsupported(companions),
    'MODEL_SOURCE_SPLIT_UNSUPPORTED' => LlamaArgumentException(
      'Pass the full ordered shard list for a split GGUF target. '
      'A caller-held projector or draft takes one unsplit GGUF.',
      name: 'source',
    ),
    'MODEL_SOURCE_INVALID' => LlamaArgumentException(
      'The caller-held $asset is invalid. Pass readable GGUF browser files '
      'and supply every shard in order for a split target.',
      name: 'source',
    ),
    'MODEL_SOURCE_CHANGED' => LlamaModelException(
      'The caller-held $asset changed while the runtime was using it.',
    ),
    'MODEL_SOURCE_BUSY' => LlamaModelException(
      'The caller-held $asset is locked. Close other writers and sync '
      'access handles before loading it.',
    ),
    'MODEL_READ_FAILED' => LlamaModelException(
      'The runtime could not read the caller-held $asset.',
    ),
    _ => LlamaModelException(
      'The runtime could not load the caller-held $asset.',
    ),
  };
}
