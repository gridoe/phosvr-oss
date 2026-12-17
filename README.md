# PhosVR open-source components

PhosVR is a VR video player for Pico headsets. It uses two libraries under the
GNU Lesser General Public License v2.1 or later:

| Library | Version | Licence | In the APK |
|---|---|---|---|
| [FFmpeg](https://ffmpeg.org) | 7.1.1 | LGPL-2.1+ | `libavformat.so`, `libavcodec.so`, `libavutil.so`, `libswresample.so` |
| [GNU FriBidi](https://github.com/fribidi/fribidi) | 1.0.16 | LGPL-2.1+ | `libfribidi.so` |

This repository provides their complete corresponding source code, as the LGPL
requires. It does not contain PhosVR's own source code.

## Contents

- **Source code:** the exact upstream release tarballs PhosVR is built from. Download them
  from the [Releases](../../releases) page and check them against `SHA256SUMS`.
- **`build-deps-android.sh`:** the script that builds these libraries for Android (arm64-v8a,
  API 29, NDK r27c). The FFmpeg configure flags and the FriBidi build options are in it.
- **`licenses/`:** the licence texts.
- **`NOTICES.txt`:** every third-party component in PhosVR and its licence.

## Modifications

The libraries are not modified, with one exception. For FriBidi, the build script deletes
the `version:` and `soversion:` lines from `lib/meson.build`. Android can only load
libraries named `lib*.so`, so a versioned name like `libfribidi.so.0` would not load.

## Replacing the libraries

The libraries ship as separate shared libraries in the PhosVR APK (`lib/arm64-v8a/`). You
may rebuild them, for example with `build-deps-android.sh`, and replace them with your own
compatible versions. The FFmpeg and FriBidi ABI must stay compatible: for FFmpeg that means
the same major versions (libavformat 61, libavcodec 61, libavutil 59, libswresample 5).
