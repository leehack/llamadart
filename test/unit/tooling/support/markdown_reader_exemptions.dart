import 'markdown_readers.dart';

const String _localOnly = 'Tagged local-only, which this job excludes.';
const String _tempTree = 'Runs against Markdown it writes to a temp directory.';
const String _pinTables =
    'Uses the pin tables of sync_native_release_pins.py, not its doc updates.';
const String _validationTooling =
    'Its validation tooling names Markdown; with every tracked Markdown file '
    'removed the suite still passes.';
const String _llamaCppSource =
    'Its source helper clones upstream llama.cpp into a work directory; it '
    'reads no repository Markdown.';

/// Files that several exempt suites reach, with the tokens discovery finds.
// Workflow and workspace path literals make discovery follow Studio sources.
// These root suites inspect CI, manifests or temp trees; they do not run the
// Studio skill/project discovery paths against repository Markdown.
const Map<String, String> _studioSourceFiles = {
  'packages/llamadart_studio/lib/src/widgets/code_syntax_highlighter.dart':
      'git diff | git grep | git show @701616e8',
  'packages/llamadart_studio/lib/src/widgets/command_palette_modal.dart':
      '.md | AGENTS @f2f22bf0',
  'packages/llamadart_studio/lib/src/widgets/inspector/inspector_tabs_secondary.dart':
      '.md | AGENTS @ac9be8ab',
  'packages/llamadart_studio/lib/src/widgets/mcp_skills/mcp_and_skills_sheet.dart':
      '.md | AGENTS | SKILL @dbfc1457',
  'packages/llamadart_studio/lib/src/widgets/mcp_skills/skills_and_context_tabs.dart':
      '.md | AGENTS | SKILL | skills/ @904767f9',
  'packages/llamadart_studio/lib/src/workspaces/coding/coding_workspace_header.dart':
      '.md | AGENTS @d3ffcbc0',
  'packages/llamadart_studio_core/lib/llamadart_studio_core.dart':
      'skills/ @dd6f0077',
  'packages/llamadart_studio_core/lib/src/controllers/coding/coding_workspace_controller.dart':
      '.md | AGENTS | SKILL | skills/ @b84d0371',
  'packages/llamadart_studio_core/lib/src/controllers/coding/coding_workspace_tools.dart':
      '.md @deb29d7e',
  'packages/llamadart_studio_core/lib/src/domain/studio_note.dart':
      '.md | SKILL | skills/ @8fc04d09',
  'packages/llamadart_studio_core/lib/src/domain/studio_skill.dart':
      '.md | SKILL @8c229cc1',
  'packages/llamadart_studio_core/lib/src/ports/studio_context_ports.dart':
      'skills/ @1f0a0b00',
  'packages/llamadart_studio_core/lib/src/services/coding/coding_workspace_fs_io.dart':
      'list @8bfb70c9',
  'packages/llamadart_studio_core/lib/src/services/mcp/mcp_manager.dart':
      'skills/ @f42aa0cc',
  'packages/llamadart_studio_core/lib/src/services/mcp/mcp_transport_factory_io.dart':
      'skills/ @2727c30d',
  'packages/llamadart_studio_core/lib/src/services/skills/project_context_discovery_io.dart':
      '.md | AGENTS @bf9e45c6',
  'packages/llamadart_studio_core/lib/src/services/skills/skill_discovery_io.dart':
      '.md | SKILL | skills/ @180688e9',
};

const Map<String, String> _longPathListing = {
  'lib/src/platform/io/windows_long_path.dart': 'list @83330211',
};

const _stagingToolEvidence = '.md | CHANGELOG | README @ca679b36';

