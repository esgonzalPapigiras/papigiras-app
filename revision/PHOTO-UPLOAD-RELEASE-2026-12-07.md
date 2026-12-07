# Photo upload release — 2026-12-07

Isolated branch: `codex/photo-upload-release`, based on mobile `main` at `5ccbbf4`. Only the photo-upload/recovery changes are included. Original working-copy login, GPS, version and native-platform edits remain untouched. No push or store upload has been performed.

## Current behavior

- Each selected photo is compressed once (JPEG, quality 70, 1280 minimum-dimension setting with aspect ratio retained), then copied into a private persistent journal with its SHA-256. UUID, request data and exact file bytes are saved before sending any server mutation. The journal contains no authentication tokens and is scoped to coordinator/tour.
- Before creating/retrying anything, the app queries the server receipt. Creation uses the same UUID; photos/audio use stable checksums. It sends only missing files and queries again after each attempt, including lost responses.
- A final status check must contain all intended hashes before showing success. Byte-transfer progress and thumbnail visibility are not proof of storage.
- Spanish pending messages report the last verified saved state and preserve the pending files. They do not claim an interrupted request failed or succeeded. Production no longer uses “no pudimos confirmar”.
- Bounded immediate retries are followed by a 10-second retry timer while the composer is open and foregrounded. Closing it preserves the submission; reopening Crear hito in that tour resumes the same UUID/files. This is not an OS-managed background uploader.
- Explicitly discarding pending local files does not delete anything already saved on the server. A deleted server hito is never automatically recreated. Account changes and permissions stop replay.
- If the new endpoint is missing, the app retains the draft and does not fall back to legacy non-idempotent creation.

## Required backend

Deploy backend commit `08fd167` (`codex/hito-upload-verification`) first. It adds V29 and authenticated submission-status/idempotent-creation routes. Older app routes remain available. Both backend and app releases are needed for automatic verification; a backend-only deployment cannot add these client behaviors.

## Validation

- 238 Flutter tests passed; four environment-specific tests skipped. Coverage includes hito forms/editing, photo uploads, voice, media, sessions, API destination and the new verification flow.
- New tests cover lost creation/photo/audio responses, partial batches, reconnects, persisted restart recovery without recompression, closed-screen timer cancellation, HTTP payloads/authentication, missing endpoints, deleted hitos, malformed status, changed files and duplicate selections.
- Static analysis of changed implementation and new tests: no issues.
- Backend default suite: 512 passed / 25 optional skipped. Additional explicit PostgreSQL, JPA transaction, migration/full startup and photo heap tests passed with `-Xmx256m`. See backend verification report for commands/results and the obsolete-fixture validation failure.
- Earlier native Android compression check used synthetic 12MP portrait/landscape images: 876342 -> 359988 bytes and 878803 -> 362062 bytes, outputs 1706x1280 and 1280x1706. Same compression implementation is retained. These are sample-specific measurements, not a guarantee for all images.
- No physical-device or production-account upload was performed. iOS native build/signing still requires a Mac/Xcode environment.

## Android artifact and store version

Production build command:

```powershell
flutter build appbundle --release --dart-define=PAPIGIRAS_API_URL=https://stingray-app-9tqd9-djh6d.ondigitalocean.app
```

The repository version remains `1.1.3+17`. This is a validation build: confirm the latest store version/build counters before selecting a new submission number. No version increment has been guessed. The previous bundle hash is obsolete after this verification update; final artifact evidence is appended below.

Final Android validation: signed AAB built successfully; `jarsigner -verify` passed (existing self-signed Android certificate). Compiled arm64-v8a, armeabi-v7a and x86_64 libraries each contain the official API URL, submission-verification route, persistent-journal key and connected-mode transport; the local-only transport branch is absent.

- Artifact: `build/app/outputs/bundle/release/app-release.aab`
- SHA-256: `7c9abaa8f8cbe0e15067f5ad62071f91373a448afa33afd9528593e8a346a0ac`
- Initial build with `--no-pub` encountered stale integration-test plugin registration. A normal release build regenerated Flutter metadata and passed; no production source workaround was added.

## Authorized release version (2026-12-07)

User-provided store screenshots show iOS 1.1.4 and latest Android versionCode 17. This release uses Android 1.1.5+18 and Xcode Cloud default iOS marketing version 1.1.5. iOS retains CI_BUILD_NUMBER, independently of Android. This supersedes the earlier validation-only 1.1.3+17 artifact; its hash above is historical. Push to both main branches was explicitly authorized. Store submission is separate.

Versioned Android release rebuilt and verified: manifest `versionName=1.1.5`, `versionCode=18`; signature verified; official API URL and verification route present in all three architectures. Current AAB SHA-256: `ecdd447a03e9b817b5276c10a349b5b324fd282f826af385474289220dc2bdda`. Xcode Cloud validator accepted a valid counter; native iOS archive runs in Xcode Cloud, not on this Windows host.
