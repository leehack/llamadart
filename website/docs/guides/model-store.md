---
title: Share models between apps
sidebar_label: Shared model store
description: The separate llamadart_model_store package keeps model and projector files in a directory several apps share and preserves referenced files during cleanup. Platform boundaries, behavior and limits.
unlisted: true
---

`llamadart_model_store` is a separate, independently versioned Flutter
package. It is not published yet and requires `llamadart` 0.39.

Its `ModelStore` keeps each `LlamaModel`, model and projector together, as one
entry in a directory every participating app can open, and records which apps
reference each entry. Cleanup preserves files with references. Files are
downloaded, resumed, verified and locked by core's
`DefaultModelDownloadManager`; see [Downloads and cache](./model-downloads).

```dart
final store = await ModelStore.open(
  directory: sharedDirectory,
  appId: 'com.example.chat',
);
final entry = await store.ensure(
  LlamaModel(
    ModelSource.parse('hf://owner/repo/model-Q4_K_M.gguf'),
    projector: ModelSource.parse('hf://owner/repo/mmproj-F16.gguf'),
  ),
);
final engine = await LlamaEngine.load(entry.toLlamaModel());

// When the app no longer needs the model:
await store.release(entry.id);
```

Set `ModelLoadOptions.sha256` in `ensure` to pin the model file, and set
`projectorSha256` to pin its projector. Either pin can be supplied alone.
Use 64 hexadecimal characters for each digest. A projector digest requires
a projector. The entry exposes recorded digests as `model.sha256` and
`projector?.sha256`.

