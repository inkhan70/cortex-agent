import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// Thrown when on-device inference cannot run on this build or device.
class OfflineInferenceException implements Exception {
  final String message;
  OfflineInferenceException(this.message);
  @override
  String toString() => message;
}

/// Contract for a local inference backend.
///
/// Abstracted so the app can be exercised in tests without a multi-gigabyte
/// GGUF file (and without the native library at all).
abstract class OfflineInferenceEngine {
  /// True when the native backend loaded successfully on this build.
  bool get isSupported;

  /// Human-readable backend description, or the reason it is unavailable.
  String get backendInfo;

  /// Path of the model currently resident in memory, or null.
  String? get loadedModelPath;

  /// Loads [modelPath] into memory, replacing any current model.
  /// Throws [OfflineInferenceException] with an actionable message on failure.
  Future<void> loadModel(String modelPath, {int nCtx, int nThreads});

  /// Frees the resident model.
  Future<void> unload();

  /// Streams the assistant reply for [userMessage] token by token.
  Stream<String> streamChat({
    required String systemPrompt,
    required String userMessage,
    double temperature,
    int maxTokens,
    int seed,
  });
}

// ---------------------------------------------------------------------------
// Lock-free helpers for the flat C ABI exposed by libcortex_llama.so
// ---------------------------------------------------------------------------

/// A thin binding over the C bridge. All FFI pointer handling is confined here.
class _LlamaBridge {
  _LlamaBridge(this._lib);

  final DynamicLibrary _lib;

  late final int Function() init =
      _lib.lookupFunction<Int32 Function(), int Function()>('cortex_init');
  late final void Function() shutdown =
      _lib.lookupFunction<Void Function(), void Function()>('cortex_shutdown');
  late final int Function(Pointer<Uint8>, int, int, int) loadModel =
      _lib.lookupFunction<Int32 Function(Pointer<Uint8>, Int32, Int32, Int32),
          int Function(Pointer<Uint8>, int, int, int)>('cortex_load_model');
  late final void Function() unloadModel =
      _lib.lookupFunction<Void Function(), void Function()>('cortex_unload_model');
  late final int Function() isLoaded =
      _lib.lookupFunction<Int32 Function(), int Function()>('cortex_is_loaded');
  late final int Function() contextSize =
      _lib.lookupFunction<Int32 Function(), int Function()>('cortex_context_n_ctx');
  late final int Function() vocabSize =
      _lib.lookupFunction<Int32 Function(), int Function()>('cortex_vocab_size');
  late final int Function(
          Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int) formatChat =
      _lib.lookupFunction<
          Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Int32),
          int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int)>(
          'cortex_format_chat');
  late final void Function() resetContext =
      _lib.lookupFunction<Void Function(), void Function()>('cortex_reset_context');
  late final int Function(Pointer<Uint8>) ingestPrompt =
      _lib.lookupFunction<Int32 Function(Pointer<Uint8>), int Function(Pointer<Uint8>)>(
          'cortex_ingest_prompt');
  late final int Function(double, int, double, int) sampleNext =
      _lib.lookupFunction<Int32 Function(Float, Int32, Float, Int32),
          int Function(double, int, double, int)>('cortex_sample_next');
  late final int Function(int) acceptToken =
      _lib.lookupFunction<Int32 Function(Int32), int Function(int)>('cortex_accept_token');
  late final int Function(int) isEog =
      _lib.lookupFunction<Int32 Function(Int32), int Function(int)>('cortex_is_eog');
  late final int Function() nPast =
      _lib.lookupFunction<Int32 Function(), int Function()>('cortex_n_past');
  late final Pointer<Uint8> Function() lastError =
      _lib.lookupFunction<Pointer<Uint8> Function(), Pointer<Uint8> Function()>(
          'cortex_last_error');
  late final Pointer<Uint8> Function() backendInfo =
      _lib.lookupFunction<Pointer<Uint8> Function(), Pointer<Uint8> Function()>(
          'cortex_backend_info');
  late final int Function(int, Pointer<Uint8>, int) tokenToPiece =
      _lib.lookupFunction<Int32 Function(Int32, Pointer<Uint8>, Int32),
          int Function(int, Pointer<Uint8>, int)>('cortex_token_to_piece');
}

