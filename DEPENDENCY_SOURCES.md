# iPhoneRemote v1.1.1 dependency source references

The local build verifies the [v1.1 download](https://github.com/JimmyPecmo/iPhoneRemote/releases/tag/v1.1) and copies only its helpers and AirPlay resources. See [the packaging steps](Scripts/stage.sh) for the two expected SHA-256 values. The project CC0 dedication excludes upstream code and modifications to upstream projects.

## Receiver

Inside the app, open `Contents/Resources/AirPlay/Notices` for UxPlay 1.73.7 source and its build patch, libplist 2.7.0 and OpenSSL 3.5.9 source archives, and third-party notices. The [archived build workflow](Scripts/Runtime/build.yml) and [relocation script](Scripts/bundle_airplay.py) show how the receiver and libraries were packaged.

## GStreamer

[GStreamer 1.26.9 source](https://github.com/GStreamer/gstreamer/tree/1.26.9) includes the core and plugin modules. [Cerbero 1.26.9](https://github.com/GStreamer/cerbero/tree/1.26.9) contains the SDK recipes and patches. The historical SDK installer URLs may no longer work.

The following recipes are starting points for checking libraries and their upstream sources. A recipe alone does not establish which build options went into a specific distributed binary or provide all corresponding source files.

- [bzip2.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/bzip2.recipe)
- [ffmpeg.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/ffmpeg.recipe)
- [glib.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/glib.recipe)
- [gst-libav-1.0.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/gst-libav-1.0.recipe)
- [gst-plugins-bad-1.0.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/gst-plugins-bad-1.0.recipe)
- [gst-plugins-base-1.0.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/gst-plugins-base-1.0.recipe)
- [gst-plugins-good-1.0.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/gst-plugins-good-1.0.recipe)
- [gstreamer-1.0-osx-framework.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/gstreamer-1.0-osx-framework.recipe)
- [gstreamer-1.0.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/gstreamer-1.0.recipe)
- [libffi.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/libffi.recipe)
- [orc.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/orc.recipe)
- [pcre2.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/pcre2.recipe)
- [zlib.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/zlib.recipe)
- [proxy-libintl.recipe](https://github.com/GStreamer/cerbero/blob/1.26.9/recipes/proxy-libintl.recipe)

## Companion source ZIP

Distribute `iPhoneRemote-v1.1.1-runtime-sources.zip` alongside the app ZIP as a separate release asset. The source ZIP itself is the download. Do not unpack and select just one archive. It includes 12 upstream source archives, Cerbero (including the recipes and patches), the libffi port, origins.json and SHA256SUMS. These are based on the 1.26.9 recipes. The original binary distribution omitted share/versions.txt, so the recipe versions are not an independent byte-for-byte identification of every binary.

To regenerate locally, run from the repository root in a clean directory with no existing `sources` subdirectory or output ZIP. Requires Python 3, Git, curl and zip.

```sh
python3 Scripts/collect_runtime_sources.py &&
(cd sources && zip -0 ../iPhoneRemote-v1.1.1-runtime-sources.zip *)
```

Publish only after successful verification. The collection script checks each release archive against its recipe digest and both Git checkouts against pinned commit IDs. A regenerated ZIP may have a different overall digest due to timestamps or ZIP metadata.
