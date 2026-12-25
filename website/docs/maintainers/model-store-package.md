---
title: Maintain the model store package
description: Versioning, CI and release status of the independently versioned llamadart_model_store package.
---

Use `[packages/llamadart_model_store]` for Model Store PR notes and
maintain the unpublished package changelog independently.

`packages/llamadart_model_store` is an independently versioned Flutter
package, as decided in
[#160](https://github.com/leehack/llamadart/issues/160#issuecomment-6432945840).
The dependency is one-way: `llamadart_model_store` → `llamadart`. Never add it
to core dependencies or align its version with core or the Apple companions.

## Versioning and publication

- It starts at `0.1.0` and moves on its own semantic versions. Its
  `llamadart` constraint names the core minor it needs, today `^0.37.0`.
- It is not published and has no release routing: no prep branch pattern,
  tag prefix or publisher workflow. Publication needs maintainer approval and
  its own routing, modeled on the [Genkit package](./genkit-package): a
  package-only prep PR, a `llamadart_model_store-vX.Y.Z` tag that neither the
  core nor the companion publishers match, and a standalone staged archive.
- The core archive excludes the package (`.pubignore`,
  `tool/release/check_core_archive.dart`).

## Local checks and CI

Root preparation, analysis and tests skip the package. It resolves with
Flutter against checkout core through its committed `pubspec_overrides.yaml`.
From `packages/llamadart_model_store`:

```bash
flutter pub get
dart format --output=none --set-exit-if-changed .
flutter analyze --fatal-infos
TMPDIR="$(mktemp -d)" flutter test
dart test -p chrome test/model_store_web_test.dart
```

Its Flutter floor is 3.38.6, the first release whose Dart (3.10.7) satisfies
`sdk: ^3.10.7`; 3.38.0 ships Dart 3.10.0 and cannot resolve. That Flutter pins
`test_api` 0.7.7, so the `test:` floor is 1.26.3, the first `test` that
accepts it. Re-check both floors on Flutter 3.38.6 with `flutter pub get`,
`flutter pub downgrade` and `flutter test` when changing them.

The `model-store` CI job runs these and a publish dry-run against checkout
core. The selector runs it for package and guide changes, and for every core
or shared change, which selects the full graph. Package-only changes select
no core lane. To verify the published floor, copy the package to a temporary
directory without `pubspec_overrides.yaml`, resolve with Flutter and run the
same checks using published `llamadart` 0.37.0.

The Linux Chrome step runs once through
`tool/ci/supervise_chrome_test.py`, with a three-minute command deadline and
five seconds each for natural shutdown and forced cleanup. It records the
command's real exit code, separate stdout/stderr EOF events, and process
ancestry/wait-state snapshots in `model-store-chrome-diagnostics`. The
supervisor records a printed test summary only as an observation; timeout,
forced cleanup, surviving children or incomplete output capture fails the
step. The unchanged-package and publish checks still require a passing test.

Command output is kept in full in the artifact and echoed to the job log on a
best-effort, non-blocking basis, dropping output a stalled pipe cannot take,
so an unread downstream pipe cannot block the watchdog. The artifact
also contains allowlisted process fields, without command arguments or
environment variables. A CLI exit before output
EOF indicates an inherited pipe may still be open; live children after EOF
identify a separate cleanup wait.

The browser test uses `package:test` and `dart test`, not `flutter_test` and
`flutter test --platform chrome`, because it needs no Flutter APIs. Flutter
3.47.1 closes Chrome by awaiting a DevTools `Browser.close` reply with no
timeout; when Chrome exits before sending it, `flutter test` hangs after
reporting its results
([#1702](https://github.com/leehack/llamadart/issues/1702)). `dart test` stops
Chrome with a signal and does not wait on DevTools.

## Open design questions

These need a maintainer decision before the platform executors land. The user-facing behavior and limits are in [Share models between apps](../guides/model-store).

The handoff of a file a platform executor downloaded is settled: core's
`DefaultModelDownloadManager.importDownloadedFile` verifies it and moves it
into place under the entry lock.

1. **Stale references.** Whether a user-facing app may drop other apps'
   references, for example after confirming with the user, or references
   expire after a period without use.
2. **Android file access.** Core loads a single-file GGUF from a descriptor
   (`LlamaEngine.setModelFromFileDescriptor`, `llamadart-native` v1.1.0-1). Whether
   the store hands out such descriptors for a Storage Access Framework grant,
   instead of file paths, is open.
3. **Desktop interop.** Whether the desktop store adopts content-addressed
   blobs compatible with the Hugging Face hub cache.
4. **Multi-file sets.** Whether shard sets, such as the Safetensors sets of
   [#1219](https://github.com/leehack/llamadart/issues/1219), become
   multi-file entries the same way.
5. **Abandoned partial downloads.** Whether `prune` deletes partial downloads
   no app references. Deleting one safely needs core's entry lock, which core
   does not export, or a core `prune` option for partial files.
