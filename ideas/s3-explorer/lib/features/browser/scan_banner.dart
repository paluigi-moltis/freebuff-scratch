import 'package:material_ui/material_ui.dart';

import '../../models/scan_status.dart';
import '../../util/format.dart';
import 'browser_controller.dart';

class ScanBanner extends StatelessWidget {
  const ScanBanner({super.key, required this.browser});

  final BrowserController browser;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = browser.scanStatus;

    Widget bar({
      required Widget icon,
      required String text,
      List<Widget> actions = const [],
    }) {
      return Container(
        key: const ValueKey('scan-banner'),
        color: scheme.surfaceContainerHigh,
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        child: Row(
          children: [
            icon,
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
            ...actions,
          ],
        ),
      );
    }

    switch (status.state) {
      case ScanState.scanning:
        return bar(
          icon: const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          text: 'Scanning… ${status.scannedCount} objects found',
          actions: [
            TextButton(
              key: const ValueKey('scan-cancel'),
              onPressed: browser.cancelScan,
              child: const Text('Cancel'),
            ),
            TextButton(
              key: const ValueKey('scan-rescan'),
              onPressed: browser.rescan,
              child: const Text('Rescan'),
            ),
          ],
        );
      case ScanState.waiting:
        return bar(
          icon: const Icon(Icons.hourglass_empty, size: 18),
          text: 'Waiting for another scan to finish…',
          actions: [
            TextButton(
              key: const ValueKey('scan-cancel'),
              onPressed: browser.cancelScan,
              child: const Text('Cancel'),
            ),
          ],
        );
      case ScanState.complete:
        final started = status.startedUtc;
        final finished = status.finishedUtc;
        final elapsed = (started != null && finished != null && finished.isAfter(started))
            ? formatDuration(finished.difference(started))
            : null;
        return bar(
          icon: Icon(Icons.check_circle_outline, size: 18, color: scheme.primary),
          text: 'Scan complete: ${status.scannedCount} objects${elapsed == null ? '' : ' in $elapsed'}',
          actions: [
            TextButton(
              key: const ValueKey('scan-rescan'),
              onPressed: browser.rescan,
              child: const Text('Rescan'),
            ),
          ],
        );
      case ScanState.failed:
        return bar(
          icon: Icon(Icons.error_outline, size: 18, color: scheme.error),
          text: 'Scan failed: ${status.lastError ?? 'Unknown error'}',
          actions: [
            TextButton(
              key: const ValueKey('scan-retry'),
              onPressed: browser.retryScan,
              child: const Text('Retry'),
            ),
            TextButton(
              key: const ValueKey('scan-rescan'),
              onPressed: browser.rescan,
              child: const Text('Rescan'),
            ),
          ],
        );
      case ScanState.idle:
        final hasRows = status.scannedCount > 0;
        return bar(
          icon: const Icon(Icons.pause_circle_outline, size: 18),
          text: hasRows
              ? 'Scan stopped. ${status.scannedCount} objects indexed.'
              : 'Scan stopped.',
          actions: [
            TextButton(
              key: const ValueKey('scan-retry'),
              onPressed: browser.retryScan,
              child: Text(hasRows ? 'Continue' : 'Start scan'),
            ),
            TextButton(
              key: const ValueKey('scan-rescan'),
              onPressed: browser.rescan,
              child: const Text('Rescan'),
            ),
          ],
        );
    }
  }
}
