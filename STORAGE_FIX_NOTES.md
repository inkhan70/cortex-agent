# Storage detection fix (Cortex AI Agent 1.2.1+4)

## What changed

- Android storage is now measured with `android.os.StatFs` against the actual app model directory returned by `path_provider`.
- Removed the Android dependency on launching `df` against `Directory.current`, which could fail or inspect the wrong filesystem and then report `0.0 GB free`.
- Desktop Linux/macOS retain a `df -Pk` fallback, pointed at the actual models directory.
- Storage detection now distinguishes **unknown** from a measured **0 bytes free**. An unknown result no longer blocks a model download; a real measured shortage still does.
- Added tests for unknown storage and genuinely full storage.
- No broad storage permission was added. The model directory is app-specific; importing a user-selected GGUF continues to use the file picker.

## Validation

The source and test changes were reviewed, but `flutter analyze`, `flutter test`, and an Android APK build were not run in this environment because the Flutter/Dart SDK is not installed here. Run these in the Flutter project directory on your build environment:

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

Then install the APK on the Android device and reopen Model Library. It should show the available storage for the filesystem containing the app's models directory rather than a false `0.0 GB free` caused by the old probe.
