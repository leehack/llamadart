import 'package:llamadart_server/src/bootstrap/cli/cli.dart';
import 'package:test/test.dart';

void main() {
  test('uses the Unsloth Qwen3.6 27B default configuration', () {
    final parser = buildServerCliArgParser();
    final config = parseServerCliConfig(parser.parse([]));

    expect(
      config.modelInput,
      'https://huggingface.co/unsloth/Qwen3.6-27B-GGUF/resolve/main/'
      'Qwen3.6-27B-UD-Q4_K_XL.gguf?download=true',
    );
    expect(config.contextSize, 16384);
    expect(config.maxParallelGenerations, 1);
    expect(parser.options, isNot(contains('enable-tool-execution')));
    expect(parser.options, isNot(contains('max-tool-rounds')));
  });

  test('accepts an explicit parallel generation slot count', () {
    final parser = buildServerCliArgParser();
    final config = parseServerCliConfig(
      parser.parse(['--max-parallel-generations', '3', '--context-size', '0']),
    );
    expect(config.maxParallelGenerations, 3);
    expect(config.contextSize, 0);
  });

  test('rejects invalid parallel generation slot counts', () {
    final parser = buildServerCliArgParser();
    for (final value in ['0', '-1', 'abc']) {
      expect(
        () => parseServerCliConfig(
          parser.parse(['--max-parallel-generations=$value']),
        ),
        throwsArgumentError,
      );
    }
  });

  test('rejects a total context size outside the native integer range', () {
    final parser = buildServerCliArgParser();
    expect(
      () => parseServerCliConfig(
        parser.parse([
          '--context-size',
          '4294967295',
          '--max-parallel-generations',
          '2',
        ]),
      ),
      throwsArgumentError,
    );
  });
}
