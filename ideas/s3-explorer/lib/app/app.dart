import 'package:material_ui/material_ui.dart';

import '../features/connect/app_controller.dart';
import '../features/connect/connect_screen.dart';
import 'main_shell.dart';

class S3ExplorerApp extends StatelessWidget {
  const S3ExplorerApp({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'S3 Explorer',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF00695C)),
        useMaterial3: true,
      ),
      home: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          return controller.isConnected
              ? MainShell(controller: controller)
              : ConnectScreen(controller: controller);
        },
      ),
    );
  }
}
