import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/errors/app_error_formatter.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../admin/presentation/widgets/admin_responsive.dart';
import '../data/datasources/finance_api_service.dart';
import '../data/models/finance_dashboard_models.dart';
import 'widgets/finance_bonus_tab.dart';
import 'widgets/finance_monthly_close_tab.dart';
import 'widgets/finance_treasury_tab.dart';

final financeActiveTabProvider = StateProvider.autoDispose<int>((ref) => 0);
final financePeriodProvider = StateProvider.autoDispose<FinancePeriod>(
  (ref) => FinancePeriod.today,
);
final financeDateProvider = StateProvider.autoDispose<DateTime>(
  (ref) => DateTime.now(),
);
final financeYearProvider = StateProvider.autoDispose<int>(
  (ref) => DateTime.now().year,
);
final financeMonthProvider = StateProvider.autoDispose<int>(
  (ref) => DateTime.now().month,
);

const List<String> _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// Dedicated Finance Manager (Account Manager / unit HO-FIN) Dashboard & Workspace.
/// Strictly zero emojis, zero internal GL/rule codes in UI copy, zero hardcoded figures.
class FinanceDashboardScreen extends ConsumerWidget {
  const FinanceDashboardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = IcareSurfaceTokens.of(context);
    final activeTab = ref.watch(financeActiveTabProvider).clamp(0, 2);
    final period = ref.watch(financePeriodProvider);
    final selectedDate = ref.watch(financeDateProvider);
    final year = ref.watch(financeYearProvider);
    final month = ref.watch(financeMonthProvider);

    final query = FinanceDashboardQuery(
      period: period.apiValue,
      year: year,
      month: month,
      businessDate: DateFormat('yyyy-MM-dd').format(selectedDate),
    );
    final asyncData = ref.watch(financeDashboardProvider(query));

