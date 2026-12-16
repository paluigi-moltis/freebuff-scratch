import 'package:material_ui/material_ui.dart';

import '../features/browser/browser_screen.dart';
import '../features/buckets/buckets_panel.dart';
import '../features/connect/app_controller.dart';
import '../features/downloads/download_bar.dart';

class MainShell extends StatelessWidget {
  const MainShell({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final profile = controller.activeProfile!;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 800;
        final browser = controller.browser;
        if (wide) {
          return Scaffold(
            appBar: AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('S3 Explorer'),
                  Text(
                    '${profile.name} · ${profile.endpoint}',
                    style: theme.textTheme.bodySmall,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
              actions: [
                IconButton(
                  key: const ValueKey('back-to-profiles'),
                  tooltip: 'Profiles',
                  icon: const Icon(Icons.switch_account_outlined),
                  onPressed: controller.backToProfiles,
                ),
              ],
            ),
            body: Column(
              children: [
                if (controller.notice != null)
                  _NoticeBanner(
                    message: controller.notice!,
                    onDismiss: controller.dismissNotice,
                  ),
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        width: 280,
                        child: BucketsPanel(controller: controller),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: browser == null
                            ? const _NoBucketSelected()
                            : BrowserView(
                                key: ValueKey(controller.selectedBucket),
                                controller: controller,
                              ),
                      ),
                    ],
                  ),
                ),
                DownloadBar(downloads: controller.downloadManager),
              ],
            ),
          );
        }
        return Scaffold(
          appBar: AppBar(
            leading: controller.selectedBucket != null
                ? BackButton(
                    key: const ValueKey('mobile-back-to-buckets'),
                    onPressed: () => controller.selectBucket(null),
                  )
                : null,
            title: Text(
              controller.selectedBucket ?? profile.name,
              overflow: TextOverflow.ellipsis,
            ),
            actions: [
              if (controller.selectedBucket == null && !controller.loadingBuckets)
                IconButton(
                  tooltip: 'Refresh buckets',
                  icon: const Icon(Icons.refresh),
                  onPressed: controller.refreshBuckets,
                ),
              TextButton(
                key: const ValueKey('back-to-profiles'),
                onPressed: controller.backToProfiles,
                child: const Text('Profiles'),
              ),
            ],
          ),
          body: Column(
            children: [
              if (controller.notice != null)
                _NoticeBanner(
                  message: controller.notice!,
                  onDismiss: controller.dismissNotice,
                ),
              Expanded(
                child: controller.selectedBucket == null
                    ? BucketsPanel(controller: controller, showHeader: false)
                    : BrowserView(
                        key: ValueKey(controller.selectedBucket),
                        controller: controller,
                      ),
              ),
              DownloadBar(downloads: controller.downloadManager),
            ],
          ),
        );
      },
    );
  }
}

class _NoBucketSelected extends StatelessWidget {
  const _NoBucketSelected();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.folder_open_outlined, size: 48, color: scheme.outline),
          const SizedBox(height: 12),
          const Text('Select a bucket to browse its files.'),
        ],
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({required this.message, required this.onDismiss});

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('notice-banner'),
      color: scheme.secondaryContainer,
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Icon(Icons.info_outline, color: scheme.onSecondaryContainer, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: TextStyle(color: scheme.onSecondaryContainer)),
          ),
          IconButton(
            key: const ValueKey('dismiss-notice'),
            tooltip: 'Dismiss',
            icon: const Icon(Icons.close),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}