/// Minimal native string/allocation helpers.
///
/// Implemented against libc's malloc/free from `DynamicLibrary.process()`
/// rather than pulling in `package:ffi`, so the offline stack adds no extra
/// dependency beyond the native library itself.
class _NativeMemory {
  _NativeMemory._();

  static final DynamicLibrary _process = DynamicLibrary.process();

  static final Pointer<Void> Function(int) _malloc = _process.lookupFunction<
      Pointer<Void> Function(IntPtr), Pointer<Void> Function(int)>('malloc');
  static final void Function(Pointer<Void>) _free = _process.lookupFunction<
      Void Function(Pointer<Void>), void Function(Pointer<Void>)>('free');

  /// Allocates a NUL-terminated UTF-8 copy of [text].
  /// The caller must release it with [freeNative].
  static Pointer<Uint8> toNative(String text) {
    final bytes = utf8.encode(text);
    final ptr = _malloc(bytes.length + 1).cast<Uint8>();
    final view = ptr.asTypedList(bytes.length + 1);
    view.setRange(0, bytes.length, bytes);
    view[bytes.length] = 0;
    return ptr;
  }

  /// Allocates [size] zeroed bytes.
  static Pointer<Uint8> alloc(int size) {
    final ptr = _malloc(size).cast<Uint8>();
    ptr.asTypedList(size).fillRange(0, size, 0);
    return ptr;
  }

  /// Reads a NUL-terminated UTF-8 string.
  static String fromNative(Pointer<Uint8> ptr) {
    if (ptr.address == 0) return '';
    var length = 0;
    while (ptr[length] != 0) {
      length++;
      // Guard against a non-terminated buffer rather than reading forever.
      if (length > 64 * 1024) break;
    }
    if (length == 0) return '';
    return utf8.decode(ptr.asTypedList(length), allowMalformed: true);
  }

  static void freeNative(Pointer<Uint8> ptr) {
    if (ptr.address != 0) _free(ptr.cast<Void>());
  }
}

// ---------------------------------------------------------------------------
// Real on-device engine
// ---------------------------------------------------------------------------

/// Runs GGUF models on the device through the bundled llama.cpp build.
///
/// If the native library is absent (for example a multi-ABI build that did not
/// ship arm64), [isSupported] stays false and every call fails with a clear
/// explanation instead of crashing — the app then falls back to the built-in
/// offline generator and the cloud providers.
class LlamaCppEngine implements OfflineInferenceEngine {
  static const String _libraryName = 'libcortex_llama.so';

  _LlamaBridge? _bridge;
  String? _unavailableReason;
  String? _loadedPath;
  int _loadedContextSize = 4096;

  /// Resident context window of the loaded model.
  int get loadedContextSize => _loadedContextSize;

  /// True when the native library was located and opened.
  ///
  /// This is intentionally a synchronous probe: the native library loader is
  /// synchronous, and the UI reads this property during build. The previous
  /// implementation only populated [_bridge] when a model was loaded, which
  /// made the Settings screen incorrectly report `Runtime unavailable on this
  /// build` even when the bundled .so was healthy.
  @override
  bool get isSupported => _ensureOpened();

  @override
  String get backendInfo {
    _ensureOpened();
    return _bridge != null ? _readBackendInfo() : (_unavailableReason ?? 'unavailable');
  }

  String _readBackendInfo() {
    final bridge = _bridge;
    if (bridge == null) return _unavailableReason ?? 'unavailable';
    final ptr = bridge.backendInfo();
    return _NativeMemory.fromNative(ptr);
  }

  @override
  String? get loadedModelPath => _loadedPath;

  /// True when a model is resident and ready to answer.
  bool get isModelLoaded => _bridge != null && _loadedPath != null;

