# iPhoneRemote licensing

CC0 1.0 Universal applies to rights the author dedicates in the original iPhoneRemote Swift code, icon, documentation and project scripts. Third-party code, patches to upstream projects, license texts and trademarks are excluded.

## AirPlay receiver

The Swift app starts [UxPlay 1.73.7](https://github.com/FDH2/UxPlay/tree/v1.73.7) as a separate process and receives local RTP video. UxPlay is distributed under GPLv3. Its build files are modified for cross-compilation. The source archive and UxPlay-cross-build.patch are in Contents/Resources/AirPlay/Notices inside the app, together with the workflow and packaging script.

The helper uses [libplist 2.7.0](https://github.com/libimobiledevice/libplist/tree/2.7.0) and [OpenSSL 3.5.9](https://github.com/openssl/openssl/tree/openssl-3.5.9). Their source archives include their own license texts and notices. The workflow records the static library configuration and linking steps.

## Multimedia runtime

The build selects arm64 libraries and plugins from the [GStreamer 1.26.9 macOS SDK](https://gstreamer.freedesktop.org/data/pkg/macos/1.26.9/), relocates library references and signs the bundled files locally. See GStreamer-licenses in the Notices directory for individual terms, including those for FFmpeg components. [GStreamer sources](https://gstreamer.freedesktop.org/src/) and [Cerbero build recipes](https://gitlab.freedesktop.org/gstreamer/cerbero/-/tree/1.26.9).