const Map<String, String> _ciToolFiles = {
  'tool/release/stage_companion_package.dart': _stagingToolEvidence,
  'tool/ci/check_format.dart': 'listSync @feb48d85',
  'tool/ci/check_genkit_package_score.dart':
      'git clone | git ls-tree | git show @cd14beba',
  'packages/genkit_llamadart/.github/check_docs.py':
      '.md | CHANGELOG | CONTRIBUTING | README | doc/ | glob | skills/ @27169964',
  'packages/llamadart_studio/tool/build_android_release_acceptance.py':
      'copytree | git archive | glob @4a92e613',
  'packages/llamadart_validation/bin/run.dart': 'listSync @d3f3b320',
  'packages/llamadart_validation/lib/src/manifest.dart': '.md @13678482',
  'scripts/build_chat_app_web.sh': 'git diff @cc11519e',
  'test/ci/test_deploy_guard.py':
      '.md | CHANGELOG | README | git checkout | git diff | website/ @ae7df188',
  'test/ci/test_nonpublishing_auth_probe.py': 'listdir @c212c748',
  'test/ci/test_preview_guard.py': '.md | README @c2f91a74',
  'test/ci/test_select_jobs.py':
      '.md | AGENTS | CHANGELOG | CONTRIBUTING | README | SKILL | doc/ | git checkout | glob | ls-files | skills/ | website/ @25146865',
  'test/ci/test_supervise_chrome_test.py': 'glob | listdir @8b831446',
  'test/ci/test_web_deployment.py': '.md | README | doc/ | glob @d631302c',
  'test/fixtures/native_default_consumer_qualification/qualify.py':
      'ls-files @6132cdc6',
  // The selector names the engine as a Markdown-Free Tests guard input.
  'test/unit/tooling/support/markdown_readers.dart':
      '.md | AGENTS | CHANGELOG | CONTRIBUTING | Get-ChildItem | README | SKILL | cp -r | doc/ | git archive | git cat-file | git checkout | git clone | git diff | git grep | git ls-tree | git show | git worktree | grep -r | ls-files | os.walk | skills/ | website/ @b0e10e7e',
  'tool/ci/deploy_guard.py': '.md | git diff @26041d98',
  'tool/ci/preview_guard.py': '.md | README | git diff | git show @d9558aa5',
  'tool/ci/select_jobs.py':
      '.md | AGENTS | CHANGELOG | CONTRIBUTING | README | doc/ | git diff | skills/ | website/ @46663401',
  'tool/ci/web_deployment.py': 'git diff @8d6cfaf5',
  'tool/git/merge_only_proof.dart': 'git diff | git show @e37c5c09',
  'tool/git/safe_pr_head_update.dart': 'git cat-file @ff9f5dd7',
  'tool/native/sync_native_headers_and_bindings.sh': 'find @36697c8d',
  'tool/native/sync_native_release_pins.py':
      '.md | CHANGELOG | README | find | git archive | git show | website/ @6290783b',
  'tool/native/test_native_header_archive.py': 'copytree | listdir @e67f9a50',
  'tool/native/test_sync_native_headers_and_bindings.py': 'glob @5c5c2a7e',
  'tool/native/test_sync_native_release_pins.py':
      '.md | CHANGELOG | README | copytree | find | git archive | glob | listdir | website/ @ac9a5860',
  'tool/native/test_sync_stable_diffusion_bindings.py':
      'glob | listdir @91842abd',
  'tool/prepare_workspace.dart': 'listSync @df152aa5',
  'tool/release/collect_pr_changelog.dart':
      '.md | CHANGELOG | doc/ | git cat-file | git diff | git ls-tree | git show | ls-files | website/ @0443a45d',
  'tool/release/companion_pub_preflight.dart': 'cp -r | listSync @c41e5ac3',
  'tool/release/patch_branch.dart':
      '.md | CHANGELOG | README | git diff | git ls-tree | git show | website/ @6ee80927',
  'tool/release/pub_content_limits.dart':
      '.md | CHANGELOG | README | doc/ @ad59ecc9',
  'tool/release/verify_release_candidate.sh': 'git show @207af554',
  'tool/testing/carry_readiness_evidence.dart': 'git cat-file @92eec982',
  'tool/testing/check_platform_boundaries.dart': 'listSync @7566111a',
  'tool/testing/check_released_changelog_sections.dart':
      '.md | CHANGELOG | doc/ | git cat-file | git diff | git ls-tree | git show | website/ @24d275c5',
  'tool/testing/check_webgpu_bridge_tag.dart':
      '.md | CHANGELOG | README | doc/ | git show | ls-files | website/ @039432db',
  'tool/testing/classify_high_risk_changes.dart':
      '.md | AGENTS | CONTRIBUTING | doc/ | git diff @3cbdb94d',
  'tool/testing/high_risk_readiness.dart':
      '.md | git cat-file | git diff | git ls-tree @d05654bf',
  'tool/testing/prepare_llama_cpp_source.sh':
      'git checkout | git clone @76383f94',
  'tool/testing/release_metadata_readiness.dart':
      '.md | CHANGELOG | README | website/ @abdd1367',
  'tool/testing/run_local_e2e.dart': '.md @cb6e2ba0',
  'tool/testing/test_matrix.dart':
      '.md | CHANGELOG | CONTRIBUTING | README | doc/ @224c2903',
  'test/support/openvino_sidecar_fixture.dart': '.md @e34a1b14',
  'tool/testing/validation/bundle.dart':
      'git archive | glob | listSync @80c627a2',
  'tool/testing/validation/coverage_catalog.dart': '.md @e8e57e8f',
  'tool/testing/validation/internal_diagnostic.dart': 'ls-files @3da4a048',
  'tool/testing/validation/remote.dart': 'listSync @98b30580',
  'tool/testing/verify_release_docs_versions.dart':
      '.md | CHANGELOG | README | SKILL | git show | skills/ | website/ @c91e3a20',
  'website/lib/src/layouts/docs_layout.dart': '.md | doc/ | website/ @c566a98f',
  'website/lib/src/layouts/site_layout.dart': 'website/ @81dbe6b7',
  'website/lib/src/site/sidebar.dart': 'doc/ @96c2c58c',
  'website/lib/src/site/site_model.dart': '.md @35a983de',
  'website/lib/src/site/versioned_loader.dart': '.md @19b4b4a1',
  'website/lib/src/tooling/release_versions.dart':
      'git archive | git show | website/ @debf3f7f',
};

