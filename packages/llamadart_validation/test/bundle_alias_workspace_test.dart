import 'dart:io';

import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/src/litert_routing_evidence.dart';
import 'package:test/test.dart';

import 'lora_pack_test.dart' show readProfile;

void main() {
  late Directory root;
  late File bundle;

  setUp(() {
    root = Directory.systemTemp.createTempSync('w1196-pr3-alias-test-');
    bundle = File('${root.path}/model.litertlm')..writeAsStringSync('bundle');
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('every locked routing filename can be staged', () {
    final aliases = {
      for (final profile in [
        'litert-qwen3-routing-cpu',
        'litert-gemma4-routing-cpu',
      ])
        for (final id in readProfile(
          profile,
        ).caseIds.where((id) => id.startsWith('R')))
          for (final trial in litertRoutingTrials(id, readProfile(profile)))
            trial.alias,
    };
    expect(aliases, {
      'download.litertlm',
      'gemma-4-conflict.litertlm',
      'Qwen3-0.6B-conflict.litertlm',
      'gemma-2-conflict.litertlm',
      'gemma-3-conflict.litertlm',
      'gemma-3n-conflict.litertlm',
    });
    expect(IoBundleAliasWorkspace.aliasNames, aliases);
  });

  test('aliases are links to the bundle and removal keeps its bytes', () async {
    final workspace = await IoBundleAliasWorkspace.create();
    final path = await workspace.alias('download.litertlm', bundle.path);
    expect(FileSystemEntity.isLinkSync(path), isTrue);
    expect(Link(path).targetSync(), bundle.absolute.path);
    expect(File(path).readAsStringSync(), 'bundle');
    expect(await workspace.alias('download.litertlm', bundle.path), path);
    expect(
      await workspace.alias('gemma-4-conflict.litertlm', bundle.path),
      isNot(path),
    );
    expect(workspace.cacheDirectory, startsWith(File(path).parent.path));
    await File(
      '${workspace.cacheDirectory}/program.bin',
    ).create(recursive: true);
    final directory = File(path).parent;
    await workspace.dispose();
    expect(directory.existsSync(), isFalse);
    expect(bundle.readAsStringSync(), 'bundle');
  });

  test('only locked filenames and existing bundles are staged', () async {
    final workspace = await IoBundleAliasWorkspace.create();
    addTearDown(workspace.dispose);
    for (final name in [
      '../escape.litertlm',
      'other.litertlm',
      'download.litertlm/../x',
      '',
    ]) {
      await expectLater(
        workspace.alias(name, bundle.path),
        throwsArgumentError,
        reason: name,
      );
    }
    await expectLater(
      workspace.alias('download.litertlm', '${root.path}/missing.litertlm'),
      throwsStateError,
    );
    await workspace.alias('download.litertlm', bundle.path);
    final other = File('${root.path}/other.litertlm')..writeAsStringSync('x');
    await expectLater(
      workspace.alias('download.litertlm', other.path),
      throwsStateError,
      reason: 'an existing alias must not be retargeted',
    );
  });
}
