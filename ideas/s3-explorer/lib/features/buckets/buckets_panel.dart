import 'package:material_ui/material_ui.dart';

import '../connect/app_controller.dart';

class BucketsPanel extends StatelessWidget {
  const BucketsPanel({
    super.key,
    required this.controller,
    this.showHeader = true,
  });

  final AppController controller;
  final bool showHeader;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
            child: Row(
              children: [
                Expanded(child: Text('Buckets', style: theme.textTheme.titleMedium)),
                IconButton(
                  key: const ValueKey('refresh-buckets'),
                  tooltip: 'Refresh buckets',
                  icon: controller.loadingBuckets
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                  onPressed: controller.loadingBuckets ? null : controller.refreshBuckets,
                ),
              ],
            ),
          ),
        if (controller.bucketError != null)
          Container(
            key: const ValueKey('bucket-error'),
            color: scheme.errorContainer,
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(
              children: [
                Icon(Icons.error_outline, color: scheme.onErrorContainer, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    controller.bucketError!,
                    style: TextStyle(color: scheme.onErrorContainer),
                  ),
                ),
                TextButton(
                  onPressed: controller.refreshBuckets,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        Expanded(
          child: controller.buckets.isEmpty
              ? Center(
                  child: controller.loadingBuckets
                      ? const CircularProgressIndicator()
                      : Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            controller.bucketError == null
                                ? 'No buckets found.'
                                : 'Buckets could not be loaded.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                )
              : ListView.builder(
                  itemCount: controller.buckets.length,
                  itemBuilder: (context, index) {
                    final bucket = controller.buckets[index];
                    final selected = bucket.name == controller.selectedBucket;
                    return ListTile(
                      key: ValueKey('bucket-${bucket.name}'),
                      leading: Icon(
                        Icons.folder_outlined,
                        color: selected ? scheme.primary : null,
                      ),
                      title: Text(bucket.name, overflow: TextOverflow.ellipsis),
                      selected: selected,
                      onTap: () => controller.selectBucket(bucket.name),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