const Map<String, String> _validationFiles = {
  'packages/llamadart_validation/bin/run.dart': 'listSync @d3f3b320',
  'packages/llamadart_validation/lib/src/manifest.dart': '.md @13678482',
  'scripts/build_chat_app_web.sh': 'git diff @cc11519e',
  'tool/testing/validation/bundle.dart':
      'git archive | glob | listSync @80c627a2',
  'tool/testing/validation/internal_diagnostic.dart': 'ls-files @3da4a048',
};

const Map<String, String> _releaseToolFiles = {
  'tool/release/pub_content_limits.dart':
      '.md | CHANGELOG | README | doc/ @ad59ecc9',
  'tool/testing/check_released_changelog_sections.dart':
      '.md | CHANGELOG | doc/ | git cat-file | git diff | git ls-tree | git show | website/ @24d275c5',
  'tool/testing/release_metadata_readiness.dart':
      '.md | CHANGELOG | README | website/ @abdd1367',
  'tool/testing/verify_release_docs_versions.dart':
      '.md | CHANGELOG | README | SKILL | git show | skills/ | website/ @c91e3a20',
};

const Map<String, String> _pinTableFiles = {
  'tool/native/sync_native_release_pins.py':
      '.md | CHANGELOG | README | find | git archive | git show | website/ @6290783b',
};

/// Files discovery follows only through their directives, because their
/// other literals record the tokens and paths of other files. Tables allow
/// only directives, typedefs and top-level const variables. Each is a
/// `Markdown-Free Tests` guard input in `tool/ci/select_jobs.py`, so a pull
/// request that edits one runs both passes.
const Set<String> evidenceTables = {
  'test/unit/tooling/support/markdown_reader_exemptions.dart',
};

/// Non-suite files that many suites reach and whose tokens are not reads. A
/// listed file stops counting as evidence in every suite, so claim only what
/// holds for every caller. Its tokens stay pinned here.
const Map<String, Exemption> helperExemptions = {
  'lib/src/backends/llama_cpp/llama_cpp_service.dart': (
    reason:
        'Native library lookup lists cache and .dart_tool directories found '
        'from the working directory; it reads no Markdown.',
    evidence: {
      'lib/src/backends/llama_cpp/llama_cpp_service.dart': 'listSync @a5fe1958',
    },
    gate: null,
  ),
  'lib/src/backends/llama_cpp/library_loading.dart': (
    reason:
        'Native library lookup lists the cache and working directory for '
        'library files; it reads no Markdown.',
    evidence: {
      'lib/src/backends/llama_cpp/library_loading.dart': 'listSync @8aebe344',
    },
    gate: null,
  ),
};

