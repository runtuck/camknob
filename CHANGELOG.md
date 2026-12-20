# Changelog

## 1.0.1

- VoiceOver and other assistive apps now read the title of every switch (Open at login, the preset shortcut, automatic update checks, Hold settings and the camera toggles) and of the Check for Updates button. Decorative icons are hidden from them.
- With no USB webcam plugged in, the panel says so and links to the list of webcams that work. It updates as soon as a camera is plugged in or removed.
- README: the checksum example works for any version.

## 1.0.0

First release.

- Real hardware controls for USB (UVC) webcams from the menu bar: auto exposure and exposure time, gain, low-light frame rate, backlight compensation, white balance in Kelvin, autofocus and focus, zoom, pan and tilt, brightness, contrast, saturation, sharpness and power line frequency. Only the controls your camera reports are shown, with its own ranges.
- Settings are saved per camera and put back on launch, replug, wake, and whenever an app starts the camera. Optional **Hold settings** puts them back if another app changes them.
- Presets per camera, Reset to defaults, and an optional ⌃⌥K shortcut to switch presets.
- Optional live preview; Camera access is asked only when you first open it.
- One-click updates from the panel and Settings, verified against a checksum and the maintainer's signature.
