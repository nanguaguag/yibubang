# Android update data-retention regression

Run on the host with Flutter:

```text
flutter test test/android_update_fixture_test.dart test/app_update_service_test.dart
```

The fixture creates a temporary question-bank SQLite artifact, user-data
database, answer history, note, paired-device preferences, pending outbox and
pull cursor. It passes a synthetic 2.2.7 update to the app's real update check,
URL resolution, download and installer handoff. Download bytes and progress
are checked. The installer callback is a test double, not an APK or an Android
install. Reopening the app database with a mock 2.2.7 version must preserve the
bank and all seeded rows. A mock peer then verifies that sync resumes from the
old cursor, receives the queued changes, and returns an attempt to merge.
HTTP responses are in-memory; no production account, physical device, release
tag, official signing credentials, or live sync endpoint is used.

## Separate Android emulator acceptance test (not covered by the host fixture)

1. Use a disposable Android emulator and an emulator-specific ADB serial. Build
   two copies with the same dedicated test application ID (not the production
   ID) and the same disposable signing key. Give the second copy a higher
   version name **and** versionCode. Verify both APKs' identifiers, versionCodes
   and signer fingerprints before installing either.
2. Configure a test-only manifest and sync endpoints reachable only from the
   emulator, without external fallback. Serve the actual higher-version test
   APK. Install the older build on the emulator and create one synthetic bank,
   answer, note, paired identity, pending change, and nonzero sync cursor.
3. In the old app, check for an update, tap the in-app download button, and
   accept the Android installer prompt. An `adb install -r` run is useful as a
   separate platform control, but does not validate the in-app installer flow.
4. Verify Android reports the higher package versionCode and the existing
   private data directory is reused. In the updated app, reopen the fixture
   bank, answer history, and note; confirm the paired identity remains and the
   pending outgoing mutation and one incoming peer mutation sync without a
   new pairing. Only this run exercises Android PackageInstaller, permission
   prompts, real same-signer replacement and an actual process restart.
