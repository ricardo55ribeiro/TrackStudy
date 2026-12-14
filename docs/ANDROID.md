# TrackStudy on Android

Android 7.0 (API 24) or newer is supported. The application ID is `dev.trackstudy.trackstudy`. Windows and Android share the same tracking rules, SQLite storage, journal, planning features and optional sync engine.

## Build

Install Flutter 3.47.5, Android SDK platform 36 and a compatible JDK (JDK 21 is used by this project). Accept the Android SDK licenses. The build uses NDK 28.2.13676358; Gradle can download missing SDK components. The PowerShell helper detects standard Windows Android Studio/SDK locations, or uses `JAVA_HOME` and `ANDROID_HOME`.

From the project root:

```powershell
./tool/flutter.ps1 pub get
./tool/package-android.ps1
```

Output: `dist/TrackStudy-android-release.apk`. The helper reads optional public Supabase configuration from the ignored `.env.local`; see [Supabase setup](SUPABASE.md).

On first use, the helper creates a persistent personal release key in `android/signing/trackstudy-release.p12` and credentials in `android/key.properties`. Both are ignored by Git. **Back up both privately**: later updates require the same key. An existing key is reused, and an orphaned key is not overwritten. Direct `flutter build apk --release` requires the signing configuration first; a release is never silently signed with the debug key.

## Install and update

Copy the signed APK to your phone and open it in Files. If prompted, allow that app to install APKs, then choose Install or Update. For updates, **do not uninstall TrackStudy or clear its storage**: that would remove the local database and unsynchronized work. Debug builds use a different signing identity and are for test devices.

On a fresh installation, sign in to the same Supabase project and account before entering data if you want to adopt an existing cloud dataset. Settings shows sync status and pending changes.

## Home-screen widgets

Touch and hold a blank space on the home screen and open **Widgets**. Find **TrackStudy**, then place **Daily Schedule**, **Monthly View** or both. To resize a widget, touch and hold it and drag its resize handles. The widget picker and resize controls vary by launcher.

- **Daily Schedule** shows the actual local day. Scroll from 00:00 to 24:00 to see recurring blocks and scheduled Today tasks. Tap the date to return to the current-time line. Tap **+** to add a recurring block for the current weekday.
- **Monthly View** shows academic events and highlights the current local date. Use the arrows to browse and tap the month label to return to the current month. Each widget has its own displayed month. Tap **+** to add an event. The editor starts on today's date in the current month or the first day of a browsed month. You can edit that date.

The **+** actions open the regular TrackStudy editors directly. Save stores the record locally and refreshes the widgets. Save, Cancel and Back close the editor and return to the launcher. If the widget asks you to initialize TrackStudy, open the main app once.

The widgets read the local SQLite database. They work offline and use TrackStudy's Light, Dark or System theme. Successful edits and sync runs request a refresh. The schedule requests a current-time update about once a minute while Android can run it. Android can batch or defer refreshes, including in Doze or Battery Saver.

The schedule tries to center itself when you add or resize the widget or when the date changes. On Android 16 QPR2 (API 36.1) or newer, TrackStudy can recenter after launcher reports establish about two minutes without scrolling. Some launchers batch or omit these reports. Tap the date to recenter at any time. Monthly View returns to the current month on a background update after about two minutes without using its navigation controls. Opening its event editor pauses that reset.

## Background sync

While signed in, you can turn on **Settings → Sync → Background sync**. It is off by default and applies only to this Android device. TrackStudy asks Android to run a short sync about once an hour when a network connection is available, even with the app closed.

Android controls the timing. Doze, Battery Saver and device policies can delay or skip a run. If you force-stop TrackStudy, open it again to allow background work to resume. Opening or resuming the app still checks for cloud changes. Turn the switch off at any time. Signing out also turns it off and cancels scheduled work.

Background sync uses the same carryover and SQLite code as the foreground app. The next supported startup, resume or authorized hourly sync fills missed local dates. Android can delay a worker past midnight. The widgets read existing SQLite dates and refresh after successful changes. To sync Today in 1.13, update the app over the existing installation after migration 012. [Upgrade order](SUPABASE.md#upgrade-to-113)

## Data and backup

SQLite is stored in the app's private support directory; **Settings → Data** shows the path. Export JSON and Restore backup use Android's system document picker. No broad storage permission is needed. Local data and exported JSON are plaintext; authentication sessions use platform secure storage.

Automatic OS backup/device transfer is disabled. Use Supabase or explicit JSON exports to transfer data, and retain private copies of backups and release signing material.

## Native tests

Use a dedicated emulator or test device, not your everyday installation. The debug test runner may replace an existing release installation because its certificate differs.

```powershell
./tool/flutter.ps1 devices
./tool/flutter.ps1 test integration_test/android_test.dart --device-id=<test-device-id>
```

Tests use fixture sessions/databases and a simulated second client/cloud. They do not sign into a real Supabase account. Run test/build commands sequentially in one checkout.

To check the Kotlin widget queries against the Dart repository, generate the shared fixture with `TRACKSTUDY_WIDGET_FIXTURE` set to a new test directory and run `flutter test test/android_widget_fixture_test.dart`. Copy the generated `planning.sqlite` and `planning.json` into the debug app's private cache with ADB `run-as`. Build the test APK with `gradlew :app:assembleDebugAndroidTest` from `android`, install it on the same emulator and run `adb shell am instrument -w dev.trackstudy.trackstudy.test/dev.trackstudy.trackstudy.WidgetInstrumentation`.
