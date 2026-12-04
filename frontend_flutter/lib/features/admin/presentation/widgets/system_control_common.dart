import 'package:flutter/material.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';

/// Shared responsive search + filters + primary actions toolbar for System Control tabs.
class ScToolbar extends StatelessWidget {
  final TextEditingController? searchController;
  final String searchHint;
  final ValueChanged<String>? onSearchChanged;
  final VoidCallback? onSearchSubmitted;
  final List<Widget> filters;
  final List<Widget> actions;

  const ScToolbar({
    super.key,
    this.searchController,
    this.searchHint = 'Search records...',
    this.onSearchChanged,
    this.onSearchSubmitted,
    this.filters = const [],
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (searchController != null)
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 220, maxWidth: 320),
                  child: TextField(
                    controller: searchController,
                    onChanged: onSearchChanged,
                    onSubmitted: (_) => onSearchSubmitted?.call(),
                    style: TextStyle(color: tokens.textPrimary, fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: searchHint,
                      hintStyle: TextStyle(color: tokens.textMuted, fontSize: 13),
                      prefixIcon: Icon(Icons.search, size: 18, color: tokens.textMuted),
                      suffixIcon: (searchController!.text.isNotEmpty)
                          ? IconButton(
                              icon: Icon(Icons.close, size: 16, color: tokens.textMuted),
                              onPressed: () {
                                searchController!.clear();
                                onSearchChanged?.call('');
                                onSearchSubmitted?.call();
                              },
                            )
                          : null,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: tokens.borderSubtle),
                      ),
                    ),
                  ),
                ),
              ...filters,
              ...actions,
            ],
          ),
        ],
      ),
    );
  }
}

/// Clean pagination footer bar for tables inside a ScrollView.
class ScPagerBar extends StatelessWidget {
  final int offset;
  final int limit;
  final int total;
  final int currentCount;
  final VoidCallback onPrevious;
  final VoidCallback onNext;

  const ScPagerBar({
    super.key,
    required this.offset,
    required this.limit,
    required this.total,
    required this.currentCount,
    required this.onPrevious,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final start = total == 0 ? 0 : offset + 1;
    final end = offset + currentCount;
    final hasPrev = offset > 0;
    final hasNext = (offset + currentCount) < total;

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          'Showing $start–$end of $total records',
          style: TextStyle(color: tokens.textMuted, fontSize: 12.5, fontWeight: FontWeight.w500),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton.icon(
              onPressed: hasPrev ? onPrevious : null,
              icon: const Icon(Icons.chevron_left, size: 16),
              label: const Text('Previous', style: TextStyle(fontSize: 12.5)),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: hasNext ? onNext : null,
              icon: const Icon(Icons.chevron_right, size: 16),
              label: const Text('Next', style: TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
      ],
    );
  }
}

/// Clean zero-emoji empty/loading state card.
class ScEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;

  const ScEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle = '',
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareCard(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 32, color: tokens.textMuted),
          const SizedBox(height: 10),
          Text(
            title,
            style: TextStyle(color: tokens.textPrimary, fontSize: 14.5, fontWeight: FontWeight.w700),
            textAlign: TextAlign.center,
          ),
          if (subtitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(color: tokens.textMuted, fontSize: 12.5),
              textAlign: TextAlign.center,
            ),
          ],
        ],
      ),
    );
  }
}

/// Clean labeled filter dropdown wrapper with bounded width.
class ScFilterDropdown<T> extends StatelessWidget {
  final String label;
  final T value;
  final List<DropdownMenuItem<T>> items;
  final ValueChanged<T?> onChanged;
  final double maxWidth;

  const ScFilterDropdown({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
    this.maxWidth = 210,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: 150, maxWidth: maxWidth),
      child: DropdownButtonFormField<T>(
        value: value,
        isExpanded: true,
        dropdownColor: tokens.surfaceElevated,
        style: TextStyle(color: tokens.textPrimary, fontSize: 13),
        decoration: InputDecoration(
          isDense: true,
          labelText: label,
          labelStyle: TextStyle(color: tokens.textMuted, fontSize: 12),
          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: tokens.borderSubtle),
          ),
        ),
        items: items,
        onChanged: onChanged,
      ),
    );
  }
}

/// Clean scrollable table wrapper so tables never overflow vertically or horizontally.
class ScTableCard extends StatelessWidget {
  final List<DataColumn> columns;
  final List<DataRow> rows;
  final Widget? footer;

  const ScTableCard({
    super.key,
    required this.columns,
    required this.rows,
    this.footer,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareCard(
      padding: const EdgeInsets.all(0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowColor: WidgetStateProperty.all(tokens.surfaceSubtle),
              dataRowMinHeight: 46,
              dataRowMaxHeight: 58,
              horizontalMargin: 16,
              columnSpacing: 20,
              columns: columns,
              rows: rows,
            ),
          ),
          if (footer != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: tokens.borderSubtle)),
              ),
              child: footer,
            ),
        ],
      ),
    );
  }
}
