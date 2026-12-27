# AstraVM

AstraVM owns the QEMU portable-engine build and packaging recipes extracted from `iDroid-X/scripts/build.sh`.
It is a build/runtime integration layer, not a new virtual-machine implementation and not a complete Apple board model.

## Existing source and scope

- The existing QEMU portable build recipe is preserved from iDroid-X.
- QEMU source is supplied as a separate, pinned `qemu-ios` checkout (`QEMU_IOS`). This repo does not vendor or silently replace that upstream source.
- The script builds the existing `arm-softmmu` portable engine for Linux or Android `arm64-v8a`, including the portable shared-library relink, Android C++ runtime packaging, selected-source audit and notices.
- The Android build consumes the dependency prefixes and NDK prepared by the caller.
- This is the legacy portable ARM engine path. It does **not** implement the iPhone X / T8015 / D22AP machine, an AArch64 guest CPU model, or a proven iOS 11 boot.

## Build interface

Required environment:

- `QEMU_IOS`: path to the exact qemu-ios source checkout.
- `LT_INPUTS`: dependency workspace built by the corresponding pinned qemu-ios recipes.
- `ASTRAVM_BUILD_ROOT`: output/work directory.

Optional environment: `ANDROID_HOME`, `ANDROID_NDK_VERSION`, `JOBS`, `LT_ENGINE_PGO`, `LT_ENGINE_VARIANT`, `LT_ENGINE_CFLAGS`, `LT_ENGINE_LDFLAGS`, `LT_CCACHE`.

```sh
# Linux host engine
QEMU_IOS=/src/qemu-ios LT_INPUTS=/build-inputs ASTRAVM_BUILD_ROOT=/build \
  bash scripts/build-engine.sh linux

# Android arm64-v8a engine
QEMU_IOS=/src/qemu-ios LT_INPUTS=/build-inputs ASTRAVM_BUILD_ROOT=/build \
  ANDROID_HOME=/opt/android-sdk bash scripts/build-engine.sh android
```

The script expects the same dependency layout as the former iDroid-X build:

- Linux: `backend/deps-linux/prefix` and `backend/crypto/linux/prefix`.
- Android: `backend/deps/arm64-v8a/prefix` and `backend/crypto/arm64-v8a/prefix`.

Outputs remain compatible with the existing parent build paths: `linux/libqemu-arm.so` and `android/engine/arm64-v8a/`.

## Produced component

AstraVM's Android workflow produces exactly one product: the **QEMU portable engine package**
for Android `arm64-v8a`. It does not build the iDroid-X APK or AstraCore library.

Each CI build emits:

- `libqemu-arm.so` and `libc++_shared.so`
- upstream `portable-manifest.json` and generated third-party notices
- `astravm-manifest.json` with source revisions, ABI, guest architecture, capabilities,
  hashes, and explicit compatibility limitations
- `SHA256SUMS`
- a versioned `.tar.gz` package and its detached `.sha256` file

Push and ordinary manual builds create a temporary Actions artifact. To publish a persistent
experimental release, run **AstraVM Android Engine Build** manually and provide a tag such as
`v0.1.0-alpha.1` in the optional `release_tag` input. The workflow creates or updates a
GitHub prerelease and uploads the package, manifest, and checksum. An empty tag input does
not publish a release.

The package identifies the current output accurately as an ARM32 `arm-softmmu` guest engine.
It must not be presented as an iPhone X/T8015 engine or as evidence that iOS has booted.

## Verification boundary

A successful QEMU compile and shared-library relink are build evidence only. They do not show that an Apple T8015 machine exists, that iOS firmware has booted, or that SpringBoard is working. The iPhone X target must pass separate CPU, board, firmware, boot, display/input, storage and stability gates.

## Provenance and license

The build recipe is migrated from iDroid-X and remains GPL-2.0-or-later. The built engine includes separately licensed QEMU and dependency components; preserve all source audits and generated notices. See [LICENSE](LICENSE).
