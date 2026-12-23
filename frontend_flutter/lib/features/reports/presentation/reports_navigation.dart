import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Unified Reports & Export section identifiers exposed in the side menu
/// (desktop sidebar & mobile drawer) and single-row mobile switcher.
enum ReportSection {
  overview,
  depositStatement,
  creditStatement,
  receiptsAndPayments,
  annex1Sundry,
  trialBalance,
  officersSummary,
  bankReconciliation,
  exports,
}

/// Immutable descriptor for a single Reports & Export side-menu item.
class ReportNavItem {
  final ReportSection section;
  final String label;
  final IconData icon;
  final IconData activeIcon;

  const ReportNavItem({
    required this.section,
    required this.label,
    required this.icon,
    required this.activeIcon,
  });
}

/// Active section inside Reports & Export across BM, AM, and HO Oversight roles.
final activeReportSectionProvider =
    StateProvider<ReportSection>((ref) => ReportSection.overview);

/// Whether the expandable `Reports & Export` group is open in the side menu.
final reportsSidebarExpandedProvider = StateProvider<bool>((ref) => false);

/// Tells Reports views whether the parent shell provides a persistent desktop
/// sidebar so they can avoid rendering a duplicate in-page navigation bar.
class ReportsShellScope extends InheritedWidget {
  final bool hasSidebarNavigation;

  const ReportsShellScope({
    super.key,
    required this.hasSidebarNavigation,
    required super.child,
  });

  static bool hasSidebarOf(BuildContext context) {
    return context
            .dependOnInheritedWidgetOfExactType<ReportsShellScope>()
            ?.hasSidebarNavigation ??
        false;
  }

  @override
  bool updateShouldNotify(ReportsShellScope oldWidget) =>
      hasSidebarNavigation != oldWidget.hasSidebarNavigation;
}

/// Returns role-appropriate side-menu sub-tabs for Reports & Export.
///
/// Strictly zero emojis and zero internal GL/rule identifiers.
List<ReportNavItem> reportNavItemsForRole({
  required bool isBm,
  required bool isAm,
  required bool isHoOversight,
}) {
  final ReportNavItem overviewItem = isHoOversight
      ? const ReportNavItem(
          section: ReportSection.overview,
          label: 'Branches & Charts',
          icon: Icons.verified_outlined,
          activeIcon: Icons.verified,
        )
      : (isAm
          ? const ReportNavItem(
              section: ReportSection.overview,
              label: 'Regional Overview',
              icon: Icons.hub_outlined,
              activeIcon: Icons.hub,
            )
          : const ReportNavItem(
              section: ReportSection.overview,
              label: 'Branch Overview',
              icon: Icons.space_dashboard_outlined,
              activeIcon: Icons.space_dashboard,
            ));

  final ReportNavItem exportItem = isHoOversight
      ? const ReportNavItem(
          section: ReportSection.exports,
          label: 'Export Vault',
          icon: Icons.download_for_offline_outlined,
          activeIcon: Icons.download_for_offline,
        )
      : const ReportNavItem(
          section: ReportSection.exports,
          label: 'Exports & Downloads',
          icon: Icons.download_outlined,
          activeIcon: Icons.download,
        );

  return <ReportNavItem>[
    overviewItem,
    const ReportNavItem(
      section: ReportSection.depositStatement,
      label: 'Deposit Statement',
      icon: Icons.savings_outlined,
      activeIcon: Icons.savings,
    ),
    const ReportNavItem(
      section: ReportSection.creditStatement,
      label: 'Credit Statement',
      icon: Icons.credit_card_outlined,
      activeIcon: Icons.credit_card,
    ),
    const ReportNavItem(
      section: ReportSection.receiptsAndPayments,
      label: 'Receipts & Payments',
      icon: Icons.receipt_long_outlined,
      activeIcon: Icons.receipt_long,
    ),
    const ReportNavItem(
      section: ReportSection.annex1Sundry,
      label: 'Annex-1 Sundry',
      icon: Icons.pie_chart_outline,
      activeIcon: Icons.pie_chart,
    ),
    const ReportNavItem(
      section: ReportSection.trialBalance,
      label: 'Trial Balance',
      icon: Icons.balance_outlined,
      activeIcon: Icons.balance,
    ),
    const ReportNavItem(
      section: ReportSection.officersSummary,
      label: 'Officers Summary',
      icon: Icons.people_alt_outlined,
      activeIcon: Icons.people_alt,
    ),
    const ReportNavItem(
      section: ReportSection.bankReconciliation,
      label: 'Bank Reconciliation',
      icon: Icons.account_balance_outlined,
      activeIcon: Icons.account_balance,
    ),
    exportItem,
  ];
}

/// Maps statement sections to the existing `0..6` statement renderer index.
int? subTabIndexForSection(ReportSection section) {
  switch (section) {
    case ReportSection.depositStatement:
      return 0;
    case ReportSection.creditStatement:
      return 1;
    case ReportSection.receiptsAndPayments:
      return 2;
    case ReportSection.annex1Sundry:
      return 3;
    case ReportSection.trialBalance:
      return 4;
    case ReportSection.officersSummary:
      return 5;
    case ReportSection.bankReconciliation:
      return 6;
    case ReportSection.overview:
    case ReportSection.exports:
      return null;
  }
}

/// Maps legacy statement sub-tab indices (`0..6`) to [ReportSection].
ReportSection sectionForSubTabIndex(int index) {
  switch (index) {
    case 0:
      return ReportSection.depositStatement;
    case 1:
      return ReportSection.creditStatement;
    case 2:
      return ReportSection.receiptsAndPayments;
    case 3:
      return ReportSection.annex1Sundry;
    case 4:
      return ReportSection.trialBalance;
    case 5:
      return ReportSection.officersSummary;
    case 6:
      return ReportSection.bankReconciliation;
    default:
      return ReportSection.depositStatement;
  }
}

bool isStatementSection(ReportSection section) =>
    subTabIndexForSection(section) != null;

/// Returns the human-friendly title for the active [ReportSection].
String reportSectionTitle(
  ReportSection section, {
  required bool isBm,
  required bool isAm,
  required bool isHoOversight,
}) {
  final items = reportNavItemsForRole(
    isBm: isBm,
    isAm: isAm,
    isHoOversight: isHoOversight,
  );
  for (final item in items) {
    if (item.section == section) return item.label;
  }
  return items.first.label;
}
