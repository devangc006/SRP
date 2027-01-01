# Kochi City Police — Tactical Convergence Mobile App (`mobile_app`)

Flutter mobile client for field officers (`CPO`, `SCPO`, `ASI`) and supervisory officers (`SI`, `CI`, `ACP`, `DCP`) connected to the **Isochrone Command Engine** (`../Isochrone`).

- **PC Web Portal (`ADMIN` + `SUPERVISOR`)** handles command dashboards, operation dispatch, coverage vacuum monitoring, and station oversight.
- **Mobile App (`OFFICER` + `SUPERVISOR`)** handles live GPS telemetry, turn-by-turn convergence map (`flutter_map`), quantized peer awareness (~75m grid for field officers), route reroutes, and biometric/Keystore ECC P-256 arrival verification. (`ADMIN` headquarters accounts are blocked from mobile login.)

---

## Prerequisites

- **Flutter SDK** (`Dart ^3.14.4` — check with `flutter --version`)
- **Android Studio / Android SDK** (for Android emulator or physical Android device builds)
- **Running Isochrone backend** (see [../Isochrone/README.md](../Isochrone/README.md)) reachable at port `8000`
  - Quick check: `curl http://localhost:8000/health`

---

## 1. Install Dependencies

```bash
cd mobile_app
flutter pub get
```

---

## 2. Configure Backend URL (`--dart-define`)

The app resolves its backend URL in [lib/config/api_config.dart](lib/config/api_config.dart):

| Target | Default | Override needed? |
| --- | --- | --- |
| **Android Emulator** | `http://10.0.2.2:8000` / `ws://10.0.2.2:8000` | No (automatically maps to host `localhost:8000`) |
| **Web / Desktop** | `http://localhost:8000` / `ws://localhost:8000` | No |
| **Physical Android Device (LAN)** | Must point to your PC's LAN IP | **Yes** (use `--dart-define`) |
| **Production / Hosted API** | HTTPS/WSS origin | **Yes** (use `--dart-define`) |

Find your machine's LAN IP on Linux with `ip addr` or `hostname -I`.

---

## 3. Running the App

### Option A: Android Emulator
```bash
cd mobile_app
flutter run
```

### Option B: Physical Android Device (Same Wi-Fi / LAN)
```bash
cd mobile_app
flutter run \
  --dart-define=API_BASE_URL=http://192.168.1.42:8000 \
  --dart-define=WS_BASE_URL=ws://192.168.1.42:8000
```
*(Replace `192.168.1.42` with your PC's LAN IP and ensure firewall allows TCP `8000`.)*

### Option C: Build Debug / Release APK
```bash
flutter build apk --debug \
  --dart-define=API_BASE_URL=http://192.168.1.42:8000 \
  --dart-define=WS_BASE_URL=ws://192.168.1.42:8000
```
The output APK is saved under `build/app/outputs/flutter-apk/`.

---

## 4. Signing In & Auth Rules

The login screen authenticates via `POST /api/v1/auth/login` with `client: "mobile"`:
- Use your assigned **Badge No** (e.g., `KCH-FK-01`, `KCH-MT-02`, `KCH-RES-W1`, `KCH-EC-06`) and password provisioned in Supabase Auth.
- To create or sync accounts (including newly seeded reserve/patrol units and `SUPERVISOR` metadata), run from `Isochrone/`:
  ```bash
  SUPABASE_URL=https://<your-project>.supabase.co \
  SUPABASE_SERVICE_ROLE_KEY=<your-service-role-key> \
  ./backend/.venv/bin/python scripts/seed_auth_users.py
  ```
- **Role access:**
  - `OFFICER` (`CPO`, `SCPO`, `ASI`) → Mobile app only
  - `SUPERVISOR` (`SI`, `CI`, `ACP`, `DCP`) → Mobile app + PC Web Portal (`/station`)
  - `ADMIN` (`KCH-CMD-00`) → PC Web Portal only (blocked on mobile)

Tokens are persisted securely using `flutter_secure_storage` (Android Keystore-backed).

---

## 5. GPS, Biometrics & Optional Push Notifications

- **Location / Kochi bounding box:** The Valhalla routing graph covers Kochi (`76.15,9.85,76.45,10.15`). If testing from outside Kochi on an emulator, spoof coordinates (e.g., `9.9658, 76.2421` — Fort Kochi) via Android Emulator → **Extended Controls → Location**.
- **Biometric / ECC P-256 arrival signing:** `local_auth` + Keystore signing is used to sign single-use arrival nonces when inside the 50m destination geofence. Set up a screen lock/PIN or fingerprint on the test emulator/device.
- **Optional Firebase Cloud Messaging (FCM):**
  - [PushNotificationService](lib/services/push_notification_service.dart) gracefully skips push setup if Firebase is not configured, so the app runs normally without it.
  - To enable background dispatch alerts on Android, add your Firebase project's `google-services.json` to `mobile_app/android/app/`, configure the Google Services Gradle plugin, and set `FCM_ENABLED=true` + `FCM_PROJECT_ID` + `FCM_SERVICE_ACCOUNT_JSON` in `Isochrone/.env`.

---

## 6. Testing & Checks

```bash
cd mobile_app
flutter analyze
flutter test
```

---

## Troubleshooting

- **`Cannot reach backend server`:**
  - Confirm `curl http://localhost:8000/health` returns `200 OK`.
  - On a physical device, verify both phone and PC are on the same network and you passed your PC's LAN IP via `--dart-define=API_BASE_URL=...` (not `localhost` or `10.0.2.2`).
- **`Control Room accounts must sign in from the PC Web Console`:**
  - You attempted mobile login with `KCH-CMD-00` (`ADMIN`). Use a field/patrol badge such as `KCH-FK-01`.
- **Map tiles don't load or routes look empty:**
  - Ensure the device/emulator has internet access for OSM tiles and your GPS fix is inside the Kochi Valhalla graph bounds.
- **FCM initialization warnings in logs:**
  - Expected if `google-services.json` has not been added yet; safe to ignore during local development.
