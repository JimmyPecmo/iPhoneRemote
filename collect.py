import concurrent.futures as cf, subprocess, pathlib, hashlib, json
root = pathlib.Path('sources')
root.mkdir()
urls = {
  "gst-plugins-base-1.26.9.tar.xz": [
    "https://gstreamer.freedesktop.org/src/gst-plugins-base/gst-plugins-base-1.26.9.tar.xz",
    "11db4ec9ae5be2194ff8ccf2b5fecdc069252fe4416921b083a921ef71dd000a"
  ],
  "gst-plugins-good-1.26.9.tar.xz": [
    "https://gstreamer.freedesktop.org/src/gst-plugins-good/gst-plugins-good-1.26.9.tar.xz",
    "f38566fb53ae56b7019a039475311756a28eb978a781154d67813dcb551ff5fe"
  ],
  "gst-plugins-bad-1.26.9.tar.xz": [
    "https://gstreamer.freedesktop.org/src/gst-plugins-bad/gst-plugins-bad-1.26.9.tar.xz",
    "a96bfb68c53a7c9ab1ae279eac7c101f4204fb5c0e4729683b2be64261707446"
  ],
  "gst-libav-1.26.9.tar.xz": [
    "https://gstreamer.freedesktop.org/src/gst-libav/gst-libav-1.26.9.tar.xz",
    "08a8e944fc61ef26df515784a089c8ac41765304a5d55b98199835b28a98dbdf"
  ],
  "gstreamer-1.26.9.tar.xz": [
    "https://gstreamer.freedesktop.org/src/gstreamer/gstreamer-1.26.9.tar.xz",
    "8ee8772e468102ebe86d414d8c4c7440dd91d9f3e9396952ff23aecde80670c8"
  ],
  "glib-2.80.5.tar.xz": [
    "https://download.gnome.org/sources/glib/2.80/glib-2.80.5.tar.xz",
    "9f23a9de803c695bbfde7e37d6626b18b9a83869689dd79019bf3ae66c3e6771"
  ],
  "orc-0.4.41.tar.xz": [
    "https://gstreamer.freedesktop.org/src/orc/orc-0.4.41.tar.xz",
    "cb1bfd4f655289cd39bc04642d597be9de5427623f0861c1fc19c08d98467fa2"
  ],
  "bzip2-1.0.8.tar.gz": [
    "https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz",
    "ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269"
  ],
  "zlib-1.3.1.tar.gz": [
    "https://zlib.net/fossils/zlib-1.3.1.tar.gz",
    "9a93b2b7dfdac77ceba5a558a580e74667dd6fede4585b91eefb60f03b72df23"
  ],
  "proxy-libintl-0.4.tar.gz": [
    "https://github.com/frida/proxy-libintl/archive/refs/tags/0.4.tar.gz",
    "13ef3eea0a3bc0df55293be368dfbcff5a8dd5f4759280f28e030d1494a5dffb"
  ],
  "pcre2-10.42.tar.bz2": [
    "https://github.com/PhilipHazel/pcre2/releases/download/pcre2-10.42/pcre2-10.42.tar.bz2",
    "8d36cd8cb6ea2a4c2bb358ff6411b0c788633a2a45dabbf1aeb4b701d1b5e840"
  ],
  "ffmpeg-7.1.tar.xz": [
    "https://ffmpeg.org/releases/ffmpeg-7.1.tar.xz",
    "40973d44970dbc83ef302b0609f2e74982be2d85916dd2ee7472d30678a7abe6"
  ]
}
def run(*cmd):
    subprocess.run(cmd, check=True, timeout=110)
def fetch(name):
    url, digest = urls[name]
    path = root/name
    candidates=[url]
    if name=='zlib-1.3.1.tar.gz':
        candidates += ['https://gstreamer.freedesktop.org/src/mirror/'+name, 'https://github.com/madler/zlib/releases/download/v1.3.1/'+name, 'https://distfiles.macports.org/zlib/'+name,'https://sources.buildroot.net/zlib/'+name,'https://www.zlib.net/fossils/'+name]
    for candidate in candidates:
        try:
            run('curl','-fsSL','--max-time','25',candidate,'-o',str(path))
        except subprocess.SubprocessError:
            continue
        if hashlib.sha256(path.read_bytes()).hexdigest() == digest:
            urls[name][0] = candidate
            print('SELECTED', candidate)
            return
    raise ValueError('No matching archive')
def repo(name,url,ref):
    run('git','clone','-q','--depth','1','--branch',ref,url,name)
    if name == 'cerbero' and subprocess.check_output(['git','-C',name,'rev-parse','HEAD']).strip() != b'c8981c6e66a7c877a9a9a9cdc7a14668296f3f64':
        raise ValueError('Unexpected Cerbero commit')
    if name == 'libffi' and subprocess.check_output(['git','-C',name,'rev-parse','HEAD']).strip() != b'258a091198308063770643cf74a0deb6e121196c':
        raise ValueError('Unexpected libffi commit')
    run('git','-C',name,'archive','--format=tar.gz','--prefix='+name+'-'+ref+'/', '-o',str((root/(name+'-'+ref+'.tar.gz')).resolve()),'HEAD')
    print('COMMIT', name, subprocess.check_output(['git','-C',name,'rev-parse','HEAD']).decode().strip())
repos={'cerbero':('https://github.com/GStreamer/cerbero.git','1.26.9'),'libffi':('https://gitlab.freedesktop.org/gstreamer/meson-ports/libffi.git','meson-3.2.9999.3')}
with cf.ThreadPoolExecutor(5) as pool:
    jobs={n: pool.submit(fetch,n) for n in urls}
    jobs.update({n:pool.submit(repo,n,*v) for n,v in repos.items()})
    for n,j in jobs.items():
        print('CHECK',n,j.exception() or 'OK')
    if any(j.exception() for j in jobs.values()): raise SystemExit(1)
(root/'origins.json').write_text(json.dumps([urls,repos],indent=2))
(root/'README.txt').write_text("""iPhoneRemote 1.1.1 - companion source for the v1.1 GStreamer 1.26.9 runtime.
The source archives follow the versioned Cerbero 1.26.9 recipes for the packaged libraries. Unpack the Cerbero archive for upstream build instructions, platform settings, component recipes and patches. See origins.json for source locations. Individual upstream licenses apply.
In iPhoneRemote.app/Contents/Resources/AirPlay/Notices see the additional UxPlay, OpenSSL and libplist sources, UxPlay patch, build.yml, bundle_airplay.py and license notices. The iPhoneRemote repository contains the Swift app and packaging scripts.
""")
(root/'SHA256SUMS').write_text(''.join(hashlib.sha256(p.read_bytes()).hexdigest()+'  '+p.name+'\n' for p in sorted(root.iterdir())))
