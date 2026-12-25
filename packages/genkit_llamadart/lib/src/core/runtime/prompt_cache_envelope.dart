import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';

const int kMaxPromptCacheEnvelopeOverheadBytes = 1024 * 1024;
const int _maxMetadataBytes = 16 * 1024;
const int _envelopeMagic = 0x4c445043; // LDPC
const int _nativeMagic = 0x6767736e; // LLAMA_FILE_MAGIC_GGSN
const int _version = 1;
const int _digestOffset = 8;
const int _metadataLengthOffset = 40;
const int _metadataOffset = 44;
const int _framingBytes = 48;
const int _wordBytes = 4;
const int _nativeTokensOffset = 12;
final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

final class PromptCacheEnvelope {
  PromptCacheEnvelope._(
    this.modelSha256,
    this.identity,
    this.tokens,
    this.stateBytes,
  );

  final String modelSha256;
  final LlamaStateIdentity identity;
  final List<int> tokens;
  final Uint8List stateBytes;

  static Uint8List encode({
    required String modelSha256,
    required LlamaStateIdentity identity,
    required List<int> tokens,
    required Uint8List stateBytes,
  }) {
    if (tokens.isEmpty ||
        tokens.length >= identity.contextSize ||
        !_isSha256Hex(modelSha256) ||
        stateBytes.length > 0xffffffff) {
      throw _invalid();
    }
    final metadata = utf8.encode(
      jsonEncode({
        'version': _version,
        'modelSha256': modelSha256,
        'runtimeBuild': identity.runtimeBuild,
        'contextConfigDigest': identity.contextConfigDigest,
        'sessionFormatVersion': identity.sessionFormatVersion,
        'contextSize': identity.contextSize,
        'tokenCount': tokens.length,
      }),
    );
    final overhead =
        _framingBytes + metadata.length + tokens.length * _wordBytes;
    if (metadata.length > _maxMetadataBytes ||
        overhead > kMaxPromptCacheEnvelopeOverheadBytes) {
      throw _invalid();
    }
    if (!_matchesNativeHeader(stateBytes, identity, tokens)) {
      throw LlamaUnsupportedException(
        'The native prompt cache uses an unrecognized session layout or token metadata.',
      );
    }

    final bytes = Uint8List(overhead + stateBytes.length);
    final words = ByteData.sublistView(bytes);
    words.setUint32(0, _envelopeMagic);
    words.setUint16(4, _version);
    words.setUint32(_metadataLengthOffset, metadata.length);
    bytes.setAll(_metadataOffset, metadata);
    var offset = _metadataOffset + metadata.length;
    for (final token in tokens) {
      words.setInt32(offset, token);
      offset += _wordBytes;
    }
    words.setUint32(offset, stateBytes.length);
    bytes.setAll(offset + _wordBytes, stateBytes);
    final digest = sha256.convert(
      Uint8List.sublistView(bytes, _metadataLengthOffset),
    );
    bytes.setAll(_digestOffset, digest.bytes);
    return bytes;
  }

