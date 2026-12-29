import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:llamadart/src/backends/webgpu/interop.dart';

import 'fake_webgpu_decision_bridge.dart';

/// Every speculative strategy the bridge names in
/// `getCompletionCapabilities().speculativeDecoding`.
const List<String> fakeSpeculativeStrategies = <String>[
  'draft-simple',
  'draft-eagle3',
  'draft-mtp',
  'draft-dflash',
  'draft-dspark',
  'draft-dflash2',
  'ngram-simple',
  'ngram-map-k',
  'ngram-map-k4v',
  'ngram-mod',
  'ngram-cache',
];

/// State identity captured from the v0.1.103 threaded wasm32 core, which
/// introduced the probe, using Stories15M with a 1024-token context.
JSObject fakeWebGpuStateIdentity() =>
    <String, Object>{
          'runtimeBuild':
              'llama-web-bridge-build/1;'
              'owner=ee74f475bb4ed97c1d465686caa1211650f24136;'
              'llama.cpp=1579b02545274244eb159d204218d8dfab37baf0;'
              'ggml=6ae59e0a8438b1aee132e1452ed885e7f4d8ca3b;'
              'patches=283f49b3781c1cea;config=Release;compiler=emcc-6.0.8;'
              'target=wasm32,threaded;backends=cpu,webgpu;options=b48b76ae34e7a373',
          'sessionFormatVersion': 11,
          'contextSize': 1024,
          'typeK': 'f16',
          'typeV': 'f16',
          'flashAttn': 'auto',
          'nSeqMax': 1,
          'kvUnified': false,
          'swaFull': true,
          'ropeFreqBase': 0,
          'ropeFreqScale': 0,
        }.jsify()
        as JSObject;

/// A fake llama-web-bridge instance with the optional completion options
/// probe, the runtime LoRA API and the draft model API.
///
/// Follows the bridge's documented behavior: `getCompletionCapabilities` and
/// `getLoraAdapterCapabilities` report nothing supported until a model load,
/// adapter handles are never reused, and a model load or `dispose` frees every
/// adapter, after which its handle is stale, and the draft model. The probe
/// reports a `draft-*` strategy other than `draft-mtp` only while a draft is
/// loaded. While an `*Error` field is set, matching calls reject with it.
class FakeFeatureBridge {
  /// Creates the fake. Without [withCompletionProbe], [withLoraApi] or
  /// [withDraftModelApi] it models bridge assets that predate
  /// `getCompletionCapabilities`, the LoRA methods or the draft model
  /// methods.
  FakeFeatureBridge({
    this.withCompletionProbe = true,
    this.withLoraApi = true,
    this.withDraftModelApi = true,
    bool withTokenLogprobs = false,
  }) {
    if (withTokenLogprobs) {
      final constructor = (() {}).toJS
        ..setProperty('supportsTokenLogprobs'.toJS, true.toJS);
      object.setProperty('constructor'.toJS, constructor);
    }
    _installModelApi();
    if (withCompletionProbe) _installCompletionProbe();
    if (withLoraApi) _installLoraApi();
    if (withDraftModelApi) _installDraftModelApi();
  }

  /// Whether `getCompletionCapabilities` exists.
  final bool withCompletionProbe;

  /// Whether the LoRA methods exist.
  final bool withLoraApi;

  /// Whether `loadDraftModel` and `unloadDraftModel` exist.
  final bool withDraftModelApi;

  /// `speculativeDecoding` flags `getCompletionCapabilities` reports after a
  /// model load for the n-gram strategies and `draft-mtp`; null omits
  /// `speculativeDecoding`, as bridge assets before speculative decoding do.
  Map<String, bool>? speculativeCapabilities = <String, bool>{
    'ngram-simple': true,
    'ngram-map-k': true,
    'ngram-map-k4v': true,
    'ngram-mod': true,
    'ngram-cache': true,
    'draft-mtp': false,
  };

  /// The `draft-*` strategies the probe reports while a draft is loaded.
  Set<String> draftRuns = <String>{'draft-simple'};

  /// `architecture` that `loadDraftModel` resolves to.
  String draftArchitecture = 'llama';

  /// `strategy` that `loadDraftModel` resolves to, or null to omit it.
  Object? draftStrategy;

  /// Whether `speculativeDecoding` has a `draft-dflash2` key, which bridge
  /// assets older than v0.1.117+ lack.
  bool withDflash2Flag = true;

  /// `diffusionModel` reported after a model load; null omits it, as bridge
  /// assets older than v0.1.117+ do.
  bool? diffusionModel;

