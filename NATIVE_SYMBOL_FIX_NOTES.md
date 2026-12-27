# Native FFI symbol fix

## Root cause

The Dart offline engine looked up `cortex_token_to_piece` from
`libcortex_llama.so`, but the bundled bridge did not export that symbol.
The failure therefore happened before Qwen inference itself: DynamicLibrary
reported `undefined symbol: cortex_token_to_piece`.

## Fix

- Added `cortex_token_to_piece()` to `android/app/src/main/cpp/cortex_llama.cpp`.
- It converts a sampled llama token through the loaded model vocabulary using
  `llama_token_to_piece()`.
- Added the symbol to the native build verification list (already present in
  `native/build_bridge.sh`).
- Android Gradle now invokes `native/build_bridge.sh` before `preBuild`, so the
  checked-in prebuilt bridge is regenerated instead of silently packaging the
  old bridge.

## Important

A normal Flutter APK build cannot repair the already-bundled `.so` unless the
bridge is rebuilt. The Android build therefore requires the configured NDK
`26.1.10909125`, CMake, and Ninja.

## Expected runtime

After rebuilding/installing the APK, loading Qwen and sending a prompt should
no longer fail with `undefined symbol: cortex_token_to_piece`. If another native
symbol error appears, it indicates a llama.cpp/bridge binary mismatch and the
`native/build_bridge.sh` symbol verification should be checked.
