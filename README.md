# LanTalk

Offline, cloud-free one-to-one chat + file sharing between your devices on the **same WiFi**.
Android • Windows • macOS. Messages and media are stored in each device's own internal storage;
old chats sync automatically whenever two devices connect.

- Discovery: UDP broadcast (port 45454) — shows only the devices that are currently online
- Messaging/files: direct HTTP between devices (port 45455)
- Storage: JSON-lines chats + media folder in the app's private storage
- Optional shared PIN (Settings) so only your devices can talk

## Install
Download from the **Releases** page:
- **Android**: `LanTalk-android.apk` → open on phone, allow "install unknown apps".
- **Windows**: `LanTalk-windows.zip` → extract → run `lantalk.exe` → click *Allow* on the firewall prompt (Private network).
- **macOS**: `LanTalk-macos.zip` → unzip → drag `lantalk.app` to Applications → first time: right-click → Open
  (or `xattr -cr /Applications/lantalk.app`) → allow *Local Network* access.

## Notes
- Router must allow device-to-device traffic (turn off "AP/client isolation"; avoid guest WiFi).
- Android: keep the app open to receive; background delivery is not implemented (chats sync when you reopen).

## Build
`flutter pub get && flutter run -d windows` — releases are built by GitHub Actions when you push a tag `v*`.
