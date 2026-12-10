import '../chat_format.dart';
import '../chat_parse_result.dart';
import 'gpt_oss_handler.dart';

/// Handler for Harmony XML templates (`<|constrain|>xml`, `rfl:parameter`).
///
/// Chat and reasoning frames parse as in GPT-OSS. Tool calling is refused
/// before rendering, so a frame that addresses a recipient is an unsolicited
/// call and is dropped, as llama.cpp's `unsolicited` rule does.
class HarmonyXmlHandler extends GptOssHandler {
  static const _recipientPrefix = ' to=';

  @override
  ChatFormat get format => ChatFormat.harmonyXml;

  @override
  bool get optionalResponseFormatEnd => true;

  @override
  bool consumesFrameHeader(String header) =>
      header.startsWith(_recipientPrefix);

  @override
  ChatParseResult parse(
    String output, {
    bool isPartial = false,
    bool parseToolCalls = true,
    bool thinkingForcedOpen = false,
    bool jsonFinal = false,
  }) {
    return super.parse(
      output.startsWith(_recipientPrefix)
          ? '<|start|>assistant$output'
          : output,
      isPartial: isPartial,
      parseToolCalls: false,
      thinkingForcedOpen: thinkingForcedOpen,
      jsonFinal: jsonFinal,
    );
  }
}
