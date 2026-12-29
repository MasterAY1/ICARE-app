import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/theme/icare_typography.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_fintech_mobile_widgets.dart';
import '../../../../core/widgets/icare_grouped_list_card.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../../shared/utils/file_download_helper.dart';

class AuditKpiItem {
  final String label;
  final String value;
  final String? delta;
  final bool isInverseDelta;
  final bool highlightEmerald;
  final Color? topBorderColor;
  final IconData? icon;

  const AuditKpiItem(
    this.label,
    this.value, {
    this.delta,
    this.isInverseDelta = false,
    this.highlightEmerald = false,
    this.topBorderColor,
    this.icon,
  });
}

String formatAuditDate(DateTime dt) => DateFormat('yyyy-MM-dd').format(dt);

String formatAuditNaira(double val) =>
    CurrencyFormatter.formatNaira(val, showDecimals: true);

void exportAuditCsv(List<Map<String, dynamic>> records, String baseName) {
  if (records.isEmpty) return;
  final clean = records.map((r) {
    final m = <String, dynamic>{};
    r.forEach((k, v) {
      if (!k.endsWith('_Raw') && !k.startsWith('_')) m[k] = v;
    });
    return m;
  }).toList();
  if (clean.isEmpty || clean.first.isEmpty) return;

  final keys = clean.first.keys.toList();
  final buffer = StringBuffer();
  buffer.writeln(keys.map((k) => '"$k"').join(','));
  for (final row in clean) {
    buffer.writeln(keys.map((k) {
      final val = row[k]?.toString() ?? '';
      return '"${val.replaceAll('"', '""')}"';
    }).join(','));
  }
  final bytes = utf8.encode(buffer.toString());
  downloadBlobFile(
    bytes,
    'audit_${baseName}_${formatAuditDate(DateTime.now())}.csv',
    'text/csv',
  );
}

Widget buildAuditErrorCard(
  BuildContext context,
  dynamic error, {
  VoidCallback? onRetry,
}) {
  final tokens = IcareSurfaceTokens.of(context);
  final details = error is AppErrorDetails ? error : AppErrorDetails.from(error);
  return IcareCard(
    topAccentColor: tokens.dangerDot,
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline, size: 20, color: tokens.dangerDot),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                details.title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: tokens.dangerText,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                details.message,
                style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
              ),
            ],
          ),
        ),
        if (onRetry != null) ...[
          const SizedBox(width: 8),
          TextButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh, size: 15),
            label: const Text('Retry'),
          ),
        ],
      ],
    ),
  );
}

Widget buildAuditEmptyCard(BuildContext context, String message) {
  if (IcareSpacing.isMobile(context)) {
    return IcareGroupedListCard(
      emptyState: IcareCompactEmptyState(
        icon: Icons.inbox_outlined,
        title: message,
      ),
      children: const [],
    );
  }
  final tokens = IcareSurfaceTokens.of(context);
  return IcareCard(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
    child: Row(
      children: [
        Icon(Icons.inbox_outlined, size: 20, color: tokens.textMuted),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            message,
            style: TextStyle(fontSize: 13, color: tokens.textMuted),
          ),
        ),
      ],
    ),
  );
}

Widget buildAuditKpiGrid(List<AuditKpiItem> items) {
  return LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final isMobile = IcareSpacing.isMobile(context);
      if (!isMobile && width >= 960 && items.length <= 5) {
        return Row(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(
                child: IcareMetricCard(
                  label: items[i].label,
                  value: items[i].value,
                  delta: items[i].delta,
                  isInverseDelta: items[i].isInverseDelta,
                  isFullEmerald: items[i].highlightEmerald,
                  topBorderColor: items[i].topBorderColor,
                  icon: items[i].icon,
                ),
              ),
            ],
          ],
        );
      }
      final cols = isMobile ? 2 : (width >= 660 ? 3 : 2);
      final gap = isMobile ? 8.0 : 10.0;
      final cardW = (width - (gap * (cols - 1))) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: items.map((item) {
          return SizedBox(
            width: cardW > 0 ? cardW : width,
            child: IcareMetricCard(
              label: item.label,
              value: item.value,
              delta: item.delta,
              isInverseDelta: item.isInverseDelta,
              isFullEmerald: item.highlightEmerald,
              topBorderColor: item.topBorderColor,
              icon: item.icon,
            ),
          );
        }).toList(),
      );
    },
  );
}

