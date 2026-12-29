import 'dart:math' as math;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/auth/auth_controller.dart';
import '../../../../core/auth/auth_state.dart';
import '../../../../core/auth/role_utils.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/theme/icare_typography.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_data_table.dart';
import '../../../../core/widgets/icare_grouped_list_card.dart';
import '../../../../core/widgets/icare_metric_card.dart';
import '../../../../core/widgets/icare_section_header.dart';
import '../../../../core/widgets/icare_sheet_container.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../data/datasources/user_management_api_service.dart';
import '../../data/models/user_management_models.dart';
import '../../../hr/presentation/widgets/staff_dossier_dialog.dart';
import '../providers/user_management_providers.dart';
import 'um_shared_widgets.dart';

class UmDirectoryTab extends ConsumerStatefulWidget {
  final bool isAdmin;
  final bool isHr;
  final bool isBm;
  final bool isAm;
  final UmFlashCallback onFlash;

  const UmDirectoryTab({
    super.key,
    required this.isAdmin,
    this.isHr = false,
    required this.isBm,
    required this.isAm,
    required this.onFlash,
  });

  @override
  ConsumerState<UmDirectoryTab> createState() => _UmDirectoryTabState();
}

class _UmDirectoryTabState extends ConsumerState<UmDirectoryTab> {
  final _searchCtrl = TextEditingController();
  String _selectedBranchFilter = 'ALL';
  String _statusRoleFilter = 'ALL';
  bool _isMutating = false;
  List<BranchOptionItemModel> _availableBranches = const [];
  List<HeadOfficeUnitOptionModel> _availableHoUnits = const [];

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final asyncUsers = ref.watch(userDirectoryProvider);
    final authState = ref.watch(authControllerProvider);
    final currentUid =
        authState is AuthStateAuthenticated ? authState.user.id : null;