  static PromptCacheEnvelope decode(
    Uint8List bytes, {
    required int maxStateBytes,
  }) {
    if (bytes.length <= _framingBytes ||
        bytes.length - kMaxPromptCacheEnvelopeOverheadBytes > maxStateBytes) {
      throw _invalid();
    }
    final words = ByteData.sublistView(bytes);
    if (words.getUint32(0) != _envelopeMagic ||
        words.getUint16(4) != _version ||
        words.getUint16(6) != 0) {
      throw _invalid();
    }
    final digest = sha256.convert(
      Uint8List.sublistView(bytes, _metadataLengthOffset),
    );
    for (var i = 0; i < digest.bytes.length; i++) {
      if (bytes[_digestOffset + i] != digest.bytes[i]) throw _invalid();
    }

    final metadataLength = words.getUint32(_metadataLengthOffset);
    if (metadataLength == 0 ||
        metadataLength > _maxMetadataBytes ||
        metadataLength > bytes.length - _framingBytes) {
      throw _invalid();
    }
    final tokenOffset = _metadataOffset + metadataLength;
    final Object? decoded;
    try {
      decoded = jsonDecode(
        utf8.decode(Uint8List.sublistView(bytes, _metadataOffset, tokenOffset)),
      );
    } on FormatException {
      throw _invalid();
    }
    if (decoded is! Map<String, dynamic> || decoded.length != 7) {
      throw _invalid();
    }
    final version = decoded['version'];
    final modelSha256 = decoded['modelSha256'];
    final runtimeBuild = decoded['runtimeBuild'];
    final contextConfigDigest = decoded['contextConfigDigest'];
    final sessionFormatVersion = decoded['sessionFormatVersion'];
    final contextSize = decoded['contextSize'];
    final tokenCount = decoded['tokenCount'];
    if (version is! int ||
        version != _version ||
        modelSha256 is! String ||
        !_isSha256Hex(modelSha256) ||
        runtimeBuild is! String ||
        runtimeBuild.trim().isEmpty ||
        contextConfigDigest is! String ||
        contextConfigDigest.trim().isEmpty ||
        sessionFormatVersion is! int ||
        sessionFormatVersion < 1 ||
        contextSize is! int ||
        contextSize < 1 ||
        tokenCount is! int ||
        tokenCount < 1 ||
        tokenCount >= contextSize ||
        tokenCount > (bytes.length - tokenOffset - _wordBytes) ~/ _wordBytes ||
        tokenCount >
            (kMaxPromptCacheEnvelopeOverheadBytes -
                    _framingBytes -
                    metadataLength) ~/
                _wordBytes) {
      throw _invalid();
    }
    final lengthOffset = tokenOffset + tokenCount * _wordBytes;
    final stateOffset = lengthOffset + _wordBytes;
    final stateLength = words.getUint32(lengthOffset);
    if (stateLength == 0 ||
        stateLength > maxStateBytes ||
        stateLength != bytes.length - stateOffset) {
      throw _invalid();
    }

    final identity = LlamaStateIdentity(
      runtimeBuild: runtimeBuild,
      sessionFormatVersion: sessionFormatVersion,
      contextSize: contextSize,
      contextConfigDigest: contextConfigDigest,
    );
    final tokens = List<int>.generate(
      tokenCount,
      (i) => words.getInt32(tokenOffset + i * _wordBytes),
      growable: false,
    );
    final state = Uint8List.sublistView(bytes, stateOffset);
    if (!_matchesNativeHeader(state, identity, tokens)) throw _invalid();
    return PromptCacheEnvelope._(
      modelSha256,
      identity,
      tokens,
      Uint8List.fromList(state),
    );
  }

  // llama.cpp writes a session header before the opaque tensor state.
  static bool _matchesNativeHeader(
    Uint8List state,
    LlamaStateIdentity identity,
    List<int> tokens,
  ) {
    if (state.length <= _nativeTokensOffset) return false;
    final words = ByteData.sublistView(state);
    final count = words.getUint32(8, Endian.little);
    if (words.getUint32(0, Endian.little) != _nativeMagic ||
        words.getUint32(4, Endian.little) != identity.sessionFormatVersion ||
        count != tokens.length ||
        count >= identity.contextSize ||
        count > (state.length - _nativeTokensOffset - 1) ~/ _wordBytes) {
      return false;
    }
    for (var i = 0; i < count; i++) {
      if (words.getInt32(_nativeTokensOffset + i * _wordBytes, Endian.little) !=
          tokens[i]) {
        return false;
      }
    }
    return true;
  }

  static bool _isSha256Hex(String value) =>
      value.length == 64 && _sha256Hex.hasMatch(value);

  static LlamaStateException _invalid() =>
      LlamaStateException('The prompt cache envelope is invalid or oversized.');
}