InputDecoration auditInputDecoration(
  BuildContext context, {
  String? label,
  String? hint,
  Widget? prefixIcon,
  Widget? suffixIcon,
}) {
  final tokens = IcareSurfaceTokens.of(context);
  final isMobile = IcareSpacing.isMobile(context);
  final radius = isMobile
      ? IcareSpacing.roundedInputMobile
      : BorderRadius.circular(8);
  final restingBorder = BorderSide(
    color: isMobile
        ? tokens.borderSubtle.withValues(alpha: 0.9)
        : tokens.borderStrong,
    width: isMobile ? 0.8 : 1.0,
  );
  return InputDecoration(
    labelText: label,
    hintText: hint,
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    isDense: true,
    hintStyle: TextStyle(fontSize: 12.5, color: tokens.textLight),
    filled: true,
    fillColor: isMobile ? tokens.surfaceHover : tokens.surfaceSubtle,
    contentPadding: EdgeInsets.symmetric(
      horizontal: isMobile ? 14 : 10,
      vertical: isMobile ? 13 : 11,
    ),
    border: OutlineInputBorder(
      borderRadius: radius,
      borderSide: restingBorder,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: radius,
      borderSide: restingBorder,
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: radius,
      borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5),
    ),
  );
}

Widget buildAuditDatePicker(
  BuildContext context, {
  required String label,
  required DateTime value,
  required ValueChanged<DateTime> onChanged,
}) {
  final tokens = IcareSurfaceTokens.of(context);
  final isMobile = IcareSpacing.isMobile(context);
  return InkWell(
    onTap: () async {
      final picked = await showDatePicker(
        context: context,
        initialDate: value,
        firstDate: DateTime(2023),
        lastDate: DateTime(2035),
      );
      if (picked != null) onChanged(picked);
    },
    borderRadius: isMobile
        ? IcareSpacing.roundedInputMobile
        : BorderRadius.circular(8),
    child: InputDecorator(
      decoration: auditInputDecoration(
        context,
        label: label,
        suffixIcon: const Icon(Icons.calendar_today_outlined, size: 15),
      ),
      child: Text(
        formatAuditDate(value),
        style: TextStyle(fontSize: 12.5, color: tokens.textPrimary),
        overflow: TextOverflow.ellipsis,
      ),
    ),
  );
}

Widget buildAuditDropdown(
  BuildContext context, {
  required String label,
  required String value,
  required List<String> items,
  required ValueChanged<String> onChanged,
  bool enabled = true,
}) {
  final tokens = IcareSurfaceTokens.of(context);
  final safeItems = items.isEmpty ? [value] : items;
  final effectiveVal = safeItems.contains(value) ? value : safeItems.first;
  return DropdownButtonFormField<String>(
    value: effectiveVal,
    isExpanded: true,
    dropdownColor: tokens.surfaceElevated,
    decoration: auditInputDecoration(context, label: label),
    items: safeItems
        .map(
          (i) => DropdownMenuItem(
            value: i,
            child: Text(
              i,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12.5),
            ),
          ),
        )
        .toList(),
    onChanged: enabled
        ? (v) {
            if (v != null) onChanged(v);
          }
        : null,
  );
}

Widget buildAuditSearchField(
  BuildContext context, {
  required String hint,
  required TextEditingController controller,
  required VoidCallback onChangedOrSubmitted,
}) {
  return TextField(
    controller: controller,
    onSubmitted: (_) => onChangedOrSubmitted(),
    onChanged: (_) => onChangedOrSubmitted(),
    decoration: auditInputDecoration(
      context,
      label: 'Search',
      hint: hint,
      prefixIcon: const Icon(Icons.search, size: 16),
      suffixIcon: controller.text.isNotEmpty
          ? IconButton(
              icon: const Icon(Icons.clear, size: 15),
              onPressed: () {
                controller.clear();
                onChangedOrSubmitted();
              },
            )
          : null,
    ),
  );
}

Widget buildAuditFilterCard(
  BuildContext context, {
  required Widget child,
  required void Function(DateTime from, DateTime to)? onDateQuickSelect,
  required bool showCardView,
  required ValueChanged<bool> onToggleView,
}) {
  return _AuditFilterCard(
    onDateQuickSelect: onDateQuickSelect,
    showCardView: showCardView,
    onToggleView: onToggleView,
    child: child,
  );
}