  /// Metadata `getModelMetadata` reports.
  Map<String, String> modelMetadata = <String, String>{};

  /// When set, `createCompletion` rejects with it.
  JSObject? completionRejection;

  /// URL of the loaded draft model, or null.
  String? loadedDraft;

  /// URL, `useCache` option and `signal` of each `loadDraftModel` call.
  final List<({String url, bool? useCache, JSAny? signal})> draftLoads =
      <({String url, bool? useCache, JSAny? signal})>[];

  /// When set, `loadDraftModel` waits for it before loading.
  Completer<void>? draftLoadGate;

  /// Options of the last `loadModelFromUrl` call.
  JSObject? lastLoadOptions;

  /// The JS object handed to the backend.
  final JSObject object = JSObject();

  /// [object] as the interop type.
  LlamaWebGpuBridge get bridge => object as LlamaWebGpuBridge;

  /// Flags `getCompletionCapabilities` reports after a model load.
  Map<String, bool> completionCapabilities = <String, bool>{
    'presencePenalty': true,
    'minP': true,
    'thinkingBudget': true,
  };

  /// Replaces the whole `getCompletionCapabilities` result when set.
  JSAny? completionCapabilitiesResult;

  /// `apiVersion` reported by `getLoraAdapterCapabilities`.
  int loraApiVersion = 1;

  /// `supported` reported by `getLoraAdapterCapabilities` after a model load.
  bool loraSupported = true;

  /// Replaces the whole `getLoraAdapterCapabilities` result when set.
  JSAny? loraCapabilitiesResult;

  /// Replaces the `loadLoraAdapter` result when set.
  JSAny? loraLoadResult;

  /// Rejection messages for matching calls.
  String? completionProbeError,
      completionError,
      completionTailError,
      loraProbeError,
      loraLoadError,
      loraSetError,
      loraRemoveError,
      loraClearError,
      draftLoadError,
      draftUnloadError;

  /// When set, `loadDraftModel` rejects with it.
  JSObject? draftLoadRejection;

  /// Rejection messages for `loadLoraAdapter` calls, by source.
  final Map<String, String> loraLoadErrorsBySource = <String, String>{};

  /// Pieces `createCompletion` streams through `onToken`, with the running
  /// text as `currentText`.
  List<String> completionPieces = const <String>['Hello'];

  /// Raw metadata paired with [completionPieces], before UTF-8 decoding.
  List<({int token, List<int> bytes})> completionLogprobPieces = const [];

  /// Every feature call, in order, such as `load`, `probe`, `lora:load`,
  /// `lora:set 7 0.5`, `draft:load` or `draft:unload`.
  final List<String> calls = <String>[];

  /// Options of the last `createCompletion` call.
  JSObject? lastCompletionOptions;

  /// Number of `createCompletion` calls.
  int completionCalls = 0;

  /// Source and `useCache` option of each `loadLoraAdapter` call.
  final List<({String source, bool? useCache})> loraLoads =
      <({String source, bool? useCache})>[];

  /// Scales of the applied adapters, by handle, in first-set order.
  final Map<int, double> appliedAdapters = <int, double>{};

  final Set<int> _liveAdapters = <int>{};
  bool _modelLoaded = false;
  int _nextAdapterHandle = 7;

  /// The value of [name] in [lastCompletionOptions], converted to Dart.
  Object? completionOption(String name) {
    final value = lastCompletionOptions?.getProperty<JSAny?>(name.toJS);
    return value?.dartify();
  }

  /// Whether [lastCompletionOptions] has [name], even as `null`.
  bool hasCompletionOption(String name) =>
      lastCompletionOptions?.hasProperty(name.toJS).toDart ?? false;

