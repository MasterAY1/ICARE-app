import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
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

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Summary KPI Row
            LayoutBuilder(
              builder: (ctx, box) {
                final cols = box.maxWidth >= 980 ? 4 : (box.maxWidth >= 560 ? 2 : 1);
                final cardWidth = (box.maxWidth - (cols - 1) * 12) / cols;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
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
                        delta: CurrencyFormatter.formatNaira(data.summaryOutstandingBalance),
                        icon: Icons.account_balance_wallet_outlined,
                        topBorderColor: tokens.warningDot,
                      ),
                    ),
                    SizedBox(
                      width: cardWidth,
                      child: IcareMetricCard(
                        label: 'Group Savings Pool',
                        value: CurrencyFormatter.formatNaira(data.summaryGroupSavings),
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
              padding: const EdgeInsets.all(14),
              child: Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: isMobile ? double.infinity : 250,
                    child: TextField(
                      controller: _searchCtrl,
                      decoration: umInputDecoration(
                        context,
                        label: 'Search groups, number, leader, location',
                        prefixIcon: const Icon(Icons.search, size: 18),
                      ),
                      onChanged: (v) {
                        ref.read(gdGroupOffsetProvider.notifier).state = 0;
                        ref.read(gdGroupSearchProvider.notifier).state = v;
                      },
                    ),
                  ),
                  SizedBox(
                    width: isMobile ? double.infinity : 200,
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('g_off_$officerFilter'),
                      initialValue: officerFilter ?? 'ALL',
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(context, label: 'Credit Officer'),
                      items: [
                        const DropdownMenuItem(value: 'ALL', child: Text('All Officers')),
                        const DropdownMenuItem(value: 'UNASSIGNED', child: Text('Unassigned')),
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
                    ),
                  ),
                  SizedBox(
                    width: isMobile ? double.infinity : 165,
                    child: DropdownButtonFormField<String>(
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
                    ),
                  ),
                  SizedBox(
                    width: isMobile ? double.infinity : 160,
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('g_st_$statusFilter'),
                      initialValue: statusFilter ?? 'ALL',
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(context, label: 'Status'),
                      items: const [
                        DropdownMenuItem(value: 'ALL', child: Text('All Groups')),
                        DropdownMenuItem(value: 'Active', child: Text('Active')),
                        DropdownMenuItem(value: 'Inactive', child: Text('Inactive')),
                        DropdownMenuItem(value: 'EMPTY', child: Text('Empty Groups Only')),
                      ],
                      onChanged: (v) {
                        ref.read(gdGroupOffsetProvider.notifier).state = 0;
                        ref.read(gdGroupStatusFilterProvider.notifier).state =
                            (v == null || v == 'ALL') ? null : v;
                      },
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            if (data.items.isEmpty)
              IcareCard(
                child: Text(
                  'No groups match your current branch or filter selection.',
                  style: TextStyle(color: tokens.textMuted),
                ),
              )
            else if (isMobile)
              Column(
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
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: IcareCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${g.name}${g.groupNumber.isNotEmpty ? ' (#${g.groupNumber})' : ''}',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                  ),
                ),
                IcareStatusBadge.fromStatus(g.status),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '${g.branchName} • ${g.meetingDay}${g.meetingLocation.isNotEmpty ? ' • ${g.meetingLocation}' : ''}',
              style: TextStyle(fontSize: 12, color: tokens.textSecondary),
            ),
            const SizedBox(height: 4),
            Text(
              'Officer: ${g.officerName}',
              style: TextStyle(fontSize: 12, color: tokens.textSecondary),
            ),
            Text(
              'Leader: ${g.leaderName.isNotEmpty ? g.leaderName : 'Not assigned'} • Phone: ${g.leaderPhone ?? 'Not on file'}',
              style: TextStyle(fontSize: 12, color: tokens.textSecondary),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                Text(
                  'Members: ${g.memberCount}',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5, color: tokens.textPrimary),
                ),
                Text(
                  'Outstanding: ${CurrencyFormatter.formatNaira(g.outstandingBalance)}',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 12.5,
                    color: tokens.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  'Savings: ${CurrencyFormatter.formatNaira(g.groupSavingsBalance)}',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: tokens.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  onPressed: () => showGroupRosterDialog(context: context, ref: ref, group: g),
                  icon: const Icon(Icons.visibility_outlined, size: 16),
                  label: const Text('Roster'),
                ),
                OutlinedButton.icon(
                  onPressed: () => widget.onInspectGroupInMembersTab(g.groupId),
                  icon: const Icon(Icons.people_outline, size: 16),
                  label: const Text('Members'),
                ),
                if (canWrite) ...[
                  OutlinedButton.icon(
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
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text('Edit'),
                  ),
                  OutlinedButton.icon(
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
                    icon: const Icon(Icons.swap_horiz, size: 16),
                    label: const Text('Reassign CO'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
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
