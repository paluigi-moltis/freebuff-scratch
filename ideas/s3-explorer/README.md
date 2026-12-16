# s3-explorer

Status: `active`
Stack: Flutter 3.50 / Dart 3.14, SQLite (`sqlite3` native assets), `http` + own SigV4 signer
Started: `2026-12-15`

## What it is

A read-only desktop and mobile viewer for any S3-compatible object storage (RustFS first, AWS S3 and Cloudflare R2 next). The user connects with an endpoint, region, access key and secret key, lists buckets, browses folders and objects, filters the **whole bucket** by name fragment, file type and size, sorts the results, and downloads files with progress and cancel.

Browsing is live (`ListObjectsV2` with a delimiter). The first time a filter is used on a bucket, a background scan fills a local SQLite index, and filter queries run against that index. This keeps the app smooth on buckets with tens of thousands of objects.

## Why

One small app instead of a different web console for each storage provider, and whole-bucket filters that stay fast and keep the UI responsive on large buckets.

## Scope

**In:** profiles (test, save, edit, delete), secure secret storage, bucket list, live paged folder browsing, whole-bucket name/type/size filters with sorting, background scan with progress/cancel/retry/rescan, single-file downloads with queue, progress and cancel, responsive desktop + mobile layout.

**Out:** upload, delete, rename, copy, move, bucket administration, in-app preview, object versioning/tags/sharing, offline mirror of bucket contents, self-signed HTTPS certificates, store signing/publishing, and a root-level shared package.

## Commands

Run from `ideas/s3-explorer/`. Requires Flutter 3.50 or newer (Dart 3.14).

```sh
# install dependencies from the lockfile
flutter pub get --enforce-lockfile

# run on a connected desktop or mobile target (linux, macos, windows, android, ios)
flutter run -d linux

# unit, controller, widget and 50k-key performance tests
flutter test

# static analysis
flutter analyze

# RustFS smoke test (skipped when RUSTFS_* variables are not set)
flutter test test/rustfs_smoke_test.dart
```

Optional RustFS smoke run with a real server (RustFS 1.0.7 was used during the build):

```sh
# 1. Start RustFS locally, for example:
#    RUSTFS_ACCESS_KEY=... RUSTFS_SECRET_KEY=... rustfs server /path/to/data

# 2. Create a bucket and the data the smoke test expects (needs boto3):
cp .env.example .env   # uncomment and fill in the RUSTFS_* values
set -a; source .env; set +a
python3 tool/seed_rustfs_smoke.py

# 3. Run the smoke test with those variables in the environment:
flutter test test/rustfs_smoke_test.dart
```

The smoke test checks `listBuckets`, delimiter listing, continuation-token paging over more than 1000 keys, downloads (including a key with spaces and `+`), 404 mapping, and a background isolate scan into a real SQLite file with filter and rescan.

## Environment

The app itself needs **no environment variables at runtime**. The user enters the endpoint and credentials in the connect screen. Profile metadata is stored in SQLite; the secret key is stored in the platform secret store (`flutter_secure_storage`). If secure storage is unavailable (for example, Linux without a keyring), the app asks for the secret key again each session and does not save it.

`.env` is only for the optional RustFS smoke test. Uncomment and fill in the values from `.env.example`.

| Variable | Purpose | Required |
| --- | --- | --- |
| `RUSTFS_ENDPOINT` | Smoke test endpoint, e.g. `http://127.0.0.1:9000` | no (smoke test only) |
| `RUSTFS_ACCESS_KEY` | Smoke test access key | no (smoke test only) |
| `RUSTFS_SECRET_KEY` | Smoke test secret key | no (smoke test only) |
| `RUSTFS_TEST_BUCKET` | Smoke test bucket name | no (default `smoke-bucket`) |

## Notes

- **Design:** see [docs/design.md](docs/design.md). Implementation plan and verification record: [docs/plans/2026-12-15-s3-explorer.md](docs/plans/2026-12-15-s3-explorer.md).
- **S3 client:** `s3_client` 1.1.0 was rejected: it has no `listBuckets` method and cannot pass a continuation token. The app uses a small GET-only S3 client in `lib/storage/` built on `package:http` and its own SigV4 signer (`listBuckets`, `listPage`, `openObject`). Path-style addressing is on by default; region defaults to `us-east-1`. Errors are mapped to clear messages and never include the secret key.
- **SQLite:** `sqlite3_flutter_libs` 0.6.0 is end-of-life. The project uses `sqlite3` ^3.9.3 only; its build hook supplies SQLite (including FTS5) as a native asset on all targets. The index file is `s3_explorer.sqlite` in the app support directory, in WAL mode. Schema lives in `lib/index/index_store.dart`; older index files are migrated on open (`PRAGMA user_version = 2`).
- **Whole-bucket filter query:** `objects` stores a `key_lower` column and a name index; `objects_search` is an FTS5 trigram index over `key_lower`, kept in sync inside each 1000-row page transaction and rebuilt on clear/delete. A fragment of 3 or more characters that matches fewer than 256 keys uses the trigram index; shorter fragments and broad matches use the literal `instr(key_lower, ?) > 0` scan, which is faster for them. The fragment is a case-insensitive substring match, combined with `type` and `size_bytes` range filters, sort order and `LIMIT/OFFSET` (200 rows per page). Filter results show full key paths and never folders.
- **Scanning:** `IsolateScanRunner` runs the scan and all SQLite writes in a background isolate with its own database connection and storage client. The UI only reads through its own connection. One scan runs at a time; scans needed by other buckets wait in state `waiting`. Restart after cancel/error starts at page 1 and upserts (keeps rows); only Rescan clears a bucket's rows. Stale `scanning`/`waiting` states are reset to `idle` on app start.
- **Live browsing:** pages of 1000 keys with one page of lookahead; stale requests are cancelled on prefix change; a failed page keeps loaded rows and shows Retry. Zero-size directory-marker keys ending in `/` are skipped; folders come from `CommonPrefixes`. Plain browsing never triggers a scan.
- **Downloads:** one at a time with a queue. Streams to `<name>.part`, renames on success, deletes the part file on cancel or error. Desktop asks for a save location (`file_selector`); mobile saves into the app documents directory with a unique name.
- **UI:** plain `ChangeNotifier` controllers with `ListenableBuilder`; no state-management package. Imports use `material_ui` because the Flutter 3.50 project template uses it. Wide windows (>= 800 px) show a bucket rail beside the browser; narrow windows show a bucket list screen then the browser.
- **Platform settings:** Android's main manifest has the `INTERNET` permission and allows cleartext traffic; iOS and macOS Info.plist files allow arbitrary HTTP loads; macOS entitlements allow outgoing network and user-selected file write. This is needed to reach `http://` self-hosted servers in v1; use HTTPS on untrusted networks. macOS secure storage uses the legacy keychain so no keychain-sharing entitlement or provisioning profile is needed. Linux secure storage needs libsecret and a running keyring.
- **Platform folders:** `android/`, `ios/`, `linux/`, `macos/`, `windows/` were generated by `flutter create`. Building each platform needs its toolchain: Linux needs clang, CMake, Ninja, pkg-config, GTK 3 dev headers and libsecret dev headers; macOS/iOS need Xcode; Windows needs Visual Studio C++ tools; Android needs the Android SDK.
- **Performance test:** `test/performance_test.dart` uses a fake 50,000-key client and checks live paging, scan ingest, name-sorted page reads and filter queries. Keep it passing when changing queries, indexing or paging.
