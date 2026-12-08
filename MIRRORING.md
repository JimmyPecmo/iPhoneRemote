# Wireless screen mirroring

iPhoneRemote 0.3.1 bundles its AirPlay receiver and required runtime libraries inside the macOS app. No separate receiver installation is intended.

1. Open the complete iPhoneRemote.app from the latest successful GitHub Actions artifact.
2. Pair your iPhone's Bluetooth keyboard/mouse connection as usual.
3. Click **Start Screen Mirroring**.
4. On your iPhone, open Control Center → Screen Mirroring → iPhoneRemote Screen. Enter the PIN displayed in the Mac app.
5. Click the live preview to capture control. Move, click and type using the same Bluetooth control pad. Option–Escape releases input.
6. Stop mirroring using the app's button or your iPhone's Control Center.

Both devices should be on the same trusted Wi-Fi network. macOS may prompt for local-network or firewall permission. No companion iPhone app, wire, macOS Accessibility permission or screen recording permission is required by this design.

The phone's pointer is controlled relatively through HID. Whether AirPlay includes the AssistiveTouch pointer in the stream needs device testing. The first click activates capture rather than clicking the iPhone. Video is received locally and is not recorded. Audio is disabled for this prototype.

## Build and third-party software

GitHub Actions builds the Apple Silicon UxPlay 1.73.7 helper and bundles the selected GStreamer runtime plugins. The helper is a separate process started only when requested, not a system service. UxPlay's source archive and dependency metadata/notices are included under Contents/Resources/AirPlay/Notices. Upstream source and license: https://github.com/FDH2/UxPlay/tree/v1.73.7.

The workflow checks the architecture, relocated dependencies and required GStreamer elements. Actual phone pairing, frame delivery and scrolling require device testing. The existing Bluetooth report format has not changed in this release.
