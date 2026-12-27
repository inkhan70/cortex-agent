import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';

import '../models/app_settings.dart';
import '../models/chat_message.dart';
import '../models/offline_model.dart';
import '../services/cortex_loop_engine.dart';
import '../services/device_capability_service.dart';
import '../services/llm_service.dart';
import '../screens/profile_screen.dart';
import '../services/memory_service.dart';
import '../services/offline_llm_service.dart';
import '../services/offline_model_manager.dart';
import '../services/platform_build_service.dart';
import '../services/storage_service.dart';

/// Central state manager controlling chat messaging, background AI agent loops,
/// setting persistence, network status, and extended multimodal action pipelines.
class AppController extends ChangeNotifier {
  final StorageService storage;
  final LlmService llm;
  late final CortexLoopEngine loop;

  /// Owns on-device model files (download / import / delete).
  final OfflineModelManager models;

  /// Probes RAM and storage so the Model Library can warn before a download.
  final DeviceCapabilityService capabilities;

  /// Explicit, non-LLM build orchestrator for Android/Windows/iOS/web/etc.
  final CortexBuildService buildService;

  /// Optional bridge to the local minimemory service (Termux). Never a
  /// hard dependency: every call degrades to a no-op when the service is
  /// down, and prompts flow to the LLM unchanged.
  late final MemoryService memory;

  AppSettings _settings = const AppSettings();
  AppSettings get settings => _settings;

  List<ChatMessage> _messages = [];
  List<ChatMessage> get messages => List.unmodifiable(_messages);

  bool _loading = true;
  bool get loading => _loading;

  bool _online = true;
  bool get online => _online;

  bool _isProcessingPrompt = false;
  bool get isProcessingPrompt => _isProcessingPrompt;

  // Extended Feature State flags (Screenshots / Multimodal Sheet Actions)
  bool _personalIntelligence = true;
  bool get personalIntelligence => _personalIntelligence;

  String _activeActionStatus = '';
  String get activeActionStatus => _activeActionStatus;

  /// Monotonic counter guaranteeing unique message identifiers even when
  /// several messages are created inside the same microsecond.
  int _idCounter = 0;
  String _nextId(String tag) => '${DateTime.now().microsecondsSinceEpoch}_${_idCounter++}_$tag';

  AppController({
    StorageService? storage,
    LlmService? llm,
    OfflineModelManager? models,
    DeviceCapabilityService? capabilities,
    CortexBuildService? buildService,
  })  : storage = storage ?? StorageService(),
        llm = llm ?? LlmService(),
        models = models ?? OfflineModelManager(),
        capabilities = capabilities ?? DeviceCapabilityService(),
        buildService = buildService ?? const CortexBuildService() {
    memory = MemoryService(endpoint: _settings.memoryEndpoint);
    loop = CortexLoopEngine(
      llm: this.llm,
      threshold: _settings.scoreThreshold,
      memory: memory,
    );

    // The LLM service refuses local models that cannot fit the measured RAM
    // budget and scales their context window to the device (anti-hang guard).
    this.llm.capabilityProbe = () => this.capabilities.cached;

    loop.addListener(_onLoopEngineChanged);
    // `this.` is required here: the constructor parameter `models` would
    // otherwise shadow the (non-null) field inside the constructor body.
    this.models.addListener(_onLoopEngineChanged);
  }

  void _onLoopEngineChanged() {
    notifyListeners();
  }