  void _installModelApi() {
    object
      ..setProperty(
        'loadModelFromUrl'.toJS,
        ((String url, [JSObject? options]) {
          calls.add('load');
          lastLoadOptions = options;
          _freeAdapters();
          loadedDraft = null;
          _modelLoaded = true;
          return Future<void>.value().toJS;
        }).toJS,
      )
      ..setProperty(
        'createCompletion'.toJS,
        ((String prompt, JSObject options) {
          completionCalls += 1;
          lastCompletionOptions = options;
          final rejection = completionRejection;
          if (rejection != null) return rejectWith(rejection);
          final error = completionError;
          if (error != null) return rejectWithMessage(error);
          final onToken = options.getProperty<JSAny?>('onToken'.toJS);
          final onTokenLogprobs = options.getProperty<JSAny?>(
            'onTokenLogprobs'.toJS,
          );
          final topCount =
              options.getProperty<JSNumber?>('topLogprobs'.toJS)?.toDartInt ??
              0;
          var text = '';
          for (final (index, piece) in completionPieces.indexed) {
            if (index < completionLogprobPieces.length &&
                onTokenLogprobs.isA<JSFunction>()) {
              final (:token, :bytes) = completionLogprobPieces[index];
              final sampled = JSObject()
                ..['token'] = token.toJS
                ..['bytes'] = Uint8List.fromList(bytes).toJS
                ..['logprob'] = (-0.5).toJS;
              final entry = JSObject()
                ..['sampled'] = sampled
                ..['top'] = List<JSObject>.filled(topCount, sampled).toJS;
              (onTokenLogprobs as JSFunction).callAsFunction(
                null,
                [entry].toJS,
              );
            }
            text += piece;
            if (onToken.isA<JSFunction>()) {
              (onToken as JSFunction).callAsFunction(
                null,
                piece.toJS,
                text.toJS,
              );
            }
          }
          final tailError = completionTailError;
          if (tailError != null) return rejectWithMessage(tailError);
          return Future<JSString>.value(text.toJS).toJS;
        }).toJS,
      )
      ..setProperty(
        'loadMultimodalProjector'.toJS,
        ((String url) => Future<JSNumber>.value(1.toJS).toJS).toJS,
      )
      ..setProperty('supportsVision'.toJS, (() => false).toJS)
      ..setProperty('supportsAudio'.toJS, (() => false).toJS)
      ..setProperty(
        'getModelMetadata'.toJS,
        (() => modelMetadata.jsify()! as JSObject).toJS,
      )
      ..setProperty('getContextSize'.toJS, (() => 4096).toJS)
      ..setProperty('isGpuActive'.toJS, (() => false).toJS)
      ..setProperty('getBackendName'.toJS, (() => 'WebGPU (Fake)').toJS)
      ..setProperty('setLogLevel'.toJS, ((int level) {}).toJS)
      ..setProperty('cancel'.toJS, (() {}).toJS)
      ..setProperty(
        'dispose'.toJS,
        (() {
          calls.add('dispose');
          _freeAdapters();
          loadedDraft = null;
          _modelLoaded = false;
          return Future<void>.value().toJS;
        }).toJS,
      );
  }

  void _installCompletionProbe() {
    object.setProperty(
      'getCompletionCapabilities'.toJS,
      (() {
        calls.add('probe');
        final error = completionProbeError;
        if (error != null) return rejectWithMessage(error);
        final result = completionCapabilitiesResult;
        if (result != null) return Future<JSAny?>.value(result).toJS;
        final flags = JSObject();
        for (final name in {
          'presencePenalty',
          'minP',
          'thinkingBudget',
          'thinkingBudgetPauseGrammar',
          'penaltyPromptTokens',
          'penaltyPromptTokensWithGrammar',
          'lazyGrammar',
          ...completionCapabilities.keys,
        }) {
          flags.setProperty(
            name.toJS,
            (_modelLoaded && (completionCapabilities[name] ?? false)).toJS,
          );
        }
        final speculative = speculativeCapabilities;
        if (speculative != null) {
          final strategies = JSObject();
          for (final name in fakeSpeculativeStrategies) {
            if (name == 'draft-dflash2' && !withDflash2Flag) continue;
            final reported = name.startsWith('draft-') && name != 'draft-mtp'
                ? loadedDraft != null && draftRuns.contains(name)
                : speculative[name] ?? false;
            strategies.setProperty(name.toJS, (_modelLoaded && reported).toJS);
          }
          flags.setProperty('speculativeDecoding'.toJS, strategies);
        }
        final diffusion = diffusionModel;
        if (diffusion != null) {
          flags.setProperty(
            'diffusionModel'.toJS,
            _modelLoaded ? diffusion.toJS : null,
          );
        }
        return Future<JSObject>.value(flags).toJS;
      }).toJS,
    );
  }

