---
title: Maintainer overview
description: Repo-specific maintenance checklist for the llamadart docs site, releases, and verification flow.
---

This section is for `llamadart` maintainers: repository ownership, routine
checks, and how the docs site is built and published.

## Repository ownership

Which repository owns which runtime change is listed once, in
[Runtime ownership](./runtime-ownership).

Many maintainers keep the owning repositories as sibling checkouts one level
above this repo:

```text
../llamadart
../llamadart-native
../litert-lm-native
../llama-web-bridge
../llama-web-bridge-assets
```

Verify these paths before running cross-repo workflows.

## Core maintainer responsibilities in this repo

1. Keep public Dart APIs stable and documented.
2. Keep runtime wiring aligned with native/web owning repos.
3. Keep docs, migration notes, and examples aligned to actual behavior.
4. Keep CI green on format, analyze, tests, and docs checks.

## Daily verification commands

The canonical repository baseline is
[`AGENTS.md`](https://github.com/leehack/llamadart/blob/main/AGENTS.md)
(`Build and test`). From repo root:

```bash
dart run tool/prepare_workspace.dart
dart tool/ci/check_format.dart
dart analyze
dart run tool/testing/check_platform_boundaries.dart
TMPDIR="$(mktemp -d)" dart test -p vm -j 1 --exclude-tags local-only
dart test -p chrome --exclude-tags local-only
```

Preparation resolves the root package and every maintained example. It also
fails if any example or companion package is missing or unclassified. The root
analyzer covers the root package and examples; companion packages own separate
dependency, analysis, test, SwiftPM, and publish-validation lanes. Generated
`.dart_tool`, `build`, CocoaPods `Pods`, Flutter platform `ephemeral`, and
plugin `.symlinks` trees are not workspace packages. Vendored, archived docs,
or local-only trees outside `example/` and `packages/` are not discovered by
the workspace bootstrap.

Use the Flutter SDK pinned in `.flutter-version` (`3.47.1`), the same version
CI installs, for repository-wide quality gates. Other Dart formatters produce
different source layouts even after the same dependency bootstrap.

- **Studio formatting and SDK:** `dart tool/ci/check_format.dart` checks
  root-SDK formatting while excluding `packages/llamadart_studio` and
  `packages/llamadart_studio_core`. Those two Studio packages use the
  independent Flutter SDK pinned in
  `packages/llamadart_studio/.flutter-version` (`3.50.0`); run their
  package-local `dart format --output=none --set-exit-if-changed .`,
  analyze, and tests with that SDK.
- **Isolated `TMPDIR` on macOS:** Run local VM tests with an isolated `TMPDIR`
  (`TMPDIR="$(mktemp -d)" dart test -p vm ...`). LiteRT-LM engines without
  `liteRtLmCacheDir` prune program caches shared under
  `$TMPDIR/llamadart_litert_lm`, and CI checks the canary there.

Use targeted test commands when iterating quickly, then run full checks before
release-related merges.

## Validating changes

Package changes run the repository baseline above with isolated `TMPDIR` for VM
tests and `dart test -p chrome --exclude-tags local-only` for browser tests,
plus package-local Studio checks under `packages/llamadart_studio/.flutter-version`
when Studio files change.

Docs and website changes run:

```bash
dart run tool/testing/verify_release_docs_versions.dart
./tool/docs/build_site.sh
(cd website && dart pub get && dart analyze --fatal-infos && dart test)
```

`./tool/docs/build_site.sh` checks the observability example, builds the Jaspr
site, runs `website/tool/finalize_site.dart` (which fails on any broken
internal link or anchor), and indexes search with Pagefind. Also run
`TMPDIR="$(mktemp -d)" dart test -p vm test/unit/tooling/` and
`TMPDIR="$(mktemp -d)" xargs dart test -p vm -j 1 --exclude-tags local-only < tool/ci/markdown_test_suites.txt`
when touching docs checked by root Markdown tests.

For heavier local model checks, list the discoverable scenarios:

```bash
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/test_matrix.dart --list
```

Keep public behavior, examples, website docs, support matrices, and changelog
entries aligned; the root README changes only as described in
[Package READMEs](#package-readmes). For non-trivial PRs, record the relevant testing
matrix rows and exact validation evidence in the PR body.

## Docs site

`website/` is a [Jaspr](https://jaspr.site) static site. It is its own Dart
package with its own analyze and test lane; the root analyzer skips it.

| Path | Purpose |
| --- | --- |
| `docs/`, `sidebars.json` | Next-release docs and their sidebars (`docsSidebar`, `maintainersSidebar`) |
| `versioned_docs/`, `versioned_sidebars/`, `versions.json` | Released snapshots; the first entry of `versions.json` is the latest release |
| `content/` | Homepage, 404 page and the `/api` redirect |
| `lib/` | Loaders, layouts, components and syntax highlighting |
| `web/` | Static assets copied as-is (`styles.css`, `site.js`, `img/`, `robots.txt`, `CNAME`) |
| `tool/` | Post-build finalizer, preview server, and version cut |

URLs: the latest release is served at `/docs/...`, the next release at
`/docs/next/...`, and each older release at `/docs/<version>/...`.

`website/examples/observability` is a docs-owned runnable package. The docs
build resolves, formats-checks, analyzes and tests it; it is excluded from the
site analyzer until its own dependencies are resolved. Regenerate its lockfile
with pub when the core version changes.

`./tool/docs/build_site.sh` validates that example and runs `jaspr build`, then `tool/finalize_site.dart`,
which writes `route.html` files, `404.html` and `sitemap.xml` and fails on any
broken internal link or anchor, then indexes search with Pagefind (via `npx`).

If another local service uses Jaspr's default build port (normally 8080), select
a free port for static generation:

```bash
./tool/docs/build_site.sh --port 43831
```

The override applies only to the temporary Jaspr build server. All example,
link and search-index checks still run. `--port` accepts decimal integers from
1 to 65535 without leading zeros; `--help` prints usage without starting a build.

Preview the result as GitHub Pages serves it:

```bash
cd website
dart run tool/serve_site.dart --port 8080
```

For live editing, `dart run jaspr_cli:jaspr serve` in `website/` renders pages
on demand; set `DOCS_ARCHIVED=0` to skip archived releases and start faster.

Writing docs:

- Link to other docs with relative paths (`../guides/tool-calling`); `.md`
  suffixes and `#anchors` work.
- Admonitions use `:::note|tip|info|warning|caution|danger Optional title`.
- ` ```mermaid ` fences render as diagrams. Code fences for Dart, bash, YAML,
  JSON, JS, HTML, Ruby, PowerShell and HTTP are highlighted at build time.
- Put images under `website/web/img/` and reference them as `/img/<name>`.
- Add every new doc to `sidebars.json`: `website/test/site_model_test.dart`
  fails unless each doc without `unlisted: true` appears there exactly once.

How changes reach GitHub Pages:

- Ordinary pushes or merges to `main` do **not** deploy GitHub Pages.
- **Tag-triggered release deployment:** Pushing a core `v*` tag triggers
  `docs_version_cut.yml`, which snapshots the tag's `docs/` and `sidebars.json`
  into a worktree based on `main` and pushes the snapshot to `main`.
  `/docs/...` serves the highest released version. When
  `docs_version_cut.yml` completes successfully
  (`workflow_run`), `docs_pages.yml` builds the site with
  `./tool/docs/build_site.sh` and deploys it to GitHub Pages.
- **Manual deployment:** Triggering `docs_pages.yml` via `workflow_dispatch` on
  `main` builds and deploys the current default branch to GitHub Pages,
  publishing `/docs/next/...` from `website/docs/` alongside existing
  snapshots.

## Package READMEs

The root `README.md` is the pub.dev landing page and the landing page of the
API reference. It answers what llamadart is, what it can do, where it runs and
how to start, then links here. Reference detail (options, model families,
qualification results, platform caveats, troubleshooting) lives on this site.

- A capability or platform change updates the guides, the
  [support matrix](../platforms/support-matrix), examples and the PR
  changelog. It edits `README.md` only when a row of the README's feature or
  platform table, an install snippet or a runtime pin changes.
- The README stays under 12 KiB and keeps a fixed list of `##` sections.
  Raising the budget or changing the sections is a deliberate change in its
  own reviewed PR.
- Release tooling pins the install snippets, the bundled-runtimes table, the
  LiteRT-LM source sentence, the build-hook override sentence and the native
  tag-grammar phrases. Tests pin the override sentence and the tag-grammar
  phrases; no sync rewrites them. Do not reword any of them by hand.
- A published README never changes. Link docs pages without a fragment where
  you can, because every anchor a published README links to must keep working;
  tests enforce only the 0.17.0 set (see "Published README compatibility" in
  the [release workflow](release-workflow#published-readme-compatibility)).

pub.dev renders GitHub-flavoured Markdown with sanitized HTML:

- Tables, `<img>` with `width`, and `<p align="center">` render. Mermaid
  fences, admonitions and GitHub alert blocks (`> [!NOTE]`) do not.
- Links and images use absolute `https` URLs. Relative links resolve against
  the repository and break for paths `.pubignore` leaves out of the archive.
- README images load from GitHub's `main` branch, not from the package.
  Put them under `website/web/img/readme/` and link
  `https://raw.githubusercontent.com/leehack/llamadart/main/website/web/img/readme/<name>`.
  Never rename or delete a file there: published READMEs point at it.
- Use SVG on a solid light background with system fonts, so it reads in light
  and dark themes, and check it at phone width.

Docs diagrams show one idea each, with about 12 nodes at most. Put a
one-sentence summary directly above each Mermaid diagram, because it renders
client-side and a reader without JavaScript sees the source. Diagrams add to
the prose; they do not replace it.

## Analytics and SEO maintenance

- GA4 is added at build time when `DOCS_GA_MEASUREMENT_ID` is set, as the docs
  deployment workflow does from the repository variable of the same name.
  Update that variable when rotating the docs site's GA4 stream.
- Page metadata and structured data live in
  `website/lib/src/layouts/site_layout.dart`. Keep `website/web/robots.txt`,
  the social card and those URLs in sync with the production domain
  `https://llamadart.leehack.com`.
- Only the latest release is indexed: `/docs/next`, archived versions and
  `unlisted: true` docs carry `noindex`, and stay out of `sitemap.xml` and
  site search.
- The header version menu lists the next docs and every published version in
  `website/versions.json`, and keeps the reader on the same page when the
  target version has it. After a docs cut, verify it opens the matching latest
  and archived installation pages without changing their package pins or the
  latest-stable default route.
