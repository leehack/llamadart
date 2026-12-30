## 0.1.0 (unreleased)

- First version: `ModelStore`, a `ModelDownloadManager` that keeps a model and
  its projector as one entry, records which apps reference it, and deletes
  files only when no app does.
- A failed `ensure` no longer restores a reference that another process of
  the same app released meanwhile, and reports its own error when the store
  lock is unavailable afterwards.
- `ensure` accepts independent SHA-256 pins for the model and projector and
  rejects digest conflicts without deleting files another app references.
- Require `llamadart` 0.37 for cache entries that remain usable after the store
  directory moves.
- Reclaim unreferenced partial downloads through `release`, `remove`, `clear`,
  and age-based `prune`. Keep active downloads and unowned legacy partials.
  Require `llamadart` 0.38 for partial removal under the cache entry lock.
- Add `BackgroundTransferExecutor`, `ModelStore.open(backgroundDownloads:)` and
  `backgroundTransfers()`.
- Add `PlatformBackgroundTransferExecutor` in `platform_transfers.dart`: Android
  14+ user-initiated data transfer jobs. The package is now a Flutter plugin on
  Android. There is no iOS executor yet.
- Require `llamadart` 0.39. Verify completed background downloads, stage
  cross-volume copies and await executor cleanup outside store file locks.
- Verify a pinned cache hit once outside the store locks. Report checksum
  mismatches in completed downloads even when another caller has already
  consumed the transfer.
