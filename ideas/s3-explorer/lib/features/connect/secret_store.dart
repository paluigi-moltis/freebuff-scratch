/// Storage for profile secret keys. The real implementation uses the platform
/// keyring through flutter_secure_storage.
abstract class SecretStore {
  Future<String?> read(int profileId);

  /// Returns false when the secret could not be stored (for example, no
  /// keyring is available on Linux).
  Future<bool> write(int profileId, String secret);

  Future<void> delete(int profileId);
}
