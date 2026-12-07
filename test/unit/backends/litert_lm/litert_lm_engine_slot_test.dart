@TestOn('vm && (mac-os || linux)')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/litert_lm/litert_lm_engine_slot.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  final libraries = <String, DynamicLibrary>{};
  int count(String name, {String library = 'complete'}) => libraries[library]!
      .lookupFunction<Int Function(), int Function()>('fixture_$name')();

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('engine_slot_');
    for (final (name, defines) in const [
      ('complete', <String>[]),
      ('no_slot', ['OMIT_ENGINE_SLOT']),
      ('no_forget', ['OMIT_ENGINE_SLOT_FORGET']),
      ('abi_2', ['ENGINE_SLOT_ABI=2']),
      ('abi_0', ['ENGINE_SLOT_ABI=0']),
    ]) {
      final path =
          '${directory.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}';
      final built = await Process.run('cc', [
        '-shared',
        '-fPIC',
        '-pthread',
        for (final define in defines) '-D$define',
        'test/fixtures/litert_lm/c_api_v1_engine_slot.c',
        '-o',
        path,
      ]);
      expect(built.exitCode, 0, reason: '${built.stderr}');
      libraries[name] = DynamicLibrary.open(path);
    }
  });
  tearDownAll(() => directory.delete(recursive: true));
  setUp(() {
    for (final library in libraries.values) {
      library.lookupFunction<Void Function(), void Function()>(
        'fixture_slot_reset',
      )();
    }
  });

  group('probe', () {
    test('resolves a runtime with every export and ABI 1', () {
      expect(LiteRtLmEngineSlotApi.probe(libraries['complete']!), isNotNull);
    });

    for (final name in ['no_slot', 'no_forget', 'abi_2', 'abi_0']) {
      test('refuses the $name runtime', () {
        expect(LiteRtLmEngineSlotApi.probe(libraries[name]!), isNull);
      });
    }
  });

  group('owner', () {
    late LiteRtLmEngineSlotOwner owner;
    setUp(() {
      owner = LiteRtLmEngineSlotApi.probe(
        libraries['complete']!,
      )!.createOwner()!;
    });

    test('holds no engine before a create', () {
      expect(owner.engine, nullptr);
      expect(count('slot_created'), 1);
      owner.release();
    });

    test('refuses to forget before its create returned', () {
      expect(owner.forget, throwsStateError);
      expect(count('slot_forget_violations'), 0);
      owner.release();
    });

    test('forgets once its create returned, then ignores a release', () {
      owner.createReturned();
      expect(() {
        owner
          ..forget()
          ..forget()
          ..release();
      }, returnsNormally);
    });

    test('releases only once and then ignores a forget', () {
      owner.createReturned();
      expect(() {
        owner
          ..release()
          ..release()
          ..forget();
      }, returnsNormally);
    });
  });
}
