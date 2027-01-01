#!/bin/bash
# Internal build stages. Run build-local.sh from a checkout on your Mac.
set -euo pipefail
: "${RUNNER_TEMP:?}" "${GITHUB_WORKSPACE:?}"
case "${1:-}" in
runtime)
outer="$RUNNER_TEMP/iPhoneRemote-AppleSilicon.zip"
inner="$RUNNER_TEMP/iPhoneRemote.zip"
if [[ -n "${V11_ARCHIVE:-}" ]]; then
  cp "$V11_ARCHIVE" "$outer"
else
  curl -fLSs --retry 3 'https://github.com/JimmyPecmo/iPhoneRemote/releases/download/v1.1/iPhoneRemote-AppleSilicon.zip' -o "$outer"
fi
(
  cd "$RUNNER_TEMP"
  echo '9bec6332b48da41ec16bf7fd9ad76f7b69924f0c962da06745167915dab8acc0  iPhoneRemote-AppleSilicon.zip' | shasum -a 256 -c -
  unzip -p "$outer" iPhoneRemote.zip > "$inner"
  echo '306610754e095976c0d9f63b776ea38e1622d7562ef6545a7ea82aefe706b20d  iPhoneRemote.zip' | shasum -a 256 -c -
)
ditto -x -k "$inner" "$RUNNER_TEMP/original"
original="$RUNNER_TEMP/original/iPhoneRemote.app"
codesign --verify --deep --strict "$original"
dest=dist/iPhoneRemote.app/Contents
mkdir -p "$dest/Resources"
ditto --norsrc "$original/Contents/Helpers" "$dest/Helpers"
ditto --norsrc "$original/Contents/Resources/AirPlay" "$dest/Resources/AirPlay"
;;
verify)
set -euo pipefail
APP=dist/iPhoneRemote.app
for helper in uxplay gst-plugin-scanner; do
  test -x "$APP/Contents/Helpers/$helper"
  lipo "$APP/Contents/Helpers/$helper" -verify_arch arm64
  codesign --verify --strict "$APP/Contents/Helpers/$helper"
done
for plugin in coreelements app videoparsersbad rtp udp libav playback autodetect audioconvert audioresample volume level osxaudio; do
  test -f "$APP/Contents/Resources/AirPlay/lib/gstreamer-1.0/libgst$plugin.dylib"
