"""Behavioral trigger and aggregate tests. Run without Dart or third-party deps."""
from hashlib import sha256
import importlib.util
import io
import json
import os
from pathlib import Path
import posixpath
import re
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location('select_jobs', ROOT / 'tool/ci/select_jobs.py')
ci = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ci)

EXAMPLE_TEST_PACKAGES = {
    'basic_app', 'laya_command_bar', 'laya_tetris', 'llamadart_cli',
    'llamadart_server', 'tui_coding_agent',
}
WAVE4_EXAMPLE_ROOTS = tuple(
    'example/' + name for name in sorted(EXAMPLE_TEST_PACKAGES | {'training_notebook'})
)


def tracked_paths(*roots):
    return subprocess.check_output(
        ['git', 'ls-files', '-z', '--', *roots], cwd=ROOT,
    ).decode().rstrip('\0').split('\0')


def successful_needs(plan, bundle=False):
    needs = {'changes': {'result': 'success'}}
    needs.update({job: {'result': 'success' if selected else 'skipped'}
                  for job, selected in ci.expected_jobs(plan, bundle).items()})
    if not bundle and needs['linux-package-checks']['result'] == 'success':
        needs['linux-package-checks']['outputs'] = {
            step: 'success' for lane, steps in ci.LINUX_PACKAGE_STEPS.items()
            if plan['jobs'][lane] for step in steps
        }
    return needs


def example_file_references():
    # Match tracked file names, including those with spaces, within literal paths.
    files = '|'.join(re.escape(path) for path in tracked_paths(*WAVE4_EXAMPLE_ROOTS))
    pattern = re.compile(
        rb'(?<![\w.-])(?:' + files.encode() + rb')(?![\w./+-])',
    )
    for reader in tracked_paths('test', 'tool', 'scripts', 'packages', '.github'):
        if reader.endswith('.md'):
            continue
        source = (ROOT / reader).read_bytes()
        if b'\0' not in source:
            for path in sorted(set(pattern.findall(source))):
                yield reader, path.decode()


def root_suite_imports():
    """Files outside `test/` that a root test suite imports, directly or not."""
    directive = re.compile(r'''^\s*(?:import|export|part)\s+((?:[^;'"]|'[^']*'|"[^"]*")*);''', re.M)
    seen, pending = set(), [path.relative_to(ROOT).as_posix()
                            for path in (ROOT / 'test').rglob('*_test.dart')]
    while pending:
        path = pending.pop()
        if path in seen or not (ROOT / path).is_file():
            continue
        seen.add(path)
        for match in directive.finditer((ROOT / path).read_text(encoding='utf-8')):
            for uri in re.findall(r'''['"]([^'"]+)['"]''', match.group(1)):
                if uri.startswith('package:llamadart/'):
                    pending.append('lib/' + uri[len('package:llamadart/'):])
                elif ':' not in uri:
                    pending.append(posixpath.normpath(posixpath.join(posixpath.dirname(path), uri)))
    return {path for path in seen if not path.startswith('test/')}


def root_flutter_versions(workflow_name, workflow):
    job = None
    companion_setup = False
    for line_number, line in enumerate(workflow.splitlines(), start=1):
        header = re.fullmatch(r'  ([\w-]+):[ \t]*(?:#.*)?', line)
        if header:
            job = header[1]
        if ((workflow_name == 'ci.yml' and job in ('studio', 'studio-macos'))
                or (workflow_name == 'main_macos.yml' and job == 'studio-macos')):
            continue
        if workflow_name == 'publish_companion_pubdev.yml':
            if line.startswith('      - '):
                companion_setup = False
            if re.match(r' +(?:- )?uses: flutter-actions/setup-flutter@', line):
                companion_setup = True
        input_name = 'version' if companion_setup else 'flutter-version'
        pin = re.fullmatch(rf""" +(['"]?){input_name}\1:[ \t]*(.*)""", line)
        if pin:
            version = re.split(r'(?:^|[ \t]+)#', pin[2], maxsplit=1)[0].rstrip()
            if version.startswith(("'", '"')) and version.endswith(version[0]):
                version = version[1:-1]
            yield line_number, version


