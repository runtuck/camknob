# Camknob

**Real knobs for your USB webcam.** Too dark, too blue, hunting for focus, or reset every time Zoom opens? macOS has no place to change any of that. Camknob does, from the menu bar: exposure, white balance in Kelvin, focus, zoom, pan and tilt, brightness, contrast and more. It talks to the camera itself, so your settings apply in every app: Zoom, Meet, Teams, FaceTime, OBS, QuickTime.

Free, open source, no account, nothing leaves your Mac.

![Camknob's panel: live preview, the "Video calls" preset, and exposure, white balance and focus controls](docs/screenshot-panel.png)

## Download

Get the latest `Camknob-x.y.z.zip` from [Releases](https://github.com/runtuck/camknob/releases). It is a universal app for Apple silicon and Intel Macs and needs **macOS 14 Sonoma or later**.

To check the download, compare its checksum with the `.sha256` file on the release page:

```sh
shasum -a 256 ~/Downloads/Camknob-1.0.0.zip
```

## Install

1. Unzip it and drag **Camknob.app** into your **Applications** folder.
2. Open it. The first time, macOS says it "can't be verified". That is expected: Camknob is free and is not notarized by Apple. Click **Done**.
3. Open **System Settings > Privacy & Security**, scroll down to the message about Camknob, and click **Open Anyway**. Confirm with your password or Touch ID, then click **Open**.

You only do this once per download. Prefer Terminal? This removes the download quarantine flag instead:

```sh
xattr -dr com.apple.quarantine /Applications/Camknob.app
```

## Using it

Click the aperture icon in the menu bar. There's nothing to set up.

- **Exposure:** turn **Auto exposure** off to set the exposure time yourself, plus gain, low-light frame rate (lets the camera slow down in dim light) and backlight compensation.
- **White balance:** turn **Auto white balance** off and pick a temperature in Kelvin. Lower is warmer, higher is cooler.
- **Focus:** turn **Autofocus** off to stop the camera hunting when you move your hands.
- **Framing:** zoom, pan and tilt, on cameras that have them.
- **Image:** brightness, contrast, saturation, sharpness.
- **Power line:** 50 or 60 Hz to stop flicker under artificial light (60 Hz in North America, 50 Hz in most other places).

Camknob only shows the controls your camera reports, with the camera's own ranges, steps and defaults. The small arrow next to a value puts that control back to the camera's default. The eye button shows a small live preview.

### Your settings stick

Everything you change is saved for that camera (recognized by its USB ids and serial number) and put back:

- when Camknob opens,
- when you plug the camera back in,
- when your Mac wakes,
- and whenever an app starts using the camera (many apps and the camera itself reset some settings when video starts).

Turn on **Hold settings** at the bottom of the panel and Camknob also checks every 2 seconds and puts your settings back if another app changes them.

### Presets

Save the current settings as a preset (the **+** button), say "Video calls" and "Evening lamp", and switch between them from the preset menu. **Reset Camera to Defaults** is there too. Turn on the **⌃⌥K** shortcut in Settings to switch to the next preset from anywhere; the preset's name shows briefly in the menu bar.

### More than one camera

With two or more USB cameras plugged in, pick one from the menu at the top of the panel. Each camera keeps its own settings and presets.

## Which cameras work

Most USB webcams follow the USB Video Class (UVC) standard, which is what Camknob speaks: Logitech, Razer, Elgato, Anker, Insta360, AVerMedia, Microsoft and many no-name cameras. Tested on a Logitech HD Pro Webcam C920. Each camera decides which controls it offers; Camknob shows exactly those.

**Built-in FaceTime cameras and the Studio Display camera can't be adjusted by any app.** They aren't UVC cameras, and macOS doesn't expose their settings. The same goes for iPhone Continuity Camera.

## Permissions

- **Controls: none.** Adjusting the camera works without any permission.
- **Camera: only for the preview.** Camknob asks for Camera access the first time you open the preview, and only then. If you say no, every control still works; the preview just stays dark. You can change it later in **System Settings > Privacy & Security > Camera**. When macOS shows the Camera access prompt, the Camknob panel closes; open it again and the preview starts.

## Settings window

**Settings…** in the panel: open Camknob at login, the ⌃⌥K preset shortcut, your cameras, and updates.

## Updates

Camknob checks GitHub for a newer release once a day. When one is out, the panel shows **Camknob x.y.z is available** with an **Update** button: one click and it installs and reopens. **Check for Updates** is in the panel and in Settings. A background check never opens a window.

Updating downloads the release zip from GitHub and only installs it if it matches the release's SHA-256 checksum **and** that checksum carries the maintainer's Ed25519 signature (the public key is built into Camknob), so a file swapped on GitHub by someone else is refused. It then checks the bundle id, version, hardened runtime and that the new app is signed with the same certificate, swaps it in and reopens. If any check fails nothing is changed. Switch off **Check for updates automatically** in Settings to stop the daily check.

Every release is signed with the same certificate, so macOS keeps Camknob's Camera permission when you update.

## Uninstall

1. Quit Camknob from its panel.
2. If you turned on **Open Camknob at login**, turn it off first (or remove Camknob in **System Settings > General > Login Items**).
3. Drag Camknob.app from Applications to the Trash.
4. Optional: delete its settings and presets:

```sh
rm -r ~/Library/Application\ Support/Camknob
```

Your camera keeps the last settings Camknob sent until it is unplugged or reset. To put it back as it came, click **Reset Camera to Defaults** before you uninstall.

## Privacy

- **The update check is the only network access.** Once a day, starting a few minutes after you first open Camknob (or when you click **Check for Updates**), Camknob asks `api.github.com` for the latest release of `runtuck/camknob`. No cookies, no identifiers, nothing about you, your Mac or your camera is sent beyond the request itself. Updates are only downloaded when you click **Update**.
- No account, no analytics, no telemetry.
- The preview is shown on screen only. Camknob never records, saves or sends video or images.
- Settings and presets are one file, `~/Library/Application Support/Camknob/settings.json`, readable only by you.
- Camknob sends standard UVC control requests to your camera and never opens it for exclusive use, so the camera keeps working in your other apps.
- Built with the hardened runtime. Its only entitlement is Camera, for the preview.

## Limitations

- Built-in FaceTime, Studio Display and Continuity cameras can't be adjusted (see above).
- Some cameras accept a value and then change it themselves, or ignore a control while an auto mode is on. Camknob shows the camera's real value, refreshed every second while the panel is open.
- A few apps set camera controls themselves while they run. Camknob puts your settings back when they start the camera; turn on **Hold settings** if an app keeps changing them.
- With **Hold settings** on, a control the camera keeps refusing is left alone after three tries, until you change it again.
- Camknob must be running for settings to be put back (turn on **Open Camknob at login**).
- No software filters, effects or virtual camera: Camknob only changes what the camera hardware does.

## Build from source

You need Xcode 16 or later (or its Command Line Tools). From the repository root:

```sh
./build.sh                    # build for this Mac: build/Camknob.app
./build.sh test               # run the unit tests
./build.sh check              # list connected UVC cameras and their controls (headless)
./build.sh check --roundtrip  # ... and prove writes work: brightness one step and back
./build.sh release            # universal build: dist/Camknob-<version>.zip, .sha256 and .sig
./build.sh snapshot           # render the real views with demo data to docs/snapshots (offscreen)
```

The app is a small Swift 6 program with no dependencies:

- `Source/UVC.swift`: UVC constants, the configuration-descriptor parser, the control catalog, encoding and clamping
- `Source/Control.swift`: reading and writing controls, the apply order and the Hold check (unit tested against a mock camera in `Tests/main.swift`, with a real C920 descriptor in `Tests/Fixtures.swift`)
- `Source/USB.swift`: IOKit camera discovery, control requests on endpoint 0, plug and unplug, and CoreMediaIO "camera in use"
- `Source/Cameras.swift`: connected cameras, your changes, presets, reapplying and Hold
- `Source/Panel.swift`, `Source/Preview.swift`, `Source/Settings.swift`, `Source/main.swift`: the panel, preview, Settings and the menu bar
- `Source/Store.swift`: the settings file
- `Source/Updater.swift`, `Source/ReleaseCheck.swift`: the update check and in-place update

Releases are built on the maintainer's Mac with `./build.sh release` (signed with a self-signed certificate and the hardened runtime, plus an update signature made by `tools/sign_release.swift`) and uploaded by hand. The GitHub workflow (`.github/workflows/release.yml`) only runs the tests and checks the published zip against its checksum; it never uploads anything.

## License

MIT. See [LICENSE](LICENSE).
