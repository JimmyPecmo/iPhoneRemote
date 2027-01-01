#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  --check|"") ;;
  --archive) [[ $# == 2 && -f "$2" ]] || { echo 'Supply the original outer v1.1 ZIP.'; exit 2; }
    case "$2" in /*) export V11_ARCHIVE="$2";; *) export V11_ARCHIVE="$PWD/$2";; esac ;;
  *) echo "Usage: bash Scripts/build-local.sh [--check | --archive FILE]"; exit 2 ;;
esac
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  echo "Use a native Apple silicon Terminal on macOS." >&2
  exit 1
fi
if [[ $EUID == 0 ]]; then echo 'Run as a regular user.'; exit 1; fi
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
for tool in xcrun python3 codesign ditto curl unzip shasum sips iconutil lipo; do
  command -v "$tool" >/dev/null || { echo "Missing $tool"; exit 1; }
done
xcrun --find swiftc >/dev/null
xcrun --sdk macosx --show-sdk-path
python3 -c 'import ctypes, plistlib, zipfile'
echo 'Apple silicon prerequisites found.'
[[ ${1:-} != --check ]] || exit 0
if [[ -e dist/iPhoneRemote-v1.1.1-AppleSilicon.zip ]]; then echo "Move the existing release ZIP before rebuilding."; exit 1; fi
checkout=$PWD
work=$(mktemp -d /private/tmp/iphone-build.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
export RUNNER_TEMP="$work" GITHUB_WORKSPACE="$work/project"
mkdir -p "$GITHUB_WORKSPACE"
cp -R Scripts Sources LICENSE THIRD_PARTY.md "$GITHUB_WORKSPACE/"
cd "$GITHUB_WORKSPACE"
for stage in runtime verify package test plugins; do
  echo "Running $stage"
  bash Scripts/stage.sh "$stage"
done
zip=dist/iPhoneRemote-v1.1.1-AppleSilicon.zip
python3 - "$zip" <<'PY'
import getpass, pathlib, sys, zipfile
sensitive = [str(pathlib.Path.home()), str(pathlib.Path.cwd().parent)]
if len(getpass.getuser()) >= 5:
    sensitive.append(getpass.getuser())
with zipfile.ZipFile(sys.argv[1]) as z:
    for name in z.namelist():
        if "/AirPlay/" in name or "/Helpers/" in name: continue  # pinned upstream files
        data = z.read(name)
        for s in sensitive:
            if s and any(s.encode(enc) in data for enc in ('utf8','utf-16-le','utf-16-be')):
                sys.exit('Local account or home path match. Archive withheld.')
PY
mkdir -p "$checkout/dist"
if [[ -e "$checkout/$zip" ]]; then echo "Move the existing release ZIP before rebuilding."; exit 1; fi
cp "$zip" "$checkout/dist/"
echo "Built $checkout/$zip"
