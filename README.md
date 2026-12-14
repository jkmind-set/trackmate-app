# TrackMate App (Android · Flutter)

Android companion app for **[TrackMate](https://github.com/jkmind-set/trackmate-ros2)** — bringing the same expressive robot face, 3×2 room deck, live `house.pgm` floorplan, charging status, and E-STOP from **[rasp-display](https://github.com/jkmind-set/rasp-display)** onto your phone over home Wi-Fi.

Zero ROS on the phone: the app talks directly to TrackMate's existing stdlib HTTP/JSON bridge (`trackmate_api` on port `8090`).

---

## Architecture & Ecosystem

```text
TrackMate (ROS 2 Humble · Pi 5)
  └─ trackmate_api (:8090, Bearer token on POST)
       ├──▶ rasp-display (Desk Pi 5 · 480×320 SPI touchscreen)
       └──▶ trackmate-app (Android · Flutter)   ◀── this repo
```

- **[jkmind-set/trackmate-ros2](https://github.com/jkmind-set/trackmate-ros2)** — ROS 2 Humble workspace (`src/slam/slam/trackmate_api.py` defines the HTTP/JSON API contract, Nav2 named-room navigation, gated LiDAR room discovery, and voltage-curve charging detection).
- **[jkmind-set/rasp-display](https://github.com/jkmind-set/rasp-display)** — 480×320 Raspberry Pi desk companion display that established the UX model mirrored here (mood expressions, gaze from `angular_z`, 1.5 s online / 5 s offline polling, battery staleness `?`, and charging `⚡` indicator).

---

## Features

- **Expressive Robot Face (`lib/widgets/face.dart`)**: `CustomPainter` eyes matching `rasp-display` moods (`idle`, `navigating`, `exploring`, `recovering`, `arrived`, `sleepy`, `charging ⚡`, `offline`), glancing into turns (`-angular_z`) with discrete 4.5 s blinks.
- **3×2 Room Deck + Controls (`lib/screens/home_screen.dart`)**: Highlights TrackMate's current room (`Here`) and active Nav2 destination (`X.X m`), long-press any room to set AMCL location (`POST /api/pose/<room>`), plus 1-tap **Find Me** (`POST /api/localize`) and red **STOP** (`POST /api/stop`).
- **Live Mini-Map (`lib/widgets/mini_map.dart`)**: Renders `/api/map.png` (`house.pgm`) with room markers, dashed line to the active target room, live robot dot + heading arrow, pose-uncertainty hint, and quick **Find Me / STOP** buttons.
- **Visibility-Gated Camera Tab (`lib/widgets/camera_view.dart`)**: Streams TrackMate's Aurora 930 RGB feed from `web_video_server` on port `8080` (`/ascamera/camera_publisher/rgb0/image`). Automatically stops the HTTP stream when you switch tabs, open Settings, or background the app, and includes a **Snap** (snapshot-on-tap) fallback mode plus a quick **STOP** button.
- **Honest Battery & Charging Pill**: Shows `⚡ 82%` / `⚡ Full` while charging and **`Battery ?`** whenever the bridge reports `battery_stale: true` or `battery_pct: null` — never freezes an old percentage.
- **Secure Token Storage (`lib/screens/settings_screen.dart`)**: Stores the bridge URL and Bearer token in Android Keystore via `flutter_secure_storage`. The saved token is never echoed back in plain text, never logged, and never committed to Git. A `401 Unauthorized` response surfaces a clear *"check the API token in Settings"* banner with a quick Settings shortcut.

---

## Setup & Build

### Prerequisites
- Flutter SDK (`>= 3.5` Dart SDK)
- Android SDK (`minSdk` from Flutter template, cleartext HTTP enabled in `AndroidManifest.xml` for LAN bridge access)
- Phone on the same Wi-Fi network as TrackMate

### Run locally
```bash
flutter pub get
flutter analyze
flutter test
flutter run
```

### Build APK (or download from GitHub Actions)
```bash
flutter build apk --release
```
Every push to `main` also builds debug and release APKs via `.github/workflows/android-apk.yml` (useful if developing on an ARM64 Linux/WSL host where Google's x86_64 Android `aapt2` / `gen_snapshot` binaries are unavailable).

### First-Time In-App Pairing
1. Open **Settings** (top-right gear icon).
2. Confirm **TrackMate address** (e.g. `http://<trackmate-ip>:8090`) and tap **Test Connection**.
3. Paste the token from `/home/ubuntu/.trackmate_api_token` on TrackMate into **API token** and tap **Save**.

---

## Future Enhancements

- **Manual joystick**: Requires a dedicated bridge endpoint with a server-side dead-man watchdog that zeroes `cmd_vel` on disconnect through the clamped velocity path.
- **Push / local notifications**: Arrived, low battery, or stuck alerts (foreground service or lightweight relay).
- **QR pairing**: Scan a QR code displayed on `rasp-display` to transfer bridge URL + API token without typing.
- **Away-from-home access**: Tailscale link across TrackMate, `rasp-display`, and phone.
