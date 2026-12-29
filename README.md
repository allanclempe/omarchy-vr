# omarchy-vr

Seamless **3-screen curved Passthrough VR desktop** for [Omarchy](https://omarchy.org/) (Hyprland + Quickshell + PipeWire) on **Meta Quest 3**.

> **Powered by [Emersia](https://github.com/nicklin11/emersia) by [@nicklin11](https://github.com/nicklin11).**
> All low-latency Wayland screen capture, encrypted UDP streaming, OpenXR Passthrough cylinder rendering, and AAudio playback come from Emersia. Until our upstream patches land in `nicklin11/emersia`, `./install.sh` builds Emersia from [`allanclempe/emersia`](https://github.com/allanclempe/emersia) (`omarchy-vr` branch), which adds upright cylinder flip (`XR_FB_composition_layer_image_layout`), `PanelActivity` session isolation, `XR_EXT_user_presence` (`HEADSET_WORN`) reporting, and Immersive mode by default.

## What it does

- **Automatic on-head presence (hardware proximity sensor):**
  - **Put the Quest 3 on:** unfolds your existing laptop workspaces onto 3 curved 1080p@60 floating screens over Passthrough, turns off the laptop screen (`eDP-1`), enables the active VR monitor highlight border, inhibits lid-close/idle sleep, and switches desktop audio to the Quest 3.
  - **Take the Quest 3 off:** folds all windows cleanly back into laptop Workspaces 1–5 (preserving Workspaces 6–10 and special workspaces), restores `eDP-1`, disables the border, switches audio back to your MacBook/laptop speakers (or previous output), and stops encoding (0% CPU).
- **Fixed 3-screen workspace layout:**
  - **Left (`VR-LEFT`):** Workspace **4** (`SUPER + 4`, `SUPER + SHIFT + 4`)
  - **Center (`VR-CENTER`):** Workspaces **1, 2, 3** (`SUPER + 1/2/3`, `SUPER + SHIFT + 1/2/3`)
  - **Right (`VR-RIGHT`):** Workspace **5** (`SUPER + 5`, `SUPER + SHIFT + 5`)
  - When VR is off, `SUPER + 1..5` behave identically to stock Omarchy.
- **Dedicated Quest VR audio routing:** creates a temporary 48 kHz stereo PipeWire virtual sink (`Quest 3 VR Audio`) while wearing the headset so your laptop speakers stay silent and Emersia streams clean stereo PCM to the Quest 3 (Mac volume keys control VR volume).
- **Omarchy top bar widget (`allanclempe.quest-vr`) + TUI (`omarchy-vr-tui`):** one-click Connect / Disconnect, live FPS & latency readout, and guided USB or Wi-Fi pairing.

## Quick start

```bash
git clone https://github.com/allanclempe/omarchy-vr.git
cd omarchy-vr
./install.sh
```

`install.sh` will:
1. Clone and build `emersia-daemon` and `emersia` from `allanclempe/emersia` (`omarchy-vr` branch) into `~/.local/bin/`.
2. Install scripts and overlays to `~/.local/share/omarchy-vr/` and symlink `omarchy-vr-ctl` / `omarchy-vr-tui` into `~/.local/bin/`.
3. Install and validate the `allanclempe.quest-vr` Omarchy bar widget and add it to the right side of the bar.
4. Add modular Hyprland monitor rules (`VR-LEFT` at `x=4000` to avoid `eDP-1` overlap) and VR-aware `SUPER+1..5` bindings under `~/.config/hypr/omarchy-vr/`.
5. Enable and start `emersia-daemon.service` and `omarchy-vr-presence.service`.

### Pairing your Quest 3

1. Enable Developer Mode / USB Debugging on your Quest 3.
2. Build `emersia.apk` (`./install.sh --build-apk` or `bin/build-emersia-apk.sh`, or download a prebuilt APK and pass `OMARCHY_VR_APK=/path/to/emersia.apk`).
3. Plug your Quest 3 in over USB-C and run:

```bash
omarchy-vr-ctl pair-usb
```

This sideloads `emersia.apk`, pairs the headset over Ed25519/Noise, saves its Wi-Fi IP for instant wake, and launches Immersive mode. You can unplug USB afterward and stream over 5 GHz Wi-Fi (~6–9 ms capture-to-Quest latency at 60 fps).

## Commands

| Command | Description |
| --- | --- |
| `omarchy-vr-ctl status [--json]` | Show connection, wearing state, FPS, and latency |
| `omarchy-vr-ctl connect` / `disconnect` / `toggle` | Start or stop VR services cleanly |
| `omarchy-vr-ctl pair-usb` | Sideload `emersia.apk` and pair Quest 3 over USB |
| `omarchy-vr-tui` | Interactive `gum` TUI (also opened from the top bar widget) |
| `./tests/test-vr-poc.sh` | Run offline regression tests |
| `./uninstall.sh` | Stop services, restore laptop display & audio, and remove files |

## Architecture

```
Quest 3 (Emersia OpenXR Immersive)
   │  HEADSET_WORN (control 125) + encrypted UDP/47800
   ▼
emersia-daemon.service (Wayland ext-image-copy-capture + PulseAudio/PipeWire @DEFAULT_MONITOR@)
   ▲
omarchy-vr-presence.service (bin/vr-presence-daemon.sh)
   ├── Hyprland headless outputs (VR-LEFT / VR-CENTER / VR-RIGHT) + workspace fold/unfold
   ├── PipeWire virtual stereo sink (Quest 3 VR Audio) on-head / restore speakers off-head
   ├── Quickshell active-monitor highlight border (monitor-border/shell.qml, on-head only)
   └── systemd-inhibit (lid-close / idle / sleep inhibitor, on-head only)
```

## License

`omarchy-vr` is licensed under the [MIT License](LICENSE).
[Emersia](https://github.com/nicklin11/emersia) is © `nicklin11` and licensed under GPL-3.0.