  /// Attempts to open the native library. Safe to call repeatedly.
  bool _ensureOpened() {
    if (_bridge != null) return true;
    if (_unavailableReason != null) return false;

    // Only arm64 Android builds ship the native inference library.
    if (!Platform.isAndroid) {
      _unavailableReason =
          'On-device inference is only available on Android arm64 builds.';
      return false;
    }

    try {
      final lib = DynamicLibrary.open(_libraryName);
      final bridge = _LlamaBridge(lib);
      final rc = bridge.init();
      if (rc != 0) {
        throw OfflineInferenceException(
          'Native llama.cpp runtime initialization failed (code $rc).',
        );
      }
      _bridge = bridge;
      return true;
    } catch (e) {
      final detail = e.toString().replaceFirst('Exception: ', '').trim();
      _unavailableReason =
          'Local model runtime could not be loaded on this device. '
          '${detail.isEmpty ? 'The bundled native library could not be opened.' : detail} '
          'Cloud providers remain available.';
      return false;
    }
  }

  /// The most recent native error message.
  String get lastError {
    final bridge = _bridge;
    if (bridge == null) return _unavailableReason ?? '';
    return _NativeMemory.fromNative(bridge.lastError());
  }

  /// Serializes loads: rapidly switching models must never run two native
  /// loads at the same time over the process-global model state.
  Future<void> _loadChain = Future<void>.value();

  @override
  Future<void> loadModel(String modelPath, {int nCtx = 4096, int nThreads = 4}) async {
    if (!_ensureOpened()) {
      throw OfflineInferenceException(
        _unavailableReason ?? 'Local model runtime is not available on this device.',
      );
    }

    final file = File(modelPath);
    if (!await file.exists()) {
      throw OfflineInferenceException('Model file not found at $modelPath.');
    }

    final bridge = _bridge!;
    if (_loadedPath == modelPath && bridge.isLoaded() == 1) return;

    final previous = _loadChain;
    final completer = Completer<void>();
    _loadChain = completer.future;
    await previous;

    // The chain only orders loads, so it always completes normally: one failed
    // load must not be re-thrown to the next, unrelated one.
    try {
      await _loadExclusive(bridge, modelPath, nCtx, nThreads);
    } finally {
      completer.complete();
    }
  }

  /// Loads [modelPath] without blocking the UI isolate.
  ///
  /// The native load is one long synchronous FFI call: a GB-scale GGUF can take
  /// tens of seconds to mmap and dequantize. Running that on the main isolate
  /// freezes the UI and Android raises an ANR, which on low-RAM devices looks
  /// exactly like the phone hanging. The bridge keeps every bit of state in
  /// process-globals inside libcortex_llama.so, so a background isolate can
  /// perform the load and the main isolate keeps using the resident model
  /// afterwards. If isolates are unavailable the synchronous path is used.
  Future<void> _loadExclusive(
    _LlamaBridge bridge,
    String modelPath,
    int nCtx,
    int nThreads,
  ) async {
    Map<String, Object?> result;
    try {
      result = await Isolate.run(
        () => _isolateNativeLoad(_libraryName, modelPath, nCtx, nThreads),
      );
    } catch (_) {
      // Embedders without Isolate.run support fall back to the blocking call.
      result = _blockingNativeLoad(bridge, modelPath, nCtx, nThreads);
    }

    final rc = (result['rc'] as int?) ?? -1;
    if (rc != 0) {
      _loadedPath = null;
      throw OfflineInferenceException(
        _loadFailureMessage(rc, detail: (result['error'] as String?) ?? ''),
      );
    }
    _loadedPath = modelPath;
    _loadedContextSize = (result['ctx'] as int?) ?? 0;
    if (_loadedContextSize <= 0) _loadedContextSize = nCtx;
    _log('loaded $modelPath (ctx=$_loadedContextSize, vocab=${result['vocab']})');
  }

