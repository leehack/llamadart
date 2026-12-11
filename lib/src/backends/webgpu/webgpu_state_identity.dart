import 'dart:convert';

import 'package:crypto/crypto.dart';

final RegExp _token = RegExp(r'^[A-Za-z0-9_.-]+$');
final RegExp _integerText = RegExp(r'^-?\d+$');

/// The canonical encoding of the context settings a Web bridge core reports
/// with its state identity: K and V cache types, requested flash-attention
/// mode, sequence count, unified KV, full-size SWA cache, and the RoPE
/// frequency base and scale written into the context params.
///
/// This encoding uses the field names and values from `getStateIdentity()`
/// (llama-web-bridge-assets v0.1.103+) in a Web-specific digest domain. RoPE
/// scaling type and YaRN use the defaults of the build that `runtimeBuild`
/// names. Bump the encoding version when a state-affecting field or spelling
/// changes.
///
/// Throws [FormatException] for a value that cannot be encoded
/// unambiguously.
String webStateContextConfigEncoding({
  required String typeK,
  required String typeV,
  required String flashAttn,
  required int nSeqMax,
  required bool kvUnified,
  required bool swaFull,
  required double ropeFreqBase,
  required double ropeFreqScale,
}) => [
  'llamadart-web-state-context/1',
  'type_k=${_tokenValue('typeK', typeK)}',
  'type_v=${_tokenValue('typeV', typeV)}',
  'flash_attn=${_tokenValue('flashAttn', flashAttn)}',
  'n_seq_max=$nSeqMax',
  'kv_unified=$kvUnified',
  'swa_full=$swaFull',
  'rope_freq_base=${_doubleValue('ropeFreqBase', ropeFreqBase)}',
  'rope_freq_scale=${_doubleValue('ropeFreqScale', ropeFreqScale)}',
].join(';');

/// The SHA-256 hex digest of [webStateContextConfigEncoding].
String webStateContextConfigDigest({
  required String typeK,
  required String typeV,
  required String flashAttn,
  required int nSeqMax,
  required bool kvUnified,
  required bool swaFull,
  required double ropeFreqBase,
  required double ropeFreqScale,
}) => sha256
    .convert(
      utf8.encode(
        webStateContextConfigEncoding(
          typeK: typeK,
          typeV: typeV,
          flashAttn: flashAttn,
          nSeqMax: nSeqMax,
          kvUnified: kvUnified,
          swaFull: swaFull,
          ropeFreqBase: ropeFreqBase,
          ropeFreqScale: ropeFreqScale,
        ),
      ),
    )
    .toString();

String _tokenValue(String name, String value) {
  if (!_token.hasMatch(value)) {
    throw FormatException('Invalid state identity $name', value);
  }
  return value;
}

// dart2js prints an integer-valued double without the `.0` the VM and
// dart2wasm print, and a digest must not depend on the compiler.
String _doubleValue(String name, double value) {
  if (!value.isFinite) {
    throw FormatException('Invalid state identity $name', value);
  }
  final text = value.toString();
  return _integerText.hasMatch(text) ? '$text.0' : text;
}
