import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/role_utils.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/theme/icare_motion.dart';
import '../../../core/theme/icare_spacing.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../shared/utils/file_download_helper.dart';
import '../data/datasources/groups_directory_api_service.dart';
import '../data/models/groups_directory_models.dart';
import 'providers/groups_directory_providers.dart';
import 'widgets/gd_dialogs.dart';
import 'widgets/gd_groups_tab.dart';
import 'widgets/gd_members_tab.dart';
import 'widgets/gd_profile_requests_tab.dart';
import 'widgets/um_shared_widgets.dart';

class GroupsMembersScreen extends ConsumerStatefulWidget {
  const GroupsMembersScreen({super.key});

  @override
  ConsumerState<GroupsMembersScreen> createState() => _GroupsMembersScreenState();
}

class _GroupsMembersScreenState extends ConsumerState<GroupsMembersScreen> {
  int _activeTab = 0; // 0: Groups, 1: Members, 2: Profile Requests
  String? _bannerMsg;
  bool _bannerErr = false;
  bool _isExporting = false;

  void _flash(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _bannerMsg = message;
      _bannerErr = isError;
    });
  }

  void _refreshAll() {
    invalidateGroupsDirectoryProviders(ref);
  }

  Future<void> _exportCurrentTab(String fmt) async {
    if (_activeTab == 2) return;
    setState(() => _isExporting = true);
    try {
      final api = ref.read(groupsDirectoryApiServiceProvider);
      final branchId = ref.read(gdSelectedBranchProvider);
      final dataset = _activeTab == 0 ? 'groups' : 'members';
      final bytes = await api.exportDirectory(
        dataset: dataset,
        format: fmt,
        branchId: branchId,
        groupId: _activeTab == 1 ? ref.read(gdMemberGroupFilterProvider) : null,
        officerId: _activeTab == 0
            ? ref.read(gdGroupOfficerFilterProvider)
            : ref.read(gdMemberOfficerFilterProvider),
        meetingDay: _activeTab == 0
            ? ref.read(gdGroupMeetingDayFilterProvider)
            : ref.read(gdMemberMeetingDayFilterProvider),
        statusFilter: _activeTab == 0
            ? ref.read(gdGroupStatusFilterProvider)
            : ref.read(gdMemberStatusFilterProvider),
        overdueOnly: _activeTab == 1 ? ref.read(gdMemberOverdueOnlyProvider) : false,
        search: _activeTab == 0
            ? ref.read(gdGroupSearchProvider)
            : ref.read(gdMemberSearchProvider),
      );
      final mime = fmt == 'xlsx'
          ? 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
          : 'text/csv';
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      final saved = await downloadBlobFile(
        bytes,
        'ICARE_${dataset}_directory_$stamp.$fmt',
        mime,
      );
      _flash(
        saved != null
            ? 'Exported ${fmt.toUpperCase()} directory to $saved'
            : 'Prepared ${fmt.toUpperCase()} directory download.',
      );
    } catch (e) {
      _flash(AppErrorDetails.from(e).message, isError: true);
    } finally {
      if (mounted) setState(() => _isExporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final auth = ref.watch(authControllerProvider);
    final user = auth is AuthStateAuthenticated ? auth.user : null;
    final role = user?.role ?? '';
    final isBm = IcareRoleUtils.isBm(role);
    final isAm = IcareRoleUtils.isAm(role);
    final isAdmin = IcareRoleUtils.isAdmin(role);
    final isAuditor = IcareRoleUtils.isAuditor(role);

    if (!isBm && !isAm && !isAdmin && !isAuditor) {
      return IcareCard(
        topAccentColor: tokens.dangerDot,
        child: Row(
          children: [
            Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'You do not have permission to access the Groups & Members Directory.',
                style: TextStyle(fontWeight: FontWeight.w600, color: tokens.dangerText),
              ),
            ),
          ],
        ),
      );
    }

    final isReadOnly = isAuditor;
    final selectedBranch = ref.watch(gdSelectedBranchProvider);
    final groupsSnap = ref.watch(groupsDirectoryListProvider).valueOrNull;
    final pendingCount = ref.watch(pendingProfileRequestsProvider).valueOrNull?.length ?? 0;

    final availableBranches = groupsSnap?.availableBranches ?? const <DirectoryBranchOptionModel>[];
    final availableOfficers = groupsSnap?.availableOfficers ?? const <DirectoryOfficerOptionModel>[];
    final activeBranchForWrite = isBm ? user?.branchId : (selectedBranch ?? (availableBranches.isNotEmpty ? availableBranches.first.branchId : null));

    final isMobile = IcareSpacing.isMobile(context);

    final branchDropdown =
        (isAdmin || isAm || isAuditor) && availableBranches.isNotEmpty
            ? DropdownButtonFormField<String>(
                key: ValueKey('gd_br_$selectedBranch'),
                initialValue:
                    availableBranches.any((b) => b.branchId == selectedBranch)
                        ? selectedBranch
                        : 'ALL',
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                decoration:
                    umInputDecoration(context, label: 'Operational Branch'),
                items: [
                  const DropdownMenuItem(
                    value: 'ALL',
                    child: Text('All Operational Branches'),
                  ),
                  ...availableBranches.map(
                    (b) => DropdownMenuItem(
                      value: b.branchId,
                      child: Text(b.name),
                    ),
                  ),
                ],
                onChanged: (val) {
                  ref.read(gdGroupOffsetProvider.notifier).state = 0;
                  ref.read(gdMemberOffsetProvider.notifier).state = 0;
                  ref.read(gdSelectedBranchProvider.notifier).state =
                      (val == null || val == 'ALL') ? null : val;
                },
              )
            : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header Row
        IcareCard(
          padding: EdgeInsets.all(isMobile ? 12 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                isMobile
                                    ? 'Groups & Members'
                                    : 'Branch Groups & Members Directory',
                                style: TextStyle(
                                  fontSize: isMobile ? 18 : 22,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.textPrimary,
                                  letterSpacing: -0.3,
                                ),
                              ),
                            ),
                            if (isReadOnly)
                              const IcareStatusBadge(
                                label: 'Read-Only Oversight',
                                variant: IcareBadgeVariant.neutral,
                              )
                            else if (isBm && (user?.branch ?? '').isNotEmpty)
                              IcareStatusBadge(
                                label: user!.branch,
                                variant: IcareBadgeVariant.info,
                              ),
                          ],
                        ),
                        if (!isMobile) ...[
                          const SizedBox(height: 4),
                          Text(
                            (isBm || isAm)
                                ? 'Manage branch groups, officer portfolios, member movements, and profile approvals.'
                                : 'Inspect operational groups, member lifecycle balances, and pending profile updates.',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (isMobile) ...[
                    const SizedBox(width: 4),
                    PopupMenuButton<String>(
                      tooltip: 'More actions',
                      icon: Icon(
                        Icons.more_vert_rounded,
                        color: tokens.textSecondary,
                      ),
                      onSelected: (val) {
                        if (val == 'refresh') {
                          _refreshAll();
                        } else if (val == 'csv' || val == 'xlsx') {
                          _exportCurrentTab(val);
                        }
                      },
                      itemBuilder: (ctx) => [
                        const PopupMenuItem(
                          value: 'refresh',
                          child: Row(
                            children: [
                              Icon(Icons.refresh, size: 18),
                              SizedBox(width: 8),
                              Text('Refresh'),
                            ],
                          ),
                        ),
                        if (_activeTab != 2) ...[
                          PopupMenuItem(
                            value: 'csv',
                            enabled: !_isExporting,
                            child: const Row(
                              children: [
                                Icon(Icons.download_outlined, size: 18),
                                SizedBox(width: 8),
                                Text('Export CSV'),
                              ],
                            ),
                          ),
                          PopupMenuItem(
                            value: 'xlsx',
                            enabled: !_isExporting,
                            child: const Row(
                              children: [
                                Icon(Icons.table_view_outlined, size: 18),
                                SizedBox(width: 8),
                                Text('Export Excel'),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
              if (isMobile) ...[
                if (branchDropdown != null) ...[
                  const SizedBox(height: 10),
                  branchDropdown,
                ],
                if (!isReadOnly) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () async {
                            final created = await showCreateOrEditGroupDialog(
                              context: context,
                              ref: ref,
                              isAdmin: isAdmin || isAm,
                              availableBranches: availableBranches,
                              availableOfficers: availableOfficers,
                              defaultBranchId: activeBranchForWrite,
                              onFlash: _flash,
                            );
                            if (created == true) _refreshAll();
                          },
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(44),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          icon: const Icon(Icons.group_add_outlined, size: 17),
                          label: const Text(
                            '+ New Group',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () async {
                            final changed = await showPortfolioTransferDialog(
                              context: context,
                              ref: ref,
                              canSelectBranch: isAdmin || isAm,
                              availableBranches: availableBranches,
                              availableOfficers: availableOfficers,
                              defaultBranchId: activeBranchForWrite,
                              onFlash: _flash,
                            );
                            if (changed == true) _refreshAll();
                          },
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(44),
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                          ),
                          icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                          label: const Text(
                            'Transfer Portfolio',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ] else ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (branchDropdown != null)
                      SizedBox(width: 230, child: branchDropdown),
                    if (_activeTab != 2) ...[
                      OutlinedButton.icon(
                        onPressed: _isExporting
                            ? null
                            : () => _exportCurrentTab('csv'),
                        icon: const Icon(Icons.download_outlined, size: 16),
                        label: const Text('Export CSV'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _isExporting
                            ? null
                            : () => _exportCurrentTab('xlsx'),
                        icon: const Icon(Icons.table_view_outlined, size: 16),
                        label: const Text('Export Excel'),
                      ),
                    ],
                    IconButton(
                      tooltip: 'Refresh Directory',
                      onPressed: _refreshAll,
                      icon: const Icon(Icons.refresh, size: 20),
                    ),
                    if (!isReadOnly) ...[
                      OutlinedButton.icon(
                        onPressed: () async {
                          final changed = await showPortfolioTransferDialog(
                            context: context,
                            ref: ref,
                            canSelectBranch: isAdmin || isAm,
                            availableBranches: availableBranches,
                            availableOfficers: availableOfficers,
                            defaultBranchId: activeBranchForWrite,
                            onFlash: _flash,
                          );
                          if (changed == true) _refreshAll();
                        },
                        icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                        label: const Text('Transfer / Swap Portfolio'),
                      ),
                      FilledButton.icon(
                        onPressed: () async {
                          final created = await showCreateOrEditGroupDialog(
                            context: context,
                            ref: ref,
                            isAdmin: isAdmin || isAm,
                            availableBranches: availableBranches,
                            availableOfficers: availableOfficers,
                            defaultBranchId: activeBranchForWrite,
                            onFlash: _flash,
                          );
                          if (created == true) _refreshAll();
                        },
                        icon: const Icon(Icons.group_add_outlined, size: 18),
                        label: const Text('+ New Group'),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),

        if (_bannerMsg != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _bannerErr ? tokens.dangerBg : tokens.brandSoftBg,
              borderRadius: isMobile
                  ? IcareSpacing.roundedInputMobile
                  : BorderRadius.circular(8),
              border: Border.all(
                color: _bannerErr ? tokens.dangerBorder : tokens.brandSoftBorder,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _bannerErr ? Icons.error_outline : Icons.check_circle_outline,
                  size: 18,
                  color: _bannerErr ? tokens.dangerDot : tokens.brandPrimary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _bannerMsg!,
                    style: TextStyle(
                      fontSize: 13,
                      color: _bannerErr ? tokens.dangerText : tokens.brandSoftText,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => setState(() => _bannerMsg = null),
                  icon: const Icon(Icons.close, size: 16),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: 14),

        // Pill Sub-Tabs
        if (isMobile)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _DirectoryTabPill(
                  label: 'Groups',
                  icon: Icons.groups_outlined,
                  selected: _activeTab == 0,
                  onTap: () => setState(() => _activeTab = 0),
                ),
                const SizedBox(width: 8),
                _DirectoryTabPill(
                  label: 'Members',
                  icon: Icons.people_outline,
                  selected: _activeTab == 1,
                  onTap: () => setState(() => _activeTab = 1),
                ),
                const SizedBox(width: 8),
                _DirectoryTabPill(
                  label: 'Profile Requests',
                  icon: Icons.verified_user_outlined,
                  badgeCount: pendingCount,
                  selected: _activeTab == 2,
                  onTap: () => setState(() => _activeTab = 2),
                ),
              ],
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _DirectoryTabPill(
                label: 'Groups',
                icon: Icons.groups_outlined,
                selected: _activeTab == 0,
                onTap: () => setState(() => _activeTab = 0),
              ),
              _DirectoryTabPill(
                label: 'Members',
                icon: Icons.people_outline,
                selected: _activeTab == 1,
                onTap: () => setState(() => _activeTab = 1),
              ),
              _DirectoryTabPill(
                label: 'Profile Requests',
                icon: Icons.verified_user_outlined,
                badgeCount: pendingCount,
                selected: _activeTab == 2,
                onTap: () => setState(() => _activeTab = 2),
              ),
            ],
          ),

        const SizedBox(height: 14),

        if (_activeTab == 0)
          GdGroupsTab(
            isAdmin: isAdmin || isAm,
            isReadOnly: isReadOnly,
            activeBranchId: activeBranchForWrite,
            onRefreshAll: _refreshAll,
            onFlash: _flash,
            onInspectGroupInMembersTab: (gid) {
              ref.read(gdMemberOffsetProvider.notifier).state = 0;
              ref.read(gdMemberGroupFilterProvider.notifier).state = gid;
              setState(() => _activeTab = 1);
            },
          )
        else if (_activeTab == 1)
          GdMembersTab(
            isReadOnly: isReadOnly,
            onRefreshAll: _refreshAll,
            onFlash: _flash,
          )
        else
          GdProfileRequestsTab(
            isReadOnly: isReadOnly,
            onRefreshAll: _refreshAll,
            onFlash: _flash,
          ),
      ],
    );
  }
}

class _DirectoryTabPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final int badgeCount;
  final bool selected;
  final VoidCallback onTap;

  const _DirectoryTabPill({
    required this.label,
    required this.icon,
    this.badgeCount = 0,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    return InkWell(
      onTap: () {
        IcareFluidMotion.lightImpactHaptic(
          !IcareFluidMotion.isReduced(context),
        );
        onTap();
      },
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? tokens.brandPrimary : tokens.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? tokens.brandPrimary
                : tokens.borderSubtle.withValues(alpha: isMobile ? 0.8 : 1.0),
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
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: selected ? Colors.white : tokens.textPrimary,
              ),
            ),
            if (badgeCount > 0) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                  color: selected ? Colors.white : tokens.warningDot,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '$badgeCount',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: selected ? tokens.brandPrimary : Colors.white,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