  /// Same native load, executed inline on the current isolate.
  Map<String, Object?> _blockingNativeLoad(
    _LlamaBridge bridge,
    String modelPath,
    int nCtx,
    int nThreads,
  ) {
    if (bridge.isLoaded() == 1) bridge.unloadModel();
    final pathPtr = _NativeMemory.toNative(modelPath);
    try {
      final rc = bridge.loadModel(pathPtr, nCtx, nThreads, 0);
      return {
        'rc': rc,
        'error': lastError,
        'ctx': bridge.contextSize(),
        'vocab': bridge.vocabSize(),
      };
    } finally {
      _NativeMemory.freeNative(pathPtr);
    }
  }

  /// Maps the bridge's status codes onto messages a user can act on.
  String _loadFailureMessage(int rc, {String detail = ''}) {
    if (detail.isEmpty) detail = lastError;
    switch (rc) {
      case -1:
        return detail.isNotEmpty
            ? detail
            : 'The model file could not be read. Delete and download it again.';
      case -2:
        return detail.isNotEmpty
            ? detail
            : 'This GGUF file could not be loaded. It may be corrupt, partially '
                'downloaded, or use an architecture this build does not support.';
      case -3:
        return detail.isNotEmpty
            ? detail
            : 'Not enough free memory to run this model. Close other apps or pick '
                'a smaller model from the Model Library.';
      default:
        return detail.isNotEmpty ? detail : 'Local model failed to load (code $rc).';
    }
  }

  @override
  Future<void> unload() async {
    final bridge = _bridge;
    if (bridge == null) return;
    if (_loadedPath != null) bridge.unloadModel();
    _loadedPath = null;
  }

  /// Releases native resources. The engine must not be used afterwards.
  void dispose() {
    final bridge = _bridge;
    if (bridge == null) return;
    if (_loadedPath != null) bridge.unloadModel();
    bridge.shutdown();
    _loadedPath = null;
  }

  @override
  Stream<String> streamChat({
    required String systemPrompt,
    required String userMessage,
    double temperature = 0.7,
    int maxTokens = 512,
    int seed = -1,
  }) {
    if (_bridge == null || _loadedPath == null) {
      throw OfflineInferenceException(
        'No local model is loaded. Open Settings and load a model first.',
      );
    }

    // Prompt prefill is one unbroken native call that can run for seconds on a
    // slow phone (it scores every prompt token before the first reply token
    // exists), and even steady per-token decoding adds up across a long reply.
    // Running any of that on the main isolate blocks Flutter's platform thread,
    // which Android treats as a frozen app and raises "isn't responding" —
    // exactly the dialog this fixes. A background isolate does the native
    // work and streams decoded text back over a port, so the UI thread is
    // never inside a blocking FFI call.
    final receivePort = ReceivePort();
    final controller = StreamController<String>();
    Isolate? worker;
    var cancelled = false;

    Isolate.spawn(
      _isolateGenerate,
      _GenerateRequest(
        sendPort: receivePort.sendPort,
        libraryName: _libraryName,
        systemPrompt: systemPrompt,
        userMessage: userMessage,
        temperature: temperature,
        maxTokens: maxTokens,
        seed: seed,
        contextSize: _loadedContextSize,
      ),
    ).then((isolate) {
      worker = isolate;
      if (cancelled) isolate.kill(priority: Isolate.immediate);
    });

    receivePort.listen((message) {
      if (message is _GenerateToken) {
        controller.add(message.piece);
      } else if (message is _GenerateDone) {
        controller.close();
        receivePort.close();
      } else if (message is _GenerateError) {
        controller.addError(OfflineInferenceException(message.message));
        controller.close();
        receivePort.close();
      }
    });

    controller.onCancel = () {
      cancelled = true;
      worker?.kill(priority: Isolate.immediate);
      receivePort.close();
    };

    return controller.stream;
  }

  void _log(String message) {
    if (kDebugMode) debugPrint('LlamaCppEngine: $message');
  }
}

// ---------------------------------------------------------------------------
// Background generation isolate
// ---------------------------------------------------------------------------

