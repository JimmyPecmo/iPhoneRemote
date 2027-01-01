"""Validate the packaged app without executing the cross-compiled binaries."""
import os
import plistlib
import sys
import zipfile

root = "iPhoneRemote.app/Contents/"
notices = root + "Resources/AirPlay/Notices/"
required = {root + name for name in (
    "Info.plist", "MacOS/iPhoneRemote", "Helpers/uxplay", "Helpers/gst-plugin-scanner",
    "Resources/LICENSE", "Resources/THIRD_PARTY.md", "Resources/AppIcon.icns")}
required.update(notices + name for name in (
    "UxPlay-1.73.7-source.tar.gz", "UxPlay-cross-build.patch",
    "libplist-2.7.0-source.tar.gz", "openssl-3.5.9-source.tar.gz",
    "GStreamer.txt", "build.yml", "bundle_airplay.py"))

with zipfile.ZipFile(sys.argv[1]) as archive:
    names = archive.namelist()
    if len(names) != len(set(names)) or required.difference(names):
        sys.exit("Missing or duplicate release files")
    if not any(n.startswith(notices + "GStreamer-licenses/") and not n.endswith("/") for n in names):
        sys.exit("Missing GStreamer licenses")
    for entry in archive.infolist():
        name = entry.filename
        if not name.startswith("iPhoneRemote.app/") or ".." in name.split("/") or any(
                p.startswith(("._", ".DS_Store")) for p in name.split("/")):
            sys.exit("Unexpected archive entry")
        if name in required and not entry.file_size:
            sys.exit("Empty release file")
        if name.startswith((root+"MacOS/", root+"Helpers/")) and not entry.is_dir():
            if not (entry.external_attr >> 16 & 0o111):
                sys.exit("Missing executable permission")
        if name.startswith(root+"MacOS/") and not entry.is_dir():
            data = archive.read(name)
            for path in ("/Users/", "/home/", "/var/folders/", os.getcwd()):
                if any(path.encode(enc) in data for enc in ("utf8", "utf-16-le", "utf-16-be")):
                    sys.exit("Build path in Swift executable")
    info = plistlib.loads(archive.read(root + "Info.plist"))
    if info["CFBundleShortVersionString"] != "1.1.1" or info["CFBundleVersion"] != "6":
        sys.exit("Unexpected release version")
    if archive.testzip() is not None:
        sys.exit("ZIP integrity failure")
    print("Archive checks passed. Bundled libraries:", sum(n.endswith(".dylib") for n in names))
