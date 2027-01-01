# Wireless screen mirroring

iPhoneRemote bundles its AirPlay receiver and required runtime libraries inside the macOS app. No separate receiver installation is intended.

1. Open the complete iPhoneRemote.app from the [latest release](https://github.com/JimmyPecmo/iPhoneRemote/releases/latest).
2. Pair your iPhone's Bluetooth keyboard/mouse connection as usual.
3. Click **Start Screen Mirroring**.
4. On the iPhone, open Control Center → Screen Mirroring. Choose the receiver shown in the Mac app and enter its displayed password or PIN when prompted. Password mode is the default. Only use password-free mode on a trusted network.
5. Click the live preview to capture control. Move, click and type using the same Bluetooth control pad. Option–Escape releases input.
6. Stop mirroring using the app's button or your iPhone's Control Center.

Both devices should be on the same trusted Wi-Fi network. macOS may prompt for local-network or firewall permission. No companion iPhone app, wire, macOS Accessibility permission or screen recording permission is required by this design.

The phone's pointer is controlled relatively through HID. Whether AirPlay includes the AssistiveTouch pointer in the stream needs device testing. The first click activates capture rather than clicking the iPhone. Video is received locally and is not recorded. Use **Play iPhone audio on Mac** to toggle audio.

## Build and third-party software

GitHub Actions builds the Apple Silicon UxPlay 1.73.7 helper and bundles the selected GStreamer runtime plugins. The helper is a separate process started only when requested, not a system service. UxPlay's source archive and dependency metadata/notices are included under Contents/Resources/AirPlay/Notices. Upstream source and license: https://github.com/FDH2/UxPlay/tree/v1.73.7.

The workflow checks the architecture, relocated dependencies and required GStreamer elements. Actual phone pairing, frame delivery and scrolling require device testing. See [third-party notices](THIRD_PARTY.md).