/// Suites that name Markdown, directly or through a file they reach, without
/// reading the repository's own Markdown in
/// `dart test -p vm --exclude-tags local-only`.
///
/// Add a suite here only after reading each walk root and git call in its
/// evidence. A suite that reads a tracked `.md` file, or a tool that does,
/// belongs in `tool/ci/markdown_test_suites.txt`: a Markdown-only change runs
/// nothing else from the root test tree. The evidence is what discovery finds
/// today, so a new or changed reader fails until it is re-checked.
const Map<String, Exemption> suiteExemptions = {
  'test/e2e/backends/multimodal_embedding_native_e2e_test.dart': (
    reason: _localOnly,
    evidence: {
      'test/e2e/backends/multimodal_embedding_native_e2e_test.dart':
          '.md @70a30632',
    },
    gate: 'local-only',
  ),
  'test/e2e/backends/native_reranking_e2e_test.dart': (
    reason: _localOnly,
    evidence: {
      'test/e2e/backends/native_reranking_e2e_test.dart':
          '.md | doc/ @07e7cec5',
    },
    gate: 'local-only',
  ),
  'test/e2e/template/llama_cpp_chat_tests_e2e_test.dart': (
    reason:
        'Its source helper clones upstream llama.cpp into a work directory; it reads no repository Markdown.',
    evidence: {
      'tool/testing/prepare_llama_cpp_source.sh':
          'git checkout | git clone @76383f94',
    },
    gate: 'local-only',
  ),
  'test/e2e/webgpu/reranking_e2e_test.dart': (
    reason:
        'The browser test fetches bridge assets, GGUF weights and JSON fixtures. '
        'The doc literals are query/document input.',
    evidence: {'test/e2e/webgpu/reranking_e2e_test.dart': 'doc/ @11e917aa'},
    gate: 'local-only',
  ),
  'test/integration/apple_companion_flutter_cache_test.dart': (
    reason:
        'Clones the checkout into a temp directory to run Flutter there; it reads no Markdown.',
    evidence: {
      'test/integration/apple_companion_flutter_cache_test.dart':
          'git clone @565e6fb7',
    },
    gate: 'local-only',
  ),
  'test/integration/backends/llama_cpp/native_symbol_integration_test.dart': (
    reason:
        'Lists native library directories by file name; its find match is prose in an error message.',
    evidence: {
      'test/integration/backends/llama_cpp/native_symbol_integration_test.dart':
          'find | listSync @849004d7',
    },
    gate: null,
  ),
  'test/integration/core/template/llama_cpp_template_detection_integration_test.dart': (
    reason:
        'Lists the vendored llama.cpp .jinja templates; the source helper only clones llama.cpp.',
    evidence: {
      'test/integration/core/template/llama_cpp_template_detection_integration_test.dart':
          'listSync @839c03f3',
      'tool/testing/prepare_llama_cpp_source.sh':
          'git checkout | git clone @76383f94',
    },
    gate: null,
  ),
  'test/integration/core/template/template_diagnostic_integration_test.dart': (
    reason: 'Lists test/fixtures/templates, which hold Jinja templates.',
    evidence: {
      'test/integration/core/template/template_diagnostic_integration_test.dart':
          'listSync @1e02953a',
    },
    gate: null,
  ),
  'test/integration/native_diagnostics_test.dart': (
    reason:
        'Copies lib and bin and checks that private temporary IPC is removed.',
    evidence: {
      'test/integration/native_diagnostics_test.dart':
          'list | listSync @096f88a3',
    },
    gate: 'local-only',
  ),
  'test/integration/stable_diffusion_runtime_hook_test.dart': (
    reason: 'Lists the hook runner logs under a temp consumer package.',
    evidence: {
      'test/integration/stable_diffusion_runtime_hook_test.dart':
          'listSync @0942ac9a',
    },
    gate: 'local-only',
  ),
  'test/unit/backends/litert_lm/litert_lm_service_test.dart': (
    reason:
        'Lists model links, leases, creation locks and NPU attempt markers it creates in temp directories.',
    evidence: {
      'test/unit/backends/litert_lm/litert_lm_service_test.dart':
          'listSync @c06b0c3e',
    },
    gate: null,
  ),
  'test/unit/backends/llama_cpp/llama_cpp_service_test.dart': (
    reason:
        'Lists temp directories and native library directories under .dart_tool.',
    evidence: {
      'test/unit/backends/llama_cpp/llama_cpp_service_test.dart':
          'listSync @6764d35c',
    },
    gate: null,
  ),
  'test/unit/backends/llama_cpp/reranking_transport_test.dart': (
    reason: 'Passes the string doc as a rerank document.',
    evidence: {
      'test/unit/backends/llama_cpp/reranking_transport_test.dart':
          'doc/ @9607ca0d',
    },
    gate: null,
  ),
  'test/unit/core/engine/chat_session_tool_loop_template_test.dart': (
    reason: _llamaCppSource,
    evidence: {
      'tool/testing/prepare_llama_cpp_source.sh':
          'git checkout | git clone @76383f94',
    },
    gate: null,
  ),
  'test/unit/core/template/chat_format_registry_test.dart': (
    reason:
        'Lists the Dart template handlers under lib/src/core/template/handlers.',
    evidence: {
      'test/unit/core/template/chat_format_registry_test.dart':
          'listSync @9bbf1bcb',
    },
    gate: null,
  ),
  'test/unit/hook/build_hook_android_integration_test.dart': (
    reason: _pinTables,
    evidence: {..._pinTableFiles},
    gate: null,
  ),
  'test/unit/hook/build_hook_archive_digest_test.dart': (
    reason: _pinTables,
    evidence: {
      ..._pinTableFiles,
      'test/unit/hook/build_hook_archive_digest_test.dart':
          'listSync @5eb95e36',
    },
    gate: null,
  ),
  'test/unit/hook/build_hook_archive_extraction_test.dart': (
    reason: _pinTables,
    evidence: {..._pinTableFiles},
    gate: null,
  ),
  'test/unit/hook/build_hook_backend_sidecar_test.dart': (
    reason:
        '$_pinTables OpenVINO reads synthetic archive notices and walks '
        'only temporary output directories.',
    evidence: {
      ..._pinTableFiles,
      'test/unit/hook/build_hook_backend_sidecar_test.dart':
          'find | listSync @344c9db3',
      'test/support/openvino_sidecar_fixture.dart': '.md @e34a1b14',
    },
    gate: null,
  ),
  'test/unit/hook/build_hook_concurrent_cache_test.dart': (
    reason: _pinTables,
    evidence: {..._pinTableFiles},
    gate: null,
  ),
  'test/unit/hook/openvino_sidecar_manifest_test.dart': (
    reason:
        'Reads only synthetic OpenVINO notices under a temporary directory.',
    evidence: {
      'test/unit/hook/openvino_sidecar_manifest_test.dart': '.md @03a4d305',
      'test/support/openvino_sidecar_fixture.dart': '.md @e34a1b14',
    },
    gate: null,
  ),
  'test/unit/hook/build_hook_download_test.dart': (
    reason: _pinTables,
    evidence: {..._pinTableFiles},
    gate: null,
  ),
  'test/unit/hook/build_hook_integration_test.dart': (
    reason: _pinTables,
    evidence: {..._pinTableFiles},
    gate: null,
  ),
  'test/unit/hook/build_hook_linux_integration_test.dart': (
    reason: _pinTables,
    evidence: {..._pinTableFiles},
    gate: null,
  ),
  'test/unit/hook/build_hook_litert_lm_integration_test.dart': (
    reason: _pinTables,
    evidence: {
      ..._pinTableFiles,
      'test/unit/hook/build_hook_litert_lm_integration_test.dart':
          'find @492504c4',
    },
    gate: null,
  ),
  'test/unit/hook/build_hook_stable_diffusion_integration_test.dart': (
    reason: _pinTables,
    evidence: {..._pinTableFiles},
    gate: null,
  ),
  'test/unit/hook/hook_cache_isolation_test.dart': (
    reason: 'Lists the Dart tests under test/unit/hook.',
    evidence: {
      'test/unit/hook/hook_cache_isolation_test.dart': 'listSync @07423290',
    },
    gate: null,
  ),
  'test/unit/hook/native_runtime_coexistence_test.dart': (
    reason: _pinTables,
    evidence: {..._pinTableFiles},
    gate: null,
  ),
  'test/unit/platform/io/llama_cpp_cuda_runtime_store_test.dart': (
    reason: 'Lists CUDA runtime directories under a temporary cache root.',
    evidence: _longPathListing,
    gate: null,
  ),
  'test/unit/platform/io/local_diffusers_io_test.dart': (
    reason: 'Writes an ignored README sibling in a temporary model directory.',
    evidence: {
      'test/unit/platform/io/local_diffusers_io_test.dart':
          '.md | README @0e84d59f',
    },
    gate: null,
  ),
  'test/unit/platform/io/native_diagnostics_test.dart': (
    reason: 'Asserts a private temp directory is empty.',
    evidence: {
      'test/unit/platform/io/native_diagnostics_test.dart':
          'listSync @51ca9ca1',
    },
    gate: null,
  ),
  'test/unit/platform/io/windows_long_path_test.dart': (
    reason: 'Lists a temporary directory it fills.',
    evidence: _longPathListing,
    gate: null,
  ),
  'test/unit/public_entrypoints_test.dart': (
    reason: 'Walks example for Dart sources.',
    evidence: {'test/unit/public_entrypoints_test.dart': 'listSync @211d18e4'},
    gate: null,
  ),
  'test/unit/test_structure/mirrored_unit_structure_test.dart': (
    reason: 'Lists the Dart files under lib/src.',
    evidence: {
      'test/unit/test_structure/mirrored_unit_structure_test.dart':
          'listSync @0b2e6b43',
    },
    gate: null,
  ),
  'test/unit/tooling/build_llama_cpp_runtime_gbnf_validator_script_test.dart': (
    reason: _llamaCppSource,
    evidence: {
      'tool/testing/prepare_llama_cpp_source.sh':
          'git checkout | git clone @76383f94',
    },
    gate: null,
  ),
  'test/unit/tooling/check_native_release_digests_test.dart': (
    reason:
        'Uses the native pin tables and generates OpenVINO notice entries in memory.',
    evidence: {
      ..._pinTableFiles,
      'test/support/openvino_sidecar_fixture.dart': '.md @e34a1b14',
    },
    gate: null,
  ),
  'test/unit/tooling/check_platform_boundaries_test.dart': (
    reason: 'The checker it runs lists Dart files only.',
    evidence: {
      'tool/testing/check_platform_boundaries.dart': 'listSync @7566111a',
    },
    gate: null,
  ),
  'test/unit/tooling/checkout_workflow_contract_test.dart': (
    reason:
        'Reads workflow YAML and compares the Pages trigger paths as strings.',
    evidence: {
      'test/unit/tooling/checkout_workflow_contract_test.dart':
          'listSync | website/ @8dd2380d',
    },
    gate: null,
  ),
  'test/unit/tooling/ci_workflow_selection_test.dart': (
    reason:
        'Passes Markdown paths to the selector and inspects YAML without running preview helpers.',
    evidence: {
      ..._studioSourceFiles,
      ..._ciToolFiles,
      'test/unit/tooling/ci_workflow_selection_test.dart':
          '.md | AGENTS | CONTRIBUTING | README | doc/ | git checkout | git clone | listSync | website/ @b28032dd',
    },
    gate: null,
  ),
  'test/unit/tooling/classify_high_risk_changes_test.dart': (
    reason: 'Only classifies Markdown path strings.',
    evidence: {
      ..._studioSourceFiles,
      ..._ciToolFiles,
      'test/unit/tooling/classify_high_risk_changes_test.dart':
          '.md | CONTRIBUTING | README | doc/ | git checkout | ls-files | website/ @242939ae',
    },
    gate: null,
  ),
  'test/unit/tooling/companion_package_contents_test.dart': (
    reason: _tempTree,
    evidence: {
      ..._studioSourceFiles,
      ..._releaseToolFiles,
      'tool/release/stage_companion_package.dart': _stagingToolEvidence,
      'test/unit/tooling/companion_package_contents_test.dart':
          '.md | CHANGELOG | README | SKILL | doc/ | skills/ | website/ @16f402c7',
      'tool/release/companion_pub_preflight.dart': 'cp -r | listSync @c41e5ac3',
    },
    gate: null,
  ),
  'test/unit/tooling/companion_pub_preflight_test.dart': (
    reason: _tempTree,
    evidence: {
      ..._studioSourceFiles,
      ..._releaseToolFiles,
      'tool/release/stage_companion_package.dart': _stagingToolEvidence,
      'tool/release/companion_pub_preflight.dart': 'cp -r | listSync @c41e5ac3',
    },
    gate: null,
  ),
  'test/unit/tooling/core_archive_test.dart': (
    reason:
        'Runs the archive gate against temp roots and stubbed pub commands; the pin tool is not read for Markdown.',
    evidence: _pinTableFiles,
    gate: null,
  ),
  'test/unit/tooling/genkit_package_score_test.dart': (
    reason:
        'Clones and shows files of a fixture repository it creates in a temp directory.',
    evidence: {
      'test/unit/tooling/genkit_package_score_test.dart':
          'git checkout | git clone | git show | listSync @31c4ebf2',
      'tool/ci/check_genkit_package_score.dart':
          'git clone | git ls-tree | git show @cd14beba',
      'tool/release/stage_companion_package.dart': _stagingToolEvidence,
    },
    gate: null,
  ),
  'test/unit/tooling/install_doc_versions_test.dart': (
    reason: _tempTree,
    evidence: {
      ..._studioSourceFiles,
      ..._releaseToolFiles,
      'test/unit/tooling/install_doc_versions_test.dart':
          '.md | CHANGELOG @41e4b6f0',
    },
    gate: null,
  ),
  'test/unit/tooling/litert_lm_tokenizer_fixture_test.dart': (
    reason: _validationTooling,
    evidence: {..._studioSourceFiles, ..._ciToolFiles},
    gate: null,
  ),
  'test/unit/tooling/native_default_consumer_qualification_test.dart': (
    reason:
        'Runs the qualification driver against a fixture core in a temp directory with git faked.',
    evidence: {
      'test/fixtures/native_default_consumer_qualification/qualify.py':
          'ls-files @6132cdc6',
      'test/fixtures/native_default_consumer_qualification/test_qualification.py':
          'git archive | ls-files @d97a8670',
    },
    gate: null,
  ),
  'test/unit/tooling/native_default_consumer_qualification_workflow_test.dart': (
    reason:
        'Names the qualification driver in argv assertions; runs only path-initializer and preflight fakes, not its tracked-source export.',
    evidence: {
      'test/fixtures/native_default_consumer_qualification/qualify.py':
          'ls-files @6132cdc6',
    },
    gate: null,
  ),
  'test/unit/tooling/prepare_workspace_test.dart': (
    reason:
        'The tool it runs discovers pubspec.yaml files under example and packages.',
    evidence: {'tool/prepare_workspace.dart': 'listSync @df152aa5'},
    gate: null,
  ),
  'test/unit/tooling/preview_guard_test.dart': (
    reason:
        'Runs the guards against fixture checkouts it writes to temp directories.',
    evidence: {..._studioSourceFiles, ..._ciToolFiles},
    gate: null,
  ),
  'test/unit/tooling/run_llama_cpp_chat_tests_script_test.dart': (
    reason: _llamaCppSource,
    evidence: {
      'tool/testing/prepare_llama_cpp_source.sh':
          'git checkout | git clone @76383f94',
    },
    gate: null,
  ),
  'test/unit/tooling/run_local_e2e_test.dart': (
    reason: _validationTooling,
    evidence: {
      ..._studioSourceFiles,
      ..._ciToolFiles,
      'test/unit/tooling/run_local_e2e_test.dart': 'listSync @29beddcf',
    },
    gate: null,
  ),
  'test/unit/tooling/run_template_parity_suites_script_test.dart': (
    reason: _llamaCppSource,
    evidence: {
      'tool/testing/prepare_llama_cpp_source.sh':
          'git checkout | git clone @76383f94',
    },
    gate: null,
  ),
  'test/unit/tooling/sync_stable_diffusion_bindings_script_test.dart': (
    reason: 'Its Python tests list a temp header tree.',
    evidence: {
      'tool/native/test_sync_stable_diffusion_bindings.py':
          'glob | listdir @91842abd',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_aggregate_test.dart': (
    reason:
        'Aggregates temporary JSON run reports against locked JSON profiles. '
        'The selected CLI command reads no Markdown.',
    evidence: {
      ..._studioSourceFiles,
      ..._validationFiles,
      ..._pinTableFiles,
      'tool/testing/validation/coverage_catalog.dart': '.md @e8e57e8f',
      'tool/testing/validation/remote.dart': 'listSync @98b30580',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_android_java_home_test.dart': (
    reason: _validationTooling,
    evidence: {
      ..._studioSourceFiles,
      ..._validationFiles,
      ..._pinTableFiles,
      'test/unit/tooling/validation_android_java_home_test.dart':
          'git checkout @b7f52263',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_android_staged_model_test.dart': (
    reason:
        'Builds and verifies a temporary Android bundle from copied pins and '
        'a JSON profile. All build and provider commands are mocked.',
    evidence: {
      ..._studioSourceFiles,
      ..._validationFiles,
      ..._pinTableFiles,
      'tool/testing/validation/remote.dart': 'listSync @98b30580',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_embedding_profile_test.dart': (
    reason: _validationTooling,
    evidence: {
      ..._studioSourceFiles,
      ..._validationFiles,
      ..._pinTableFiles,
      'tool/testing/validation/coverage_catalog.dart': '.md @e8e57e8f',
      'tool/testing/validation/remote.dart': 'listSync @98b30580',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_image_profile_test.dart': (
    reason: _validationTooling,
    evidence: {
      ..._studioSourceFiles,
      ..._validationFiles,
      ..._pinTableFiles,
      'test/unit/tooling/validation_image_profile_test.dart':
          'git checkout @b7f52263',
      'tool/testing/validation/remote.dart': 'listSync @98b30580',
    },
    gate: null,
  ),
  'test/unit/tooling/tracked_lockfile_path_versions_test.dart': (
    reason:
        'Lists tracked pubspec locks and reads YAML plus the verifier source. '
        'It inspects the CLI callsite without executing the Markdown checks.',
    evidence: {
      ..._studioSourceFiles,
      ..._releaseToolFiles,
      'test/unit/tooling/tracked_lockfile_path_versions_test.dart':
          'ls-files @037b312f',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_internal_diagnostic_test.dart': (
    reason: _validationTooling,
    evidence: {
      ..._studioSourceFiles,
      ..._validationFiles,
      ..._pinTableFiles,
      'test/unit/tooling/validation_internal_diagnostic_test.dart':
          'ls-files @189218d2',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_ios_staged_model_test.dart': (
    reason:
        'Builds a temporary XCTest bundle from copied pins, an Xcode project, '
        'and a JSON profile. Build commands use a fake executor.',
    evidence: {..._studioSourceFiles, ..._validationFiles, ..._pinTableFiles},
    gate: null,
  ),
  'test/unit/tooling/validation_npu_test.dart': (
    reason: _validationTooling,
    evidence: {..._studioSourceFiles, ..._validationFiles, ..._pinTableFiles},
    gate: null,
  ),
  'test/unit/tooling/android_consumer_route_test.dart': (
    reason:
        'Uses a temporary Android instrumentation envelope and the binary raw-export decoder.',
    evidence: {
      'tool/native/sync_native_release_pins.py':
          '.md | CHANGELOG | README | find | git archive | git show | website/ @6290783b',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_remote_test.dart': (
    reason: _validationTooling,
    evidence: {
      ..._studioSourceFiles,
      ..._validationFiles,
      ..._pinTableFiles,
      'test/unit/tooling/validation_remote_test.dart': 'listSync @77dc52cc',
      'tool/testing/validation/coverage_catalog.dart': '.md @e8e57e8f',
      'tool/testing/validation/remote.dart': 'listSync @98b30580',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_speech_test.dart': (
    reason:
        'The fake command executor reads no Markdown. The test reaches the '
        'validation manifest only through static imports.',
    evidence: {
      'packages/llamadart_validation/lib/src/manifest.dart': '.md @13678482',
    },
    gate: null,
  ),
  'test/unit/tooling/validation_speech_profile_test.dart': (
    reason:
        'Builds temporary bundles from pins and locked JSON profiles, edits '
        'a temporary XCTest plist, and grades synthetic speech reports.',
    evidence: {
      ..._studioSourceFiles,
      ..._validationFiles,
      ..._pinTableFiles,
      'tool/testing/validation/remote.dart': 'listSync @98b30580',
    },
    gate: null,
  ),
  'test/unit/tooling/verify_release_docs_companion_core_constraint_test.dart': (
    reason: _tempTree,
    evidence: {
      ..._studioSourceFiles,
      ..._releaseToolFiles,
      'test/unit/tooling/verify_release_docs_companion_core_constraint_test.dart':
          'git checkout @9722dc41',
    },
    gate: null,
  ),
};
