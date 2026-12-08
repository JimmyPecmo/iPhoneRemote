# Wireless screen mirroring (experimental)

iPhoneRemote 0.3 adds an optional AirPlay video preview to the existing Bluetooth HID control pad. Your phone sends video over local Wi-Fi and receives input over Bluetooth. The phone's own AssistiveTouch pointer is used. No iPhone companion app, cable, macOS Accessibility permission, or screen-recording permission is required by this implementation.

## Receiver setup on the Mac

This experimental build does not bundle the GPLv3 AirPlay receiver or its GStreamer dependencies. Install the upstream UxPlay command-line receiver, version 1.73.7 or newer, using the [upstream macOS instructions](https://github.com/FDH2/UxPlay#building-uxplay-on-macos-intel-x86_64-and-apple-silicon-macs). For example, with Homebrew and Apple's command-line developer tools already installed:

```sh
brew install cmake pkg-config gstreamer libplist openssl@3
git clone --branch v1.73.7 --depth 1 https://github.com/FDH2/UxPlay.git
cd UxPlay
cmake -S . -B build -DCMAKE_INSTALL_PREFIX="$HOME/.local"
cmake --build build -j 4
cmake --install build
```

Review upstream security advisories and use a current patched release. UxPlay remains a separately installed program; iPhoneRemote does not download or install it automatically. Its source and license are available in its upstream repository.

## Connect

1. Join the same trusted Wi-Fi network on both devices.
2. Open iPhoneRemote and pair the keyboard/mouse as usual; enable AssistiveTouch on the iPhone.
3. Click Start Screen Mirroring in iPhoneRemote. If asked, choose your installed UxPlay executable. The app checks common installation paths, including ~/.local/bin.
4. In the iPhone's Control Center, choose Screen Mirroring, then iPhoneRemote Screen, and enter the PIN shown in the Mac app. Allow local network or firewall access if your Mac prompts.
5. When the live preview appears, click it to capture input. Move the pointer using your trackpad, click and type normally. Use your configured exit shortcut (Option-Escape by default) to release the mouse. The Full Screen Control Pad button expands the live preview.
6. Stop Screen Mirroring in Control Center or in the Mac app when done.

The first click activates control instead of clicking the iPhone. Subsequent clicks are relative mouse events at the iPhone's actual pointer location, not absolute touchscreen coordinates. The app cannot guarantee whether the AssistiveTouch pointer is included in AirPlay frames; if absent, visual feedback may be limited.

Video is sent to a local loopback socket and displayed without recording. The receiver starts only on demand, uses a per-session PIN and identity, and terminates when stopped or when the app closes. Audio is disabled in this prototype. A local Wi-Fi connection and compatible AirPlay sender are required. Protected video may be blank.

## Status

This is a prototype. Build success is not a test of actual AirPlay or Bluetooth hardware. Existing keyboard/mouse report formats are unchanged from build 10. The known scrolling issue is not fixed in this release.
