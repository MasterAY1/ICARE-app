import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/theme/icare_typography.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_grouped_list_card.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/models/groups_directory_models.dart';
import '../providers/groups_directory_providers.dart';
import 'gd_dialogs.dart';
import 'um_shared_widgets.dart';

class GdGroupsTab extends ConsumerStatefulWidget {
  final bool isAdmin;
  final bool isReadOnly;
  final String? activeBranchId;
  final VoidCallback onRefreshAll;
  final GdFlashCallback onFlash;
  final void Function(String groupId) onInspectGroupInMembersTab;

  const GdGroupsTab({
    super.key,
    required this.isAdmin,
    required this.isReadOnly,
    required this.activeBranchId,
    required this.onRefreshAll,
    required this.onFlash,
    required this.onInspectGroupInMembersTab,
  });

  @override
  ConsumerState<GdGroupsTab> createState() => _GdGroupsTabState();
}

class _GdGroupsTabState extends ConsumerState<GdGroupsTab> {
  final _searchCtrl = TextEditingController();
  bool _showMobileFilters = false;

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final asyncGroups = ref.watch(groupsDirectoryListProvider);
    final officerFilter = ref.watch(gdGroupOfficerFilterProvider);
    final dayFilter = ref.watch(gdGroupMeetingDayFilterProvider);
    final statusFilter = ref.watch(gdGroupStatusFilterProvider);
    final offset = ref.watch(gdGroupOffsetProvider);

