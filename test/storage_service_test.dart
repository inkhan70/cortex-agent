import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cortex_ai_agent/models/app_settings.dart';
import 'package:cortex_ai_agent/services/storage_service.dart';

import 'fakes/fake_secure_storage.dart';

/// A [FlutterSecureStorage] double that records calls and can be made to fail.
///
/// Real secure storage talks to platform channels (Keystore / Keychain) that do
/// not respond under `flutter test`, so every test here drives this fake.
class RecordingSecureStorage implements FlutterSecureStorage {
  final writes = <String>{};
  final deletes = <String>[];
  bool failWrite = false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw NoSuchMethodError.withInvocation(this, invocation);
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions = AndroidOptions.defaultOptions,
    LinuxOptions? lOptions = LinuxOptions.defaultOptions,
    WebOptions? webOptions = WebOptions.defaultOptions,
    MacOsOptions? mOptions = MacOsOptions.defaultOptions,
    WindowsOptions? wOptions = WindowsOptions.defaultOptions,
  }) async {
    if (failWrite) throw StateError('secure store unavailable');
    if (value == null) {
      writes.remove(key);
    } else {
      writes[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions = AndroidOptions.defaultOptions,
    LinuxOptions? lOptions = LinuxOptions.defaultOptions,
    WebOptions? webOptions = WebOptions.defaultOptions,
    MacOsOptions? mOptions = MacOsOptions.defaultOptions,
    WindowsOptions? wOptions = WindowsOptions.defaultOptions,
  }) async =>
      writes[key];

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions = AndroidOptions.defaultOptions,
    LinuxOptions? lOptions = LinuxOptions.defaultOptions,
    WebOptions? webOptions = WebOptions.defaultOptions,
    MacOsOptions? mOptions = MacOsOptions.defaultOptions,
    WindowsOptions? wOptions = WindowsOptions.defaultOptions,
  }) async {
    if (failWrite) throw StateError('secure store unavailable');
    writes.remove(key);
    deletes.add(key);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('StorageService.saveSettings', () {
    test('returns true and persists all five credentials on success', () async {
      final secure = RecordingSecureStorage();
      final storage = StorageService(secureStorage: secure);

      final saved = await storage.saveSettings(const AppSettings(
        provider: LlmProvider.claude,
        apiKey: 'ge…y}',
        openAiApiKey: '***',
        openRouterApiKey: '***',
        deepSeekApiKey: '***',
        claudeApiKey: 'cla…e}',
      ));

      expect(saved, isTrue);
      expect(secure.writes, {
        'cortex_secret_gemini': 'gemini-key',
        'cortex_secret_openai': 'openai-key',
        'cortex_secret_openrouter': 'router-key',
        'cortex_secret_deepseek': 'deepseek-key',
        'cortex_secret_claude': 'claude-key',
      });

      // Round trip through a fresh service, as a real relaunch would.
      final reloaded = await StorageService(secureStorage: secure).loadSettings();
      expect(reloaded.apiKey, 'gemini-key');
      expect(reloaded.claudeApiKey, 'claude-key');
    });

    test('reports a failed secure write instead of claiming success', () async {
      final secure = RecordingSecureStorage()..failWrite = true;
      final storage = StorageService(secureStorage: secure);

      // Regression: _writeSecret used to swallow every exception, so
      // saveSettings returned true while no credential was ever written. The UI
      // showed "saved" and the user lost the key on the next launch.
      final persisted = await storage.saveSettings(const AppSettings(
        apiKey: 'lost-on-relaunch',
      ));
      expect(persisted, isFalse);
    });

    test('clearing a key deletes it from the secure store', () async {
      final secure = RecordingSecureStorage();
      final storage = StorageService(secureStorage: secure);

      await storage.saveSettings(const AppSettings(apiKey: 'temp-key'));
      expect(secure.writes, contains('cortex_secret_gemini'));

      expect(
        await storage.saveSettings(const AppSettings()),
        isTrue,
      );
      expect(secure.writes, isNot(contains('cortex_secret_gemini')));
      expect(secure.deletes, contains('cortex_secret_gemini'));
    });
  });
}
