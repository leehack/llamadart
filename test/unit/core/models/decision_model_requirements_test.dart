import 'package:llamadart/src/core/models/decision_model_requirements.dart';
import 'package:test/test.dart';

void main() {
  test(
    'recognizes both Clef architectures with only architecture metadata',
    () {
      for (final architecture in ['clef', 'clef-omni']) {
        final metadata = {'general.architecture': ' $architecture '};
        expect(
          inspectDecisionOnlyModel((key) => metadata[key])?.architecture,
          architecture,
        );
      }
    },
  );

  test('requires all three valid Clef fields for other architectures', () {
    const architecture = 'future-head';
    final metadata = {
      'general.architecture': architecture,
      '$architecture.decision.routing_block_count': '0',
      '$architecture.decision.block_count': '0',
      '$architecture.decision.head_count': '16',
    };
    expect(
      inspectDecisionOnlyModel((key) => metadata[key])?.architecture,
      architecture,
    );
    for (final (field, invalid) in [
      ('routing_block_count', '-1'),
      ('block_count', 'unknown'),
      ('head_count', '0'),
    ]) {
      final key = '$architecture.decision.$field';
      final invalidMetadata = {...metadata, key: invalid};
      expect(inspectDecisionOnlyModel((key) => invalidMetadata[key]), isNull);
      invalidMetadata.remove(key);
      expect(inspectDecisionOnlyModel((key) => invalidMetadata[key]), isNull);
    }
  });
}
