# CI impact selection

`tool/ci/select_jobs.py` selects the core CI jobs and portable bundle targets
from a complete Git diff. Both workflows still report a final status for every
PR. A path filter must not prevent a required workflow from reporting. Pushes
to `main` route macOS checks to [Main macOS CI](#main-macos-ci).

## Selection boundary

| Changed inputs | Core checks | Portable builds |
|---|---|---|
| Documentation (including `MIGRATION.md`), website, docs tooling | Docs build/tool tests plus version and bridge-pin checks | None |
| Any path | Adds `Markdown Tests`, unless the Linux VM tests are selected | None |
| A Linux VM selection on a push, manual run or guard-input PR | Also runs `Markdown-Free Tests` against root suites outside the Markdown inventory | None |
| Published skills, Dartdoc options, `docker/`, `screenshots/`, Dependabot configuration | Root static checks and Markdown Tests | None |
| PR description template | Markdown Tests (template and release-note contracts) | None |
| Root `.dockerignore` | Markdown Tests | None |
| `.github/CODEOWNERS` or `.pubignore` | Root static checks and Linux VM tests (ownership and package archive contracts) | None |
| Root `.gitignore` | Full fallback. Root ignore rules affect the clean-tree checks in the Model Store, Apple companions and validation bundles. | Linux desktop, Web and iOS inputs on PRs. All targets on pushes. |
| `codecov.yml` | Linux VM tests. Coverage calculation and Codecov upload run after merge. | None |
| `.gitattributes` | Full fallback. Git attributes can change checkout bytes across platforms, including hash-checked fixtures. | Full fallback targets |
| Listed local tools, native Python test fixtures and PR head-update evidence schema | Root static checks and Markdown Tests | None |
| Listed tooling inputs read by Linux VM suites, including most LiteRT-LM template sources and the release changelog collector | Root static checks and Linux VM tests | None |
| Listed shell scripts exercised by POSIX root suites, including the release candidate verifier and Genkit release helpers | Root static checks, Linux VM tests and macOS native shards | None |
| Listed tooling inputs read by host VM suites, including `tool/litert_lm_templates/gemma4.jinja` and the core and companion release checks | Root static checks, Linux VM tests and macOS and Windows native shards. The shared package stager also runs Genkit. | None |
| Local E2E runner (`tool/testing/run_local_e2e.dart`) | Root static checks, Linux VM tests, macOS and Windows native shards, and Web Chat Contract | None |
| Markdown suite inventory (`tool/ci/markdown_test_suites.txt`) | Root static checks, Linux VM tests, macOS and Windows native shards, and Markdown-Free Tests | None |
| Bridge tag checker | Root static checks, Linux VM tests, Chrome and macOS and Windows native shards | None |
| Bridge asset fetch script | Bridge tag checker lanes, Web Chat Contract and Example Package Tests | All targets. The existing PR deferrals still apply. |
| Genkit or Model Store package | Affected package checks and root Linux VM tests | None |
| Studio core or UI package (`web/`, `windows/`, `linux/` packaging vs shared/macOS) | Studio core and Flutter UI format, analysis and VM tests; `studio-macos` for non-exempt inputs; Web files also run version and bridge-pin checks | None |
| One companion package | Root static checks, affected package's Flutter/SwiftPM/publish checks, Apple cache check, root Linux coverage and full macOS/Windows VM checks, Studio + `studio-macos`, Web Chat consumer | Android, Web, iOS inputs |
| Validation package tests/schemas or unbundled assets (`process_memory_test.dart` / `process_memory_probe.dart` also run Mac memory) | Root static checks, Linux VM tests, private suite and Flutter consumer contracts | None |
| Validation assets the chat app bundles (`flutter.assets`, such as profiles) | Same validation checks and Web Chat | None |
| Validation implementation/dependencies | Same validation checks, Mac memory and Web Chat | All desktop and app targets |
| Validation provider/build helpers | Same validation checks (no Mac memory) | All desktop and app targets |
| Android/Web/Linux/Windows chat packaging | Root static checks and Linux VM tests; Web Chat/harness as applicable | Affected app target (Android/Web) |
| iOS/macOS chat packaging | Root static checks, Linux VM tests, Apple cache check and Mac native shards | iOS inputs (`ios/`) |
| Other chat app implementation/dependencies (`lib/**`, `pubspec.*`, `integration_test/**`, `physical_ios_speech_e2e_support_test.dart`) | Static, Linux VM tests, private harness, Apple cache check, Web Chat | All app targets |
| Chat app unit tests (other than `physical_ios_speech_e2e_support_test.dart`) | Static, Linux VM tests and Web Chat | None |
| DartPad GGUF example (non-Markdown files under `example/dartpad_gguf/`) | Root static checks, Example Package Tests (VM and Chrome), and Markdown Tests | None |
| Basic App, Laya Command Bar, Laya Tetris, llamadart CLI, llamadart Server, TUI Coding Agent | Root static checks, Example Package Tests and Markdown Tests. Basic App files imported or read by root suites also select Linux VM and those suites' Chrome or native lanes, including the smoke YAML and native C++ reference | None |
| Training notebook (`example/training_notebook/`) | Root static checks including the package archive, and Markdown Tests | None |
| Root `test/**` (extant Linux-only leaf suite on PR vs host-sensitive suite, helper/fixture, deleted/unknown, or push) | Static, all Linux VM tests, Chrome and Windows host tests; Mac native shards only when `test_shards.dart hosts-json` reports host-relevant or on helper/fixture/push/probe-failure; shared fixtures/helpers also run Studio, plus `studio-macos` and Apple cache except on a PR into `main` | None |
| Browser backend trees (`lib/src/backends/web/**`, `lib/src/backends/webgpu/**`) | Non-Mac full graph (Linux, Chrome, Windows native, Ubuntu Studio, Web Chat, Genkit, Model Store, examples) with zero Mac allocations | Linux desktop, Web and iOS inputs on PRs. Windows desktop and Android also run on pushes. |
| Root runtime/hooks/dependencies, unclassified example inputs, conditional backend entrypoints | Full behavioral graph | All targets; a PR defers Windows and macOS desktops and Android unless it changes their build inputs (`.flutter-version` included for both desktops) |
| `lib/**` other than `lib/src/hook/` on a PR into `main` | Full behavioral graph including Mac native shards, without Companion Packages (macOS) or `studio-macos`. [Main macOS CI](#main-macos-ci) runs those after merge | As above |
| Workflow/selector or unclassified paths | Full behavioral graph. Workflow and action changes also run the synthetic artifact roundtrip. | All targets; a PR defers `windows-2022`, `macos-15` and `android` unless it changes their build inputs (`validation_bundles.yml`, `select_jobs.py`, `hook/`, `lib/src/hook/`, `pubspec.*`, `.flutter-version` for `windows-2022` and `macos-15`, `tool/testing/validation*`, or compiled `packages/llamadart_validation/`) |
| Missing, empty or invalid diff; explicit manual run | Full fallback including the synthetic artifact roundtrip | All targets |

Selections combine for mixed changes. Version checks already executed by the
root static job are not duplicated in the docs-only job. Root suites import,
copy and read files throughout `example/chat_app/`,
`packages/llamadart_validation/` and `tool/testing/validation*`, so every
change there runs the Linux VM tests: no list of files or suites stands in for
them. `test_select_jobs.py` fails when a root suite imports a file whose change
would not run them. They run on Linux only; a change there adds no macOS or
Windows `Test Native`. The consumer job runs the Flutter validation
controller/app tests and is omitted when Web Chat, which runs all Flutter app
tests, is selected.
Root static checks validate shipped skills, Docker files and pub.dev screenshots
through the core archive check and Pana, and run the Dependabot package inventory test. Docker
builds use local scripts.

The tool rules in `select_jobs.py` list exact paths. New tools and fixtures
default to the full fallback until their consumers are traced. The production
Web smoke's Python imports, the native sync allowlist, the changelog cutover
and resolutions, and the release tag grammar fixture retain full selection.
Validation tooling keeps its bundle-aware rule. Every validation bundle
reads the bridge asset fetch script to record the pin in provenance, and the
Web build runs it. Check
indirect imports, script calls, fixture readers and host shard membership
before adding a path. Markdown Tests already runs the PR head-update schema
test, and Analyze runs the Python native-sync suites that read their fixtures.
The local E2E runner's readers are the Web Chat production smoke, the
LiteRT-LM smoke workflow (with its own path filter), the test matrix tool,
and the root suites `run_local_e2e_test.dart`, `test_matrix_test.dart`,
`litert_lm_tokenizer_fixture_test.dart` and `markdown_test_suites_test.dart`.
The Markdown inventory guard reads the runner through its evidence digest.
The chat app LiteRT-LM integration test and the decision-engine Web test cite
the runner in comments.
The Jinja source-reading cases run on the VM. Changes to the generated Dart
templates under `lib/` select the full runtime graph.

For DartPad GGUF, the root static job runs `public_entrypoints_test.dart` and
`dartpad_examples_imports_test.dart` in place of the Linux VM shards.
Markdown-only changes in the listed examples run the docs jobs and Markdown
Tests, including the link check for Markdown shipped in the package. Nested
`.gitignore` files in the six other example packages and the notebook tree
retain the full fallback for bundle clean-tree checks. Laya Tetris deployment
has its own push filter.

The selector tests inventory tracked root entries and immediate directories
under `example/` and `tool/`. Classify additions explicitly in the test.
Unknown paths still trigger the full fallback, including Markdown in a new
example directory. The tests check every tracked file in the example rules,
check that literal file references from tracked sources retain the readers'
jobs, and pin the narrow tooling groups and release and bridge reader inventory.
Web Chat Contract installs no system packages, so an Ubuntu mirror outage cannot fail the required job.
The private harness also checks APK integrity.

PR diffs use the merge base of the immutable base/head revisions; push diffs use
the event's before/after revisions. Checkout fetches history. Renames include
both source and destination; deleted paths remain inputs. Git's NUL-delimited
output preserves whitespace and avoids API file-count limits. Missing history,
invalid event metadata and malformed inventory fall back to full work. Paths and
revision inputs are never interpolated into shell code. Changes to the selector
itself select the full behavioral graph.

The existing `Test Linux & Web (with Coverage)` status now aggregates **all**
selected core jobs. It runs with `always()` and rejects failed, cancelled,
missing or unexpectedly skipped selected jobs. Only deliberately unselected
jobs may be skipped. The bundle result applies the same rule to target matrices.
This is executable job accounting, not a new repository protection setting.

Linux Package and Runtime Checks shares one Ubuntu checkout and Flutter setup
for Model Store, native prompt reuse parity and the model-free validation
harness. Each check keeps its own selector output. A failed check leaves the
other selected checks runnable. The aggregate requires a successful outcome
from every selected step, including when the shared job reports success.

The shared job replaces the Model Store (checkout core), Native Prompt Reuse
Parity and Validation harness (model-free, ubuntu-latest) statuses. Their
steps report through the unchanged Test Linux & Web (with Coverage) aggregate.
Validation harness (model-free, windows-latest) retains its name. It runs the
process memory suite when selected and the Windows native matrix is absent.

`Markdown Tests` runs only the root suites listed in
`tool/ci/markdown_test_suites.txt`, for every change that selects no Linux VM
tests. It carries no coverage, so a Markdown-only commit uploads none to
Codecov. Every path selects it, not only Markdown: any file a root suite
reaches can start reading Markdown without a test changing. Website changes
run the site build script's root suite here. Genkit and Model Store package
changes select the Linux VM tests because root tooling also reads their
package files.

`markdown_test_suites_test.dart` keeps the inventory complete. Every root suite
whose static reach shows Markdown evidence must be listed in the inventory or
be an exemption in `test/unit/tooling/support/markdown_reader_exemptions.dart`;
the engine is `support/markdown_readers.dart`. The check runs in `Markdown
Tests` itself as well as the full graph.

**What discovery follows.** From each suite it follows every import, export and
part URI, including every branch of a conditional directive; `package:` URIs of
a `pubspec.yaml` in the checkout, mapped to that package's `lib`; script paths
named in the source, including literals joined with `p.join`, commas or `+` and
interpolated prefixes; a directory literal beside a script name or glob (and
`unittest discover`); and Python imports. Comments are ignored. A URI that
resolves to no file becomes an `unresolved` token, so a missing or generated
dependency fails closed. The file universe is
`git ls-files --cached --others --exclude-standard`, so ignored and generated
paths, and links that point nowhere, are not followed. Discovery follows
only directives in evidence tables (see the exemption contract).

**What counts as evidence.** A file's tokens are names of Markdown or of a
Markdown directory (`.md`, `README`, `doc/`, `website/`, `skills/`, ...),
`ls-files`, directory walks (`listSync`, `os.walk`, `glob`, `find`, ...) in a
file that also names a checkout-rooted directory (the working directory, the
script's own, or a relative literal), and `git` commands that read tracked
content (`show`, `diff`, `ls-tree`, `cat-file`, `archive`, `clone`, ...) in a
file that mentions `git`. A walk of a temp directory is not evidence.

**Limits.** Discovery reads source text. It cannot see a path assembled at
runtime, a script chosen by an environment variable or a lookup table, a temp
tree repointed at the checkout without a token, or a callee dispatched by name
across a process boundary. The walk and its root token still need to share a
file, and discovery can miss script directories held in variables. Classify
these shapes explicitly by listing the suite or reviewing the code and recording
an exemption. The line digest catches changes on token-bearing lines, so a
read hidden on other lines can escape the static check.

`Markdown-Free Tests` uses three `tool/ci/test_shards.dart markdown-free` shards
to cover every root suite outside `tool/ci/markdown_test_suites.txt`, including
non-gated exempt suites and newly added suites. The selector rejects a missing,
malformed or stale inventory. On Linux, each shard overwrites tracked Markdown
outside `test/` and runs its suites, then deletes those files and runs the same
suites with a fresh Git repository containing one snapshot of the remaining
tracked files. The snapshot preserves Markdown fixtures under `test/` and
gives Git no access to the original checkout's history or deleted blobs.
This checks dependencies on Markdown content and file presence, including
reads through Git.
The job prepares the pinned llama.cpp chat templates, the tiny GGUF model
(`LLAMADART_TEST_MODELS_DIR`) and the conditional Node warmup used by
`Test Linux VM`. On a PR, the job runs if the diff changes any of these guard
inputs or if the change inventory is unavailable, invalid or empty:

- `tool/ci/markdown_test_suites.txt` or `tool/ci/test_shards.dart`
- `test/unit/tooling/markdown_test_suites_test.dart`,
  `test/unit/tooling/support/markdown_readers.dart` or
  `test/unit/tooling/support/markdown_reader_exemptions.dart`
- `tool/ci/select_jobs.py` or `.github/workflows/ci.yml`, which route and run
  the job

The Linux and Web aggregate requires selected shards to pass and unselected
shards to report skipped. To run both passes on a branch before merge,
dispatch `gh workflow run ci.yml --ref <branch>`.

The proof covers exercised Linux paths and the checkout's local Git objects.
Suites gated by `local-only`, other-host paths and reads from separately
fetched repositories are outside that proof
([#1670](https://github.com/leehack/llamadart/issues/1670)).

**Exemption contract.** Each entry is `({reason, evidence, gate})`.

- `evidence` maps every reached file with a token to its sorted tokens joined
  by ` | `, then ` @` and an FNV-1a digest of the file's token-bearing source
  lines (comments dropped, whitespace collapsed, order ignored). The check
  compares it exactly, so a new file, a new token type, a second read that
  reuses a recorded token, a renamed or deleted file, or a helper that gains a
  `README` read fails until someone re-reads the walk root or git call and
  updates the entry. Edits to other lines keep the digest. Evidence is never
  inferred from emptiness.
- A suite exemption needs a `reason` and evidence; one with none is stale. A
  suite cannot be both exempt and listed.
- `gate: 'local-only'` additionally requires the suite to declare that
  `@Tags`, because the job excludes the tag; otherwise it is `null`.
- A helper exemption (`helperExemptions`) removes one non-suite file's tokens
  from every suite's evidence, so claim only what holds for every caller. The
  file must exist, be reached by some suite, and still carry exactly the
  recorded tokens.
- Discovery follows import, export and part directives in an evidence table
  (`evidenceTables`). The table records paths and tokens from other files.
  The inventory test parses each table and allows only directives, typedefs and
  top-level `const` variables. This keeps runtime reads out of table declarations.
  A reference to the table, such as a selector guard input, adds no discovery
  edges for those recorded paths. Directives discovery cannot follow, such as
  SDK or external package imports, add an `imports` token. Every evidence
  table is a `Markdown-Free Tests` guard input, so a PR that edits one runs
  both passes.
- An unresolved import, an unreadable file, or an unclassified suite with
  evidence is a problem. Nothing is skipped silently.
- A host OS is no gate: the job runs on Linux only. A suite that can use
  Markdown on one OS alone compares that text with a fixture on every OS and
  is listed, so the text changes only with the fixture, which selects the
  host tests (`macos_litert_lm_prepare_app_script_test.dart`).

The inventory, shard selector, discovery engine, exemption evidence and
contract test have explicit CODEOWNERS assignments. Owner approval depends on
repository rules.

**Branch protection as of 2026-12-17.** The active "Protect main" ruleset
(29575042) requires `Analyze & Lint`, `PR changelog`, `Select affected checks`
and `Docs Build Check`. It requires review-thread resolution and squash merges,
with zero required approvals and code-owner approval disabled. The active
"Copilot review for default branch" ruleset (16193138) requests Copilot review.
Both rulesets block deletion and non-fast-forward pushes. Check current rules
with `gh api repos/leehack/llamadart/rules/branches/main`.

`Test Linux & Web (with Coverage)` verifies the selected Markdown jobs but is
currently optional on `main`. The repository owner can make it a merge gate by
adding it to the required checks in "Protect main". Enforcing code-owner
approval requires enabling it in the same ruleset and keeping an appropriate
bypass if the sole owner needs to merge their own PRs. The active "Patch
release branches" ruleset (28124005) already requires the aggregate,
`PR changelog` and `Backport` on `release/*.x`, with code-owner approval optional.

Root tests run as file shards: Linux VM (3), Markdown-Free Tests (3), Chrome
(3), macOS `Test Native` (2) and Windows `Test Native` (1 `windows-tooling`,
1 `windows-runtime`).
`Test Native` (`test-other-os`) builds its `matrix.include` from separate
`macos-native` and `windows-native` decisions (`test-other-os-matrix`), so a
PR can run Windows-only or Mac-only shards instead of always allocating both.
On PRs where Mac admission depends solely on extant changed root `*_test.dart`
files, a cheap `preflight` step requests Dart 3.13.1 and `select_jobs.py`
queries `dart tool/ci/test_shards.dart hosts-json` (which uses the same
`hostReasons` and transitive import graph as `hosts` and `laneFiles`, plus
transitive consumption by host suites). Missing SDK, missing/unreadable files,
or malformed/partial output conservatively admit Mac tests.

On `main`, the dedicated macOS workflow selects from the cumulative range
since its last successful run. The ordinary push workflows keep incremental
selection for Linux, Windows, Web and app bundles.

**Cancelled hosted jobs.** Rerun unacquired CI jobs evaluates failed `CI`,
`Main macOS CI` and `Validation bundles` attempts. It requests a failed-jobs
rerun only when at least one cancelled job has no runner or steps and its check
annotation confirms GitHub could not acquire a runner. The unsuccessful jobs
must be confirmed acquisition failures or the failed workflow aggregate.
Timeouts, test failures and manual dispatches of target workflows are ineligible.
Attempts 1–3 can request a retry. A PR attempt must belong to the newest run of
its workflow for an open PR's current head. Main macOS CI requires the newest
run on `main`. Validation bundles retries `pull_request` runs and `push` runs
on `main` or `release/M.m.x`. Each eligible push is evaluated for its own commit.

Dispatch the rerun workflow on `main` with `run_id`, `attempt` and
`dry_run=true` to inspect its decision. For manual triage, check runner
assignment, steps and `gh api repos/leehack/llamadart/check-runs/<job-id>/annotations`.
For a historical run or one that exhausted its automatic retries, confirm runner
acquisition was the only root failure, then run `gh run rerun <run-id> --failed`
after capacity returns.

Linux VM and Chrome run every root test file; macOS and Windows run only the
host tests described under "Host OS lanes". `tool/ci/test_shards.dart` lists
every root `*_test.dart` file and assigns each to exactly one shard of each
lane that runs it, longest first onto the
lightest shard, using suite times in `tool/ci/test_shard_weights.json`; a new
file counts as the median suite until the weights are refreshed
(`doc/testing_matrix.md`, "Test timing and shards"). Windows keeps tooling and
runtime suites in separate processes: a tooling suite's `dart run` child cannot
replace `.dart_tool/lib` DLLs a native suite in the same process holds open.
Stale weights only unbalance shards; they cannot drop or repeat a file.
A suite deletion can leave its weight in place until the timing source is
refreshed with reports that omit the suite. A shard count is the length of its
matrix, which `ci_workflow_selection_test.dart` checks against the selector call.
VM shards keep `-j 1 --exclude-tags
local-only` and their own LiteRT-LM temp canary.
Each Linux VM shard has a 45-minute timeout with coverage and 30 minutes otherwise.
Coverage is collected after merge only: it doubles the Linux VM time. The
selector's `coverage` output is false for pull requests and true for pushes
to `main` and manual runs. Then each Linux shard runs with `--coverage` and
uploads its raw VM coverage, and `Test Linux VM (with Coverage)` waits for
every shard, formats their combined raw coverage with `format_lcov.dart`
exactly as one full run would, enforces the **70%** threshold and uploads to
Codecov. A PR's Linux shards run the same files without coverage, and that
job is skipped. **The threshold is enforced post-merge:** a drop fails the
`main` run, its `Test Linux & Web (with Coverage)` aggregate and the chat app
deploy, and the job adds an error annotation and a step summary naming the
commit. Run the `coverage-lib` matrix row locally before merging a change that
may lower coverage. The aggregate requires the shards (`SHARD_JOBS` in the
selector) whenever root Linux tests are selected, and the coverage job only
when coverage is also selected. The selector validates the complete host
matrix, and the aggregate rejects any selected matrix result other than
`success`. Shard by whole files: most of the Chrome lane is dart2js compiling
each suite, and on the VM each suite's load and coverage collection would
repeat under `dart test --total-shards`.

On a push to `main` that selects Linux VM tests, `Markdown-Free Tests` runs
both passes. A failure fails the Linux and Web aggregate and blocks that
push's chat app deploy. A Markdown dependency missed by static discovery can
therefore surface after merge on a PR that leaves the guard inputs untouched.

Shards add jobs against the account's concurrent-job cap (20 jobs, 5 of them
macOS, shared with `llamadart-native`), so counts are set so that no shard
outlasts the longest unsharded job (`Web Chat Contract`) by much. Windows shards start Python once before their tests, since any
shard's tooling suites may be the first to start it. `Genkit` runs its lower
bound and published checks and its checkout-core, real-model and browser
checks as two matrix legs.

Checks share a job to stay under GitHub Free's limit of 5 concurrent macOS jobs
across the owner's repositories, and each keeps its own selection on its step:
`Companion Packages (macOS)` runs on `macos-latest` when `companion-job` is true (the OR of
selected `companions`, `macos-validation-memory`, and `apple-cache`), then runs
only the selected steps (`companions` packages, `Test validation process
memory` via `macos-validation-memory`, and the Apple companion cache-transition
setup/test via `apple-cache`), each even if an earlier one failed. When the
validation harness is selected, the Windows process memory test runs in
`windows-runtime` shard 1 if `windows-native` is true. Otherwise, it runs in the
standalone `Validation harness (model-free, windows-latest)` job via
`validation-harness-windows`. The Genkit job runs
Dart 3.12.0 lower bounds on a fresh tree before it sets up Flutter, so
`FLUTTER_ROOT` and Flutter's Dart cannot affect them.

`Studio packages` checks both checkout-only Studio packages together on Ubuntu.
Both Studio CI jobs read `packages/llamadart_studio/.flutter-version` and pass
its Flutter version (3.50.0, with Dart 3.14.0) directly to the setup action.
The Ubuntu job checks that Studio's tracked `pubspec.lock` stays clean
immediately after `flutter pub get` with that SDK.
Studio changes select this lane without root runtime tests or portable bundles;
shared runtime and companion changes also select it because Studio consumes them.
Studio Web files also select the shared version and bridge-pin checks.
Root formatting uses `dart tool/ci/check_format.dart` to skip only these two
Studio packages, whose Dart language version requires their independent SDK;
all other package and example directories remain in the root formatter.
The lane runs model-free VM tests with isolated temporary directories. The dedicated
`studio-macos` job runs on `macos-15` and checks native lifecycle and accessibility
regressions against the SPM Flutter framework when `studio-macos` is true (all
non-packaging Studio inputs, companions, root fixtures/helpers, and shared/full
changes; exempting `packages/llamadart_studio/{web,windows,linux}/`, and root
library and test helper changes on a PR into `main`).

Full CI uses four macOS jobs: two native shards, Companion Packages, and
the Studio macOS job. Validation bundles have their own target selection.

`Example Package Tests` runs the model-free tests (`--exclude-tags
local-only`) of every example package except the chat app, which Web Chat
covers, as one Ubuntu job in the full graph. `ci_workflow_selection_test.dart`
fails when an example package with a `test/` directory has no step there.

Obsolete PR CI runs cancel within the same PR. Every non-PR CI run uses its
own run ID as its concurrency group, so consecutive main pushes and manual
runs retain all selected checks, including runs waiting for a runner. Disabling
`cancel-in-progress` alone on a shared group would still replace its pending
run. Ordinary push CI uses that event's before/after diff. Retaining
each run preserves the checks selected for each merge (#1646). The separate
macOS workflow accounts for intervening merges through its cumulative range.

Obsolete PR bundle runs cancel. Manual runs and pushes to `main` or
`release/M.m.x` have unique concurrency groups. On a `main` push, Main macOS CI
builds the selected macOS desktop bundle and the bundle workflow builds the
remaining selected targets. On a patch-branch push, the bundle workflow builds
every selected target, including macOS. A pull request defers Windows and macOS
desktop builds and the Android build until after merge unless it changes their
build inputs. The selector keeps these builds on PRs that change the bundle
workflow, the selector, `hook/`, `lib/src/hook/` (native pins), root
`pubspec.yaml`/`pubspec.lock`, compiled validation package code or bundle
tooling (`tool/testing/validation*`). The Windows and macOS desktop builds also
select on `.flutter-version` changes. Android also selects on chat app sources
outside its tests and other platforms' folders, and the Apple companions'
`lib/` and `pubspec.yaml`. Their Dart code still compiles in the PR's Linux
desktop and Web builds. A deferred target is absent from the matrix.
`Validation bundle result` still requires every selected matrix to pass, even
when `Desktop windows-2022` is absent. A break in a deferred build first shows on
the push to `main` or the patch branch after merge.

Windows Flutter jobs use `.github/actions/setup-flutter` to extract cold SDK
downloads with Windows System32 `tar.exe`. Changes to the action select the
Windows validation bundle and LiteRT-LM smoke on PRs.

## Main macOS CI

Every `main` push event queues `main_macos.yml`. When a run starts, it
uses the last successful run of that workflow on `main` as its baseline and
checks the commit that triggered the new run. It unions the changed paths
from each first-parent commit in between, including both sides of renames
and paths restored by later pushes. The selection step uses the workflow
token to read Actions run history. If the run list or Git history cannot
establish a usable baseline, the lane selects all macOS checks. A failed
or cancelled run cannot become the baseline.

The lane runs the selected native shards, Studio lifecycle and accessibility
tests on `macos-15`, Companion Packages on `macos-latest` (including the Apple
cache and process memory checks), and the portable desktop bundle on
`macos-15`. `Main macOS result` checks all selected jobs. The concurrency group
for first attempts is scoped to the triggering ref. It lets the active run
finish and keeps one waiting run. A newer queued run on that ref can replace
the waiting run. Reruns use their own run ID so older runs cannot replace a
waiting first attempt. Selection starts from the last successful baseline, so
changes from an intervening replaced run stay in the cumulative range.

The two-hour schedule is a best-effort backstop. GitHub can delay or drop a
scheduled run. Dispatch the workflow on `main` to recover after missed events,
including pushes that GitHub does not turn into workflow runs.

The ordinary `main` push workflows use their own push diff for the remaining
jobs. Chat deployment waits for the core non-macOS result and its Web Chat
artifact. PRs, ordinary manual runs, and release-branch pushes still use
their existing macOS selection and check names, except that a PR into `main`
leaves to this lane the macOS checks that root library and root test helper
changes cannot reach before merge. Companions import no root library code,
the process memory probe reaches it only through a fake speech adapter, the
Studio macOS tests reach it only through Studio with fake engines, and the
Apple cache check exercises the hook, not library behavior. Library code can
behave differently on macOS, so every `lib/` change keeps the Mac native
shards. `lib/src/hook/`, root `hook/`, `pubspec.*`, workflows, the selector,
Apple, companion, Studio, chat app and unclassified paths keep their full PR
selection. A PR into a release branch keeps the full selection, and the
release-branch push runs it again. CI does not rerun when a PR is retargeted
(`edited` is not a trigger), so a PR moved from `main` to a release branch
keeps its deferred selection until a push, reopen or label change reselects.

## Host OS lanes

macOS and Windows `Test Native` run a root test file only when it can behave
differently by host OS; every other file is platform-neutral and runs on
Linux (and Chrome where it supports the browser). `hostReasons` in
`tool/ci/test_shards.dart` decides from the source, so a new test lands in the
right lanes without a list to maintain. A file runs on every OS when:

- it is in a host-bound area: `test/unit/backends/{llama_cpp,litert_lm,stable_diffusion,native}/`,
  the files directly in `test/unit/backends/` and `test/integration/`,
  `test/unit/hook/`, `test/unit/platform/`, `test/integration/backends/` or
  `test/e2e/`;
- it is a `*_io_test.dart` (a `dart:io` implementation);
- it, or a `test/` helper it imports, imports `dart:ffi`, `package:ffi`, a
  native runtime (`lib/src/backends/{llama_cpp,litert_lm,stable_diffusion,native}/`),
  `lib/src/platform/io/`, `lib/src/hook/` or `hook/`, loads a test model
  (`TestHelper`, `LLAMADART_TEST_MODELS_DIR`) or constructs `LlamaBackend()`;
- its own source checks the host OS (`Platform.isWindows` and the like, an OS
  in `@TestOn`, `onPlatform:`), other than a lone
  `skip: Platform.isWindows ? <reason> : false` POSIX guard; or
- its own source imports both `dart:io` and `package:path` (host paths); or
- `hostHistoryTests` lists it with evidence of an OS-only failure the rules
  miss.

`dart tool/ci/test_shards.dart hosts [<file>...]` prints each file's lanes and
reasons. Of the test files that Windows- or macOS-specific fixes touched in
`git log`, the rules keep all but two on those lanes: `prepare_workspace_test`
(#678, now in `hostHistoryTests`) and `safe_pr_head_update_test`, whose
Windows fix only normalized the test's own CRLF checkout. Template, parser,
grammar, engine-logic tests with fake backends and tooling without a host
branch run on Linux only. `test_shards_test.dart` pins the rules, rejects
`hostHistoryTests` entries the rules already cover, and checks that macOS and
Windows run the same files and that no file restricted away from Linux misses
them; Linux VM runs every file, so no file is in zero lanes.

## Retained protections and separate work

Full runtime and shared changes still execute every root test on the Linux VM
and the host tests on macOS and Windows, including tiny native inference and
ABI checks, Windows process and DLL-loader tests, the macOS Apple companion
cache-transition test, Chrome, Web Chat and prompt-reuse parity. Isolated companion work still runs root
consumers, not just package-local tests. No model oracle or coverage threshold
changed. Build success does not qualify real GPU/NPU/device/model execution.

The synthetic Actions upload/download roundtrip runs for workflow or action
changes and when the change inventory is unavailable or manually overridden.
Web Chat retains its real failure-diagnostic upload behavior. Workflow contract
tests validate the selection and aggregate wiring.

Coverage tooling is pinned to **1.16.2**, with the **70%** threshold retained
and enforced post-merge.
This version parses `--workers` but does not forward it to `HitMap.parseFiles`,
which loops over inputs sequentially. Adding `--workers 2` or `4` therefore
would not implement parallel formatting. Benchmark numbers must be identified
as local or hosted measurements and compared on identical raw coverage using
semantic LCOV records, including all hit counts, not just overall percentages.

Integration-repository cleanup remains a separate proposal tracked by #532. #384 remains the
coverage measurement work item; historical latency targets are not claims about
this implementation. No release, publication, runtime pin or settings change is
part of this batch.

## Verify changes

```bash
python3 -m unittest discover -s test/ci -p 'test_*.py'
dart run tool/testing/run_local_e2e.dart --scenario ci-selection
actionlint .github/workflows/ci.yml .github/workflows/validation_bundles.yml
actionlint -ignore '^unexpected key "queue" for "concurrency" section\. expected one of "cancel-in-progress", "group"$' .github/workflows/chat_app_hf_static_deploy.yml .github/workflows/chat_app_hf_pr_preview.yml .github/workflows/chat_app_hf_pr_preview_sweep.yml
```

Actionlint 1.7.12 rejects GitHub's documented `concurrency.queue` key
([upstream issue](https://github.com/rhysd/actionlint/issues/657),
[pending fix](https://github.com/rhysd/actionlint/pull/654)). Retain its unfiltered
diagnostic as evidence before the second invocation: that invocation excludes
only this known schema diagnostic for the listed workflows. Workflow tests
cover queue settings and require the preview sweep to share the preview write
group. Other lint diagnostics still fail.

The scheduled preview sweep checks candidate Space PR numbers in ascending
order, up to ten GitHub GraphQL requests with 100 numbers each. It warns when
the request cap leaves candidates unqueried. The next sweep starts at the
oldest remaining candidate, so newer candidates can stay beyond the cap while
1,000 older candidates remain. Missing PRs and failed batches stay out of the
delete matrix. The matrix takes up to 256 confirmed closed or merged previews,
and each delete job checks its PR again while holding the preview write queue.
This bounds a sweep to ten discovery requests and up to 256 delete-time checks.

Tests cover docs-only and package changes, shared/runtime/unknown inputs,
platform targets, workflow changes, actual Git rename/deletion histories,
invalid/truncated inventories, mixed changes, and aggregate failure/cancellation
semantics. Workflow tests verify every planned job is wired into the aggregate,
dynamic matrices consume the selector, full OS commands survive, and isolated
validation retains root/Flutter consumer tests.

Predicted savings come from omitted jobs and obsolete PR cancellation, not
faster runtime tests. Measure hosted wall time, queue delay and summed job time
separately after approved PR execution; do not report docs-only results as a
full-code speedup or local measurements as GitHub-hosted results.

## Flutter Chrome test shutdown

`flutter test --platform chrome` in Flutter 3.47.1 and 3.50.0 waits indefinitely
for Chrome's DevTools `Browser.close` reply if Chrome exits before the reply
arrives (#1702). These CI lanes use `tool/ci/supervise_chrome_test.py` and
always upload their diagnostics.

| CI lane | Flutter pin | Deadline | Diagnostics artifact |
| --- | --- | --- | --- |
| Web Chat Contract | `.flutter-version` (3.47.1) | 10 minutes | `chat-app-chrome-diagnostics` |
| Studio UI browser tests | `packages/llamadart_studio/.flutter-version` (3.50.0) | 10 minutes | `studio-ui-chrome-diagnostics` |
| DartPad GGUF | `.flutter-version` (3.47.1) | 10 minutes | `dartpad-gguf-chrome-diagnostics` |
| Genkit DartPad | `.flutter-version` (3.47.1) | 10 minutes | `genkit-dartpad-chrome-diagnostics` |

If the command is still running 30 seconds after its JSON reporter's `done`
event and no browser process remains, the supervisor stops it, warns, and
records `browser_close_stall` in `result.json`. It returns 0 for a successful
run with at least one test or 1 for a failed test run. Other stalls fail at the
deadline. Model Store uses `dart test -p chrome`, which stops Chrome with a
signal and has its own timeout and cleanup diagnostics.

At each independent Flutter pin roll, check that the candidate contains the
[upstream shutdown fix](https://github.com/flutter/flutter/pull/196211).
For that lane, suppress the `Browser.close` acknowledgement and confirm that
raw Flutter exits 0 after the passing suite. Verify Linux child cleanup and
that a genuine test failure still yields a nonzero exit before retiring that
lane's reporter recovery. Keep Model Store's Dart runner and diagnostics.

## Tested Web deployment and previews

Web Chat Contract builds the production root (`/`) without image assets and
runs mock and real tiny-GGUF browser smokes. On canonical-repository main pushes
and manual main runs that select Web Chat, Build chat app for Hugging Face
builds with `--image`, runs the same smokes against that artifact, and uploads
it. The production reusable workflow waits for both jobs and the existing
all-selected-checks aggregate to succeed. An
explicit cancellation status check prevents intentionally skipped ancestors from
triggering GitHub’s implicit `success()` skip propagation; failed or skipped
direct requirements still block deployment. It
verifies the same run's artifact ID, archive digest, source commit/tree, pinned
Flutter version, production build target, and image asset checksums before
uploading those files to HF.
It does not install Flutter or rebuild. HF's README remains hosting metadata.

Directly before the upload, `tool/ci/deploy_guard.py` fetches `main` and
compares its tip with the artifact's commit:

| `main` since the artifact's commit | Outcome |
|---|---|
| Unchanged | Upload and verify. |
| Only commits that would not select Web Chat on their own, such as a docs-only change | Upload and verify; a notice names `main`'s tip. |
| Web Chat inputs differ at `main`'s tip | Superseded: upload and verification are skipped, the job passes, and a notice plus the job summary name `main`'s tip and the changed inputs. |
| Web Chat inputs changed and then restored | Upload and verify; the artifact matches `main`'s inputs. Git records no push boundaries, so this holds even when the change had its own deploy run. |
| `main` no longer contains the commit, or the fetch fails | The job fails. |

A push that changes Web Chat inputs deploys through its own CI run, so a superseded
artifact is never uploaded over it. The Laya Tetris deploy runs the same guard
with its workflow's `paths` filter as the input list, since a push outside that
filter starts no Laya Tetris run.

Both static Space workflows pass `--max-folder-bytes 250000000`. The deploy
helper rejects oversized folders, symlinks and scan errors before any Hub call.
It warns when the Space reports at least 750 MB of `usedStorage`. After a
successful upload, `--squash-history` calls `super_squash_history` on the
Space's `main` branch. This preserves the uploaded files and collapses their
Space deployment history to one commit, keeping old artifacts from accumulating
against the 1 GB repository limit.

Chat app deployments share a serialized, non-cancelling group with
[`queue: max`](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/control-workflow-concurrency#example-queueing-multiple-pending-runs).
It retains up to 100 pending deployments. Older validation can finish after
newer validation: it must not cancel a running newer deployment or replace a
pending one before reaching its own stale-input guard. Each retained build
checks current inputs after entering the group, so stale builds skip without
displacing the current build. At the 100-pending limit, GitHub cancels additional
arrivals; rerun a cancelled current build once capacity is available.

Before merging this concurrency-policy change, let all queued and running main
CI and chat app deployment runs from the old revision finish. An older CI run
can still invoke its original cancelling deployment workflow and preempt the
new group. If old and new runs overlap and a current deployment is cancelled,
first drain the old runs, then dispatch CI on current `main` with the command
below to rebuild, test and deploy it.

`main` can still move between the guard and the Hugging Face commit. A push
that changes chat app inputs starts its own run, whose upload waits for the
current deployment to finish. The Laya Tetris deploy keeps its separate
cancelling group. An input change pushed with `GITHUB_TOKEN` starts no workflow
and stays undeployed until the next run.

CI retains each `main` run when a newer push arrives. A later push that does
not select Web Chat leaves the earlier run eligible to finish and deploy,
subject to the same artifact and current-input guards above.

The former manual arbitrary-ref deployment is removed. A manual CI run on
`main` selects the full graph and deploys the artifact that run built and
tested; on any other ref it deploys nothing:

```bash
gh workflow run ci.yml --ref main
gh workflow run laya_tetris_hf_static_deploy.yml --ref main
```

Each manual CI run has its own concurrency group, so it retains its checks
alongside main pushes and other manual runs. Retry a failed upload through its
original CI run while the guard still accepts that commit and its seven-day
artifact is available. No artifact from another run or untested rebuild is
accepted. GitHub-hosted promotion and HF upload must still be verified after an
approved PR/merge; local tests do not claim hosted deployment evidence.

PR previews default to non-draft same-repository changes selected for Web Chat
(including shared runtime dependencies and conservative unknown inputs).
Docs-only and mobile-only changes skip the build. A `preview` label explicitly
opts in, including drafts. Forks and Dependabot remain excluded. Selection runs
before Flutter setup. The build job includes image assets and has no deployment
secrets. Deployment uses
the resulting artifact and verification scripts from the PR base. Closing a PR
always attempts cleanup regardless of paths, labels or draft status. Converting
a PR to draft or removing the label skips future ineligible builds; an existing
preview remains until close. Unrelated label events skip the build and cannot cancel useful work. Provider writes
run in a per-PR `queue: max`, `cancel-in-progress: false` job, using only
trusted base helpers. Up to 100 pending jobs are retained; saturation and
external cross-provider atomicity are outside this contract. Arrival at the
queue can differ from dispatch order, so every create, upload, retry, delete
and comment checks the live PR head/state and eligibility. A delayed close
requires the original close timestamp, protecting reopen/reclose sequences.
An exhausted Hugging Face HTTP 429 retry budget during a preview build skips the
deployment with a sanitized workflow warning and step summary. The job stops
further writes and exits successfully without verifying the deployment or
updating the PR comment. GitHub API errors, other Hugging Face errors, existing
non-static Spaces, and cleanup failures fail closed. Artifacts are bound to
the same run, PR, repository, head, archive digest, Git tree and build stamp.
A provider-only job rerun can reuse a verified artifact from an earlier
positive-numbered build attempt of that run while the head remains eligible.
It never accepts an artifact from another run. The production main-only verifier
stays separate.
A PR changing the trusted helper requires that helper to land before its new
preview workflow can run against the base.

To exercise the production layout locally, cache `stories15M.gguf` at
`.dart_tool/test_models/stories15M.gguf`, then run:

```bash
dart run tool/testing/run_local_e2e.dart --scenario chat-app-web-production-smoke
```

The runner builds once and starts two loopback servers: the unchanged app at
`--port` (default 7358), with HF's `require-corp` isolation policy, and the model
at the next port with CORS limited to that app origin. Both servers are cleaned
up on success or failure. `--model-url` overrides the model URL; `--skip-build`
validates and tests an existing build. Model files are never added to the
uploaded app. The corresponding matrix row is `web-production-artifact-smoke`.
The concrete saving is one removed production Flutter setup/dependency/build;
no hosted timing or cost percentage is claimed before measurement.


The path-unfiltered `PR changelog` workflow runs on PR description edits
without starting heavy CI. Core release prep adds a candidate verification
job for initial, head, receipt or review changes. Adding or removing the
release-prep label checks the real head's changelog policy again. Analyze
and docs-versions both carry the full-history policy check. When Analyze
runs, selection folds the duplicate docs-versions check into it.
The tested merge's first parent may advance past the event base on ordinary
PRs and must match it exactly for core release prep, recovery, and changelog
cutover.