class _AuditFilterCard extends StatefulWidget {
  final Widget child;
  final void Function(DateTime from, DateTime to)? onDateQuickSelect;
  final bool showCardView;
  final ValueChanged<bool> onToggleView;

  const _AuditFilterCard({
    required this.child,
    required this.onDateQuickSelect,
    required this.showCardView,
    required this.onToggleView,
  });

  @override
  State<_AuditFilterCard> createState() => _AuditFilterCardState();
}

class _AuditFilterCardState extends State<_AuditFilterCard> {
  bool _expandedOnMobile = false;

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final now = DateTime.now();

    Widget presetChip(String label, VoidCallback onTap) {
      return ActionChip(
        label: Text(label),
        onPressed: () {
          IcareFluidMotion.lightImpactHaptic(!IcareFluidMotion.isReduced(context));
          onTap();
        },
        backgroundColor: isMobile ? tokens.surfaceHover : tokens.surfaceSubtle,
        side: BorderSide(
          color: isMobile
              ? tokens.borderSubtle.withValues(alpha: 0.65)
              : tokens.borderSubtle,
        ),
        shape: isMobile
            ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(999))
            : null,
        labelStyle: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: tokens.textSecondary,
        ),
      );
    }

    if (isMobile) {
      return IcareCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                if (widget.onDateQuickSelect != null)
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          presetChip(
                            'Today',
                            () => widget.onDateQuickSelect!(now, now),
                          ),
                          const SizedBox(width: 6),
                          presetChip(
                            '7 Days',
                            () => widget.onDateQuickSelect!(
                              now.subtract(const Duration(days: 7)),
                              now,
                            ),
                          ),
                          const SizedBox(width: 6),
                          presetChip(
                            'This Month',
                            () => widget.onDateQuickSelect!(
                              DateTime(now.year, now.month, 1),
                              now,
                            ),
                          ),
                          const SizedBox(width: 6),
                          presetChip(
                            '90 Days',
                            () => widget.onDateQuickSelect!(
                              now.subtract(const Duration(days: 90)),
                              now,
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  const Spacer(),
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: () {
                    IcareFluidMotion.lightImpactHaptic(
                      !IcareFluidMotion.isReduced(context),
                    );
                    setState(() => _expandedOnMobile = !_expandedOnMobile);
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: _expandedOnMobile
                          ? tokens.brandSoftBg
                          : tokens.surfaceHover,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: _expandedOnMobile
                            ? tokens.brandPrimary.withValues(alpha: 0.45)
                            : tokens.borderSubtle.withValues(alpha: 0.7),
                        width: 0.8,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _expandedOnMobile
                              ? Icons.expand_less_rounded
                              : Icons.tune_rounded,
                          size: 15,
                          color: _expandedOnMobile
                              ? tokens.brandPrimary
                              : tokens.textSecondary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Filters',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: _expandedOnMobile
                                ? tokens.brandPrimary
                                : tokens.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            if (_expandedOnMobile) ...[
              const SizedBox(height: 12),
              Divider(
                height: 0.5,
                thickness: 0.5,
                color: tokens.borderSubtle.withValues(alpha: 0.75),
              ),
              const SizedBox(height: 12),
              widget.child,
            ],
          ],
        ),
      );
    }

    return IcareCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          widget.child,
          if (widget.onDateQuickSelect != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Presets:',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.textMuted,
                  ),
                ),
                presetChip('Today', () => widget.onDateQuickSelect!(now, now)),
                presetChip(
                  '7 Days',
                  () => widget.onDateQuickSelect!(
                    now.subtract(const Duration(days: 7)),
                    now,
                  ),
                ),
                presetChip(
                  'This Month',
                  () => widget.onDateQuickSelect!(
                    DateTime(now.year, now.month, 1),
                    now,
                  ),
                ),
                presetChip(
                  '90 Days',
                  () => widget.onDateQuickSelect!(
                    now.subtract(const Duration(days: 90)),
                    now,
                  ),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: Text(widget.showCardView ? 'Card View' : 'Table View'),
                  avatar: Icon(
                    widget.showCardView
                        ? Icons.view_agenda_outlined
                        : Icons.table_chart_outlined,
                    size: 14,
                  ),
                  selected: widget.showCardView,
                  onSelected: (v) => widget.onToggleView(!widget.showCardView),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

bool _isCurrencyColumn(String col) {
  final l = col.toLowerCase();
  return l.contains('amount') ||
      l.contains('deposit') ||
      l.contains('withdrawal') ||
      l.contains('balance') ||
      l.contains('principal') ||
      l.contains('expected') ||
      l.contains('paid') ||
      l.contains('actual') ||
      l.contains('variance') ||
      l.contains('debit') ||
      l.contains('credit') ||
      l.contains('recovered') ||
      l.contains('overdue') ||
      l.contains('repayment');
}

String formatAuditCellValue(String col, dynamic rawVal) {
  if (rawVal == null) return '-';
  if (rawVal is num && _isCurrencyColumn(col)) {
    return formatAuditNaira(rawVal.toDouble());
  }
  final s = rawVal.toString().trim();
  return s.isEmpty ? '-' : s;
}

Widget buildAuditDataDisplay(
  BuildContext context, {
  required List<Map<String, dynamic>> records,
  required List<String> columns,
  required bool forceCardView,
  String emptyMessage = 'No records match the selected filters.',
}) {
  if (records.isEmpty) {
    return buildAuditEmptyCard(context, emptyMessage);
  }

  return LayoutBuilder(
    builder: (context, constraints) {
      final isMobile = IcareSpacing.isMobile(context);
      final useCards = forceCardView || isMobile;
      final tokens = IcareSurfaceTokens.of(context);

      if (useCards) {
        return IcareGroupedListCard(
          dividerIndent: 64,
          children: records.map((r) {
            final primaryCol = columns.isNotEmpty ? columns.first : 'Record';
            final secondCol = columns.length > 1 ? columns[1] : '';
            final statusVal = r['Status']?.toString() ?? r['status']?.toString();
            final amountKey = columns.firstWhere(
              (c) => _isCurrencyColumn(c) && r[c] != null,
              orElse: () => '',
            );
            final primaryStr = formatAuditCellValue(primaryCol, r[primaryCol]);
            final secondStr = secondCol.isNotEmpty
                ? formatAuditCellValue(secondCol, r[secondCol])
                : '';
            final title = secondStr.isNotEmpty && secondStr != '-'
                ? (primaryCol.toLowerCase().contains('date') ||
                        primaryCol.toLowerCase().contains('timestamp')
                    ? secondStr
                    : '$primaryStr · $secondStr')
                : primaryStr;

            final metaParts = <String>[];
            for (final c in columns) {
              if (c == primaryCol ||
                  c == secondCol ||
                  c == amountKey ||
                  c == 'Status' ||
                  c == 'status') {
                continue;
              }
              final v = formatAuditCellValue(c, r[c]);
              if (v != '-') metaParts.add(v);
              if (metaParts.length >= 3) break;
            }
            if (primaryCol.toLowerCase().contains('date') ||
                primaryCol.toLowerCase().contains('timestamp')) {
              if (primaryStr != '-') metaParts.insert(0, primaryStr);
            }

            return IcareGroupedListTile(
              leadingIcon: Icons.receipt_long_outlined,
              leadingColor: tokens.brandPrimary,
              leadingBg: tokens.brandSoftBg,
              title: title,
              subtitle: metaParts.isNotEmpty ? metaParts.join(' · ') : null,
              trailingAmount: amountKey.isNotEmpty
                  ? formatAuditCellValue(amountKey, r[amountKey])
                  : null,
              trailingBadge: statusVal != null && statusVal.isNotEmpty
                  ? IcareStatusBadge.fromStatus(statusVal)
                  : null,
              onTap: () {
                IcareFluidMotion.lightImpactHaptic(
                  !IcareFluidMotion.isReduced(context),
                );
                showAuditRowInspectorSheet(context, r, columns);
              },
            );
          }).toList(),
        );
      }

      return IcareDataTable(
        minWidth: math.max(constraints.maxWidth - 4, columns.length * 115.0),
        columns: [
          ...columns.map(
            (c) => DataColumn(
              label: Text(c),
              numeric: _isCurrencyColumn(c),
            ),
          ),
          const DataColumn(label: Text('Inspect')),
        ],
        rows: records.map((r) {
          return DataRow(
            cells: [
              ...columns.map((c) {
                final valStr = formatAuditCellValue(c, r[c]);
                if (c.toLowerCase() == 'status') {
                  return DataCell(IcareStatusBadge.fromStatus(valStr));
                }
                return DataCell(
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 210),
                    child: Text(
                      valStr,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: _isCurrencyColumn(c)
                            ? FontWeight.w700
                            : FontWeight.w500,
                        fontFeatures: _isCurrencyColumn(c)
                            ? const [FontFeature.tabularFigures()]
                            : null,
                      ),
                    ),
                  ),
                );
              }),
              DataCell(
                IconButton(
                  tooltip: 'Inspect Record Details',
                  icon: Icon(
                    Icons.visibility_outlined,
                    size: 18,
                    color: tokens.brandPrimary,
                  ),
                  onPressed: () =>
                      showAuditRowInspectorSheet(context, r, columns),
                ),
              ),
            ],
          );
        }).toList(),
      );
    },
  );
}

