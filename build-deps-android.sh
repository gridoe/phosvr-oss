#!/usr/bin/env bash
# PhosVR: cross-compile static arm64-v8a (API 29) native deps with the Linux Android NDK r27c.
#
#   mbedTLS -> nghttp2 -> libcurl (mbedTLS + HTTP/2 + NDK zlib)
#   FFmpeg  (lean: demux + audio/subtitle decoders + parsers, NO network: curl does all I/O)
#   freetype -> fribidi -> harfbuzz -> libass (NO fontconfig)
#
# Licensing: FFmpeg (LGPL-2.1+) and fribidi (LGPL-2.1+) are built as SHARED libraries so they
# are replaceable inside the APK (LGPL section 6). Everything else is permissive and static.
#
# Run from Windows:   wsl -d Ubuntu -- bash scripts/build-deps-android.sh
# or inside WSL:      bash scripts/build-deps-android.sh [--clean] [--only <pkg>...]
#
# Output: third_party/prebuilt/arm64-v8a/{include,lib,licenses,BUILDINFO.txt}
# Build trees live on the Linux filesystem (fast) under $PHOSVR_DEPS_CACHE.
#
# Host requirements (Ubuntu): build-essential curl unzip xz-utils pkg-config cmake ninja-build
#   meson autoconf automake libtool autopoint gperf python3 nasm file
set -euo pipefail

# ---------------------------------------------------------------- configuration
NDK_VERSION_NAME="r27c"                    # == Android SDK ndk;27.2.12479018
API=29
ABI=arm64-v8a
TRIPLE=aarch64-linux-android

MBEDTLS_VER=3.6.2
NGHTTP2_VER=1.64.0
CURL_VER=8.11.1
FFMPEG_VER=7.1.1
FREETYPE_VER=2.13.3
FRIBIDI_VER=1.0.16
HARFBUZZ_VER=10.1.0
LIBASS_VER=0.17.3

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$REPO_ROOT/third_party/prebuilt/$ABI"

CACHE="${PHOSVR_DEPS_CACHE:-$HOME/.cache/phosvr-deps}"
NDK_CACHE="${PHOSVR_NDK_CACHE:-$HOME/.cache/phosvr-ndk}"
SRC="$CACHE/src"
BUILD="$CACHE/build-$ABI"
PREFIX="$CACHE/prefix-$ABI"
HOSTTOOLS="$CACHE/host"
JOBS="${JOBS:-$(nproc)}"

CLEAN=0
ONLY=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --clean) CLEAN=1 ;;
    --only) shift; ONLY+=("$1") ;;
    *) echo "unknown arg: $1" >&2; exit 2 ;;
  esac
  shift
done

