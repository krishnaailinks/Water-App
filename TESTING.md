# Maruti Water camera test

The test APK uses the Android application ID `com.krishnaailinks.marutiwater.dev.camera3`.
Keep the Play Store app installed. A previous developer build with the same
ID and a different signing key can prevent installation. Check the ID before
removing any developer build because uninstalling deletes its local data.

## On a phone

1. Open **Maruti Water Test 3**. The two camera checks work with airplane mode on.
2. Tap **Scan QR or barcode**, allow the camera, then point it at the test
   label on another screen. The first screen should show `MWS-COM-001013-Q-001`
   once. The example only checks decoding. No catalogue record is required.
3. The live view starts with CameraX and ML Kit. On a reader or camera
   startup failure, it switches once to a second live scanner using Android's
   older camera API and ZXing. Both run on the device. No switch is attempted
   if camera permission is denied. Note whether the status shows **Camera
   and reader active** or **Backup scanner active**. If both fail, record
   the code in brackets. Tap **Phone camera**, photograph one QR code and accept it.
   Confirm that it returns to the same form. Try the Scan tab in the read-only
   preview too. The sample QR only validates decoding on the offline screen.
   Open the scanner again. Cancel gallery selection and check that the live
   preview resumes. Then select the sample QR image from the gallery.
4. Background the scanner, unlock the phone and try the camera switch and
   torch if available. Test permission denial, then grant access in Android
   app settings and return. Check that the preview recovers.
5. Tap **Take or select a photo**. Take a picture, inspect the preview, then
   pick a different image. The test displays the image locally.
6. Optional **Open read-only app** connects to the configured backend for
   sign-in and viewing. The supplied configuration points to live data.
   Record changes, uploads, scan logging and dispatch are blocked by the test
   client. A save may show an error. Close the app from Recents and relaunch
   to return to the checks.

Record the phone model, Android version, test step and error if a check fails.
Do not include customer data in screenshots.

## Build and test

Use Flutter 3.50.3, JDK 21 and Android SDK 36. Supply the dev configuration
described in the README. Keep credentials and signing keys out of Git.

```sh
flutter pub get
flutter test
dart analyze
flutter build apk --release --flavor dev --target lib/main_camera_test.dart \
  --dart-define-from-file=config/dev.json --build-number=5
python3 scripts/check_scanner_apk.py build/app/outputs/flutter-apk/app-dev-release.apk
```

The APK check reads the compiled DEX methods. It catches the missing
public constructors for ML Kit's manifest registrars in Test 2. Class names
alone cannot confirm that Android can initialize the reader. Run the check
on each minified APK before device testing.

Build number 5 is for this local test. The camera entry point refuses other
flavors. Never distribute this APK as a Play release. The normal app starts
from `lib/main.dart`. Use an isolated backend before testing actual writes,
including stock movements, registrations, warranty claims and complaints.
Test both roles, scan back into a partially completed form, and check the
account switch with a cached catalogue. Confirm the highest version code in
Play Console and the release signing configuration before preparing any update.

## Database checks

Migration 0031 is separate from the APK. It follows 0030. It affects signup,
profile changes, lookup visibility and QR numbering. Review existing owners
and duplicate registrations before deployment. Verified owners need trusted
provisioning. A role from signup metadata cannot promote an account. Check
the live migration history and try a backed-up staging copy before rollout.

The database regression script uses a disposable in-memory database and
synthetic users. It never connects to Supabase. From the repository root,
use a local Node installation and the previous schema to test both upgrades
and fresh installs.

```sh
npm install --prefix supabase/tests --no-save --no-package-lock @electric-sql/pglite@0.6.3
previous=$(mktemp)
git show f0e46f67a28a46a6a35a773af67ebac44ce99dd0:supabase/master_schema.sql > "$previous"
node supabase/tests/guards.mjs "$previous"
rm "$previous"
```

The script checks allocation, rollback and lock acquisition. Use two independent
PostgreSQL sessions on staging to verify concurrent label generation.
