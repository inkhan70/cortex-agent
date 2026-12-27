import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/models/offline_model.dart';
import 'package:cortex_ai_agent/services/device_capability_service.dart';
import 'package:cortex_ai_agent/services/llm_service.dart';
import 'package:cortex_ai_agent/services/offline_llm_service.dart';
import 'package:cortex_ai_agent/services/offline_model_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// ---------------------------------------------------------------------------
// Test doubles
// ---------------------------------------------------------------------------

/// In-memory stand-in for the native engine so the offline paths can be
/// exercised without a real GGUF file or the arm64 library.
class FakeOfflineEngine implements OfflineInferenceEngine {
  FakeOfflineEngine({
    this.supported = true,
    this.reply = 'Plan: do the thing\n```dart\nvoid main() {}\n```',
    this.loadFailure,
    this.streamFailure,
    this.emptyReply = false,
  });

  bool supported;
  String reply;
  String? loadFailure;
  String? streamFailure;
  bool emptyReply;

  String? _loadedPath;
  int loadCalls = 0;
  int? lastNCtx;
  int? lastNThreads;
  bool disposed = false;

  @override
  bool get isSupported => supported;

  @override
  String get backendInfo =>
      supported ? 'fake llama.cpp (test)' : 'runtime unavailable in this build';

  @override
  String? get loadedModelPath => _loadedPath;

  @override
  Future<void> loadModel(String modelPath, {int nCtx = 4096, int nThreads = 4}) async {
    loadCalls++;
    lastNCtx = nCtx;
    lastNThreads = nThreads;
    if (loadFailure != null) throw OfflineInferenceException(loadFailure!);
    _loadedPath = modelPath;
  }

  @override
  Future<void> unload() async => _loadedPath = null;

  @override
  Stream<String> streamChat({
    required String systemPrompt,
    required String userMessage,
    double temperature = 0.7,
    int maxTokens = 512,
    int seed = -1,
  }) async* {
    if (streamFailure != null) throw OfflineInferenceException(streamFailure!);
    if (emptyReply) return;
    // Emit in pieces so partial-output handling is covered.
    for (final chunk in reply.split(' ')) {
      yield '$chunk ';
    }
  }
}

/// Serves a controllable body with an optional failure, for download tests.
http.Client _clientReturning(
  List<int> body, {
  int status = 200,
  int? contentLength,
  bool throwOnSend = false,
}) {
  return MockClient((_) async {
    if (throwOnSend) throw const SocketException('no network');
    return http.Response.bytes(
      body,
      status,
      headers: {
        'content-length': '${contentLength ?? body.length}',
      },
    );
  });
}

