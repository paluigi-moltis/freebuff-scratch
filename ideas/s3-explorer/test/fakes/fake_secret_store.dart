import 'package:s3_explorer/features/connect/secret_store.dart';

class FakeSecretStore implements SecretStore {
  FakeSecretStore({Map<int, String>? values, this.available = true})
    : values = values ?? {};

  final Map<int, String> values;
  bool available;
  int reads = 0;
  int writes = 0;
  int deletes = 0;

  @override
  Future<String?> read(int profileId) async {
    reads++;
    if (!available) return null;
    return values[profileId];
  }

  @override
  Future<bool> write(int profileId, String secret) async {
    writes++;
    if (!available) return false;
    values[profileId] = secret;
    return true;
  }

  @override
  Future<void> delete(int profileId) async {
    deletes++;
    values.remove(profileId);
  }
}
