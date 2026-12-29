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
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/models/groups_directory_models.dart';
import '../providers/groups_directory_providers.dart';
import 'gd_dialogs.dart';
import 'um_shared_widgets.dart';

class GdMembersTab extends ConsumerStatefulWidget {
  final bool isReadOnly;
  final VoidCallback onRefreshAll;
  final GdFlashCallback onFlash;

  const GdMembersTab({
    super.key,
    required this.isReadOnly,
    required this.onRefreshAll,
    required this.onFlash,
  });

  @override
  ConsumerState<GdMembersTab> createState() => _GdMembersTabState();
}

class _GdMembersTabState extends ConsumerState<GdMembersTab> {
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
    final asyncMembers = ref.watch(membersDirectoryListProvider);
    final groupFilter = ref.watch(gdMemberGroupFilterProvider);
    final officerFilter = ref.watch(gdMemberOfficerFilterProvider);
    final dayFilter = ref.watch(gdMemberMeetingDayFilterProvider);
    final statusFilter = ref.watch(gdMemberStatusFilterProvider);
    final overdueOnly = ref.watch(gdMemberOverdueOnlyProvider);
    final offset = ref.watch(gdMemberOffsetProvider);

    return asyncMembers.when(
      loading: () => const Column(
        children: [
          IcareSkeletonLoader(height: 86),
          SizedBox(height: 12),
          IcareSkeletonLoader(height: 300),
        ],
      ),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(membersDirectoryListProvider),
      ),
      data: (data) {
        final isMobile = IcareSpacing.isMobile(context);
        final lc = data.lifecycleSummary;
        final canWrite = !widget.isReadOnly && !data.isReadOnly;
        final hasActiveFilters = groupFilter != null ||
            officerFilter != null ||
            dayFilter != null;

        final tiles = <({String key, String label, int count, Color accent})>[
          (key: 'ALL', label: 'All Members', count: lc.total, accent: tokens.brandPrimary),
          (key: 'Registered', label: 'Registered', count: lc.registered, accent: tokens.warningDot),
          (key: 'On Loan', label: 'On Loan', count: lc.onLoan, accent: tokens.infoDot),
          (key: 'Completed', label: 'Completed', count: lc.completed, accent: tokens.brandPrimary),
          (key: 'Defaulters', label: 'Defaulters', count: lc.defaulters, accent: tokens.dangerDot),
          (key: 'Closed', label: 'Closed', count: lc.closed, accent: tokens.textMuted),
        ];

        final tileWidgets = [
          for (final t in tiles)
            _StatusGridTile(
              label: t.label,
              count: t.count,
              accent: t.accent,
              selected:
                  (statusFilter ?? 'ALL').toLowerCase() == t.key.toLowerCase(),
              onTap: () {
                IcareFluidMotion.lightImpactHaptic(
                  !IcareFluidMotion.isReduced(context),
                );
                ref.read(gdMemberOffsetProvider.notifier).state = 0;
                ref.read(gdMemberStatusFilterProvider.notifier).state =
                    t.key == 'ALL' ? null : t.key;
              },
            ),
          for (final entry in lc.extraCounts.entries)
            _StatusGridTile(
              label: entry.key,
              count: entry.value,
              accent: tokens.textSecondary,
              selected:
                  (statusFilter ?? '').toLowerCase() == entry.key.toLowerCase(),
              onTap: () {
                IcareFluidMotion.lightImpactHaptic(
                  !IcareFluidMotion.isReduced(context),
                );
                ref.read(gdMemberOffsetProvider.notifier).state = 0;
                ref.read(gdMemberStatusFilterProvider.notifier).state =
                    entry.key;
              },
            ),
        ];

        final groupDropdown = DropdownButtonFormField<String>(
          key: ValueKey('m_grp_$groupFilter'),
          initialValue: groupFilter ?? 'ALL',
          isExpanded: true,
          dropdownColor: tokens.surfaceElevated,
          decoration: umInputDecoration(context, label: 'Group Filter'),
          items: [
            const DropdownMenuItem(value: 'ALL', child: Text('All Groups')),
            DropdownMenuItem(
              value: 'INDIVIDUAL',
              child: Text('Ungrouped / Individual (${data.ungroupedCount})'),
            ),
            ...data.availableGroups.map(
              (g) => DropdownMenuItem(
                value: g.groupId,
                child: Text(
                  '${g.name}${g.groupNumber.isNotEmpty ? ' (#${g.groupNumber})' : ''}',
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ],
          onChanged: (v) {
            ref.read(gdMemberOffsetProvider.notifier).state = 0;
            ref.read(gdMemberGroupFilterProvider.notifier).state =
                (v == null || v == 'ALL') ? null : v;
          },
        );
        final officerDropdown = DropdownButtonFormField<String>(
          key: ValueKey('m_off_$officerFilter'),
          initialValue: officerFilter ?? 'ALL',
          isExpanded: true,
          dropdownColor: tokens.surfaceElevated,
          decoration: umInputDecoration(context, label: 'Credit Officer'),
          items: [
            const DropdownMenuItem(value: 'ALL', child: Text('All Officers')),
            ...data.availableOfficers.map(
              (o) => DropdownMenuItem(
                value: o.officerId,
                child: Text(o.displayLabel, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
          onChanged: (v) {
            ref.read(gdMemberOffsetProvider.notifier).state = 0;
            ref.read(gdMemberOfficerFilterProvider.notifier).state =
                (v == null || v == 'ALL') ? null : v;
          },
        );
        final dayDropdown = DropdownButtonFormField<String>(
          key: ValueKey('m_day_$dayFilter'),
          initialValue: dayFilter ?? 'ALL',
          isExpanded: true,
          dropdownColor: tokens.surfaceElevated,
          decoration: umInputDecoration(context, label: 'Meeting Day'),
          items: [
            const DropdownMenuItem(value: 'ALL', child: Text('All Days')),
            ...gdMeetingDays.map(
              (d) => DropdownMenuItem(value: d, child: Text(d)),
            ),
          ],
          onChanged: (v) {
            ref.read(gdMemberOffsetProvider.notifier).state = 0;
            ref.read(gdMemberMeetingDayFilterProvider.notifier).state =
                (v == null || v == 'ALL') ? null : v;
          },
        );
        final overdueChip = FilterChip(
          selected: overdueOnly,
          label: Text('Overdue Only (${data.overdueCount})'),
          onSelected: (next) {
            IcareFluidMotion.lightImpactHaptic(
              !IcareFluidMotion.isReduced(context),
            );
            ref.read(gdMemberOffsetProvider.notifier).state = 0;
            ref.read(gdMemberOverdueOnlyProvider.notifier).state = next;
          },
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (isMobile)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (int i = 0; i < tileWidgets.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      tileWidgets[i],
                    ],
                  ],
                ),
              )
            else
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: tileWidgets,
              ),
            const SizedBox(height: 14),

            // Filter Bar
            IcareCard(
              padding: EdgeInsets.all(isMobile ? 12 : 14),
              child: isMobile
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _searchCtrl,
                          decoration: umInputDecoration(
                            context,
                            hint: 'Search member, code, phone...',
                            prefixIcon: const Icon(Icons.search, size: 18),
                          ),
                          onChanged: (v) {
                            ref.read(gdMemberOffsetProvider.notifier).state = 0;
                            ref.read(gdMemberSearchProvider.notifier).state = v;
                          },
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            overdueChip,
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
                              onSelected: (_) {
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
                          groupDropdown,
                          const SizedBox(height: 10),
                          officerDropdown,
                          const SizedBox(height: 10),
                          dayDropdown,
                        ],
                      ],
                    )
                  : Wrap(
                      spacing: 12,
                      runSpacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: 230,
                          child: TextField(
                            controller: _searchCtrl,
                            decoration: umInputDecoration(
                              context,
                              label: 'Search member, code, phone',
                              prefixIcon: const Icon(Icons.search, size: 18),
                            ),
                            onChanged: (v) {
                              ref.read(gdMemberOffsetProvider.notifier).state =
                                  0;
                              ref.read(gdMemberSearchProvider.notifier).state =
                                  v;
                            },
                          ),
                        ),
                        SizedBox(width: 220, child: groupDropdown),
                        SizedBox(width: 190, child: officerDropdown),
                        SizedBox(width: 155, child: dayDropdown),
                        overdueChip,
                      ],
                    ),
            ),
            const SizedBox(height: 14),

            if (data.items.isEmpty)
              buildUmEmptyState(
                context,
                icon: Icons.people_outline,
                mobileTitle: 'No matching members',
                desktopMessage:
                    'No members match your current filter selection.',
              )
            else if (isMobile)
              IcareGroupedListCard(
                children: data.items
                    .map((m) => _buildMobileMemberCard(context, data, m, canWrite))
                    .toList(),
              )
            else
              _buildDesktopMembersTable(context, data, canWrite),

            if (data.total > data.limit) ...[
              const SizedBox(height: 12),
              _MemberPaginationRow(
                total: data.total,
                limit: data.limit,
                offset: offset,
                onPage: (nextOffset) =>
                    ref.read(gdMemberOffsetProvider.notifier).state = nextOffset,
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildDesktopMembersTable(
    BuildContext context,
    MemberDirectoryListResponseModel data,
    bool canWrite,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareDataTable(
      minWidth: 1080,
      columns: const [
        DataColumn(label: Text('Member')),
        DataColumn(label: Text('Phone')),
        DataColumn(label: Text('Group & Meeting')),
        DataColumn(label: Text('Credit Officer')),
        DataColumn(label: Text('Lifecycle Status')),
        DataColumn(label: Text('Outstanding / Overdue')),
        DataColumn(label: Text('Savings')),
        DataColumn(label: Text('Actions')),
      ],
      rows: data.items.map((m) {
        return DataRow(
          cells: [
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          m.name,
                          style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (m.isGroupLeader) ...[
                        const SizedBox(width: 6),
                        const IcareStatusBadge(label: 'Leader', variant: IcareBadgeVariant.info),
                      ],
                    ],
                  ),
                  Text(
                    '${m.clientCode.isNotEmpty ? '${m.clientCode} • ' : ''}${m.branchName}',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            DataCell(
              Text(
                m.phone ?? 'Not on file',
                style: TextStyle(
                  fontSize: 12.5,
                  color: m.phone != null ? tokens.textPrimary : tokens.textMuted,
                ),
              ),
            ),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    m.groupName,
                    style: TextStyle(fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  ),
                  Text(
                    m.meetingDay.isNotEmpty ? m.meetingDay : 'No group schedule',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
                ],
              ),
            ),
            DataCell(Text(m.officerName, style: TextStyle(color: tokens.textPrimary))),
            DataCell(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IcareStatusBadge.fromStatus(m.displayStatus),
                  if (m.hasPendingLoan)
                    Text(
                      'Loan application awaiting approval',
                      style: TextStyle(fontSize: 10.5, color: tokens.warningText),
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
                    CurrencyFormatter.formatNaira(m.outstandingBalance),
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: tokens.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (m.overdueAmount > 0)
                    Text(
                      'Overdue: ${CurrencyFormatter.formatNaira(m.overdueAmount)}',
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: tokens.dangerText,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
            ),
            DataCell(
              Text(
                CurrencyFormatter.formatNaira(m.savingsBalance),
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: tokens.textSecondary,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (m.clientCode.isNotEmpty)
                    IconButton(
                      tooltip: 'View Member Dossier',
                      icon: const Icon(Icons.badge_outlined, size: 18),
                      onPressed: () => showMemberDossierDialog(
                        context: context,
                        ref: ref,
                        clientCode: m.clientCode,
                        memberName: m.name,
                      ),
                    ),
                  if (canWrite)
                    IconButton(
                      tooltip: 'Move to Another Group (Same CO)',
                      icon: const Icon(Icons.drive_file_move_outlined, size: 18),
                      onPressed: () async {
                        final moved = await showMoveMemberGroupDialog(
                          context: context,
                          ref: ref,
                          member: m,
                          availableGroups: data.availableGroups,
                          onFlash: widget.onFlash,
                        );
                        if (moved == true) widget.onRefreshAll();
                      },
                    ),
                ],
              ),
            ),
          ],
        );
      }).toList(),
    );
  }

  Widget _buildMobileMemberCard(
    BuildContext context,
    MemberDirectoryListResponseModel data,
    MemberDirectoryItemModel m,
    bool canWrite,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    final initials = m.name.trim().isEmpty
        ? 'M'
        : m.name
            .trim()
            .split(RegExp(r'\s+'))
            .take(2)
            .map((part) => part[0].toUpperCase())
            .join();
    final hasOverdue = m.overdueAmount > 0;
    return IcareGroupedListTile(
      monogramText: initials,
      leadingColor: hasOverdue ? tokens.dangerDot : tokens.brandPrimary,
      leadingBg: hasOverdue ? tokens.dangerBg : tokens.brandSoftBg,
      title: m.name,
      subtitle: '${m.clientCode} · ${m.groupName} · ${m.officerName}',
      trailingAmount: CurrencyFormatter.formatNaira(m.outstandingBalance),
      trailingAmountColor: hasOverdue ? tokens.dangerText : tokens.textPrimary,
      trailingBadge: IcareStatusBadge.fromStatus(m.displayStatus),
      onTap: () {
        IcareFluidMotion.lightImpactHaptic(
          !IcareFluidMotion.isReduced(context),
        );
        _openMemberActionSheet(context, data, m, canWrite);
      },
    );
  }

  Future<void> _openMemberActionSheet(
    BuildContext context,
    MemberDirectoryListResponseModel data,
    MemberDirectoryItemModel m,
    bool canWrite,
  ) {
    final tokens = IcareSurfaceTokens.of(context);
    final hasOverdue = m.overdueAmount > 0;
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
                          m.name,
                          style: IcareTypography.sheetTitleMobile
                              .copyWith(color: tokens.textPrimary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IcareStatusBadge.fromStatus(m.displayStatus),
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
                        detailRow('Client Code', m.clientCode),
                        detailRow('Phone', m.phone ?? 'Not on file'),
                        detailRow('Branch', m.branchName),
                        detailRow('Group', m.groupName),
                        detailRow('Officer', m.officerName),
                        detailRow(
                          'Outstanding',
                          CurrencyFormatter.formatNaira(m.outstandingBalance),
                        ),
                        detailRow(
                          'Savings',
                          CurrencyFormatter.formatNaira(m.savingsBalance),
                        ),
                        if (hasOverdue)
                          detailRow(
                            'Overdue',
                            CurrencyFormatter.formatNaira(m.overdueAmount),
                            valueColor: tokens.dangerText,
                          ),
                      ],
                    ),
                  ),
                  if (m.clientCode.isNotEmpty || canWrite) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        if (m.clientCode.isNotEmpty)
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: () {
                                Navigator.of(sheetCtx).pop();
                                showMemberDossierDialog(
                                  context: context,
                                  ref: ref,
                                  clientCode: m.clientCode,
                                  memberName: m.name,
                                );
                              },
                              style: FilledButton.styleFrom(
                                minimumSize: const Size.fromHeight(46),
                              ),
                              icon: const Icon(Icons.badge_outlined, size: 17),
                              label: const Text('Dossier'),
                            ),
                          ),
                        if (m.clientCode.isNotEmpty && canWrite)
                          const SizedBox(width: 8),
                        if (canWrite)
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                Navigator.of(sheetCtx).pop();
                                final moved = await showMoveMemberGroupDialog(
                                  context: context,
                                  ref: ref,
                                  member: m,
                                  availableGroups: data.availableGroups,
                                  onFlash: widget.onFlash,
                                );
                                if (moved == true) widget.onRefreshAll();
                              },
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size.fromHeight(46),
                              ),
                              icon: const Icon(
                                Icons.drive_file_move_outlined,
                                size: 17,
                              ),
                              label: const Text('Move Group'),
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

class _StatusGridTile extends StatelessWidget {
  final String label;
  final int count;
  final Color accent;
  final bool selected;
  final VoidCallback onTap;

  const _StatusGridTile({
    required this.label,
    required this.count,
    required this.accent,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        constraints: const BoxConstraints(minWidth: 125),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? tokens.brandSoftBg : tokens.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? tokens.brandPrimary : tokens.borderSubtle,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: accent),
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.textSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '$count',
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: tokens.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MemberPaginationRow extends StatelessWidget {
  final int total;
  final int limit;
  final int offset;
  final void Function(int nextOffset) onPage;

  const _MemberPaginationRow({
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
            'Showing $start–$end of $total members',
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
