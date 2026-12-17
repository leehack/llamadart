@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/testing/release_metadata_readiness.dart';
import '../../../tool/testing/verify_release_docs_versions.dart';
import '../../support/dart_script_snapshot.dart';

/// Builds a repo holding only what [checkCompanionSwiftPins] reads for
/// `llamadart_llama_cpp_flutter`, plus a valid litert companion so the second
/// entry never contributes noise.
Directory _fakeRepo({
  required String swiftTag,
  required String version,
  required String changelog,
}) {
  final root = Directory.systemTemp.createTempSync('companion_pins');
  addTearDown(() => root.deleteSync(recursive: true));
  final entries = <String, String>{
    'packages/llamadart_llama_cpp_flutter/darwin/'
            'llamadart_llama_cpp_flutter/Package.swift':
        'let llamaCppTag = "$swiftTag"\n',
    'packages/llamadart_llama_cpp_flutter/pubspec.yaml': 'version: $version\n',
    'packages/llamadart_llama_cpp_flutter/CHANGELOG.md': changelog,
    'packages/llamadart_litert_lm_flutter/darwin/'
            'llamadart_litert_lm_flutter/Package.swift':
        'let liteRtLmTag = "v1.0.0"\n',
    'packages/llamadart_litert_lm_flutter/pubspec.yaml': 'version: 1.2.3\n',
    'packages/llamadart_litert_lm_flutter/CHANGELOG.md':
        '## 1.2.3\n\n* Pin `leehack/litert-lm-native@v1.0.0`.\n',
    'packages/llamadart_stable_diffusion_flutter/darwin/'
            'llamadart_stable_diffusion_flutter/Package.swift':
        'let stableDiffusionTag = "v0.2.0"\n',
    'packages/llamadart_stable_diffusion_flutter/pubspec.yaml':
        'version: 0.0.1\n',
    'packages/llamadart_stable_diffusion_flutter/CHANGELOG.md':
        '## 0.0.1\n\n* Pin `leehack/stable-diffusion-native@v0.2.0`.\n',
  };
  for (final entry in entries.entries) {
    File('${root.path}/${entry.key}')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(entry.value);
  }
  return root;
}

void _copyNativeTagGrammarFixture(Directory root) {
  const relativePath = 'tool/native/fixtures/native_release_tag_grammar.json';
  final target = File('${root.path}/$relativePath');
  target.parent.createSync(recursive: true);
  File(relativePath).copySync(target.path);
}

List<String> _releaseWorkflowContractProblems(String workflow) {
  final problems = <String>[];
  final strictGate = RegExp(
    r'^ +bash tool/release/verify_release_candidate\.sh '
    r'"\$through" "\$release_sha" "\$landed_body" "\$BASE_REF"$',
    multiLine: true,
  );
  final gateMatches = strictGate.allMatches(workflow).toList();
  if (gateMatches.length != 1) {
    problems.add(
      'expected exactly one strict release-prep verifier, found '
      '${gateMatches.length}',
    );
  }

  const validateStep = '- name: Validate release state';
  const publishStep = '- name: Publish core tag and companion packages';
  const releaseSecret =
      r'RELEASE_TOKEN: ${{ secrets.RELEASE_AUTOMATION_TOKEN }}';
  final validateIndex = workflow.indexOf(validateStep);
  final gateIndex = gateMatches.length == 1 ? gateMatches.single.start : -1;
  final publishIndex = workflow.indexOf(publishStep);
  final secretIndex = workflow.indexOf(releaseSecret);
  if (validateIndex == -1 || publishIndex == -1 || secretIndex == -1) {
    problems.add('release validation, publication, or secret step is missing');
  } else if (!(validateIndex < gateIndex &&
      gateIndex < publishIndex &&
      publishIndex < secretIndex)) {
    problems.add(
      'strict release-prep verification must run in validation before the '
      'secret-bearing publication step',
    );
  }
  return problems;
}