log() { printf '\n\033[1;36m==> %s\033[0m\n' "$*" >&2; }   # stderr: never pollute $(...) captures
export LC_ALL=C   # deterministic sort/comm
want() { [[ ${#ONLY[@]} -eq 0 ]] && return 0; local p; for p in "${ONLY[@]}"; do [[ "$p" == "$1" ]] && return 0; done; return 1; }

if [[ $CLEAN -eq 1 ]]; then rm -rf "$BUILD" "$PREFIX"; fi
mkdir -p "$SRC" "$BUILD" "$PREFIX/include" "$PREFIX/lib" "$NDK_CACHE"

# ---------------------------------------------------------------- NDK
NDK="${ANDROID_NDK_LINUX:-$NDK_CACHE/android-ndk-$NDK_VERSION_NAME}"
if [[ ! -x "$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/clang" ]]; then
  log "Downloading Linux NDK $NDK_VERSION_NAME"
  tmpzip="$NDK_CACHE/ndk.zip.part"
  curl -fL --retry 3 -o "$tmpzip" "https://dl.google.com/android/repository/android-ndk-${NDK_VERSION_NAME}-linux.zip"
  rm -rf "$NDK"
  (cd "$NDK_CACHE" && unzip -q "$tmpzip") && rm -f "$tmpzip"
fi
grep -q 'Pkg.Revision = 27\.2\.' "$NDK/source.properties" || { echo "unexpected NDK at $NDK" >&2; exit 1; }

TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64"
export CC="$TC/bin/${TRIPLE}${API}-clang"
export CXX="$TC/bin/${TRIPLE}${API}-clang++"
export AR="$TC/bin/llvm-ar"
export NM="$TC/bin/llvm-nm"
export RANLIB="$TC/bin/llvm-ranlib"
export STRIP="$TC/bin/llvm-strip"
export LD="$TC/bin/ld.lld"
SYSROOT="$TC/sysroot"
COMMON_FLAGS="-O2 -fPIC -ffunction-sections -fdata-sections -DNDEBUG"
export CFLAGS="$COMMON_FLAGS -I$PREFIX/include"
export CXXFLAGS="$COMMON_FLAGS -I$PREFIX/include"
export CPPFLAGS="-I$PREFIX/include"
export LDFLAGS="-L$PREFIX/lib"
# Only ever see our own .pc files, never the host's.
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig"
export PKG_CONFIG_PATH=""
export PKG_CONFIG_SYSROOT_DIR=""

CMAKE_ANDROID=(
  -G Ninja
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake"
  -DANDROID_ABI=$ABI -DANDROID_PLATFORM=android-$API -DANDROID_STL=c++_static
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_PREFIX_PATH="$PREFIX"
  -DCMAKE_FIND_ROOT_PATH="$PREFIX"
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
  -DBUILD_SHARED_LIBS=OFF
  -DCMAKE_C_FLAGS="-ffunction-sections -fdata-sections"
  -DCMAKE_CXX_FLAGS="-ffunction-sections -fdata-sections"
)

MESON_CROSS="$BUILD/meson-android-$ABI.ini"
cat > "$MESON_CROSS" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$AR'
strip = '$STRIP'
pkg-config = 'pkg-config'

[properties]
pkg_config_libdir = '$PREFIX/lib/pkgconfig'
needs_exe_wrapper = true

[built-in options]
c_args = ['-fPIC', '-ffunction-sections', '-fdata-sections', '-I$PREFIX/include']
cpp_args = ['-fPIC', '-ffunction-sections', '-fdata-sections', '-I$PREFIX/include']
c_link_args = ['-L$PREFIX/lib']
cpp_link_args = ['-L$PREFIX/lib']

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'armv8-a'
endian = 'little'
EOF
MESON_ANDROID=(--cross-file "$MESON_CROSS" --prefix "$PREFIX" --libdir lib
  --buildtype release -Ddefault_library=static -Db_staticpic=true -Dwrap_mode=nodownload)

# ---------------------------------------------------------------- sources
fetch() { # name url  -> extracts into $SRC/name (idempotent, verifies archive integrity)
  local name="$1" url="$2" file="$SRC/$(basename "$2")"
  if [[ -f "$SRC/$name/.phosvr-extracted" ]]; then return 0; fi
  if [[ ! -f "$file" ]]; then
    log "Downloading $name"
    curl -fL --retry 3 -o "$file.part" "$url"
    mv "$file.part" "$file"
  fi
  tar -tf "$file" >/dev/null || { echo "corrupt archive $file" >&2; rm -f "$file"; exit 1; }
  rm -rf "$SRC/$name" "$SRC/$name.tmp"; mkdir -p "$SRC/$name.tmp"
  tar -xf "$file" -C "$SRC/$name.tmp" --strip-components=1
  mv "$SRC/$name.tmp" "$SRC/$name"
  touch "$SRC/$name/.phosvr-extracted"
}

fetch mbedtls  "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBEDTLS_VER/mbedtls-$MBEDTLS_VER.tar.bz2"
fetch nghttp2  "https://github.com/nghttp2/nghttp2/releases/download/v$NGHTTP2_VER/nghttp2-$NGHTTP2_VER.tar.xz"
fetch curl     "https://curl.se/download/curl-$CURL_VER.tar.xz"
fetch ffmpeg   "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VER.tar.xz"
fetch freetype "https://download.savannah.gnu.org/releases/freetype/freetype-$FREETYPE_VER.tar.xz"
fetch fribidi  "https://github.com/fribidi/fribidi/releases/download/v$FRIBIDI_VER/fribidi-$FRIBIDI_VER.tar.xz"
fetch harfbuzz "https://github.com/harfbuzz/harfbuzz/releases/download/$HARFBUZZ_VER/harfbuzz-$HARFBUZZ_VER.tar.xz"
fetch libass   "https://github.com/libass/libass/releases/download/$LIBASS_VER/libass-$LIBASS_VER.tar.xz"

# ---------------------------------------------------------------- mbedTLS
if want mbedtls; then
  log "mbedTLS $MBEDTLS_VER"
  # Thread-safe PSA/RNG: curl (multi thread) and FFmpeg tls may run concurrently.
  (cd "$SRC/mbedtls" && python3 scripts/config.py set MBEDTLS_THREADING_C \
                     && python3 scripts/config.py set MBEDTLS_THREADING_PTHREAD)
  rm -rf "$BUILD/mbedtls"
  cmake -S "$SRC/mbedtls" -B "$BUILD/mbedtls" "${CMAKE_ANDROID[@]}" \
    -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF -DUSE_SHARED_MBEDTLS_LIBRARY=OFF \
    -DUSE_STATIC_MBEDTLS_LIBRARY=ON -DMBEDTLS_FATAL_WARNINGS=OFF -DGEN_FILES=OFF
  cmake --build "$BUILD/mbedtls" -j"$JOBS"
  cmake --install "$BUILD/mbedtls"
fi

# ---------------------------------------------------------------- nghttp2
if want nghttp2; then
  log "nghttp2 $NGHTTP2_VER"
  rm -rf "$BUILD/nghttp2"
  cmake -S "$SRC/nghttp2" -B "$BUILD/nghttp2" "${CMAKE_ANDROID[@]}" \
    -DENABLE_LIB_ONLY=ON -DBUILD_STATIC_LIBS=ON -DENABLE_DOC=OFF -DBUILD_TESTING=OFF \
    -DENABLE_FAILMALLOC=OFF -DWITH_LIBXML2=OFF -DWITH_JEMALLOC=OFF
  cmake --build "$BUILD/nghttp2" -j"$JOBS"
  cmake --install "$BUILD/nghttp2"
fi

# ---------------------------------------------------------------- libcurl
if want curl; then
  log "libcurl $CURL_VER"
  rm -rf "$BUILD/curl"
  cmake -S "$SRC/curl" -B "$BUILD/curl" "${CMAKE_ANDROID[@]}" \
    -DBUILD_CURL_EXE=OFF -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON -DBUILD_TESTING=OFF \
    -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF -DENABLE_CURL_MANUAL=OFF -DCURL_DISABLE_INSTALL=OFF \
    -DCURL_USE_MBEDTLS=ON -DCURL_USE_OPENSSL=OFF \
    -DMBEDTLS_INCLUDE_DIRS="$PREFIX/include" \
    -DMBEDTLS_LIBRARY="$PREFIX/lib/libmbedtls.a" \
    -DMBEDX509_LIBRARY="$PREFIX/lib/libmbedx509.a" \
    -DMBEDCRYPTO_LIBRARY="$PREFIX/lib/libmbedcrypto.a" \
    -DUSE_NGHTTP2=ON -DNGHTTP2_INCLUDE_DIR="$PREFIX/include" -DNGHTTP2_LIBRARY="$PREFIX/lib/libnghttp2.a" \
    -DUSE_NGHTTP3=OFF -DUSE_NGTCP2=OFF -DUSE_QUICHE=OFF -DUSE_MSH3=OFF -DUSE_LIBIDN2=OFF -DUSE_LIBRTMP=OFF \
    -DCURL_ZLIB=ON -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF -DCURL_USE_LIBPSL=OFF \
    -DCURL_USE_LIBSSH2=OFF -DCURL_USE_LIBSSH=OFF -DCURL_USE_GSSAPI=OFF -DCURL_USE_GSASL=OFF \
    -DENABLE_THREADED_RESOLVER=ON -DENABLE_ARES=OFF -DENABLE_IPV6=ON -DENABLE_UNIX_SOCKETS=ON \
    -DCURL_DISABLE_FTP=ON -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON -DCURL_DISABLE_SMTP=ON \
    -DCURL_DISABLE_POP3=ON -DCURL_DISABLE_IMAP=ON -DCURL_DISABLE_TELNET=ON -DCURL_DISABLE_TFTP=ON \
    -DCURL_DISABLE_DICT=ON -DCURL_DISABLE_GOPHER=ON -DCURL_DISABLE_MQTT=ON -DCURL_DISABLE_RTSP=ON \
    -DCURL_DISABLE_SMB=ON -DCURL_DISABLE_WEBSOCKETS=ON -DCURL_DISABLE_FILE=OFF -DCURL_DISABLE_IPFS=ON \
    -DCURL_DISABLE_NTLM=ON -DCURL_DISABLE_KERBEROS_AUTH=ON -DCURL_DISABLE_NEGOTIATE_AUTH=ON \
    -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=/system/etc/security/cacerts -DCURL_CA_FALLBACK=OFF
  cmake --build "$BUILD/curl" -j"$JOBS"
  cmake --install "$BUILD/curl"
fi

# ---------------------------------------------------------------- FFmpeg
if want ffmpeg; then
  log "FFmpeg $FFMPEG_VER (Operation Light: curated real-world audio/subtitle decoders + demuxers + parsers)"
  DECODERS="aac,aac_latm,ac3,eac3,dca,truehd,mlp,opus,vorbis,mp3,mp3float,mp2,mp2float,mp1,\
flac,alac,wmav1,wmav2,wmapro,amrnb,amrwb,\
pcm_s16le,pcm_s16be,pcm_s24le,pcm_s24be,pcm_s32le,pcm_s32be,pcm_f32le,pcm_f32be,pcm_u8,pcm_alaw,pcm_mulaw,\
adpcm_ms,adpcm_ima_wav,adpcm_swf,adpcm_ima_qt,\
ass,ssa,srt,subrip,webvtt,movtext,text,microdvd,sami,realtext"
  PARSERS="h264,hevc,vp8,vp9,av1,mpeg4video,mjpeg,aac,aac_latm,ac3,dca,mlp,mpegaudio,opus,vorbis,flac"
  DEMUXERS="mov,matroska,mpegts,hls,flv,avi,ogg,asf,mpegps,mp3,flac,aac,ac3,eac3,dts,truehd,mlp,wav,srt,webvtt,ass,concat"
  # No network protocols: every remote byte comes through NetworkCache (curl + mbedTLS) via
  # custom AVIO. Keeping FFmpeg off mbedTLS keeps it LGPL-2.1+ (no --enable-version3).
  PROTOCOLS="file,crypto,data,pipe,concat"
  BSFS="h264_mp4toannexb,hevc_mp4toannexb,aac_adtstoasc,extract_extradata,vp9_superframe_split,av1_frame_split,dts2pts,null"
  rm -rf "$BUILD/ffmpeg"; mkdir -p "$BUILD/ffmpeg"
  rm -f "$PREFIX"/lib/lib{avformat,avcodec,avutil,swresample}.{a,so}
  (cd "$BUILD/ffmpeg" && "$SRC/ffmpeg/configure" \
    --prefix="$PREFIX" --target-os=android --arch=aarch64 --cpu=armv8-a --enable-cross-compile \
    --cc="$CC" --cxx="$CXX" --ld="$CC" --ar="$AR" --nm="$NM" --ranlib="$RANLIB" --strip="$STRIP" \
    --sysroot="$SYSROOT" --pkg-config=pkg-config \
    --extra-cflags="-Os -fPIC -ffunction-sections -fdata-sections -I$PREFIX/include" \
    --extra-ldflags="-L$PREFIX/lib -Wl,--gc-sections -Wl,-z,max-page-size=16384" \
    --enable-shared --disable-static --enable-pic --enable-neon --enable-asm --enable-inline-asm \
    --enable-small --disable-debug --disable-doc --disable-programs --disable-autodetect \
    --enable-zlib \
    --disable-avdevice --disable-avfilter --disable-swscale --disable-postproc \
    --enable-avformat --enable-avcodec --enable-avutil --enable-swresample --disable-network \
    --disable-everything \
    --enable-decoder="$DECODERS" \
    --enable-parser="$PARSERS" \
    --enable-demuxer="$DEMUXERS" \
    --enable-protocol="$PROTOCOLS" \
    --enable-bsf="$BSFS")
  ndec=$(grep -cE '^CONFIG_[A-Z0-9_]+_DECODER=yes' "$BUILD/ffmpeg/ffbuild/config.mak")
  nvid=$(grep -cE '^CONFIG_(H264|HEVC|VP9|AV1|MPEG4|MJPEG)_DECODER=yes' "$BUILD/ffmpeg/ffbuild/config.mak" || true)
  echo "ffmpeg: $ndec decoders enabled ($nvid video)" >&2
  [[ $ndec -ge 40 && $nvid -eq 0 ]] || { echo "ffmpeg decoder configuration is wrong" >&2; exit 1; }
  ! grep -qE '^CONFIG_(GPL|VERSION3|NONFREE|MBEDTLS)=yes' "$BUILD/ffmpeg/ffbuild/config.mak" \
    || { echo "ffmpeg must stay LGPL-2.1+ (no gpl/version3/nonfree/mbedtls)" >&2; exit 1; }
  make -C "$BUILD/ffmpeg" -j"$JOBS"
  make -C "$BUILD/ffmpeg" install
  cp "$BUILD/ffmpeg/ffbuild/config.log" "$PREFIX/ffmpeg-config.log" 2>/dev/null || true
  grep -E '^(CONFIG_(MOV|MATROSKA|HLS|MPEGTS)_DEMUXER|CONFIG_SHARED|CONFIG_MBEDTLS|CONFIG_ZLIB|CONFIG_H264_DECODER|CONFIG_AAC_DECODER|CONFIG_ASS_DECODER)=' \
    "$BUILD/ffmpeg/ffbuild/config.mak" || true
fi

# ---------------------------------------------------------------- freetype
if want freetype; then
  log "freetype $FREETYPE_VER"
  rm -rf "$BUILD/freetype"
  cmake -S "$SRC/freetype" -B "$BUILD/freetype" "${CMAKE_ANDROID[@]}" \
    -DFT_DISABLE_ZLIB=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_PNG=ON -DFT_DISABLE_HARFBUZZ=ON \
    -DFT_DISABLE_BROTLI=ON -DFT_REQUIRE_ZLIB=OFF
  cmake --build "$BUILD/freetype" -j"$JOBS"
  cmake --install "$BUILD/freetype"
fi

# ---------------------------------------------------------------- fribidi
if want fribidi; then
  log "fribidi $FRIBIDI_VER"
  rm -rf "$BUILD/fribidi"
  rm -f "$PREFIX"/lib/libfribidi.{a,so}*   # libass must link the shared one
  # Android loads only lib*.so from the APK: drop the .so.0 versioned SONAME.
  sed -i -E '/^\s*(version: libversion|soversion: soversion),$/d' "$SRC/fribidi/lib/meson.build"
  meson setup "$BUILD/fribidi" "$SRC/fribidi" "${MESON_ANDROID[@]}" -Ddefault_library=shared \
    -Dc_link_args="['-L$PREFIX/lib','-Wl,-z,max-page-size=16384']" -Ddocs=false -Dbin=false -Dtests=false
  ninja -C "$BUILD/fribidi" -j"$JOBS"
  meson install -C "$BUILD/fribidi" --quiet
fi

# ---------------------------------------------------------------- harfbuzz
if want harfbuzz; then
  log "harfbuzz $HARFBUZZ_VER"
  rm -rf "$BUILD/harfbuzz"
  meson setup "$BUILD/harfbuzz" "$SRC/harfbuzz" "${MESON_ANDROID[@]}" \
    -Dfreetype=enabled -Dglib=disabled -Dgobject=disabled -Dcairo=disabled -Dchafa=disabled \
    -Dicu=disabled -Dgraphite2=disabled -Dtests=disabled -Ddocs=disabled -Dutilities=disabled \
    -Dintrospection=disabled -Dbenchmark=disabled -Dcpp_std=c++17
  ninja -C "$BUILD/harfbuzz" -j"$JOBS"
  meson install -C "$BUILD/harfbuzz" --quiet
fi

# ---------------------------------------------------------------- libass
if want libass; then
  log "libass $LIBASS_VER"
  rm -rf "$BUILD/libass"; mkdir -p "$BUILD/libass"
  (cd "$BUILD/libass" && "$SRC/libass/configure" --host=$TRIPLE --prefix="$PREFIX" \
     --enable-static --disable-shared --with-pic \
     --disable-fontconfig --disable-require-system-font-provider \
     --disable-libunibreak --disable-coretext --disable-directwrite --disable-test --disable-compare \
     --disable-profile --disable-fuzz)
  make -C "$BUILD/libass" -j"$JOBS"
  make -C "$BUILD/libass" install
fi

# ---------------------------------------------------------------- stage into repo
log "Staging into $OUT_DIR"
rm -rf "$OUT_DIR/include" "$OUT_DIR/lib" "$OUT_DIR/licenses"
mkdir -p "$OUT_DIR/include" "$OUT_DIR/lib" "$OUT_DIR/licenses"
for d in mbedtls psa nghttp2 curl libavformat libavcodec libavutil libswresample freetype2 fribidi harfbuzz ass; do
  [[ -d "$PREFIX/include/$d" ]] && cp -r "$PREFIX/include/$d" "$OUT_DIR/include/"
done
for so in libavformat libavcodec libswresample libavutil libfribidi; do
  if [[ -f "$PREFIX/lib/$so.so" ]]; then
    cp -L "$PREFIX/lib/$so.so" "$OUT_DIR/lib/"
    "$STRIP" --strip-unneeded "$OUT_DIR/lib/$so.so"
  else
    echo "MISSING $so.so" >&2; exit 1
  fi
done
for a in libmbedtls libmbedx509 libmbedcrypto libnghttp2 libcurl libass libharfbuzz libfreetype; do
  if [[ -f "$PREFIX/lib/$a.a" ]]; then
    cp "$PREFIX/lib/$a.a" "$OUT_DIR/lib/"
    "$STRIP" --strip-debug "$OUT_DIR/lib/$a.a"
  else
    echo "MISSING $a.a" >&2; exit 1
  fi
done
cp "$SRC/mbedtls/LICENSE"      "$OUT_DIR/licenses/mbedtls-LICENSE.txt"
cp "$SRC/nghttp2/COPYING"      "$OUT_DIR/licenses/nghttp2-COPYING.txt"
cp "$SRC/curl/COPYING"         "$OUT_DIR/licenses/curl-COPYING.txt"
cp "$SRC/ffmpeg/COPYING.LGPLv2.1" "$OUT_DIR/licenses/ffmpeg-COPYING.LGPLv2.1.txt"
cp "$SRC/ffmpeg/LICENSE.md"    "$OUT_DIR/licenses/ffmpeg-LICENSE.md"
cp "$SRC/freetype/LICENSE.TXT" "$OUT_DIR/licenses/freetype-LICENSE.txt"
cp "$SRC/freetype/docs/FTL.TXT" "$OUT_DIR/licenses/freetype-FTL.txt"
cp "$SRC/fribidi/COPYING"      "$OUT_DIR/licenses/fribidi-COPYING.txt"
cp "$SRC/harfbuzz/COPYING"     "$OUT_DIR/licenses/harfbuzz-COPYING.txt"
cp "$SRC/libass/COPYING"       "$OUT_DIR/licenses/libass-COPYING.txt"

{
  echo "PhosVR prebuilt native deps ($ABI, android-$API)"
  echo "built: $(date -u +%Y-%m-%dT%H:%M:%SZ) by scripts/build-deps-android.sh"
  echo "ndk: $NDK_VERSION_NAME ($(grep Pkg.Revision "$NDK/source.properties" | cut -d= -f2 | tr -d ' '))"
  echo "mbedtls=$MBEDTLS_VER nghttp2=$NGHTTP2_VER curl=$CURL_VER ffmpeg=$FFMPEG_VER"
  echo "freetype=$FREETYPE_VER fribidi=$FRIBIDI_VER harfbuzz=$HARFBUZZ_VER libass=$LIBASS_VER"
  echo "ffmpeg license: LGPL v2.1+ (shared, no network/mbedTLS); fribidi: LGPL v2.1+ (shared)"
  echo "curl CA path default: /system/etc/security/cacerts (override with CURLOPT_CAINFO_BLOB / CURLOPT_CAPATH)"
  echo
  for f in "$OUT_DIR"/lib/*.a "$OUT_DIR"/lib/*.so; do
    printf '%-22s %10s bytes  %s\n' "$(basename "$f")" "$(stat -c %s "$f")" "$(sha256sum "$f" | cut -c1-16)"
  done
} > "$OUT_DIR/BUILDINFO.txt"

# ---------------------------------------------------------------- verify
log "Verifying archives"
READELF="$TC/bin/llvm-readelf"
fail=0
for f in "$OUT_DIR"/lib/*.a "$OUT_DIR"/lib/*.so; do
  [[ -s "$f" ]] || { echo "EMPTY: $f"; fail=1; continue; }
  machines="$("$READELF" -h "$f" 2>/dev/null | awk -F: '/Machine:/{gsub(/^ +/,"",$2); print $2}' | sort -u)"
  if [[ "$machines" != "AArch64" ]]; then echo "BAD ARCH ($machines): $f"; fail=1; fi
  printf '  %-22s %10s  %s\n' "$(basename "$f")" "$(stat -c %s "$f")" "$machines"
done
[[ $fail -eq 0 ]] || { echo "verification FAILED" >&2; exit 1; }
log "Done: $OUT_DIR"
