# Cortex AI Agent

An autonomous, self-evaluating AI software-development agent for Android, built with **Flutter**.

Describe an app idea in plain language and Cortex replies with a plan and generated code. It runs the
**Cortex Loop** workflow — *Init → Generate → Resolve Dependencies → Lint → Test → Build → Evaluate →
Correct/Refine → Review & Deploy* — and self-evaluates its own output against a configurable **score
threshold (default 80/100)**, looping back to correct itself until the bar is met.

It works **online** (five cloud LLM providers) and **fully offline** (on-device GGUF models run through a
bundled llama.cpp build — no network, no API key).

| | |
|---|---|
| **Package** | `com.clusterlab.cortex_ai_agent` |
| **Version** | 1.3.1 (build 6) |
| **Min SDK** | 26 (Android 8.0) |
| **Target SDK** | 34, compiled against 35 |
| **ABI** | `arm64-v8a` (the native inference libs ship for arm64 only) |

---

## Table of contents

1. [Quick start](#quick-start)
2. [Project structure](#project-structure)
3. [The offline model library](#the-offline-model-library)
4. [Providers](#providers)
5. [How to add a feature](#how-to-add-a-feature)
6. [Rebuilding the native FFI bridge](#rebuilding-the-native-ffi-bridge)
7. [Release builds & signing](#release-builds--signing)
8. [Testing](#testing)
9. [Troubleshooting](#troubleshooting)

---

## Quick start

```bash
flutter pub get          # fetch dependencies
flutter run              # run on a connected device / emulator
flutter test             # run the test suite
flutter analyze          # static analysis (must report no issues)

# Release APK (arm64 only)
flutter build apk --release --target-platform android-arm64
```

Requires **Flutter 3.32.0** (Dart 3.8.0), **JDK 17**, Android **SDK 35**, and **NDK 26.1.10909125**.

> **Note on `local.properties`:** it is *not* included in the archive (it holds machine-specific SDK
> paths). Flutter regenerates it on the first `flutter pub get` / `flutter run`. If you build from the
> command line and your Android SDK is not auto-detected, create `android/local.properties` with:
> ```
> flutter.sdk=/opt/flutter
> sdk.dir=/opt/android-sdk
> ```

### Where do I put my API keys?

You don't — not in the source. Open the app, go to **Settings**, pick a provider, paste the key and tap
**Save Key**. Keys are persisted in `SharedPreferences` on the device and never leave it (except in the
request to the provider you selected). The **Local / Offline** provider needs no key at all.

---

## Project structure

```
cortex_ai_agent/
├── lib/
│   ├── main.dart                    # Entry point: Provider wiring, MaterialApp, theme + routing
│   │
│   ├── models/                      # Plain Dart data classes (no Flutter imports where avoidable)
│   │   ├── app_info.dart            # App name/version, capability highlights, About credit line
│   │   ├── app_settings.dart        # Mode, provider enum, per-provider keys, theme, threshold,
│   │   │                            #   online/offline model selection — JSON (de)serialisation
│   │   ├── chat_message.dart        # One chat turn (role, text, code, timestamp)
│   │   ├── evaluation_result.dart   # Self-evaluation score + feedback + pass/fail
│   │   ├── loop_step.dart           # One Cortex Loop step (id, label, status, detail)
│   │   └── offline_model.dart       # GGUF catalogue + OfflineModel + OfflineModelRegistry
│   │
│   ├── screens/                     # UI
│   │   ├── onboarding_screen.dart   # First-run welcome / capability tour
│   │   ├── home_screen.dart         # Bottom-nav shell: Chat · Cortex Loop · Settings
│   │   ├── chat_screen.dart         # Idea → plan + code, with the Agent Actions sheet
│   │   ├── loop_screen.dart         # Cortex Loop live progress + self-evaluation
│   │   ├── settings_screen.dart     # Mode, provider, API keys, theme, threshold, Model Library
│   │   ├── model_library_screen.dart# Browse / download / import / delete on-device models
│   │   └── about_screen.dart        # Version, capabilities, credits
│   │
│   ├── services/                    # Business logic
│   │   ├── app_controller.dart      # ChangeNotifier: the app's single source of truth
│   │   ├── llm_service.dart         # All 6 providers + streaming + offline fallback + prompts
│   │   ├── cortex_loop_engine.dart  # Cortex Loop state machine, scoring, correction rounds
│   │   ├── offline_llm_service.dart # dart:ffi bridge over libcortex_llama.so (llama.cpp)
│   │   ├── offline_model_manager.dart # Model dir: download w/ progress, import, delete
│   │   ├── device_capability_service.dart # RAM + storage probing, model-fit decisions
│   │   └── storage_service.dart     # SharedPreferences persistence + defaults
│   │
│   ├── theme/
│   │   └── app_theme.dart           # Teal design system; dark()/light() factories
│   │
│   └── widgets/
│       ├── agent_actions_sheet.dart # Photos/Camera/Avatar + Images/Music/Canvas/… tiles
│       └── code_view.dart           # Syntax highlighting + copy-to-clipboard
│
├── test/                            # 105 tests
│   ├── app_flow_test.dart           # End-to-end flows, About text, clipboard, settings
│   ├── llm_providers_test.dart      # All 5 cloud providers against mocked HTTP
│   ├── gemini_service_test.dart     # Gemini request/response specifics
│   ├── loop_engine_test.dart        # Loop progression, correction rounds, scoring
│   ├── offline_model_test.dart      # Model library + local provider (40+ tests)
│   ├── shell_nav_test.dart          # Theme tokens, bottom-nav shell, enhanced-feature presence
│   └── widget_test.dart             # Smoke tests
│
├── android/
│   └── app/src/main/
│       ├── cpp/
│       │   ├── cortex_llama.cpp     # The dart:ffi bridge (flat C ABI over llama.cpp)
│       │   ├── CMakeLists.txt       # Reference build for the bridge
│       │   └── llama.cpp/           # llama.cpp + ggml HEADERS used to compile the bridge
│       └── jniLibs/arm64-v8a/       # PREBUILT native libraries (see below)
│           ├── libcortex_llama.so   #   the compiled bridge
│           ├── libllama.so
│           ├── libggml.so
│           ├── libggml-base.so
│           └── libggml-cpu.so
│
├── native/
│   └── build_bridge.sh              # Rebuilds libcortex_llama.so with the Android NDK
├── tool/
│   └── cortex_build.dart             # Typed cross-platform build orchestrator
├── .github/workflows/                # Reproducible Android/Windows/iOS CI builds
│
└── assets/fonts/inter_variable.ttf  # Inter, bundled so typography works offline and in tests
```

**Architecture in one line:** screens read and mutate a single `AppController` (`ChangeNotifier` via
`provider`); the controller delegates to `LlmService` (which owns all six providers) and
`CortexLoopEngine`; persistence goes through `StorageService`; on-device inference goes through
`OfflineInference.engine`.

---


## Cross-platform build flow

Cortex now has two separate build paths:

1. **Agent/UI build flow:** the app can request a typed `CortexBuildTarget` through
   `CortexBuildService` / `AppController.buildTarget()`. It never passes an LLM-provided shell
   string directly to the operating system.
2. **Host/CI build flow:** `tool/cortex_build.dart` bootstraps the missing Flutter platform folder
   and invokes the official Flutter build command.

Examples from the project root:

```bash
# Android
dart run tool/cortex_build.dart --target android-apk
dart run tool/cortex_build.dart --target android-aab

# Windows (run on Windows)
dart run tool/cortex_build.dart --target windows-exe

# iOS (run on macOS with Xcode)
dart run tool/cortex_build.dart --target ios-ipa

# Other Flutter targets
dart run tool/cortex_build.dart --target web
dart run tool/cortex_build.dart --target macos-app
dart run tool/cortex_build.dart --target linux-app
```

Use `--no-bootstrap` when the platform directory already exists. Use `--debug` for a debug build.

### What is required for each target?

| Target | Build host | Required toolchain | Distribution signing |
|---|---|---|---|
| Android APK/AAB | Windows/Linux/macOS | Flutter + Android SDK + matching NDK for native rebuilds | Android keystore for production release |
| Windows EXE | Windows | Flutter Windows + Visual Studio C++ desktop workload | Code signing certificate is optional |
| iOS IPA | macOS | Flutter + Xcode + CocoaPods | Apple certificate + provisioning profile for device/App Store distribution |
| Web | Windows/Linux/macOS | Flutter web | HTTPS/domain deployment as applicable |
| macOS | macOS | Flutter + Xcode | Apple signing/notarization for distribution |
| Linux | Linux | Flutter + Linux desktop toolchain | Optional package/signing strategy |

**Important:** an Android APK cannot itself magically contain the Windows or Xcode toolchains. The
Cortex app can orchestrate a build only when the required host SDK is available. For a phone-first
workflow, use the included GitHub Actions workflows: Android builds on Ubuntu, Windows builds on a
Windows runner, and iOS builds on a macOS runner.

The iOS workflow intentionally creates an **unsigned** IPA/build. Real device/App Store distribution
requires your own Apple signing credentials. Do not put those credentials in source control.

## Production security changes

The original archive contained an Android `.jks` keystore and plaintext signing passwords even
though `.gitignore` correctly attempted to exclude them. Those credentials are not safe to publish.
They have been removed from the source package.

For a local Android signing setup, copy `android/key.properties.example` to
`android/key.properties`, create/use a private keystore under `android/keystore/`, and keep both
outside Git. For CI, inject signing material through encrypted repository secrets instead. The Android
workflow recognizes these secrets:

```text
ANDROID_KEYSTORE_BASE64
ANDROID_STORE_PASSWORD
ANDROID_KEY_PASSWORD
ANDROID_KEY_ALIAS
```

If they are absent, CI still produces a release APK using the local debug signing fallback for
testing. Treat that artifact as a test build, not a production release. For Play Store distribution,
configure the real keystore secrets and verify the certificate before publishing.

API keys entered in the application are runtime configuration; they should not be compiled into the
source or committed to the repository.

## Verification model

The Cortex Loop's `build` phase is now conceptually split into:

```text
User request
   ↓
LLM generates plan/code
   ↓
typed target selection (Android / Windows / iOS / Web / ...)
   ↓
host capability check
   ├─ supported → Flutter build → artifact
   └─ unsupported → actionable "use matching host/CI" result
   ↓
test/analyze/build result
   ↓
evaluation + correction/review
```

The LLM can still emit `## Commands`, but the terminal executor is deliberately restricted to a
small toolchain allowlist and rejects shell operators and arbitrary interpreter execution. This is
a safety boundary, not a sandbox: only run generated verification commands against projects you trust.

## The offline model library

### Why it exists

Cloud providers need a network and a key. The offline library lets Cortex generate code **entirely on
the device**, which is what makes Offline mode genuinely useful rather than a canned-response stub.

### How it works

```
Model Library screen
        │  download / import
        ▼
OfflineModelManager  ──►  <app documents>/models/<name>.gguf
        │  (ChunkedStream → .part file → atomic rename)
        ▼
AppController.selectOfflineModel()  ──►  settings.offlineModelPath + provider = local
        │
        ▼
LlmService._callLocal() / streamLocal()
        │
        ▼
OfflineInference.engine  (LlamaCppEngine)
        │  dart:ffi  →  libcortex_llama.so  →  libllama.so / libggml*.so
        ▼
tokens streamed back, rendered live in the chat
```

1. **Pick a model.** `Model Library` lists the catalogue with size, quantisation, RAM requirement and
   context length. Models the device cannot run are flagged **NEEDS RAM**; the best fit is tagged
   **BEST FIT** and the active one **ACTIVE**.
2. **Download or import.** `Download` streams the GGUF to `<name>.gguf.part` with live progress, then
   renames atomically — so an interrupted download can never be mistaken for a usable model. Or tap the
   import icon and pick a `.gguf` you already have; imported files work immediately even if they are not
   in the catalogue.
3. **Select it.** Tapping `Select` sets `provider = local` and records the path, so the choice survives
   a restart.
4. **Chat.** Prompts go through the model's own chat template, are decoded token by token, and stream
   into the UI as they are produced. **Nothing leaves the device.**

### Supported models

| Model | Download | Min RAM | Context | Notes |
|---|---|---|---|---|
| TinyLlama 1.1B Chat (Q4_K_M) | 638 MB | 1.5 GB | 4K | Smallest; loads on almost any phone, weakest at complex code |
| **Qwen2.5-Coder 1.5B** (Q4_K_M) | 1.04 GB | 2.0 GB | 8K | Code specialist; best pick for 4 GB phones |
| Gemma 2 2B Instruct (Q4_K_M) | 1.63 GB | 3.0 GB | 8K | Balanced general-purpose all-rounder |
| **Qwen2.5-Coder 3B** (Q4_K_M) | 1.96 GB | 3.0 GB | 8K | The sweet spot for most devices |
| Phi-3 Mini 4K Instruct (Q4_0) | 2.23 GB | 4.0 GB | 4K | Reasoning/planning; 4K context only |
| **Qwen2.5-Coder 7B** (Q4_K_M) | 4.36 GB | 6.0 GB | 8K | Flagship offline model; needs a high-RAM device |

RAM figures are the **working set for the loaded context** (weights + KV cache + runtime overhead), not
just the file size — a model that fits the download budget can still be unloadable once the KV cache is
allocated.

Add a model by appending an `OfflineModel` to `OfflineModelRegistry.all` in
`lib/models/offline_model.dart`. Nothing else needs to change: the library, the fit checks, and the
provider picker all read from that list.

### Capability checks & fallback

`DeviceCapabilityService` reads `/proc/meminfo` for total and available RAM and `df` for free storage.
The budget it enforces is the **smaller of free RAM and half of total RAM**, because Android reclaims
background memory aggressively and a model sized exactly to free RAM gets killed mid-generation.

* **Before downloading** it warns if free storage is insufficient.
* **Before loading** it warns if free RAM is below the model's floor; `cannotRunAnyModel` surfaces a
  clear explanation instead of an empty list.
* **Missing model:** a selection whose file has disappeared is pruned on startup, so the app never
  points at a file that is gone.
* **Runtime probe:** Settings and Model Library actively probe the bundled
  `libcortex_llama.so` before reporting availability. The previous implementation only
  opened the library after a model load, which could incorrectly show `Runtime unavailable on this build`
  on a healthy APK.
* **Unsupported runtime** (non-arm64 build, missing native dependency, or `.so` load failure):
  `isSupported` is false and the UI displays the native loader reason; the app continues with the
  cloud providers and built-in offline generator without crashing.
* **Explicit `Local` selection** raises an error rather than silently substituting the built-in
  generator, which would look like the model ran when it did not. A *cloud* provider used while offline
  with a model attached still degrades gracefully.

### Native runtime packaging

The Android build automatically packages the matching NDK `libc++_shared.so` for the
arm64 native bridge. This is required for older prebuilt `libcortex_llama.so` files in
the repository. New native bridge builds use a static C++ runtime instead, and
`native/build_bridge.sh` verifies that `libc++_shared.so` is not a runtime dependency.

### Native libraries

Inference is real, not simulated. `libcortex_llama.so` is a hand-written **flat C ABI** over llama.cpp
(`cortex_init`, `cortex_load_model`, `cortex_format_chat`, `cortex_ingest_prompt`, `cortex_sample_next`,
`cortex_token_to_piece`, `cortex_last_error`, …) driven from Dart via `dart:ffi` with
`malloc`/`free` from `DynamicLibrary.process()` — so the offline stack adds **no third-party inference
package**.

All five `.so` files are pinned to the same ABI and the same STL (`c++_shared`). They are **prebuilt and
checked in**, and `build.gradle` deliberately declares no `externalNativeBuild`: compiling the bridge
through Gradle would drag the NDK C++ toolchain into every APK build. See
[Rebuilding the native FFI bridge](#rebuilding-the-native-ffi-bridge).

---

## Providers

`LlmProvider` in `lib/models/app_settings.dart` is the single registry. All six appear in Settings.

| Provider | Enum | Key required | Notes |
|---|---|---|---|
| Google Gemini | `gemini` | yes | Default; `gemini-3.8-flash` |
| OpenAI GPT | `openai` | yes | Chat Completions |
| Claude (Anthropic) | `claude` | yes | Own key field; `x-api-key` + `anthropic-version` |
| OpenRouter | `openRouter` | yes | OpenAI-compatible router |
| DeepSeek | `deepseek` | yes | OpenAI-compatible |
| **Local / Offline** | `local` | **no** | Runs the selected GGUF through llama.cpp |

`LlmService` resolves the request per provider (endpoint, method, headers, payload), validates that the
selected provider's own key is present, parses the response defensively (a non-JSON gateway body or a
`candidates` array of the wrong shape raises a clear `LlmUnavailableException` instead of crashing), and
supports **token-by-token streaming** for the local provider. Auto mode retries transient Gemini
saturation (408/429/5xx) and falls back to the selected local model or the built-in offline generator
instead of showing a dead-end error.

### Terminal-backed verification

For requests that need executable verification, Cortex can emit:

```text
## Commands
resolve: dart pub get
lint: dart analyze
test: dart test
build: flutter build apk --release
```

The loop runs these as direct argument lists through `ProcessTerminalCommandExecutor`; it never invokes
`sh -c` and rejects shell operators, pipes, redirects, command substitution, unknown phases, and
non-allowlisted executables. A missing command is shown as **Skipped**, not falsely reported as passed.
On Android, commands only work when the requested executable is actually available inside the app's
runtime; the app does not claim to build an APK on a phone without a Flutter/Dart toolchain.

### Adding a cloud provider

1. Add the value to `LlmProvider` and give it a `displayName` / `requiresApiKey`.
2. If it needs its own key field, add it to `AppSettings` (plus `copyWith`, `toJson`, `fromJson`).
3. Handle it in `LlmService`: a `case` in the dispatch switch, and a `_callX` method.
4. Add a provider tile in `settings_screen.dart`.
5. Add a mocked-HTTP test in `test/llm_providers_test.dart`.

---

## How to add a feature

**A screen.** Create `lib/screens/<name>_screen.dart`, then either add a destination to the
`NavigationBar` in `home_screen.dart` (extend the `IndexedStack` children alongside it) or push it with
`Navigator.push`. Read state from the controller, never from a service directly:

```dart
final controller = context.watch<AppController>();
```

**State or an action.** Add it to `AppController` (`lib/services/app_controller.dart`) — it is the only
`ChangeNotifier` in the tree, so every screen sees the update.

**Persistence.** Add the field to `AppSettings` (with `copyWith` / `toJson` / `fromJson`), then extend
`StorageService`. `fromJson` must tolerate a missing key so upgrading users keep working — the
`offlineModel*` fields are the reference example.

**A widget.** Put it in `lib/widgets/`. Pull colours from `AppTheme`, never hardcode hex values, so the
teal identity and light/dark stay consistent.

**An Agent Actions entry.** Add a tile in `widgets/agent_actions_sheet.dart` and a
`trigger<Action>()` method on `AppController`. **Important:** action pipelines must claim the busy slot
via `_claimAction()` and release it in a `finally` — calling `submitPrompt()` while
`_isProcessingPrompt` is already true silently does nothing.

**Always:** run `flutter analyze` and `flutter test` before committing.

---

## Rebuilding the native FFI bridge

You only need this if you edit `android/app/src/main/cpp/cortex_llama.cpp` or upgrade the bundled
llama.cpp libraries.

```bash
./native/build_bridge.sh                                  # auto-detects the NDK
ANDROID_NDK_HOME=/path/to/ndk ./native/build_bridge.sh    # or point it explicitly
```

The script cross-compiles for `arm64-v8a` with the NDK's Clang, links against the prebuilt
`libllama.so` / `libggml*.so`, then **verifies that all twelve `cortex_*` symbols the Dart layer looks
up are actually exported** before reporting success. Finish with:

```bash
flutter build apk --release --target-platform android-arm64
```

> If you upgrade `libllama.so`, you must rebuild the bridge against matching headers **and** the same
> NDK — the two are ABI-locked. All five libraries are mutually compatible only when built together.

---

## Release builds & signing

```bash
flutter build apk --release --target-platform android-arm64
# → build/app/outputs/flutter-apk/app-release.apk
```

**Signing is not configured in the archive.** `android/key.properties` and the `cortex-release.jks`
keystore are intentionally excluded. `android/app/build.gradle` reads them if present, so to produce a
signed release create them:

```bash
keytool -genkeypair -v -keystore android/app/cortex-release.jks \
        -keyalg RSA -keysize 2048 -validity 10000 -alias cortex
```

`android/key.properties`:
```properties
storePassword=…
keyPassword=…
keyAlias=cortex
storeFile=cortex-release.jks
```

Verify the result:
```bash
$ANDROID_HOME/build-tools/<version>/apksigner verify --print-certs \
  build/app/outputs/flutter-apk/app-release.apk
```

> **Keep the same keystore across releases.** Android only accepts an update signed by the key that
> signed the installed version. A different key means uninstall + reinstall.

Build configuration notes:

* `minifyEnabled` / `shrinkResources` are **off** for release. The app resolves native symbols at
  runtime through `dart:ffi`, so obfuscating the glue risks breaking inference in ways that only appear
  on a device. Flutter's AOT snapshot, not R8, is what governs Dart performance.
* `packaging.jniLibs.keepDebugSymbols` protects `libllama.so` / `libggml*.so` / `libcortex_llama.so`
  from the release strip step.
* `ndk.abiFilters "arm64-v8a"` matches the native libraries. Adding another ABI requires building the
  inference stack for it too.

---

## Testing

```bash
flutter test                        # everything
flutter test test/offline_model_test.dart   # the model library + local provider
flutter test --plain-name 'About'   # a single group
```

`flutter test` runs **105 tests** and must stay green. The suite runs entirely on the host: no network,
no API keys, no GGUF files. `GoogleFonts.config.allowRuntimeFetching` is disabled and Inter is bundled,
so typography is identical on CI.

Layout:

| File | Covers |
|---|---|
| `app_flow_test.dart` | About credit (exact string), chat send, empty/long input, id uniqueness, Agent Actions handlers, clipboard, settings persistence, corrupt JSON |
| `llm_providers_test.dart` | All five cloud providers against mocked HTTP: endpoints, methods, headers, payloads, 404/429, malformed bodies |
| `gemini_service_test.dart` | Gemini-specific request/response handling |
| `loop_engine_test.dart` | 8-step progression, correction rounds, scoring, threshold gate, failure caps |
| `offline_model_test.dart` | Catalogue metadata, download progress, import, delete, `ModelLibraryException` paths, RAM gating, missing-model fallback |
| `shell_nav_test.dart` | Theme tokens, bottom-nav shell, presence of every enhanced feature |
| `widget_test.dart` | Smoke tests |

For widget tests, inject fakes rather than hitting the network:

```dart
// Mock HTTP for a provider
final service = LlmService(client: MockClient((req) async => http.Response('{}', 500)));

// A fake inference engine, so tests never need a multi-GB GGUF or the .so
OfflineInference.setEngine(FakeEngine());   // …call resetEngine() in tearDown
```

---

## Troubleshooting

**"Local runtime unavailable"**
The `libcortex_llama.so` library did not load. Confirm you are on an **arm64 device** (this build ships
arm64 only) and that the five `.so` files are present under `android/app/src/main/jniLibs/arm64-v8a/`.
Cloud providers and Offline mode's built-in responses still work.

**"Not enough free memory to run this model"**
Pick a smaller model. The budget is the smaller of free RAM and half of total RAM; closing background
apps raises it. 1.5B–2B run on 4 GB phones, 3B on 6 GB, 7B needs 8 GB.

**"This GGUF file could not be loaded"**
The file is corrupt, partially downloaded, or an architecture this build does not support. Delete it in
the Model Library and download again — or import a GGUF exported specifically for llama.cpp.

**"Model file not found"**
The file was removed outside the app. The selection is pruned on the next launch; re-select a model in
the Model Library.

**A cloud provider returns 401/403**
The API key is missing or wrong for the *selected* provider. Each provider has its own key field —
Claude in particular uses a separate one. Check **Settings**.

**Downloads fail behind a proxy / on a captive portal**
The model hosts are on `huggingface.co`. A captive portal intercepts the request and the download fails
with a non-200. Join a working network, or import the GGUF manually.

**Gradle: "daemon disappeared unexpectedly" / OutOfMemoryError: Metaspace**
The build ran out of memory. `android/gradle.properties` is tuned for a constrained environment
(`-Xmx768m -XX:MaxMetaspaceSize=512m`, workers at 1). On a larger machine raise `-Xmx` — and keep
`MaxMetaspaceSize` generous, since AGP loads tens of thousands of classes.

**Flutter tests fail with a font/network error**
`GoogleFonts.config.allowRuntimeFetching = false` must be set in `setUpAll`/before pumping, and Inter
must be present at `assets/fonts/inter_variable.ttf`.

---

## Credits

> **created by Cluster_Lab,with ,inayatkhan091@gmail.com**

Rendered on the About screen and in Settings, and locked by tests in `test/app_flow_test.dart`.

## Bundled memory (minimemory 0.10.0)

1. On the phone (Termux): `pkg install python && sh scripts/start_memory.sh`
2. In the app: Settings → Local Memory → turn on "Enrich prompts with local memory".
   The default endpoint is `http://127.0.0.1:8765`.
3. Desktop AI tools can use the same library over MCP: `pip install ./minimemory`,
   then copy `mcp.example.json` into the tool's MCP settings. This reads the
   computer's own memory folder; it does not sync with the phone.

Push the contents of this folder as the repository root so GitHub finds
`.github/workflows`.

## Universal source workflow (MiniMemory 0.10)

The bundled Python CLI provides the portable source-workspace path. On desktop systems, launch Cortex with a selected project directory in `CORTEX_PROJECT_DIR` so its local terminal executor does not accidentally run in the app's unrelated current directory:

```bash
# Linux/macOS
CORTEX_PROJECT_DIR="/absolute/path/to/project" flutter run

# Windows PowerShell
$env:CORTEX_PROJECT_DIR = "C:\\path\\to\\project"
flutter run
```

For Termux, use the MiniMemory CLI directly in the selected project folder. Install the optional research provider and inspect a project:

```bash
cd minimemory
python -m pip install -e '.[research]'
python -m minimemory.cli research "latest official Flutter build workflow" --provider duckduckgo --limit 8 --fetch
python -m minimemory.cli project-inspect /path/to/project
python -m minimemory.cli project-zip /path/to/project --out /path/to/project-source.zip
```

Read source files with `project-read`. Proposed replacements are applied only through `project-apply ... --approve`, which creates a backup first. Web research is untrusted context and is never executed as code. See `ENHANCEMENT_NOTES_2.0.md` and `minimemory/README.md` for provider limits and the complete command reference.

**Mobile execution boundary:** Android app sandbox processes are not the same as Termux shell processes. iOS does not provide general-purpose local process execution. On those platforms, run the MiniMemory CLI in Termux where available, or use an authenticated remote CI worker for builds that cannot run locally.
