import 'package:flutter/material.dart';

/// Operating mode of the Cortex agent.
enum AgentMode { online, offline, auto }

/// Supported LLM providers matching the services architecture.
///
/// [local] runs an on-device GGUF model through the bundled llama.cpp build and
/// needs neither a network connection nor an API key.
enum LlmProvider { gemini, openai, claude, openRouter, deepseek, local }

/// Presentation helpers for the provider picker.
extension LlmProviderInfo on LlmProvider {
  /// Human-readable provider name.
  String get label {
    switch (this) {
      case LlmProvider.gemini:
        return 'Gemini';
      case LlmProvider.openai:
        return 'GPT (OpenAI)';
      case LlmProvider.claude:
        return 'Claude (Anthropic)';
      case LlmProvider.openRouter:
        return 'OpenRouter';
      case LlmProvider.deepseek:
        return 'DeepSeek';
      case LlmProvider.local:
        return 'Local / Offline';
    }
  }

  /// True when the provider needs an API key before it can be used.
  bool get requiresApiKey => this != LlmProvider.local;
}

/// Default values for the optional minimemory integration.
class MemoryDefaults {
  /// The Python service runs on the same device (Termux), so localhost is
  /// the correct default on Android.
  static const String endpoint = 'http://127.0.0.1:8765';
}

/// Local settings model with type safety, value validation, and equality checks.
@immutable
class AppSettings {
  final AgentMode mode;
  final LlmProvider provider;
  /// Gemini's key is kept under the legacy name for backwards compatibility.
  ///
  /// Cloud providers must never share a key field. Older releases stored one
  /// generic value here, which made a Gemini key appear when the user selected
  /// another provider.
  final String apiKey;
  final String openAiApiKey;
  final String openRouterApiKey;
  final String deepSeekApiKey;
  final String claudeApiKey;
  final ThemeMode themeMode;
  final int scoreThreshold;
  final bool onboardingDone;

  /// Catalogue id of the selected offline model, e.g. `qwen2_5_coder_7b_q4km`.
  final String? offlineModelId;

  /// Absolute path of the selected GGUF file, or null when none is chosen.
  final String? offlineModelPath;

  /// Context window used when loading the offline model.
  final int offlineModelContext;

  /// Whether the offline model should be kept resident between prompts instead
  /// of being unloaded to free RAM.
  final bool keepModelLoaded;

  /// Whether prompts should be enriched with local minimemory context.
  /// Memory is fully optional: when disabled or unavailable, Cortex runs
  /// exactly as before.
  final bool memoryEnabled;

  /// URL of the local minimemory HTTP service (Termux, same device).
  final String memoryEndpoint;

  const AppSettings({
    this.mode = AgentMode.auto,
    this.provider = LlmProvider.gemini,
    this.apiKey = '',
    this.openAiApiKey = '',
    this.openRouterApiKey = '',
    this.deepSeekApiKey = '',
    this.claudeApiKey = '',
    this.themeMode = ThemeMode.dark,
    this.scoreThreshold = 80,
    this.onboardingDone = false,
    this.offlineModelId,
    this.offlineModelPath,
    this.offlineModelContext = 4096,
    this.keepModelLoaded = true,
    this.memoryEnabled = false,
    this.memoryEndpoint = MemoryDefaults.endpoint,
  });

  /// True when an offline model has been chosen and can be attached to prompts.
  bool get hasOfflineModel =>
      (offlineModelPath ?? '').isNotEmpty || (offlineModelId ?? '').isNotEmpty;

  /// Returns only the key belonging to [provider].
  ///
  /// The old `apiKey` field is intentionally used for Gemini only. Falling
  /// back to it for every provider was the source of the stale-key bug in the
  /// Settings screen and could also send the wrong credential over the wire.
  String apiKeyFor(LlmProvider provider) {
    switch (provider) {
      case LlmProvider.gemini:
        return apiKey;
      case LlmProvider.openai:
        return openAiApiKey;
      case LlmProvider.claude:
        return claudeApiKey;
      case LlmProvider.openRouter:
        return openRouterApiKey;
      case LlmProvider.deepseek:
        return deepSeekApiKey;
      case LlmProvider.local:
        return '';
    }
  }

  /// Returns a copy of [AppSettings] with updated fields.
  AppSettings copyWith({
    AgentMode? mode,
    LlmProvider? provider,
    String? apiKey,
    String? openAiApiKey,
    String? openRouterApiKey,
    String? deepSeekApiKey,
    String? claudeApiKey,
    ThemeMode? themeMode,
    int? scoreThreshold,
    bool? onboardingDone,
    String? offlineModelId,
    String? offlineModelPath,
    bool clearOfflineModelId = false,
    bool clearOfflineModelPath = false,
    int? offlineModelContext,
    bool? keepModelLoaded,
    bool? memoryEnabled,
    String? memoryEndpoint,
  }) {
    return AppSettings(
      mode: mode ?? this.mode,
      provider: provider ?? this.provider,
      apiKey: apiKey ?? this.apiKey,
      openAiApiKey: openAiApiKey ?? this.openAiApiKey,
      openRouterApiKey: openRouterApiKey ?? this.openRouterApiKey,
      deepSeekApiKey: deepSeekApiKey ?? this.deepSeekApiKey,
      claudeApiKey: claudeApiKey ?? this.claudeApiKey,
      themeMode: themeMode ?? this.themeMode,
      scoreThreshold: (scoreThreshold ?? this.scoreThreshold).clamp(0, 100),
      onboardingDone: onboardingDone ?? this.onboardingDone,
      offlineModelId: clearOfflineModelId ? null : (offlineModelId ?? this.offlineModelId),
      offlineModelPath: clearOfflineModelPath ? null : (offlineModelPath ?? this.offlineModelPath),
      offlineModelContext: (offlineModelContext ?? this.offlineModelContext).clamp(512, 32768),
      keepModelLoaded: keepModelLoaded ?? this.keepModelLoaded,
      memoryEnabled: memoryEnabled ?? this.memoryEnabled,
      memoryEndpoint: memoryEndpoint ?? this.memoryEndpoint,
    );
  }

