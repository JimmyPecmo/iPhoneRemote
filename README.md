# iPhoneRemote

**Control your iPhone from your Mac — no administrator access, no Accessibility permission, and no iPhone app required.**

iPhoneRemote is a lightweight, native macOS app that turns your Mac's keyboard, mouse and trackpad into a wireless controller for your iPhone. With optional AirPlay mirroring, your iPhone appears in a resizable, floating window on your desktop. Click the preview, then type, click and scroll as you normally would.

Everything needed for mirroring is included in the Mac app. There is no companion app to install, no jailbreak, no USB cable, no Homebrew and no command-line setup.

**[Download iPhoneRemote for Apple silicon](https://github.com/JimmyPecmo/iPhoneRemote/releases/latest)**

## Why iPhoneRemote?

- **No administrator privileges:** runs as a regular macOS user. No privileged helper or system extension is required.
- **No macOS Accessibility or Screen Recording permission:** input is captured inside the app's control surface, and the video comes from your iPhone.
- **Nothing to install on your iPhone:** uses Apple's built-in Bluetooth accessory support and AirPlay Screen Mirroring.
- **One app, simple setup:** connect Bluetooth, select the AirPlay receiver and start controlling your phone.
- **Wireless and local:** input travels over Bluetooth; mirrored video travels over your local network. No cloud relay or account is required.

Normal Bluetooth and Local Network permission prompts still apply. iPhoneRemote does not bypass device management, administrator restrictions or operating-system security controls.

## Features

- Keyboard typing, shortcuts, mouse movement, clicks, dragging and scrolling.
- Live iPhone screen in a rounded, floating window with optional always-on-top mode.
- Resizable window, automatic portrait/landscape adjustment and fullscreen mode.
- Click to capture input; the Mac cursor can be hidden while controlling the iPhone.
- Bluetooth-only control when screen mirroring isn't needed.
- Media controls and quick actions, including Home, Spotlight, volume and playback.
- Adjustable mouse sensitivity, scrolling speed, keyboard layout and release shortcut.
- Clipboard-to-keyboard typing with confirmation, for supported plain-text characters.
- Automatic Bluetooth reconnection and optional menu bar controls.

## Requirements

| Device | Requirements |
| --- | --- |
| Mac | Apple silicon (M-series), macOS 14 or later (build target), Bluetooth |
| iPhone | Bluetooth keyboard and pointer support; AssistiveTouch enabled for pointer control |
| Screen mirroring | Mac and iPhone on a local network that allows AirPlay discovery |

The distributed app is native arm64 and does not require Rosetta. Compatibility with every macOS/iOS version and network configuration has not been verified.

## Getting started

### 1. Get the Mac app

Download **[iPhoneRemote](https://github.com/JimmyPecmo/iPhoneRemote/releases/latest)** from GitHub Releases. Choose the packaged Mac app under Assets, rather than the source code archives.

Unzip the download. Older releases contain a second ZIP that you also need to unpack. Keep the entire `iPhoneRemote.app` bundle together and move it to Applications or a user-owned folder.

The app is ad hoc signed and has not been notarized by Apple. macOS may prevent it from opening. Review the [source](Sources) and [build workflow](.github/workflows/build.yml) before deciding whether to run it.

### 2. Connect Bluetooth

1. Open iPhoneRemote on your Mac and select **Connect iPhone**. Allow Bluetooth access if prompted.
2. On your iPhone, open **Settings → Accessibility → Touch → AssistiveTouch** and turn on AssistiveTouch.
3. Under AssistiveTouch, open **Devices → Bluetooth Devices**.
4. Select iPhoneRemote or your Mac's Bluetooth name and complete any pairing prompts.

Your iPhone should now recognize your Mac as a Bluetooth keyboard and mouse. Check the connection indicator in iPhoneRemote.

### 3. Mirror your iPhone (optional)

1. Connect your Mac and iPhone to the same local Wi-Fi network. Connecting the Mac to the iPhone's Personal Hotspot can also work.
2. Allow Local Network access on the Mac if requested.
3. Open Control Center on your iPhone and tap **Screen Mirroring**.
4. Choose the receiver shown in iPhoneRemote (normally **iPhoneRemote Password**) and enter the password or PIN if prompted. Keep password protection enabled on shared networks.

Your iPhone's live screen should appear in the floating window. Bluetooth and AirPlay are independent connections; you can also choose **Control without mirroring** from the three-dot menu.

### 4. Start controlling your iPhone

Click inside the preview to capture your keyboard and mouse. Move the pointer, click, scroll and type to interact with your phone.

| Action | Control |
| --- | --- |
| Release the Mac keyboard and cursor | **Option + Esc** (default) |
| Resize the phone window | Drag the bottom-right handle or window edge |
| Fullscreen | Expand button in the top bar |
| Move the window | Drag its top bar |
| Settings | **Command + ,** |
| Quick actions and clipboard typing | Three-dot menu |
| Stop mirroring | Three-dot menu → Stop mirroring |

The app adjusts the floating window when the incoming video changes between portrait and landscape.

## How it works

iPhoneRemote combines two independent technologies rather than relying on a remote-control agent installed on your phone.

```text
                  Bluetooth Low Energy HID
Mac keyboard/mouse --------------------------> iPhone
                                                  |
Mac floating preview <----------------------------+
                         Local AirPlay video
```

### Bluetooth: sending input

The native Swift/AppKit application uses CoreBluetooth to advertise a Bluetooth Low Energy Human Interface Device (BLE HID). It presents standard keyboard, relative mouse and consumer-control reports. iOS handles these as it would input from a physical Bluetooth accessory.

Because the app receives keyboard and mouse events in its own focused control surface, it does not need system-wide Accessibility or Input Monitoring access to control your iPhone.

### AirPlay: receiving the screen

The app includes [UxPlay](https://github.com/FDH2/UxPlay) and the required [GStreamer](https://gstreamer.freedesktop.org/) runtime. UxPlay advertises a local AirPlay receiver, accepts the iPhone’s mirroring connection and forwards H.264 video over a loopback RTP socket to the Mac app.

Swift reassembles the video and displays it using Apple's AVFoundation/Core Media APIs. There is no Mac screen capture, external video player or internet relay involved. To toggle audio playback, use **Play iPhone audio on Mac** in the mirroring menu.

The Bluetooth mouse sends relative movement, not direct touchscreen coordinates. The visible iPhone pointer comes from iOS AssistiveTouch, and not every touch gesture or iOS shortcut has a Bluetooth equivalent.

## Troubleshooting

- **Bluetooth device missing:** check Bluetooth access on the Mac and look under AssistiveTouch's Bluetooth Devices on the iPhone. The advertised name may be your Mac's name.
- **AirPlay receiver missing:** check Local Network permission and ensure both devices share a network that permits Bonjour/mDNS and device-to-device traffic. Guest networks and client isolation can interfere.
- **Repeated password prompts:** use the password currently displayed by the app. Password authentication is the default; alternate PIN pairing is available in the three-dot menu when mirroring is stopped, but may be less compatible.
- **Lag or choppy video:** network conditions and the iPhone's AirPlay encoder affect latency, resolution and frame rate. Try a stronger local Wi-Fi connection or move the devices closer together.
- **Mouse or scrolling feels different:** adjust sensitivity and scroll speed in Settings. Some apps interpret mouse-wheel input differently from touchscreen gestures.
- **No pointer:** ensure AssistiveTouch is enabled, the Bluetooth mouse is paired and the preview is focused.

## Project structure

- `Sources/main.swift` — native AppKit interface, Bluetooth HID, input handling and preferences.
- `Sources/ScreenMirror.swift` — AirPlay receiver lifecycle, local RTP handling and video display.
- `Scripts/bundle_airplay.py` — bundles the native receiver and runtime dependencies.
- `.github/workflows/build.yml` — GitHub Actions build, tests and Apple silicon app packaging.

The workflow builds and tests the arm64 app on an Apple silicon runner and packages its dependencies into a single app bundle.

## Building and licensing

### Local build on Apple silicon

Run `bash Scripts/build-local.sh --check` to check prerequisites without installing software. Use native Terminal with Xcode command line tools, Python 3, CMake, pkg-config, Autoconf, Automake, GNU Libtool and the GStreamer 1.26.11 runtime and development SDK. These tools are only for building.

If you choose to install the pinned GStreamer packages, `bash Scripts/build-local.sh --install-sdk` prompts for confirmation, downloads and verifies both installers, then requests administrator privileges. This changes the system-wide GStreamer framework and may replace a different version. Skip this step if you want to keep your current SDK.

Once the checks pass, run `bash Scripts/build-local.sh`. The build downloads upstream sources, compiles in a private temporary directory, and tests the packaged app before copying it to `dist/iPhoneRemote-v1.1.1-AppleSilicon.zip`. It checks the extracted ZIP entries for the local account name and home path. Short usernames can cause false matches. Review any match before publishing.

### GitHub Actions

Run **Build iPhoneRemote** from GitHub Actions. For v1.1.1, extract the `unpack-for-release` artifact once and distribute only the enclosed `iPhoneRemote-v1.1.1-AppleSilicon.zip`. The build checks the Swift executable for common local paths and verifies the archive structure. Test Bluetooth input, audio and video on an Apple silicon Mac with an iPhone.

The project's original material is dedicated under [CC0 1.0 Universal](LICENSE) to the extent of the author's rights. Bundled dependencies and upstream patches have [separate terms](THIRD_PARTY.md).

## Feedback

iPhoneRemote is an actively developed project. Bug reports, compatibility details and suggestions are welcome in [GitHub Issues](https://github.com/JimmyPecmo/iPhoneRemote/issues).

When reporting a problem, include your Mac model, macOS version, iOS version and the relevant app build. Do not include your AirPlay password or private pairing data.

---

Not affiliated with or endorsed by Apple. Third-party components are subject to their respective licenses.
