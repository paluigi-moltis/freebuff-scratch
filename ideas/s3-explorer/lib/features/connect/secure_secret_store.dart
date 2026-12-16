import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'secret_store.dart';

class SecureSecretStore implements SecretStore {
  SecureSecretStore([FlutterSecureStorage? storage])
    : _storage =
          storage ??
          // The legacy macOS keychain needs no keychain-sharing entitlement.
          const FlutterSecureStorage(
            mOptions: MacOsOptions(usesDataProtectionKeychain: false),
          );

  final FlutterSecureStorage _storage;

  String _key(int profileId) => 's3_explorer_secret_$profileId';

  @override
  Future<String?> read(int profileId) async {
    try {
      final value = await _storage.read(key: _key(profileId));
      return (value == null || value.isEmpty) ? null : value;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> write(int profileId, String secret) async {
    try {
      await _storage.write(key: _key(profileId), value: secret);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> delete(int profileId) async {
    try {
      await _storage.delete(key: _key(profileId));
    } catch (_) {
      // Nothing to delete when no keyring is available.
    }
  }
}
