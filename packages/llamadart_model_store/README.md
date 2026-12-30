# llamadart_model_store

A model store that every [`llamadart`](https://pub.dev/packages/llamadart) app
able to open the same directory shares: download a GGUF once and reuse it
across apps, without one app deleting a model another still uses.

- A model and its multimodal projector are one entry.
- Each app records a reference to the entries it uses. Cleanup preserves
  files with references.
- Files are downloaded, resumed, verified and locked by core's
  `DefaultModelDownloadManager`, so a file becomes visible only once it is
  complete.
- `ModelStore` implements `ModelDownloadManager`, so it plugs into
  `ModelDownloadController` and `ModelFileStore(downloadManager: store)`.

This package is versioned independently of core and is not yet published. It
requires `llamadart` 0.39.

## Use the store when the app has one, else the app cache

```dart
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';

Future<LlamaModel> resolve(LlamaModel model, String? sharedDirectory) async {
  if (sharedDirectory != null) {
    try {
      final store = await ModelStore.open(
        directory: sharedDirectory,
        appId: 'com.example.chat',
      );
      return (await store.ensure(model)).toLlamaModel();
    } on LlamaUnsupportedException {
      // No shared directory on this platform or file system.
    }
  }
  return model; // The engine downloads into its app-local cache.
}

final engine = await LlamaEngine.load(
  await resolve(
    LlamaModel(
      ModelSource.parse('hf://owner/repo/model-Q4_K_M.gguf'),
      projector: ModelSource.parse('hf://owner/repo/mmproj-F16.gguf'),
    ),
    sharedDirectory,
  ),
);
```

When the app is done with a model:

```dart
await store.release(ModelStore.entryIdFor(model));
```

`entries()` lists complete entries with the apps that reference them, for a
model-library screen. Each file's recorded digest is available as
`entry.model.sha256` or `entry.projector?.sha256`.

To pin a model and projector independently, pass their expected SHA-256
digests to `ensure`:

```dart
await store.ensure(
  model,
  options: ModelLoadOptions(sha256: expectedModelSha256),
  projectorSha256: expectedProjectorSha256,
);
```

Either pin may be omitted. Digests use 64 hexadecimal characters, and
`projectorSha256` requires a model with a projector.

## Which directory

| Platform | Directory every participating app can open |
| --- | --- |
| Linux, macOS, Windows | A per-user directory, for example under `DefaultModelDownloadManager.defaultSharedCacheDirectory()` |
| Android | A directory the user granted every participating app as a file path. Storage Access Framework content URIs are not paths, and model loaders take paths. |
| iOS, macOS sandboxed | A directory in an App Group container shared by the apps; apps from unrelated developers cannot share one |
| Web | None: `ModelStore.open` throws `LlamaUnsupportedException` |

`ModelStore.open` probes the directory and throws `LlamaUnsupportedException`
when it cannot be created, written or locked.

## Behavior

- `ensure` records the app's reference before downloading, so no other app
  deletes the files while they download. A failed or cancelled call leaves
  the app's references as they were before it; overlapping calls of one app
  count as one, keeping the reference when any succeeds. Downloaded and
  partial files stay for a retry to resume.
- `release`, `remove` and `clear` drop this app's references, then delete
  files and partial downloads no app references when ownership is known.
  Files another app references, or that are downloading elsewhere, stay,
  and the call throws
  `ModelCacheEntryInUseException` naming them (`release` keeps another
  entry's files silently). A file the OS refuses to delete, such as one in a
  read-only directory, stays intact and reusable; the call deletes the rest
  and then throws that `FileSystemException`.
- A `release`, `remove` or `clear` during an `ensure` of the same app leaves
  the reference for that call, which keeps it on success. The call fails when a
  file it needs was already deleted, or its background transfer was cancelled.
- `prune` deletes only unreferenced files, by age then by size, and file
  metadata whose file is gone. With `maxAge`, it also deletes an unreferenced
  partial when every file in its directory is older than the limit. A byte
  budget alone keeps resumable partials whose completed file is missing.
- Cleanup keeps partials with no recorded cache key, including during
  `clear`. Retry the download to upgrade or complete it, or delete the
  partial by hand while no app sharing the store is running. Cleanup also
  keeps a partial beside an unrelated file when the directory has no
  completed-entry metadata.
- `ensureModel` records a single-file entry, so an engine using the store as
  its download manager is protected the same way. Local files and `noCache`
  downloads pass through without a reference.
- Credentials are never sent to a second host. On a pinned cache hit,
  `ensure` uses one hash and checks the file under its locks before returning
  it. The hash runs outside the locks when the cache can write a lease. An omitted pin
  still honors the digest recorded for a shared file. A shared file that
  fails verification or has a conflicting pin stays in place, and `ensure`
  throws `LlamaModelException`.
- An explicit `ModelCachePolicy.refresh` can replace a shared file when it has
  neither a requested nor a recorded SHA-256 digest.
- Store metadata holds cache keys, app ids and timestamps: every app can read
  the ids of the others. URLs, tokens and headers are never written.
- Downloads run in the foreground unless the store is given a background
  executor. One ships, for Android 14 and later. See
  [Background transfers](#background-transfers).
- Use a store from one isolate per process. Its lock excludes other
  processes but, on Linux, macOS, Android and iOS, not another isolate of the
  same process, and the store does not detect one: calls from two isolates
  are not serialized, so a release in one can delete files a concurrent call
  in the other is about to return.
- `directory` resolves symbolic links, so every spelling of one directory
  opens the same store.
- Resolve the OS-provided directory and reopen the store on every launch.
  If an app update moves it, `entries`, `list` and `get` report retained files
  at their current paths before another `ensure`; release and pruning still
  honor app references. Persist model sources or entry ids, not file paths.
- On iOS, finish or cancel downloads before the app is suspended. Downloads
  hold per-file locks in the App Group container.

## Background transfers

`ModelStore.open` takes an optional `BackgroundTransferExecutor` as
`backgroundDownloads`. Without one, or where it is unsupported, downloads run
in the foreground.

| Platform | `PlatformBackgroundTransferExecutor` |
| --- | --- |
| Android 14+ (API 34) | User-initiated data transfer job |
| Android 13 and earlier | Unsupported: foreground download |
| iOS | No executor yet ([#1499](https://github.com/leehack/llamadart/issues/1499)): foreground download |
| Linux, macOS, Windows, Web | Not applicable |

```dart
import 'package:llamadart_model_store/platform_transfers.dart';

final store = await ModelStore.open(
  directory: directory,
  appId: 'com.example.chat',
  backgroundDownloads: await PlatformBackgroundTransferExecutor.create(),
);
```

With a supported executor:

- `ensure` starts a transfer per file and holds no file lock while it runs,
  while verifying the finished file, or while staging a cross-volume copy.
  It rechecks and renames under the per-file lock, then waits for executor
  cleanup after unlocking. Verification of an already-cached pinned file
  holds the cache entry lock during a hash only when the lock is available
  and a verification lease cannot be written.
- An executor's transfer records and staging belong to one process at a time.
  Sharing them can let one process adopt a rejected file or discard a newer
  transfer. Processes with separate records and staging may share the store.
- Imports, `prune` and `clear` reclaim cache staging copies after a day
  without writes. If a copy vanishes before commit, the store can stage it
  again from the executor's verified file.
- Calling `ensure` again after a restart adopts a finished transfer or
  re-attaches to a running one. `backgroundTransfers()` lists them.
- Calls for one file share a transfer. The cancel token, or a throwing
  `onProgress`, cancels and discards it once no other call waits for it;
  `release`, `remove` and `clear` cancel it unless another entry of the app
  needs the file or another store is waiting for it.
- A new transfer waits until the executor has cancelled the previous one. A
  call gives up after 30 seconds with a `LlamaStateException`.
- A failed, cancelled or unknown transfer state fails the call. A failed call
  cancels the transfers it started; one it found running is kept, unless the
  call was cancelled.
- A file another app finished first is kept and this transfer is discarded.
- A bearer token, headers, or a URL with userinfo, a fragment or a query other
  than `download=true` throws `LlamaUnsupportedException` unless the store is
  opened with `allowCredentials: true`. The store never writes them to disk;
  an executor may have to hand them to the OS, and may refuse what it cannot
  carry.
- `cacheOnly` and an executor with `isSupported` false use the foreground
  path.
- A model and its projector transfer at the same time.

### Android

- The plugin adds `INTERNET`, `ACCESS_NETWORK_STATE` and
  `RUN_USER_INITIATED_JOBS`, a job service and a receiver to the app. It needs
  no foreground service and no Play declaration.
- Call `ensure` while the app is visible. Android refuses to schedule a
  transfer from the background, and `ensure` throws `LlamaStateException`.
- A running transfer shows a notification with a cancel action. Request
  `POST_NOTIFICATIONS` for it to appear in the notification drawer.
- A job needs a network (unmetered with `requiresUnmeteredNetwork`) and storage
  that is not low, and resumes with `Range` and `If-Range` after a stop. It
  starts over when the response is for another version of the file. A running
  job is replaced when a later `start` asks for a different network.
- A connection cut after new bytes resumes at once. Android delays other
  retries with a growing backoff; `ensure` after an app restart skips it.
- `http` URLs, redirects included, need the app's network security
  configuration to permit cleartext for the host. A bearer token and headers
  are sent only to the URL's own origin.
- A bearer token, headers and a URL with credentials are kept in memory only.
  If the process ends, that transfer waits until `ensure` supplies them again;
  others continue without the app.
- Stopping the app from the system's task manager, or a force stop, ends the
  job. The next `ensure` resumes from the bytes kept.
- A rejected request, a full disk or one of two limits fails the transfer, and
  `ensure` then discards its partial file. Eight job runs in a row that keep no
  more bytes than before is one limit. Starting over from zero, because the
  server gave no validator or another version of the file, is allowed eight
  times.

## Layout

```
<directory>/
  store.lock               store-wide lock for reference changes
  file-locks/<cache key>.lock
  files/                   DefaultModelDownloadManager cache root
  entries/<entry id>/
    entry.json             the entry's file cache keys
    refs/<sha256(appId)>.json
```

Entry ids derive from the files' `ModelSource.cacheKey`s, so every app and
platform computes the same id. An entry whose metadata a store version cannot
read, but which has references, keeps every file: nothing is deleted until it
is released.

The per-file guard applies to concurrent checks when every participating
app uses this store version.

See the [shared model store guide](https://llamadart.leehack.com/docs/guides/model-store)
for the design and its open questions.
