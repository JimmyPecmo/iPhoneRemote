# iPhoneRemote licensing

CC0 1.0 Universal applies to rights the author dedicates in the original iPhoneRemote Swift code, icon, documentation and project scripts. Third-party code, patches to upstream projects, license texts and trademarks are excluded.

## AirPlay receiver

The Swift app starts [UxPlay 1.73.7](https://github.com/FDH2/UxPlay/tree/v1.73.7) as a separate process and receives local RTP video. UxPlay is distributed under GPLv3. Its build files are modified to select the pinned build dependencies. The source archive and UxPlay-cross-build.patch are in Contents/Resources/AirPlay/Notices inside the app, together with the workflow and packaging script.

The helper uses [libplist 2.7.0](https://github.com/libimobiledevice/libplist/tree/2.7.0) and [OpenSSL 3.5.9](https://github.com/openssl/openssl/tree/openssl-3.5.9). Their source archives include their own license texts and notices. The workflow records the static library configuration and linking steps.

## Multimedia runtime

Version 1.1.1 retains the prebuilt Apple silicon receiver, GStreamer 1.26.9 plugins and related libraries from [iPhoneRemote v1.1](https://github.com/JimmyPecmo/iPhoneRemote/releases/tag/v1.1). The original packaging script and build workflow accompany the dependency notices. The historical installers may no longer be available. See GStreamer-licenses in the Notices directory for the individual terms, including those for FFmpeg components. See [GStreamer sources](https://gstreamer.freedesktop.org/src/) and [Cerbero 1.26.9 recipes](https://gitlab.freedesktop.org/gstreamer/cerbero/-/tree/1.26.9).
