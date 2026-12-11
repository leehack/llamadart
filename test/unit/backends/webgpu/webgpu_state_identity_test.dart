import 'package:llamadart/src/backends/webgpu/webgpu_state_identity.dart';
import 'package:test/test.dart';

void main() {
  String encodingWith({
    String typeK = 'f16',
    String typeV = 'f16',
    String flashAttn = 'auto',
    int nSeqMax = 1,
    bool kvUnified = false,
    bool swaFull = true,
    double ropeFreqBase = 0,
    double ropeFreqScale = 0,
  }) => webStateContextConfigEncoding(
    typeK: typeK,
    typeV: typeV,
    flashAttn: flashAttn,
    nSeqMax: nSeqMax,
    kvUnified: kvUnified,
    swaFull: swaFull,
    ropeFreqBase: ropeFreqBase,
    ropeFreqScale: ropeFreqScale,
  );

  test('pins the version 1 encoding and digest on every compiler', () {
    expect(
      webStateContextConfigEncoding(
        typeK: 'f16',
        typeV: 'q8_0',
        flashAttn: 'enabled',
        nSeqMax: 2,
        kvUnified: true,
        swaFull: false,
        ropeFreqBase: 10000,
        ropeFreqScale: 0.10000000149011612,
      ),
      'llamadart-web-state-context/1;type_k=f16;type_v=q8_0;'
      'flash_attn=enabled;n_seq_max=2;kv_unified=true;swa_full=false;'
      'rope_freq_base=10000.0;rope_freq_scale=0.10000000149011612',
    );
    expect(
      webStateContextConfigDigest(
        typeK: 'f16',
        typeV: 'q8_0',
        flashAttn: 'enabled',
        nSeqMax: 2,
        kvUnified: true,
        swaFull: false,
        ropeFreqBase: 10000,
        ropeFreqScale: 0.10000000149011612,
      ),
      '6aefd1d81061d161378d7b9ee61e2609cc4da2d923ce5f3520f4a77ea2543142',
    );
  });

  test('prints doubles the same on the VM, dart2js and dart2wasm', () {
    // A list, not a map: 0.0 and -0.0 are equal keys.
    const cases = <(double, String)>[
      (0, '0.0'),
      (-0.0, '-0.0'),
      (1, '1.0'),
      (10000, '10000.0'),
      (1e20, '100000000000000000000.0'),
      (1e21, '1e+21'),
      (0.25, '0.25'),
      (0.10000000149011612, '0.10000000149011612'),
      (1e-7, '1e-7'),
      (3.4028234663852886e38, '3.4028234663852886e+38'),
    ];
    for (final (value, text) in cases) {
      expect(
        encodingWith(ropeFreqBase: value),
        endsWith('rope_freq_base=$text;rope_freq_scale=0.0'),
      );
    }
  });

  test('changes with every field', () {
    final base = encodingWith();
    final changed = <String>{
      encodingWith(typeK: 'q8_0'),
      encodingWith(typeV: 'q8_0'),
      encodingWith(flashAttn: 'disabled'),
      encodingWith(nSeqMax: 2),
      encodingWith(kvUnified: true),
      encodingWith(swaFull: false),
      encodingWith(ropeFreqBase: 1000),
      encodingWith(ropeFreqScale: 0.5),
    };
    expect(changed, hasLength(8));
    expect(changed, isNot(contains(base)));
  });

  test('rejects values that would make the encoding ambiguous', () {
    for (final value in ['', 'f16;type_v=f32', 'a=b', 'f 16']) {
      expect(() => encodingWith(typeK: value), throwsFormatException);
      expect(() => encodingWith(typeV: value), throwsFormatException);
      expect(() => encodingWith(flashAttn: value), throwsFormatException);
    }
    for (final value in [double.nan, double.infinity, -double.infinity]) {
      expect(() => encodingWith(ropeFreqBase: value), throwsFormatException);
      expect(() => encodingWith(ropeFreqScale: value), throwsFormatException);
    }
  });

  test('is a different domain from the native encoding', () {
    expect(encodingWith(), startsWith('llamadart-web-state-context/1;'));
    expect(encodingWith(), isNot(startsWith('llamadart-state-context/')));
  });
}
