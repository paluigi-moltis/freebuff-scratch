import 'package:material_ui/material_ui.dart';

import '../../models/filter_spec.dart';
import 'browser_controller.dart';

enum SizePreset { any, under1mb, between1mbAnd100mb, over100mb, custom }

enum SizeUnit {
  bytes(1, 'B'),
  kb(1024, 'KB'),
  mb(1024 * 1024, 'MB'),
  gb(1024 * 1024 * 1024, 'GB');

  const SizeUnit(this.multiplier, this.label);

  final int multiplier;
  final String label;
}

String sizePresetLabel(SizePreset preset) {
  return switch (preset) {
    SizePreset.any => 'Any size',
    SizePreset.under1mb => '< 1 MB',
    SizePreset.between1mbAnd100mb => '1–100 MB',
    SizePreset.over100mb => '≥ 100 MB',
    SizePreset.custom => 'Custom…',
  };
}

class FilterBar extends StatelessWidget {
  const FilterBar({
    super.key,
    required this.browser,
    required this.fragmentController,
    required this.onFragmentChanged,
    required this.sizePreset,
    required this.onSizePresetChanged,
    required this.minController,
    required this.maxController,
    required this.minUnit,
    required this.maxUnit,
    required this.onMinUnitChanged,
    required this.onMaxUnitChanged,
    required this.onApplyCustomSizes,
    required this.onClearAll,
  });

  final BrowserController browser;
  final TextEditingController fragmentController;
  final ValueChanged<String> onFragmentChanged;
  final SizePreset sizePreset;
  final ValueChanged<SizePreset> onSizePresetChanged;
  final TextEditingController minController;
  final TextEditingController maxController;
  final SizeUnit minUnit;
  final SizeUnit maxUnit;
  final ValueChanged<SizeUnit> onMinUnitChanged;
  final ValueChanged<SizeUnit> onMaxUnitChanged;
  final VoidCallback onApplyCustomSizes;
  final VoidCallback onClearAll;

  @override
  Widget build(BuildContext context) {
    final typeValue = browser.filter.category?.id ?? 'any';
    final canClear =
        browser.filterActive ||
        fragmentController.text.isNotEmpty ||
        sizePreset != SizePreset.any ||
        minController.text.isNotEmpty ||
        maxController.text.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const ValueKey('filter-fragment'),
            controller: fragmentController,
            onChanged: onFragmentChanged,
            decoration: const InputDecoration(
              hintText: 'Filter by name in the whole bucket',
              prefixIcon: Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<String>(
                key: const ValueKey('type-filter'),
                value: typeValue,
                underline: const SizedBox.shrink(),
                items: [
                  const DropdownMenuItem<String>(value: 'any', child: Text('Any type')),
                  for (final category in FileTypeCategory.values)
                    DropdownMenuItem<String>(
                      value: category.id,
                      child: Text(category.label),
                    ),
                ],
                onChanged: (value) {
                  if (value == null || value == 'any') {
                    browser.setCategory(null);
                  } else {
                    browser.setCategory(FileTypeCategory.fromId(value));
                  }
                },
              ),
              DropdownButton<SizePreset>(
                key: const ValueKey('size-preset'),
                value: sizePreset,
                underline: const SizedBox.shrink(),
                items: [
                  for (final preset in SizePreset.values)
                    DropdownMenuItem<SizePreset>(
                      value: preset,
                      child: Text(sizePresetLabel(preset)),
                    ),
                ],
                onChanged: (value) {
                  if (value != null) onSizePresetChanged(value);
                },
              ),
              TextButton.icon(
                key: const ValueKey('clear-filters'),
                onPressed: canClear ? onClearAll : null,
                icon: const Icon(Icons.filter_alt_off_outlined),
                label: const Text('Clear filters'),
              ),
            ],
          ),
          if (sizePreset == SizePreset.custom)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 92,
                    child: TextField(
                      key: const ValueKey('min-size'),
                      controller: minController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Min',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  DropdownButton<SizeUnit>(
                    key: const ValueKey('min-unit'),
                    value: minUnit,
                    items: [
                      for (final unit in SizeUnit.values)
                        DropdownMenuItem<SizeUnit>(value: unit, child: Text(unit.label)),
                    ],
                    onChanged: (value) {
                      if (value != null) onMinUnitChanged(value);
                    },
                  ),
                  SizedBox(
                    width: 92,
                    child: TextField(
                      key: const ValueKey('max-size'),
                      controller: maxController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Max',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  DropdownButton<SizeUnit>(
                    key: const ValueKey('max-unit'),
                    value: maxUnit,
                    items: [
                      for (final unit in SizeUnit.values)
                        DropdownMenuItem<SizeUnit>(value: unit, child: Text(unit.label)),
                    ],
                    onChanged: (value) {
                      if (value != null) onMaxUnitChanged(value);
                    },
                  ),
                  FilledButton.tonal(
                    key: const ValueKey('apply-sizes'),
                    onPressed: onApplyCustomSizes,
                    child: const Text('Apply'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
