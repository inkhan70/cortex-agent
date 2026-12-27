#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CPP_DIR="$ROOT/android/app/src/main/cpp"
OUT_DIR="$ROOT/build/native/cortex_llama"
ABI="${ANDROID_ABI:-arm64-v8a}"

NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [[ -z "$NDK" ]]; then
  if command -v sdkmanager >/dev/null 2>&1; then
    SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
    if [[ -n "$SDK_ROOT" ]]; then
      NDK="$(find "$SDK_ROOT/ndk" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | sort -V | tail -1 || true)"
    fi
  fi
fi

if [[ -z "$NDK" || ! -f "$NDK/build/cmake/android.toolchain.cmake" ]]; then
  echo "Android NDK not found. Set ANDROID_NDK_HOME to the NDK used by the bundled llama.cpp libraries." >&2
  exit 2
fi

rm -rf "$OUT_DIR"
cmake -S "$CPP_DIR" -B "$OUT_DIR" -G Ninja \
  -DANDROID_ABI="$ABI" \
  -DANDROID_PLATFORM=android-24 \
  -DANDROID_NDK="$NDK" \
  -DCMAKE_TOOLCHAIN_FILE="$NDK/build/cmake/android.toolchain.cmake" \
  -DCMAKE_BUILD_TYPE=Release

cmake --build "$OUT_DIR" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-1}"

mkdir -p "$ROOT/android/app/src/main/jniLibs/$ABI"
cp "$OUT_DIR/libcortex_llama.so" "$ROOT/android/app/src/main/jniLibs/$ABI/libcortex_llama.so"

if command -v llvm-readelf >/dev/null 2>&1; then
  readelf_cmd=llvm-readelf
elif command -v readelf >/dev/null 2>&1; then
  readelf_cmd=readelf
else
  readelf_cmd=""
fi

if [[ -n "$readelf_cmd" ]]; then
  # Capture readelf output BEFORE any grep runs. grep -q in a pipe under
  # `pipefail` exits as soon as it matches, which SIGPIPEs readelf and makes
  # the whole pipeline fail even when the symbol IS exported. Reading the
  # table once avoids that race entirely.
  symbol_table="$("$readelf_cmd" -Ws "$ROOT/android/app/src/main/jniLibs/$ABI/libcortex_llama.so")"
  dynamic_deps="$("$readelf_cmd" -d "$ROOT/android/app/src/main/jniLibs/$ABI/libcortex_llama.so")"

  for symbol in cortex_init cortex_shutdown cortex_load_model cortex_unload_model \
      cortex_is_loaded cortex_context_n_ctx cortex_vocab_size cortex_format_chat \
      cortex_reset_context cortex_ingest_prompt cortex_sample_next cortex_accept_token \
      cortex_is_eog cortex_n_past cortex_last_error cortex_backend_info cortex_token_to_piece; do
    if ! grep -q "[[:space:]]$symbol\$" <<< "$symbol_table"; then
      echo "Missing exported symbol: $symbol" >&2
      exit 3
    fi
  done

  # The bridge is linked with a static C++ runtime. Fail the build if a
  # libc++_shared dependency accidentally reappears. That dependency is a
  # frequent cause of a runtime-only failure on real Android devices.
  if grep -q 'libc++_shared\.so' <<< "$dynamic_deps"; then
    echo "libc++_shared.so dependency detected; rebuild the bridge with the bundled CMakeLists.txt." >&2
    exit 4
  fi
fi

echo "Built libcortex_llama.so for $ABI successfully."
