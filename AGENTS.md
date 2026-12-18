# AGENTS.md

Notes for AI coding agents (and humans) working on Camknob. Start with `README.md` and `docs/spec.md`.

- Stack: Swift 6 + AppKit/SwiftUI, macOS 14+, no Xcode project and no dependencies. `./build.sh` (build), `./build.sh test`, `./build.sh check [--roundtrip]`, `./build.sh release`, `./build.sh snapshot`.
- Keep UVC logic pure and tested: descriptor parsing, the control catalog, encoding and clamping live in `Source/UVC.swift`; reading, writing, apply order and Hold live in `Source/Control.swift`, which talks to any `ControlIO` (the real `UVCDevice` or the test `MockCamera`). Add byte fixtures from real cameras to `Tests/Fixtures.swift`.
- Every value sent to a camera goes through `ControlSession.write` (clamped and snapped to the camera's range, choices checked).
- Never open the USB device or interface for exclusive use: Camknob must never take the camera from other apps.
- The update check in `Source/Updater.swift` is the only network code.
- Camera permission is only for the preview and is only asked when the preview opens. Never add other entitlements.
- No window may open over a full-screen app's Space: see `Source/Windows.swift`.
- Release zips are signed (Ed25519) by `tools/sign_release.swift`; the private key lives at `~/.config/runtuck/camknob-signing.key`. The code-signing identity lives in `~/.config/runtuck/camknob-codesign` (made by `tools/make_codesign_identity.sh`). Never commit either.
- `-D SNAPSHOT` builds render the real views with demo data (`Source/Snapshot.swift`). Never ship them.
- Version lives in `build.sh` (`VERSION`, `BUILD`) and `CHANGELOG.md`.
