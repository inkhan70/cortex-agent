# Cortex Runtime Fix — 2026-09-27

## Symptom

Settings showed **"Runtime unavailable on this build"** even on an Android arm64 build that contained the Cortex llama.cpp native libraries.

## Root cause

`LlamaCppEngine.isSupported` only checked whether the internal FFI bridge had already been opened:

```dart
_bridge != null
```

But the bridge was only opened later by `loadModel()`. The Settings/Model Library UI queried `isSupported` before a model was loaded, so a healthy runtime was incorrectly reported as unavailable.

## Fixes

1. `isSupported` now actively probes/opens `libcortex_llama.so`.
2. `backendInfo` also performs the probe and returns an actionable native-loader reason.
3. Native initialization return codes are checked.
4. The native loader exception detail is surfaced instead of only reporting `ArgumentError`/`Exception`.
5. `AppController.offlineStatus` now displays the real runtime diagnostic when the runtime is unavailable.
6. Fixed a native UTF-8 prompt allocation leak in `streamChat()`.
7. The Android Gradle build copies the matching NDK `libc++_shared.so` into the arm64 JNI directory for compatibility with the currently bundled bridge.
8. The native rebuild CMake configuration uses a static C++ runtime for the bridge, preventing future `libc++_shared.so` runtime dependency failures.
9. The native build script checks that `libc++_shared.so` does not accidentally become a dependency of a newly rebuilt bridge.

## Important build requirement

The current checked-in `libcortex_llama.so` was compiled with `c++_shared`, so an APK must package `libc++_shared.so`. The Gradle fix does this automatically from the configured Android NDK during `preBuild`.

If rebuilding the native bridge, run:

```bash
./native/build_bridge.sh
flutter clean
flutter pub get
flutter build apk --release
```

## Verification limitation

The provided execution environment does not contain the Flutter/Dart SDK and cannot download Gradle/Flutter dependencies, so a complete `flutter analyze` / `flutter test` / APK device build could not be executed here. The source, native ABI dependencies, signing-secret removal, and build configuration were statically inspected.
