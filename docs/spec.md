# Camknob spec (v1.0)

**One line:** real hardware knobs for your USB webcam, from the menu bar. Camknob talks to the camera itself
(UVC control requests on endpoint 0), so the changes apply in every app: Zoom, Meet, FaceTime, OBS, QuickTime.

Free, open source (MIT), bundle id `io.github.runtuck.camknob`, accent `#E8A33D`, macOS 14 or later,
Apple silicon and Intel. Original code: no code copied from CameraController or any GPL project.

## Who it's for

People on video calls with a USB webcam (Logitech C920/C922/Brio, Razer Kiyo, Elgato Facecam, Anker,
Insta360 Link and many more) whose picture is too dark, too blue, hunting for focus, or reset by every app.
macOS has no built-in place to change these settings.

## Controls

Shown only if the camera reports them (UVC Camera Terminal and Processing Unit `bmControls` in the
configuration descriptor, then `GET_INFO` says it can be read and set). Every range is the camera's own
`GET_MIN` / `GET_MAX` / `GET_RES` / `GET_DEF`. Values are clamped and snapped to the step before sending.

| Group | Control | UVC |
|---|---|---|
| Exposure | Auto exposure (on/off) | CT_AE_MODE (manual 1, auto: the best mode `GET_RES` allows, 8 then 2 then 4) |
| | Exposure time | CT_EXPOSURE_TIME_ABSOLUTE (only while auto is off) |
| | Low-light frame rate (camera may lower fps to brighten) | CT_AE_PRIORITY |
| | Gain | PU_GAIN |
| | Backlight compensation | PU_BACKLIGHT_COMPENSATION |
| White balance | Auto (on/off) | PU_WHITE_BALANCE_TEMPERATURE_AUTO |
| | Temperature, in Kelvin | PU_WHITE_BALANCE_TEMPERATURE (only while auto is off) |
| Focus | Auto (on/off) | CT_FOCUS_AUTO |
| | Focus | CT_FOCUS_ABSOLUTE (only while auto is off) |
| Framing | Zoom | CT_ZOOM_ABSOLUTE |
| | Pan, Tilt | CT_PANTILT_ABSOLUTE (one 8-byte control, written together) |
| Image | Brightness, Contrast, Saturation, Sharpness | PU_* |
| Power line | Off / 50 Hz / 60 Hz / Auto (what the camera allows) | PU_POWER_LINE_FREQUENCY |

Built-in FaceTime cameras and the Studio Display camera are not UVC devices and can't be adjusted by any app.

## Saving and reapplying

- Settings are per camera, keyed by `VID:PID:serial` (fallback `VID:PID:loc-<locationID>` when the camera has
  no serial number), stored as JSON in `~/Library/Application Support/Camknob/settings.json` (0600).
- Only controls you changed are saved; the rest stay as the camera had them.
- Saved settings are applied on launch, when the camera is plugged in again, after the Mac wakes, and when
  another app starts using the camera (apps and the driver often reset controls when streaming starts;
  Camknob reapplies twice, shortly after the stream starts).
- Apply order: auto modes first, then manual values only where their auto mode is off, pan and tilt together.
- **Hold settings** (optional, per camera, off by default): every 2 seconds while the camera is connected,
  reads the saved controls and puts back any that something else changed.

## Presets

- Per camera: save the current settings as a named preset, apply, rename, delete.
- Reset to defaults: writes every control's `GET_DEF` and clears the saved values.
- Optional global shortcut (off by default), ⌃⌥K: cycles the current camera's presets. Feedback is the preset
  name shown briefly in the menu bar, never a window.

## Preview

- A small live preview (AVFoundation) in the panel, off until you open it.
- Camera permission is asked only when the preview is first opened, with a one-line reason.
  Every control works without the permission.
- The preview stops when the panel closes.

## App

- Menu bar only (no Dock icon). Clicking the icon opens the panel: camera picker (when more than one),
  preview, presets, controls, Hold settings, Settings, Quit.
- Settings window: launch at login (SMAppService), update checks (daily auto-check on by default,
  Check for Updates button), shortcut toggle, about.
- First run: a welcome window with zero setup, shown on a desktop Space (waits if a full-screen app is in front).
- Empty state when no USB camera: "Plug in a USB webcam. Built-in FaceTime and Studio Display cameras can't
  be adjusted by any app."
- No window, popup or overlay ever opens over a full-screen app's Space. Background update checks never open a
  window; an available update shows in the panel and the Settings window.

## Updates

Same model as Keepfront and MenuStack: GitHub Releases API for `runtuck/camknob`, Check for Updates in the panel
and Settings, daily automatic check (can be turned off), one-click update and relaunch. The update must match
its SHA-256, that hash must carry the maintainer's Ed25519 signature, and the new app must have the same bundle
id, the expected version, the hardened runtime and the same code-signing certificate as the running copy.

## Signing

Self-signed code-signing certificate "runtuck Camknob" (kept in `~/.config/runtuck/camknob-codesign`, never in
the repo), so macOS keeps the Camera permission across updates. Hardened runtime with only the
`com.apple.security.device.camera` entitlement. No admin password is needed to create or use it.

## Privacy

No accounts, no analytics. The only network request is the update check (and the update download).
Settings never leave the Mac.

## Non-goals

Built-in cameras, a virtual camera, software filters or effects, per-app rules, any network use other than
the update check.