class SelectionTest(unittest.TestCase):
    def test_marker_only_tamper_runs_protected_changelog_policy(self):
        marker = 'tool/release/recoveries/' + 'a' * 40 + '.json'
        self.assertTrue(ci.select([marker], pull_request=True)['jobs']['analyze'])

    def assert_narrow_plan(self, plan, jobs, *, macos=False, windows=False):
        self.assertEqual({job for job, selected in plan['jobs'].items() if selected}, jobs)
        self.assertEqual(plan['macos-native'], macos)
        self.assertEqual(plan['windows-native'], windows)
        self.assertEqual(plan['test-other-os-matrix'], [
            *(ci.MACOS_SHARDS if macos else ()),
            *(ci.WINDOWS_SHARDS if windows else ()),
        ])
        for key in ('companions', 'desktops', 'apps', 'reasons'):
            self.assertEqual(plan[key], [], key)
        for key in ('studio-macos', 'macos-validation-memory', 'apple-cache'):
            self.assertFalse(plan[key], key)

    def test_tool_paths_select_their_consumers(self):
        static = {'analyze', 'markdown-tests'}
        vm = {'analyze', 'test-linux-coverage'}
        hosts = vm | {'test-other-os'}
        # Pin membership independently of the selector without a second path list.
        cases = (
            ('TOOLS_STATIC', '556472e4b6d67c50f6d957d041d77852059b6c7f9db4a1fd5bc1a4e9e9c63564',
             static, False, False),
            ('TOOLS_LINUX_VM', '633dc2fcf461a0f896d7b6ebcb97f9b2834eb7f432feec026c529ee5f36a0670',
             vm, False, False),
            ('TOOLS_MACOS_VM', '942b8a5b45a3a2014eb05fed37871c7d1cd4de54651253fc3e2fc70164e3fab9',
             hosts, True, False),
            ('TOOLS_ALL_HOST_VM', 'ee6e08feb920555c9a14d6ddbb23cd5ec602ec149102a207bf1303450b820233',
             hosts, True, True),
        )
        for group, fingerprint, jobs, macos, windows in cases:
            paths = sorted(getattr(ci, group))
            with self.subTest(group=group):
                self.assertEqual(
                    sha256('\n'.join(paths).encode()).hexdigest(), fingerprint,
                    f'{group} membership changed. Trace readers before updating the pin: {paths}',
                )
            for path in paths:
                for pull_request in (True, False):
                    with self.subTest(path=path, pull_request=pull_request):
                        plan = ci.select([path], pull_request=pull_request)
                        selected_jobs = (jobs | {'genkit'}
                                         if path == 'tool/release/stage_companion_package.dart'
                                         else jobs)
                        self.assert_narrow_plan(plan, selected_jobs, macos=macos, windows=windows)
                        self.assertEqual(plan['coverage'], not pull_request)

    def test_local_e2e_runner_selects_its_consumers(self):
        path = 'tool/testing/run_local_e2e.dart'
        jobs = {'analyze', 'test-linux-coverage', 'test-other-os', 'web-chat-contract'}
        for pull_request in (True, False):
            with self.subTest(pull_request=pull_request):
                plan = ci.select([path], pull_request=pull_request)
                self.assert_narrow_plan(plan, jobs, macos=True, windows=True)
                # The root Linux VM shards run markdown_test_suites_test.dart.
                self.assertTrue(ci.expected_jobs(plan)['test-linux-vm'])

    def test_markdown_suite_inventory_selects_its_consumers(self):
        path = 'tool/ci/markdown_test_suites.txt'
        jobs = {'analyze', 'test-linux-coverage', 'test-other-os'}
        for pull_request in (True, False):
            with self.subTest(pull_request=pull_request):
                plan = ci.select([path], pull_request=pull_request)
                self.assert_narrow_plan(plan, jobs, macos=True, windows=True)
                self.assertTrue(ci.expected_jobs(plan)['markdown-free-tests'])

    def test_tool_workflow_inputs_and_unknown_paths_stay_full(self):
        paths = (
            'tool/prepare_workspace.dart',
            'tool/litert_lm_tokenizer_fixture.dart',
            'tool/testing/llama_cpp_templates.ref',
            'tool/testing/playwright_chat_app_utils.py',
            'tool/testing/serve_static_with_headers.dart',
            'tool/native/sync_native_release_pins.py',
            'tool/native/fixtures/legacy_release_allowlist.json',
            'tool/native/fixtures/native_release_tag_grammar.json',
            'tool/release/changelog_pr_cutover.json',
            'tool/release/pr_resolutions/48af8ec5bc294620bd63a1e1818f6c6593afb5d3.json',
            'tool/git/safe_pr_head_update.dart',
            'scripts/build_chat_app_web.sh',
            'tool/new_benchmark.dart',
            'tool/testing/playwright_new_smoke.py',
            'tool/native/fixtures/new_release.json',
            'tool/release/new_gate.dart',
            'tool/git/new_writer.dart',
            'tool/litert_lm_templates/new_model.jinja',
            'scripts/new_runtime_smoke.sh',
        )
        for pull_request in (True, False):
            full = ci.select(['new/unknown'], pull_request=pull_request)
            for path in paths:
                with self.subTest(path=path, pull_request=pull_request):
                    plan = ci.select([path], pull_request=pull_request)
                    self.assertEqual({**plan, 'reasons': full['reasons']}, full)
                    self.assertEqual(plan['reasons'], [
                        'shared/runtime or unclassified path: ' + path,
                    ])

    def test_release_tool_paths_keep_their_executed_consumers(self):
        vm = {'analyze', 'test-linux-coverage'}
        hosts = vm | {'test-other-os'}
        cases = (
            (vm, False, False, (
                'collect_pr_changelog.dart', 'nonpublishing_auth_probe.py',
                'patch_branch.dart',
            )),
            (hosts, True, False, (
                'genkit_release_helpers.sh', 'verify_release_candidate.sh',
            )),
            (hosts, True, True, (
                'check_core_archive.dart', 'companion_package_contents.dart',
                'companion_pub_preflight.dart', 'pr_changelog.dart',
                'pub_content_limits.dart', 'pub_dev_api.dart',
            )),
            (hosts | {'genkit'}, True, True, ('stage_companion_package.dart',)),
        )
        for jobs, macos, windows, files in cases:
            for file in files:
                for pull_request in (True, False):
                    with self.subTest(file=file, pull_request=pull_request):
                        plan = ci.select(['tool/release/' + file], pull_request=pull_request)
                        self.assert_narrow_plan(plan, jobs, macos=macos, windows=windows)

    def test_bridge_pin_inputs_keep_host_and_build_consumers(self):
        checker = 'tool/testing/check_webgpu_bridge_tag.dart'
        fetcher = 'scripts/fetch_webgpu_bridge_assets.sh'
        jobs = {'analyze', 'test-linux-coverage', 'test-web', 'test-other-os'}
        for pull_request in (True, False):
            with self.subTest(pull_request=pull_request):
                self.assert_narrow_plan(ci.select([checker], pull_request=pull_request),
                                        jobs, macos=True, windows=True)
                fetch = ci.select([fetcher], pull_request=pull_request)
                baseline = ci.select(['unclassified'], pull_request=pull_request)
                self.assertEqual(fetch['desktops'], baseline['desktops'])
                self.assertEqual(fetch['apps'], baseline['apps'])
                self.assert_narrow_plan({**fetch, 'desktops': [], 'apps': []},
                                        jobs | {'web-chat-contract', 'example-packages'},
                                        macos=True, windows=True)
                for paths in ([checker, fetcher], [fetcher, checker]):
                    self.assertEqual(ci.select(paths, pull_request=pull_request), fetch)

    def test_release_and_bridge_literal_reader_inventory(self):
        tools = ci.TOOLS_LINUX_VM | ci.TOOLS_MACOS_VM | ci.TOOLS_ALL_HOST_VM
        inputs = {Path(path).name for path in tools if path.startswith('tool/release/')}
        inputs |= {Path(path).name for path in ci.BRIDGE_PIN_INPUTS}
        inputs.update(('run_local_e2e.dart', 'check_genkit_package_score.dart'))
        pattern = re.compile(
            rb'(?<![\w.-])(?:' + '|'.join(re.escape(name) for name in sorted(inputs)).encode()
            + rb')(?![\w./+-])',
        )
        references = []
        for reader in tracked_paths('.github', 'test', 'tool', 'scripts', 'packages', 'lib',
                                    'hook', 'example', 'website/lib', 'website/test'):
            if reader.endswith('.md') or reader in (
                'test/ci/test_select_jobs.py',
                'tool/ci/select_jobs.py',
            ):
                continue
            source = (ROOT / reader).read_bytes()
            if b'\0' not in source:
                references.extend(
                    f'{reader} -> {name.decode()}'
                    for name in set(pattern.findall(source))
                    if name.decode() != Path(reader).name
                )
        references.sort()
        self.assertEqual(sha256('\n'.join(references).encode()).hexdigest(), '4394475b53d26062aa487fe286b187b4df5dd3c26b24dbe74c504636d12798c7',
                         'Trace new readers before updating the pin:\n' + '\n'.join(references))

    def test_tool_rules_union_with_each_other_and_existing_lanes(self):
        paths = [
            'tool/testing/native_inference_benchmark.dart',
            'tool/litert_lm_templates/qwen3.jinja',
            'tool/testing/without_app_nap.sh',
            'tool/testing/test_matrix.dart',
            'website/docs/examples/dartpad-gguf.md',
            'example/chat_app/android/build.gradle',
        ]
        for pull_request in (True, False):
            for changed in (paths, paths[::-1]):
                with self.subTest(paths=changed, pull_request=pull_request):
                    plan = ci.select(changed, pull_request=pull_request)
                    self.assertEqual(
                        {job for job, selected in plan['jobs'].items() if selected},
                        {'analyze', 'docs-check', 'test-linux-coverage', 'test-other-os'},
                    )
                    self.assertEqual(plan['test-other-os-matrix'], [
                        *ci.MACOS_SHARDS, *ci.WINDOWS_SHARDS,
                    ])
                    self.assertEqual(plan['apps'], ['android'])
                    self.assertEqual(plan['desktops'], [])
                    self.assertEqual(plan['reasons'], [])

            for path in ('tool/native/fixtures/new_release.json', 'tool/ci/select_jobs.py'):
                with self.subTest(fallback=path, pull_request=pull_request):
                    expected = ci.select([*paths[4:], path], pull_request=pull_request)
                    self.assertEqual(ci.select([*paths, path], pull_request=pull_request), expected)
                    self.assertEqual(ci.select([path, *paths[::-1]], pull_request=pull_request),
                                     expected)

            validation = 'tool/testing/validation/bundle.dart'
            expected = ci.select([*paths[4:], validation], pull_request=pull_request)
            for changed in ([*paths, validation], [validation, *paths[::-1]]):
                with self.subTest(validation=changed, pull_request=pull_request):
                    plan = ci.select(changed, pull_request=pull_request)
                    self.assertEqual(plan['jobs'], {**expected['jobs'], 'test-other-os': True})
                    self.assertEqual(plan['desktops'], expected['desktops'])
                    self.assertEqual(plan['apps'], expected['apps'])
                    self.assertEqual(plan['test-other-os-matrix'], [
                        *ci.MACOS_SHARDS, *ci.WINDOWS_SHARDS,
                    ])

    def test_documentation_omits_native_and_bundles(self):
        for path in ('website/pubspec.lock', 'website/sidebars.json'):
            with self.subTest(path=path):
                plan = ci.select([path])
                self.assertEqual({j for j, v in plan['jobs'].items() if v},
                                 {'docs-check', 'docs-versions', 'markdown-tests'})
                self.assertEqual(plan['apps'], [])
                self.assertEqual(plan['desktops'], [])

    def test_every_maintained_markdown_path_runs_only_the_markdown_tests(self):
        for path in ('AGENTS.md', 'CONTRIBUTING.md', 'doc/testing_matrix.md',
                     'doc/pr_branch_writer_inventory.md', 'README.md', 'CHANGELOG.md',
                     'website/docs/guides/embeddings.md',
                     'website/version_overrides/0.12.0/docs/getting-started/installation.md',
                     'packages/llamadart_validation/README.md',
                     'packages/llamadart_stable_diffusion_flutter/README.md',
                     'example/chat_app/README.md', 'example/dartpad_gguf/README.md'):
            with self.subTest(path=path):
                plan = ci.select([path])
                self.assertEqual({j for j, v in plan['jobs'].items() if v},
                                 {'docs-check', 'docs-versions', 'markdown-tests'})
                self.assertEqual(plan['apps'], [])
                self.assertEqual(plan['desktops'], [])

        # Unclassified Markdown retains the conservative full fallback too.
        self.assertTrue(ci.select(['new/unclassified.md'])
                        ['jobs']['test-linux-coverage'])

    def test_markdown_tests_defer_to_linux_coverage_which_runs_them_too(self):
        for paths in (['README.md', 'lib/llamadart.dart'], ['doc/a.md', 'test/unit/a_test.dart'],
                      ['test/README.md'], ['packages/llamadart_litert_lm_flutter/lib/a.dart', 'doc/a.md'],
                      ['new/unclassified.md'], []):
            with self.subTest(paths=paths):
                plan = ci.select(paths)
                self.assertTrue(plan['jobs']['test-linux-coverage'])
                self.assertFalse(plan['jobs']['markdown-tests'])

    def test_every_path_runs_the_markdown_reader_guard(self):
        # Any file a root suite reaches can start reading Markdown, so no lane
        # may skip both jobs that run the reader-inventory guard.
        for path in ('.github/workflows/ci.yml', 'website/docs/integrations/genkit.md',
                     'packages/genkit_llamadart/lib/a.dart', 'website/docs/guides/model-store.md',
                     'packages/llamadart_model_store/lib/a.dart', 'README.md', 'LICENSE',
                     'doc/images/a.png', 'website/sidebars.json', 'website/tool/a.dart',
                     'tool/docs/build_site.sh', 'packages/llamadart_litert_lm_flutter/lib/a.dart',
                     'packages/llamadart_validation/schemas/a.json', 'tool/testing/validation.dart',
                     'example/chat_app/android/a', 'example/chat_app/lib/main.dart',
                     'example/dartpad_gguf/lib/main.dart',
                     'test/unit/a_test.dart', 'new/unknown.file'):
            for pull_request in (True, False):
                with self.subTest(path=path, pull_request=pull_request):
                    jobs = ci.select([path], pull_request=pull_request)['jobs']
                    self.assertNotEqual(jobs['markdown-tests'], jobs['test-linux-coverage'])
        for path in ('tool/docs/build_site.sh', 'website/lib/src/site/site_model.dart',
                     'LICENSE'):
            with self.subTest(path=path):
                plan = ci.select([path])
                self.assertTrue(plan['jobs']['markdown-tests'])
                self.assertFalse(plan['jobs']['test-linux-coverage'])
                self.assertFalse(plan['jobs']['test-web'])
                self.assertFalse(plan['jobs']['test-other-os'])

    def test_metadata_paths_select_their_consumers(self):
        static = {'analyze', 'markdown-tests'}
        static_and_vm = {'analyze', 'test-linux-coverage'}
        cases = {
            'skills/llamadart-web/SKILL.md': static,
            'skills/llamadart-web/references/bridge.json': static,
            'MIGRATION.md': {'docs-check', 'docs-versions', 'markdown-tests'},
            '.github/CODEOWNERS': static_and_vm,
            '.github/pull_request_template.md': {'markdown-tests'},
            '.github/dependabot.yml': static,
            '.pubignore': static_and_vm,
            '.dockerignore': {'markdown-tests'},
            'codecov.yml': {'test-linux-coverage'},
            'dartdoc_options.yaml': static,
            'docker/Dockerfile': static,
            'docker/validation/Dockerfile.hip-linkcheck': static,
        }
        for path, expected in cases.items():
            for pull_request in (True, False):
                with self.subTest(path=path, pull_request=pull_request):
                    plan = ci.select([path], pull_request=pull_request)
                    self.assertEqual({j for j, v in plan['jobs'].items() if v}, expected)
                    for key in ('apps', 'desktops', 'companions', 'test-other-os-matrix',
                                'reasons'):
                        self.assertEqual(plan[key], [], key)
                    for key in ('macos-native', 'windows-native', 'studio-macos',
                                'macos-validation-memory', 'apple-cache'):
                        self.assertFalse(plan[key], key)
                    self.assertEqual(plan['coverage'], not pull_request)

    def test_root_gitignore_keeps_full_validation_bundle_admission(self):
        for pull_request, desktops, apps in (
            (True, ['ubuntu-24.04'], ['web', 'ios-inputs']),
            (False, ['ubuntu-24.04', 'windows-2022', 'macos-15'],
             ['android', 'web', 'ios-inputs']),
        ):
            with self.subTest(pull_request=pull_request):
                plan = ci.select(['.gitignore'], pull_request=pull_request)
                self.assertEqual(plan['desktops'], desktops)
                self.assertEqual(plan['apps'], apps)
                self.assertEqual(
                    plan['reasons'], ['shared/runtime or unclassified path: .gitignore'])

    def test_metadata_mixes_with_docs_bundles_and_full_fallback(self):
        for pull_request in (True, False):
            mixed = ['MIGRATION.md', '.github/CODEOWNERS', 'docker/Dockerfile',
                     'example/chat_app/android/build.gradle']
            for paths in (mixed, mixed[::-1]):
                plan = ci.select(paths, pull_request=pull_request)
                self.assertEqual(
                    {j for j, v in plan['jobs'].items() if v},
                    {'analyze', 'docs-check', 'test-linux-coverage'},
                )
                self.assertEqual(plan['apps'], ['android'])
                self.assertEqual(plan['desktops'], [])
                self.assertEqual(plan['reasons'], [])

            for path in ('.gitattributes', '.gitignore', '.github/unknown.yml',
                         'skills-backup/example.md', 'docker-backup/Dockerfile',
                         'codecov.yml.backup', 'nested/.pubignore'):
                with self.subTest(path=path, pull_request=pull_request):
                    full = ci.select([path], pull_request=pull_request)
                    self.assertTrue(full['reasons'])
                    self.assertTrue(full['macos-native'])
                    self.assertTrue(full['windows-native'])
                    self.assertTrue(full['jobs']['test-web'])
                    for paths in ([path, 'skills/llamadart-web/SKILL.md'],
                                  ['skills/llamadart-web/SKILL.md', path]):
                        self.assertEqual(ci.select(paths, pull_request=pull_request), full)

    def test_deleted_and_renamed_markdown_keep_tooling_and_specialized_jobs(self):
        for raw in (b'D\0website/docs/integrations/genkit.md\0',
                    b'R100\0packages/genkit_llamadart/README.md\0website/docs/new.md\0'):
            plan = ci.select(ci.inventory(raw))
            self.assertTrue(plan['jobs']['genkit'])
            source_is_package = raw.startswith(b'R')
            self.assertEqual(plan['jobs']['test-linux-coverage'], source_is_package)
            self.assertEqual(plan['jobs']['markdown-tests'], not source_is_package)
            self.assertEqual(plan['apps'], [])
            self.assertEqual(plan['desktops'], [])

    def test_chat_app_tests_select_chat_app_and_root_linux_tests_only(self):
        for path in ('example/chat_app/test/unit_test.dart',
                     'example/chat_app/test_vm/image_evidence_test.dart'):
            with self.subTest(path=path):
                plan = ci.select([path])
                self.assertEqual({j for j, v in plan['jobs'].items() if v},
                                 {'analyze', 'web-chat-contract', 'test-linux-coverage'})
                self.assertEqual(plan['apps'], [])

    def test_example_package_tests_follow_core_and_example_changes_only(self):
        for path in ('lib/llamadart.dart', 'pubspec.yaml', 'example/basic_app/lib/main.dart',
                     'example/dartpad_gguf/lib/main.dart', 'example/laya_tetris/test/tetris_test.dart',
                     'example/tui_coding_agent/pubspec.yaml'):
            with self.subTest(path=path):
                self.assertTrue(ci.select([path])['jobs']['example-packages'])
        for path in ('example/chat_app/lib/main.dart', 'example/chat_app/test/unit_test.dart',
                     'example/basic_app/README.md', 'example/dartpad_gguf/README.md',
                     'test/unit/core/engine_test.dart',
                     'packages/genkit_llamadart/lib/genkit_llamadart.dart',
                     'packages/llamadart_validation/lib/src/runner.dart'):
            with self.subTest(path=path):
                self.assertFalse(ci.select([path])['jobs']['example-packages'])

    def test_dartpad_gguf_selects_static_example_and_markdown_guards_only(self):
        base = 'example/dartpad_gguf/'
        source_jobs = {'analyze', 'example-packages', 'markdown-tests'}
        pr_2200_files = [
            'example/README.md',
            base + 'README.md',
            'website/docs/examples/dartpad-gguf.md',
            base + 'lib/chat_controller.dart',
            base + 'lib/chat_widgets.dart',
            base + 'lib/main.dart',
            base + 'test/widget_test.dart',
        ]
        cases = [
            *[([base + path], source_jobs) for path in (
                'lib/main.dart', 'lib/bridge_bootstrap_web.dart', 'test/widget_test.dart',
                'pubspec.yaml', 'analysis_options.yaml',
            )],
            ([base + 'README.md'], {'docs-check', 'docs-versions', 'markdown-tests'}),
            ([base + 'README.md', base + 'lib/main.dart'], source_jobs | {'docs-check'}),
            (pr_2200_files, source_jobs | {'docs-check'}),
        ]
        for paths, expected_jobs in cases:
            for pull_request in (True, False):
                with self.subTest(paths=paths, pull_request=pull_request):
                    plan = ci.select(paths, pull_request=pull_request)
                    self.assertEqual({j for j, selected in plan['jobs'].items() if selected},
                                     expected_jobs)
                    for field in ('desktops', 'apps', 'companions', 'test-other-os-matrix', 'reasons'):
                        self.assertEqual(plan[field], [], field)
                    for field in ('studio-macos', 'macos-native', 'windows-native',
                                  'macos-validation-memory', 'apple-cache'):
                        self.assertFalse(plan[field], field)

    def test_dartpad_gguf_plus_core_keeps_the_full_runtime_plan(self):
        for pull_request in (True, False):
            with self.subTest(pull_request=pull_request):
                runtime = ci.select(['lib/llamadart.dart'], pull_request=pull_request)
                mixed = ci.select(['example/dartpad_gguf/lib/main.dart', 'lib/llamadart.dart'],
                                  pull_request=pull_request)
                self.assertEqual(mixed, runtime)

    def test_remaining_examples_select_every_tracked_paths_consumers(self):
        markdown = {'docs-check', 'docs-versions', 'markdown-tests'}
        static = {'analyze', 'markdown-tests'}
        example = static | {'example-packages'}
        example_vm = {'analyze', 'example-packages', 'test-linux-coverage'}
        basic_app = 'example/basic_app/'
        root_consumers = {
            basic_app + 'bin/src/live_asr_pcm.dart': example_vm,
            basic_app + 'bin/src/macos_mic_asr.dart': example_vm,
            basic_app + 'bin/llamadart_engine_lifecycle_example.dart': example_vm | {'test-web'},
            basic_app + 'test/fixtures/image_warmup_comparison.dart': example_vm | {'test-web'},
            basic_app + 'test/fixtures/image_original_container_model.dart': (
                example_vm | {'test-other-os'}
            ),
        }
        self.assertEqual(
            {path for path in root_suite_imports() if path.startswith(basic_app)},
            set(root_consumers),
            'Trace the root test platforms for any new Basic App imports.',
        )
        for relative in ('test/image_generation_smoke.yaml',
                         'test/fixtures/image_container_native_reference.cpp'):
            root_consumers[basic_app + relative] = example_vm | {'test-other-os'}
        roots = WAVE4_EXAMPLE_ROOTS
        paths = tracked_paths(*roots) + [root + '/nested/.gitignore' for root in roots]
        paths += [root + '/new_input' for root in roots]
        for path in paths:
            name = path.split('/')[1]
            for pull_request in (True, False):
                with self.subTest(path=path, pull_request=pull_request):
                    plan = ci.select([path], pull_request=pull_request)
                    if path.endswith('/.gitignore'):
                        expected = ci.select(['lib/llamadart.dart'], pull_request=pull_request)
                        expected['reasons'] = ['shared/runtime or example path: ' + path]
                        self.assertEqual(plan, expected)
                    else:
                        jobs = root_consumers.get(
                            path, example if name in EXAMPLE_TEST_PACKAGES else static,
                        )
                        if path.endswith('.md'):
                            jobs = markdown
                        host = 'test-other-os' in jobs
                        self.assert_narrow_plan(plan, jobs, macos=host, windows=host)

    def test_literal_example_references_keep_their_readers(self):
        basic = 'example/basic_app/'
        vm = {'test-linux-coverage'}
        macos_vm = vm | {'macos-native'}
        host_vm = macos_vm | {'windows-native'}
        chrome_vm = vm | {'test-web'}
        readers = {
            'test/unit/core/engine/engine_lifecycle_contract_test.dart': {
                basic + 'bin/llamadart_engine_lifecycle_example.dart': chrome_vm,
            },
            'test/unit/tooling/image_warmup_comparison_test.dart': {
                basic + 'test/fixtures/image_warmup_comparison.dart': chrome_vm,
            },
            'test/unit/tooling/macos_mic_asr_test.dart': {
                basic + 'bin/src/live_asr_pcm.dart': vm,
                basic + 'bin/src/macos_mic_asr.dart': vm,
            },
            'test/unit/tooling/run_local_e2e_test.dart': {
                basic + 'test/image_generation_smoke.yaml': host_vm,
            },
            'test/unit/tooling/sd_original_mode_public_test.dart': {
                basic + 'test/fixtures/image_original_container_model.dart': host_vm,
            },
            # sd_original_mode_test.dart runs this suite and skips on Windows.
            'packages/llamadart_validation/native/sd_original_mode/test_native.py': {
                basic + 'test/fixtures/image_container_native_reference.cpp': macos_vm,
            },
            'tool/release/check_core_archive.dart': {
                basic + 'pubspec.yaml': {'analyze'},
                basic + 'bin/llamadart_litert_embedding_example.dart': {'analyze'},
            },
            'test/unit/tooling/pubignore_test.dart': dict.fromkeys((
                basic + 'README.md',
                basic + 'pubspec.yaml',
                basic + 'bin/llamadart_litert_embedding_example.dart',
                'example/llamadart_server/lib/src/features/openai_api/presentation/docs/docs.dart',
            ), {'markdown-tests'}),
        }
        non_readers = {
            # The archive validator test stages synthetic Basic App files.
            'test/unit/tooling/core_archive_test.dart': {
                basic + 'pubspec.yaml',
                basic + 'bin/llamadart_litert_embedding_example.dart',
            },
            # The preparation test opens a synthetic workspace.
            'test/unit/tooling/prepare_workspace_test.dart': {
                'example/llamadart_server/pubspec.yaml',
            },
            # A comment points to the local E2E suite.
            'test/unit/backends/stable_diffusion/stable_diffusion_image_worker_test.dart': {
                basic + 'test/image_generation_e2e_test.dart',
            },
            # Operator steps are tested as rendered commands and help text.
            'tool/testing/run_local_e2e.dart': {
                basic + 'test/image_exit_teardown_e2e_test.dart',
            },
        }
        changes_readers = {
            'test/ci/test_deploy_guard.py',
            'test/ci/test_select_jobs.py', 'tool/ci/select_jobs.py',
        }
        references = set(example_file_references())
        for reader, path in sorted(references):
            if path in non_readers.get(reader, ()):
                continue
            required = {'changes'} if reader in changes_readers else readers.get(reader, {}).get(path)
            for pull_request in (True, False):
                with self.subTest(reader=reader, path=path, pull_request=pull_request):
                    self.assertIsNotNone(required, f'Classify the reader {reader} of {path}')
                    plan = ci.select([path], pull_request=pull_request)
                    enabled = {'changes'} | {job for job, value in plan['jobs'].items() if value}
                    enabled.update(job for job in ('macos-native', 'windows-native') if plan[job])
                    if 'test-linux-coverage' in enabled:
                        enabled.add('markdown-tests')  # Linux VM includes the Markdown inventory.
                    self.assertFalse(
                        required - enabled,
                        f'{reader} reads {path}; missing {sorted(required - enabled)}',
                    )
        for reader, paths in readers.items():
            for path in paths:
                self.assertIn((reader, path), references, f'Stale reader mapping: {reader} → {path}')

    def test_example_rules_union_with_docs_other_examples_and_full_fallback(self):
        cases = (
            ('example/basic_app/bin/llamadart_engine_lifecycle_example.dart',
             'example/basic_app/test/fixtures/image_original_container_model.dart',
             {'analyze', 'example-packages', 'test-linux-coverage', 'test-web', 'test-other-os'}),
            ('example/laya_tetris/lib/main.dart', 'example/laya_command_bar/README.md',
             {'analyze', 'example-packages', 'docs-check', 'markdown-tests'}),
            ('example/training_notebook/lora_training.ipynb', 'example/llamadart_cli/pubspec.yaml',
             {'analyze', 'example-packages', 'markdown-tests'}),
        )
        for pull_request in (True, False):
            for left, right, jobs in cases:
                with self.subTest(left=left, right=right, pull_request=pull_request):
                    plan = ci.select([left, right], pull_request=pull_request)
                    host = 'test-other-os' in jobs
                    self.assert_narrow_plan(plan, jobs, macos=host, windows=host)
                    self.assertEqual(plan, ci.select([right, left], pull_request=pull_request))
                    for full in ('example/new_example/README.md', 'example/basic_app/.gitignore'):
                        expected = ci.select([full], pull_request=pull_request)
                        self.assertTrue(expected['reasons'])
                        self.assertEqual(
                            ci.select([left, full, right], pull_request=pull_request), expected,
                        )
                        self.assertEqual(
                            ci.select([right, full, left], pull_request=pull_request), expected,
                        )

    def test_tracked_directory_boundaries_are_explicitly_classified(self):
        root_files = {
            False: {'.dockerignore', '.pubignore', 'AGENTS.md', 'CHANGELOG.md',
                    'CONTRIBUTING.md', 'LICENSE', 'MIGRATION.md', 'README.md',
                    'codecov.yml', 'dartdoc_options.yaml'},
            True: {'.flutter-version', '.gitattributes', '.gitignore', 'analysis_options.yaml',
                   'dart_test.yaml', 'ffigen.yaml', 'ffigen_litert_lm_embedding.yaml',
                   'ffigen_stable_diffusion.yaml', 'pubspec.yaml'},
        }
        directories = {
            '': {
                False: {'doc', 'docker', 'screenshots', 'skills', 'test', 'website'},
                True: {'.github', 'bin', 'example', 'hook', 'lib', 'packages', 'scripts', 'tool'},
            },
            'example/': {
                False: {'basic_app', 'chat_app', 'dartpad_gguf', 'laya_command_bar',
                        'laya_tetris', 'llamadart_cli', 'llamadart_server',
                        'training_notebook', 'tui_coding_agent'},
                True: set(),
            },
            'tool/': {
                False: {'docs'},
                True: {'ci', 'git', 'litert_lm_templates', 'native', 'release', 'testing'},
            },
        }
        paths = tracked_paths()
        self.assertEqual(
            {path for path in paths if '/' not in path}, root_files[False] | root_files[True],
            'Classify new root files before narrowing their CI coverage.',
        )
        for prefix, groups in directories.items():
            descendants = [path[len(prefix):] for path in paths if path.startswith(prefix)]
            actual = {path.split('/', 1)[0] for path in descendants if '/' in path}
            self.assertEqual(
                actual, groups[False] | groups[True],
                f'Classify new directories under {prefix or "the root"} before narrowing CI.',
            )
        for full, files in root_files.items():
            probes = files | {
                prefix + directory + '/ci_selection_probe'
                for prefix, groups in directories.items() for directory in groups[full]
            }
            for probe in sorted(probes):
                for pull_request in (True, False):
                    with self.subTest(path=probe, pull_request=pull_request):
                        plan = ci.select([probe], pull_request=pull_request)
                        self.assertEqual(bool(plan['reasons']), full)

    def test_genkit_gateway_runs_package_snippet_compilation_with_docs(self):
        plan = ci.select(['website/docs/integrations/genkit.md'])
        self.assertEqual({j for j, v in plan['jobs'].items() if v},
                         {'docs-check', 'docs-versions', 'markdown-tests',
                          'genkit'})
        self.assertEqual(plan['companions'], [])
        self.assertEqual(plan['apps'], [])

    def test_genkit_package_changes_run_root_readers_and_the_adapter(self):
        for path in ('lib/genkit_llamadart.dart', 'README.md', 'pubspec.yaml',
                     '.github/check_docs.py', 'test/contract_test.dart'):
            plan = ci.select(['packages/genkit_llamadart/' + path])
            self.assertEqual({j for j, v in plan['jobs'].items() if v},
                             {'genkit', 'test-linux-coverage'})
            self.assertEqual(plan['companions'], [])
            self.assertEqual(plan['apps'], [])
            self.assertEqual(plan['desktops'], [])
        for paths in (['lib/llamadart.dart'], ['pubspec.yaml'], ['hook/build.dart'],
                      ['.github/workflows/ci.yml'], [],
                      ['packages/genkit_llamadart/lib/a.dart', 'lib/llamadart.dart']):
            plan = ci.select(paths)
            self.assertTrue(plan['jobs']['genkit'])

    def test_studio_packages_run_together_without_selecting_root_or_bundles(self):
        for package in ('llamadart_studio', 'llamadart_studio_core'):
            for suffix in ('lib/main.dart', 'pubspec.yaml', 'test/chat_test.dart',
                           'README.md'):
                plan = ci.select(['packages/' + package + '/' + suffix])
                expected = {'studio', 'markdown-tests'}
                self.assertEqual({j for j, v in plan['jobs'].items() if v}, expected)
                self.assertEqual(plan['companions'], [])
                self.assertEqual(plan['apps'], [])
                self.assertEqual(plan['desktops'], [])

    def test_studio_native_regressions_require_the_standalone_macos_job(self):
        plan = ci.select(['packages/llamadart_studio/lib/main.dart'], pull_request=True)
        expected = ci.expected_jobs(plan)
        self.assertTrue(expected['studio-macos'])
        self.assertFalse(expected['companion-packages'])
        needs = {'changes': {'result': 'success'}}
        needs.update({job: {'result': 'success' if selected else 'skipped'}
                      for job, selected in expected.items()})
        self.assertEqual(ci.aggregate(plan, needs), [])
        for result in ('skipped', 'cancelled', 'failure'):
            needs['studio-macos']['result'] = result
            self.assertEqual(ci.aggregate(plan, needs),
                             [f'studio-macos: selected=True, result={result}'])

    def test_full_host_matrix_rejects_incomplete_shards_and_cancelled_jobs(self):
        plan = ci.select(['.github/workflows/ci.yml'], pull_request=True)
        host_rows = plan['test-other-os-matrix']
        self.assertEqual([(row['os'], row['lane'], row['shard'], row['shards'])
                          for row in host_rows], [
            ('macos-latest', 'macos', 1, 2),
            ('macos-latest', 'macos', 2, 2),
            ('windows-latest', 'windows-tooling', 1, 1),
            ('windows-latest', 'windows-runtime', 1, 1),
        ])
        needs = successful_needs(plan)
        self.assertEqual(ci.aggregate(plan, needs), [])
        for row in host_rows:
            with self.subTest(row=row), self.assertRaisesRegex(ValueError, 'Other-OS matrix'):
                ci.aggregate({**plan, 'test-other-os-matrix': [r for r in host_rows if r != row]},
                             needs)
        needs['test-other-os']['result'] = 'cancelled'
        self.assertEqual(ci.aggregate(plan, needs),
                         ['test-other-os: selected=True, result=cancelled'])
        del needs['test-other-os']
        self.assertIn('test-other-os: selected=True, result=None', ci.aggregate(plan, needs))

    def test_ci_passes_the_root_sdk_pin_directly(self):
        root_pin = (ROOT / '.flutter-version').read_text().strip()
        workflows = ROOT / '.github/workflows'
        pins = [
            (path.relative_to(ROOT), line, version)
            for pattern in ('*.yml', '*.yaml')
            for path in sorted(workflows.glob(pattern))
            for line, version in root_flutter_versions(
                path.name, path.read_text(encoding='utf-8'))
        ]
        self.assertTrue(any(path.name == 'ci.yml' for path, _, _ in pins),
                        'No explicit root Flutter pins found in ci.yml')
        self.assertTrue(any(path.name == 'publish_companion_pubdev.yml'
                            for path, _, _ in pins),
                        'No explicit root Flutter pin found in publish_companion_pubdev.yml')
        for path, line, version in pins:
            with self.subTest(workflow=path.as_posix(), line=line):
                self.assertEqual(version, root_pin)

    def test_root_flutter_versions_include_each_input_and_skip_studio_jobs(self):
        workflow = """jobs:
  studio:
    steps:
      - with:
          flutter-version: 3.50.0
  root:
    steps:
      - with:
          flutter-version: 3.47.1
      - with:
          flutter-version: '3.47.0' # stale
      - with:
          "flutter-version": "3.47.1"
  studio-macos:
    steps:
      - with:
          flutter-version: 3.50.0
"""
        root_inputs = [(9, '3.47.1'), (11, '3.47.0'), (13, '3.47.1')]
        self.assertEqual(list(root_flutter_versions('ci.yml', workflow)), root_inputs)
        self.assertEqual(list(root_flutter_versions('main_macos.yml', workflow)),
                         [(5, '3.50.0'), *root_inputs])
        self.assertEqual(list(root_flutter_versions('other.yaml', workflow)),
                         [(5, '3.50.0'), *root_inputs, (17, '3.50.0')])

    def test_root_flutter_versions_include_the_companion_setup_version(self):
        workflow = """jobs:
  publish-companion:
    steps:
      - uses: flutter-actions/setup-flutter@sha
        if: steps.publish.outputs.should_publish == 'true'
        with:
          version: '3.47.0' # stale
      - uses: other/action@sha
        with:
          version: 2.0.0
"""
        self.assertEqual(list(root_flutter_versions('publish_companion_pubdev.yml', workflow)),
                         [(7, '3.47.0')])

    def test_studio_web_changes_run_the_shared_bridge_pin_gate(self):
        plan = ci.select(['packages/llamadart_studio/web/index.html'])
        self.assertTrue(plan['jobs']['studio'])
        self.assertTrue(plan['jobs']['docs-versions'])

    def test_studio_runs_for_runtime_companions_shared_changes_and_fallback(self):
        for paths in (['lib/llamadart.dart'], ['pubspec.yaml'], ['hook/build.dart'],
                      ['.github/workflows/ci.yml'], [],
                      ['packages/llamadart_llama_cpp_flutter/lib/runtime.dart']):
            self.assertTrue(ci.select(paths)['jobs']['studio'], paths)

    def test_root_test_fixtures_studio_reads_run_the_studio_lanes(self):
        for path in ('test/fixtures/templates/Qwen3_5-0_8B.jinja',
                     'test/support/qwen35_tool_result_fixture.dart'):
            for pull_request in (True, False):
                plan = ci.select([path], pull_request=pull_request)
                self.assertTrue(plan['jobs']['studio'], path)
                self.assertTrue(ci.expected_jobs(plan)['studio-macos'], path)

    def test_model_store_package_changes_run_root_readers_and_package_tests(self):
        for path in ('lib/llamadart_model_store.dart', 'README.md', 'pubspec.yaml',
                     'test/model_store_test.dart'):
            plan = ci.select(['packages/llamadart_model_store/' + path])
            self.assertEqual({j for j, v in plan['jobs'].items() if v},
                             {'model-store', 'test-linux-coverage'})
            self.assertEqual(plan['companions'], [])
            self.assertEqual(plan['apps'], [])
            self.assertEqual(plan['desktops'], [])
        plan = ci.select(['website/docs/guides/model-store.md'])
        self.assertEqual({j for j, v in plan['jobs'].items() if v},
                         {'docs-check', 'docs-versions', 'markdown-tests',
                          'model-store'})
        for paths in (['lib/llamadart.dart'], ['pubspec.yaml'],
                      ['.github/workflows/ci.yml'], []):
            self.assertTrue(ci.select(paths)['jobs']['model-store'], paths)

    def test_shared_runtime_and_unknown_select_full(self):
        for path in ('lib/src/core/engine.dart', 'hook/build.dart', 'pubspec.yaml',
                     'pubspec.lock', '.flutter-version', 'dart_test.yaml',
                     'scripts/new-build.sh', 'new/unknown.file', '.github/actions/local/action.yml'):
            with self.subTest(path=path):
                plan = ci.select([path])
                self.assertTrue(plan['jobs']['test-linux-coverage'])
                self.assertTrue(plan['jobs']['test-web'])
                self.assertTrue(plan['jobs']['test-other-os'])
                self.assertTrue(plan['jobs']['native-prompt-reuse-parity'])
                self.assertEqual(plan['desktops'], list(ci.DESKTOPS))
                self.assertEqual(plan['apps'], list(ci.APPS))

    def test_unknown_example_keeps_the_full_runtime_plan(self):
        for path in ('example/foo/lib/main.dart', 'example/foo/README.md',
                     'example/laya_tetris_extra/lib/main.dart'):
            for pull_request in (True, False):
                with self.subTest(path=path, pull_request=pull_request):
                    expected = ci.select(['lib/llamadart.dart'], pull_request=pull_request)
                    expected['reasons'] = ['shared/runtime or example path: ' + path]
                    self.assertEqual(ci.select([path], pull_request=pull_request), expected)

    def test_companions_name_every_checked_out_flutter_apple_companion(self):
        checked_out = sorted(
            path.parents[2].name
            for path in (ROOT / 'packages').glob('*/darwin/*/Package.swift')
            if path.parent.name == path.parents[2].name
        )
        self.assertIn('llamadart_stable_diffusion_flutter', checked_out)
        self.assertEqual(sorted(ci.COMPANIONS), checked_out)

    def test_companion_keeps_real_consumers_and_only_affected_package(self):
        for name in ci.COMPANIONS:
            plan = ci.select(['packages/' + name + '/darwin/Package.swift'])
            self.assertEqual(plan['companions'], ['packages/' + name])
            for job in ('analyze', 'companion-packages', 'test-linux-coverage',
                        'test-other-os', 'web-chat-contract'):
                self.assertTrue(plan['jobs'][job], job)
            self.assertFalse(plan['jobs']['test-web'])
            self.assertEqual(plan['apps'], list(ci.APPS))
            self.assertEqual(plan['desktops'], [])

    def test_validation_profiles_tests_keep_contracts_without_compilation(self):
        for path in ('test/validation_test.dart', 'assets/profiles/chat-gguf-cpu.json',
                     'schemas/profile.schema.json'):
            plan = ci.select(['packages/llamadart_validation/' + path])
            for job in ('analyze', 'validation-harness', 'test-linux-coverage'):
                self.assertTrue(plan['jobs'][job])
            # Web Chat runs the Flutter consumer tests when it is selected.
            self.assertNotEqual(plan['jobs']['validation-integration'],
                                plan['jobs']['web-chat-contract'])
            self.assertEqual(plan['apps'], [])
            self.assertEqual(plan['desktops'], [])

    def test_validation_files_the_chat_app_builds_from_select_web_chat(self):
        for path in ('lib/src/runner.dart', 'pubspec.yaml', 'assets/profiles/chat-gguf-cpu.json',
                     'assets/decision/laya_0_3_5_reference.json',
                     'assets/embeddings/v1/reference.json'):
            with self.subTest(path=path):
                self.assertTrue(ci.select(['packages/llamadart_validation/' + path])
                                ['jobs']['web-chat-contract'])
        for path in ('test/validation_test.dart', 'schemas/profile.schema.json',
                     'assets/capability_coverage.json', 'assets/speech/tone.wav'):
            with self.subTest(path=path):
                self.assertFalse(ci.select(['packages/llamadart_validation/' + path])
                                 ['jobs']['web-chat-contract'])

    def test_bundled_validation_assets_match_the_package_flutter_assets(self):
        lines = (ROOT / 'packages/llamadart_validation/pubspec.yaml').read_text().splitlines()
        start = lines.index('  assets:', lines.index('flutter:'))
        declared = []
        for line in lines[start + 1:]:
            if not line.startswith('    - '):
                break
            declared.append('packages/llamadart_validation/' + line[len('    - '):])
        self.assertEqual(sorted(declared), sorted(ci.VALIDATION_BUNDLED_ASSETS))

    def test_validation_implementation_and_deps_build_consumers(self):
        for path in ('lib/src/runner.dart', 'bin/run.dart', 'pubspec.yaml'):
            plan = ci.select(['packages/llamadart_validation/' + path])
            self.assertTrue(plan['jobs']['test-linux-coverage'])
            self.assertTrue(plan['jobs']['web-chat-contract'])
            self.assertFalse(plan['jobs']['validation-integration'])
            self.assertEqual(plan['apps'], list(ci.APPS))
            self.assertEqual(plan['desktops'], list(ci.DESKTOPS))

    def test_mixed_changes_keep_flutter_consumer_when_only_root_tests_are_substituted(self):
        validation = 'packages/llamadart_validation/test/validation_test.dart'
        mixed = ci.select([validation, 'test/unit/tooling/validation_remote_test.dart'])
        self.assertTrue(mixed['jobs']['test-linux-coverage'])
        self.assertFalse(mixed['jobs']['web-chat-contract'])
        self.assertTrue(mixed['jobs']['validation-integration'])
        full = ci.select([validation, 'lib/llamadart.dart'])
        self.assertTrue(full['jobs']['test-linux-coverage'])
        self.assertTrue(full['jobs']['web-chat-contract'])
        self.assertFalse(full['jobs']['validation-integration'])

    def test_platform_targets(self):
        for directory, target in [('android', 'android'), ('ios', 'ios-inputs'), ('web', 'web')]:
            plan = ci.select([f'example/chat_app/{directory}/config'])
            self.assertEqual(plan['apps'], [target])
            self.assertEqual(plan['desktops'], [])
        plan = ci.select(['example/chat_app/lib/validation/controller.dart'])
        self.assertEqual(plan['apps'], list(ci.APPS))
        self.assertFalse(plan['jobs']['validation-integration'])

    def test_chat_app_and_validation_trees_run_the_root_linux_tests(self):
        # Root suites import, copy or read each of these.
        for path in ('example/chat_app/integration_test/support/micro_batch_sweep_support.dart',
                     'example/chat_app/lib/models/downloadable_model.dart',
                     'example/chat_app/lib/validation/controller.dart',
                     'example/chat_app/test_vm/evidence_png_fixture.dart',
                     'example/chat_app/test/unit_test.dart',
                     'example/chat_app/pubspec.lock',
                     'example/chat_app/web/index.html',
                     'example/chat_app/android/app/src/main/AndroidManifest.xml',
                     'packages/llamadart_validation/lib/src/case_catalog.dart',
                     'packages/llamadart_validation/bin/run.dart',
                     'packages/llamadart_validation/assets/image_profiles/image-sdxs-cpu.json',
                     'packages/llamadart_validation/test/validation_test.dart',
                     'tool/testing/validation/process.dart', 'tool/testing/validation.dart'):
            for pull_request in (True, False):
                with self.subTest(path=path, pull_request=pull_request):
                    jobs = ci.select([path], pull_request=pull_request)['jobs']
                    self.assertTrue(jobs['test-linux-coverage'])
                    self.assertFalse(jobs['markdown-tests'])
                    self.assertFalse(jobs['test-web'])
                    self.assertFalse(jobs['test-other-os'])
        for path in ('example/chat_app/macos/Runner/Configs/AppInfo.xcconfig',
                     'example/chat_app/ios/Runner.xcodeproj/project.pbxproj'):
            for pull_request in (True, False):
                with self.subTest(path=path, pull_request=pull_request):
                    plan = ci.select([path], pull_request=pull_request)
                    self.assertTrue(plan['jobs']['test-linux-coverage'])
                    self.assertFalse(plan['jobs']['markdown-tests'])
                    self.assertFalse(plan['jobs']['test-web'])
                    self.assertTrue(plan['jobs']['test-other-os'])
                    self.assertTrue(plan['macos-native'])
                    self.assertFalse(plan['windows-native'])
                    self.assertTrue(plan['apple-cache'])

    def test_every_file_a_root_suite_imports_runs_the_root_linux_tests(self):
        imported = root_suite_imports()
        for path in ('lib/llamadart.dart', 'tool/testing/validation/remote.dart',
                     'example/chat_app/lib/models/downloadable_model.dart',
                     'packages/llamadart_validation/lib/src/report.dart'):
            self.assertIn(path, imported)
        for path in sorted(imported):
            with self.subTest(path=path):
                self.assertTrue(ci.select([path])['jobs']['test-linux-coverage'])

    def test_root_tests_retain_all_os_inventories(self):
        for path in ('test/unit/tooling/windows_test.dart', 'test/test_helper.dart',
                     'test/fixtures/grammar.json'):
            plan = ci.select([path])
            for job in ('test-linux-coverage', 'test-web', 'test-other-os'):
                self.assertTrue(plan['jobs'][job])

    def test_pull_requests_build_deferred_targets_for_their_inputs_only(self):
        for paths in (['lib/llamadart.dart'], ['lib/src/core/engine.dart', 'README.md'],
                      ['.github/workflows/ci.yml'], ['new/unknown.file'],
                      ['lib/src/backends/webgpu/webgpu_backend.dart'],
                      ['skills/llamadart-web/SKILL.md'], ['MIGRATION.md'],
                      ['tool/testing/test_matrix.dart'],
                      ['example/basic_app/lib/main.dart'], ['example/chat_app/web/config'],
                      ['example/chat_app/test/unit_test.dart']):
            with self.subTest(paths=paths):
                after_merge = ci.select(paths)
                plan = ci.select(paths, pull_request=True)
                self.assertNotIn('macos-15', plan['desktops'])
                self.assertNotIn('windows-2022', plan['desktops'])
                self.assertNotIn('android', plan['apps'])
                self.assertEqual(plan['jobs'], after_merge['jobs'])
                self.assertEqual(
                    [d for d in after_merge['desktops'] if d not in ('macos-15', 'windows-2022')],
                    plan['desktops'])
                self.assertEqual(
                    [a for a in after_merge['apps'] if a != 'android'], plan['apps'])
        for path in ('hook/build.dart', 'lib/src/hook/native_release_pins.dart', 'pubspec.yaml',
                     'pubspec.lock', 'tool/testing/validation/bundle.dart',
                     'tool/testing/validation.dart', 'packages/llamadart_validation/bin/run.dart',
                     '.github/workflows/validation_bundles.yml', 'tool/ci/select_jobs.py'):
            with self.subTest(path=path):
                plan = ci.select([path], pull_request=True)
                self.assertIn('macos-15', plan['desktops'])
                self.assertIn('windows-2022', plan['desktops'])
                self.assertIn('android', plan['apps'])
        for path in ('.flutter-version',):
            with self.subTest(path=path):
                plan = ci.select([path], pull_request=True)
                self.assertIn('macos-15', plan['desktops'])
                self.assertIn('windows-2022', plan['desktops'])
                self.assertNotIn('android', plan['apps'])
        for path in ('example/chat_app/android/app/build.gradle', 'example/chat_app/lib/main.dart',
                     'example/chat_app/pubspec.yaml',
                     'packages/llamadart_llama_cpp_flutter/pubspec.yaml'):
            with self.subTest(path=path):
                plan = ci.select([path], pull_request=True)
                self.assertNotIn('macos-15', plan['desktops'])
                self.assertNotIn('windows-2022', plan['desktops'])
                self.assertIn('android', plan['apps'])
        # An unknown or unreadable inventory stays full.
        self.assertEqual(ci.select([], pull_request=True)['desktops'], list(ci.DESKTOPS))
        self.assertEqual(ci.select(['README.md'], force_full=True, pull_request=True)['apps'],
                         list(ci.APPS))

    def test_coverage_runs_after_merge_only(self):
        self.assertTrue(ci.select(['lib/llamadart.dart'])['coverage'])
        self.assertTrue(ci.select([], force_full=True)['coverage'])
        plan = ci.select(['lib/llamadart.dart'], pull_request=True)
        self.assertFalse(plan['coverage'])
        self.assertTrue(plan['jobs']['test-linux-coverage'])
        expected = ci.expected_jobs(plan)
        self.assertTrue(expected['test-linux-vm'])
        self.assertFalse(expected['test-linux-coverage'])

    def test_workflows_select_real_artifact_roundtrip(self):
        workflow_paths = (
            '.github/workflows/ci.yml',
            '.github/workflows/validation_bundles.yml',
            '.github/actions/prepare-llama-cpp-templates/action.yml',
        )
        selector_paths = (
            'tool/ci/check_genkit_package_score.dart',
            'tool/ci/select_jobs.py',
            'test/ci/test_select_jobs.py',
            'tool/ci/test_shard_weights.json',
        )
        for pull_request in (True, False):
            for path in workflow_paths + selector_paths:
                with self.subTest(path=path, pull_request=pull_request):
                    plan = ci.select([path], pull_request=pull_request)
                    self.assertEqual(plan['reasons'], ['workflow or selector change'])
                    self.assertEqual(plan['jobs']['artifact-contract'], path in workflow_paths)
                    if path == 'tool/ci/check_genkit_package_score.dart':
                        self.assertTrue(plan['jobs']['genkit'])
                        self.assertTrue(plan['jobs']['test-linux-coverage'])
            self.assertFalse(
                ci.select(['lib/llamadart.dart'], pull_request=pull_request)
                ['jobs']['artifact-contract'],
            )

    def test_workflow_artifact_selection_survives_later_shared_paths(self):
        for paths in (
            ['.github/workflows/ci.yml', 'tool/testing/test_matrix.dart'],
            ['tool/testing/test_matrix.dart', '.github/workflows/ci.yml'],
            ['.github/workflows/ci.yml', 'lib/llamadart.dart', 'README.md'],
            ['tool/ci/select_jobs.py', '.github/workflows/ci.yml'],
            ['.github/workflows/ci.yml', 'test/ci/test_select_jobs.py'],
        ):
            with self.subTest(paths=paths):
                self.assertTrue(ci.select(paths)['jobs']['artifact-contract'])

    def test_selection_is_independent_of_changed_path_order(self):
        paths = [
            'README.md', 'lib/llamadart.dart', '.github/workflows/ci.yml',
            'tool/testing/test_matrix.dart', 'new/unknown',
            'packages/llamadart_llama_cpp_flutter/lib/plugin.dart',
            'packages/llamadart_validation/lib/src/runner.dart',
            'packages/llamadart_validation/assets/profiles/chat-gguf-cpu.json',
            'test/unit/tooling/validation_remote_test.dart',
            'example/chat_app/android/config', 'example/chat_app/web/config',
            'example/dartpad_gguf/lib/main.dart',
            'skills/llamadart-web/SKILL.md', 'MIGRATION.md', '.github/CODEOWNERS',
            '.github/pull_request_template.md', '.github/dependabot.yml', '.gitignore',
            '.pubignore', '.dockerignore', 'codecov.yml', 'dartdoc_options.yaml',
            'docker/Dockerfile', '.gitattributes',
        ]
        for left in paths:
            for right in paths:
                forward, reverse = ci.select([left, right]), ci.select([right, left])
                for key in ('jobs', 'companions', 'desktops', 'apps',
                            'studio-macos', 'macos-native', 'windows-native',
                            'macos-validation-memory', 'apple-cache',
                            'test-other-os-matrix'):
                    self.assertEqual(forward[key], reverse[key], (left, right, key))

    def test_rename_delete_and_union(self):
        paths = ci.inventory(b'R100\0lib/old.dart\0doc/new.md\0D\0hook/build.dart\0')
        self.assertEqual(paths, ['lib/old.dart', 'doc/new.md', 'hook/build.dart'])
        plan = ci.select(paths)
        self.assertTrue(plan['jobs']['test-other-os'])
        plan = ci.select(ci.inventory(b'D\0example/chat_app/android/build.gradle\0'))
        self.assertEqual(plan['apps'], ['android'])
        plan = ci.select(['example/chat_app/android/a', 'example/chat_app/ios/b'])
        self.assertEqual(plan['apps'], ['android', 'ios-inputs'])

    def test_inventory_rejects_truncation_unsafe_paths_and_invalid_encoding(self):
        for raw in (b'M\0no-terminator', b'R100\0only-one\0', b'M\0../x\0',
                    b'M\0/x\0', b'?\0x\0', b'M\0\xff\0'):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                ci.inventory(raw)
        self.assertEqual(ci.inventory(b'M\0path with spaces\nand newline\0'),
                         ['path with spaces\nand newline'])

    def test_manual_or_missing_inventory_is_full(self):
        for plan in (ci.select([]), ci.select(['README.md'], force_full=True)):
            self.assertEqual(plan['desktops'], list(ci.DESKTOPS))
            self.assertTrue(plan['jobs']['artifact-contract'])

    def test_real_git_inventory_for_pr_push_rename_and_delete(self):
        with tempfile.TemporaryDirectory() as scratch:
            def git(*args):
                return subprocess.check_output(['git', '-C', scratch, *args], text=True).strip()
            git('init', '-q')
            git('config', 'user.email', 'test@example.invalid')
            git('config', 'user.name', 'CI test')
            file = Path(scratch) / 'runtime.dart'
            file.write_text('same bytes')
            git('add', '.')
            git('commit', '-qm', 'base')
            base = git('rev-parse', 'HEAD')
            (Path(scratch) / 'doc').mkdir()
            git('mv', 'runtime.dart', 'doc/renamed.md')
            git('commit', '-qm', 'rename')
            head = git('rev-parse', 'HEAD')
            previous = os.getcwd()
            try:
                os.chdir(scratch)
                for event, payload in (
                    ('push', {'before': base, 'after': head}),
                    ('pull_request', {'pull_request': {'base': {'sha': base}, 'head': {'sha': head}}}),
                ):
                    self.assertEqual(ci.event_paths(event, payload), ['runtime.dart', 'doc/renamed.md'])
                git('rm', 'doc/renamed.md')
                git('commit', '-qm', 'delete')
                self.assertEqual(ci.event_paths('push', {'before': head, 'after': git('rev-parse', 'HEAD')}),
                                 ['doc/renamed.md'])
            finally:
                os.chdir(previous)

    def test_cli_missing_revision_falls_back_full(self):
        with tempfile.TemporaryDirectory() as scratch:
            event = Path(scratch) / 'event.json'
            event.write_text(json.dumps({'before': '0' * 40, 'after': '1' * 40}))
            output = Path(scratch) / 'output'
            env = dict(os.environ, GITHUB_EVENT_NAME='push', GITHUB_EVENT_PATH=str(event), GITHUB_OUTPUT=str(output))
            result = subprocess.run([sys.executable, str(ROOT / 'tool/ci/select_jobs.py'), 'select'],
                                    env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            plan = json.loads(result.stdout)
            self.assertTrue(plan['jobs']['test-other-os'])
            self.assertIn('desktops-enabled=true', output.read_text())
            self.assertIn('coverage=true', output.read_text())

    def test_cli_pull_request_skips_coverage_even_when_it_falls_back_full(self):
        with tempfile.TemporaryDirectory() as scratch:
            event = Path(scratch) / 'event.json'
            event.write_text(json.dumps({'pull_request': {'base': {'sha': '0' * 40},
                                                          'head': {'sha': '1' * 40}}}))
            output = Path(scratch) / 'output'
            env = dict(os.environ, GITHUB_EVENT_NAME='pull_request',
                       GITHUB_EVENT_PATH=str(event), GITHUB_OUTPUT=str(output))
            result = subprocess.run([sys.executable, str(ROOT / 'tool/ci/select_jobs.py'), 'select'],
                                    env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            plan = json.loads(result.stdout)
            self.assertTrue(plan['jobs']['test-linux-coverage'])
            self.assertFalse(plan['coverage'])
            self.assertTrue(plan['markdown-free'])
            self.assertEqual(plan['desktops'], list(ci.DESKTOPS))
            self.assertIn('coverage=false', output.read_text())

    def test_cli_manual_run_selects_every_job_that_gates_the_chat_app_deploy(self):
        with tempfile.TemporaryDirectory() as scratch:
            event = Path(scratch) / 'event.json'
            event.write_text(json.dumps({'ref': 'refs/heads/main', 'inputs': None}))
            output = Path(scratch) / 'output'
            env = dict(os.environ, GITHUB_EVENT_NAME='workflow_dispatch',
                       GITHUB_EVENT_PATH=str(event), GITHUB_OUTPUT=str(output))
            result = subprocess.run([sys.executable, str(ROOT / 'tool/ci/select_jobs.py'), 'select'],
                                    env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)['jobs'],
                             ci.select([], force_full=True)['jobs'])
            written = dict(line.split('=', 1) for line in output.read_text().splitlines())
            self.assertEqual(written['web-chat-contract'], 'true')
            for key in ('studio-macos', 'companion-job', 'macos-validation-memory', 'apple-cache',
                        'linux-package-checks', 'markdown-free'):
                with self.subTest(key=key):
                    self.assertEqual(written.get(key), 'true')
            self.assertEqual(written.get('validation-harness-windows'), 'false')
            self.assertEqual(json.loads(written['companions']),
                             ['packages/' + name for name in ci.COMPANIONS])
            self.assertEqual(json.loads(written['test-other-os-matrix']),
                             json.loads(result.stdout)['test-other-os-matrix'])


class AggregateTest(unittest.TestCase):
    def test_plan_requires_a_boolean_markdown_free_selection(self):
        plan = ci.select(['lib/llamadart.dart'])
        del plan['markdown-free']
        for invalid in (plan, {**plan, 'markdown-free': 'true'}):
            with self.assertRaisesRegex(ValueError, 'markdown-free selection must be boolean'):
                ci.validate_plan(invalid)

    def test_dartpad_core_result_requires_both_selected_example_guards(self):
        plan = ci.select(['example/dartpad_gguf/lib/main.dart'], pull_request=True)
        selected_jobs = {'changes', 'analyze', 'example-packages', 'markdown-tests'}
        needs = {job: {'result': 'success' if job in selected_jobs else 'skipped'}
                 for job in {'changes', *ci.expected_jobs(plan)}}
        self.assertEqual(ci.aggregate(plan, needs), [])
        for job in ('analyze', 'example-packages'):
            with self.subTest(job=job):
                needs[job]['result'] = 'skipped'
                self.assertEqual(ci.aggregate(plan, needs), [f'{job}: selected=True, result=skipped'])
                needs[job]['result'] = 'success'

    def test_dartpad_bundle_result_skips_builds_and_rejects_a_failed_selected_build(self):
        example = 'example/dartpad_gguf/lib/main.dart'
        needs = {'changes': {'result': 'success'}, 'desktop': {'result': 'skipped'},
                 'app': {'result': 'skipped'}}
        plan = ci.select([example], pull_request=True)
        self.assertEqual(ci.aggregate(plan, needs, bundle=True), [])

        mixed = ci.select([example, 'example/chat_app/web/index.html'], pull_request=True)
        needs['app']['result'] = 'failure'
        self.assertEqual(ci.aggregate(mixed, needs, bundle=True),
                         ['app: selected=True, result=failure'])

    def test_bundle_result_requires_a_selected_desktop_build(self):
        plan = ci.select(['hook/build.dart'], pull_request=True)
        needs = {'changes': {'result': 'success'}, 'desktop': {'result': 'success'},
                 'app': {'result': 'success'}}
        self.assertEqual(ci.aggregate(plan, needs, bundle=True), [])
        needs['desktop']['result'] = 'skipped'
        self.assertEqual(ci.aggregate(plan, needs, bundle=True),
                         ['desktop: selected=True, result=skipped'])

    def test_each_selected_job_must_succeed_and_each_unselected_job_must_skip(self):
        for bundle, pull_request in ((False, False), (True, False), (False, True), (True, True)):
            for paths in (['README.md'], ['lib/llamadart.dart'], ['example/chat_app/android/a'],
                          ['example/chat_app/ios/a']):
                plan = ci.select(paths, pull_request=pull_request)
                expected = ci.expected_jobs(plan, bundle)
                needs = successful_needs(plan, bundle)
                self.assertEqual(ci.aggregate(plan, needs, bundle), [])
                for job, selected in expected.items():
                    correct = needs[job]['result']
                    for result in ('failure', 'cancelled', 'skipped' if selected else 'success'):
                        needs[job]['result'] = result
                        self.assertTrue(ci.aggregate(plan, needs, bundle), (job, result))
                    needs[job]['result'] = correct
                needs['changes']['result'] = 'failure'
                self.assertTrue(ci.aggregate(plan, needs, bundle))

    def test_linux_vm_shards_share_the_coverage_selection(self):
        for paths, selected in ((['README.md'], False), (['example/chat_app/android/a'], True),
                                (['lib/llamadart.dart'], True)):
            plan = ci.select(paths)
            self.assertEqual(plan['jobs']['test-linux-coverage'], selected)
            self.assertEqual(ci.expected_jobs(plan)['test-linux-vm'], selected)
            self.assertNotIn('test-linux-vm', ci.expected_jobs(plan, bundle=True))
            needs = successful_needs(plan)
            del needs['test-linux-vm']
            self.assertTrue(ci.aggregate(plan, needs), paths)

    def test_markdown_free_job_selection_and_aggregate_results(self):
        job = 'markdown-free-tests'
        guard_inputs = (
            'tool/ci/markdown_test_suites.txt',
            'tool/ci/test_shards.dart',
            'test/unit/tooling/markdown_test_suites_test.dart',
            'test/unit/tooling/support/markdown_readers.dart',
            'test/unit/tooling/support/markdown_reader_exemptions.dart',
            'tool/ci/select_jobs.py',
            '.github/workflows/ci.yml',
        )
        for paths, pull_request, force_full, selected in (
            (['lib/llamadart.dart'], True, False, False),
            (['lib/llamadart.dart'], False, False, True),
            (['lib/llamadart.dart'], True, True, True),
            (['tool/ci/test_shard_weights.json'], True, False, False),
            (['tool/testing/llama_cpp_templates.ref'], True, False, False),
            (['README.md'], True, False, False),
            (['README.md'], False, False, False),
            ([], True, False, True),
            *(([path], True, False, True) for path in guard_inputs),
        ):
            with self.subTest(paths=paths, pull_request=pull_request, force_full=force_full):
                plan = ci.select(paths, pull_request=pull_request, force_full=force_full)
                self.assertIs(plan['markdown-free'], selected)
                needs = successful_needs(plan)
                needs[job]['result'] = 'success' if selected else 'skipped'
                self.assertEqual(ci.aggregate(plan, needs), [])
                self.assertIs(ci.expected_jobs(plan)[job], selected)
                wrong = 'skipped' if selected else 'success'
                needs[job]['result'] = wrong
                self.assertEqual(ci.aggregate(plan, needs),
                                 [f'{job}: selected={selected}, result={wrong}'])
                del needs[job]
                self.assertIn('aggregate dependency inventory differs from plan',
                              ci.aggregate(plan, needs))

    def test_companion_job_runs_for_every_check_it_hosts(self):
        # Each path selects one of the checks without the others being implied.
        cases = (
            (['packages/llamadart_litert_lm_flutter/lib/a.dart'], True),
            (['test/integration/apple_companion_flutter_cache_test.dart'], True),
            (['packages/llamadart_validation/test/process_memory_test.dart'], True),
            (['example/chat_app/lib/main.dart'], True),
            (['README.md'], False),
            (['packages/genkit_llamadart/lib/a.dart'], False),
            (['example/chat_app/test/unit_test.dart'], False),
        )
        for paths, selected in cases:
            with self.subTest(paths=paths):
                plan = ci.select(paths)
                self.assertEqual(ci.expected_jobs(plan)['companion-packages'], selected)
                needs = successful_needs(plan)
                self.assertEqual(ci.aggregate(plan, needs), [])
                needs['companion-packages']['result'] = 'failure' if selected else 'success'
                self.assertTrue(ci.aggregate(plan, needs))

    def test_windows_harness_leg_stands_alone_only_without_test_native(self):
        cases = (
            (['packages/llamadart_validation/test/process_memory_test.dart'], True),
            (['example/chat_app/lib/main.dart'], True),
            (['packages/llamadart_validation/lib/src/runner.dart'], True),
            (['lib/llamadart.dart'], False),
            (['packages/llamadart_validation/test/a.dart', 'test/unit/core/a_test.dart'], False),
        )
        for paths, standalone in cases:
            with self.subTest(paths=paths):
                plan = ci.select(paths)
                self.assertTrue(plan['jobs']['validation-harness'])
                self.assertIs(ci.expected_jobs(plan)['validation-harness'], standalone)
                self.assertTrue(ci.expected_jobs(plan)['linux-package-checks'])

    def test_each_linux_package_lane_on_its_own_requires_only_its_steps(self):
        for lane, steps in ci.LINUX_PACKAGE_STEPS.items():
            with self.subTest(lane=lane):
                plan = ci.select(['README.md'])
                plan['jobs'][lane] = True
                needs = successful_needs(plan)
                self.assertEqual(needs['linux-package-checks']['result'], 'success')
                self.assertEqual(needs['linux-package-checks']['outputs'],
                                 dict.fromkeys(steps, 'success'))
                self.assertEqual(ci.aggregate(plan, needs), [])

    def test_malformed_selection_cannot_turn_missing_work_into_success(self):
        for field, value in [('jobs', {}), ('desktops', ['unknown']), ('apps', ['web', 'web']),
                             ('companions', ['packages/llamadart_llama_cpp_flutter']),
                             ('coverage', 'false')]:
            plan = ci.select(['README.md'])
            plan[field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                ci.aggregate(plan, {'changes': {'result': 'success'}})
        plan = ci.select(['README.md'])
        plan['jobs']['analyze'] = 'false'
        with self.assertRaises(ValueError):
            ci.aggregate(plan, {})

    def test_missing_or_extra_dependency_is_not_success(self):
        plan = ci.select(['README.md'])
        self.assertTrue(ci.aggregate(plan, {'changes': {'result': 'success'}}))
        needs = {'changes': {'result': 'success'}}
        needs.update({j: {'result': 'success' if selected else 'skipped'}
                      for j, selected in ci.expected_jobs(plan).items()})
        self.assertEqual(ci.aggregate(plan, needs), [])
        needs['new-unaccounted-job'] = {'result': 'success'}
        self.assertTrue(ci.aggregate(plan, needs))


class MainMacosLaneTest(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        previous = Path.cwd()
        os.chdir(self.root)
        self.addCleanup(os.chdir, previous)
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.email', 'test@example.invalid')
        self.git('config', 'user.name', 'CI test')
        self.base = self.commit('baseline')

    def git(self, *args):
        return subprocess.check_output(['git', *args], text=True).strip()

    def commit(self, name):
        self.git('add', '.')
        self.git('commit', '-qm', name, '--allow-empty')
        return self.git('rev-parse', 'HEAD')

    def write(self, path):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(path)

    def select(self, *, macos=False, ref='refs/heads/main', event='push',
               base=None, runs=(), api_error=None):
        argv = ['select_jobs.py', 'select'] + (['--main-macos'] if macos else [])
        head = self.git('rev-parse', 'HEAD')
        payload = self.root / 'event.json'
        payload.write_text(json.dumps({'before': base or self.base, 'after': head}))
        output = self.root / 'github-output'
        stdout = io.StringIO()
        stderr = io.StringIO()
        env = {
            'GITHUB_EVENT_NAME': event, 'GITHUB_EVENT_PATH': str(payload),
            'GITHUB_SHA': head, 'GITHUB_REF': ref, 'GITHUB_OUTPUT': str(output),
            'GITHUB_REPOSITORY': 'leehack/llamadart', 'GITHUB_RUN_ID': '100',
            'GITHUB_TOKEN': 'fixture-token',
        }
        with (patch.dict(os.environ, env), patch.object(sys, 'argv', argv),
              patch.object(sys, 'stdout', stdout), patch.object(sys, 'stderr', stderr),
              patch('urllib.request.urlopen', side_effect=api_error,
                    return_value=io.StringIO(json.dumps({'workflow_runs': list(runs)}))) as api):
            self.assertEqual(ci.main(), 0, stderr.getvalue())
        if macos:
            api.assert_called_once()
            (request,), options = api.call_args
            self.assertEqual(
                request.full_url,
                'https://api.github.com/repos/leehack/llamadart/actions/workflows/main_macos.yml/runs'
                '?branch=main&status=success&per_page=2',
            )
            self.assertEqual(request.get_method(), 'GET')
            self.assertEqual(request.get_header('Authorization'), 'Bearer fixture-token')
            self.assertNotIn('Authorization', request.headers)
            self.assertEqual(options, {'timeout': 10})
        else:
            api.assert_not_called()
        return json.loads(stdout.getvalue())

    def run_at(self, sha, **overrides):
        return {'id': 99, 'head_branch': 'main', 'head_sha': sha,
                'status': 'completed', 'conclusion': 'success', **overrides}

    def test_main_push_keeps_non_mac_checks_and_aggregates_expect_no_mac(self):
        self.write('hook/build.dart')
        self.commit('runtime input')
        self.write('README.md')
        self.commit('older runtime selection belongs in the Mac lane')
        main = self.select()
        self.assertIn('markdown-free=true', (self.root / 'github-output').read_text().splitlines())
        release = self.select(ref='refs/heads/release/0.21.x')
        self.assertEqual(main['test-other-os-matrix'], list(ci.WINDOWS_SHARDS))
        self.assertEqual(main['desktops'], ['ubuntu-24.04', 'windows-2022'])
        self.assertEqual(main['apps'], list(ci.APPS))
        self.assertTrue(main['coverage'])
        self.assertTrue(main['markdown-free'])
        self.assertTrue(main['jobs']['web-chat-contract'])
        self.assertTrue(main['jobs']['studio'])
        self.assertFalse(ci.companion_job_selected(main))
        self.assertFalse(main['studio-macos'])
        self.assertTrue(release['macos-native'])
        self.assertEqual(release['desktops'], list(ci.DESKTOPS))
        self.assertEqual(release['apps'], list(ci.APPS))
        self.assertTrue(ci.companion_job_selected(release))
        for bundle in (False, True):
            needs = successful_needs(main, bundle=bundle)
            self.assertEqual(ci.aggregate(main, needs, bundle=bundle), [])
            if not bundle:
                self.assertEqual(needs['companion-packages']['result'], 'skipped')
                self.assertEqual(needs['studio-macos']['result'], 'skipped')
                needs['markdown-free-tests']['result'] = 'failure'
                self.assertEqual(ci.aggregate(main, needs),
                                 ['markdown-free-tests: selected=True, result=failure'])

    def test_cumulative_macos_selection_replays_both_pushes_through_a_merge(self):
        path = 'packages/llamadart_studio/lib/transient.dart'
        self.git('checkout', '-qb', 'studio-change')
        self.write(path)
        self.commit('add Studio input on topic')
        self.git('checkout', '-q', 'main')
        self.git('merge', '-q', '--no-ff', 'studio-change')
        first_push = self.git('rev-parse', 'HEAD')
        self.git('rm', path)
        self.write('README.md')
        second_push = self.commit('remove Studio input and change docs')
        runs = [self.run_at(self.base)]
        plan = self.select(macos=True, base=first_push, runs=runs)
        self.assertEqual(ci.event_paths('push', {'before': self.base, 'after': second_push}),
                         ['README.md'])
        self.assertTrue(plan['studio-macos'])
        self.assertEqual(plan['desktops'], [])
        self.assertFalse(any(plan['jobs'].values()))
        for event in ('schedule', 'workflow_dispatch'):
            self.assertTrue(self.select(macos=True, event=event, runs=runs)['studio-macos'])

    def test_cumulative_macos_fallback_for_missing_or_unusable_success(self):
        self.git('checkout', '-qb', 'side')
        self.write('README.md')
        side = self.commit('merge parent outside main history')
        self.git('checkout', '-q', 'main')
        self.git('merge', '-q', '--no-ff', 'side')
        cases = (
            ([], None),
            ([], OSError('network unavailable')),
            ([self.run_at(self.base, head_branch='side')], None),
            ([self.run_at(self.base, conclusion='cancelled')], None),
            ([self.run_at(self.base, id=100)], None),
            ([self.run_at('not a SHA')], None),
            ([self.run_at('1' * 40)], None),
            ([self.run_at(side)], None),
        )
        for runs, api_error in cases:
            with self.subTest(runs=runs, api_error=api_error):
                plan = self.select(macos=True, runs=runs, api_error=api_error)
                self.assertEqual(plan['test-other-os-matrix'], list(ci.MACOS_SHARDS))
                self.assertEqual(plan['desktops'], ['macos-15'])
                self.assertTrue(plan['studio-macos'])
                self.assertTrue(plan['apple-cache'])
                self.assertTrue(plan['macos-validation-memory'])
                self.assertEqual(len(plan['companions']), len(ci.COMPANIONS))
                self.assertEqual(plan['apps'], [])
                self.assertFalse(plan['coverage'])
                self.assertFalse(plan['markdown-free'])

    def test_successful_same_head_needs_no_repeat_macos_jobs(self):
        previous = self.run_at(self.base)
        current = self.run_at(self.base, id=100)
        plan = self.select(macos=True, runs=[current, previous])
        self.assertFalse(plan['studio-macos'])
        self.assertFalse(ci.companion_job_selected(plan))
        self.assertEqual(plan['test-other-os-matrix'], [])
        self.assertEqual(plan['desktops'], [])

    def test_older_rerun_uses_full_macos_when_successful_baseline_is_ahead(self):
        self.write('README.md')
        newer = self.commit('newer successful run')
        self.git('checkout', '-q', '--detach', self.base)
        plan = self.select(macos=True, runs=[self.run_at(newer)])
        self.assertEqual(plan['test-other-os-matrix'], list(ci.MACOS_SHARDS))
        self.assertEqual(plan['desktops'], ['macos-15'])

    def test_macos_aggregate_requires_companion_job_for_memory_or_cache_alone(self):
        for path, flag in (
            ('packages/llamadart_validation/test/process_memory_test.dart', 'macos-validation-memory'),
            ('example/chat_app/pubspec.lock', 'apple-cache'),
        ):
            with self.subTest(path=path):
                plan = ci.restrict_macos_plan(ci.select([path]), macos=True, other=False)
                self.assertEqual(plan['companions'], [])
                self.assertTrue(plan[flag])
                needs = {
                    'changes': {'result': 'success'},
                    'test-other-os': {'result': 'skipped'},
                    'companion-packages': {'result': 'success'},
                    'studio-macos': {'result': 'skipped'},
                    'desktop': {'result': 'skipped'},
                }
                self.assertEqual(ci.aggregate(plan, needs, main_macos=True), [])
                needs['companion-packages']['result'] = 'skipped'
                self.assertTrue(ci.aggregate(plan, needs, main_macos=True))

    def test_main_macos_aggregate_rejects_missing_cancelled_or_skipped_job(self):
        plan = self.select(macos=True)
        jobs = ('changes', 'test-other-os', 'companion-packages', 'studio-macos', 'desktop')
        needs = {name: {'result': 'success'} for name in jobs}
        self.assertEqual(ci.aggregate(plan, needs, main_macos=True), [])
        with self.assertRaises(ValueError):
            ci.aggregate(ci.select([]), needs, main_macos=True)
        for job in jobs:
            for result in (None, 'cancelled', 'skipped', 'failure'):
                with self.subTest(job=job, result=result):
                    bad = dict(needs)
                    if result is None:
                        del bad[job]
                    else:
                        bad[job] = {'result': result}
                    self.assertTrue(ci.aggregate(plan, bad, main_macos=True))


class MacosPathGatingTest(unittest.TestCase):
    def _assert_zero_macos(self, plan):
        self.assertFalse(plan['macos-native'])
        self.assertFalse(plan['studio-macos'])
        self.assertFalse(plan['macos-validation-memory'])
        self.assertFalse(plan['apple-cache'])
        self.assertEqual(plan['companions'], [])
        self.assertNotIn('macos-15', plan['desktops'])
        self.assertFalse(ci.companion_job_selected(plan))
        self.assertNotIn('macos', {row['lane'] for row in plan['test-other-os-matrix']})

    def test_isolated_linux_only_root_suite_admits_zero_macos_jobs_on_pr(self):
        suite = 'test/unit/core/grammar/response_schema_validation_test.dart'
        plan = ci.select([suite], pull_request=True, host_suites={suite: False})
        self._assert_zero_macos(plan)
        self.assertTrue(plan['jobs']['test-linux-coverage'])
        self.assertTrue(plan['jobs']['test-web'])
        self.assertTrue(plan['jobs']['test-other-os'])
        self.assertTrue(plan['windows-native'])
        self.assertEqual(plan['test-other-os-matrix'], list(ci.WINDOWS_SHARDS))
        self.assertFalse(plan['jobs']['studio'])

    def test_pr_2053_pair_admits_macos_native_and_desktop_only(self):
        suite = 'test/unit/tooling/validation_remote_test.dart'
        plan = ci.select(
            [suite, 'tool/testing/validation/bundle.dart'],
            pull_request=True,
            host_suites={suite: True},
        )
        self.assertTrue(plan['macos-native'])
        self.assertTrue(plan['windows-native'])
        self.assertIn('macos-15', plan['desktops'])
        self.assertFalse(plan['studio-macos'])
        self.assertFalse(plan['macos-validation-memory'])
        self.assertFalse(plan['apple-cache'])
        self.assertFalse(ci.companion_job_selected(plan))
        self.assertEqual(plan['companions'], [])

    def test_docs_only_main_push_keeps_incremental_selection_without_macos_overlay(self):
        for pull_request in (True, False):
            with self.subTest(pull_request=pull_request):
                plan = ci.select(['README.md'], pull_request=pull_request)
                self._assert_zero_macos(plan)
                self.assertEqual(plan['coverage'], not pull_request)

    def test_validation_profile_vs_memory_probe_and_speech_runner(self):
        profile = ci.select(['packages/llamadart_validation/assets/profiles/chat-gguf-cpu.json'],
                            pull_request=True)
        self._assert_zero_macos(profile)
        self.assertTrue(ci.expected_jobs(profile)['validation-harness'])
        for path in ('packages/llamadart_validation/test/process_memory_test.dart',
                     'packages/llamadart_validation/test/fixtures/process_memory_probe.dart',
                     'packages/llamadart_validation/lib/src/speech_runner.dart',
                     'packages/llamadart_validation/pubspec.yaml'):
            with self.subTest(path=path):
                plan = ci.select([path], pull_request=True)
                self.assertTrue(plan['macos-validation-memory'])
                self.assertTrue(ci.companion_job_selected(plan))
                self.assertFalse(plan['macos-native'])
                self.assertFalse(plan['studio-macos'])
                self.assertFalse(plan['apple-cache'])

    def test_web_backend_exemption_and_conditional_entrypoint_pins(self):
        for path in ('lib/src/backends/web/web_backend.dart',
                     'lib/src/backends/webgpu/webgpu_backend.dart'):
            for pull_request in (True, False):
                with self.subTest(path=path, pull_request=pull_request):
                    plan = ci.select([path], pull_request=pull_request)
                    self._assert_zero_macos(plan)
                    self.assertTrue(plan['jobs']['test-linux-coverage'])
                    self.assertTrue(plan['jobs']['test-web'])
                    self.assertTrue(plan['jobs']['web-chat-contract'])
                    self.assertTrue(plan['jobs']['studio'])
                    self.assertTrue(plan['windows-native'])
        for entrypoint in ('lib/src/backends/backend.dart', 'lib/backend.dart'):
            plan = ci.select([entrypoint], pull_request=True)
            self.assertTrue(plan['macos-native'])
            self.assertTrue(plan['studio-macos'])
            self.assertEqual(plan['companions'], ['packages/' + name for name in ci.COMPANIONS])
        # Detect any new production import of web/ or webgpu/ outside the
        # established browser trees and the pinned conditional entrypoints.
        directive = re.compile(r'''^\s*(?:import|export|part)\s+((?:[^;'"]|'[^']*'|"[^"]*")*);''', re.M)
        imports_web = []
        for dart_file in sorted((ROOT / 'lib').rglob('*.dart')):
            rel = dart_file.relative_to(ROOT).as_posix()
            if rel.startswith(('lib/src/backends/web/', 'lib/src/backends/webgpu/')):
                continue
            text = dart_file.read_text(encoding='utf-8')
            for match in directive.finditer(text):
                for uri in re.findall(r'''['"]([^'"]+)['"]''', match.group(1)):
                    resolved = ('lib/' + uri[len('package:llamadart/'):]
                                if uri.startswith('package:llamadart/')
                                else (posixpath.normpath(posixpath.join(posixpath.dirname(rel), uri))
                                      if ':' not in uri else ''))
                    if resolved.startswith(('lib/src/backends/web/', 'lib/src/backends/webgpu/')):
                        imports_web.append(rel)
                        break
        self.assertEqual(
            imports_web,
            ['lib/src/backends/backend.dart',
             'lib/src/backends/litert_lm/litert_lm_backend_web.dart',
             'lib/src/core/image/image_generation_driver_web.dart',
             'lib/src/platform/web/web_setup_report_web.dart'],
        )

    def test_studio_packaging_exemptions_vs_shared_ui(self):
        for path in ('packages/llamadart_studio/web/index.html',
                     'packages/llamadart_studio/windows/runner/main.cpp',
                     'packages/llamadart_studio/linux/my_application.cc'):
            with self.subTest(path=path):
                plan = ci.select([path], pull_request=True)
                self.assertTrue(plan['jobs']['studio'])
                self._assert_zero_macos(plan)
        for path in ('packages/llamadart_studio/lib/main.dart',
                     'packages/llamadart_studio/macos/Runner/AppDelegate.swift',
                     'packages/llamadart_studio/test/macos_app_delegate_test.dart',
                     'packages/llamadart_studio_core/lib/src/studio.dart'):
            with self.subTest(path=path):
                plan = ci.select([path], pull_request=True)
                self.assertTrue(plan['jobs']['studio'])
                self.assertTrue(plan['studio-macos'])
                self.assertFalse(plan['macos-native'])

    def test_chat_app_apple_vs_portable_inputs(self):
        for path in ('example/chat_app/pubspec.lock',
                     'example/chat_app/lib/main.dart',
                     'example/chat_app/integration_test/physical_ios_speech_e2e_test.dart',
                     'example/chat_app/test_vm/physical_ios_speech_e2e_support_test.dart'):
            with self.subTest(path=path):
                plan = ci.select([path], pull_request=True)
                self.assertTrue(plan['apple-cache'])
                self.assertTrue(ci.companion_job_selected(plan))
                self.assertFalse(plan['macos-native'])
        for path in ('example/chat_app/android/app/build.gradle',
                     'example/chat_app/web/index.html',
                     'example/chat_app/linux/CMakeLists.txt',
                     'example/chat_app/windows/CMakeLists.txt',
                     'example/chat_app/test/unit_test.dart'):
            with self.subTest(path=path):
                self._assert_zero_macos(ci.select([path], pull_request=True))

    def test_mixed_deleted_and_missing_probe_stay_conservative(self):
        mixed = ci.select(['lib/src/backends/web/web_backend.dart', 'lib/llamadart.dart'],
                          pull_request=True)
        self.assertTrue(mixed['macos-native'])
        self.assertEqual(mixed['companions'], ['packages/' + name for name in ci.COMPANIONS])
        suite = 'test/unit/core/grammar/response_schema_validation_test.dart'
        # Missing probe result or deleted/unknown root test input stays conservative.
        self.assertTrue(ci.select([suite], pull_request=True)['macos-native'])
        self.assertTrue(ci.select([suite], pull_request=True, host_suites={})['macos-native'])
        self.assertTrue(ci.select(['test/support/helper.dart'], pull_request=True)['studio-macos'])
        self.assertTrue(ci.select(['test/support/helper.dart'], pull_request=True)['apple-cache'])

    def test_cli_pr_probe_and_fallback_and_main_push(self):
        with tempfile.TemporaryDirectory() as scratch:
            def git(*args):
                return subprocess.check_output(['git', '-C', scratch, *args], text=True).strip()
            git('init', '-q')
            git('config', 'user.email', 'test@example.invalid')
            git('config', 'user.name', 'CI test')
            (Path(scratch) / 'tool/ci').mkdir(parents=True)
            (Path(scratch) / 'test/unit/core').mkdir(parents=True)
            (Path(scratch) / 'tool/ci/select_jobs.py').write_text((ROOT / 'tool/ci/select_jobs.py').read_text())
            (Path(scratch) / 'tool/ci/test_shards.dart').write_text((ROOT / 'tool/ci/test_shards.dart').read_text())
            (Path(scratch) / 'README.md').write_text('base\n')
            (Path(scratch) / 'test/unit/core/neutral_test.dart').write_text('void main() {}\n')
            git('add', '.')
            git('commit', '-qm', 'base')
            base = git('rev-parse', 'HEAD')
            (Path(scratch) / 'test/unit/core/neutral_test.dart').write_text('void main() { /* edit */ }\n')
            git('add', '.')
            git('commit', '-qm', 'edit neutral test')
            head = git('rev-parse', 'HEAD')

            # Hermetic fake `dart` on PATH so this suite runs without a Dart SDK.
            fake_bin = Path(scratch) / 'bin'
            fake_bin.mkdir()
            fake_dart = fake_bin / 'dart'
            fake_dart.write_text(
                f'#!{sys.executable}\n'
                'import json, sys\n'
                'assert sys.argv[1:] == ["tool/ci/test_shards.dart", "hosts-json"]\n'
                'files = json.loads(sys.stdin.read())\n'
                'print(json.dumps({f: False for f in files}))\n'
            )
            fake_dart.chmod(0o755)

            event = Path(scratch) / 'event.json'
            event.write_text(json.dumps({'pull_request': {'base': {'sha': base}, 'head': {'sha': head}}}))
            output = Path(scratch) / 'output'
            env = dict(os.environ, PATH=f'{fake_bin}:/usr/bin:/bin',
                       GITHUB_EVENT_NAME='pull_request',
                       GITHUB_EVENT_PATH=str(event), GITHUB_OUTPUT=str(output))
            result = subprocess.run([sys.executable, 'tool/ci/select_jobs.py', 'select'],
                                    cwd=scratch, env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            plan = json.loads(result.stdout)
            self._assert_zero_macos(plan)

            # Non-zero probe exit falls back conservatively to Mac native.
            fake_dart.write_text(f'#!{sys.executable}\nimport sys; sys.exit(3)\n')
            nonzero = subprocess.run([sys.executable, 'tool/ci/select_jobs.py', 'select'],
                                     cwd=scratch, env=env, capture_output=True, text=True)
            self.assertEqual(nonzero.returncode, 0, nonzero.stderr)
            nonzero_plan = json.loads(nonzero.stdout)
            self.assertTrue(nonzero_plan['macos-native'])
            self.assertIn('Host-suite probe exited 3', nonzero_plan['reasons'])

            # Malformed probe output falls back conservatively to Mac native.
            fake_dart.write_text(f'#!{sys.executable}\nprint("not-json")\n')
            bad_out = subprocess.run([sys.executable, 'tool/ci/select_jobs.py', 'select'],
                                     cwd=scratch, env=env, capture_output=True, text=True)
            self.assertEqual(bad_out.returncode, 0, bad_out.stderr)
            self.assertTrue(json.loads(bad_out.stdout)['macos-native'])

            # Missing Dart falls back conservatively to Mac native.
            no_dart_env = dict(env, PATH='/usr/bin:/bin')
            fallback = subprocess.run([sys.executable, 'tool/ci/select_jobs.py', 'select'],
                                      cwd=scratch, env=no_dart_env, capture_output=True, text=True)
            self.assertEqual(fallback.returncode, 0, fallback.stderr)
            self.assertTrue(json.loads(fallback.stdout)['macos-native'])

            # Docs-only main push keeps zero Mac jobs.
            (Path(scratch) / 'README.md').write_text('docs\n')
            git('add', 'README.md')
            git('commit', '-qm', 'docs')
            docs_head = git('rev-parse', 'HEAD')
            event.write_text(json.dumps({'before': head, 'after': docs_head}))
            push_env = dict(os.environ, GITHUB_EVENT_NAME='push',
                            GITHUB_EVENT_PATH=str(event), GITHUB_OUTPUT=str(output))
            push_res = subprocess.run([sys.executable, 'tool/ci/select_jobs.py', 'select'],
                                      cwd=scratch, env=push_env, capture_output=True, text=True)
            self.assertEqual(push_res.returncode, 0, push_res.stderr)
            self._assert_zero_macos(json.loads(push_res.stdout))

    def test_validate_plan_checks_macos_fields_and_matrix_consistency(self):
        for field, value in [
            ('studio-macos', 'true'),
            ('macos-native', 1),
            ('windows-native', 'false'),
            ('macos-validation-memory', None),
            ('apple-cache', 0),
            ('test-other-os-matrix', [{'os': 'macos-latest', 'lane': 'macos', 'shard': 1, 'shards': 3}]),
        ]:
            plan = ci.select(['lib/llamadart.dart'])
            plan[field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                ci.validate_plan(plan)

    def test_recent_pr_diffs_never_exceed_base_macos_job_count(self):
        def macos_job_count(plan):
            return (sum(row['lane'] == 'macos' for row in plan['test-other-os-matrix'])
                    + int(ci.companion_job_selected(plan))
                    + int(plan['studio-macos'])
                    + int('macos-15' in plan['desktops']))

        cases = (
            ('skill-only', ['skills/llamadart-web/SKILL.md'], None, 0),
            ('#2055', ['lib/llamadart.dart', 'MIGRATION.md',
                       'skills/llamadart-chat/SKILL.md', 'tool/testing/test_matrix.dart'],
             None, 5),
            ('#2053', ['test/unit/tooling/validation_remote_test.dart',
                       'tool/testing/validation/bundle.dart'],
             {'test/unit/tooling/validation_remote_test.dart': True}, 6),
            ('#1985', ['lib/src/backends/web/web_backend.dart',
                       'test/unit/backends/web/web_backend_test.dart'],
             {'test/unit/backends/web/web_backend_test.dart': True}, 5),
            ('grammar-leaf', ['test/unit/core/grammar/response_schema_validation_test.dart'],
             {'test/unit/core/grammar/response_schema_validation_test.dart': False}, 5),
        )
        for label, paths, host_suites, base_count in cases:
            with self.subTest(label=label):
                plan = ci.select(paths, pull_request=True, host_suites=host_suites)
                self.assertLessEqual(macos_job_count(plan), base_count, label)



class MainPullRequestMacosDeferralTest(unittest.TestCase):
    """Main macOS CI checks every merged change, so PRs into main defer some."""

    CORE = 'lib/src/core/engine/engine.dart'
    LIBRARY = (
        CORE,
        'lib/src/core/image/image_generation_engine.dart',
        'lib/src/core/image/image_model_metal_preflight.dart',
        'lib/src/core/image/image_generation_driver_io.dart',
        'lib/src/core/speech/litert_lm_speech_to_text_driver_io.dart',
        'lib/src/backends/llama_cpp/llama_cpp_service.dart',
        'lib/src/backends/litert_lm/litert_lm_backend.dart',
        'lib/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart',
        'lib/src/backends/native/native_backend.dart',
        'lib/src/backends/backend.dart',
        'lib/src/platform/io/platform_io.dart',
        'lib/src/web_setup/web_bridge_setup.dart',
        'lib/llamadart.dart',
        'lib/backend.dart',
        'lib/llama_cpp_bindings.dart',
        'lib/src/new_area/unknown.dart',
    )
    UNCHANGED = (
        'lib/src/hook/native_release_pins.dart',
        'hook/build.dart',
        'pubspec.yaml',
        'pubspec.lock',
        '.flutter-version',
        '.gitattributes',
        '.github/workflows/ci.yml',
        '.github/workflows/main_macos.yml',
        'tool/ci/select_jobs.py',
        'test/ci/test_select_jobs.py',
        'new/unknown.file',
        'example/foo/lib/main.dart',
        'packages/llamadart_llama_cpp_flutter/darwin/llamadart_llama_cpp_flutter/Package.swift',
        'packages/llamadart_studio/macos/Runner/AppDelegate.swift',
        'packages/llamadart_studio/lib/main.dart',
        'example/chat_app/macos/Runner/AppDelegate.swift',
        'example/chat_app/ios/Runner/AppDelegate.swift',
        'example/chat_app/lib/main.dart',
        'packages/llamadart_validation/lib/src/process_memory_darwin.dart',
        'tool/release/verify_release_candidate.sh',
        'test/integration/apple_companion_flutter_cache_test.dart',
        'README.md',
    )

    def _deferred(self, paths, **kwargs):
        return ci.select(paths, pull_request=True, defer_macos=True, **kwargs)

    def _assert_no_hosted_macos(self, plan):
        self.assertFalse(plan['studio-macos'])
        self.assertFalse(plan['macos-validation-memory'])
        self.assertFalse(plan['apple-cache'])
        self.assertEqual(plan['companions'], [])
        self.assertFalse(ci.companion_job_selected(plan))
        self.assertNotIn('macos-15', plan['desktops'])

    def test_core_library_keeps_native_shards_and_the_non_mac_graph(self):
        plan = self._deferred([self.CORE])
        self._assert_no_hosted_macos(plan)
        self.assertTrue(plan['macos-native'])
        self.assertEqual(plan['test-other-os-matrix'],
                         [*ci.MACOS_SHARDS, *ci.WINDOWS_SHARDS])
        full = ci.select([self.CORE], pull_request=True)
        for job, selected in full['jobs'].items():
            if job != 'companion-packages':
                self.assertEqual(plan['jobs'][job], selected, job)
        self.assertFalse(plan['jobs']['companion-packages'])
        self.assertEqual(plan['apps'], full['apps'])
        self.assertTrue(plan['windows-native'])

    def test_every_library_path_keeps_macos_native_shards_only(self):
        for path in self.LIBRARY:
            with self.subTest(path=path):
                plan = self._deferred([path])
                self.assertTrue(plan['macos-native'])
                self.assertTrue(plan['windows-native'])
                self._assert_no_hosted_macos(plan)
                self.assertTrue(plan['jobs']['studio'])
                self.assertTrue(plan['jobs']['test-linux-coverage'])

    def test_apple_native_tooling_and_unknown_paths_are_not_deferred(self):
        for path in self.UNCHANGED:
            with self.subTest(path=path):
                self.assertEqual(self._deferred([path]),
                                 ci.select([path], pull_request=True))
        for path in ('.github/workflows/ci.yml', 'lib/src/hook/native_release_pins.dart',
                     'hook/build.dart', 'pubspec.yaml', 'new/unknown.file'):
            with self.subTest(path=path):
                plan = self._deferred([path, self.CORE])
                self.assertTrue(plan['macos-native'])
                self.assertTrue(plan['studio-macos'])
                self.assertTrue(plan['apple-cache'])
                self.assertEqual(plan['companions'],
                                 ['packages/' + name for name in ci.COMPANIONS])

    def test_root_test_helpers_defer_studio_macos_and_apple_cache(self):
        for path in ('test/support/helper.dart',
                     'test/fixtures/templates/Qwen3_5-0_8B.jinja'):
            with self.subTest(path=path):
                plan = self._deferred([path])
                self.assertTrue(plan['macos-native'])
                self.assertTrue(plan['jobs']['studio'])
                self._assert_no_hosted_macos(plan)

    def test_without_deferral_every_selection_is_unchanged(self):
        # Release-branch PRs, pushes and Main macOS CI keep full macOS work.
        for paths in ([self.CORE], ['test/support/helper.dart'], list(self.LIBRARY)):
            for pull_request in (True, False):
                with self.subTest(paths=paths, pull_request=pull_request):
                    plan = ci.select(paths, pull_request=pull_request)
                    self.assertTrue(plan['macos-native'])
                    self.assertTrue(plan['studio-macos'])
                    self.assertTrue(plan['apple-cache'])

    def test_aggregate_accepts_deferred_skips_and_rejects_failed_selected_work(self):
        for paths in ([self.CORE], ['lib/src/backends/llama_cpp/llama_cpp_service.dart']):
            with self.subTest(paths=paths):
                plan = self._deferred(paths)
                needs = successful_needs(plan)
                self.assertEqual(needs['studio-macos']['result'], 'skipped')
                self.assertEqual(needs['companion-packages']['result'], 'skipped')
                self.assertEqual(ci.aggregate(plan, needs), [])
                for job in ('studio-macos', 'companion-packages'):
                    ran = {**needs, job: {'result': 'success'}}
                    self.assertIn(f'{job}: selected=False, result=success',
                                  ci.aggregate(plan, ran))
                for result in ('cancelled', 'failure', 'skipped'):
                    broken = {**needs, 'test-other-os': {'result': result}}
                    self.assertIn(f'test-other-os: selected=True, result={result}',
                                  ci.aggregate(plan, broken))

    def test_library_change_keeps_mac_shards_without_a_probe(self):
        suite = 'test/unit/core/grammar/response_schema_validation_test.dart'
        paths = [self.CORE, suite]
        self.assertFalse(ci.needs_dart_probe(paths, pull_request=True, defer_macos=True))
        neutral = self._deferred(paths, host_suites={suite: False})
        self.assertTrue(neutral['macos-native'])
        self._assert_no_hosted_macos(neutral)
        self.assertTrue(ci.needs_dart_probe(['README.md', suite], pull_request=True,
                                            defer_macos=True))

    def test_cli_defers_only_for_pull_requests_into_main(self):
        with tempfile.TemporaryDirectory() as scratch:
            def git(*args):
                return subprocess.check_output(['git', '-C', scratch, *args], text=True).strip()
            git('init', '-q')
            git('config', 'user.email', 'test@example.invalid')
            git('config', 'user.name', 'CI test')
            (Path(scratch) / 'tool/ci').mkdir(parents=True)
            (Path(scratch) / 'tool/ci/select_jobs.py').write_text(
                (ROOT / 'tool/ci/select_jobs.py').read_text())
            git('add', '.')
            git('commit', '-qm', 'base')
            base = git('rev-parse', 'HEAD')
            core = Path(scratch) / self.CORE
            core.parent.mkdir(parents=True)
            core.write_text('void main() {}\n')
            git('add', '.')
            git('commit', '-qm', 'core change')
            head = git('rev-parse', 'HEAD')
            event = Path(scratch) / 'event.json'
            output = Path(scratch) / 'output'
            env = dict(os.environ, GITHUB_EVENT_NAME='pull_request',
                       GITHUB_EVENT_PATH=str(event), GITHUB_OUTPUT=str(output))
            plans = {}
            for label, base_ref in (('main', {'ref': 'main'}),
                                    ('release', {'ref': 'release/0.25.x'}),
                                    ('missing', {})):
                event.write_text(json.dumps({'pull_request': {
                    'base': {'sha': base, **base_ref}, 'head': {'sha': head}}}))
                result = subprocess.run([sys.executable, 'tool/ci/select_jobs.py', 'select'],
                                        cwd=scratch, env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                plans[label] = json.loads(result.stdout)
            self.assertTrue(plans['main']['macos-native'])
            self._assert_no_hosted_macos(plans['main'])
            for label in ('release', 'missing'):
                self.assertTrue(plans[label]['macos-native'], label)
                self.assertTrue(plans[label]['studio-macos'], label)
                self.assertTrue(ci.companion_job_selected(plans[label]), label)

    def test_recent_main_pr_diffs_allocate_fewer_macos_jobs(self):
        def macos_job_count(plan):
            return (sum(row['lane'] == 'macos' for row in plan['test-other-os-matrix'])
                    + int(ci.companion_job_selected(plan))
                    + int(plan['studio-macos'])
                    + int('macos-15' in plan['desktops']))

        cases = (
            ('#2684', ['lib/src/core/diagnostics/web_setup_report.dart', 'README.md'], 2),
            ('#2686', ['lib/src/backends/backend.dart',
                       'lib/src/core/engine/chat_session.dart'], 2),
            ('#2658', ['lib/src/backends/llama_cpp/llama_cpp_service.dart'], 2),
            ('#2688', ['.gitattributes', 'hook/build.dart'], 5),
            ('#2671', ['.github/workflows/ci.yml'], 4),
            ('docs', ['website/docs/guides/models.md'], 0),
        )
        for label, paths, expected in cases:
            with self.subTest(label=label):
                self.assertEqual(macos_job_count(self._deferred(paths)), expected)

if __name__ == '__main__':
    unittest.main()
