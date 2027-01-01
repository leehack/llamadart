import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'fixtures/image_ip_adapter_comparison.dart';

void main() {
  final native = Uint8List.fromList([
    for (var i = 0; i < 64; i++) ...[32 + i, 96, 192 - i],
  ]);
  final unconditioned = Uint8List.fromList([
    for (final value in native) value + 18,
  ]);

  double compare(Uint8List image) => expectDefaultIpAdapterParity(
    actual: image,
    nativeParity: native,
    unconditioned: unconditioned,
  );

  test('returns the RGB MAE for a small kernel difference', () {
    final near = Uint8List.fromList([for (final value in native) value + 2]);
    expect(compare(near), 2);
  });

  test('caps RGB drift even when the unconditioned image is far away', () {
    final farControl = Uint8List.fromList([
      for (final value in native) value + 40,
    ]);
    final drift = Uint8List.fromList([for (final value in native) value + 13]);
    expect(
      () => expectDefaultIpAdapterParity(
        actual: drift,
        nativeParity: native,
        unconditioned: farControl,
      ),
      throwsA(isA<TestFailure>()),
    );
  });

  test(
    'rejects noise, constant RGB, a single disturbed byte and no steering',
    () {
      final random = Random(7);
      for (final image in [
        Uint8List.fromList(
          List.generate(native.length, (_) => random.nextInt(256)),
        ),
        Uint8List(native.length),
        Uint8List(native.length)..[0] = 1,
        unconditioned,
        Uint8List.fromList([for (final value in native) value + 10]),
      ]) {
        expect(() => compare(image), throwsA(isA<TestFailure>()));
      }
    },
  );
}
