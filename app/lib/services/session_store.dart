import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Where the signed-in account's data is kept on this device.
///
/// The ID and refresh tokens go to the platform's secure storage (Keychain,
/// Android Keystore, Windows DPAPI, libsecret; WebCrypto-encrypted on web)
/// instead of SharedPreferences, which writes them as plain text. The rest of
/// the account's data (email, user id, name, watch history) stays in
/// SharedPreferences.
///
/// On a shared computer the student can ask for the session to end when the
/// tab (web) or app (elsewhere) closes. Then nothing about the account is
/// written to disk: on web it all lives in the tab's sessionStorage, and on
/// other platforms only in memory.
class SessionStore {
  SessionStore._();

  static final SessionStore instance = SessionStore._();

  static const String idTokenKey = 'auth_token';
  static const String refreshTokenKey = 'refresh_token';

  static const Set<String> _secretKeys = {idTokenKey, refreshTokenKey};

  /// Every key that belongs to the signed-in account rather than the device.
  /// Theme and pet settings are the device's and are not listed.
  static const Set<String> accountKeys = {
    idTokenKey,
    refreshTokenKey,
    'user_email',
    'expiry_time',
    'userId',
    'user_name',
    'past_videos',
    'past_videos_list',
  };

  // The legacy keychain on macOS: the data protection keychain needs the
  // keychain-access-groups entitlement, and with it a provisioning profile
  // that stops builds from a free Apple account running on other Macs.
  static const FlutterSecureStorage _secure = FlutterSecureStorage(
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  // Web only: encrypted like [_secure], but in the tab's sessionStorage.
  static const FlutterSecureStorage _tabStorage = FlutterSecureStorage(
    webOptions: WebOptions(useSessionStorage: true),
  );

  /// Shared-computer sessions off the web, and tokens secure storage failed
  /// to save. Gone when the app closes.
  final Map<String, String> _memory = {};

  bool _shared = false;
  Future<void>? _ready;

  /// Whether the current session ends when the tab or app closes.
  Future<bool> get isShared async {
    await _ensureReady();
    return _shared;
  }

  Future<void> _ensureReady() => _ready ??= _prepare();

  Future<void> _prepare() async {
    // A shared session on web survives a reload in sessionStorage. Off the
    // web it is only ever in memory, so at startup there is none.
    if (kIsWeb) {
      _shared =
          await _guard(() => _tabStorage.containsKey(key: refreshTokenKey)) ??
          false;
    }

    // Earlier versions kept the tokens in SharedPreferences as plain text.
    // Move them across so those students stay signed in, then delete them.
    final prefs = await SharedPreferences.getInstance();
    for (final key in _secretKeys) {
      final legacy = prefs.getString(key);
      if (legacy == null) continue;
      if (!_shared && await _readSecret(key) == null) {
        await _writeSecret(key, legacy);
      }
      await prefs.remove(key);
    }
  }

  /// Starts a new sign-in, dropping whatever an earlier account left behind.
  /// With [shared], nothing about this account is written to disk.
  Future<void> beginSession({required bool shared}) async {
    await clear();
    _shared = shared;
  }

  /// Removes every account key from every place it could be.
  Future<void> clear() async {
    await _ensureReady();
    final prefs = await SharedPreferences.getInstance();
    for (final key in accountKeys) {
      await prefs.remove(key);
    }
    for (final key in _secretKeys) {
      await _guard(() => _secure.delete(key: key));
    }
    if (kIsWeb) {
      await _guard(() => _tabStorage.deleteAll());
    }
    _memory.clear();
    _shared = false;
  }

  Future<String?> getString(String key) async {
    await _ensureReady();
    if (_shared) return _readShared(key);
    if (_secretKeys.contains(key)) return _readSecret(key);
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  Future<void> setString(String key, String value) async {
    await _ensureReady();
    if (_shared) return _writeShared(key, value);
    if (_secretKeys.contains(key)) return _writeSecret(key, value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }

  Future<List<String>?> getStringList(String key) async {
    await _ensureReady();
    if (_shared) {
      final raw = await _readShared(key);
      if (raw == null) return null;
      try {
        return List<String>.from(json.decode(raw) as List);
      } catch (_) {
        return null;
      }
    }
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(key);
  }

  Future<void> setStringList(String key, List<String> value) async {
    await _ensureReady();
    if (_shared) return _writeShared(key, json.encode(value));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(key, value);
  }

  Future<String?> _readSecret(String key) async =>
      await _guard<String?>(() => _secure.read(key: key)) ?? _memory[key];

  Future<void> _writeSecret(String key, String value) async {
    try {
      await _secure.write(key: key, value: value);
      _memory.remove(key);
    } catch (e) {
      // Never fall back to plain text. Kept in memory, the student stays
      // signed in until Vera closes.
      debugPrint('Secure storage unavailable, keeping $key in memory: $e');
      _memory[key] = value;
    }
  }

  Future<String?> _readShared(String key) async {
    if (kIsWeb) {
      final stored = await _guard<String?>(() => _tabStorage.read(key: key));
      if (stored != null) return stored;
    }
    return _memory[key];
  }

  Future<void> _writeShared(String key, String value) async {
    if (kIsWeb) {
      try {
        await _tabStorage.write(key: key, value: value);
        _memory.remove(key);
        return;
      } catch (e) {
        debugPrint('Tab storage unavailable, keeping $key in memory: $e');
      }
    }
    _memory[key] = value;
  }

  /// Runs a storage call, treating any platform error as "nothing there".
  static Future<T?> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } catch (e) {
      debugPrint('Secure storage error: $e');
      return null;
    }
  }

  /// Forgets the in-memory state, as if the app had restarted.
  @visibleForTesting
  void resetForTest() {
    _memory.clear();
    _shared = false;
    _ready = null;
  }
}
