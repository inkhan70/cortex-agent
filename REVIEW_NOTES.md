# Cortex AI Agent — Engineering Review

## What was found

1. **Embedded Android signing material** — the original ZIP contained `android/key.properties`
   with plaintext passwords and a `.jks` keystore. These were removed from the deliverable.
2. **Android-only platform layout** — the source had no Windows/iOS/web/macOS/Linux platform
   folders and no cross-platform build orchestration.
3. **Missing native rebuild script** — README referenced `native/build_bridge.sh`, but it was absent.
   A reproducible NDK/CMake rebuild script was added.
4. **Terminal capability mismatch** — the original executor reported support on Android even though
   Flutter mobile is not a normal host-process build environment. It is now limited to desktop hosts.
5. **Command execution boundary** — an executable allowlist alone was insufficient because interpreters
   could be used for arbitrary execution. Dart/Flutter/Gradle arguments are now restricted to the
   verification/build operations Cortex expects.
6. **Offline model selection bug** — clearing a model could leave stale selection identifiers.
   `AppSettings.copyWith` now supports explicit clearing and controller cleanup uses it.
7. **Plaintext API-key persistence** — provider keys were stored inside SharedPreferences. They now use
   `flutter_secure_storage`, with migration of legacy stored keys.
8. **Unused dependencies** — `sqflite` and `path` were removed because no source file used them.
9. **Build safety** — the new CLI only bootstraps a missing platform directory; it does not regenerate
   an existing Android/iOS/desktop directory unnecessarily.

## Added

- `lib/services/platform_build_service.dart`
- `tool/cortex_build.dart`
- `native/build_bridge.sh`
- Android/Windows/iOS GitHub Actions workflows
- `android/key.properties.example`
- root `.gitignore`
- platform build tests

## Supported build targets

- Android APK
- Android AAB
- Windows desktop package/EXE
- iOS IPA
- Web
- macOS
- Linux

## Important platform requirements

- Android: Flutter + Android SDK; native llama.cpp rebuild requires the matching Android NDK.
- Windows EXE: Windows host + Visual Studio C++ desktop workload.
- iOS IPA: macOS + Xcode + Apple signing for real device/App Store distribution.
- Web: Flutter web toolchain.
- macOS: macOS + Xcode.
- Linux: Linux desktop Flutter toolchain.

A phone cannot locally provide the Windows Visual Studio or Apple Xcode toolchains. For a phone-first
workflow, use the included GitHub Actions runners.

## Verification status

The source was structurally inspected and modified. The execution environment used for this review
does **not** contain the Flutter/Dart SDK, so `flutter analyze` and `flutter test` could not be executed
here. The repository therefore includes commands/workflows that should be run in a real Flutter
toolchain before calling a build production-verified.

Recommended first verification:

```bash
flutter pub get
flutter analyze
flutter test
dart run tool/cortex_build.dart --target android-apk
```

For production Android signing, configure the real keystore outside source control or through the
documented GitHub Actions secrets. For production iOS distribution, configure Apple signing on the
macOS runner.
