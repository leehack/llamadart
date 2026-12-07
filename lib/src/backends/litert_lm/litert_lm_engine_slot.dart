import 'dart:ffi';

typedef _AbiVersionNative = Int32 Function();
typedef _AbiVersionDart = int Function();
typedef _CreateNative = Pointer<Void> Function();
typedef _CreateDart = Pointer<Void> Function();
typedef _EngineNative = Pointer<Void> Function(Pointer<Void>);
typedef _EngineDart = Pointer<Void> Function(Pointer<Void>);
typedef _ForgetNative = Void Function(Pointer<Void>);
typedef _ForgetDart = void Function(Pointer<Void>);

/// The native engine owner slot of litert-lm-native `v0.20.1-2`+.
///
/// A slot holds the engine that `litert_lm_native_engine_slot_create_engine`
/// creates, so the engine has a native owner before the creating call returns
/// to Dart. Every export must resolve and report ABI 1; an older or partial
/// runtime keeps the direct `litert_lm_engine_create` path.
final class LiteRtLmEngineSlotApi {
  LiteRtLmEngineSlotApi._(DynamicLibrary library)
    : _create = library.lookupFunction<_CreateNative, _CreateDart>(
        _createSymbol,
      ),
      createEngineAddress = library
          .lookup<Void>('litert_lm_native_engine_slot_create_engine')
          .address,
      _engine = library.lookupFunction<_EngineNative, _EngineDart>(
        'litert_lm_native_engine_slot_engine',
      ),
      _forget = library.lookupFunction<_ForgetNative, _ForgetDart>(
        'litert_lm_native_engine_slot_forget',
      ),
      _release = library.lookupFunction<_ForgetNative, _ForgetDart>(
        'litert_lm_native_engine_slot_release',
      ),
      _finalizer = NativeFinalizer(
        library.lookup<NativeFinalizerFunction>(
          'litert_lm_native_engine_slot_release',
        ),
      );

  static const _createSymbol = 'litert_lm_native_engine_slot_create';

  static const _symbols = <String>[
    'litert_lm_native_engine_slot_abi_version',
    _createSymbol,
    'litert_lm_native_engine_slot_create_engine',
    'litert_lm_native_engine_slot_engine',
    'litert_lm_native_engine_slot_release',
    'litert_lm_native_engine_slot_forget',
  ];

  final _CreateDart _create;
  final _EngineDart _engine;
  final _ForgetDart _forget;
  final _ForgetDart _release;
  final NativeFinalizer _finalizer;

  /// Address of `litert_lm_native_engine_slot_create_engine`, for the helper.
  final int createEngineAddress;

  /// Resolves the complete API, or returns null for an absent, partial or
  /// unknown-version runtime.
  static LiteRtLmEngineSlotApi? probe(DynamicLibrary library) {
    for (final symbol in _symbols) {
      if (!library.providesSymbol(symbol)) return null;
    }
    final version = library.lookupFunction<_AbiVersionNative, _AbiVersionDart>(
      _symbols.first,
    )();
    return version == 1 ? LiteRtLmEngineSlotApi._(library) : null;
  }

  /// Creates a slot owned by the returned object, or null when native
  /// allocation failed.
  LiteRtLmEngineSlotOwner? createOwner() {
    final slot = _create();
    return slot == nullptr ? null : LiteRtLmEngineSlotOwner._(this, slot);
  }
}

/// Holds a slot's owner reference through a [NativeFinalizer].
///
/// The finalizer deletes the slot's engine once this owner is collected or,
/// while it is still reachable, when the owning isolate dies or at
/// isolate-group shutdown, including while the engine creation is still
/// running. The [NativeFinalizer] belongs to the
/// runtime's [LiteRtLmEngineSlotApi]: an owner collected together with that API
/// never runs it, so a quarantined runtime stays referenced for the worker's
/// lifetime. A creation that outlives its owner deletes its engine on the
/// creating thread before it returns.
final class LiteRtLmEngineSlotOwner implements Finalizable {
  LiteRtLmEngineSlotOwner._(this._api, this.slot) {
    _api._finalizer.attach(this, slot, detach: this);
  }

  final LiteRtLmEngineSlotApi _api;

  /// The native slot, passed to the creating call by address.
  final Pointer<Void> slot;
  bool _createReturned = false;
  bool _consumed = false;

  /// Records the creating call's completion receipt, which [forget] requires.
  void createReturned() => _createReturned = true;

  /// The engine the slot holds once creation has returned, or null.
  ///
  /// Throws [StateError] after [forget] or [release] dropped the slot.
  Pointer<Void> get engine {
    if (_consumed) throw StateError('Engine slot already dropped.');
    return _api._engine(slot);
  }

  /// Takes the engine over and drops the slot.
  ///
  /// The native `forget` drops an engine that a still-running create stores
  /// afterwards, so it is refused until [createReturned].
  void forget() {
    if (!_createReturned) {
      throw StateError('Engine slot forgotten before its create returned.');
    }
    if (_consumed) return;
    _consumed = true;
    _api._finalizer.detach(this);
    _api._forget(slot);
  }

  /// Deletes the slot's engine, if any, and drops the slot. Idempotent, and a
  /// no-op after [forget].
  void release() {
    if (_consumed) return;
    _consumed = true;
    _api._finalizer.detach(this);
    _api._release(slot);
  }
}