`ModelStore` implements `ModelDownloadManager`, so it also works with
`ModelDownloadController` and as an engine's download manager through
`ModelFileStore(downloadManager: store)`; each file the engine downloads then
becomes a single-file entry the app references. The
[package README](https://github.com/leehack/llamadart/blob/main/packages/llamadart_model_store/README.md)
covers the API, the fallback to an app-local cache, and the on-disk layout.

## Platform boundaries

The store shares files only between apps that can open the same directory as
a file path. It never invents a shared folder.

| Platform | Sharing boundary | Store |
| --- | --- | --- |
| Linux, macOS, Windows | Every process of the user | A per-user directory, such as one under `defaultSharedCacheDirectory()` |
| Android | Apps the user granted the same directory | Only a directory that apps reach as a file path. Storage Access Framework tree grants give content URIs, which the store cannot share. A single document's descriptor can load without a copy ([Load from a file descriptor](./model-lifecycle#load-from-a-file-descriptor)). Do not request All Files Access to get a path. |
| iOS and sandboxed macOS | Apps in one App Group | The App Group container. Apps from unrelated developers have no shared writable directory; they can only load files the user picks. |
| Web | None | `ModelStore.open` throws `LlamaUnsupportedException`: browser caches are origin-scoped. |

`ModelStore.open` throws `LlamaUnsupportedException` when the directory cannot
be created, written or locked, so an app can fall back to its own cache.

## Behavior

- **One logical entry.** A model and its projector share an entry id derived
  from both files' cache keys. A projector two entries share stays until
  neither is referenced.
- **Moved directories.** Resolve the OS-provided directory and reopen the
  store on every launch. After an app container moves, inventory reports the
  retained model and projector at their current paths before another
  `ensure`, and cleanup still honors app references. Persist model sources
  or entry ids rather than file paths.
- **References before downloads.** `ensure` records the app's reference
  before downloading, under a store-wide lock that `release`, `remove`,
  `clear` and `prune` also take. Those cleanup operations preserve files
  with an active reference while they download and after they are returned.
  A failed or cancelled `ensure` leaves the app's references as they
  were before the call; overlapping calls of one app count as one, keeping
  the reference when any succeeds. Partial files stay for a retry to resume.
- **Explicit refresh.** `ModelCachePolicy.refresh` can replace a shared file
  when it has neither a requested nor a recorded SHA-256 digest.
- **Digest checks on shared files.** On a pinned cache hit, `ensure` hashes
  the file once outside the store and cache entry locks, then checks the
  file under its locks before returning it. For a file another app references,
  `ensure` honors its recorded digest even when the caller omits a pin. A conflict or a cached
  file that fails verification throws `LlamaModelException` and preserves
  the file. Use a matching digest or another model source for a pin conflict.
  If the shared file has no recorded digest, first check yours; if it is
  correct, the file is corrupt or outdated. In that case, or if the file
  fails its recorded digest or byte-length check, release the model in the
  other apps that use it, then load it again. A file replaced during
  verification is checked again before use.
- **Deletes only unreferenced files.** `release` drops this app's reference
  and deletes files no app references. `remove` and `clear` do the same and
  throw `ModelCacheEntryInUseException` naming files they kept because
  another app references them or they are downloading elsewhere. `prune`
  preserves referenced files and partials. It also drops stale cache metadata
  when the file and partial are both gone.
- **LiteRT-LM runtime caches.** Set `LiteRtLmModelParams.cacheDir` to an
  app-specific cache directory when loading a shared `.litertlm` file.
  LiteRT-LM can otherwise write compiled files beside the model. The Flutter
  chat example shares its pinned Gemma 4 E2B LiteRT-LM bundle on Linux and
  Windows and keeps those compiled files in its own cache.
- **Abandoned partials.** `release`, `remove` and `clear` free unreferenced
  partials whose cache key is recorded, once the cache entry lock is
  available. `prune(maxAge: ...)` also frees them when every file in the
  directory is older than the limit. A size-only prune keeps resumable
  partials whose completed file is missing. Cleanup keeps partials without
  a recorded cache key, including during `clear`. Retry the download to
  upgrade or complete it, or delete the partial by hand when no app sharing
  the store is running. Cleanup also keeps a partial beside an unrelated
  file when the directory has no completed-entry metadata.
- **Refused deletes.** A file the OS refuses to delete for good, such as one
  in a read-only directory, stays intact and reusable. `release`, `remove`
  and `clear` delete everything else and then throw that
  `FileSystemException`; the reference is gone either way. `prune` skips such
  a file so it never blocks the rest.
- **No secrets in shared metadata.** Store metadata holds file cache keys
  (SHA-256 hashes), app ids and timestamps. Tokens, headers and URLs are never
  written; core's file metadata redacts URL query strings, fragments and
  userinfo. Every app sharing the store can read the other apps' ids.
- **Credentials stay on one host.** As in `LlamaEngine.load`, a bearer token
  or headers for a model and projector on different hosts throw
  `LlamaArgumentException`.
- **Version skew.** An entry a store version cannot read but that has
  references keeps every file, so an older app never deletes what a newer
  app's entry protects.

## Limits

- Downloads run in the foreground, as with `DefaultModelDownloadManager`,
  unless `ModelStore.open` gets a `BackgroundTransferExecutor` as
  `backgroundDownloads`. The package ships one for Android 14 and later,
  `PlatformBackgroundTransferExecutor` in `platform_transfers.dart`, built on
  user-initiated data transfer jobs. Android 13 and earlier download in the
  foreground, and **there is no iOS executor yet**
  ([#1499](https://github.com/leehack/llamadart/issues/1499)).
- With an executor, `ensure` must be called while the app is visible, holds no
  file lock while a transfer runs, verifies the finished file and stages
  cross-volume copies before locking to install the file. It waits for
  executor cleanup after unlocking. It adopts transfers from earlier runs
  and refuses credentials unless `allowCredentials` is set.
  Android keeps credentials in memory only, so such a transfer waits after the
  process ends until `ensure` runs again.
- An executor's transfer records and staging belong to one process at a time.
  Sharing them can let one process adopt a rejected file or discard a newer
  transfer. Processes with separate records and staging may share the store.
- Imports, `prune` and `clear` reclaim cache staging copies after a day
  without writes. A copy that vanished before commit can be staged again
  from the executor's verified file.
- Use a store from one isolate per process. Its lock excludes other
  processes but, on Linux, macOS, Android and iOS, not another isolate of
  the same process, and the store does not detect one: calls from two
  isolates are not serialized, so a release in one can delete files a
  concurrent call in the other is about to return. Spellings of the store
  directory through symbolic links resolve to one store.
- The store takes a store-wide lock for reference operations and per-file
  locks for foreground downloads. A pinned cache hit hashes outside file
  locks when it can register a verification lease. When it cannot write a
  lease, the core entry lock protects the hash if that lock can be acquired.
  On iOS, finish or cancel operations that hold an App Group file lock before
  suspension, or iOS terminates the app (`0xdead10cc`).
- References from an uninstalled app stay in the store. The current API
  can release only the calling app's references.
