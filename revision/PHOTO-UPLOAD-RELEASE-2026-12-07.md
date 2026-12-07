# Photo-upload release candidate — 2026-12-07

Branch: `codex/photo-upload-release`, based on `origin/main` at `5ccbbf4`.
Prepared in an isolated worktree. Unrelated changes in the original checkout remain on standby. No push, merge, store upload, or production change is included.

## Behavior

- Hito photos use JPEG quality 70 with `minWidth=1280`, `minHeight=1280` (previously 80 / 1920 / 1920). These plugin parameters are sizing targets, not a 1280-pixel maximum on the long edge. Aspect ratio is retained; 4:3 landscape test output is 1706x1280.
- Compress and send one photo at a time. Await its successful server response before preparing the next. Do not retain all ten compressed photos in the multipart request.
- Up to three attempts per photo, with 1s/2s backoff, only for temporary network/HTTP failures. Retry the exact same compressed bytes. The existing backend deduplicates by hito and source SHA-256, including a lost response after persistence.
- Do not retry authorization/validation/TLS errors. A session change prevents later uploads/retries using the previous token.
- The shared API client optionally preserves network exception types for photo requests. Other requests retain existing exception presentation and behavior.
- Voice notes still upload separately after photos. Other image upload policies, exports, authentication, GPS, dependencies, and store version settings are unchanged.

## Verification

- 94 Flutter tests passed: photo upload/retries, permissions/session replacement, voice delivery, hito forms/editing, media, API destinations and isolation.
- Dart analysis of modified transport/compression and new uploader/tests: no issues.
- Android emulator test used the real native image compressor, with offline synthetic 12MP portrait/landscape samples. Original bundled image plus deterministic detail texture is test data, not a production photo. Both outputs decode as JPEG and preserve aspect ratio.
  - Landscape: 876342 bytes -> 359988 bytes (58.9% smaller), 1706x1280.
  - Portrait: 878803 bytes -> 362062 bytes (58.8% smaller), 1280x1706.
  - Before/after samples inspected visually. These measurements are sample-specific, not a promise for every photo.
  - Harness reported success; its cleanup tried the old `com.papigiras.lab` ID and printed an uninstall warning after tests passed.
- Existing backend: 13 real PostgreSQL durability/deduplication tests passed with `-Xmx256m`, including ten individual photo retries after processing. This is the backend Java heap limit, not a measurement of phone memory.
- Evidence logs and native JPEG samples are in the ignored `build/photo-release-evidence/` directory.

## Release limits

This is foreground upload with bounded retries, not a persistent background queue. A sustained outage can still require review of the saved hito. Existing saved pictures are not recompressed. This change cannot recover photos whose bytes never reached the backend.

iOS source is shared but iOS native compression/build has not been run on this Windows machine; Xcode Cloud or a Mac build and device check are still required. Confirm the latest Android store versionCode and iOS version/build counter before submission. No version increment has been guessed.

Connected Android build command (add confirmed store version arguments before submission):

```powershell
flutter build appbundle --release --dart-define=PAPIGIRAS_API_URL=https://stingray-app-9tqd9-djh6d.ondigitalocean.app
```

## Android validation artifact

Signed AAB built successfully with the existing local signing key. Signature verification passed (the Android signing certificate is self-signed). The artifact was not uploaded.

- Path: `build/app/outputs/bundle/release/app-release.aab`
- SHA-256: `13bf99f80447ac251dac350168312bd0f14deac5cfd980f90ea15bb185187db3`
- Retains repository Android version `1.1.3+17`: this is a build-validation artifact, not a claim that build 17 is available for a new Play submission. Confirm the latest store code and rebuild with the next approved code before uploading.
- Inspected compiled `libapp.so` for arm64-v8a, armeabi-v7a and x86_64: each contains the official HTTPS API URL, connected-mode transport message and new per-photo progress text; the local-only transport error branch is absent.
- No physical device or production-account upload was performed.

## Honest Spanish upload outcomes

- A hito is described as saved only after the creation response returns a valid persisted ID. A lost creation response is described as unknown; attachments were not sent and automatic creation retries remain blocked.
- Photo progress carries server-receipt counts independently of bytes sent. Reaching 100% transfer is not a storage receipt.
- Partial failures show confirmed photos, the one photo whose result is uncertain (when applicable), and subsequent photos not sent. Explicit rejections and compression errors do not invent uncertainty. An uncertain earlier attempt is not erased by a later authorization rejection.
- A successful photo endpoint response is a durable-storage receipt even if its empty response stream subsequently disconnects. This avoids a false error after acknowledged success.
- Voice failures identify the voice note separately; confirmed photos remain confirmed. Session/permission explanations are appended without hiding the known save state.
- The UI does not infer success from gallery counts or missing thumbnails. Unconfirmed is not presented as failed or lost.
- Expanded regression suite: 102 tests passed, including receipt counts, lost creation response, partial failure, late rejection, voice-only failure, and the Spanish form error.

Updated Android AAB rebuilt with the Spanish outcome changes; signature, production destination, connected mode, and receipt messages verified in all three compiled architectures. Static analysis: no issues.
