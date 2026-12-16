import 'package:material_ui/material_ui.dart';

import '../../util/format.dart';
import 'download_manager.dart';

class DownloadBar extends StatelessWidget {
  const DownloadBar({super.key, required this.downloads});

  final DownloadManager downloads;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final active = downloads.active;
        final latest = downloads.latestFinished;
        if (active == null && latest == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final decoration = BoxDecoration(
          color: scheme.surfaceContainerHigh,
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        );

        if (active != null) {
          final total = active.total;
          final progress = active.progress;
          final percent = progress == null ? '' : ' · ${(progress * 100).round()}%';
          return Container(
            key: const ValueKey('download-bar'),
            decoration: decoration,
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(Icons.downloading, size: 18, color: scheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Downloading ${active.fileName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                    TextButton(
                      key: const ValueKey('download-cancel'),
                      onPressed: () => downloads.cancel(active.id),
                      child: const Text('Cancel'),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                LinearProgressIndicator(value: progress, minHeight: 4),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${formatBytes(active.received)} / '
                        '${total == null ? 'unknown' : formatBytes(total)}$percent',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    if (downloads.queuedCount > 0)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Text(
                          '${downloads.queuedCount} waiting',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        }

        final task = latest!;
        final IconData icon;
        final Color color;
        final String title;
        final String detail;
        switch (task.state) {
          case DownloadState.done:
            icon = Icons.check_circle_outline;
            color = scheme.primary;
            title = 'Saved ${task.fileName}';
            detail = task.savePath;
          case DownloadState.failed:
            icon = Icons.error_outline;
            color = scheme.error;
            title = 'Download failed: ${task.error ?? 'Try again.'}';
            detail = task.fileName;
          case DownloadState.cancelled:
            icon = Icons.cancel_outlined;
            color = scheme.outline;
            title = 'Download cancelled';
            detail = task.fileName;
          case DownloadState.queued:
          case DownloadState.running:
            return const SizedBox.shrink();
        }
        return Container(
          key: const ValueKey('download-bar'),
          decoration: decoration,
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(
            children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              TextButton(
                key: const ValueKey('download-dismiss'),
                onPressed: downloads.clearFinished,
                child: const Text('Dismiss'),
              ),
            ],
          ),
        );
      },
    );
  }
}
