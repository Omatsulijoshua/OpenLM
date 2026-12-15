#!/usr/bin/env bash
# Builds stable-diffusion.cpp for iOS devices (arm64) as a single static
# library, mirroring llama_flutter_android/scripts/build_llama_ios.sh.
#
# Output (vendored by ios/sd_flutter_android.podspec):
#   ios/sd_ios/lib/libsd_ios.a        stable-diffusion + ggml (CPU, Metal) + thirdparty
#   ios/sd_ios/include/               stable-diffusion.h
#
# Usage: local_plugins/sd_flutter_android/scripts/build_sd_ios.sh
set -euo pipefail

PLUGIN_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SD_SRC="$PLUGIN_DIR/android/src/main/cpp/stable-diffusion.cpp"
OUT="$PLUGIN_DIR/ios/sd_ios"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

mkdir -p "$BUILD/wrapper"
cat > "$BUILD/wrapper/CMakeLists.txt" <<EOF
cmake_minimum_required(VERSION 3.22)
project(sd_ios C CXX OBJC OBJCXX ASM)
# Rename ggml-metal's Objective-C helper class so it never collides at runtime
# with llama_flutter_android's copy of GGMLMetalClass.
add_compile_definitions(GGMLMetalClass=SDGGMLMetalClass)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(SD_BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
set(SD_BUILD_SHARED_GGML_LIB OFF CACHE BOOL "" FORCE)
set(SD_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(SD_WEBP OFF CACHE BOOL "" FORCE)
set(SD_WEBM OFF CACHE BOOL "" FORCE)
set(SD_METAL ON CACHE BOOL "" FORCE)
set(GGML_METAL ON CACHE BOOL "" FORCE)
set(GGML_METAL_EMBED_LIBRARY ON CACHE BOOL "" FORCE)
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_BLAS OFF CACHE BOOL "" FORCE)
add_subdirectory("$SD_SRC" sd)
EOF

cmake -S "$BUILD/wrapper" -B "$BUILD/out" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0

cmake --build "$BUILD/out" --target stable-diffusion -j "$(sysctl -n hw.ncpu)"

rm -rf "$OUT"
mkdir -p "$OUT/lib" "$OUT/include"

ARCHIVES=()
while IFS= read -r f; do
  ARCHIVES+=("$f")
done < <(find "$BUILD/out" -name "*.a" | sort)

OBJECTS=()
while IFS= read -r f; do
  OBJECTS+=("$f")
done < <(find "$BUILD/out" \( -path "*/onig.dir/*.o" -o -path "*/sd-utf8proc.dir/*.o" \) | sort)

echo "Merging ${#ARCHIVES[@]} archives and ${#OBJECTS[@]} thirdparty objects into libsd_ios.a"
libtool -static -o "$OUT/lib/libsd_ios.a" "${ARCHIVES[@]}" "${OBJECTS[@]}"
cp "$SD_SRC/include/stable-diffusion.h" "$OUT/include/"
echo "Built $OUT/lib/libsd_ios.a ($(du -h "$OUT/lib/libsd_ios.a" | cut -f1))"