/// Everything [_isolateGenerate] needs; must be sendable across isolates
/// (plain data only — no FFI handles, which are isolate-bound).
class _GenerateRequest {
  const _GenerateRequest({
    required this.sendPort,
    required this.libraryName,
    required this.systemPrompt,
    required this.userMessage,
    required this.temperature,
    required this.maxTokens,
    required this.seed,
    required this.contextSize,
  });

  final SendPort sendPort;
  final String libraryName;
  final String systemPrompt;
  final String userMessage;
  final double temperature;
  final int maxTokens;
  final int seed;
  final int contextSize;
}

/// One decoded piece of text, in generation order.
class _GenerateToken {
  const _GenerateToken(this.piece);
  final String piece;
}

/// Forwards each decoded chunk to the UI isolate.
class _PortSink implements Sink<String> {
  const _PortSink(this.port);
  final SendPort port;

  @override
  void add(String piece) {
    if (piece.isNotEmpty) port.send(_GenerateToken(piece));
  }

  @override
  void close() {}
}

/// Sent once generation finishes normally (end-of-generation token, token
/// budget, or context exhaustion — all expected endings, not errors).
class _GenerateDone {
  const _GenerateDone();
}

/// Sent when the prompt could not be formatted or did not fit the model's
/// context window.
class _GenerateError {
  const _GenerateError(this.message);
  final String message;
}

/// Runs entirely on a background isolate: formats the chat prompt, resets
/// the model's context, ingests the prompt (prefill), then decodes tokens
/// one at a time, sending each piece back as it is produced. The native
/// library's loaded-model state is process-global, so this isolate opens the
/// same .so and sees the model that [LlamaCppEngine._loadExclusive] loaded on
/// a different (now-finished) isolate — no re-load needed here.
void _isolateGenerate(_GenerateRequest req) {
  final sendPort = req.sendPort;
  try {
    final lib = DynamicLibrary.open(req.libraryName);
    final isLoaded = lib.lookupFunction<Int32 Function(), int Function()>(
        'cortex_is_loaded');
    final formatChat = lib.lookupFunction<
        Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, Int32),
        int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>,
            int)>('cortex_format_chat');
    final resetContext = lib.lookupFunction<Void Function(), void Function()>(
        'cortex_reset_context');
    final ingestPrompt = lib.lookupFunction<Int32 Function(Pointer<Uint8>),
        int Function(Pointer<Uint8>)>('cortex_ingest_prompt');
    final sampleNext = lib.lookupFunction<
        Int32 Function(Float, Int32, Float, Int32),
        int Function(double, int, double, int)>('cortex_sample_next');
    final acceptToken = lib.lookupFunction<Int32 Function(Int32),
        int Function(int)>('cortex_accept_token');
    final isEog = lib.lookupFunction<Int32 Function(Int32),
        int Function(int)>('cortex_is_eog');
    final nPast = lib.lookupFunction<Int32 Function(), int Function()>(
        'cortex_n_past');
    final tokenToPiece = lib.lookupFunction<
        Int32 Function(Int32, Pointer<Uint8>, Int32),
        int Function(int, Pointer<Uint8>, int)>('cortex_token_to_piece');

    if (isLoaded() != 1) {
      sendPort.send(const _GenerateError(
        'No local model is loaded. Open Settings and load a model first.',
      ));
      return;
    }

    const bufferSize = 32 * 1024;
    final sysPtr = _NativeMemory.toNative(req.systemPrompt);
    final userPtr = _NativeMemory.toNative(req.userMessage);
    final outPtr = _NativeMemory.alloc(bufferSize);

    try {
      final written = formatChat(sysPtr, userPtr, outPtr, bufferSize);
      if (written <= 0) {
        sendPort.send(
          const _GenerateError('Failed to build the prompt for this model.'),
        );
        return;
      }
      final prompt = _NativeMemory.fromNative(outPtr);

      resetContext();
      final promptPtr = _NativeMemory.toNative(prompt);
      int nTokens;
      try {
        nTokens = ingestPrompt(promptPtr);
      } finally {
        _NativeMemory.freeNative(promptPtr);
      }
      if (nTokens < 0) {
        sendPort.send(_GenerateError(
          'The prompt did not fit this model\'s context window '
          '(${req.contextSize} tokens). Shorten your request and try again.',
        ));
        return;
      }

      final pieceBuffer = _NativeMemory.alloc(256);
      // A token can end in the middle of a UTF-8 character (Urdu, Arabic,
      // CJK, emoji), so decode the byte stream as a whole.
      final decoder = const Utf8Decoder(allowMalformed: true)
          .startChunkedConversion(_PortSink(sendPort));
      try {
        for (var i = 0; i < req.maxTokens; i++) {
          if (isLoaded() != 1) break;

          final token = sampleNext(req.temperature, 40, 0.95, req.seed);
          if (token < 0) break;
          if (isEog(token) == 1) break;

          final nBytes = tokenToPiece(token, pieceBuffer, 256);
          if (nBytes > 0) {
            // Copy: the decoder may hold bytes after the buffer is reused.
            decoder.add(List<int>.of(pieceBuffer.asTypedList(nBytes)));
          }

          if (nPast() >= req.contextSize - 4) break;
          if (acceptToken(token) != 0) break;
        }
      } finally {
        decoder.close();
        _NativeMemory.freeNative(pieceBuffer);
      }

      sendPort.send(const _GenerateDone());
    } finally {
      _NativeMemory.freeNative(sysPtr);
      _NativeMemory.freeNative(userPtr);
      _NativeMemory.freeNative(outPtr);
    }
  } catch (e) {
    sendPort.send(_GenerateError(e.toString().replaceFirst('Exception: ', '')));
  }
}

