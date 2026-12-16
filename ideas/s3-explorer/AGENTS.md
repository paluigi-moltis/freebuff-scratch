# Agent instructions — s3-explorer idea

The repository rules in `/AGENTS.md` apply here. This file adds rules for this idea only.

## Context

- **Idea:** read-only S3-compatible viewer for desktop and mobile, with whole-bucket filters backed by a local SQLite index.
- **Stack:** Flutter 3.50+ / Dart 3.14+, `pub` with `pubspec.lock`; `material_ui`; `sqlite3` native assets; `http` + own SigV4 client; `flutter_secure_storage`; `file_selector`; `path_provider`.
- **Entry point:** `lib/main.dart`.
- **Status:** `active`

## Commands

Use these exact commands from `ideas/s3-explorer/`. Do not guess a different one.

```sh
# install (from the lockfile)
flutter pub get --enforce-lockfile

# run on a desktop or mobile target
flutter run -d linux

# test (unit, controller, widget, 50k-key performance; RustFS smoke is skipped without env)
flutter test

# check
flutter analyze

# RustFS smoke test (only with a running server and RUSTFS_* variables set)
set -a; source .env; set +a
flutter test test/rustfs_smoke_test.dart
```

## Environment

- The app needs no runtime environment variables. Credentials are entered in the connect screen; the secret key lives in `flutter_secure_storage`.
- `.env` is local and ignored by git. Never commit it, never print its values.
- `.env.example` holds only optional smoke-test variables: `RUSTFS_ENDPOINT`, `RUSTFS_ACCESS_KEY`, `RUSTFS_SECRET_KEY`, `RUSTFS_TEST_BUCKET`.
- Seed smoke data with `python3 tool/seed_rustfs_smoke.py` (needs `boto3`). Add any new variable to `.env.example` and the README table in the same change.

## Constraints

- **Read-only + download only.** Do not add upload, delete, rename, copy, move, bucket administration or in-app preview.
- **Whole-bucket filters.** Name, type and size filters always query the SQLite index for the whole bucket, never only the loaded folder. Plain browsing must stay live and must not trigger a scan. Name search uses the FTS5 trigram `objects_search` index for selective fragments of 3+ characters and `instr(key_lower, ?)` for short or broad fragments; keep both paths literal, case-insensitive and in sync with `objects`.
- **Never freeze the UI.** Paged lists (1000 live / 200 index rows), fixed-height rows, `ListView.builder`, 250 ms fragment debounce, cancel stale requests, no `await` in `build`. Scans and SQLite writes stay in `IsolateScanRunner`; the UI connection only reads.
- **Keep the storage layer ours.** Use `lib/storage/` (`StorageClient`, `S3StorageClient`) and its SigV4 HTTP client. Do not add `s3_client`: it lacks `listBuckets` and continuation-token support.
- **SQLite packaging.** Use `sqlite3` ^3.x native assets only. Do not add `sqlite3_flutter_libs` (end-of-life).
- **UI imports.** Use `package:material_ui/material_ui.dart`, matching the Flutter 3.50 template.
- **Secrets:** never log, display or persist the secret key outside `flutter_secure_storage`; error messages must not contain it.
- **S3 targets:** RustFS first, AWS S3 and R2 next; MinIO is not a test target. Path-style is on by default, region defaults to `us-east-1`.
- **Do not add dependencies without a clear need.** If one is added, update `pubspec.yaml` and `pubspec.lock` together.
- **Tests:** keep `test/rustfs_smoke_test.dart` skipped unless `RUSTFS_ENDPOINT`, `RUSTFS_ACCESS_KEY` and `RUSTFS_SECRET_KEY` are set. Keep the 50,000-key performance test meaningful; fix the code rather than loosening it.

## Definition of done

- `flutter analyze` reports no issues.
- `flutter test` passes (smoke test is skipped without env).
- Changes to S3 access, paging, scanning or SQLite also run the RustFS smoke test against a real server.
- `README.md` commands, variables and behaviour are up to date.
- `.env` and real credentials are not committed.
- This file is still true. Update it when the stack or constraints change.

## Do not

- Change files outside this folder, except the index row in the root `README.md`.
- Add a root-level manifest, shared package or workspace config.
- Take a dependency from another idea folder.
- Add features outside v1 scope without asking.
