#!/bin/bash
set -e

# Experimental multi-threaded decode-only WASM build (NO avformat, NO Asyncify).
# Requires COOP: same-origin + COEP: require-corp (SharedArrayBuffer) at runtime.
# Leaves the main non-COOP/COEP movi.wasm build untouched.

DAV1D_SRC=/opt/dav1d
DAV1D_PREFIX=/src/dist/dav1d-mt
FFMPEG_PREFIX=/src/dist/ffmpeg-mt
OUT_DIR=/src/dist/wasm/mt

# 1. Build dav1d with WASM SIMD128 + pthreads
if [ -z "$FORCE_DAV1D_MT" ] && [ -f "${DAV1D_PREFIX}/lib/libdav1d.a" ]; then
    echo "=== dav1d-mt library found, skipping build (set FORCE_DAV1D_MT=true to rebuild) ==="
else
    echo "=== Building dav1d-mt (SIMD128 + pthreads) ==="
    cd "${DAV1D_SRC}"
    rm -rf build-mt || true

    cat > /tmp/emscripten-mt.txt << 'EOF'
[binaries]
c = 'emcc'
cpp = 'em++'
ar = 'emar'
strip = 'emstrip'
[built-in options]
c_args = ['-O3', '-msimd128', '-pthread', '-flto', '-D_FILE_OFFSET_BITS=64']
c_link_args = ['-O3', '-msimd128', '-pthread', '-flto']
[host_machine]
system = 'emscripten'
cpu_family = 'wasm32'
cpu = 'wasm32'
endian = 'little'
EOF

    meson setup build-mt \
        --prefix="${DAV1D_PREFIX}" \
        --cross-file=/tmp/emscripten-mt.txt \
        --default-library=static \
        --buildtype=release \
        -Denable_asm=false \
        -Denable_tools=false \
        -Denable_tests=false \
        -Denable_examples=false

    ninja -C build-mt
    ninja -C build-mt install
fi

# 2. Build FFmpeg decode-only (no avformat, no Asyncify) with SIMD128 + pthreads
if [ -z "$FORCE_FFMPEG_MT" ] && [ -f "${FFMPEG_PREFIX}/lib/libavcodec.a" ]; then
    echo "=== ffmpeg-mt libraries found, skipping build (set FORCE_FFMPEG_MT=true to rebuild) ==="
else
    echo "=== Building ffmpeg-mt (decode-only, SIMD128 + pthreads) ==="
    cd "${FFMPEG_SRC}"
    make clean 2>/dev/null || true
    make distclean 2>/dev/null || true

    export PKG_CONFIG_PATH="${DAV1D_PREFIX}/lib/pkgconfig:${PKG_CONFIG_PATH}"
    pkg-config --libs --cflags dav1d

    EM_PKG_CONFIG_PATH="${DAV1D_PREFIX}/lib/pkgconfig" \
    PKG_CONFIG_PATH="${DAV1D_PREFIX}/lib/pkgconfig" \
    emconfigure ./configure \
        --pkg-config=pkg-config \
        --prefix="${FFMPEG_PREFIX}" \
        --target-os=none \
        --arch=x86_32 \
        --cc=emcc \
        --cxx=em++ \
        --ar=emar \
        --ranlib=emranlib \
        --nm=emnm \
        --disable-all \
        --disable-asm \
        --disable-debug \
        --disable-programs \
        --disable-doc \
        --disable-autodetect \
        --enable-pthreads \
        --enable-zlib \
        --enable-avcodec \
        --enable-avutil \
        --enable-swresample \
        --enable-swscale \
        --enable-libdav1d \
        --enable-decoder=h264,hevc,vp9,vp8,libdav1d,vvc,apv,mpeg1video,mpeg2video,mpeg4,h261,h263,h263p,mjpeg,dvvideo,theora,aac,aac_latm,mp3,mp2,mp1,opus,vorbis,flac,ac3,eac3,dca,truehd,mlp,pcm_s16le,pcm_s24le,pcm_s16be,pcm_f32le,pcm_mulaw,pcm_alaw \
        --extra-cflags="-O3 -msimd128 -pthread -flto -s USE_ZLIB=1 -D_FILE_OFFSET_BITS=64 -I${DAV1D_PREFIX}/include" \
        --extra-cxxflags="-O3 -msimd128 -pthread -flto -s USE_ZLIB=1 -D_FILE_OFFSET_BITS=64 -I${DAV1D_PREFIX}/include" \
        --extra-ldflags="-s WASM=1 -s USE_ZLIB=1 -O3 -msimd128 -pthread -flto -L${DAV1D_PREFIX}/lib"

    emmake make -j$(nproc)
    emmake make install
fi

# 3. Compile and link ONLY movi_sw_worker.c (no Asyncify)
echo "=== Building movi-sw-mt.wasm ==="
cd /src
mkdir -p "${OUT_DIR}"
OBJDIR=/tmp/movi-mt-objs
rm -rf "${OBJDIR}"
mkdir -p "${OBJDIR}"

emcc /src/wasm/movi_sw_worker.c -c -o "${OBJDIR}/movi_sw_worker.o" \
    -I"${FFMPEG_PREFIX}/include" \
    -I"${DAV1D_PREFIX}/include" \
    -O3 -msimd128 -pthread -flto -D_FILE_OFFSET_BITS=64

em++ "${OBJDIR}/movi_sw_worker.o" \
    -L"${FFMPEG_PREFIX}/lib" \
    -L"${DAV1D_PREFIX}/lib" \
    -lavcodec -ldav1d -lavutil -lswresample -lswscale \
    -O3 -msimd128 -pthread -flto \
    -fno-exceptions -fno-rtti \
    -D_FILE_OFFSET_BITS=64 \
    -s WASM=1 \
    -s EXPORT_ES6=1 \
    -s MODULARIZE=1 \
    -s EXPORT_NAME="createMoviSwMtModule" \
    -s ENVIRONMENT=web,worker \
    -s PTHREAD_POOL_SIZE=4 \
    -s INITIAL_MEMORY=64MB \
    -s MAXIMUM_MEMORY=2GB \
    -s ALLOW_MEMORY_GROWTH=1 \
    -s EXPORTED_RUNTIME_METHODS='["HEAPU8","HEAPF32"]' \
    -s EXPORTED_FUNCTIONS='["_malloc","_free","_movi_sw_create","_movi_sw_destroy","_movi_sw_open_video","_movi_sw_open_audio","_movi_sw_set_downmix","_movi_sw_set_skip_frame","_movi_sw_flush","_movi_sw_send_video","_movi_sw_receive_video_rgba","_movi_sw_video_rgba_ptr","_movi_sw_video_rgba_size","_movi_sw_video_width","_movi_sw_video_height","_movi_sw_video_pts_sec","_movi_sw_decode_audio_batch","_movi_sw_audio_samples","_movi_sw_audio_channels","_movi_sw_audio_sample_rate","_movi_sw_audio_pts_sec","_movi_sw_audio_plane"]' \
    -s ASSERTIONS=0 \
    -s DISABLE_EXCEPTION_THROWING=1 \
    -s LEGACY_RUNTIME=0 \
    -g0 \
    -s STACK_OVERFLOW_CHECK=0 \
    -s SUPPORT_LONGJMP=0 \
    -s SUPPORT_ERRNO=0 \
    -s USE_ZLIB=1 \
    --closure 0 \
    -o "${OUT_DIR}/movi-sw-mt.js"

echo "=== MT build complete ==="
ls -lh "${OUT_DIR}"