/// Performs the native model load on a background isolate.
///
/// Opens the shared library from that isolate (dlopen returns the same
/// handle) and drives the bridge directly. The load replaces any resident
/// model first, mirroring the main-isolate path. Everything returned here is
/// plain data so the isolate can send it back without issue.
Map<String, Object?> _isolateNativeLoad(
  String libraryName,
  String modelPath,
  int nCtx,
  int nThreads,
) {
  final lib = DynamicLibrary.open(libraryName);
  final isLoaded = lib.lookupFunction<Int32 Function(), int Function()>(
      'cortex_is_loaded');
  final unload = lib.lookupFunction<Void Function(), void Function()>(
      'cortex_unload_model');
  final load = lib.lookupFunction<
      Int32 Function(Pointer<Uint8>, Int32, Int32, Int32),
      int Function(Pointer<Uint8>, int, int, int)>('cortex_load_model');
  final contextSize = lib.lookupFunction<Int32 Function(), int Function()>(
      'cortex_context_n_ctx');
  final vocabSize = lib.lookupFunction<Int32 Function(), int Function()>(
      'cortex_vocab_size');
  final lastErrorPtr = lib.lookupFunction<
      Pointer<Uint8> Function(),
      Pointer<Uint8> Function()>('cortex_last_error');

  if (isLoaded() == 1) unload();

  final pathPtr = _NativeMemory.toNative(modelPath);
  try {
    final rc = load(pathPtr, nCtx, nThreads, 0);
    return {
      'rc': rc,
      'error': _NativeMemory.fromNative(lastErrorPtr()),
      'ctx': contextSize(),
      'vocab': vocabSize(),
    };
  } finally {
    _NativeMemory.freeNative(pathPtr);
  }
}

/// Overrides the engine used by the app. Tests inject a fake so the offline
/// path can be exercised without a native library or a real model file.
class OfflineInference {
  OfflineInference._();

  static OfflineInferenceEngine _engine = LlamaCppEngine();

  /// The active engine.
  static OfflineInferenceEngine get engine => _engine;

  /// Replaces the active engine (tests only).
  @visibleForTesting
  static void setEngine(OfflineInferenceEngine engine) => _engine = engine;

  /// Restores the production engine (tests only).
  @visibleForTesting
  static void resetEngine() => _engine = LlamaCppEngine();
}