done
;;
package)
set -euo pipefail
APP=dist/iPhoneRemote.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -swift-version 5 Sources/*.swift -framework AppKit -framework CoreBluetooth -framework CoreGraphics -framework AVFoundation -framework CoreMedia -framework QuartzCore -o dist/input-tests
dist/input-tests --self-test
mkdir -p dist/AppIcon.iconset
python3 - <<'PY'
import math, struct, zlib
from pathlib import Path
N = 1024
def rounded(x, y, l, t, r, b, rad):
    qx = abs(x-(l+r)/2)-(r-l)/2+rad
    qy = abs(y-(t+b)/2)-(b-t)/2+rad
    return max(0.,min(1.,0.5-(math.hypot(max(qx,0),max(qy,0))+min(max(qx,qy),0)-rad)))
def over(p,c,a):
    if a <= 0: return p
    olda=p[3]/255
    na=a+olda*(1-a)
    return tuple(round((c[i]*a+p[i]*olda*(1-a))/na) for i in range(3))+(round(na*255),)
raw=bytearray()
for y in range(N):
    raw.append(0)
    for x in range(N):
        a=rounded(x,y,52,52,972,972,205)
        v=y/N
        p=(round(29+20*v),round(91+14*v),round(170+50*v),round(a*255))
        # Laptop screen and stand, layered phone on its right.
        shapes=[
            (150,240,710,660,48,(12,32,77)),
            (165,255,695,645,35,(230,245,255)),
            (188,278,672,622,22,(53,131,226)),
            (350,650,495,718,8,(212,234,250)),
            (260,708,585,735,13,(212,234,250)),
            (610,350,854,790,48,(13,35,80)),
            (622,362,842,778,39,(237,247,255)),
            (636,376,828,764,28,(20,64,151)),
            (694,386,770,399,6,(13,35,80)),
            (694,740,770,745,2,(227,245,255)),
        ]
        if a:
            for l,t,r,b,rad,c in shapes:
                if l-1<=x<=r+1 and t-1<=y<=b+1:
                    p=over(p,c,rounded(x,y,l,t,r,b,rad))
            # Bright linking dots and a pointer on the phone.
            for cx,cy,rr in [(380,448,18),(434,448,18),(488,448,18),(542,448,18)]:
                if abs(x-cx)<=rr+1 and abs(y-cy)<=rr+1:
                    p=over(p,(243,251,255),max(0.,min(1.,rr+0.5-math.hypot(x-cx,y-cy))))
            if 686<=x<=778 and 475<=y<=635:
                # Stylized cursor arrow; test against triangle sides.
                if x<=686+(y-475)*0.75 and y<=600-(x-686)*0.35:
                    p=over(p,(245,252,255),1.)
                if 712<=x<=745 and 565<=y<=622 and x>=712+(y-565)*0.27:
                    p=over(p,(245,252,255),1.)
        raw.extend(p)
def chunk(tag,data):
    return struct.pack(">I",len(data))+tag+data+struct.pack(">I",zlib.crc32(tag+data)&0xffffffff)
png=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack(">IIBBBBB",N,N,8,6,0,0,0))+chunk(b'IDAT',zlib.compress(raw,9))+chunk(b'IEND',b'')
Path("dist/master-icon.png").write_bytes(png)
PY
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" dist/master-icon.png --out "dist/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z "$double" "$double" dist/master-icon.png --out "dist/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns dist/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos14.0 Sources/*.swift -framework AppKit -framework CoreBluetooth -framework CoreGraphics -framework AVFoundation -framework CoreMedia -framework QuartzCore -o "$APP/Contents/MacOS/iPhoneRemote"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>iPhoneRemote</string>
<key>CFBundleIdentifier</key><string>com.jimmypecmo.iPhoneRemote</string>
<key>CFBundleName</key><string>iPhoneRemote</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1.1</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleVersion</key><string>6</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSBluetoothAlwaysUsageDescription</key><string>Advertise a Bluetooth keyboard and mouse to your paired iPhone.</string>
<key>NSLocalNetworkUsageDescription</key><string>Receive your iPhone screen over your local Wi-Fi network when you start mirroring.</string>
<key>NSBonjourServices</key><array><string>_airplay._tcp</string><string>_raop._tcp</string></array>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
cp LICENSE THIRD_PARTY.md "$APP/Contents/Resources/"
cp Scripts/Runtime/build.yml Scripts/bundle_airplay.py Scripts/stage.sh "$APP/Contents/Resources/AirPlay/Notices/"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
file "$APP/Contents/MacOS/iPhoneRemote"
ditto -c -k --norsrc --keepParent "$APP" dist/iPhoneRemote-v1.1.1-AppleSilicon.zip
python3 Scripts/check_release.py dist/iPhoneRemote-v1.1.1-AppleSilicon.zip
shasum -a 256 dist/iPhoneRemote-v1.1.1-AppleSilicon.zip
;;
test)
set -euo pipefail
test "$(uname -m)" = arm64
ditto -x -k dist/iPhoneRemote-v1.1.1-AppleSilicon.zip .
codesign --verify --deep --strict iPhoneRemote.app
cd iPhoneRemote.app/Contents
./MacOS/iPhoneRemote --self-test
./Helpers/uxplay -h > "$RUNNER_TEMP/ux-help.txt"
head -n 3 "$RUNNER_TEMP/ux-help.txt"
;;
plugins)
cd iPhoneRemote.app/Contents
export GST_PLUGIN_SYSTEM_PATH_1_0="$PWD/Resources/AirPlay/lib/gstreamer-1.0"
export GST_PLUGIN_PATH_1_0=""
export GST_PLUGIN_SCANNER_1_0="$PWD/Helpers/gst-plugin-scanner"
export GST_REGISTRY_1_0="$RUNNER_TEMP/registry.bin"
python3 - <<'PY'
import ctypes as c, pathlib
lib = next(pathlib.Path('Resources/AirPlay/lib').glob('libgstreamer-1.0*.dylib'))
gst = c.CDLL(str(lib.resolve()))
gst.gst_init(None, None)
gst.gst_version_string.restype = c.c_char_p
version = gst.gst_version_string().decode()
print(version)
if version != "GStreamer 1.26.9": raise SystemExit("Unexpected GStreamer runtime")
print('Runtime libraries',len(list(pathlib.Path('Resources/AirPlay/lib').rglob('*.dylib'))))
gst.gst_element_factory_find.argtypes = [c.c_char_p]
gst.gst_element_factory_find.restype = c.c_void_p
missing = []
for item in ('osxaudiosink','audioconvert','audioresample','volume','level','udpsink','rtph264pay','h264parse','appsrc','avdec_aac'):
    if not gst.gst_element_factory_find(item.encode()):
        missing.append(item)
print('Missing elements', missing)
assert not missing
PY
;;
*) echo "Unknown build stage" >&2; exit 2 ;;
esac
