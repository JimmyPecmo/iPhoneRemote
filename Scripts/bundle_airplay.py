#!/usr/bin/env python3
"""Stage a relocatable arm64 UxPlay runtime from CI-installed dependencies."""
import os, pathlib, re, shutil, subprocess, sys, json

def run(*args):
    return subprocess.check_output(args, text=True).strip()

prefix = pathlib.Path(run("brew", "--prefix"))
source = pathlib.Path(sys.argv[1]).resolve()
app = pathlib.Path(sys.argv[2]).resolve()
runtime = app / "Contents" / "Resources" / "AirPlay"
lib = runtime / "lib"
plugins = lib / "gstreamer-1.0"
bin_dir = app / "Contents" / "Helpers"
for d in (plugins, bin_dir):
    d.mkdir(parents=True, exist_ok=True)

# Deliberately select plugins for video-only RTP; no external video window.
gst = pathlib.Path(run("brew", "--prefix", "gstreamer")).resolve()
plugin_root = gst / "lib" / "gstreamer-1.0"
required = ["coreelements", "app", "videoparsersbad", "rtp", "udp"]
optional = ["typefindfunctions", "playback", "autodetect", "videoconvertscale",
            "audioconvert", "audioresample", "volume", "libav", "applemedia",
            "osxaudio", "audioparsers", "rtpmanager"]
origins = {}
pending = []
formulae = {"gstreamer", "openssl@3", "libplist"}

def stage(src, dst):
    src = src.resolve()
    if dst in origins:
        if origins[dst] != src:
            raise RuntimeError(f"Library collision: {dst}: {origins[dst]} vs {src}")
        return
    if not src.is_file():
        raise RuntimeError(f"Missing dependency: {src}")
    shutil.copy2(src, dst)
    dst.chmod(dst.stat().st_mode | 0o200)
    origins[dst] = src
    pending.append(dst)
    # Track exact installed formula revisions for license and source metadata.
    try:
        rel = src.relative_to(prefix / "Cellar")
        formulae.add(rel.parts[0])
    except ValueError:
        pass

stage(source, bin_dir / "uxplay")
scanner = next((p for p in gst.rglob("gst-plugin-scanner") if p.is_file()), None)
if scanner is None:
    raise RuntimeError("GStreamer plugin scanner not found")
stage(scanner, bin_dir / "gst-plugin-scanner")
for name in required + optional:
    p = plugin_root / ("libgst" + name + ".dylib")
    if not p.exists():
        if name in required:
            raise RuntimeError(f"Required plugin missing: {p}")
        continue
    stage(p, plugins / p.name)

def dylib_id(p):
    lines = run("otool", "-D", str(p)).splitlines()
    return lines[1].strip() if len(lines) > 1 else None

def rpaths(p):
    out = run("otool", "-l", str(p))
    return re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.*?) \(offset \d+\)", out)

def expand(path, origin):
    return path.replace("@loader_path", str(origin.parent)).replace("@executable_path", str(source.parent))

def resolve(dep, origin):
    if dep.startswith("@rpath/"):
        suffix = dep[len("@rpath/"):]
        candidates = [pathlib.Path(expand(r, origin)) / suffix for r in rpaths(origin) + rpaths(source)]
        candidates += [gst / "lib" / suffix, prefix / "lib" / suffix, origin.parent / suffix]
        for p in candidates:
            if p.is_file():
                return p
        # Homebrew formulas occasionally omit an explicit LC_RPATH.
        matches = list((prefix / "Cellar").glob("*/*/lib/" + suffix))
        if len(matches) == 1:
            return matches[0]
        raise RuntimeError(f"Unresolved {dep} from {origin}")
    return pathlib.Path(expand(dep, origin))

def dependencies(p):
    for line in run("otool", "-L", str(p)).splitlines()[1:]:
        dep = line.strip().split(" (compatibility version", 1)[0]
        if dep:
            yield dep

while pending:
    dst = pending.pop()
    origin = origins[dst]
    ident = dylib_id(origin)
    changes = []
    if ident:
        changes += ["-id", "@loader_path/" + dst.name]
    for dep in dependencies(origin):
        if dep == ident or dep.startswith(("/usr/lib/", "/System/Library/")):
            continue
        resolved = resolve(dep, origin)
        # Canonical real filenames prevent duplicate copies through symlinks.
        target = lib / resolved.resolve().name
        stage(resolved, target)
        relative = os.path.relpath(target, dst.parent)
        changes += ["-change", dep, "@loader_path/" + relative]
    for rp in rpaths(origin):
        # No reference to CI directories should survive.
        if rp.startswith(("/opt/homebrew", "/usr/local", "/Users/")):
            changes += ["-delete_rpath", rp]
    if changes:
        subprocess.check_call(["install_name_tool", *changes, str(dst)])

# Sign the relocated Mach-O files before the parent app is signed.
for dst in origins:
    subprocess.check_call(["codesign", "--force", "--sign", "-", str(dst)])
    if "arm64" not in run("lipo", "-archs", str(dst)).split():
        raise RuntimeError(f"Wrong architecture: {dst}")
    for dep in dependencies(dst):
        if not dep.startswith(("/usr/lib/", "/System/Library/", "@loader_path/")):
            raise RuntimeError(f"Unbundled dependency: {dst}: {dep}")
        if dep.startswith("@loader_path/") and not (dst.parent / dep[len("@loader_path/"):]).exists():
            raise RuntimeError(f"Missing relocated dependency: {dst}: {dep}")

notices = runtime / "Notices"
notices.mkdir(exist_ok=True)
metadata = []
for formula in sorted(formulae):
    data = json.loads(run("brew", "info", "--json=v2", formula))["formulae"][0]
    metadata.append(data)
    root = pathlib.Path(run("brew", "--prefix", formula)).resolve()
    folder = notices / formula.replace("/", "_")
    folder.mkdir(exist_ok=True)
    for p in root.iterdir():
        if p.is_file() and p.name.lower().startswith(("license", "copying", "notice", "copyright", "authors")):
            shutil.copy2(p, folder / p.name)
(notices / "homebrew-formulae.json").write_text(json.dumps(metadata, indent=2))
print("Staged", len(origins), "Mach-O files into", runtime)
