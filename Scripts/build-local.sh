#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-build}
case "$mode" in
  --check|--install-sdk|build) ;;
  *) echo "Usage: bash Scripts/build-local.sh [--check|--install-sdk]"; exit 2 ;;
esac
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  echo "Use a native Apple silicon Terminal on macOS." >&2
  exit 1
fi
if [[ $EUID == 0 ]]; then echo "Run as your regular account."; exit 1; fi
missing=()
for tool in cmake pkg-config autoconf automake glibtoolize; do
  if ! command -v "$tool" >/dev/null; then
    if [[ $tool == glibtoolize ]]; then missing+=(libtool); else missing+=("$tool"); fi
  fi
done
ok=1
if ! xcrun --find swiftc >/dev/null 2>&1 || ! command -v python3 >/dev/null; then
  echo "Install Xcode command line tools and Python 3."; ok=0
fi
if (( ${#missing[@]} )); then
  echo "Missing tools. Homebrew command: brew install ${missing[*]}"; ok=0
fi
gst=/Library/Frameworks/GStreamer.framework
if [[ -d "$gst" ]] && grep -Eq '^Version:[[:space:]]*1\.26\.11[[:space:]]*$' "$gst"/{Libraries,Versions/Current/lib,Versions/1.0/lib}/pkgconfig/gstreamer-1.0.pc 2>/dev/null && [[ -f "$gst/Headers/gstreamer-1.0/gst/gst.h" || -f "$gst/Headers/gst/gst.h" || -f "$gst/Versions/Current/include/gstreamer-1.0/gst/gst.h" ]]; then
  echo 'GStreamer 1.26.11 development files detected.'
else
  echo 'GStreamer 1.26.11 runtime and development SDK not confirmed. See README before installing.'
  ok=0
fi
if [[ $mode == build && -e dist/iPhoneRemote-v1.1.1-AppleSilicon.zip ]]; then echo "Move the existing release ZIP before rebuilding."; exit 1; fi
if [[ $mode != --install-sdk ]]; then
  [[ $ok == 1 ]] || exit 1
  echo 'Prerequisites found.'
  [[ $mode != --check ]] || exit 0
fi
checkout=$PWD
export LOCAL_BUILD=yes
work=$(mktemp -d /private/tmp/iphone-build.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
export RUNNER_TEMP="$work" GITHUB_WORKSPACE="$work/project"
if [[ $mode == --install-sdk ]]; then
  echo 'This will install GStreamer 1.26.11 system-wide and may replace an existing SDK.'
  read -r -p 'Type INSTALL to continue: ' choice
  [[ $choice == INSTALL ]] || exit 1
  bash Scripts/stage.sh download
  exit 0
fi
mkdir -p "$GITHUB_WORKSPACE/.github/workflows"
cp -R Scripts Sources LICENSE THIRD_PARTY.md "$GITHUB_WORKSPACE/"
cp .github/workflows/build.yml "$GITHUB_WORKSPACE/.github/workflows/"
cd "$GITHUB_WORKSPACE"
for stage in libplist openssl receiver verify package test plugins; do
  echo "Running $stage"
  bash Scripts/stage.sh "$stage"
done
zip=dist/iPhoneRemote-v1.1.1-AppleSilicon.zip
python3 - "$zip" <<'PY'
import getpass, pathlib, sys, zipfile
sensitive = [str(pathlib.Path.home()), getpass.getuser()]
with zipfile.ZipFile(sys.argv[1]) as z:
    for name in z.namelist():
        data = z.read(name)
        for s in sensitive:
            if s and any(s.encode(enc) in data for enc in ('utf8','utf-16-le','utf-16-be')):
                sys.exit('Local account or home path match. Archive withheld.')
PY
mkdir -p "$checkout/dist"
if [[ -e "$checkout/$zip" ]]; then echo "Move the existing release ZIP before rebuilding."; exit 1; fi
cp "$zip" "$checkout/dist/"
echo "Built $checkout/$zip"
