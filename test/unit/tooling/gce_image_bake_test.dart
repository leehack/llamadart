@TestOn('vm')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  const script = 'tool/testing/validation/gce_images/bake_gce_image.sh';
  late Directory scratch;

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('gce-bake-');
  });
  tearDown(() => scratch.deleteSync(recursive: true));

  Future<ProcessResult> bake(
    String target, {
    required bool dryRun,
    String? evidence,
    String? outcome,
  }) => Process.run(
    'bash',
    [
      script,
      '--target',
      target,
      '--project',
      'test-project',
      '--configuration',
      'personal',
      '--zone',
      'us-central1-b',
      '--image-name',
      'baked-test',
      '--evidence-dir',
      evidence ?? p.join(scratch.path, 'evidence'),
      if (dryRun) '--dry-run',
    ],
    environment: {
      'PATH': '${scratch.path}:${Platform.environment['PATH']}',
      'FAKE_GCLOUD_DIR': scratch.path,
      'FAKE_GCLOUD_OUTCOME': outcome ?? '',
    },
  );

  void installFake() {
    final fake = File(p.join(scratch.path, 'gcloud'));
    fake.writeAsStringSync(r'''
#!/usr/bin/env bash
set -euo pipefail
cd "$FAKE_GCLOUD_DIR"
[[ $1 == --configuration=personal && $2 == --project=test-project && $3 == --quiet ]]
shift 3
printf '%s\n' "$*" >> commands
label=bake-baked-test
[[ $FAKE_GCLOUD_OUTCOME != foreign ]] || label=unrelated
vm=$(printf '{"id":"123","name":"bake-baked-test","zone":"/zones/us-central1-b","status":"TERMINATED","labels":{"llamadart-validation":"%s"},"disks":[{"boot":true,"autoDelete":true,"source":"/projects/test-project/zones/us-central1-b/disks/bake-baked-test"}]}' "$label")
case "$1 $2 $3" in
  'compute instances list')
    if [[ -f active ]]; then
      printf '[%s]\n' "$vm"
    else
      echo '[]'
    fi
    ;;
  'compute disks list')
    if [[ -f active ]]; then echo '[{"name":"bake-baked-test"}]'; else echo '[]'; fi
    ;;
  'compute instances create')
    touch active
    [[ $FAKE_GCLOUD_OUTCOME != partial ]] || exit 1
    echo '[{"id":"123","disks":[{"boot":true,"autoDelete":true,"source":"/projects/test-project/zones/us-central1-b/disks/bake-baked-test"}],"scheduling":{"instanceTerminationAction":"DELETE","maxRunDuration":{"seconds":"2100"}}}]'
    ;;
  'compute disks describe')
    echo '{"sourceImage":"projects/windows-cloud/global/images/windows-server-2022-dc-v1","sourceImageId":"42"}'
    ;;
  'compute instances get-serial-port-output')
    if [[ $FAKE_GCLOUD_OUTCOME == failed ]]; then
      echo LLAMADART_IMAGE_SETUP_FAILED
    else
      echo LLAMADART_IMAGE_SETUP_COMPLETE
    fi
    ;;
  'compute instances describe') echo "$vm" ;;
  'compute instances stop') ;;
  'compute images create') echo '{"id":"456","status":"READY","architecture":"X86_64"}' ;;
  'compute instances delete') rm active ;;
  *) printf 'unhandled: %s\n' "$*" >&2; exit 1 ;;
esac
''');
    expect(Process.runSync('chmod', ['+x', fake.path]).exitCode, 0);
  }

  group('GCE image bake', () {
    for (final (target, expectArgs, absent) in [
      (
        'linux-x64',
        ['--machine-type=e2-standard-4', 'nvidia-580', 'linux_startup.sh'],
        '--accelerator=',
      ),
      (
        'linux-arm64',
        ['--machine-type=t2a-standard-8', 'noble-arm64', 'linux_startup.sh'],
        '--accelerator=',
      ),
      (
        'windows-x64',
        [
          '--machine-type=g2-standard-4',
          '--accelerator=type=nvidia-l4',
          '--boot-disk-size=60GB',
          '--image-family=windows-2022',
          'windows_startup.ps1',
          'google-compute-engine-ssh',
        ],
        'instances stop',
      ),
    ]) {
      test(
        '$target dry run prints the gcloud commands without executing them',
        () async {
          installFake();
          final result = await bake(target, dryRun: true);
          expect(result.exitCode, 0, reason: '${result.stderr}');
          for (final arg in [
            ...expectArgs,
            '--configuration=personal',
            '--boot-disk-auto-delete',
            '--max-run-duration=35m',
            '--instance-termination-action=DELETE',
            '--no-service-account',
            '--no-scopes',
            'block-project-ssh-keys=TRUE',
            '--tags=llamadart-validation-iap',
            'instances delete',
            'disks list',
          ]) {
            expect(result.stdout, contains(arg));
          }
          expect(result.stdout, isNot(contains(absent)));
          expect(File(p.join(scratch.path, 'commands')).existsSync(), false);
          expect(
            Directory(p.join(scratch.path, 'evidence')).existsSync(),
            false,
          );
        },
      );
    }

    test(
      'rejects an evidence path in the checkout through a symlink',
      () async {
        installFake();
        final link = Link(p.join(scratch.path, 'checkout'))
          ..createSync(Directory.current.path);
        final result = await bake(
          'linux-x64',
          dryRun: true,
          evidence: p.join(link.path, 'evidence'),
        );
        expect(result.exitCode, isNonZero);
        expect(result.stderr, contains('outside the checkout'));
        expect(File(p.join(scratch.path, 'commands')).existsSync(), false);
      },
    );

    for (final outcome in ['success', 'failed', 'partial', 'foreign']) {
      test('$outcome bake verifies ownership and cleanup', () async {
        installFake();
        final result = await bake(
          'windows-x64',
          dryRun: false,
          outcome: outcome,
        );
        expect(
          result.exitCode,
          outcome == 'success' ? 0 : isNonZero,
          reason: '${result.stderr}',
        );
        final commands = File(
          p.join(scratch.path, 'commands'),
        ).readAsStringSync();
        expect(commands.contains('images create'), outcome == 'success');
        expect(commands.contains('instances delete'), outcome != 'foreign');
        expect(
          File(p.join(scratch.path, 'active')).existsSync(),
          outcome == 'foreign',
        );
        if (outcome != 'foreign') {
          for (final resource in ['instances', 'disks']) {
            final evidence = File(
              p.join(scratch.path, 'evidence', 'after-$resource.json'),
            );
            expect(evidence.readAsStringSync().trim(), '[]');
          }
        }
      });
    }
  }, skip: Platform.isWindows ? 'GCE image baking needs a POSIX host.' : false);
}