    return AdminResponsiveContainer(
      padding: EdgeInsets.zero,
      builder: (ctx, size, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header + Period Switcher
            IcareCard(
              padding: EdgeInsets.all(size.isCompact ? 14 : 18),
              topAccentColor: tokens.brandPrimary,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: tokens.brandSoftBg,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: tokens.brandSoftBorder),
                            ),
                            child: Icon(
                              Icons.account_balance_outlined,
                              size: 20,
                              color: tokens.brandPrimary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Finance & Treasury Command',
                                  style: TextStyle(
                                    fontSize: size.isCompact ? 17 : 20,
                                    fontWeight: FontWeight.w800,
                                    color: tokens.textPrimary,
                                    letterSpacing: -0.3,
                                  ),
                                ),
                                Text(
                                  'Institutional liquidity, bonus qualification & monthly close oversight',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SegmentedButton<FinancePeriod>(
                              style: const ButtonStyle(
                                visualDensity: VisualDensity.compact,
                                padding: WidgetStatePropertyAll(
                                  EdgeInsets.symmetric(horizontal: 10),
                                ),
                              ),
                              segments: FinancePeriod.values
                                  .map(
                                    (p) => ButtonSegment<FinancePeriod>(
                                      value: p,
                                      label: Text(
                                        p.label,
                                        maxLines: 1,
                                        softWrap: false,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                  )
                                  .toList(),
                              selected: {period},
                              showSelectedIcon: false,
                              onSelectionChanged: (sel) {
                                if (sel.isNotEmpty) {
                                  ref
                                      .read(financePeriodProvider.notifier)
                                      .state = sel.first;
                                }
                              },
                            ),
                          ),
                          if (period == FinancePeriod.today)
                            OutlinedButton.icon(
                              onPressed: () async {
                                final picked = await showDatePicker(
                                  context: ctx,
                                  initialDate: selectedDate,
                                  firstDate: DateTime(2024, 1, 1),
                                  lastDate: DateTime(2030, 12, 31),
                                );
                                if (picked != null) {
                                  ref
                                      .read(financeDateProvider.notifier)
                                      .state = picked;
                                }
                              },
                              icon: const Icon(Icons.calendar_today, size: 14),
                              label: Text(
                                DateFormat('dd MMM yyyy').format(selectedDate),
                                style: const TextStyle(fontSize: 12),
                              ),
                            )
                          else if (period == FinancePeriod.month)
                            _monthYearPicker(ctx, ref, year, month)
                          else
                            _yearPicker(ref, year),
                          IconButton(
                            tooltip: 'Refresh Finance Dashboard',
                            onPressed: () =>
                                ref.invalidate(financeDashboardProvider(query)),
                            icon: Icon(
                              Icons.refresh,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  // 3 Clean Tabs
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _tabPill(
                          tokens: tokens,
                          ref: ref,
                          index: 0,
                          activeTab: activeTab,
                          icon: Icons.account_balance_wallet_outlined,
                          label: 'Treasury & Liquidity',
                        ),
                        const SizedBox(width: 8),
                        _tabPill(
                          tokens: tokens,
                          ref: ref,
                          index: 1,
                          activeTab: activeTab,
                          icon: Icons.verified_outlined,
                          label: 'Bonus & Payroll',
                        ),
                        const SizedBox(width: 8),
                        _tabPill(
                          tokens: tokens,
                          ref: ref,
                          index: 2,
                          activeTab: activeTab,
                          icon: Icons.event_available_outlined,
                          label: 'Monthly Close',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            // Body Content
            asyncData.when(
              loading: () => const Column(
                children: [
                  IcareSkeletonLoader(height: 110),
                  SizedBox(height: 14),
                  IcareSkeletonLoader(height: 220),
                  SizedBox(height: 14),
                  IcareSkeletonLoader(height: 280),
                ],
              ),
              error: (err, _) {
                final details = AppErrorDetails.from(err);
                return IcareCard(
                  topAccentColor: tokens.dangerDot,
                  child: Row(
                    children: [
                      Icon(Icons.error_outline, color: tokens.dangerDot),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              details.title,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                color: tokens.dangerText,
                              ),
                            ),
                            Text(
                              details.message,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: tokens.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      TextButton.icon(
                        onPressed: () =>
                            ref.invalidate(financeDashboardProvider(query)),
                        icon: const Icon(Icons.refresh, size: 16),
                        label: const Text('Retry'),
                      ),
                    ],
                  ),
                );
              },
              data: (data) => AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: activeTab == 0
                    ? FinanceTreasuryTab(
                        key: const ValueKey<String>('finance_tab_0'),
                        data: data,
                        size: size,
                        selectedDate: selectedDate,
                        ref: ref,
                      )
                    : (activeTab == 1
                        ? FinanceBonusTab(
                            key: const ValueKey<String>('finance_tab_1'),
                            data: data,
                            size: size,
                          )
                        : FinanceMonthlyCloseTab(
                            key: const ValueKey<String>('finance_tab_2'),
                            data: data,
                            size: size,
                            ref: ref,
                          )),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _tabPill({
    required IcareSurfaceTokens tokens,
    required WidgetRef ref,
    required int index,
    required int activeTab,
    required IconData icon,
    required String label,
  }) {
    final selected = activeTab == index;
    return InkWell(
      onTap: () => ref.read(financeActiveTabProvider.notifier).state = index,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: selected ? tokens.brandPrimaryDark : tokens.surfaceSubtle,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? tokens.brandPrimaryDark : tokens.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 16,
              color: selected ? Colors.white : tokens.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _monthYearPicker(
    BuildContext context,
    WidgetRef ref,
    int year,
    int month,
  ) {
    final years = List<int>.generate(5, (i) => DateTime.now().year - 2 + i);
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        DropdownButton<int>(
          value: month,
          underline: const SizedBox.shrink(),
          items: List.generate(
            12,
            (i) => DropdownMenuItem(
              value: i + 1,
              child: Text(
                _monthNames[i],
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          ),
          onChanged: (v) {
            if (v != null) ref.read(financeMonthProvider.notifier).state = v;
          },
        ),
        DropdownButton<int>(
          value: years.contains(year) ? year : years.last,
          underline: const SizedBox.shrink(),
          items: years
              .map(
                (y) => DropdownMenuItem(
                  value: y,
                  child: Text('$y', style: const TextStyle(fontSize: 12.5)),
                ),
              )
              .toList(),
          onChanged: (v) {
            if (v != null) ref.read(financeYearProvider.notifier).state = v;
          },
        ),
      ],
    );
  }

  Widget _yearPicker(WidgetRef ref, int year) {
    final years = List<int>.generate(5, (i) => DateTime.now().year - 2 + i);
    return DropdownButton<int>(
      value: years.contains(year) ? year : years.last,
      underline: const SizedBox.shrink(),
      items: years
          .map(
            (y) => DropdownMenuItem(
              value: y,
              child: Text('$y', style: const TextStyle(fontSize: 12.5)),
            ),
          )
          .toList(),
      onChanged: (v) {
        if (v != null) ref.read(financeYearProvider.notifier).state = v;
      },
    );
  }
}
