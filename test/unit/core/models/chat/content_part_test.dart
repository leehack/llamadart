import 'dart:typed_data';

import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:test/test.dart';

void main() {
  test('LlamaTextContent serializes to JSON', () {
    const part = LlamaTextContent('hello');
    expect(part.toJson(), {'type': 'text', 'text': 'hello'});
  });

  test('LlamaThinkingContent serializes to JSON', () {
    const part = LlamaThinkingContent('reasoning');
    expect(part.toJson(), {'type': 'thinking', 'thinking': 'reasoning'});
  });

  test('LlamaVideoContent keeps path and bytes explicit', () {
    expect(LlamaVideoContent(path: '/tmp/clip.mp4').toJson(), {
      'type': 'input_video',
      'input_video': {'data': '', 'path': '/tmp/clip.mp4'},
    });
    expect(
      LlamaVideoContent(bytes: Uint8List.fromList(<int>[1, 2, 3])).toJson(),
      {
        'type': 'input_video',
        'input_video': {'data': 'AQID'},
      },
    );
  });

  test('video sampling controls survive serialization', () {
    expect(
      LlamaVideoContent(path: 'clip.mp4', fps: 2, maxFrames: 12).toJson(),
      {
        'type': 'input_video',
        'input_video': {
          'data': '',
          'path': 'clip.mp4',
          'fps': 2,
          'max_frames': 12,
        },
      },
    );
  });

  test('rejects sampling controls outside the native ABI range', () {
    for (final fps in [0.0, -1.0, double.nan, double.infinity, 1e-50, 1e50]) {
      expect(
        () => LlamaVideoContent(path: 'clip.mp4', fps: fps),
        throwsA(
          isA<LlamaArgumentException>().having((e) => e.name, 'name', 'fps'),
        ),
      );
    }
    for (final maxFrames in [0, -1, 0x80000000]) {
      expect(
        () => LlamaVideoContent(path: 'clip.mp4', maxFrames: maxFrames),
        throwsA(
          isA<LlamaArgumentException>().having(
            (e) => e.name,
            'name',
            'maxFrames',
          ),
        ),
      );
    }
  });

  test('LlamaToolResultContent serializes content as an array', () {
    const plain = LlamaToolResultContent(id: 'c', name: 't', result: 7);
    expect(plain.toJson(), {
      'type': 'tool_result',
      'tool_call_id': 'c',
      'content': '7',
    });
    const withContent = LlamaToolResultContent(
      id: 'c',
      name: 't',
      result: {'ok': true},
      content: [LlamaImageContent(path: '/p.png')],
    );
    expect(withContent.toJson(), {
      'type': 'tool_result',
      'tool_call_id': 'c',
      'content': [
        {'type': 'text', 'text': '{"ok":true}'},
        {
          'type': 'image_url',
          'image_url': {'url': 'file:///p.png'},
        },
      ],
    });
  });

  test('LlamaToolResultContent serializes tool references as parts', () {
    const references = LlamaToolResultContent(
      id: 'c',
      name: 'tool_search',
      result: null,
      toolReferences: ['buy'],
    );
    expect(references.toJson(), {
      'type': 'tool_result',
      'tool_call_id': 'c',
      'content': [
        {'type': 'tool_reference', 'name': 'buy'},
      ],
    });
  });

  test('LlamaVideoContent requires a path or bytes', () {
    expect(() => LlamaVideoContent(), throwsArgumentError);
  });
}
