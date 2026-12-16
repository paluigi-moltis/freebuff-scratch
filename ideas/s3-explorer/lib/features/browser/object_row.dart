import 'package:material_ui/material_ui.dart';

import '../../models/filter_spec.dart';
import 'browser_row.dart';

class ObjectRow extends StatefulWidget {
  const ObjectRow({
    super.key,
    required this.row,
    this.onOpenFolder,
    this.onOpenObjectMenu,
  });

  final BrowserRow row;
  final VoidCallback? onOpenFolder;
  final void Function(Offset globalPosition)? onOpenObjectMenu;

  @override
  State<ObjectRow> createState() => _ObjectRowState();
}

class _ObjectRowState extends State<ObjectRow> {
  Offset _tapPosition = Offset.zero;

  IconData _iconFor(FileTypeCategory type) {
    return switch (type) {
      FileTypeCategory.images => Icons.image_outlined,
      FileTypeCategory.video => Icons.movie_outlined,
      FileTypeCategory.audio => Icons.audiotrack_outlined,
      FileTypeCategory.documents => Icons.description_outlined,
      FileTypeCategory.archives => Icons.folder_zip_outlined,
      FileTypeCategory.codeText => Icons.code_outlined,
      FileTypeCategory.other => Icons.insert_drive_file_outlined,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final row = widget.row;
    final smallStyle = theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return InkWell(
      onTapDown: (details) => _tapPosition = details.globalPosition,
      onSecondaryTapDown: row.isFolder
          ? null
          : (details) => widget.onOpenObjectMenu?.call(details.globalPosition),
      onTap: () {
        if (row.isFolder) {
          widget.onOpenFolder?.call();
        } else {
          widget.onOpenObjectMenu?.call(_tapPosition);
        }
      },
      child: SizedBox(
        height: 48,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(
                row.isFolder ? Icons.folder_outlined : _iconFor(row.type),
                size: 22,
                color: row.isFolder ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 5,
                child: Text(
                  row.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontWeight: row.isFolder ? FontWeight.w500 : FontWeight.w400),
                ),
              ),
              Expanded(
                flex: 2,
                child: Text(
                  row.isFolder ? '' : row.sizeLabel,
                  maxLines: 1,
                  textAlign: TextAlign.right,
                  overflow: TextOverflow.ellipsis,
                  style: smallStyle,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 3,
                child: Text(
                  row.isFolder ? '' : row.modifiedLabel,
                  maxLines: 1,
                  textAlign: TextAlign.right,
                  overflow: TextOverflow.ellipsis,
                  style: smallStyle,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
