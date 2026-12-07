// Model-free subprocess: returns from main with a slot owner still reachable,
// so its finalizer runs at shutdown. The fixture library reports whether the
// finalizer called into a slot that was already freed.
import 'dart:ffi';

import 'package:llamadart/src/backends/litert_lm/litert_lm_engine_slot.dart';

late final LiteRtLmEngineSlotOwner retainedOwner;

void main(List<String> args) {
  final api = LiteRtLmEngineSlotApi.probe(DynamicLibrary.open(args[0]))!;
  final owner = retainedOwner = api.createOwner()!;
  switch (args[1]) {
    case 'release':
      owner.release();
    case 'forget':
      owner
        ..createReturned()
        ..forget();
    case 'attached':
      return;
    default:
      throw StateError('unknown mode ${args[1]}');
  }
  // A refused create hands back the creation reference without touching the
  // settings, which frees the slot the owner has already dropped.
  final createEngine =
      Pointer<
            NativeFunction<Int Function(Pointer<Void>, Pointer<Void>)>
          >.fromAddress(api.createEngineAddress)
          .asFunction<int Function(Pointer<Void>, Pointer<Void>)>();
  if (createEngine(owner.slot, Pointer<Void>.fromAddress(1)) != 3) {
    throw StateError('the owner-released slot accepted a create');
  }
}
