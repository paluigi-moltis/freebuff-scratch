import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app/app.dart';
import 'features/connect/app_controller.dart';
import 'features/connect/secure_secret_store.dart';
import 'features/downloads/download_manager.dart';
import 'index/index_database.dart';
import 'index/scan_manager.dart';
import 'index/scan_runner.dart';
import 'storage/s3_storage_client.dart';
import 'storage/storage_client.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final supportDir = await getApplicationSupportDirectory();
    await supportDir.create(recursive: true);
    final dbPath = p.join(supportDir.path, 's3_explorer.sqlite');
    final db = IndexDatabase.open(dbPath);
    final scans = ScanManager(db: db, runner: const IsolateScanRunner());
    final downloads = DownloadManager();
    final controller = AppController(
      db: db,
      secrets: SecureSecretStore(),
      createClient: (profile, secret) => S3StorageClient(
        StorageConnection(
          endpoint: profile.endpoint,
          region: profile.region,
          accessKey: profile.accessKey,
          secretKey: secret,
          pathStyle: profile.pathStyle,
        ),
      ),
      scanManager: scans,
      downloadManager: downloads,
      dbPath: dbPath,
      pickSavePath: (suggestedName) async {
        final location = await getSaveLocation(suggestedName: suggestedName);
        return location?.path;
      },
      mobileSaveDirectory: getApplicationDocumentsDirectory,
    );
    runApp(S3ExplorerApp(controller: controller));
  } catch (error) {
    runApp(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'S3 Explorer could not start.\n$error',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
