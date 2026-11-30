import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'case_catalog.dart';
import 'manifest.dart';

const multimodalChatModalities = ['image', 'audio'];

String multimodalChatPrompt(String modality) =>
    multimodalChatFixture['${modality}_prompt'] as String;

Map<String, String> multimodalChatHashes(String modality) => {
  for (final trial
      in (multimodalChatFixture['${modality}_trials'] as List)
          .cast<Map<String, String>>())
    trial['answer']!: trial['sha256']!,
};

/// Reduces the adapter's actual user-message wire record without retaining
/// base64 media. Malformed or reordered parts cannot match the fixture.
Map<String, dynamic>? multimodalChatRequest(Object? messages) {
  if (messages is! List || messages.length != 1) return null;
  final message = messages.single;
  if (message is! Map || message['role'] != 'user') return null;
  final parts = message['content'];
  if (parts is String) return {'prompt': parts};
  if (parts is! List || parts.length != 2) return null;
  final text = parts.first;
  final media = parts.last;
  if (text is! Map ||
      text['type'] != 'text' ||
      text['text'] is! String ||
      media is! Map) {
    return null;
  }
  const imagePrefix = 'data:image/jpeg;base64,';
  final type = media['type'];
  final part = media[type];
  if (part is! Map) return null;
  final (modality, base64) = switch ((type, part['url'])) {
    ('image_url', String url) when url.startsWith(imagePrefix) => (
      'image',
      url.substring(imagePrefix.length),
    ),
    ('input_audio', _) when part['format'] == 'audio' => (
      'audio',
      part['data'],
    ),
    _ => (null, null),
  };
  if (base64 is! String || base64.isEmpty) return null;
  try {
    return {
      'prompt': text['text'],
      'modality': modality,
      'media_sha256': sha256.convert(base64Decode(base64)).toString(),
    };
  } on FormatException {
    return null;
  }
}

Map<String, Object> _expectedRequest(String modality, [String? digest]) => {
  'prompt': multimodalChatPrompt(modality),
  if (digest != null) ...{'modality': modality, 'media_sha256': digest},
};

Map<String, bool> _expectedCapabilities(bool enabled) => {
  'projector': enabled,
  'supports_vision': enabled,
  'supports_audio': enabled,
  'report_vision': enabled,
  'report_audio': enabled,
};

bool _validAnswer(
  Object? trial,
  String expected,
  String modality,
  ValidationProfile profile, [
  String? digest,
]) =>
    trial is Map &&
    canonicalJson(trial['request']) ==
        canonicalJson(_expectedRequest(modality, digest)) &&
    trial['prompt'] == multimodalChatPrompt(modality) &&
    trial['max_tokens'] == profile.maxTokens &&
    trial['enable_thinking'] == false &&
    trial['thinking'] == '' &&
    trial['tools'] == null &&
    trial['tool_choice'] == null &&
    trial['grammar'] == null &&
    canonicalJson(trial['stop_sequences']) == '[]' &&
    trial['tool_call_deltas'] is List &&
    (trial['tool_call_deltas'] as List).isEmpty &&
    trial['cancel_requested'] == false &&
    trial['stream_completed'] == true &&
    trial['completion_order_valid'] == true &&
    canonicalJson(trial['finish_reasons']) == '["stop"]' &&
    trial['content'] is String &&
    (trial['content'] as String).trim().toLowerCase().replaceFirst(
          RegExp(r'[.!]$'),
          '',
        ) ==
        expected;

/// Checks content, order, input hashes, completion, and typed refusal evidence.
bool validMultimodalChatEvidence(
  String id,
  Map<String, dynamic> record,
  ValidationProfile profile,
) {
  if (!profile.isMultimodalChat ||
      record['projector_sha256'] != profile.chatProjector!['sha256']) {
    return false;
  }
  if (id == 'V03.projector') {
    if (canonicalJson(record['capabilities']) !=
        canonicalJson({
          'initial': _expectedCapabilities(true),
          'unloaded': _expectedCapabilities(false),
          'source_reloaded': _expectedCapabilities(true),
          'source_unloaded': _expectedCapabilities(false),
          'path_reloaded': _expectedCapabilities(true),
        })) {
      return false;
    }
    final refusals = record['refusals'];
    if (refusals is! Map ||
        refusals.length != multimodalChatModalities.length) {
      return false;
    }
    for (final modality in multimodalChatModalities) {
      final refusal = refusals[modality];
      if (refusal is! Map ||
          refusal['error_type'] != 'LlamaUnsupportedException' ||
          refusal['message'] is! String ||
          !RegExp(
            '^$modality input needs a multimodal projector on llama\\.cpp, and none is loaded\\.',
            caseSensitive: false,
          ).hasMatch(refusal['message'] as String) ||
          canonicalJson(refusal['request']) !=
              canonicalJson(
                _expectedRequest(
                  modality,
                  multimodalChatHashes(modality).values.first,
                ),
              )) {
        return false;
      }
    }
    final image = multimodalChatHashes('image').entries.first;
    return _validAnswer(
      record['recovery'],
      image.key,
      'image',
      profile,
      image.value,
    );
  }
  final modality = switch (id) {
    'V01.image' => 'image',
    'V02.audio' => 'audio',
    _ => null,
  };
  if (modality == null ||
      canonicalJson(record['capabilities']) !=
          canonicalJson(_expectedCapabilities(true)) ||
      !_validAnswer(
        record['control'],
        multimodalChatFixture['no_media_answer'] as String,
        modality,
        profile,
      )) {
    return false;
  }
  final trials = record['trials'];
  final fixtures = multimodalChatHashes(modality).entries.toList();
  if (trials is! List || trials.length != fixtures.length) return false;
  for (final (index, fixture) in fixtures.indexed) {
    if (!_validAnswer(
      trials[index],
      fixture.key,
      modality,
      profile,
      fixture.value,
    )) {
      return false;
    }
  }
  return true;
}