    return asyncUsers.when(
      loading: () => const IcareTableSkeleton(rowCount: 7, hasFilterBar: true),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(userDirectoryProvider),
      ),
      data: (data) {
        _availableBranches = data.availableBranches;
        _availableHoUnits = data.availableHeadOfficeUnits;
        final scopedUsers = filterScopedUsers(
          data.users,
          isBm: widget.isBm,
          isAm: widget.isAm,
          currentUserId: currentUid,
        );

        final targetBranch = ref.watch(umTargetBranchFilterProvider);
        if (targetBranch != null) {
          _selectedBranchFilter = targetBranch;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                ref.read(umTargetBranchFilterProvider) == targetBranch) {
              ref.read(umTargetBranchFilterProvider.notifier).state = null;
            }
          });
        }
        final targetStatus = ref.watch(umTargetStatusFilterProvider);
        if (targetStatus != null) {
          _statusRoleFilter = targetStatus;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                ref.read(umTargetStatusFilterProvider) == targetStatus) {
              ref.read(umTargetStatusFilterProvider.notifier).state = null;
            }
          });
        }
        final shouldOpenTransfer = ref.watch(umOpenTransferDialogProvider);
        if (shouldOpenTransfer && (widget.isAdmin || widget.isHr)) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (ref.read(umOpenTransferDialogProvider)) {
              ref.read(umOpenTransferDialogProvider.notifier).state = false;
              _openTransferPickerDialog(scopedUsers);
            }
          });
        }

        final hasHeadOfficeUsers = scopedUsers.any(
          (u) => u.isHeadOfficeOrArea || (u.branchName ?? '').trim().isEmpty,
        );
        final branchNames = <String>{
          ...data.availableBranches
              .map((b) => b.name.trim())
              .where((b) => b.isNotEmpty && b.toLowerCase() != 'head office'),
          ...scopedUsers
              .where((u) => !u.isHeadOfficeOrArea)
              .map((u) => (u.branchName ?? '').trim())
              .where((b) => b.isNotEmpty && b.toLowerCase() != 'head office'),
        }.toList()
          ..sort();

        if (_selectedBranchFilter != 'ALL' &&
            _selectedBranchFilter != 'HEAD_OFFICE' &&
            !branchNames.any(
              (b) => b.toLowerCase() == _selectedBranchFilter.toLowerCase(),
            )) {
          _selectedBranchFilter = 'ALL';
        }
        if (_selectedBranchFilter == 'HEAD_OFFICE' && !hasHeadOfficeUsers) {
          _selectedBranchFilter = 'ALL';
        }

        final q = _searchCtrl.text.trim().toLowerCase();
        final filtered = scopedUsers.where((u) {
          if (_selectedBranchFilter != 'ALL') {
            if (_selectedBranchFilter == 'HEAD_OFFICE') {
              if (!u.isHeadOfficeOrArea &&
                  (u.branchName ?? '').trim().isNotEmpty &&
                  (u.branchName ?? '').trim().toLowerCase() != 'head office') {
                return false;
              }
            } else if (u.isHeadOfficeOrArea ||
                (u.branchName ?? '').trim().toLowerCase() !=
                    _selectedBranchFilter.trim().toLowerCase()) {
              return false;
            }
          }
          if (_statusRoleFilter == 'ACTIVE' && !u.isActive) return false;
          if (_statusRoleFilter == 'INACTIVE' && u.isActive) return false;
          if (_statusRoleFilter == 'INCOMPLETE_DOSSIER' &&
              (!u.isActive || u.hasHrDossier)) {
            return false;
          }
          if (_statusRoleFilter == 'UNVERIFIED_EMAIL' &&
              (!u.isActive || u.emailVerified)) {
            return false;
          }
          if (_statusRoleFilter == 'CO' && !IcareRoleUtils.isCo(u.role)) {
            return false;
          }
          if (_statusRoleFilter == 'BM' && !IcareRoleUtils.isBm(u.role)) {
            return false;
          }
          if (_statusRoleFilter == 'AM' && !IcareRoleUtils.isAm(u.role)) {
            return false;
          }
          if (q.isNotEmpty) {
            return u.fullName.toLowerCase().contains(q) ||
                u.username.toLowerCase().contains(q) ||
                u.role.toLowerCase().contains(q) ||
                u.displayLocationLabel.toLowerCase().contains(q);
          }
          return true;
        }).toList();

        final activeCount = scopedUsers.where((u) => u.isActive).length;
        final inactiveCount = scopedUsers.length - activeCount;
        final coCount =
            scopedUsers.where((u) => IcareRoleUtils.isCo(u.role)).length;

        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final isMobile = IcareSpacing.isMobile(context);

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IcareSectionHeader(
                  title: widget.isBm
                      ? 'Branch Staff Directory'
                      : (widget.isAm
                          ? 'Supervised Staff Directory'
                          : 'Enterprise User Directory'),
                  subtitle: isMobile
                      ? null
                      : (widget.isBm
                          ? 'Inspect Credit Officer status, active sessions, and branch account access.'
                          : 'Manage user accounts, role distribution, session security, and operational status.'),
                ),
                const SizedBox(height: 14),

                // KPI Metrics Strip
                _buildKpiGrid(
                  width: width,
                  total: scopedUsers.length,
                  active: activeCount,
                  inactive: inactiveCount,
                  officers: coCount,
                  tokens: tokens,
                ),
                const SizedBox(height: 14),

                // Live Role Distribution Chart (hidden on mobile phones)
                if (scopedUsers.isNotEmpty && !isMobile) ...[
                  _buildRoleDistributionChart(scopedUsers, tokens, isMobile),
                  const SizedBox(height: 14),
                ],

                // Search & Filters Card
                IcareCard(
                  padding: EdgeInsets.all(isMobile ? 12 : 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (isMobile) ...[
                        TextField(
                          controller: _searchCtrl,
                          onChanged: (_) => setState(() {}),
                          decoration: umInputDecoration(
                            context,
                            hint: 'Search name, username, branch...',
                            prefixIcon: const Icon(Icons.search, size: 18),
                            suffixIcon: _searchCtrl.text.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(Icons.clear, size: 16),
                                    onPressed: () {
                                      _searchCtrl.clear();
                                      setState(() {});
                                    },
                                  )
                                : null,
                          ),
                        ),
                        if (!widget.isBm && (branchNames.isNotEmpty || hasHeadOfficeUsers)) ...[
                          const SizedBox(height: 10),
                          _buildBranchDropdown(branchNames, tokens, includeHeadOffice: hasHeadOfficeUsers),
                        ],
                      ] else
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _searchCtrl,
                                onChanged: (_) => setState(() {}),
                                decoration: umInputDecoration(
                                  context,
                                  hint: 'Search by name, username, role, or location...',
                                  prefixIcon: const Icon(Icons.search, size: 18),
                                  suffixIcon: _searchCtrl.text.isNotEmpty
                                      ? IconButton(
                                          icon: const Icon(Icons.clear, size: 16),
                                          onPressed: () {
                                            _searchCtrl.clear();
                                            setState(() {});
                                          },
                                        )
                                      : null,
                                ),
                              ),
                            ),
                            if (!widget.isBm && (branchNames.isNotEmpty || hasHeadOfficeUsers)) ...[
                              const SizedBox(width: 12),
                              Expanded(
                                flex: 2,
                                child: _buildBranchDropdown(branchNames, tokens, includeHeadOffice: hasHeadOfficeUsers),
                              ),
                            ],
                          ],
                        ),
                      const SizedBox(height: 12),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            _filterChip('ALL', 'All (${scopedUsers.length})'),
                            const SizedBox(width: 8),
                            _filterChip('ACTIVE', 'Active ($activeCount)'),
                            const SizedBox(width: 8),
                            _filterChip('INACTIVE', 'Inactive ($inactiveCount)'),
                            if (!widget.isBm) ...[
                              const SizedBox(width: 8),
                              _filterChip('CO', 'Officers'),
                              const SizedBox(width: 8),
                              _filterChip('BM', 'Managers'),
                            ],
                            if (widget.isAdmin || widget.isHr) ...[
                              const SizedBox(width: 8),
                              _filterChip('AM', 'Area Managers'),
                              const SizedBox(width: 8),
                              _filterChip('INCOMPLETE_DOSSIER', 'Incomplete Dossiers'),
                              const SizedBox(width: 8),
                              _filterChip('UNVERIFIED_EMAIL', 'Unverified Emails'),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                if (filtered.isEmpty)
                  buildUmEmptyState(
                    context,
                    icon: Icons.people_outline,
                    mobileTitle: scopedUsers.isEmpty
                        ? 'No staff accounts in scope'
                        : 'No matching staff accounts',
                    desktopMessage: scopedUsers.isEmpty
                        ? 'No user accounts match your supervisory scope.'
                        : 'No user accounts match the active search or filter criteria.',
                  )
                else if (isMobile)
                  IcareGroupedListCard(
                    children: filtered
                        .map((u) => _buildMobileUserCard(u, tokens))
                        .toList(),
                  )
                else
                  _buildDesktopTable(filtered, width, tokens),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildKpiGrid({
    required double width,
    required int total,
    required int active,
    required int inactive,
    required int officers,
    required IcareSurfaceTokens tokens,
  }) {
    final isMobile = IcareSpacing.isMobile(context);
    final cards = [
      IcareMetricCard(
        label: widget.isBm ? 'Branch Staff' : 'Total Accounts',
        value: '$total',
        delta: 'Visible in current scope',
        icon: Icons.people_outline,
        isFullEmerald: true,
      ),
      IcareMetricCard(
        label: 'Active Access',
        value: '$active',
        delta: total > 0
            ? '${((active / total) * 100).toStringAsFixed(0)}% enabled'
            : '0% enabled',
        statusTextColor: tokens.successText,
        topBorderColor: tokens.successDot,
        icon: Icons.verified_user_outlined,
      ),
      IcareMetricCard(
        label: 'Deactivated',
        value: '$inactive',
        delta: inactive > 0 ? 'Requires admin review' : 'All accounts clear',
        statusTextColor:
            inactive > 0 ? tokens.dangerText : tokens.textPrimary,
        topBorderColor: inactive > 0 ? tokens.dangerDot : tokens.borderStrong,
        icon: Icons.block_outlined,
      ),
      IcareMetricCard(
        label: 'Credit Officers',
        value: '$officers',
        delta: 'Field collection officers',
        topBorderColor: tokens.brandPrimary,
        icon: Icons.badge_outlined,
      ),
    ];

    if (!isMobile && width >= 900) {
      return Row(
        children: [
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(width: 12),
            Expanded(child: cards[i]),
          ],
        ],
      );
    }

    final cols = isMobile ? 2 : (width >= 540 ? 2 : 1);
    final gap = isMobile ? 8.0 : 12.0;
    final itemWidth = (width - (cols - 1) * gap) / cols;

    return Wrap(
      spacing: gap,
      runSpacing: gap,
      children: cards.map((card) {
        return SizedBox(width: itemWidth, child: card);
      }).toList(),
    );
  }

  Widget _buildRoleDistributionChart(
    List<UserListItemModel> users,
    IcareSurfaceTokens tokens,
    bool isMobile,
  ) {
    final counts = <String, int>{};
    for (final u in users) {
      final label = IcareRoleUtils.displayLabel(u.role);
      counts[label] = (counts[label] ?? 0) + 1;
    }
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final maxCount = entries.fold<int>(0, (m, e) => math.max(m, e.value));

    return IcareCard(
      padding: EdgeInsets.all(isMobile ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.bar_chart_rounded, size: 18, color: tokens.brandPrimary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Role Distribution Across Active Scope',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              Text(
                '${entries.length} roles',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: tokens.textMuted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: isMobile ? 165 : 185,
            child: BarChart(
              BarChartData(
                alignment: BarChartAlignment.spaceAround,
                maxY: maxCount > 0 ? (maxCount * 1.25).ceilToDouble() : 4,
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: math.max(1, (maxCount / 4).ceilToDouble()),
                  getDrawingHorizontalLine: (v) => FlLine(
                    color: tokens.borderSubtle,
                    strokeWidth: 1,
                    dashArray: const [4, 4],
                  ),
                ),
                borderData: FlBorderData(show: false),
                barTouchData: BarTouchData(
                  touchTooltipData: BarTouchTooltipData(
                    getTooltipColor: (_) => tokens.surfaceElevated,
                    getTooltipItem: (group, groupIdx, rod, rodIdx) {
                      final e = entries[group.x];
                      return BarTooltipItem(
                        '${e.key}\n${e.value} account${e.value == 1 ? '' : 's'}',
                        TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                      );
                    },
                  ),
                ),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 28,
                      interval: math.max(1, (maxCount / 4).ceilToDouble()),
                      getTitlesWidget: (v, meta) => Text(
                        v.toInt().toString(),
                        style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 34,
                      getTitlesWidget: (v, meta) {
                        final idx = v.toInt();
                        if (idx < 0 || idx >= entries.length) {
                          return const SizedBox.shrink();
                        }
                        final raw = entries[idx].key;
                        final short = raw
                            .replaceAll('Branch Manager', 'BM')
                            .replaceAll('Area Manager', 'AM')
                            .replaceAll('Credit Officer', 'Officer')
                            .replaceAll('Procurement Officer', 'Procure')
                            .replaceAll('Account Manager', 'Acct Mgr');
                        return Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            short,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.textSecondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      },
                    ),
                  ),
                ),
                barGroups: List.generate(entries.length, (i) {
                  final e = entries[i];
                  return BarChartGroupData(
                    x: i,
                    barRods: [
                      BarChartRodData(
                        toY: e.value.toDouble(),
                        width: isMobile ? 20 : 28,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(6),
                        ),
                        color: umRoleBadgeColor(e.key, isDark: tokens.isDark),
                      ),
                    ],
                  );
                }),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBranchDropdown(
    List<String> branchNames,
    IcareSurfaceTokens tokens, {
    bool includeHeadOffice = false,
  }) {
    final items = [
      'ALL',
      if (includeHeadOffice) 'HEAD_OFFICE',
      ...branchNames,
    ];
    return DropdownButtonFormField<String>(
      value: items.contains(_selectedBranchFilter) ? _selectedBranchFilter : 'ALL',
      isExpanded: true,
      dropdownColor: tokens.surfaceElevated,
      decoration: umInputDecoration(context, label: 'Location Filter'),
      items: items
          .map(
            (b) => DropdownMenuItem(
              value: b,
              child: Text(
                b == 'ALL'
                    ? 'All Locations'
                    : (b == 'HEAD_OFFICE' ? 'Head Office Units' : b),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          )
          .toList(),
      onChanged: (val) {
        if (val != null) setState(() => _selectedBranchFilter = val);
      },
    );
  }

  Widget _filterChip(String key, String label) {
    final tokens = IcareSurfaceTokens.of(context);
    final selected = _statusRoleFilter == key;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      selectedColor: tokens.brandSoftBg,
      backgroundColor: tokens.surfaceSubtle,
      side: BorderSide(
        color: selected ? tokens.brandPrimary : tokens.borderSubtle,
      ),
      labelStyle: TextStyle(
        fontSize: 12,
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        color: selected ? tokens.brandPrimary : tokens.textSecondary,
      ),
      onSelected: (_) => setState(() => _statusRoleFilter = key),
    );
  }

  Widget _buildDesktopTable(
    List<UserListItemModel> users,
    double width,
    IcareSurfaceTokens tokens,
  ) {
    return IcareDataTable(
      minWidth: math.max(width - 4, 780),
      columns: const [
        DataColumn(label: Text('Staff Member')),
        DataColumn(label: Text('Username')),
        DataColumn(label: Text('Role')),
        DataColumn(label: Text('Unit / Branch')),
        DataColumn(label: Text('Status')),
        DataColumn(label: Text('Last Login')),
        DataColumn(label: Text('Actions')),
      ],
      rows: users.map((u) {
        final roleColor = umRoleBadgeColor(u.role, isDark: tokens.isDark);
        return DataRow(
          cells: [
            DataCell(
              InkWell(
                onTap: () => _openUserInspectorSheet(u),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircleAvatar(
                      radius: 14,
                      backgroundColor: roleColor.withValues(alpha: 0.14),
                      child: Text(
                        umInitials(u.fullName.isNotEmpty ? u.fullName : u.username),
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          color: roleColor,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 190),
                      child: Text(
                        u.fullName.isNotEmpty ? u.fullName : u.username,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            DataCell(
              Text(
                u.username,
                style: const TextStyle(fontFamily: 'JetBrains Mono', fontSize: 12),
              ),
            ),
            DataCell(umRoleBadge(context, u.role)),
            DataCell(Text(u.displayLocationLabel)),
            DataCell(umActiveStatusBadge(u.isActive)),
            DataCell(
              Text(
                u.lastLogin?.isNotEmpty == true ? u.lastLogin! : 'Never',
                style: TextStyle(fontSize: 12, color: tokens.textMuted),
              ),
            ),
            DataCell(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'Inspect Account & Session Controls',
                    icon: Icon(Icons.manage_accounts_outlined,
                        size: 18, color: tokens.brandPrimary),
                    onPressed: () => _openUserInspectorSheet(u),
                  ),
                  if (widget.isAdmin || widget.isHr)
                    IconButton(
                      tooltip: 'Edit Staff Profile, Role & Assignment',
                      icon: Icon(Icons.edit_outlined,
                          size: 18, color: tokens.textSecondary),
                      onPressed: _isMutating ? null : () => _openEditStaffDialog(u),
                    ),
                  IconButton(
                    tooltip: u.isActive ? 'Deactivate Account' : 'Activate Account',
                    icon: Icon(
                      u.isActive
                          ? Icons.pause_circle_outline
                          : Icons.play_circle_outline,
                      size: 18,
                      color: u.isActive ? tokens.warningDot : tokens.successDot,
                    ),
                    onPressed: _isMutating
                        ? null
                        : () => _handleToggleStatus(u.id, !u.isActive),
                  ),
                  IconButton(
                    tooltip: 'Revoke Active Sessions',
                    icon: Icon(Icons.logout_rounded,
                        size: 18, color: tokens.dangerDot),
                    onPressed:
                        _isMutating ? null : () => _handleRevokeSessions(u),
                  ),
                ],
              ),
            ),
          ],
        );
      }).toList(),
    );
  }

  Widget _buildMobileUserCard(
    UserListItemModel u,
    IcareSurfaceTokens tokens,
  ) {
    final roleColor = umRoleBadgeColor(u.role, isDark: tokens.isDark);
    final roleLabel = IcareRoleUtils.displayLabel(u.role);
    return IcareGroupedListTile(
      monogramText:
          umInitials(u.fullName.isNotEmpty ? u.fullName : u.username),
      leadingColor: roleColor,
      leadingBg: roleColor.withValues(alpha: tokens.isDark ? 0.18 : 0.12),
      title: u.fullName.isNotEmpty ? u.fullName : u.username,
      subtitle: '${u.username} · $roleLabel · ${u.displayLocationLabel}',
      trailingBadge: umActiveStatusBadge(u.isActive),
      onTap: () {
        IcareFluidMotion.lightImpactHaptic(
          !IcareFluidMotion.isReduced(context),
        );
        _openUserInspectorSheet(u);
      },
    );
  }

  Future<void> _openUserInspectorSheet(UserListItemModel u) async {
    final allowedProducts = (u.extraFields?['allowed_products'] as List?)
            ?.map((e) => e.toString())
            .toList() ??
        const <String>[];

    await showIcareAdaptiveSheet<void>(
      context: context,
      mobileBreakpoint: IcareSpacing.breakpointMobile,
      builder: (sheetCtx, isDialog) {
        final tokens = IcareSurfaceTokens.of(sheetCtx);
        final authState = ref.read(authControllerProvider);
        final callerRole = authState is AuthStateAuthenticated
            ? authState.user.role
            : '';
        final callerIsSuper = IcareRoleUtils.isSuperAdmin(callerRole);
        final targetNorm = IcareRoleUtils.normalizeKey(u.role);
        final targetIsSuper = IcareRoleUtils.isSuperAdmin(u.role);
        final targetIsHrProtected = targetIsSuper ||
            targetNorm == 'admin' ||
            targetNorm == 'director' ||
            targetNorm == 'auditor';
        final canManageAccount = (widget.isAdmin &&
                (!targetIsSuper || callerIsSuper)) ||
            (widget.isHr && !targetIsHrProtected);
        final canDeletePermanent =
            widget.isAdmin && (!targetIsSuper || callerIsSuper);
        final canViewDossier = (widget.isAdmin &&
                (!targetIsSuper || callerIsSuper)) ||
            (widget.isHr && !targetIsHrProtected) ||
            widget.isBm ||
            widget.isAm;

        final actionButtons = <Widget>[
          if (!canManageAccount && (widget.isHr || widget.isAdmin))
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: tokens.warningBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.warningBorder),
              ),
              child: Text(
                'Protected Account',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: tokens.warningText,
                ),
              ),
            ),
          if (canManageAccount)
            ElevatedButton.icon(
              onPressed: _isMutating
                  ? null
                  : () {
                      Navigator.of(sheetCtx).pop();
                      _handleToggleStatus(u.id, !u.isActive);
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: tokens.brandPrimaryDark,
                foregroundColor: Colors.white,
                minimumSize: !isDialog ? const Size.fromHeight(44) : null,
              ),
              icon: Icon(
                u.isActive
                    ? Icons.pause_circle_outline
                    : Icons.play_circle_outline,
                size: 16,
              ),
              label: Text(
                u.isActive
                    ? (isDialog ? 'Deactivate (Reversible)' : 'Deactivate')
                    : (isDialog ? 'Activate Account' : 'Activate'),
              ),
            ),
          if (canManageAccount)
            OutlinedButton.icon(
              onPressed: _isMutating
                  ? null
                  : () {
                      Navigator.of(sheetCtx).pop();
                      _openEditStaffDialog(u);
                    },
              style: !isDialog
                  ? OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                    )
                  : null,
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: Text(
                isDialog ? 'Edit Staff Profile / Role / Branch' : 'Edit Staff',
              ),
            ),
          if (canViewDossier)
            OutlinedButton.icon(
              onPressed: _isMutating
                  ? null
                  : () {
                      Navigator.of(sheetCtx).pop();
                      showStaffDossierDialog(
                        context,
                        ref,
                        userId: u.id,
                      );
                    },
              style: !isDialog
                  ? OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                    )
                  : null,
              icon: const Icon(Icons.folder_shared_outlined, size: 16),
              label: const Text('HR Dossier'),
            ),
          if (canManageAccount)
            OutlinedButton.icon(
              onPressed: _isMutating
                  ? null
                  : () {
                      Navigator.of(sheetCtx).pop();
                      _handleRevokeSessions(u);
                    },
              style: !isDialog
                  ? OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                    )
                  : null,
              icon: Icon(Icons.logout_rounded,
                  size: 16, color: tokens.warningDot),
              label: Text(
                isDialog ? 'Revoke Active Sessions' : 'Revoke Sessions',
                style: TextStyle(color: tokens.warningText),
              ),
            ),
          if (canManageAccount && u.extraFields?['mfa_enabled'] == true)
            OutlinedButton.icon(
              onPressed: _isMutating
                  ? null
                  : () {
                      Navigator.of(sheetCtx).pop();
                      _handleResetUserMfa(u);
                    },
              style: !isDialog
                  ? OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                    )
                  : null,
              icon: Icon(Icons.phonelink_erase_outlined,
                  size: 16, color: tokens.warningDot),
              label: Text(
                'Reset 2FA',
                style: TextStyle(color: tokens.warningText),
              ),
            ),
          if (canDeletePermanent)
            OutlinedButton.icon(
              onPressed: _isMutating
                  ? null
                  : () {
                      Navigator.of(sheetCtx).pop();
                      _promptDoubleConfirmDelete(u);
                    },
              style: OutlinedButton.styleFrom(
                side: BorderSide(color: tokens.dangerBorder),
                minimumSize: !isDialog ? const Size.fromHeight(44) : null,
              ),
              icon: Icon(Icons.delete_forever_outlined,
                  size: 16, color: tokens.dangerDot),
              label: Text(
                'Permanent Delete',
                style: TextStyle(color: tokens.dangerText),
              ),
            ),
        ];

        final bottomInset = MediaQuery.of(sheetCtx).viewInsets.bottom;

        return Material(
          color: tokens.surfaceElevated,
          borderRadius: isDialog
              ? BorderRadius.circular(16)
              : const BorderRadius.vertical(top: Radius.circular(20)),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isDialog)
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(top: 10, bottom: 4),
                        decoration: BoxDecoration(
                          color: tokens.borderStrong,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(
                        isDialog ? 20 : 16,
                        isDialog ? 18 : 10,
                        isDialog ? 20 : 16,
                        12,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      u.fullName.isNotEmpty
                                          ? u.fullName
                                          : u.username,
                                      style: (isDialog
                                              ? const TextStyle(
                                                  fontSize: 17,
                                                  fontWeight: FontWeight.w800,
                                                )
                                              : IcareTypography
                                                  .sheetTitleMobile)
                                          .copyWith(color: tokens.textPrimary),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Username: ${u.username}',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontFamily: 'JetBrains Mono',
                                        color: tokens.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.close),
                                onPressed: () => Navigator.of(sheetCtx).pop(),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              umRoleBadge(sheetCtx, u.role),
                              umActiveStatusBadge(u.isActive),
                            ],
                          ),
                          Divider(color: tokens.borderSubtle, height: 22),
                          _detailRow(
                            tokens,
                            u.isHeadOfficeOrArea
                                ? 'Controlling Unit'
                                : 'Assigned Branch',
                            u.displayLocationLabel,
                          ),
                          _detailRow(
                            tokens,
                            'Last Login',
                            u.lastLogin?.isNotEmpty == true
                                ? u.lastLogin!
                                : 'Never',
                          ),
                          _detailRow(
                            tokens,
                            'Created Date',
                            u.createdAt?.isNotEmpty == true
                                ? u.createdAt!
                                : 'Unavailable',
                          ),
                          if (allowedProducts.isNotEmpty)
                            _detailRow(
                              tokens,
                              'Assigned Loan Products',
                              allowedProducts.join(', '),
                            ),
                          if (isDialog) ...[
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: actionButtons,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (!isDialog && actionButtons.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                      decoration: BoxDecoration(
                        color: tokens.surfaceElevated,
                        border: Border(
                          top: BorderSide(
                            color: tokens.borderSubtle.withValues(alpha: 0.7),
                            width: 0.5,
                          ),
                        ),
                      ),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final btn in actionButtons)
                            if (btn is ElevatedButton || btn is OutlinedButton)
                              SizedBox(width: double.infinity, child: btn)
                            else
                              btn,
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _detailRow(
    IcareSurfaceTokens tokens,
    String label,
    String value,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 145,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: tokens.textMuted,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleToggleStatus(String userId, bool activate) async {
    setState(() => _isMutating = true);
    try {
      final res = await ref
          .read(userManagementApiServiceProvider)
          .toggleUserStatus(userId: userId, activate: activate);
      invalidateAllUserManagementProviders(ref);
      widget.onFlash(res.message, isError: false);
    } catch (e) {
      widget.onFlash(
        'Failed to update user status: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _handleRevokeSessions(UserListItemModel u) async {
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 360),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: isDialog ? 'Revoke Active Sessions' : 'Revoke Sessions',
          metaLabel: isDialog ? null : '@${u.username}',
          icon: Icons.logout_rounded,
          iconColor: const Color(0xFFD97706),
          iconBg: tokens.warningBg,
          onClose: () => Navigator.of(ctx).pop(false),
          body: Text(
            isDialog
                ? 'Immediately terminate all active authentication tokens for ${u.username} (${u.fullName})? They will be required to sign in again.'
                : 'Sign out ${u.fullName} on all active devices.',
            style: TextStyle(fontSize: 13.5, color: tokens.textSecondary),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: IcareSheetContainer.primaryButtonStyle(
              tokens,
              backgroundColor: const Color(0xFFD97706),
              isDialog: isDialog,
            ),
            child: const Text('Revoke Sessions'),
          ),
        );
      },
    );

    if (confirm != true) return;
    setState(() => _isMutating = true);
    try {
      final res = await ref
          .read(userManagementApiServiceProvider)
          .revokeUserSessions(userId: u.id);
      invalidateAllUserManagementProviders(ref);
      widget.onFlash(res.message, isError: false);
    } catch (e) {
      widget.onFlash(
        'Failed to revoke sessions: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _handleResetUserMfa(UserListItemModel u) async {
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 360),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: isDialog ? 'Reset Two-Factor Authentication' : 'Reset 2FA',
          metaLabel: isDialog ? null : '@${u.username}',
          icon: Icons.phonelink_erase_outlined,
          iconColor: const Color(0xFFD97706),
          iconBg: tokens.warningBg,
          onClose: () => Navigator.of(ctx).pop(false),
          body: Text(
            isDialog
                ? 'Clear two-factor authentication credentials for ${u.username} (${u.fullName})? They will sign in with their password and re-enroll if required.'
                : 'Clear 2FA enrollment for ${u.fullName}.',
            style: TextStyle(fontSize: 13.5, color: tokens.textSecondary),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: IcareSheetContainer.primaryButtonStyle(
              tokens,
              backgroundColor: const Color(0xFFD97706),
              isDialog: isDialog,
            ),
            child: const Text('Reset 2FA'),
          ),
        );
      },
    );

    if (confirm != true) return;
    setState(() => _isMutating = true);
    try {
      final res = await ref.read(userManagementApiServiceProvider).resetUserMfa(userId: u.id);
      invalidateAllUserManagementProviders(ref);
      widget.onFlash(res.message, isError: false);
    } catch (e) {
      widget.onFlash(
        'Failed to reset 2FA: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _openTransferPickerDialog(List<UserListItemModel> users) async {
    final eligible = users.where((u) {
      if (widget.isHr) {
        if (IcareRoleUtils.isAdmin(u.role) ||
            IcareRoleUtils.isDirector(u.role) ||
            IcareRoleUtils.isAuditor(u.role)) {
          return false;
        }
      }
      return true;
    }).toList()
      ..sort((a, b) => a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()));

    if (eligible.isEmpty) {
      widget.onFlash('No eligible staff accounts available for posting or transfer.', isError: true);
      return;
    }

    UserListItemModel selected = eligible.first;
    final picked = await showIcareAdaptiveSheet<UserListItemModel>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460, maxHeight: 420),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return StatefulBuilder(
          builder: (ctx, setDlg) => IcareSheetContainer(
            isDialog: isDialog,
            title: isDialog ? 'Post / Transfer Staff Member' : 'Transfer Staff',
            icon: Icons.transfer_within_a_station_rounded,
            onClose: () => Navigator.pop(ctx),
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isDialog) ...[
                  Text(
                    'Select an eligible staff member to update their branch posting, unit, or role.',
                    style: TextStyle(fontSize: 12.5, color: tokens.textMuted),
                  ),
                  const SizedBox(height: 12),
                ],
                DropdownButtonFormField<String>(
                  value: selected.id,
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: const InputDecoration(
                    isDense: true,
                    labelText: 'Staff Member',
                    border: OutlineInputBorder(),
                  ),
                  items: eligible
                      .map(
                        (u) => DropdownMenuItem(
                          value: u.id,
                          child: Text(
                            '${u.fullName} (@${u.username}) · ${u.role} · ${u.displayLocationLabel}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: (id) {
                    if (id == null) return;
                    final match = eligible.firstWhere(
                      (x) => x.id == id,
                      orElse: () => selected,
                    );
                    setDlg(() => selected = match);
                  },
                ),
              ],
            ),
            secondaryAction: OutlinedButton(
              onPressed: () => Navigator.pop(ctx),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              onPressed: () => Navigator.pop(ctx, selected),
              style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Continue'),
            ),
          ),
        );
      },
    );

    if (picked != null && mounted) {
      await _openEditStaffDialog(picked);
    }
  }

  Future<void> _openEditStaffDialog(UserListItemModel u) async {
    final authState = ref.read(authControllerProvider);
    final callerRole = authState is AuthStateAuthenticated ? authState.user.role : '';
    final callerIsSuper = IcareRoleUtils.isSuperAdmin(callerRole);
    final callerIsHr = IcareRoleUtils.isHr(callerRole);
    final targetIsAdmin = IcareRoleUtils.isAdmin(u.role);
    final targetIsProtectedForHr = targetIsAdmin ||
        IcareRoleUtils.isDirector(u.role) ||
        IcareRoleUtils.isAuditor(u.role);
    if (callerIsHr && targetIsProtectedForHr) {
      widget.onFlash(
        'Human Resources cannot modify Admin, Director, or Auditor accounts.',
        isError: true,
      );
      return;
    }
    if (IcareRoleUtils.isSuperAdmin(u.role) && !callerIsSuper) {
      widget.onFlash(
        'Only Super Admin can modify a Super Admin account.',
        isError: true,
      );
      return;
    }

    final roleOptions = <String>[
      'Credit Officer',
      'Branch Manager',
      'Area Manager',
      'Account Manager',
      'Procurement Officer',
      'HR',
      if (!callerIsHr) 'Auditor',
      if (!callerIsHr) 'Director',
      if (callerIsSuper && !callerIsHr) 'Admin',
      if (callerIsSuper && !callerIsHr) 'Super Admin',
    ];
    final initialRole = roleOptions.firstWhere(
      (r) => IcareRoleUtils.normalizeKey(r) == IcareRoleUtils.normalizeKey(u.role) &&
          (IcareRoleUtils.normalizeKey(r) != 'admin' || r.toLowerCase() == u.role.trim().toLowerCase()),
      orElse: () => roleOptions.first,
    );

    final branches = <BranchOptionItemModel>[
      ..._availableBranches.where((b) => b.name.trim().toLowerCase() != 'head office'),
      if (!u.isHeadOfficeOrArea &&
          u.branchId != null &&
          u.branchId!.isNotEmpty &&
          (u.branchName ?? '').trim().toLowerCase() != 'head office' &&
          !_availableBranches.any((b) => b.branchId == u.branchId))
        BranchOptionItemModel(
          branchId: u.branchId!,
          name: u.branchName?.isNotEmpty == true ? u.branchName! : 'Assigned Branch',
        ),
    ];

    String? defaultHoIdForRole(String r) {
      final targetCode = IcareRoleUtils.defaultHeadOfficeUnitCode(r);
      for (final hu in _availableHoUnits) {
        if (hu.code == targetCode) return hu.unitId;
      }
      return _availableHoUnits.isNotEmpty ? _availableHoUnits.first.unitId : null;
    }

    final usernameCtrl = TextEditingController(text: u.username);
    final fullNameCtrl = TextEditingController(text: u.fullName);
    final reasonCtrl = TextEditingController();
    var selectedRole = initialRole;
    var selectedBranchId = (!u.isHeadOfficeOrArea && u.branchId?.isNotEmpty == true)
        ? u.branchId
        : (branches.isNotEmpty ? branches.first.branchId : null);
    var selectedHoUnitId = (u.headOfficeUnitId?.isNotEmpty == true)
        ? u.headOfficeUnitId
        : defaultHoIdForRole(initialRole);
    String? dialogError;
    bool saving = false;

    final updated = await showIcareAdaptiveSheet<bool>(
      context: context,
      enablePeekSnap: false,
      mobileHeightFactor: 0.90,
      desktopConstraints: const BoxConstraints(maxWidth: 500, maxHeight: 680),
      builder: (ctx, isDialog) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final tokens = IcareSurfaceTokens.of(ctx);
            final needsBranch = IcareRoleUtils.requiresOperationalBranch(selectedRole);
            return IcareSheetContainer(
              isDialog: isDialog,
              title: isDialog ? 'Edit Staff Account (${u.username})' : 'Edit Staff',
              metaLabel: isDialog ? null : '@${u.username}',
              icon: Icons.manage_accounts_outlined,
              onClose: saving ? () {} : () => Navigator.of(ctx).pop(false),
              showCloseButton: !saving,
              body: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (dialogError != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: tokens.dangerBg,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        dialogError!,
                        style: TextStyle(color: tokens.dangerText, fontSize: 12.5),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextField(
                    controller: usernameCtrl,
                    decoration: umInputDecoration(ctx, hint: 'Username').copyWith(labelText: 'Username'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: fullNameCtrl,
                    decoration: umInputDecoration(ctx, hint: 'Full Name').copyWith(labelText: 'Full Name'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: selectedRole,
                    isExpanded: true,
                    dropdownColor: tokens.surfaceElevated,
                    decoration: umInputDecoration(ctx, hint: 'Role').copyWith(labelText: 'Role'),
                    items: roleOptions
                        .map((r) => DropdownMenuItem<String>(value: r, child: Text(r)))
                        .toList(),
                    onChanged: saving
                        ? null
                        : (v) {
                            if (v != null) {
                              setModalState(() {
                                selectedRole = v;
                                if (!IcareRoleUtils.requiresOperationalBranch(v)) {
                                  selectedHoUnitId = defaultHoIdForRole(v);
                                } else if (selectedBranchId == null && branches.isNotEmpty) {
                                  selectedBranchId = branches.first.branchId;
                                }
                              });
                            }
                          },
                  ),
                  const SizedBox(height: 10),
                  if (needsBranch) ...[
                    if (branches.isNotEmpty)
                      DropdownButtonFormField<String>(
                        value: branches.any((b) => b.branchId == selectedBranchId)
                            ? selectedBranchId
                            : branches.first.branchId,
                        isExpanded: true,
                        dropdownColor: tokens.surfaceElevated,
                        decoration: umInputDecoration(ctx, hint: 'Operational Branch')
                            .copyWith(labelText: 'Assigned Operational Branch'),
                        items: branches
                            .map((b) => DropdownMenuItem<String>(value: b.branchId, child: Text(b.name)))
                            .toList(),
                        onChanged: saving
                            ? null
                            : (v) => setModalState(() => selectedBranchId = v),
                      )
                    else
                      buildUmInfoCard(
                        ctx,
                        isDialog
                            ? 'No operational branches available to assign this branch role.'
                            : 'No operational branches available.',
                      ),
                  ] else ...[
                    if (_availableHoUnits.isNotEmpty)
                      DropdownButtonFormField<String>(
                        value: _availableHoUnits.any((hu) => hu.unitId == selectedHoUnitId)
                            ? selectedHoUnitId
                            : _availableHoUnits.first.unitId,
                        isExpanded: true,
                        dropdownColor: tokens.surfaceElevated,
                        decoration: umInputDecoration(ctx, hint: 'Head Office Unit')
                            .copyWith(labelText: 'Head Office Controlling Unit'),
                        items: _availableHoUnits
                            .map((hu) => DropdownMenuItem<String>(
                                  value: hu.unitId,
                                  child: Text('${hu.name} (${hu.code})'),
                                ))
                            .toList(),
                        onChanged: saving
                            ? null
                            : (v) => setModalState(() => selectedHoUnitId = v),
                      )
                    else
                      buildUmInfoCard(
                        ctx,
                        isDialog
                            ? 'Assigned to Head Office controlling unit (any prior retail branch assignment will be cleared).'
                            : 'Assigned to Head Office unit.',
                      ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: reasonCtrl,
                    decoration: umInputDecoration(
                      ctx,
                      hint: isDialog ? 'e.g. Branch transfer or promotion' : 'Optional reason',
                    ).copyWith(labelText: 'Posting / Role Change Reason (Optional)'),
                  ),
                  if (isDialog) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Changing role, assignment, or username immediately signs the user out on active devices.',
                      style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                    ),
                  ],
                ],
              ),
              secondaryAction: OutlinedButton(
                onPressed: saving ? null : () => Navigator.of(ctx).pop(false),
                style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
                child: const Text('Cancel'),
              ),
              primaryAction: ElevatedButton(
                onPressed: (saving || (needsBranch && branches.isEmpty))
                    ? null
                    : () async {
                        final uname = usernameCtrl.text.trim();
                        final fname = fullNameCtrl.text.trim();
                        if (uname.length < 2 || fname.length < 2) {
                          setModalState(() => dialogError = 'Username and Full Name must be at least 2 characters.');
                          return;
                        }
                        setModalState(() {
                          saving = true;
                          dialogError = null;
                        });
                        try {
                          final effectiveBid = needsBranch
                              ? (branches.any((b) => b.branchId == selectedBranchId)
                                  ? selectedBranchId
                                  : (branches.isNotEmpty ? branches.first.branchId : null))
                              : null;
                          final res = await ref.read(userManagementApiServiceProvider).updateUserProfile(
                                userId: u.id,
                                username: uname,
                                fullName: fname,
                                role: selectedRole,
                                branchId: effectiveBid,
                                headOfficeUnitId: needsBranch ? null : selectedHoUnitId,
                                clearBranch: !needsBranch,
                                reason: reasonCtrl.text.trim(),
                              );
                          widget.onFlash(res.message, isError: false);
                          if (ctx.mounted) Navigator.of(ctx).pop(true);
                        } catch (e) {
                          setModalState(() {
                            dialogError = AppErrorDetails.from(e).message;
                            saving = false;
                          });
                        }
                      },
                style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
                child: Text(saving ? 'Saving...' : 'Save Changes'),
              ),
            );
          },
        );
      },
    );

    usernameCtrl.dispose();
    fullNameCtrl.dispose();
    reasonCtrl.dispose();
    if (updated == true) {
      invalidateAllUserManagementProviders(ref);
    }
  }

  Future<void> _promptDoubleConfirmDelete(UserListItemModel u) async {
    final confirmCtrl = TextEditingController();
    bool ackPermanent = false;

    final approved = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460, maxHeight: 500),
      builder: (ctx, isDialog) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final tokens = IcareSurfaceTokens.of(ctx);
            final canDelete = ackPermanent &&
                confirmCtrl.text.trim() == u.username.trim();
            return IcareSheetContainer(
              isDialog: isDialog,
              title: isDialog ? 'Permanently Delete ${u.username}' : 'Delete Account',
              metaLabel: isDialog ? null : '@${u.username}',
              titleColor: tokens.dangerText,
              icon: Icons.warning_amber_rounded,
              iconColor: tokens.dangerDot,
              iconBg: tokens.dangerBg,
              onClose: () => Navigator.of(ctx).pop(false),
              body: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isDialog
                        ? 'This permanently deletes account "${u.username}" (${u.fullName}). If historical financial records reference this user, deactivation should be used instead.'
                        : 'Permanent action. Use deactivate if tied to records.',
                    style: TextStyle(fontSize: 13, color: tokens.textSecondary),
                  ),
                  const SizedBox(height: 12),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: ackPermanent,
                    onChanged: (v) =>
                        setModalState(() => ackPermanent = v ?? false),
                    title: Text(
                      'I confirm permanent deletion is required.',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Type "${u.username}" to unlock deletion:',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.textMuted,
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: confirmCtrl,
                    onChanged: (_) => setModalState(() {}),
                    decoration: umInputDecoration(ctx, hint: u.username),
                  ),
                ],
              ),
              secondaryAction: OutlinedButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
                child: const Text('Cancel'),
              ),
              primaryAction: ElevatedButton(
                onPressed:
                    canDelete ? () => Navigator.of(ctx).pop(true) : null,
                style: IcareSheetContainer.primaryButtonStyle(
                  tokens,
                  backgroundColor: const Color(0xFFDC2626),
                  isDialog: isDialog,
                ),
                child: Text(isDialog ? 'Confirm Permanent Delete' : 'Delete'),
              ),
            );
          },
        );
      },
    );

    confirmCtrl.dispose();
    if (approved != true) return;

    setState(() => _isMutating = true);
    try {
      final res = await ref
          .read(userManagementApiServiceProvider)
          .deleteUserPermanently(userId: u.id);
      invalidateAllUserManagementProviders(ref);
      widget.onFlash(res.message, isError: false);
    } catch (e) {
      widget.onFlash(
        'Failed to delete user: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }
}
