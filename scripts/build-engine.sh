#!/usr/bin/env bash
# AstraVM owns the QEMU portable-engine build recipes extracted from iDroid-X.
# It consumes a pinned qemu-ios checkout and dependency prefixes supplied by the caller.
set -euo pipefail

case "${1:-}" in
    linux|android) ;;
    *) echo "usage: $0 {linux|android}" >&2; exit 2 ;;
esac

: "${QEMU_IOS:?Set QEMU_IOS to the checked-out qemu-ios source directory}"
: "${LT_INPUTS:?Set LT_INPUTS to the prepared dependency workspace}"
: "${ASTRAVM_BUILD_ROOT:?Set ASTRAVM_BUILD_ROOT to the build output root}"
: "${ANDROID_HOME:=${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
: "${ANDROID_NDK_VERSION:=28.2.13676358}"
: "${JOBS:=$(nproc 2>/dev/null || echo 4)}"
: "${LT_ENGINE_PGO:=${LT_INPUTS}/backend/pgo/engine-arm64.profdata}"
: "${LT_ENGINE_VARIANT:=}"
: "${LT_ENGINE_CFLAGS:=}"
: "${LT_ENGINE_LDFLAGS:=}"
: "${LT_CCACHE:=on}"

OUT="$ASTRAVM_BUILD_ROOT"
OBJ="$OUT/obj"
NDK_BIN="$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION/toolchains/llvm/prebuilt/linux-x86_64/bin"
PCLIBDIR=
log() { printf '== %s\n' "$*"; }
need() { [ -e "$1" ] || { echo "missing $2: $1" >&2; exit 1; }; }

need "$QEMU_IOS/configure" "qemu-ios configure script"
need "$QEMU_IOS/contrib/portable/make-shared.py" "qemu-ios portable shared-library linker"

# ccache is used only by QEMU recipes that support a compiler command containing spaces.
CCACHE=""
if [ "$LT_CCACHE" != off ] && grep -q ccache "$QEMU_IOS/contrib/portable/make-shared.py" 2>/dev/null; then
    CCACHE=$(command -v ccache || true)
fi

# Configure QEMU's portable ARM board. Cross builds isolate pkg-config from host .pc files.
configure_engine() {
    local dir=$1 deps=$2 pcpath=$3
    shift 3
    mkdir -p "$dir"
    [ -f "$dir/build.ninja" ] && return 0
    printf '#!/bin/sh\nexec pkg-config --static "$@"\n' > "$dir/target-pkg-config"
    chmod +x "$dir/target-pkg-config"
    (cd "$dir" && env PKG_CONFIG="$dir/target-pkg-config" PKG_CONFIG_PATH="$pcpath" \
        ${PCLIBDIR:+"PKG_CONFIG_LIBDIR=$PCLIBDIR"} "$QEMU_IOS/configure" --target-list=arm-softmmu --without-default-features --without-default-devices \
        --with-devices-arm=portable --enable-tcg --enable-pixman --enable-gcrypt --enable-slirp --python=/usr/bin/python3 \
        --disable-docs --disable-tools --disable-werror --disable-pie --audio-drv-list= \
        "--extra-cflags=-fPIC -DQEMU_IOS_PORTABLE_CRYPTO${LT_ENGINE_CFLAGS:+ $LT_ENGINE_CFLAGS}" \
        "--extra-ldflags=-L$deps/lib${LT_ENGINE_LDFLAGS:+ $LT_ENGINE_LDFLAGS}" "$@" \
        > "$dir/configure.out" 2>&1) || { tail -20 "$dir/configure.out" >&2; exit 1; }
}

check_media_deps() {
    [ -f "$1/lib/libx264.a" ] || echo "warning: $1 has no libx264: this engine can't convert media (rebuild the prefix with contrib/portable/build-deps.py)" >&2
}

# Link qemu-system-arm, retain the response file, and convert it to a loadable library.
link_engine() {
    local dir=$1
    rm -f "$dir/qemu-system-arm"
    (cd "$dir" && ninja -j"$JOBS" -d keeprsp > "$dir/ninja.out" 2>&1) || {
        grep -m20 "error" "$dir/ninja.out" >&2 || tail -40 "$dir/ninja.out" >&2
        exit 1
    }
    python3 "$QEMU_IOS/contrib/portable/make-shared.py" "$dir" > "$dir/make-shared.out" 2>&1 ||
        { tail -20 "$dir/make-shared.out" >&2; exit 1; }
    need "$dir/libqemu-arm.so" "linked QEMU engine"
}