  void _installLoraApi() {
    object
      ..setProperty(
        'getLoraAdapterCapabilities'.toJS,
        (() {
          calls.add('lora:probe');
          final error = loraProbeError;
          if (error != null) return rejectWithMessage(error);
          final result = loraCapabilitiesResult;
          if (result != null) return Future<JSAny?>.value(result).toJS;
          final capabilities = JSObject()
            ..setProperty('apiVersion'.toJS, loraApiVersion.toJS)
            ..setProperty(
              'supported'.toJS,
              (_modelLoaded && loraSupported).toJS,
            );
          if (!_modelLoaded) {
            capabilities.setProperty(
              'reason'.toJS,
              'WebGPU core is not initialized'.toJS,
            );
          }
          return Future<JSObject>.value(capabilities).toJS;
        }).toJS,
      )
      ..setProperty(
        'loadLoraAdapter'.toJS,
        ((String source, [JSObject? options]) {
          calls.add('lora:load');
          final useCache = options?.getProperty<JSAny?>('useCache'.toJS);
          loraLoads.add((
            source: source,
            useCache: useCache.isA<JSBoolean>()
                ? (useCache as JSBoolean).toDart
                : null,
          ));
          final error = loraLoadErrorsBySource[source] ?? loraLoadError;
          if (error != null) return rejectWithMessage(error);
          final result = loraLoadResult;
          if (result != null) return Future<JSAny?>.value(result).toJS;
          final handle = _nextAdapterHandle++;
          _liveAdapters.add(handle);
          return Future<JSObject>.value(
            JSObject()..setProperty('handle'.toJS, handle.toJS),
          ).toJS;
        }).toJS,
      )
      ..setProperty(
        'setLoraAdapter'.toJS,
        ((int handle, double scale) {
          calls.add('lora:set $handle $scale');
          final error = loraSetError ?? _staleError(handle);
          if (error != null) return rejectWithMessage(error);
          appliedAdapters[handle] = scale;
          return Future<void>.value().toJS;
        }).toJS,
      )
      ..setProperty(
        'removeLoraAdapter'.toJS,
        ((int handle) {
          calls.add('lora:remove $handle');
          final error = loraRemoveError ?? _staleError(handle);
          if (error != null) return rejectWithMessage(error);
          appliedAdapters.remove(handle);
          return Future<void>.value().toJS;
        }).toJS,
      )
      ..setProperty(
        'clearLoraAdapters'.toJS,
        (() {
          calls.add('lora:clear');
          final error = loraClearError;
          if (error != null) return rejectWithMessage(error);
          appliedAdapters.clear();
          return Future<void>.value().toJS;
        }).toJS,
      );
  }

  void _installDraftModelApi() {
    object
      ..setProperty(
        'loadDraftModel'.toJS,
        ((String url, [JSObject? options]) {
          calls.add('draft:load');
          final useCache = options?.getProperty<JSAny?>('useCache'.toJS);
          final signal = options?.getProperty<JSAny?>('signal'.toJS);
          draftLoads.add((
            url: url,
            useCache: useCache.isA<JSBoolean>()
                ? (useCache as JSBoolean).toDart
                : null,
            signal: signal,
          ));
          loadedDraft = null;
          JSPromise<JSAny?> finish() {
            final aborted = signal?.isA<JSObject>() == true
                ? (signal as JSObject).getProperty<JSAny?>('aborted'.toJS)
                : null;
            if (aborted.isA<JSBoolean>() && (aborted as JSBoolean).toDart) {
              return rejectWithMessage('Draft model load was cancelled.');
            }
            final rejection = draftLoadRejection;
            if (rejection != null) return rejectWith(rejection);
            final error = draftLoadError;
            if (error != null) return rejectWithMessage(error);
            loadedDraft = url;
            final info = JSObject()
              ..setProperty('architecture'.toJS, draftArchitecture.toJS);
            final strategy = draftStrategy;
            if (strategy != null) {
              info.setProperty('strategy'.toJS, strategy.jsify());
            }
            return Future<JSAny?>.value(info).toJS;
          }

          final gate = draftLoadGate;
          if (gate == null) return finish();
          return (gate.future.then((_) => null).toJS as JSObject)
              .callMethod<JSPromise<JSAny?>>(
                'then'.toJS,
                ((JSAny? _) => finish()).toJS,
              );
        }).toJS,
      )
      ..setProperty(
        'unloadDraftModel'.toJS,
        (() {
          calls.add('draft:unload');
          final error = draftUnloadError;
          if (error != null) return rejectWithMessage(error);
          loadedDraft = null;
          return Future<void>.value().toJS;
        }).toJS,
      );
  }

  String? _staleError(int handle) => _liveAdapters.contains(handle)
      ? null
      : 'LoRA adapter $handle is not loaded; its model was unloaded or '
            'replaced. Load the adapter again.';

  void _freeAdapters() {
    _liveAdapters.clear();
    appliedAdapters.clear();
  }
}
