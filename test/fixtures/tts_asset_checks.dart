import 'dart:ffi';
import 'dart:mirrors';

import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';

void main(List<String> args) {
  final mode = args.first;
  final isWindows = mode == 'windows-wrapper';
  // Load the original first so dyld cannot use the copy's install name for it.
  final primary = DynamicLibrary.open(args[1]);
  final wrapper = DynamicLibrary.open(args[2]);
  final selected = isWindows ? wrapper : primary;
  const abortSymbol = 'llama_dart_cancel_flag_abort_callback';
  final primaryAbort = primary.lookup<NativeType>(abortSymbol);
  final wrapperAbort = wrapper.lookup<NativeType>(abortSymbol);
  if (primaryAbort == wrapperAbort) {
    throw StateError(
      'The two native assets share the same $abortSymbol address',
    );
  }
  final service = LlamaCppService(isWindows: isWindows);
  final library = reflectClass(LlamaCppService).owner as LibraryMirror;
  final api = reflect(service).invoke(
    MirrorSystem.getSymbol('_resolveTtsApi', library),
    const [],
    {#candidates: const <String>[]},
  );
  final version = (api.getField(#apiVersion).reflectee as int Function())();
  if (version != 1) throw StateError('Unexpected TTS ABI $version');
  for (final field in [
    'apiVersion',
    'requestDefault',
    'getInfo',
    'init',
    'free',
    'start',
    'step',
    'cancel',
    'reset',
    'getOutputInfo',
    'readPcm',
    'lastError',
  ]) {
    if (api.getField(Symbol(field)).reflectee is! Function) {
      throw StateError('Unresolved required TTS binding $field');
    }
  }
  final free = api.getField(#freeAddress).reflectee as Pointer<NativeType>;
  if (free == nullptr) throw StateError('Unresolved TTS release address');
  final streams = api.getField(#startStreaming).reflectee != null;
  final abort = api.getField(#abortCallback).reflectee as Pointer<NativeType>;
  var pinned = false;
  if (streams) {
    final resolvedAddress =
        (library
                    .invoke(
                      MirrorSystem.getSymbol('_ttsAssetSymbol', library),
                      const ['llama_dart_tts_start_streaming'],
                      {#isWindows: isWindows},
                    )
                    .reflectee
                as Pointer<NativeType>)
            .address;
    final expectedAddress = selected
        .lookup<NativeType>('llama_dart_tts_start_streaming')
        .address;
    if (resolvedAddress != expectedAddress) {
      throw StateError(
        'llama_dart_tts_start_streaming bound to $resolvedAddress, '
        'expected $expectedAddress',
      );
    }
    pinned = true;
  }
  final expected = isWindows ? wrapperAbort : primaryAbort;
  if (abort != expected) {
    throw StateError('$abortSymbol bound to $abort, expected $expected');
  }
  print(
    'TTS_ASSET_DISCOVERY $mode ABI=$version required=12 '
    'streaming=$streams pinned=$pinned',
  );
}