  Future<void> init() async {
    _loading = true;
    notifyListeners();

    try {
      _settings = await storage.loadSettings();
      _syncEngineSettings(_settings);

      _messages = await storage.loadChatHistory();
      _online = await llm.hasNetwork();

      // Drop a stale selection pointing at a model the user has since deleted,
      // otherwise the first prompt would fail with a confusing load error.
      await models.refresh();
      await capabilities.read(forceRefresh: true);
      await _pruneMissingOfflineSelection();
    } catch (e) {
      _log('init error: $e');
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// Clears [AppSettings.offlineModelPath] when the file no longer exists.
  Future<void> _pruneMissingOfflineSelection() async {
    final path = _settings.offlineModelPath;
    if (path == null || path.isEmpty) return;
    if (await File(path).exists()) return;

    _log('selected offline model is gone: $path');
    await updateSettings(_settings.copyWith(
      clearOfflineModelPath: true,
      clearOfflineModelId: true,
    ));
  }

  /// The catalogue entry for the selected offline model, when known.
  OfflineModel? get selectedOfflineModel {
    final id = _settings.offlineModelId;
    if (id == null || id.isEmpty) return null;
    return OfflineModelRegistry.byId(id);
  }

  /// Makes [model] the active on-device model and switches the provider to it.
  ///
  /// The path is resolved from the models directory, so this works for both
  /// downloaded catalogue entries and imported files.
  Future<void> selectOfflineModel(OfflineModel model) async {
    final path = await models.pathFor(model);
    await updateSettings(_settings.copyWith(
      offlineModelId: model.id,
      offlineModelPath: path,
      offlineModelContext: model.contextLength,
      provider: LlmProvider.local,
      mode: AgentMode.auto,
    ));
    _activeActionStatus = '${model.displayName} selected for offline use';
    notifyListeners();
  }

  /// Selects a GGUF that is already on disk (e.g. imported by path).
  Future<void> selectOfflineModelPath(String path, {String? displayName}) async {
    final known = OfflineModelRegistry.byFileName(path.split('/').last);
    await updateSettings(_settings.copyWith(
      offlineModelPath: path,
      offlineModelId: known?.id,
      offlineModelContext: known?.contextLength,
      provider: LlmProvider.local,
      mode: AgentMode.auto,
    ));
    _activeActionStatus = '${displayName ?? path.split('/').last} selected for offline use';
    notifyListeners();
  }

  /// Detaches the on-device model and returns the provider to a cloud default.
  Future<void> clearOfflineModel() async {
    await updateSettings(_settings.copyWith(
      clearOfflineModelPath: true,
      clearOfflineModelId: true,
      provider: LlmProvider.gemini,
    ));
    try {
      await OfflineInference.engine.unload();
    } catch (_) {
      // Best-effort: the selection is already cleared.
    }
    notifyListeners();
  }

  /// Short status line describing the active offline model.
  String get offlineStatus {
    final engine = OfflineInference.engine;
    if (!engine.isSupported) return engine.backendInfo;
    if (!_settings.hasOfflineModel) return 'No model selected';
    final model = selectedOfflineModel;
    if (model != null) return '${model.displayName} ready';
    return '${_settings.offlineModelPath?.split('/').last ?? 'model'} ready';
  }

  /// Returns false when the settings could not be persisted.
  ///
  /// `saveSettings` was previously awaited and its result discarded, so a
  /// failed write still showed the UI as saved and left the old values on disk.
  /// In-memory state is kept regardless: throwing here would roll the UI back to
  /// the last persisted values and lose unsaved edits.
  Future<bool> updateSettings(AppSettings next) async {
    final wasLocal = _settings.provider == LlmProvider.local;
    _settings = next;
    _syncEngineSettings(next);

    final persisted = await storage.saveSettings(next);
    if (!persisted) {
      _log('settings were not persisted; they will not survive a restart');
    }

    // Leaving the Local provider must free the resident weights. On small
    // devices a model that silently stays in RAM is what makes the whole
    // phone crawl even though Cortex is "just using the cloud now".
    if (wasLocal && next.provider != LlmProvider.local) {
      try {
        await OfflineInference.engine.unload();
      } catch (_) {
        // Unload is best-effort; a failed free must not block a settings save.
      }
    }

    notifyListeners();
    return persisted;
  }

  void _syncEngineSettings(AppSettings settings) {
    loop.settings = settings;
    loop.threshold = settings.scoreThreshold;
    memory.configure(endpoint: settings.memoryEndpoint);
  }

  /// Explicit remember pathway: stores [content] in the local memory
  /// service. The endpoint chooses the best-fitting domain when [domain]
  /// is omitted. Returns false when the service is unavailable - callers
  /// should surface that without ever blocking the chat.
  Future<bool> rememberInMemory(String content, {String? domain}) =>
      memory.remember(content, domain: domain, source: 'user');

  /// Explicit Q&A remember pathway: stores a question/answer pair in the
  /// dedicated qna domain for later recall.
  Future<bool> rememberQnaInMemory(String question, String answer) =>
      memory.rememberQna(question, answer);

  Future<void> refreshNetwork() async {
    _online = await llm.hasNetwork();
    notifyListeners();
  }

  void togglePersonalIntelligence(bool value) {
    _personalIntelligence = value;
    notifyListeners();
  }

  /// Core conversational submission pipeline.
  ///
  /// This is a thin wrapper around [_executePrompt] used by UI surfaces that
  /// own their own busy indicator (e.g. the chat composer).
  Future<void> submitPrompt(String promptText) => _executePrompt(promptText);

  /// Runs the prompt through the Cortex Loop and appends the generated plan
  /// and code to the conversation.
  ///
  /// The guard lives here (not in [submitPrompt]) so that the Agent Actions
  /// pipelines can call it after claiming the busy flag without being able to
  /// deadlock themselves.
  Future<void> _executePrompt(String promptText) async {
    final text = promptText.trim();
    if (text.isEmpty || _isProcessingPrompt) return;

    _isProcessingPrompt = true;
    notifyListeners();

    // The service ignores this unless the user has opted in.
    unawaited(ProfileApi(_settings.memoryEndpoint).call('/profile/observe',
        {'text': text, 'offline': _settings.mode == AgentMode.offline}));

    final userMsg = ChatMessage(
      id: _nextId('user'),
      role: MessageRole.user,
      content: text,
      timestamp: DateTime.now(),
    );
    await addMessage(userMsg);

    try {
      final response = await loop.run(text);

      final agentPlanMsg = ChatMessage(
        id: _nextId('agent_plan'),
        role: MessageRole.assistant,
        content: response.plan,
        timestamp: DateTime.now(),
      );
      await addMessage(agentPlanMsg);

      if (response.code.isNotEmpty) {
        final agentCodeMsg = ChatMessage(
          id: _nextId('agent_code'),
          role: MessageRole.assistant,
          content: response.code,
          timestamp: DateTime.now(),
          isCode: true,
          codeLanguage: response.language,
        );
        await addMessage(agentCodeMsg);
      }
    } catch (e) {
      // Provider failures already carry an actionable, user-facing sentence
      // ("Missing Gemini API key\u2026", "No offline model is selected\u2026"), so they are
      // shown as-is. Anything else is unexpected and gets a generic prefix so a
      // raw stack trace never reaches the conversation.
      final content = e is LlmUnavailableException
          ? e.message
          : 'Error processing prompt: $e';
      final errorMsg = ChatMessage(
        id: _nextId('error'),
        role: MessageRole.system,
        content: content,
        timestamp: DateTime.now(),
      );
      await addMessage(errorMsg);
    } finally {
      _isProcessingPrompt = false;
      notifyListeners();
    }
  }

  /// Claims the processing slot for an Agent Action pipeline.
  /// Returns `false` when another request is already in flight.
  bool _claimAction() {
    if (_isProcessingPrompt) return false;
    _isProcessingPrompt = true;
    return true;
  }

  void _releaseAction() {
    _activeActionStatus = '';
    _isProcessingPrompt = false;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Action Handlers for bottom sheet functions
  // ---------------------------------------------------------------------------

  /// Triggers Deep Research mode: iterates through multi-step search and synthesis.
  Future<void> triggerDeepResearch(String topic) async {
    if (!_claimAction()) return;
    _activeActionStatus = 'Initializing Deep Research agent on "$topic"...';
    notifyListeners();

    try {
      final prompt = 'Perform deep research and generate a comprehensive technical report on: $topic. '
          'Personal Intelligence Context Enabled: $_personalIntelligence.';

      _isProcessingPrompt = false;
      await _executePrompt(prompt);
    } finally {
      _releaseAction();
    }
  }

  /// Triggers Canvas mode: builds slide outlines, structured documents, or app frames.
  Future<void> triggerCanvas(String topic) async {
    if (!_claimAction()) return;
    _activeActionStatus = 'Opening Canvas session for "$topic"...';
    notifyListeners();

    try {
      final prompt = 'Create a Canvas document and complete runnable application code for: $topic. '
          'Include a structured plan, slide breakdown, and full dart implementation.';

      _isProcessingPrompt = false;
      await _executePrompt(prompt);
    } finally {
      _releaseAction();
    }
  }

  /// Triggers Guided Learning mode: step-by-step interactive tutorial.
  Future<void> triggerGuidedLearning(String topic) async {
    if (!_claimAction()) return;
    _activeActionStatus = 'Building step-by-step learning path...';
    notifyListeners();

    try {
      final prompt = 'Provide a step-by-step guided learning path for: $topic. '
          'Break down into prerequisites, core concepts, hands-on code exercises, and verification checks.';

      _isProcessingPrompt = false;
      await _executePrompt(prompt);
    } finally {
      _releaseAction();
    }
  }

  /// Triggers Vision/Photo/Camera Analysis pipeline
  Future<void> triggerVisionAnalysis({required String promptText, String? imagePath}) async {
    if (!_claimAction()) return;
    _activeActionStatus = 'Analyzing image input...';
    notifyListeners();

    try {
      final fullPrompt = '[Vision Input Attached: ${imagePath ?? 'Camera Stream'}] $promptText';
      _isProcessingPrompt = false;
      await _executePrompt(fullPrompt);
    } finally {
      _releaseAction();
    }
  }


  /// Builds a selected platform using a fixed, typed target rather than an
  /// arbitrary command supplied by an LLM.
  Future<CortexBuildResult> buildTarget(
    CortexBuildTarget target, {
    bool release = true,
    String? workingDirectory,
  }) async {
    _activeActionStatus = 'Building ${target.label}…';
    notifyListeners();
    try {
      final result = await buildService.build(
        target,
        release: release,
        workingDirectory: workingDirectory,
      );
      _activeActionStatus = result.succeeded
          ? '${target.label} build completed'
          : '${target.label} build failed';
      return result;
    } finally {
      notifyListeners();
    }
  }

  Future<void> addMessage(ChatMessage message) async {
    _messages = [..._messages, message];
    notifyListeners();
    await storage.saveChatHistory(_messages);
  }

  Future<void> clearChat() async {
    _messages = [];
    await storage.clearChatHistory();
    notifyListeners();
  }

  @override
  void dispose() {
    loop.removeListener(_onLoopEngineChanged);
    models.removeListener(_onLoopEngineChanged);
    models.dispose();
    super.dispose();
  }

  /// Debug-only logging so release builds stay silent.
  void _log(String message) {
    if (kDebugMode) debugPrint('AppController: $message');
  }
}
