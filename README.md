# KK MK2 Controller

Standalone, zero-dependency macOS Universal (`arm64` + `x86_64`) SwiftUI application for controlling **Native Instruments Komplete Kontrol MK2** keyboards (**S49 / S61 / S88**) over **USB HID** (`IOKit.hid`) and **CoreMIDI**.

## Features

- **USB HID Light Guide Control (`Hardware/KKHIDController.swift`)**
  - Matches NI Vendor ID `0x17CC` and MK2 Product IDs:
    - S49 MK2 (`0x1610`): 49 keys (`C2` / MIDI `36` – `C6` / MIDI `84`)
    - S61 MK2 (`0x1620`): 61 keys (`C2` / MIDI `36` – `C7` / MIDI `96`)
    - S88 MK2 (`0x1630`): 88 keys (`A0` / MIDI `21` – `C8` / MIDI `108`)
  - Sends Light Guide HID output report `0x81` (249-byte payload, `(colorIndex << 2) | brightness` using the NI MK2 palette and 4 brightness levels) throttled to **≤ 60 Hz**.
  - Automatic **Mock HID Mode** fallback with switchable S49/S61/S88 virtual keyboard for full hardware-free testing.
- **Real-Time Safe CoreMIDI Engine (`MIDI/MIDIEngine.swift`)**
  - Auto-connects to the Komplete Kontrol MK2 keybed MIDI port (with manual port selector).
  - Exposes Virtual MIDI Source **`KK MK2 Quantized Out`** for Logic Pro, Ableton Live, Reaper, MainStage, or standalone synths.
  - Lock-protected, zero-allocation active `Note-On → Quantized-Note` mapping and per-output reference counting on the CoreMIDI IO thread so Note-Offs never hang when changing scale, root, or mode mid-note.
  - Passes CC, Pitch Bend, Poly/Channel Aftertouch, Program Change, Sustain (CC64), and SysEx untouched.
- **Scale & Quantize Engine (`Music/ScaleEngine.swift`)**
  - All 12 roots (`C`–`B`) and 14 scales (Major, Natural/Harmonic/Melodic Minor, Dorian, Phrygian, Lydian, Mixolydian, Pentatonic Maj/Min, Blues, Whole Tone, Diminished, Chromatic).
  - Quantize modes: `Off`, `Nearest`, `Snap Up`, `Snap Down`, `Filter Out`.
  - Customizable Light Guide colors and brightness levels for Root, In-Scale, Out-of-Scale, and Pressed keys.
- **MIDI Wait-Mode Tutorial (`Tutorial/SMFParser.swift`, `Tutorial/TutorialEngine.swift`)**
  - Native binary Standard MIDI File parser (SMF Type 0 & Type 1, variable tempo maps, running status, track names).
  - Configurable chord grouping tolerance (default `30 ms`), octave transpose (`-3` to `+3`), track selector, step transport (`Reset` / `Prev` / `Next`), and optional next-step lookahead preview (`Dim Cyan` next step, `Bright Green` current step, `Bright White` matched chord notes, `Bright Red` wrong note feedback).

## Project Structure

```text
.
├── Package.swift
├── Info.plist
├── Entitlements.plist
├── build_universal.sh
├── README.md
└── Sources/KKMK2Controller/
    ├── App/
    │   ├── AppCoordinator.swift
    │   └── KKMK2ControllerApp.swift
    ├── Hardware/
    │   └── KKHIDController.swift
    ├── MIDI/
    │   └── MIDIEngine.swift
    ├── Music/
    │   └── ScaleEngine.swift
    ├── Tutorial/
    │   ├── SMFParser.swift
    │   └── TutorialEngine.swift
    └── UI/
        ├── ContentView.swift
        └── VirtualKeyboardView.swift
```

## Build & Run

Requirements: **macOS 13.0+** with Swift 5.9+ (Xcode Command Line Tools or Xcode).

```bash
chmod +x build_universal.sh
./build_universal.sh
open build/KKMK2Controller.app
```

Or run directly in debug mode via SwiftPM:

```bash
swift run
```

## Stopping `NIHardwareAgent` (USB HID Exclusive Access)

Native Instruments' background daemon `NIHardwareAgent` (installed by Native Access / Komplete Kontrol) often opens the MK2 HID interface exclusively. If the app shows a HID busy/exclusive-access warning or the physical Light Guide LEDs do not update while the keyboard is connected:

1. Temporarily stop `NIHardwareAgent`:
   ```bash
   launchctl bootout "gui/$(id -u)" /Library/LaunchAgents/com.native-instruments.NIHardwareService.plist 2>/dev/null || true
   killall NIHardwareAgent 2>/dev/null || true
   ```
   *(Depending on your NI software version, the LaunchAgent label may be `com.native-instruments.HardwareAgent.plist` under `/Library/LaunchAgents/`.)*
2. Unplug and reconnect the Komplete Kontrol MK2 USB cable (or relaunch `KKMK2Controller.app`).
3. To restore NI's default service later, log out/in or reload the LaunchAgent with `launchctl bootstrap`.

> **Note on macOS Permissions:** The bundle ships with App Sandbox disabled (`com.apple.security.app-sandbox = false`) and `com.apple.security.device.usb = true` in `Entitlements.plist`. If macOS prompts for USB / Input Monitoring access when claiming the HID interface, grant permission in **System Settings → Privacy & Security → Input Monitoring**.
