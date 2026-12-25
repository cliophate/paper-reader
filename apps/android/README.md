# Paper for Android

Paper needs Android 10 or later and a Paper server with HTTPS. If your server uses owner login, Paper signs you in through your browser. If login is off, Paper connects directly.

The app covers the library, the article reader, highlights and notes, and offline reading. Kirby notes and article discussions appear once you set them up on the server. Briefings and Pulse are not in the app yet.

The [Android app workflow](../../.github/workflows/android.yml) runs unit tests, lint and APK builds on GitHub Actions. Open a successful run under **Actions** and download **Paper-Android-debug** under **Artifacts** to sideload without building locally. GitHub keeps the artifact for 14 days.

## Build

You need JDK 21 and the Android SDK with `platforms;android-36` and `build-tools;36.0.0`. Point the build at both:

```sh
export JAVA_HOME=/path/to/jdk-21
export ANDROID_HOME=/path/to/android-sdk
cd apps/android
./gradlew assembleDebug
```

The APK lands in `app/build/outputs/apk/debug/app-debug.apk`.

## Install

Turn on USB debugging on the device, connect it, then run:

```sh
./gradlew installDebug
```

You can also copy the APK to the device and open it. Android asks you to allow installs from that source.

Open Paper and enter your server's HTTPS address. If the server is on a tailnet or another VPN, connect to it first. Paper trusts the certificate authorities that ship with Android, not ones you installed yourself.

Without a browser on the device, choose **Use an app token instead** and paste a Paper app token from **Settings > Access** on the web.

Signing out, or a revoked token, deletes every downloaded article from the device.

## Test

```sh
./gradlew testDebugUnitTest lintDebug
```

The tests run on the JVM with Robolectric. They use synthetic articles and a small fake server in `FakePaper.kt`, never a real library. The first run downloads an Android runtime.

The JVM has no web engine, so `tests/browser/android-reader.pw.ts` in the repository root opens a rendered article in Chromium. It checks that scripts in an article never run and that text selection works. The page is `tests/fixtures/android-reader.html`. If you change the reader template, `ReaderFixtureTest` fails and tells you which file to copy over it.

Debug builds also accept `http://localhost` and `http://127.0.0.1`. To use a development server from a device, run `adb reverse tcp:8080 tcp:8080` and connect to `http://localhost:8080`. Release builds only accept HTTPS.

## Layout

- `data/api` holds the server contracts, `data/auth` the sign-in flow and encrypted credentials.
- `data/local` is the Room database. `data/sync` pulls changes, sends queued edits and downloads articles.
- `ui` has one package per screen, plus `ui/navigation` and `ui/theme`.

The reader shows server-sanitized HTML in a WebView. Each page carries a content security policy that blocks every script, inline handler and frame, so an article can't run code. JavaScript itself is on, because the app calls `evaluateJavascript` to read selected text, find a tapped highlight, scroll to a passage and update the footer. There is no JavaScript interface back into the app.

`Passages.kt` draws saved highlights into the article. It follows `src/client/passage.ts`. `ReaderPassage.js` is generated from the same file with `npm run generate:reader-passage`, which also writes the iPad's copy.

The bundled fonts are the iPad app's, each with its Open Font License text in `app/src/main/assets/reader/fonts`.