List<String> _releaseDocsCliContractProblems(String source) {
  final problems = <String>[];
  final companionCheck = RegExp(
    r'pending = checkCompanionSwiftPins\(\s*Directory\.current,\s*errors\s*\);',
    multiLine: true,
  ).allMatches(source).toList();
  final strictMode = RegExp(
    r'if \(releasePrep\) \{\s*'
    r'errors\.addAll\(pending\.map\(\(bump\) => bump\.toString\(\)\)\);\s*\}',
    multiLine: true,
  ).allMatches(source).toList();
  if (companionCheck.length != 1) {
    problems.add(
      'expected one production companion-pin check, found '
      '${companionCheck.length}',
    );
  }
  if (strictMode.length != 1) {
    problems.add(
      'expected one fail-closed release-prep pending-bump check, found '
      '${strictMode.length}',
    );
  }

  final staleClaimCheck = RegExp(
    r'errors\.addAll\(\s*findStaleDefaultRuntimeClaims\(\s*'
    r"path,\s*lines\.join\('\\n'\),\s*nativePin,?\s*\),?\s*\);",
    multiLine: true,
  ).allMatches(source).toList();
  if (staleClaimCheck.length != 1) {
    problems.add(
      'expected one production stale default-runtime check, found '
      '${staleClaimCheck.length}',
    );
  }

  final grammarDocCheck = RegExp(
    r'checkNativeTagGrammarDocContracts\(\s*Directory\.current,\s*errors\s*\);',
    multiLine: true,
  ).allMatches(source).toList();
  if (grammarDocCheck.length != 1) {
    problems.add(
      'expected one production native tag grammar doc contract check, found '
      '${grammarDocCheck.length}',
    );
  }

  final errorGuard = source.indexOf('if (errors.isNotEmpty) {');
  if (staleClaimCheck.length == 1 &&
      staleClaimCheck.single.start > errorGuard) {
    problems.add(
      'the stale default-runtime check must run before success can be reported',
    );
  }
  if (grammarDocCheck.length == 1 &&
      grammarDocCheck.single.start > errorGuard) {
    problems.add(
      'the native tag grammar doc check must run before success can be reported',
    );
  }
  if (companionCheck.length == 1 &&
      strictMode.length == 1 &&
      !(companionCheck.single.start < strictMode.single.start &&
          strictMode.single.start < errorGuard)) {
    problems.add(
      'companion-pin and release-prep checks must run before success can be '
      'reported',
    );
  }
  return problems;
}

