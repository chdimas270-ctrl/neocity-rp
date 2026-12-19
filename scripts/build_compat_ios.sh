#!/usr/bin/env bash
set -euo pipefail

# Native iOS ARM64 build of libgtacompat.dylib directly from macport/compat/src
# with NEOCITY RP tab, FiveM-style WKWebView NUI, and Blackport ABI shims.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
BUILD="${ROOT}/build"
OBJ_DIR="${BUILD}/obj"
OUT_DYLIB="${BUILD}/libgtacompat.dylib"

mkdir -p "${OBJ_DIR}"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CLANG="$(xcrun --sdk iphoneos --find clang++)"
TARGET="arm64-apple-ios15.0"

COMMON_FLAGS=(
  "--target=${TARGET}"
  "-isysroot" "${SDK}"
  "-iframework" "${SDK}/System/Library/SubFrameworks"
  "-fms-extensions"
  "-fshort-wchar"
  "-fno-exceptions"
  "-fno-strict-aliasing"
  "-O2"
  "-gline-tables-only"
  "-std=gnu++17"
  "-DNOMINMAX"
  "-DMACPORT_IOS=1"
  "-DMACPORT_METAL=1"
  "-Wno-everything"
  "-Werror=return-type"
  "-isystem" "${ROOT}/compat/include"
  "-isystem" "${ROOT}/external/sse2neon"
  "-isystem" "${ROOT}/external/dxmt/include/native/windows"
  "-isystem" "${ROOT}/external/dxmt/include/native/directx"
)

SKIP_FILES=" user32_cocoa.mm launcher_mac.mm cheatmenu_mac.mm creator_mac.mm creator_ios.mm "
OBJS=()
PIDS=()

echo "[1/3] Compiling compat/src/*.cpp and *.mm for ${TARGET}..."
for src in "${ROOT}"/compat/src/*.cpp "${ROOT}"/compat/src/*.mm; do
  base="$(basename "${src}")"
  if [[ "${SKIP_FILES}" == *" ${base} "* ]]; then
    continue
  fi
  obj="${OBJ_DIR}/${base}.o"
  EXTRA=()
  if [[ "${base}" == *.mm ]]; then
    EXTRA+=("-fobjc-arc")
  fi
  if [[ "${base}" == "wchar16.cpp" ]]; then
    EXTRA+=("-fno-builtin")
  fi
  if [[ "${base}" == "modtex.cpp" || "${base}" == "modtex_bcn.cpp" ]]; then
    EXTRA+=("-I" "${ROOT}/patches/dxmt/files")
  fi
  echo "  CC ${base}"
  "${CLANG}" "${COMMON_FLAGS[@]}" ${EXTRA[@]+"${EXTRA[@]}"} -c "${src}" -o "${obj}" &
  PIDS+=("$!")
  OBJS+=("${obj}")
  if (( ${#PIDS[@]} >= 6 )); then
    for pid in "${PIDS[@]}"; do
      wait "${pid}"
    done
    PIDS=()
  fi
done
for pid in ${PIDS[@]+"${PIDS[@]}"}; do
  wait "${pid}"
done

echo "[2/3] Linking ${OUT_DYLIB}..."
FRAMEWORKS=(
  Foundation UIKit WebKit Metal QuartzCore AudioToolbox AVFoundation
  GameController CoreGraphics CoreFoundation IOKit CoreMedia CoreVideo
  CoreText CoreHaptics CoreMotion UniformTypeIdentifiers
)
FW_FLAGS=()
for fw in "${FRAMEWORKS[@]}"; do
  FW_FLAGS+=("-framework" "${fw}")
done

"${CLANG}" \
  "--target=${TARGET}" \
  "-isysroot" "${SDK}" \
  "-dynamiclib" \
  "-Wl,-install_name,@rpath/libgtacompat.dylib" \
  "-lz" "-larchive" \
  "${OBJS[@]}" \
  "${FW_FLAGS[@]}" \
  -o "${OUT_DYLIB}"

echo "[3/3] Ad-hoc signing & verifying ${OUT_DYLIB}..."
codesign --force --sign - "${OUT_DYLIB}"
codesign --verify --strict "${OUT_DYLIB}"
file "${OUT_DYLIB}"
ls -lh "${OUT_DYLIB}"