    return asyncGroups.when(
      loading: () => const Column(
        children: [
          IcareSkeletonLoader(height: 96),
          SizedBox(height: 12),
          IcareSkeletonLoader(height: 300),
        ],
      ),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(groupsDirectoryListProvider),
      ),
      data: (data) {
        final isMobile = IcareSpacing.isMobile(context);
        final officers = data.availableOfficers;
        final meetingDays = data.meetingDays.isNotEmpty ? data.meetingDays : gdMeetingDays;
        final hasActiveFilters = officerFilter != null ||
            dayFilter != null ||
            statusFilter != null;

        final officerDropdown = DropdownButtonFormField<String>(
          key: ValueKey('g_off_$officerFilter'),
          initialValue: officerFilter ?? 'ALL',
          isExpanded: true,
          dropdownColor: tokens.surfaceElevated,
          decoration: umInputDecoration(context, label: 'Credit Officer'),
          items: [
            const DropdownMenuItem(value: 'ALL', child: Text('All Officers')),
            const DropdownMenuItem(
              value: 'UNASSIGNED',
              child: Text('Unassigned'),
            ),
            ...officers.map(
              (o) => DropdownMenuItem(
                value: o.officerId,
                child: Text(o.displayLabel, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
          onChanged: (v) {
            ref.read(gdGroupOffsetProvider.notifier).state = 0;
            ref.read(gdGroupOfficerFilterProvider.notifier).state =
                (v == null || v == 'ALL') ? null : v;
          },
        );
        final dayDropdown = DropdownButtonFormField<String>(
          key: ValueKey('g_day_$dayFilter'),
          initialValue: dayFilter ?? 'ALL',
          isExpanded: true,
          dropdownColor: tokens.surfaceElevated,
          decoration: umInputDecoration(context, label: 'Meeting Day'),
          items: [
            const DropdownMenuItem(value: 'ALL', child: Text('All Days')),
            ...meetingDays.map(
              (d) => DropdownMenuItem(value: d, child: Text(d)),
            ),
          ],
          onChanged: (v) {
            ref.read(gdGroupOffsetProvider.notifier).state = 0;
            ref.read(gdGroupMeetingDayFilterProvider.notifier).state =
                (v == null || v == 'ALL') ? null : v;
          },
        );
        final statusDropdown = DropdownButtonFormField<String>(
          key: ValueKey('g_st_$statusFilter'),
          initialValue: statusFilter ?? 'ALL',
          isExpanded: true,
          dropdownColor: tokens.surfaceElevated,
          decoration: umInputDecoration(context, label: 'Status'),
          items: const [
            DropdownMenuItem(value: 'ALL', child: Text('All Groups')),
            DropdownMenuItem(value: 'Active', child: Text('Active')),
            DropdownMenuItem(value: 'Inactive', child: Text('Inactive')),
            DropdownMenuItem(
              value: 'EMPTY',
              child: Text('Empty Groups Only'),
            ),
          ],
          onChanged: (v) {
            ref.read(gdGroupOffsetProvider.notifier).state = 0;
            ref.read(gdGroupStatusFilterProvider.notifier).state =
                (v == null || v == 'ALL') ? null : v;
          },
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Summary KPI Row
            LayoutBuilder(
              builder: (ctx, box) {
                final cols = isMobile
                    ? 2
                    : (box.maxWidth >= 980 ? 4 : (box.maxWidth >= 560 ? 2 : 1));
                final gap = isMobile ? 8.0 : 12.0;
                final cardWidth = (box.maxWidth - (cols - 1) * gap) / cols;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Operational Groups',
                        value: '${data.summaryTotalGroups}',
                        delta: data.summaryEmptyGroups > 0
                            ? '${data.summaryEmptyGroups} empty groups'
                            : 'All groups populated',
                        icon: Icons.groups_outlined,
                        isFullEmerald: true,
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Branch Members',
                        value: '${data.summaryTotalMembers}',
                        delta: data.summaryUngroupedMembers > 0
                            ? '${data.summaryUngroupedMembers} ungrouped'
                            : 'All grouped',
                        icon: Icons.people_outline,
                        topBorderColor: tokens.infoDot,
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Active Loans',
                        value: '${data.summaryActiveLoans}',
                        delta: CurrencyFormatter.formatNaira(
                          data.summaryOutstandingBalance,
                        ),
                        icon: Icons.account_balance_wallet_outlined,
                        topBorderColor: tokens.warningDot,
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Group Savings Pool',
                        value: CurrencyFormatter.formatNaira(
                          data.summaryGroupSavings,
                        ),
                        delta: 'Communal branch reserves',
                        icon: Icons.savings_outlined,
                        topBorderColor: tokens.brandPrimary,
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 14),

            // Filter Bar
            IcareCard(
              padding: EdgeInsets.all(isMobile ? 12 : 14),
              child: isMobile
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _searchCtrl,
                                decoration: umInputDecoration(
                                  context,
                                  hint: 'Search groups or leader...',
                                  prefixIcon: const Icon(
                                    Icons.search,
                                    size: 18,
                                  ),
                                ),
                                onChanged: (v) {
                                  ref
                                      .read(gdGroupOffsetProvider.notifier)
                                      .state = 0;
                                  ref
                                      .read(gdGroupSearchProvider.notifier)
                                      .state = v;
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilterChip(
                              selected: _showMobileFilters || hasActiveFilters,
                              avatar: Icon(
                                Icons.tune_rounded,
                                size: 15,
                                color: (_showMobileFilters || hasActiveFilters)
                                    ? tokens.brandPrimary
                                    : tokens.textSecondary,
                              ),
                              label: const Text('Filters'),
                              onSelected: (v) {
                                IcareFluidMotion.lightImpactHaptic(
                                  !IcareFluidMotion.isReduced(context),
                                );
                                setState(
                                  () => _showMobileFilters = !_showMobileFilters,
                                );
                              },
                            ),
                          ],
                        ),
                        if (_showMobileFilters) ...[
                          const SizedBox(height: 10),
                          officerDropdown,
                          const SizedBox(height: 10),
                          dayDropdown,
                          const SizedBox(height: 10),
                          statusDropdown,
                        ],
                      ],
                    )
                  : Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: 250,
                          child: TextField(
                            controller: _searchCtrl,
                            decoration: umInputDecoration(
                              context,
                              label:
                                  'Search groups, number, leader, location',
                              prefixIcon: const Icon(Icons.search, size: 18),
                            ),
                            onChanged: (v) {
                              ref.read(gdGroupOffsetProvider.notifier).state =
                                  0;
                              ref.read(gdGroupSearchProvider.notifier).state =
                                  v;
                            },
                          ),
                        ),
                        SizedBox(width: 200, child: officerDropdown),
                        SizedBox(width: 165, child: dayDropdown),
                        SizedBox(width: 160, child: statusDropdown),
                      ],
                    ),
            ),
            const SizedBox(height: 14),

            if (data.items.isEmpty)
              buildUmEmptyState(
                context,
                icon: Icons.groups_outlined,
                mobileTitle: 'No matching groups',
                desktopMessage:
                    'No groups match your current branch or filter selection.',
              )
            else if (isMobile)
              IcareGroupedListCard(
                children: data.items
                    .map((g) => _buildMobileGroupCard(context, data, g))
                    .toList(),
              )
            else
              _buildDesktopGroupsTable(context, data),

            if (data.total > data.limit) ...[
              const SizedBox(height: 12),
              _PaginationRow(
                total: data.total,
                limit: data.limit,
                offset: offset,
                onPage: (nextOffset) =>
                    ref.read(gdGroupOffsetProvider.notifier).state = nextOffset,
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildDesktopGroupsTable(BuildContext context, GroupDirectoryListResponseModel data) {
    final tokens = IcareSurfaceTokens.of(context);
    final canWrite = !widget.isReadOnly && !data.isReadOnly;

    return IcareDataTable(
      minWidth: 1080,
      columns: const [
        DataColumn(label: Text('Group')),
        DataColumn(label: Text('Meeting')),
        DataColumn(label: Text('Credit Officer')),
        DataColumn(label: Text('Group Leader & Phone')),
        DataColumn(label: Text('Status')),
        DataColumn(label: Text('Members & Lifecycle')),
        DataColumn(label: Text('Loans & Group Savings')),
        DataColumn(label: Text('Actions')),
      ],
      rows: data.items.map((g) {
        return DataRow(
          cells: [
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    g.name,
                    style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary),
                  ),
                  Text(
                    '${g.groupNumber.isNotEmpty ? '#${g.groupNumber} • ' : ''}${g.branchName}',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(g.meetingDay, style: TextStyle(fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                  Text(
                    g.meetingLocation.isNotEmpty ? g.meetingLocation : 'Location not set',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            DataCell(
              Text(
                g.officerName,
                style: TextStyle(fontWeight: FontWeight.w500, color: tokens.textPrimary),
              ),
            ),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    g.leaderName.isNotEmpty ? g.leaderName : 'Not assigned',
                    style: TextStyle(fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  ),
                  Text(
                    g.leaderPhone ?? 'Not on file',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: g.leaderPhone != null ? tokens.textSecondary : tokens.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            DataCell(IcareStatusBadge.fromStatus(g.status)),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${g.memberCount} members',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: g.memberCount == 0 ? tokens.textMuted : tokens.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    'Reg:${g.lifecycle.registered} OnLoan:${g.lifecycle.onLoan} Comp:${g.lifecycle.completed} Def:${g.lifecycle.defaulters} Cls:${g.lifecycle.closed}',
                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${g.activeLoanCount} loans • ${CurrencyFormatter.formatNaira(g.outstandingBalance)}',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    'Sav: ${CurrencyFormatter.formatNaira(g.groupSavingsBalance)}',
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: tokens.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'View Group Roster',
                    icon: const Icon(Icons.visibility_outlined, size: 18),
                    onPressed: () => showGroupRosterDialog(
                      context: context,
                      ref: ref,
                      group: g,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Filter Members Tab by Group',
                    icon: const Icon(Icons.people_outline, size: 18),
                    onPressed: () => widget.onInspectGroupInMembersTab(g.groupId),
                  ),
                  if (canWrite) ...[
                    IconButton(
                      tooltip: 'Edit Group & Leader',
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      onPressed: () async {
                        final saved = await showCreateOrEditGroupDialog(
                          context: context,
                          ref: ref,
                          isAdmin: widget.isAdmin,
                          availableBranches: data.availableBranches,
                          availableOfficers: data.availableOfficers,
                          defaultBranchId: widget.activeBranchId,
                          existing: g,
                          onFlash: widget.onFlash,
                        );
                        if (saved == true) widget.onRefreshAll();
                      },
                    ),
                    IconButton(
                      tooltip: 'Reassign Credit Officer',
                      icon: const Icon(Icons.swap_horiz, size: 18),
                      onPressed: () async {
                        final moved = await showReassignGroupOfficerDialog(
                          context: context,
                          ref: ref,
                          group: g,
                          availableOfficers: data.availableOfficers,
                          onFlash: widget.onFlash,
                        );
                        if (moved == true) widget.onRefreshAll();
                      },
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      }).toList(),
    );
  }

  Widget _buildMobileGroupCard(
    BuildContext context,
    GroupDirectoryListResponseModel data,
    GroupDirectoryItemModel g,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    final canWrite = !widget.isReadOnly && !data.isReadOnly;
    final title =
        '${g.name}${g.groupNumber.isNotEmpty ? ' (#${g.groupNumber})' : ''}';
    final initials = g.name.trim().isEmpty
        ? 'G'
        : g.name
            .trim()
            .split(RegExp(r'\s+'))
            .take(2)
            .map((part) => part[0].toUpperCase())
            .join();
    return IcareGroupedListTile(
      monogramText: initials,
      leadingColor: tokens.brandPrimary,
      leadingBg: tokens.brandSoftBg,
      title: title,
      subtitle:
          '${g.branchName} · ${g.meetingDay} · ${g.officerName} · ${g.memberCount} members',
      trailingAmount: CurrencyFormatter.formatNaira(g.outstandingBalance),
      trailingBadge: IcareStatusBadge.fromStatus(g.status),
      onTap: () {
        IcareFluidMotion.lightImpactHaptic(
          !IcareFluidMotion.isReduced(context),
        );
        _openGroupActionSheet(context, data, g, canWrite: canWrite);
      },
    );
  }

  Future<void> _openGroupActionSheet(
    BuildContext context,
    GroupDirectoryListResponseModel data,
    GroupDirectoryItemModel g, {
    required bool canWrite,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final title =
        '${g.name}${g.groupNumber.isNotEmpty ? ' (#${g.groupNumber})' : ''}';
    return showIcareAdaptiveSheet<void>(
      context: context,
      mobileHeightFactor: 0.72,
      peekHeightFactor: 0.56,
      fitContent: true,
      builder: (sheetCtx, isDialog) {
        Widget detailRow(String label, String value, {Color? valueColor}) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 112,
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: tokens.textMuted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    value,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 13,
                      color: valueColor ?? tokens.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          );
        }

        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              10,
              16,
              MediaQuery.of(sheetCtx).viewInsets.bottom + 16,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isDialog)
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: tokens.borderSubtle,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: IcareTypography.sheetTitleMobile
                              .copyWith(color: tokens.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IcareStatusBadge.fromStatus(g.status),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.surfaceHover,
                      borderRadius:
                          BorderRadius.circular(IcareSpacing.radiusInputMobile),
                    ),
                    child: Column(
                      children: [
                        detailRow('Branch', g.branchName),
                        detailRow(
                          'Meeting',
                          g.meetingLocation.isNotEmpty
                              ? '${g.meetingDay} · ${g.meetingLocation}'
                              : g.meetingDay,
                        ),
                        detailRow('Officer', g.officerName),
                        detailRow(
                          'Leader',
                          g.leaderName.isNotEmpty
                              ? g.leaderName
                              : 'Not assigned',
                        ),
                        detailRow('Phone', g.leaderPhone ?? 'Not on file'),
                        detailRow('Members', '${g.memberCount}'),
                        detailRow(
                          'Outstanding',
                          CurrencyFormatter.formatNaira(g.outstandingBalance),
                        ),
                        detailRow(
                          'Savings',
                          CurrencyFormatter.formatNaira(g.groupSavingsBalance),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            Navigator.of(sheetCtx).pop();
                            showGroupRosterDialog(
                              context: context,
                              ref: ref,
                              group: g,
                            );
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(46),
                          ),
                          icon: const Icon(Icons.visibility_outlined, size: 17),
                          label: const Text('Roster'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () {
                            Navigator.of(sheetCtx).pop();
                            widget.onInspectGroupInMembersTab(g.groupId);
                          },
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(46),
                          ),
                          icon: const Icon(Icons.people_outline, size: 17),
                          label: const Text('Members'),
                        ),
                      ),
                    ],
                  ),
                  if (canWrite) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              Navigator.of(sheetCtx).pop();
                              final saved = await showCreateOrEditGroupDialog(
                                context: context,
                                ref: ref,
                                isAdmin: widget.isAdmin,
                                availableBranches: data.availableBranches,
                                availableOfficers: data.availableOfficers,
                                defaultBranchId: widget.activeBranchId,
                                existing: g,
                                onFlash: widget.onFlash,
                              );
                              if (saved == true) widget.onRefreshAll();
                            },
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(46),
                            ),
                            icon: const Icon(Icons.edit_outlined, size: 17),
                            label: const Text('Edit'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              Navigator.of(sheetCtx).pop();
                              final moved =
                                  await showReassignGroupOfficerDialog(
                                context: context,
                                ref: ref,
                                group: g,
                                availableOfficers: data.availableOfficers,
                                onFlash: widget.onFlash,
                              );
                              if (moved == true) widget.onRefreshAll();
                            },
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(46),
                            ),
                            icon: const Icon(Icons.swap_horiz, size: 17),
                            label: const Text('Reassign CO'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PaginationRow extends StatelessWidget {
  final int total;
  final int limit;
  final int offset;
  final void Function(int nextOffset) onPage;

  const _PaginationRow({
    required this.total,
    required this.limit,
    required this.offset,
    required this.onPage,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final start = total == 0 ? 0 : offset + 1;
    final end = (offset + limit) > total ? total : (offset + limit);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            'Showing $start–$end of $total records',
            style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
          ),
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton(
              onPressed: offset <= 0 ? null : () => onPage((offset - limit).clamp(0, total)),
              child: const Text('Previous'),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: (offset + limit) >= total ? null : () => onPage(offset + limit),
              child: const Text('Next'),
            ),
          ],
        ),
      ],
    );
  }
}
