import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_settings.dart';
import '../models/chat_message.dart';

/// Persists settings and chat history locally (offline-first) with cached instance access
/// and background isolate parsing for high-performance I/O.
class StorageService {
  static const _kSettings = 'cortex_settings';
  static const _kChatHistory = 'cortex_chat_history';
  static const int _maxStoredMessages = 200; // Prevents unbounded growth jank

  SharedPreferences? _prefsCache;

  /// API credentials are secrets, not ordinary preferences. They are stored
  /// in the platform secure store (Keychain/Keystore/Windows credential
  /// protection where supported).
  final FlutterSecureStorage _secureStorage;

  StorageService({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  /// Returns a cached SharedPreferences instance to reduce async lookup overhead.
  Future<SharedPreferences> get _prefs async {
    _prefsCache ??= await SharedPreferences.getInstance();
    return _prefsCache!;
  }

  /// Loads saved app settings from local storage.
  Future<AppSettings> loadSettings() async {
    try {
      final prefs = await _prefs;
      final raw = prefs.getString(_kSettings);
      if (raw == null || raw.isEmpty) return const AppSettings();

      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        var settings = AppSettings.fromJson(decoded);

        // Migrate credentials from older plaintext SharedPreferences builds
        // into secure storage once, then they are no longer written there.
        final secure = await _readSecrets();
        final migrated = await _migrateMissingSecrets(decoded, secure);
        if (migrated.values.any((value) => value.isNotEmpty)) {
          settings = settings.copyWith(
            apiKey: migrated['gemini'] ?? settings.apiKey,
            openAiApiKey: migrated['openai'] ?? settings.openAiApiKey,
            openRouterApiKey:
                migrated['openRouter'] ?? settings.openRouterApiKey,
            deepSeekApiKey: migrated['deepseek'] ?? settings.deepSeekApiKey,
            claudeApiKey: migrated['claude'] ?? settings.claudeApiKey,
          );
          // Remove legacy plaintext credentials immediately after migration.
          await prefs.setString(
            _kSettings,
            jsonEncode(settings.toJson(includeSecrets: false)),
          );
        }
        return settings;
      }
    } catch (e) {
      _log('StorageService: Failed to load settings ($e)');
    }
    return const AppSettings();
  }

  /// Saves app settings to disk asynchronously.
  ///
  /// Returns false when persistence did not complete, so a caller can report the
  /// failure instead of assuming the change survived a restart. Credentials live
  /// in the platform secure store; a write failure there must not be swallowed,
  /// otherwise a "saved" key is silently lost on the next launch.
  Future<bool> saveSettings(AppSettings settings) async {
    SharedPreferences prefs;
    try {
      prefs = await _prefs;
    } catch (e) {
      _log('StorageService: Could not open preferences: $e');
      return false;
    }

    final raw = jsonEncode(settings.toJson(includeSecrets: false));
    final saved = await prefs.setString(_kSettings, raw) ?? false;

    var secretsOk = true;
    for (final entry in {
      'gemini': settings.apiKey,
      'openai': settings.openAiApiKey,
      'openRouter': settings.openRouterApiKey,
      'deepseek': settings.deepSeekApiKey,
      'claude': settings.claudeApiKey,
    }.entries) {
      if (!await _writeSecret(entry.key, entry.value)) secretsOk = false;
    }
    if (!secretsOk) {
      // The settings payload is on disk but a credential was not. Surface this:
      // the UI must not claim the key was stored when it was not.
      _log('StorageService: settings written but one or more credentials '
          'could not be stored securely');
    }
    return saved && secretsOk;
  }

  static const _secretKeys = {
    'gemini': 'cortex_secret_gemini',
    'openai': 'cortex_secret_openai',
    'openRouter': 'cortex_secret_openrouter',
    'deepseek': 'cortex_secret_deepseek',
    'claude': 'cortex_secret_claude',
  };

  Future<Map<String, String>> _readSecrets() async {
    final result = <String, String>{};
    for (final entry in _secretKeys.entries) {
      try {
        result[entry.key] =
            (await _secureStorage.read(key: entry.value)) ?? '';
      } catch (e) {
        _log('Secure storage read failed for ${entry.key}: $e');
        result[entry.key] = '';
      }
    }
    return result;
  }

  Future<Map<String, String>> _migrateMissingSecrets(
    Map<String, dynamic> decoded,
    Map<String, String> current,
  ) async {
    final values = Map<String, String>.from(current);
    final legacy = <String, String>{
      'gemini': decoded['apiKey']?.toString() ?? '',
      'openai': decoded['openAiApiKey']?.toString() ?? '',
      'openRouter': decoded['openRouterApiKey']?.toString() ?? '',
      'deepseek': decoded['deepSeekApiKey']?.toString() ?? '',
      'claude': decoded['claudeApiKey']?.toString() ?? '',
    };
    for (final entry in legacy.entries) {
      if ((values[entry.key] ?? '').isEmpty && entry.value.isNotEmpty) {
        await _writeSecret(entry.key, entry.value);
        values[entry.key] = entry.value;
      }
    }
    return values;
  }


  /// Writes one credential. Returns false when the secure store rejected it.
  ///
  /// This used to swallow every error, which let `saveSettings` report success
  /// while the key was silently dropped - the user typed a key, saw "saved",
  /// and lost it on the next launch.
  Future<bool> _writeSecret(String name, String value) async {
    final key = _secretKeys[name];
    if (key == null) return false;
    try {
      if (value.trim().isEmpty) {
        await _secureStorage.delete(key: key);
      } else {
        await _secureStorage.write(key: key, value: value.trim());
      }
      return true;
    } catch (e) {
      _log('Secure storage write failed for $name: $e');
      return false;
    }
  }

  /// Loads stored chat history safely without crashing on corrupted records.
  Future<List<ChatMessage>> loadChatHistory() async {
    try {
      final prefs = await _prefs;
      final raw = prefs.getString(_kChatHistory);
      if (raw == null || raw.isEmpty) return [];

      // Offload JSON decoding to a background isolate if payload is large
      if (raw.length > 50000) {
        return await compute(_parseChatHistoryIsolate, raw);
      }

      return _parseChatHistoryIsolate(raw);
    } catch (e) {
      _log('StorageService: Failed to load chat history ($e)');
      return [];
    }
  }

  /// Saves chat history to local disk, trimming excess messages to preserve performance.
  Future<bool> saveChatHistory(List<ChatMessage> messages) async {
    try {
      final prefs = await _prefs;

      // Cap stored history length to prevent performance degradation
      final trimmed = messages.length > _maxStoredMessages
          ? messages.sublist(messages.length - _maxStoredMessages)
          : messages;

      // Encode large payloads off the UI main thread using isolate execution
      final raw = trimmed.length > 50
          ? await compute(_encodeChatHistoryIsolate, trimmed)
          : _encodeChatHistoryIsolate(trimmed);

      return await prefs.setString(_kChatHistory, raw);
    } catch (e) {
      _log('StorageService: Failed to save chat history ($e)');
      return false;
    }
  }

  /// Clears stored chat history from persistent storage.
  Future<bool> clearChatHistory() async {
    try {
      final prefs = await _prefs;
      return await prefs.remove(_kChatHistory);
    } catch (e) {
      _log('StorageService: Failed to clear chat history ($e)');
      return false;
    }
  }

  /// Debug-only logging so release builds stay silent.
  void _log(String message) {
    if (kDebugMode) debugPrint(message);
  }

  // Helper isolate function for parsing JSON in background threads
  static List<ChatMessage> _parseChatHistoryIsolate(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! List) return [];

    final messages = <ChatMessage>[];
    for (final item in decoded) {
      if (item is Map<String, dynamic>) {
        try {
          messages.add(ChatMessage.fromJson(item));
        } catch (_) {
          // Skip malformed individual records without failing the entire history
        }
      }
    }
    return messages;
  }

  // Helper isolate function for encoding ChatMessages into string format
  static String _encodeChatHistoryIsolate(List<ChatMessage> messages) {
    final listMap = messages.map((m) => m.toJson()).toList();
    return jsonEncode(listMap);
  }
}