void main() {
  test(
    'release workflow runs the strict gate before publication authority',
    () {
      final workflow = File(
        '.github/workflows/release_on_prep_merge.yml',
      ).readAsStringSync();

      expect(_releaseWorkflowContractProblems(workflow), isEmpty);
    },
  );

  test('release workflow contract rejects deletion, bypass, and miswiring', () {
    final workflow = File(
      '.github/workflows/release_on_prep_merge.yml',
    ).readAsStringSync();
    const strictCommand =
        r'bash tool/release/verify_release_candidate.sh "$through" "$release_sha" "$landed_body" "$BASE_REF"';
    const publishStep = '- name: Publish core tag and companion packages';

    expect(
      _releaseWorkflowContractProblems(
        workflow.replaceFirst(strictCommand, ''),
      ),
      isNotEmpty,
    );
    expect(
      _releaseWorkflowContractProblems(
        workflow.replaceFirst(strictCommand, '$strictCommand || true'),
      ),
      isNotEmpty,
    );
    expect(
      _releaseWorkflowContractProblems(
        workflow
            .replaceFirst(strictCommand, '')
            .replaceFirst(
              publishStep,
              '$publishStep\n          $strictCommand',
            ),
      ),
      isNotEmpty,
    );
  });

  test('release docs CLI wires companion checks into strict mode', () {
    final source = File(
      'tool/testing/verify_release_docs_versions.dart',
    ).readAsStringSync();

    expect(_releaseDocsCliContractProblems(source), isEmpty);
  });

  test('release docs CLI contract rejects deletion and bypass', () {
    final source = File(
      'tool/testing/verify_release_docs_versions.dart',
    ).readAsStringSync();

    expect(
      _releaseDocsCliContractProblems(
        source.replaceFirst(
          'checkCompanionSwiftPins(Directory.current, errors)',
          'checkCompanionSwiftPins(Directory.systemTemp, errors)',
        ),
      ),
      isNotEmpty,
    );
    expect(
      _releaseDocsCliContractProblems(
        source.replaceFirst('if (releasePrep) {', 'if (false) {'),
      ),
      isNotEmpty,
    );
    expect(
      _releaseDocsCliContractProblems(
        source.replaceFirst(
          'pending = checkCompanionSwiftPins(Directory.current, errors);',
          '',
        ),
      ),
      isNotEmpty,
    );
    expect(
      _releaseDocsCliContractProblems(
        source.replaceFirst(
          "findStaleDefaultRuntimeClaims(path, lines.join('\\n'), nativePin)",
          'findStaleDefaultRuntimeClaims(path, \'\', nativePin)',
        ),
      ),
      isNotEmpty,
    );
  });

  test('the superseded default-runtime claim is rejected', () {
    const path = 'website/docs/platforms/support-matrix.md';
    const contents =
        'It is an external non-MTP draft-context strategy and\n'
        'requires at least the `b10356-llamadart.1` wrapper fix; the default '
        '`b10514`\n'
        'runtime satisfies that ABI.\n';

    expect(
      findStaleDefaultRuntimeClaims(path, contents, 'v0.2.0-1'),
      contains(
        '$path:2 calls b10514 the default native runtime, but '
        'lib/src/hook/native_release_pins.dart pins v0.2.0-1.',
      ),
    );
  });

  test('a repo-qualified default-runtime claim compares by tag', () {
    const contents =
        'and symbol-compatible with the default\n'
        '`leehack/llamadart-native@v0.2.0-1` runtime.\n';

    expect(
      findStaleDefaultRuntimeClaims('any.md', contents, 'v0.2.0-1'),
      isEmpty,
    );
    expect(
      findStaleDefaultRuntimeClaims(
        'any.md',
        contents.replaceFirst('v0.2.0-1', 'b10514'),
        'v0.2.0-1',
      ),
      contains(
        'any.md:1 calls b10514 the default native runtime, but '
        'lib/src/hook/native_release_pins.dart pins v0.2.0-1.',
      ),
    );
  });

  test('pin-agnostic default-runtime wording passes', () {
    const contents =
        'requires at least the `b10356-llamadart.1` wrapper fix; the '
        'package-pinned\n'
        'default runtime satisfies that ABI.\n';

    expect(
      findStaleDefaultRuntimeClaims('any.md', contents, 'v0.2.0-1'),
      isEmpty,
    );
  });

  test('the scan covers current docs only', () {
    expect(
      defaultRuntimeClaimDocs,
      containsAll(<String>[
        'website/docs/platforms/support-matrix.md',
        'website/docs/guides/performance-tuning.md',
      ]),
    );
    for (final path in defaultRuntimeClaimDocs) {
      expect(File(path).existsSync(), isTrue, reason: '$path must exist');
      expect(
        path,
        isNot(anyOf(contains('versioned_docs'), contains('webgpu'))),
      );
    }
  });

  group('current runtime docs', () {
    late Directory root;
    const pinSource = 'lib/src/hook/native_release_pins.dart';
    const installation = 'website/docs/getting-started/installation.md';
    const matrix = 'website/docs/platforms/support-matrix.md';
    const maintainer = 'website/docs/maintainers/native-and-web-sync.md';
    const skill = 'skills/llamadart-getting-started/SKILL.md';
    const companion = 'packages/llamadart_llama_cpp_flutter';
    final fixtureTag = liteRtLmReleaseTag.replaceAll(RegExp(r'[.-]'), '_');
    final fixture =
        'test/fixtures/native/litert_lm_${fixtureTag}_manifest.json';

    setUp(() {
      root = Directory.systemTemp.createTempSync('sw2-runtime-docs-');
      for (final path in [
        pinSource,
        installation,
        matrix,
        maintainer,
        skill,
        fixture,
        'README.md',
        '$companion/README.md',
        '$companion/darwin/llamadart_llama_cpp_flutter/Package.swift',
      ]) {
        final target = File('${root.path}/$path');
        target.parent.createSync(recursive: true);
        File(path).copySync(target.path);
      }
    });
    tearDown(() => root.deleteSync(recursive: true));

    void replace(String path, Pattern before, String after) {
      final file = File('${root.path}/$path');
      final original = file.readAsStringSync();
      final changed = original.replaceFirst(before, after);
      expect(changed, isNot(original), reason: path);
      file.writeAsStringSync(changed);
    }

    test(
      'the current checkout agrees with the maintained pins and manifest',
      () {
        final errors = <String>[];
        expect(checkCurrentNativePins(root, errors), isNotNull);
        checkLiteRtLmDocs(root, errors);
        expect(errors, isEmpty);
      },
    );

    for (final (path, pattern, replacement) in [
      (
        matrix,
        RegExp(r'(?<=\| llama\.cpp native \| `leehack/llamadart-native@)[^`]+'),
        'v0.0.1',
      ),
      (
        installation,
        RegExp(
          r'(?<=ABI-compatible with the default `leehack/llamadart-native@)[^`]+',
        ),
        'v0.0.1',
      ),
    ]) {
      test(
        '$path rejects a stale llama.cpp claim with other claims current',
        () {
          replace(path, pattern, replacement);
          final errors = <String>[];
          checkCurrentNativePins(root, errors);
          expect(errors, [startsWith('$path pins native tag v0.0.1')]);
        },
      );
    }

    test('a stale LiteRT-LM README pin is rejected', () {
      replace(
        'README.md',
        RegExp(
          r'(?<=\| Native LiteRT-LM / `\.litertlm` \| `leehack/litert-lm-native@)[^`]+',
        ),
        'v0.0.1',
      );
      final errors = <String>[];
      checkLiteRtLmDocs(root, errors);
      expect(errors, [startsWith('README.md pins LiteRT-LM v0.0.1')]);
    });

    for (final path in ['README.md', matrix, maintainer, skill]) {
      test('$path rejects a stale LiteRT-LM owner commit', () {
        replace(
          path,
          RegExp(r'owner(?: source)? `[0-9a-f]{8}`'),
          'owner `11111111`',
        );
        final errors = <String>[];
        checkLiteRtLmDocs(root, errors);
        expect(errors, [startsWith('$path names LiteRT-LM owner 11111111')]);
      });

      test('$path rejects a stale LiteRT-LM upstream commit', () {
        replace(
          path,
          RegExp(r'upstream\s+`[0-9a-f]{8}`'),
          'upstream `22222222`',
        );
        final errors = <String>[];
        checkLiteRtLmDocs(root, errors);
        expect(errors, [
          allOf(
            startsWith('$path names LiteRT-LM owner '),
            contains('/ upstream 22222222,'),
          ),
        ]);
      });
    }

    group('release docs CLI', () {
      late String packages;
      late String verifier;
      late Directory cliRoot;

      setUpAll(() async {
        cliRoot = Directory.systemTemp.createTempSync('cli-release-docs-');
        packages = File('.dart_tool/package_config.json').absolute.path;
        verifier = await compileDartScript(
          'tool/testing/verify_release_docs_versions.dart',
        );

        final grammarFixture =
            jsonDecode(
                  File(
                    'tool/native/fixtures/native_release_tag_grammar.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>;
        final docContract =
            grammarFixture['documentation_contract'] as Map<String, dynamic>;
        final contractDocs = (docContract['docs'] as Map<String, dynamic>).keys
            .toList();

        final paths = <String>{
          'AGENTS.md',
          'CHANGELOG.md',
          'LICENSE',
          'README.md',
          '.github/workflows/sync_native_bindings.yml',
          'lib/src/hook/native_release_pins.dart',
          'pubspec.yaml',
          ...releaseMetadataLocks.keys,
          'packages/llamadart_model_store/pubspec.yaml',
          'packages/llamadart_studio_core/pubspec.yaml',
          'packages/llamadart_validation/pubspec.yaml',
          'skills/llamadart-getting-started/SKILL.md',
          fixture,
          'tool/native/fixtures/native_release_tag_grammar.json',
          'website/docs/changelog/recent-releases.md',
          'website/docs/getting-started/installation.md',
          'website/docs/guides/image-generation.md',
          'website/docs/guides/performance-tuning.md',
          'website/docs/integrations/choosing-an-api.md',
          'website/docs/maintainers/native-and-web-sync.md',
          'website/docs/platforms/support-matrix.md',
          'packages/genkit_llamadart/pubspec.yaml',
          for (final pkg in companionSwiftPins) ...[
            pkg.pubspecPath,
            pkg.changelogPath,
            pkg.swiftPackagePath,
            '${pkg.root}/README.md',
          ],
          ...contractDocs,
        };
        for (final path in paths) {
          final src = File(path);
          if (!src.existsSync()) continue;
          final dst = File('${cliRoot.path}/$path');
          dst.parent.createSync(recursive: true);
          src.copySync(dst.path);
        }
      });
      tearDownAll(() => cliRoot.deleteSync(recursive: true));

      ProcessResult runCli({bool releasePrep = false}) => Process.runSync(
        Platform.resolvedExecutable,
        ['--packages=$packages', verifier, if (releasePrep) '--release-prep'],
        workingDirectory: cliRoot.path,
      );

      ProcessResult runWithReplacement(
        String path,
        Pattern before,
        String after, {
        bool releasePrep = false,
      }) {
        final file = File('${cliRoot.path}/$path');
        final original = file.readAsStringSync();
        final changed = original.replaceFirst(before, after);
        expect(changed, isNot(original), reason: path);
        file.writeAsStringSync(changed);
        try {
          return runCli(releasePrep: releasePrep);
        } finally {
          file.writeAsStringSync(original);
        }
      }

      test('accepts the current docs', () {
        final baseline = runCli();
        expect(baseline.exitCode, 0, reason: baseline.stderr.toString());
      });

      test('fresh and stale Studio locks through both CLI modes', () {
        const path = 'packages/llamadart_studio/pubspec.lock';
        String version(String pubspec) {
          final contents = File('${cliRoot.path}/$pubspec').readAsStringSync();
          return (loadYaml(contents) as YamlMap)['version'] as String;
        }

        final coreVersion = version('pubspec.yaml');
        final gitDir = Directory('${cliRoot.path}/.git');
        addTearDown(() => gitDir.deleteSync(recursive: true));
        void git(List<String> arguments) {
          final result = Process.runSync(
            'git',
            arguments,
            workingDirectory: cliRoot.path,
            environment: {
              'GIT_AUTHOR_NAME': 'Release fixture',
              'GIT_AUTHOR_EMAIL': 'fixture@example.com',
              'GIT_COMMITTER_NAME': 'Release fixture',
              'GIT_COMMITTER_EMAIL': 'fixture@example.com',
            },
          );
          expect(
            result.exitCode,
            0,
            reason: 'git $arguments: ${result.stderr}',
          );
        }

        // Give strict mode compatible tag history even between real releases.
        git(['init', '--quiet']);
        git(['add', 'pubspec.yaml', 'lib/src/hook/native_release_pins.dart']);
        git(['commit', '--no-gpg-sign', '--quiet', '-m', 'Fixture core']);
        git(['tag', 'v$coreVersion']);
        for (final companion in companionSwiftPins) {
          final swift = File(
            '${cliRoot.path}/${companion.swiftPackagePath}',
          ).readAsStringSync();
          final pin = companion.swiftTag.firstMatch(swift)![1];
          final changelog = File('${cliRoot.path}/${companion.changelogPath}');
          final original = changelog.readAsStringSync();
          addTearDown(() => changelog.writeAsStringSync(original));
          changelog.writeAsStringSync(
            '## ${version(companion.pubspecPath)}\n\n'
            '- Pin `${companion.nativeRepo}@$pin`.\n',
          );
        }

        final lock = File('${cliRoot.path}/$path');
        final originalLock = lock.readAsStringSync();
        addTearDown(() => lock.writeAsStringSync(originalLock));
        final lfLock = originalLock.replaceAll('\r\n', '\n');
        for (final lineEnding in ['\n', '\r\n']) {
          lock.writeAsStringSync(lfLock.replaceAll('\n', lineEnding));
          final lockIdentity = [
            '      path: "../.."',
            '      relative: true',
            '    source: path',
            '    version: ',
          ].join(lineEnding);
          for (final releasePrep in [false, true]) {
            final fresh = runCli(releasePrep: releasePrep);
            expect(fresh.exitCode, 0, reason: fresh.stderr.toString());
            final stale = runWithReplacement(
              path,
              '$lockIdentity"$coreVersion"',
              '$lockIdentity"0.23.0"',
              releasePrep: releasePrep,
            );
            expect(stale.exitCode, 1, reason: stale.stderr.toString());
            expect(
              stale.stderr,
              allOf(contains(path), contains('llamadart'), contains('0.23.0')),
            );
          }
        }
      });

      test('release prep rejects a stale image-generation dependency', () {
        const path = 'website/docs/guides/image-generation.md';
        const package = 'llamadart_stable_diffusion_flutter';
        final failed = runWithReplacement(
          path,
          RegExp('$package: \\^[^\\s]+'),
          '$package: ^0.0.1',
          releasePrep: true,
        );
        expect(failed.exitCode, 1);
        expect(
          failed.stderr,
          matches(RegExp('$path:[0-9]+ documents $package \\^0\\.0\\.1')),
        );
      });

      test('release prep rejects a stale choosing-an-api core version', () {
        const path = 'website/docs/integrations/choosing-an-api.md';
        final failed = runWithReplacement(
          path,
          RegExp(r'Published `llamadart [^`]+`'),
          'Published `llamadart 0.0.1`',
          releasePrep: true,
        );
        expect(failed.exitCode, 1);
        expect(failed.stderr, contains('$path documents llamadart 0.0.1'));
      });

      test('rejects a stale LiteRT-LM upstream commit', () {
        final failed = runWithReplacement(
          'README.md',
          RegExp(r'upstream `[0-9a-f]{8}`'),
          'upstream `22222222`',
        );
        expect(failed.exitCode, 1);
        expect(failed.stderr, contains('README.md names LiteRT-LM owner '));
        expect(failed.stderr, contains('/ upstream 22222222,'));
      });

      for (final companion in companionSwiftPins) {
        final path = '${companion.root}/README.md';
        for (final (side, before, after) in [
          (
            'companion',
            RegExp(
              r'companion `[0-9]+\.[0-9]+\.x` pairs',
              caseSensitive: false,
            ),
            'Companion `99.99.x` pairs',
          ),
          (
            'core',
            RegExp(r'with core `[0-9]+\.[0-9]+\.x`'),
            'with core `99.99.x`',
          ),
        ]) {
          test('${companion.package} rejects a stale $side pairing', () {
            final failed = runWithReplacement(path, before, after);
            expect(failed.exitCode, 1, reason: failed.stderr.toString());
            expect(failed.stderr, contains('$path documents companion'));
            expect(failed.stderr, contains('`99.99.x`'));
          });
        }
      }

      test('release prep rejects a stale LiteRT-LM companion pairing', () {
        const path = 'packages/llamadart_litert_lm_flutter/README.md';
        final failed = runWithReplacement(
          path,
          RegExp(r'Companion `[0-9]+\.[0-9]+\.x` pairs'),
          'Companion `99.99.x` pairs',
          releasePrep: true,
        );
        expect(failed.exitCode, 1, reason: failed.stderr.toString());
        // This fixture has no Git tag history, so exit status alone is insufficient.
        expect(failed.stderr, contains('$path documents companion `99.99.x`'));
      });

      test('rejects a missing companion pairing', () {
        final path = '${companionSwiftPins.first.root}/README.md';
        final failed = runWithReplacement(
          path,
          RegExp(r'companion `[^`]+` pairs\s+with core `[^`]+`'),
          'use compatible versions',
        );
        expect(failed.exitCode, 1, reason: failed.stderr.toString());
        expect(
          failed.stderr,
          contains('$path is missing the pairing sentence'),
        );
      });
    });
  });

  test('checked-in SwiftPM pins are recorded in released or pending notes', () {
    final errors = <String>[];
    // Pin adoption precedes companion release preparation. The CLI enforces
    // that pending bumps are resolved when --release-prep is requested.
    checkCompanionSwiftPins(Directory.current, errors);
    expect(errors, isEmpty);
  });

  test('a pin recorded in the released section passes', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.15',
      changelog:
          '## 0.0.15\n\n* Pin `leehack/llamadart-native@b10545`.\n\n'
          '## 0.0.14\n\n* Pin `leehack/llamadart-native@b10514`.\n',
    );
    final errors = <String>[];

    expect(checkCompanionSwiftPins(root, errors), isEmpty);
    expect(errors, isEmpty);
  });

  test('a pin sitting only in Unreleased is pending, not an error', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.14',
      changelog:
          '## Unreleased\n\n* Pin `leehack/llamadart-native@b10545`.\n\n'
          '## 0.0.14\n\n* Pin `leehack/llamadart-native@b10514`.\n',
    );
    final errors = <String>[];

    expect(
      checkCompanionSwiftPins(root, errors).map((bump) => bump.toString()),
      contains(
        'llamadart_llama_cpp_flutter 0.0.14 publishes b10514, but '
        'Package.swift pins b10545; bump the version and rename '
        '`## Unreleased` to the new version before releasing.',
      ),
    );
    expect(errors, isEmpty);
  });

  test('a pin recorded nowhere is an error in every mode', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.14',
      changelog: '## 0.0.14\n\n* Pin `leehack/llamadart-native@b10514`.\n',
    );
    final errors = <String>[];

    expect(checkCompanionSwiftPins(root, errors), isEmpty);
    expect(
      errors,
      contains(
        'packages/llamadart_llama_cpp_flutter/darwin/'
        'llamadart_llama_cpp_flutter/Package.swift pins b10545, but '
        'packages/llamadart_llama_cpp_flutter/CHANGELOG.md section '
        '`## 0.0.14` records b10514 and no `## Unreleased` entry records '
        'b10545.',
      ),
    );
  });

  test('a version with no CHANGELOG section is an error', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.15',
      changelog: '## 0.0.14\n\n* Pin `leehack/llamadart-native@b10514`.\n',
    );
    final errors = <String>[];

    checkCompanionSwiftPins(root, errors);
    expect(
      errors,
      contains(
        'packages/llamadart_llama_cpp_flutter/CHANGELOG.md has no '
        '`## 0.0.15` section for the version in '
        'packages/llamadart_llama_cpp_flutter/pubspec.yaml.',
      ),
    );
  });

  test('a released section with no pin at all is an error', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.15',
      changelog: '## 0.0.15\n\n* Something unrelated.\n',
    );
    final errors = <String>[];

    checkCompanionSwiftPins(root, errors);
    expect(
      errors,
      contains(
        'packages/llamadart_llama_cpp_flutter/CHANGELOG.md section '
        '`## 0.0.15` does not record a `leehack/llamadart-native@<tag>` pin.',
      ),
    );
  });

  test('duplicate CHANGELOG sections fail closed', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.15',
      changelog:
          '## 0.0.15\n\n* Pin `leehack/llamadart-native@b10545`.\n\n'
          '## 0.0.15\n\n* Pin `leehack/llamadart-native@b10514`.\n',
    );
    final errors = <String>[];

    expect(checkCompanionSwiftPins(root, errors), isEmpty);
    expect(
      errors,
      contains(
        'packages/llamadart_llama_cpp_flutter/CHANGELOG.md contains '
        'duplicate `## 0.0.15` sections.',
      ),
    );
  });

  test('invalid UTF-8 scalar input is reported without throwing', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.15',
      changelog: '## 0.0.15\n\n* Pin `leehack/llamadart-native@b10545`.\n',
    );
    final path = 'packages/llamadart_llama_cpp_flutter/pubspec.yaml';
    File('${root.path}/$path').writeAsBytesSync(<int>[0xff]);
    final errors = <String>[];

    expect(() => checkCompanionSwiftPins(root, errors), returnsNormally);
    expect(errors, contains(contains('$path could not be')));
  });

  test('invalid UTF-8 Swift pin input is reported without throwing', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.15',
      changelog: '## 0.0.15\n\n* Pin `leehack/llamadart-native@b10545`.\n',
    );
    final path =
        'packages/llamadart_llama_cpp_flutter/darwin/'
        'llamadart_llama_cpp_flutter/Package.swift';
    File('${root.path}/$path').writeAsBytesSync(<int>[0xff]);
    final errors = <String>[];

    expect(() => checkCompanionSwiftPins(root, errors), returnsNormally);
    expect(errors, contains(contains('$path could not be')));
  });

  test('an unreadable changelog is reported without throwing', () {
    final root = _fakeRepo(
      swiftTag: 'b10545',
      version: '0.0.15',
      changelog: '## 0.0.15\n\n* Pin `leehack/llamadart-native@b10545`.\n',
    );
    final path = 'packages/llamadart_llama_cpp_flutter/CHANGELOG.md';
    final changelog = File('${root.path}/$path');
    final chmod = Process.runSync('chmod', <String>['000', changelog.path]);
    expect(chmod.exitCode, 0);
    addTearDown(
      () => Process.runSync('chmod', <String>['600', changelog.path]),
    );
    final errors = <String>[];

    expect(() => checkCompanionSwiftPins(root, errors), returnsNormally);
    expect(errors, contains(contains('$path could not be read:')));
  }, skip: Platform.isWindows ? 'requires POSIX file permissions' : false);

  test('checkNativeTagGrammarDocContracts passes on current repo root', () {
    final errors = <String>[];
    checkNativeTagGrammarDocContracts(Directory.current, errors);
    expect(errors, isEmpty);
  });

  test(
    'checkNativeTagGrammarDocContracts flags missing workflow description',
    () {
      final tempDir = Directory.systemTemp.createTempSync('doc_contract_test');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      _copyNativeTagGrammarFixture(tempDir);
      final errors = <String>[];
      checkNativeTagGrammarDocContracts(tempDir, errors);
      expect(errors, isNotEmpty);
      expect(
        errors,
        contains(
          contains('.github/workflows/sync_native_bindings.yml does not exist'),
        ),
      );
    },
  );

  test(
    'checkNativeTagGrammarDocContracts flags altered workflow description',
    () {
      final tempDir = Directory.systemTemp.createTempSync('doc_contract_wf');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      _copyNativeTagGrammarFixture(tempDir);
      File('${tempDir.path}/.github/workflows/sync_native_bindings.yml')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync("description: 'any tag'\n");
      final errors = <String>[];
      checkNativeTagGrammarDocContracts(tempDir, errors);
      expect(
        errors,
        contains(contains('native_tag input description does not match')),
      );
    },
  );

  test('malformed nested documentation contract is reported', () {
    final tempDir = Directory.systemTemp.createTempSync('doc_contract_bad');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final fixture = File(
      '${tempDir.path}/tool/native/fixtures/'
      'native_release_tag_grammar.json',
    );
    fixture.parent.createSync(recursive: true);
    fixture.writeAsStringSync(
      jsonEncode({
        'documentation_contract': {
          'workflow': <Object>[],
          'docs': <String, Object>{},
        },
      }),
    );

    final errors = <String>[];
    expect(
      () => checkNativeTagGrammarDocContracts(tempDir, errors),
      returnsNormally,
    );
    expect(errors, contains(contains('has no usable documentation_contract')));
  });

  test('workflow text under another input cannot satisfy the contract', () {
    final tempDir = Directory.systemTemp.createTempSync('doc_contract_scope');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    _copyNativeTagGrammarFixture(tempDir);
    final fixture =
        jsonDecode(
              File(
                '${tempDir.path}/tool/native/fixtures/'
                'native_release_tag_grammar.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final contract = fixture['documentation_contract'] as Map<String, dynamic>;
    final workflow = contract['workflow'] as Map<String, dynamic>;
    final expectedDescription = workflow['required_text'] as String;
    File('${tempDir.path}/.github/workflows/sync_native_bindings.yml')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        '      native_tag:\n'
        "        description: 'any tag'\n"
        '      litert_lm_tag:\n'
        '        $expectedDescription\n',
      );
    final errors = <String>[];
    checkNativeTagGrammarDocContracts(tempDir, errors);
    expect(
      errors,
      contains(contains('native_tag input description does not match')),
    );
  });

  test('workflow contract accepts Windows line endings', () {
    final tempDir = Directory.systemTemp.createTempSync('doc_contract_crlf');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    _copyNativeTagGrammarFixture(tempDir);
    final fixture =
        jsonDecode(
              File(
                '${tempDir.path}/tool/native/fixtures/'
                'native_release_tag_grammar.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final contract = fixture['documentation_contract'] as Map<String, dynamic>;
    final workflow = contract['workflow'] as Map<String, dynamic>;
    final expectedDescription = workflow['required_text'] as String;
    File('${tempDir.path}/.github/workflows/sync_native_bindings.yml')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        '      native_tag:\r\n'
        '        $expectedDescription\r\n',
      );
    final errors = <String>[];
    checkNativeTagGrammarDocContracts(tempDir, errors);
    expect(
      errors,
      isNot(contains(contains('native_tag input description does not match'))),
    );
  });
}