  /// Converts settings to JSON map for local storage.
  Map<String, dynamic> toJson({bool includeSecrets = true}) => {
        'mode': mode.name,
        'provider': provider.name,
        if (includeSecrets) ...{
          'apiKey': apiKey,
          'openAiApiKey': openAiApiKey,
          'openRouterApiKey': openRouterApiKey,
          'deepSeekApiKey': deepSeekApiKey,
          'claudeApiKey': claudeApiKey,
        },
        'themeMode': themeMode.name,
        'scoreThreshold': scoreThreshold,
        'onboardingDone': onboardingDone,
        'offlineModelId': offlineModelId,
        'offlineModelPath': offlineModelPath,
        'offlineModelContext': offlineModelContext,
        'keepModelLoaded': keepModelLoaded,
        'memoryEnabled': memoryEnabled,
        'memoryEndpoint': memoryEndpoint,
      };

  /// Constructs [AppSettings] safely from JSON with defensive fallbacks.
  factory AppSettings.fromJson(Map<String, dynamic> json) {
    final rawMode = json['mode']?.toString().toLowerCase();
    final rawProvider = json['provider']?.toString().toLowerCase();
    final rawTheme = json['themeMode']?.toString().toLowerCase();
    final rawScore = json['scoreThreshold'];
    final rawContext = json['offlineModelContext'];

    return AppSettings(
      mode: AgentMode.values.firstWhere(
        (m) => m.name.toLowerCase() == rawMode,
        orElse: () => AgentMode.auto,
      ),
      provider: LlmProvider.values.firstWhere(
        (p) => p.name.toLowerCase() == rawProvider,
        orElse: () => LlmProvider.gemini,
      ),
      apiKey: json['apiKey']?.toString() ?? '',
      openAiApiKey: json['openAiApiKey']?.toString() ?? '',
      openRouterApiKey: json['openRouterApiKey']?.toString() ?? '',
      deepSeekApiKey: json['deepSeekApiKey']?.toString() ?? '',
      claudeApiKey: json['claudeApiKey']?.toString() ?? '',
      themeMode: ThemeMode.values.firstWhere(
        (t) => t.name.toLowerCase() == rawTheme,
        orElse: () => ThemeMode.dark,
      ),
      scoreThreshold: (rawScore is int ? rawScore : 80).clamp(0, 100),
      onboardingDone: json['onboardingDone'] as bool? ?? false,
      offlineModelId: json['offlineModelId']?.toString(),
      offlineModelPath: json['offlineModelPath']?.toString(),
      offlineModelContext:
          (rawContext is int ? rawContext : 4096).clamp(512, 32768),
      keepModelLoaded: json['keepModelLoaded'] as bool? ?? true,
      memoryEnabled: json['memoryEnabled'] as bool? ?? false,
      memoryEndpoint: json['memoryEndpoint']?.toString().trim().isNotEmpty == true
          ? json['memoryEndpoint'].toString()
          : MemoryDefaults.endpoint,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AppSettings &&
          runtimeType == other.runtimeType &&
          mode == other.mode &&
          provider == other.provider &&
          apiKey == other.apiKey &&
          openAiApiKey == other.openAiApiKey &&
          openRouterApiKey == other.openRouterApiKey &&
          deepSeekApiKey == other.deepSeekApiKey &&
          claudeApiKey == other.claudeApiKey &&
          themeMode == other.themeMode &&
          scoreThreshold == other.scoreThreshold &&
          onboardingDone == other.onboardingDone &&
          offlineModelId == other.offlineModelId &&
          offlineModelPath == other.offlineModelPath &&
          offlineModelContext == other.offlineModelContext &&
          keepModelLoaded == other.keepModelLoaded &&
          memoryEnabled == other.memoryEnabled &&
          memoryEndpoint == other.memoryEndpoint;

  @override
  int get hashCode =>
      mode.hashCode ^
      provider.hashCode ^
      apiKey.hashCode ^
      openAiApiKey.hashCode ^
      openRouterApiKey.hashCode ^
      deepSeekApiKey.hashCode ^
      claudeApiKey.hashCode ^
      themeMode.hashCode ^
      scoreThreshold.hashCode ^
      onboardingDone.hashCode ^
      offlineModelId.hashCode ^
      offlineModelPath.hashCode ^
      offlineModelContext.hashCode ^
      keepModelLoaded.hashCode ^
      memoryEnabled.hashCode ^
      memoryEndpoint.hashCode;
}
