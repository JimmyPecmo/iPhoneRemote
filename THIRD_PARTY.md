# iPhoneRemote licensing

CC0 1.0 Universal applies to rights the author dedicates in the original iPhoneRemote Swift code, icon, documentation and project scripts. Third-party code, patches to upstream projects, license texts and trademarks are excluded.

## AirPlay receiver

The Swift app starts [UxPlay 1.73.7](https://github.com/FDH2/UxPlay/tree/v1.73.7) as a separate process and receives local RTP video. UxPlay is distributed under GPLv3. Its build files are modified to select the pinned build dependencies. The source archive and UxPlay-cross-build.patch are in Contents/Resources/AirPlay/Notices inside the app, together with the workflow and packaging script.

The helper uses [libplist 2.7.0](https://github.com/libimobiledevice/libplist/tree/2.7.0) and [OpenSSL 3.5.9](https://github.com/openssl/openssl/tree/openssl-3.5.9). Their source archives include their own license texts and notices. The workflow records the static library configuration and linking steps.

## Multimedia runtime

The build selects arm64 libraries and plugins from the [GStreamer 1.26.11 macOS SDK](https://gstreamer.freedesktop.org/data/pkg/macos/1.26.11/), relocates library references and signs the bundled files locally. See GStreamer-licenses in the Notices directory for individual terms, including those for FFmpeg components. [Upstream SDK source package](https://gstreamer.freedesktop.org/data/pkg/src/1.26.11/cerbero-1.26.11.tar.gz), [GStreamer sources](https://gstreamer.freedesktop.org/src/) and [Cerbero build recipes](https://gitlab.freedesktop.org/gstreamer/cerbero/-/tree/1.26.11).

SHA-256 for `cerbero-1.26.11.tar.gz` is `0aaba7b31fc40db84f6a732efabd6084519e4ba9146b940ab7fed6ebc8191c35`.
