# Packaging Branch Atlas

`tool/package_app.py` builds these packages into `dist/<version>/`. It never publishes or uploads
anything.

```bash
tool/package_app.py linux
tool/package_app.py android
tool/package_app.py web --server-url wss://atlas.example.com/ws --project-id <project id>
```

| Package | Holds |
|---|---|
| Linux, x64 | the desktop app, the `branch-atlas` command, the `branch-ops` pack and the add-on manifest |
| Android | a signed APK and App Bundle (AAB) |
| Web | static files |

All of them need the Flutter SDK, Python 3 and ImageMagick (`convert`). Linux also needs the GTK 3
and libsecret development files (`libgtk-3-dev`, `libsecret-1-dev`), and Android needs `ANDROID_HOME`
and the [signing key](#android-signing-key). Do not run the app's tests during a build: both write
the same generated files.

`tool/package_app.py linux` builds on this computer, and the app may then not start on an older Linux.
For a package that others use, run `tool/build-linux-package.sh`: it makes the same build in a
container with Ubuntu 22.04, and needs Docker or Podman.

There is no Windows or macOS package: Flutter builds those only on the same system.

## Signing in

A package holds no add-on credential, because everyone who gets a web bundle or an APK can read what
is inside. The script has no option for one, and refuses to run when `ATLAS_CREDENTIAL` is set or
the server address holds a password, query or fragment. A development run can still take
`--dart-define=ATLAS_CREDENTIAL`; never share the result.

The `branch-atlas` command signs both apps in: the desktop app reads the connection that the command
stored, and the Android app scans the code of `branch-atlas phone`.

Without that command, the user enters the credential on the connect screen. The operator of the
Artalized server gets one by registering the add-on. The screen also asks for the server address and
the project ID when a build does not supply them, as `flutter run --dart-define=ATLAS_BACKEND=live`
does not.

| Platform | Server address and project | Credential |
|---|---|---|
| Android | App preferences | Encrypted, with a key in the Android Keystore; not part of a backup |
| Web | Browser storage | In memory only: the user enters it again after a reload |
| Linux | `~/.config/branch-atlas/connection.json`, written by the command | The same file, readable only by the user |

The web keeps the credential in memory because any script on the page's origin can read browser
storage.

The connect screen comes back, with the reason, when the server rejects or revokes the credential, or
when a lost connection does not return. A rejected credential is deleted from the device. The
**Disconnect** button at the top right of the graph deletes it too, so that the user can enter
another one.

## Endpoint

The web needs `--server-url` and `--project-id`; they are built in, so one bundle serves one server
and one project. Leave both out for Linux and Android, so that one package serves everyone. The address must be `wss://`; an address on the local
machine is refused without `--not-publishable`.

## Identity

| Value | Source |
|---|---|
| Application id, display name, description, version | `app/pubspec.yaml` |
| Icons, web and Android | `app/branding/icon.svg` |

The web and Android builds redraw the icons. After changing the SVG, run `tool/package_app.py icons` and
commit the result. The number after `+` in the version is the Android `versionCode`: raise it for
every release, because Android installs an update only when it is higher.

## Web

Extract the archive and serve the directory in it from any static host. The bundle loads nothing from
a CDN. For a path other than `/`, build with `--base-href /path/`.

The page and the Artalized server must have the same origin (scheme, host and port). The server sends
no CORS header with `GET /api`, so a browser blocks that request from any other origin.
Let one web server serve the files and forward `/api` and the WebSocket path to Artalized.

## Android signing key

The key comes from the environment. The script names each variable that is not set and stops.

| Variable | Holds |
|---|---|
| `ARTALIZED_ANDROID_KEYSTORE_PATH` | path of the keystore |
| `ARTALIZED_ANDROID_KEYSTORE_PASSWORD` | its password |
| `ARTALIZED_ANDROID_KEY_ALIAS` | alias of the key |
| `ARTALIZED_ANDROID_KEY_PASSWORD` | password of the key |

These are the variables of the Artalized client. Keep the key outside this repository and back it up:
Android accepts an update only with the signature of the installed app.

Check a package before you hand it out. `CN=Android Debug` means that it must not be published:

```bash
"$ANDROID_HOME"/build-tools/<version>/apksigner verify --print-certs dist/<version>/*-android.apk
```

## Local test builds

`--not-publishable` accepts an address on the local machine and, when no signing variable is set,
signs with the Android debug key. The file name then contains `NOT-PUBLISHABLE`.

`tool/verify-real-server.sh --hold` starts a server to test against. To reach it from a device, run
`adb reverse tcp:<port> tcp:<port>`.

## Release

A release offers the Linux package at `https://artalized.com/downloads/branch-atlas/`. The website shows
its download button by itself once `latest.json` is there.

1. Raise `version` in `app/pubspec.yaml`, also the number after `+`. In `CHANGELOG.md`, give the
   changes a section with that version. Change the file name in `README.md`. Merge it.
2. Rehearse: `tool/release.sh --dry-run vX.Y.Z`.
3. Release: `tool/release.sh vX.Y.Z`. It uploads over SSH, so only a maintainer can.

Besides the needs of a build, the script uses Xvfb and `xwininfo` (`x11-utils`) to start the packaged
app where nobody sees it.