build_linux_engine() {
    log "AstraVM Linux portable ARM engine"
    local deps="$LT_INPUTS/backend/deps-linux/prefix"
    local dir="$OBJ/linux-engine${LT_ENGINE_VARIANT:+-$LT_ENGINE_VARIANT}"
    need "$deps" "Linux engine dependency prefix"
    check_media_deps "$deps"
    configure_engine "$dir" "$deps" \
        "$LT_INPUTS/backend/crypto/linux/prefix/lib/pkgconfig:$deps/lib/pkgconfig" \
        ${CCACHE:+"--cc=$CCACHE ${CC:-cc}" "--cxx=$CCACHE ${CXX:-c++}"}
    link_engine "$dir"
    if [ -n "$LT_ENGINE_VARIANT" ]; then
        echo "$dir/libqemu-arm.so"
        return
    fi
    mkdir -p "$OUT/linux"
    cp "$dir/libqemu-arm.so" "$OUT/linux/"
    echo "$OUT/linux/libqemu-arm.so"
}

build_android_engine() {
    log "AstraVM Android portable ARM engine (arm64-v8a)"
    local deps="$LT_INPUTS/backend/deps/arm64-v8a/prefix"
    local dir="$OBJ/android-engine-arm64${LT_ENGINE_VARIANT:+-$LT_ENGINE_VARIANT}"
    need "$deps" "Android engine dependency prefix"
    check_media_deps "$deps"
    need "$NDK_BIN" "Android NDK $ANDROID_NDK_VERSION"
    PCLIBDIR="$LT_INPUTS/backend/crypto/arm64-v8a/prefix/lib/pkgconfig:$deps/lib/pkgconfig"

    # Profile-guided optimization is optional. A profile change invalidates this configured build directory.
    local pgo="" stamp="none"
    if [ "$LT_ENGINE_PGO" != off ] && [ -f "$LT_ENGINE_PGO" ] && [[ "$LT_ENGINE_CFLAGS" != *-fprofile-generate* ]]; then
        pgo="-fprofile-use=$LT_ENGINE_PGO -Wno-profile-instr-unprofiled -Wno-profile-instr-out-of-date -Wno-backend-plugin"
        stamp=$(sha256sum "$LT_ENGINE_PGO" | cut -c1-16)
    fi
    if [ -f "$dir/build.ninja" ] && [ "$(cat "$dir/pgo-profile" 2>/dev/null || echo none)" != "$stamp" ]; then
        log "engine profile changed ($stamp): reconfiguring"
        rm -rf "$dir"
    fi
    mkdir -p "$dir"
    echo "$stamp" > "$dir/pgo-profile"
    LT_ENGINE_CFLAGS="${LT_ENGINE_CFLAGS:+$LT_ENGINE_CFLAGS }$pgo" \
    LT_ENGINE_LDFLAGS="${LT_ENGINE_LDFLAGS:+$LT_ENGINE_LDFLAGS }${pgo:+${pgo%% *} -Wl,-z,keep-text-section-prefix}" \
    configure_engine "$dir" "$deps" "$PCLIBDIR" \
        --cross-prefix= --host-cc=/usr/bin/cc --cpu=aarch64 \
        --cc="${CCACHE:+$CCACHE }$NDK_BIN/aarch64-linux-android29-clang" \
        --cxx="${CCACHE:+$CCACHE }$NDK_BIN/aarch64-linux-android29-clang++" \
        --disable-containers
    PCLIBDIR=
    cp "$NDK_BIN/../sysroot/usr/lib/aarch64-linux-android/libc++_shared.so" "$dir/"
    link_engine "$dir"

    local output="$OUT/android/engine/arm64-v8a"
    rm -rf "$output"
    mkdir -p "$output"
    cp "$dir/libqemu-arm.so" "$output/"
    cp "$dir/libc++_shared.so" "$output/"
    cp "$dir/portable-manifest.json" "$output/"
    python3 "$QEMU_IOS/contrib/portable/audit-selected-sources.py" "$dir"
    local revision
    revision=$(git -C "$QEMU_IOS" rev-parse HEAD)
    python3 "$QEMU_IOS/contrib/portable/package-notices.py" "$dir" "$output/notices" \
        --deps "$LT_INPUTS/backend/deps/arm64-v8a" --crypto-deps "$LT_INPUTS/backend/crypto/arm64-v8a" \
        --ndk "$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION" \
        --source-reference "https://github.com/blake-lucas/qemu-ios/tree/$revision"
    echo "$output"
}

case "${1:-}" in
    linux) build_linux_engine ;;
    android) build_android_engine ;;
    *)
        echo "usage: $0 {linux|android}" >&2
        exit 2
        ;;
esac