Future<void> showAuditRowInspectorSheet(
  BuildContext context,
  Map<String, dynamic> row,
  List<String> preferredColumns,
) async {
  bool showRaw = false;
  await showIcareAdaptiveSheet<void>(
    context: context,
    mobileBreakpoint: IcareSpacing.breakpointMobile,
    builder: (sheetCtx, isDialog) {
      return StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final tokens = IcareSurfaceTokens.of(sheetCtx);
          final displayEntries = <MapEntry<String, String>>[];
          for (final col in preferredColumns) {
            if (row.containsKey(col)) {
              displayEntries.add(
                MapEntry(col, formatAuditCellValue(col, row[col])),
              );
            }
          }
          if (displayEntries.isEmpty) {
            row.forEach((k, v) {
              if (!k.startsWith('_')) {
                displayEntries.add(MapEntry(k, formatAuditCellValue(k, v)));
              }
            });
          }

          return Material(
            color: tokens.surfaceElevated,
            borderRadius: isDialog
                ? BorderRadius.circular(16)
                : const BorderRadius.vertical(top: Radius.circular(20)),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.of(sheetCtx).viewInsets.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isDialog) ...[
                      const SizedBox(height: 10),
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: tokens.borderStrong.withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ],
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        isDialog ? 20 : 16,
                        isDialog ? 16 : 12,
                        8,
                        8,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.fact_check_outlined,
                            size: 20,
                            color: tokens.brandPrimary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              isDialog
                                  ? 'Transaction Record Inspector'
                                  : 'Record Inspector',
                              style: (isDialog
                                      ? const TextStyle(
                                          fontSize: 16.5,
                                          fontWeight: FontWeight.w800,
                                        )
                                      : IcareTypography.sheetTitleMobile)
                                  .copyWith(color: tokens.textPrimary),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.of(sheetCtx).pop(),
                          ),
                        ],
                      ),
                    ),
                    Divider(color: tokens.borderSubtle, height: 1),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          isDialog ? 20 : 16,
                          14,
                          isDialog ? 20 : 16,
                          12,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            IcareGroupedListCard(
                              children: displayEntries.map((entry) {
                                final isCurrency = _isCurrencyColumn(entry.key);
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        flex: 4,
                                        child: Text(
                                          entry.key,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: tokens.textMuted,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        flex: 6,
                                        child: entry.key.toLowerCase() ==
                                                'status'
                                            ? Align(
                                                alignment:
                                                    Alignment.centerRight,
                                                child:
                                                    IcareStatusBadge.fromStatus(
                                                  entry.value,
                                                ),
                                              )
                                            : Text(
                                                entry.value,
                                                textAlign: TextAlign.right,
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: isCurrency
                                                      ? FontWeight.w800
                                                      : FontWeight.w600,
                                                  color: tokens.textPrimary,
                                                  fontFeatures: isCurrency
                                                      ? const [
                                                          FontFeature
                                                              .tabularFigures()
                                                        ]
                                                      : null,
                                                ),
                                              ),
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                            if (row['_raw_record'] is Map) ...[
                              const SizedBox(height: 12),
                              SwitchListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                  'Show Underlying Record Snapshot',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.textSecondary,
                                  ),
                                ),
                                value: showRaw,
                                onChanged: (v) =>
                                    setSheetState(() => showRaw = v),
                              ),
                              if (showRaw)
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(12),
                                    border:
                                        Border.all(color: tokens.borderSubtle),
                                  ),
                                  child: SelectableText(
                                    const JsonEncoder.withIndent('  ')
                                        .convert(row['_raw_record']),
                                    style: TextStyle(
                                      fontFamily: 'JetBrains Mono',
                                      fontSize: 11,
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (!isDialog)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        child: SizedBox(
                          height: 46,
                          child: FilledButton(
                            onPressed: () => Navigator.of(sheetCtx).pop(),
                            child: const Text(
                              'Close',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );
}