/// A streaming client, so the progress callback is exercised chunk by chunk.
http.Client _streamingClient(List<List<int>> chunks, {int status = 200}) {
  return MockClient.streaming((request, bodyStream) async {
    final total = chunks.fold<int>(0, (sum, c) => sum + c.length);
    return http.StreamedResponse(
      Stream.fromIterable(chunks),
      status,
      contentLength: total,
    );
  });
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cortex_models_test');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  // -------------------------------------------------------------------------
  group('Offline model catalogue', () {
    test('includes Qwen2.5-Coder 7B and a spread of smaller options', () {
      final ids = OfflineModelRegistry.all.map((m) => m.id).toList();
      expect(ids, contains('qwen2_5_coder_7b_q4km'));
      expect(ids, contains('qwen2_5_coder_1_5b_q4km'));
      expect(ids, contains('qwen2_5_coder_3b_q4km'));
      expect(ids, contains('phi_3_mini_4k_q4'));
      expect(ids, contains('tinyllama_1_1b_q4km'));
      expect(ids, contains('gemma_2_2b_it_q4km'));
      expect(OfflineModelRegistry.all.length, greaterThanOrEqualTo(6));
    });

    test('every entry has a usable GGUF URL, size and RAM floor', () {
      for (final model in OfflineModelRegistry.all) {
        expect(model.downloadUrl, startsWith('https://huggingface.co/'),
            reason: '${model.id} needs an HTTPS GGUF source');
        expect(model.fileName, endsWith('.gguf'),
            reason: '${model.id} must reference a .gguf file');
        expect(model.sizeBytes, greaterThan(100 * 1024 * 1024),
            reason: '${model.id} has an implausibly small size');
        expect(model.minRamMb, greaterThan(0));
        expect(model.recommendedRamMb, greaterThanOrEqualTo(model.minRamMb),
            reason: '${model.id} recommended RAM must be >= minimum');
        expect(model.contextLength, greaterThanOrEqualTo(2048));
      }
    });

    test('ids and file names are unique', () {
      final ids = OfflineModelRegistry.all.map((m) => m.id).toSet();
      final names = OfflineModelRegistry.all.map((m) => m.fileName).toSet();
      expect(ids.length, OfflineModelRegistry.all.length);
      expect(names.length, OfflineModelRegistry.all.length);
    });

    test('defaultForDevice picks the largest model that fits', () {
      // 8 GB device -> the 7B flagship.
      expect(OfflineModelRegistry.defaultForDevice(8192).id,
          'qwen2_5_coder_7b_q4km');
      // 3 GB free -> a 2 GB-floor model, not the 7B one.
      final mid = OfflineModelRegistry.defaultForDevice(3072);
      expect(mid.minRamMb, lessThanOrEqualTo(3072));
      expect(mid.minRamMb, greaterThan(2048 - 1));
    });

    test('defaultForDevice still returns an entry when nothing fits', () {
      // A device below the smallest floor must not yield a null/empty result,
      // otherwise the UI would have nothing to explain.
      final model = OfflineModelRegistry.defaultForDevice(256);
      expect(OfflineModelRegistry.all, contains(model));
    });

    test('runnableOn filters by the RAM floor', () {
      final tiny = OfflineModelRegistry.runnableOn(1600);
      expect(tiny, isNotEmpty);
      expect(tiny.every((m) => m.minRamMb <= 1600), isTrue);
      expect(tiny.map((m) => m.id), isNot(contains('qwen2_5_coder_7b_q4km')));

      final large = OfflineModelRegistry.runnableOn(16384);
      expect(large.length, OfflineModelRegistry.all.length);
    });

    test('byId and byFileName resolve known and unknown values', () {
      expect(OfflineModelRegistry.byId('qwen2_5_coder_7b_q4km')?.parameters, '7B');
      expect(OfflineModelRegistry.byId('nope'), isNull);
      expect(
        OfflineModelRegistry.byFileName('qwen2.5-coder-7b-instruct-q4_k_m.gguf')
            ?.id,
        'qwen2_5_coder_7b_q4km',
      );
      expect(OfflineModelRegistry.byFileName('unknown.gguf'), isNull);
    });

    test('formatBytes renders binary units', () {
      expect(OfflineModel.formatBytes(0), '0 MB');
      expect(OfflineModel.formatBytes(1024), '1 KB');
      expect(OfflineModel.formatBytes(20 * 1024 * 1024), '20 MB');
      expect(OfflineModel.formatBytes(4 * 1024 * 1024 * 1024), '4.00 GB');
    });

    test('labels are human readable', () {
      final qwen7b = OfflineModelRegistry.byId('qwen2_5_coder_7b_q4km')!;
      expect(qwen7b.subtitle, contains('7B'));
      expect(qwen7b.subtitle, contains('Q4_K_M'));
      expect(qwen7b.minRamLabel, '6.0 GB');
    });
  });

  // -------------------------------------------------------------------------
  group('DeviceCapabilities', () {
    test('ramBudget is the smaller of free RAM and half of total', () {
      const caps = DeviceCapabilities(
        totalRamMb: 8192,
        availableRamMb: 3000,
        freeStorageMb: 100000,
        hasReliableRam: true,
      );
      expect(caps.ramBudgetMb, 3000);
    });

    test('bestModel respects the RAM budget', () {
      const tight = DeviceCapabilities(
        totalRamMb: 4096,
        availableRamMb: 2048,
        freeStorageMb: 50000,
        hasReliableRam: true,
      );
      expect(tight.bestModel, isNotNull);
      expect(tight.bestModel!.minRamMb, lessThanOrEqualTo(tight.ramBudgetMb));

      const roomy = DeviceCapabilities(
        totalRamMb: 12288,
        availableRamMb: 10000,
        freeStorageMb: 50000,
        hasReliableRam: true,
      );
      expect(roomy.bestModel!.id, 'qwen2_5_coder_7b_q4km');
    });

    test('cannotRunAnyModel when RAM is below the smallest floor', () {
      const doomed = DeviceCapabilities(
        totalRamMb: 1024,
        availableRamMb: 512,
        freeStorageMb: 50000,
        hasReliableRam: true,
      );
      expect(doomed.cannotRunAnyModel, isTrue);
      expect(doomed.bestModel, isNull);
    });

    test('unreliable RAM never reports "cannot run"', () {
      const unknown = DeviceCapabilities(
        totalRamMb: 0,
        availableRamMb: 0,
        freeStorageMb: 50000,
        hasReliableRam: false,
      );
      // Without a measurement the app must not block the user.
      expect(unknown.cannotRunAnyModel, isFalse);
      expect(unknown.bestModel, isNull);
      expect(unknown.ramBudgetMb, 0);
    });

    test('canDownload compares storage against model size', () {
      const small = DeviceCapabilities(
        totalRamMb: 4096,
        availableRamMb: 2048,
        freeStorageMb: 1024, // 1 GB
        hasReliableRam: true,
      );
      final giant = OfflineModelRegistry.byId('qwen2_5_coder_7b_q4km')!;
      final tiny = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      expect(small.canDownload(giant), isFalse);
      expect(small.canDownload(tiny), isTrue);
    });

    test('unknown storage does not falsely block a model download', () {
      const unknownStorage = DeviceCapabilities(
        totalRamMb: 4096,
        availableRamMb: 2048,
        freeStorageMb: 0,
        hasReliableRam: true,
        hasReliableStorage: false,
      );
      final model = OfflineModelRegistry.byId('qwen2_5_coder_7b_q4km')!;
      expect(unknownStorage.canDownload(model), isTrue);
      expect(unknownStorage.summary, contains('storage unknown'));
    });

    test('measured zero storage blocks a download', () {
      const noStorage = DeviceCapabilities(
        totalRamMb: 4096,
        availableRamMb: 2048,
        freeStorageMb: 0,
        hasReliableRam: true,
        hasReliableStorage: true,
      );
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      expect(noStorage.canDownload(model), isFalse);
      expect(noStorage.summary, contains('0.0 GB free'));
    });

    test('summary degrades gracefully without RAM/measurements', () {
      const unknown = DeviceCapabilities(
        totalRamMb: 0,
        availableRamMb: 0,
        freeStorageMb: 0,
        hasReliableRam: false,
      );
      expect(unknown.summary, isNotEmpty);
      expect(unknown.summary, contains('unknown'));
    });
  });

  // -------------------------------------------------------------------------
  group('DeviceCapabilityService', () {
    test('forced capabilities are returned verbatim', () async {
      const forced = DeviceCapabilities(
        totalRamMb: 6144,
        availableRamMb: 4096,
        freeStorageMb: 20000,
        hasReliableRam: true,
      );
      final service = DeviceCapabilityService(forced: forced);
      final read = await service.read();
      expect(read.totalRamMb, 6144);
      expect(read.ramBudgetMb, 3072);
    });

    test('probes without throwing on the host platform', () async {
      // On CI/Linux the /proc probe may or may not resolve, but it must never
      // throw and must always yield a usable object.
      final service = DeviceCapabilityService();
      final caps = await service.read();
      expect(caps.freeStorageMb, greaterThanOrEqualTo(0));
      expect(caps.summary, isNotEmpty);
      service.invalidate();
      expect((await service.read()).summary, isNotEmpty);
    });
  });

  // -------------------------------------------------------------------------
  group('OfflineModelManager', () {
    test('refresh returns an empty list for a fresh directory', () async {
      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      expect(await manager.refresh(), isEmpty);
      expect(manager.installedFileNames, isEmpty);
    });

    test('refresh only lists .gguf files', () async {
      final dir = Directory('${tempDir.path}/models');
      await dir.create(recursive: true);
      await File('${dir.path}/a.gguf').writeAsBytes([1, 2, 3]);
      await File('${dir.path}/notes.txt').writeAsString('ignore me');
      await File('${dir.path}/b.part').writeAsBytes([1]);

      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      final listed = await manager.refresh();
      expect(listed, ['a.gguf']);
    });

    test('download writes the file, reports progress and cleans up .part',
        () async {
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      final chunks = [
        List<int>.filled(512, 7),
        List<int>.filled(512, 8),
      ];
      final manager = OfflineModelManager(
        client: _streamingClient(chunks),
        modelsDirectory: tempDir,
      );

      final seen = <DownloadProgress>[];
      manager.addListener(() {
        final p = manager.progress;
        if (p != null) seen.add(p);
      });

      final path = await manager.download(model);
      final file = File(path);

      expect(await file.exists(), isTrue);
      expect(await file.length(), 1024);
      expect(await File('$path.part').exists(), isFalse);
      expect(await manager.isInstalled(model), isTrue);
      expect(manager.installedFileNames, contains(model.fileName));

      // Progress must be reported and monotonically increasing.
      expect(seen, isNotEmpty);
      expect(seen.last.receivedBytes, 1024);
      expect(seen.last.fraction, 1.0);
      for (var i = 1; i < seen.length; i++) {
        expect(seen[i].receivedBytes,
            greaterThanOrEqualTo(seen[i - 1].receivedBytes));
      }
      expect(manager.isBusy, isFalse);
      expect(manager.activeDownloadId, isNull);
    });

    test('download surfaces a non-200 status and leaves no file behind',
        () async {
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      final manager = OfflineModelManager(
        client: _clientReturning(const [1, 2], status: 404),
        modelsDirectory: tempDir,
      );

      await expectLater(
        manager.download(model),
        throwsA(isA<ModelLibraryException>().having(
          (e) => e.message,
          'message',
          contains('404'),
        )),
      );

      expect(await manager.isInstalled(model), isFalse);
      expect(manager.isBusy, isFalse);
    });

    test('download surfaces a network failure and resets state', () async {
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      final manager = OfflineModelManager(
        client: _clientReturning(const [], throwOnSend: true),
        modelsDirectory: tempDir,
      );

      await expectLater(
        manager.download(model),
        throwsA(isA<ModelLibraryException>()),
      );
      expect(manager.isBusy, isFalse);
      expect(manager.progress, isNull);
    });

    test('a zero-byte download is rejected rather than marked installed',
        () async {
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      // The server advertises a size but sends nothing.
      final manager = OfflineModelManager(
        client: _clientReturning(const [], contentLength: 4096),
        modelsDirectory: tempDir,
      );

      await expectLater(
        manager.download(model),
        throwsA(isA<ModelLibraryException>()),
      );
      expect(await manager.isInstalled(model), isFalse);
    });

    test('a stale .part file is never reported as installed', () async {
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      final dir = Directory('${tempDir.path}/models');
      await dir.create(recursive: true);
      await File('${dir.path}/${model.fileName}.part').writeAsBytes([1, 2, 3]);

      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      await manager.refresh();
      expect(await manager.isInstalled(model), isFalse);
    });

    test('importFromPath copies a GGUF into the library', () async {
      final source = File('${tempDir.path}/downloaded.gguf');
      await source.writeAsBytes(List<int>.filled(2048, 3));

      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      final saved = await manager.importFromPath(source.path);

      expect(File(saved).existsSync(), isTrue);
      expect(saved, contains('downloaded.gguf'));
      expect(manager.installedFileNames, contains('downloaded.gguf'));
      // The original file must be left in place.
      expect(await source.exists(), isTrue);
    });

    test('importFromPath rejects a non-GGUF file with a clear message',
        () async {
      final source = File('${tempDir.path}/model.bin');
      await source.writeAsBytes([1, 2, 3]);

      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );

      await expectLater(
        manager.importFromPath(source.path),
        throwsA(isA<ModelLibraryException>().having(
          (e) => e.message,
          'message',
          contains('.gguf'),
        )),
      );
    });

    test('importFromPath reports a missing file', () async {
      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      await expectLater(
        manager.importFromPath('${tempDir.path}/ghost.gguf'),
        throwsA(isA<ModelLibraryException>()),
      );
    });

    test('delete removes the file and records the new state', () async {
      final source = File('${tempDir.path}/gone.gguf');
      await source.writeAsBytes([1, 2, 3]);

      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      final saved = await manager.importFromPath(source.path);
      expect(manager.installedFileNames, contains('gone.gguf'));

      await manager.deletePath(saved);
      expect(File(saved).existsSync(), isFalse);
      expect(manager.installedFileNames, isNot(contains('gone.gguf')));
    });

    test('delete of a catalogue model removes it and any .part sibling',
        () async {
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );

      final path = await manager.pathFor(model);
      await File(path).writeAsBytes([9, 9, 9]);
      await File('$path.part').writeAsBytes([1]);
      await manager.refresh();
      expect(await manager.isInstalled(model), isTrue);

      await manager.delete(model);
      expect(File(path).existsSync(), isFalse);
      expect(File('$path.part').existsSync(), isFalse);
      expect(await manager.isInstalled(model), isFalse);
    });

    test('deleteAll clears the whole library', () async {
      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      final path = await manager.pathFor(
        OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!,
      );
      await File(path).writeAsBytes([1]);

      await manager.deleteAll();
      expect(manager.installedFileNames, isEmpty);
    });

    test('installedSize reports the on-disk length', () async {
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      expect(await manager.installedSize(model), isNull);

      await File(await manager.pathFor(model)).writeAsBytes(List.filled(300, 1));
      expect(await manager.installedSize(model), 300);
    });

    test('describeInstalled reports the directory and files', () async {
      final manager = OfflineModelManager(
        client: _clientReturning(const []),
        modelsDirectory: tempDir,
      );
      await manager.refresh();
      final decoded =
          jsonDecode(await manager.describeInstalled()) as Map<String, dynamic>;
      expect(decoded['installed'], isA<List>());
      expect(decoded['directory'], contains('models'));
    });

    test('a concurrent operation is rejected instead of corrupting state',
        () async {
      final model = OfflineModelRegistry.byId('tinyllama_1_1b_q4km')!;
      // A client that never completes keeps the first download in flight.
      final gate = Completer<void>();
      final manager = OfflineModelManager(
        client: MockClient((_) async {
          await gate.future;
          return http.Response.bytes(const [1], 200);
        }),
        modelsDirectory: tempDir,
      );

      final first = manager.download(model);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(manager.isBusy, isTrue);

      await expectLater(
        manager.download(model),
        throwsA(isA<ModelLibraryException>().having(
          (e) => e.message,
          'message',
          contains('already running'),
        )),
      );

      gate.complete();
      await first;
      expect(manager.isBusy, isFalse);
    });
  });

  // -------------------------------------------------------------------------
  group('Local provider in LlmService', () {
    tearDown(OfflineInference.resetEngine);

    test('runs the on-device engine and tags the response as local', () async {
      OfflineInference.setEngine(FakeOfflineEngine(
        reply: 'Plan: ship it\n```dart\nvoid main() {}\n```',
      ));

      final llm = LlmService(client: _clientReturning(const []));
      final res = await llm.generate(
        idea: 'Write a Dart main',
        settings: const AppSettings(
          mode: AgentMode.offline,
          provider: LlmProvider.local,
          offlineModelPath: '/models/qwen7b.gguf',
        ),
      );

      expect(res.source, 'local');
      expect(res.plan, isNotEmpty);
      expect(res.code, contains('void main()'));
    });

    test('no selected model gives actionable guidance naming the library',
        () async {
      OfflineInference.setEngine(FakeOfflineEngine());

      final llm = LlmService(client: _clientReturning(const []));
      await expectLater(
        llm.generate(
          idea: 'hi',
          settings: const AppSettings(
            mode: AgentMode.offline,
            provider: LlmProvider.local,
          ),
        ),
        throwsA(isA<LlmUnavailableException>().having(
          (e) => e.message,
          'message',
          allOf(contains('Model Library'), contains('Qwen2.5-Coder')),
        )),
      );
    });

    test('an unsupported runtime explains itself', () async {
      OfflineInference.setEngine(
        FakeOfflineEngine(supported: false),
      );

      final llm = LlmService(client: _clientReturning(const []));
      await expectLater(
        llm.generate(
          idea: 'hi',
          settings: const AppSettings(
            mode: AgentMode.offline,
            provider: LlmProvider.local,
            offlineModelPath: '/models/x.gguf',
          ),
        ),
        throwsA(isA<LlmUnavailableException>().having(
          (e) => e.message,
          'message',
          contains('not available'),
        )),
      );
    });

    test('a load failure surfaces the engine message', () async {
      OfflineInference.setEngine(FakeOfflineEngine(
        loadFailure: 'Not enough memory to run this model.',
      ));

      final llm = LlmService(client: _clientReturning(const []));
      await expectLater(
        llm.generate(
          idea: 'hi',
          settings: const AppSettings(
            mode: AgentMode.offline,
            provider: LlmProvider.local,
            offlineModelPath: '/models/x.gguf',
          ),
        ),
        throwsA(isA<LlmUnavailableException>().having(
          (e) => e.message,
          'message',
          contains('Not enough memory'),
        )),
      );
    });

    test('refuses to load a model that cannot fit the device RAM budget',
        () async {
      final engine = FakeOfflineEngine();
      OfflineInference.setEngine(engine);

      final llm = LlmService(client: _clientReturning(const []));
      llm.capabilityProbe = () => const DeviceCapabilities(
            totalRamMb: 2048,
            availableRamMb: 1024,
            freeStorageMb: 4096,
            hasReliableRam: true,
          );

      await expectLater(
        llm.generate(
          idea: 'hi',
          settings: const AppSettings(
            mode: AgentMode.offline,
            provider: LlmProvider.local,
            offlineModelPath: '/models/qwen7b.gguf',
            offlineModelId: 'qwen2_5_coder_7b_q4km',
          ),
        ),
        throwsA(isA<LlmUnavailableException>().having(
          (e) => e.message,
          'message',
          allOf(contains('smaller model'), contains('Qwen2.5-Coder')),
        )),
      );
      // The guard must fire BEFORE any native load is attempted.
      expect(engine.loadCalls, 0);
    });

    test('scales the context window down on a small-RAM device', () async {
      final engine = FakeOfflineEngine();
      OfflineInference.setEngine(engine);

      final llm = LlmService(client: _clientReturning(const []));
      llm.capabilityProbe = () => const DeviceCapabilities(
            totalRamMb: 4096,
            availableRamMb: 3072,
            freeStorageMb: 4096,
            hasReliableRam: true,
          );

      final res = await llm.generate(
        idea: 'hi',
        settings: const AppSettings(
          mode: AgentMode.offline,
          provider: LlmProvider.local,
          offlineModelPath: '/models/qwen15b.gguf',
          offlineModelId: 'qwen2_5_coder_1_5b_q4km',
          offlineModelContext: 8192,
        ),
      );

      expect(res.source, 'local');
      // 4 GB device caps the KV cache at a 4096 window even though the
      // setting (and the model) advertise 8192.
      expect(engine.lastNCtx, 4096);
    });

    test('keepModelLoaded=false frees the weights after generation', () async {
      final engine = FakeOfflineEngine();
      OfflineInference.setEngine(engine);

      final llm = LlmService(client: _clientReturning(const []));

      final res = await llm.generate(
        idea: 'hi',
        settings: const AppSettings(
          mode: AgentMode.offline,
          provider: LlmProvider.local,
          offlineModelPath: '/models/x.gguf',
          keepModelLoaded: false,
        ),
      );

      expect(res.source, 'local');
      expect(engine.loadCalls, 1);
      expect(engine.loadedModelPath, isNull); // unloaded after the reply
    });

    test('unknown RAM never blocks a local model load', () async {
      final engine = FakeOfflineEngine();
      OfflineInference.setEngine(engine);

      final llm = LlmService(client: _clientReturning(const []));
      llm.capabilityProbe = () => const DeviceCapabilities(
            totalRamMb: 0,
            availableRamMb: 0,
            freeStorageMb: 4096,
            hasReliableRam: false,
          );

      final res = await llm.generate(
        idea: 'hi',
        settings: const AppSettings(
          mode: AgentMode.offline,
          provider: LlmProvider.local,
          offlineModelPath: '/models/x.gguf',
          offlineModelId: 'qwen2_5_coder_7b_q4km',
          offlineModelContext: 8192,
        ),
      );

      expect(res.source, 'local');
      expect(engine.lastNCtx, 8192); // unconstrained when RAM is unknown
    });

    test('an empty model reply is reported rather than shown as blank output',
        () async {
      OfflineInference.setEngine(FakeOfflineEngine(emptyReply: true));

      final llm = LlmService(client: _clientReturning(const []));
      await expectLater(
        llm.generate(
          idea: 'hi',
          settings: const AppSettings(
            mode: AgentMode.offline,
            provider: LlmProvider.local,
            offlineModelPath: '/models/x.gguf',
          ),
        ),
        throwsA(isA<LlmUnavailableException>().having(
          (e) => e.message,
          'message',
          contains('empty response'),
        )),
      );
    });

    test('the model is loaded only once across repeated prompts', () async {
      final engine = FakeOfflineEngine();
      OfflineInference.setEngine(engine);

      final llm = LlmService(client: _clientReturning(const []));
      const settings = AppSettings(
        mode: AgentMode.offline,
        provider: LlmProvider.local,
        offlineModelPath: '/models/qwen.gguf',
      );

      await llm.generate(idea: 'one', settings: settings);
      await llm.generate(idea: 'two', settings: settings);
      expect(engine.loadCalls, 1);
    });

    test('a cloud provider offline with a model attached degrades gracefully',
        () async {
      // The user did not pick the Local provider; they are simply offline with
      // a model attached, so the built-in generator must take over rather than
      // failing the whole prompt.
      OfflineInference.setEngine(FakeOfflineEngine(loadFailure: 'boom'));

      final llm = LlmService(client: _clientReturning(const []));
      final res = await llm.generate(
        idea: 'Build a notes app',
        settings: const AppSettings(
          mode: AgentMode.offline,
          provider: LlmProvider.gemini,
          offlineModelPath: '/models/qwen.gguf',
        ),
      );

      expect(res.source, 'offline');
      expect(res.plan, isNotEmpty);
    });

    test('streamLocal streams pieces from the engine', () async {
      OfflineInference.setEngine(FakeOfflineEngine(reply: 'alpha beta gamma'));

      final llm = LlmService(client: _clientReturning(const []));
      final pieces = await llm
          .streamLocal(
            const AppSettings(
              mode: AgentMode.offline,
              provider: LlmProvider.local,
              offlineModelPath: '/models/qwen.gguf',
            ),
            'hello',
          )
          .toList();

      expect(pieces, isNotEmpty);
      expect(pieces.join(), contains('alpha'));
      expect(pieces.join(), contains('gamma'));
    });

    test('streamLocal without a model throws a clear error', () async {
      OfflineInference.setEngine(FakeOfflineEngine());
      final llm = LlmService(client: _clientReturning(const []));

      await expectLater(
        llm
            .streamLocal(
              const AppSettings(
                mode: AgentMode.offline,
                provider: LlmProvider.local,
              ),
              'hello',
            )
            .toList(),
        throwsA(isA<LlmUnavailableException>()),
      );
    });
  });

  // -------------------------------------------------------------------------
  group('Local provider settings', () {
    test('local does not require an API key', () {
      expect(LlmProvider.local.requiresApiKey, isFalse);
      expect(LlmProvider.gemini.requiresApiKey, isTrue);
      expect(LlmProvider.local.label, 'Local / Offline');
    });

    test('local round-trips through JSON', () {
      const settings = AppSettings(
        provider: LlmProvider.local,
        offlineModelId: 'qwen2_5_coder_7b_q4km',
        offlineModelPath: '/models/qwen.gguf',
        offlineModelContext: 8192,
        keepModelLoaded: false,
      );

      final restored = AppSettings.fromJson(settings.toJson());
      expect(restored.provider, LlmProvider.local);
      expect(restored.offlineModelId, 'qwen2_5_coder_7b_q4km');
      expect(restored.offlineModelPath, '/models/qwen.gguf');
      expect(restored.offlineModelContext, 8192);
      expect(restored.keepModelLoaded, isFalse);
      expect(restored, settings);
    });

    test('hasOfflineModel reflects either an id or a path', () {
      expect(const AppSettings().hasOfflineModel, isFalse);
      expect(const AppSettings(offlineModelId: 'x').hasOfflineModel, isTrue);
      expect(const AppSettings(offlineModelPath: '/m/a.gguf').hasOfflineModel,
          isTrue);
    });

    test('context length is clamped to a sane range', () {
      expect(const AppSettings().copyWith(offlineModelContext: 1)
          .offlineModelContext, 512);
      expect(const AppSettings().copyWith(offlineModelContext: 999999)
          .offlineModelContext, 32768);
    });

    test('an older settings payload without offline keys still loads', () {
      // Settings written before the offline model existed must not break.
      final restored = AppSettings.fromJson(const {
        'mode': 'online',
        'provider': 'gemini',
        'apiKey': 'k',
        'themeMode': 'dark',
        'scoreThreshold': 70,
        'onboardingDone': true,
      });
      expect(restored.provider, LlmProvider.gemini);
      expect(restored.hasOfflineModel, isFalse);
      expect(restored.offlineModelContext, 4096);
    });
  });
}
