import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// In-memory FlutterSecureStorage substitute for host tests.
///
/// The real plugin talks to platform channels (Keystore/Keychain/libsecret)
/// that never respond inside `flutter test`, which hangs any await on it.
/// StorageService accepts an injectable instance, so tests pass this fake.
class FakeFlutterSecureStorage implements FlutterSecureStorage {
  final Map<String, String> _store = <String, String>{};

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #registerListener ||
        invocation.memberName == #unregisterListener ||
        invocation.memberName == #unregisterAllListeners ||
        invocation.memberName == #unregisterAllListenersForKey) {
      return null;
    }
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
    if (value == null) {
      _store.remove(key);
    } else {
      _store[key] = value;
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
      _store[key];

  @override
  Future<bool> containsKey({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions = AndroidOptions.defaultOptions,
    LinuxOptions? lOptions = LinuxOptions.defaultOptions,
    WebOptions? webOptions = WebOptions.defaultOptions,
    MacOsOptions? mOptions = MacOsOptions.defaultOptions,
    WindowsOptions? wOptions = WindowsOptions.defaultOptions,
  }) async =>
      _store.containsKey(key);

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
    _store.remove(key);
  }

  @override
  Future<Map<String, String>> readAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions = AndroidOptions.defaultOptions,
    LinuxOptions? lOptions = LinuxOptions.defaultOptions,
    WebOptions? webOptions = WebOptions.defaultOptions,
    MacOsOptions? mOptions = MacOsOptions.defaultOptions,
    WindowsOptions? wOptions = WindowsOptions.defaultOptions,
  }) async =>
      Map<String, String>.of(_store);

  @override
  Future<void> deleteAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions = AndroidOptions.defaultOptions,
    LinuxOptions? lOptions = LinuxOptions.defaultOptions,
    WebOptions? webOptions = WebOptions.defaultOptions,
    MacOsOptions? mOptions = MacOsOptions.defaultOptions,
    WindowsOptions? wOptions = WindowsOptions.defaultOptions,
  }) async {
    _store.clear();
  }

  @override
  Future<bool?> isCupertinoProtectedDataAvailable() async => true;
}
