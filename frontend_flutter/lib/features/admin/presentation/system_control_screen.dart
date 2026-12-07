import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/role_utils.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/widgets/icare_card.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../../../core/widgets/icare_status_badge.dart';
import '../../shared/presentation/co_app_scaffold.dart';
import '../data/datasources/system_admin_api_service.dart';
import 'widgets/sc_approvals_reversals_tab.dart';
import 'widgets/sc_branches_system_tab.dart';
import 'widgets/sc_groups_members_tabs.dart';
import 'widgets/sc_loans_schedules_tab.dart';
import 'widgets/sc_maintenance_tab.dart';
import 'widgets/sc_procurement_inventory_tabs.dart';
import 'widgets/sc_products_tab.dart';
import 'widgets/system_control_common.dart';

class SystemControlScreen extends ConsumerStatefulWidget {
  const SystemControlScreen({super.key});

  @override
  ConsumerState<SystemControlScreen> createState() => _SystemControlScreenState();
}

class _SystemControlScreenState extends ConsumerState<SystemControlScreen> {
  int _activeTab = 0;
  int _maintenanceSection = 0;
  bool _loadingOverview = true;
  String? _overviewError;
  Map<String, dynamic> _overview = {};

  String? _flashText;
  bool _flashIsError = false;
  Timer? _flashTimer;

  static const _baseTabs = <({String label, IconData icon})>[
    (label: 'Products & Rates', icon: Icons.percent_outlined),
    (label: 'Procurement', icon: Icons.storefront_outlined),
    (label: 'Inventory', icon: Icons.inventory_2_outlined),
    (label: 'Groups', icon: Icons.groups_outlined),
    (label: 'Members', icon: Icons.person_search_outlined),
    (label: 'Branches & System', icon: Icons.tune_outlined),
    (label: 'Approvals & Reversals', icon: Icons.rule_outlined),
    (label: 'Loans & Schedules', icon: Icons.calendar_today_outlined),
  ];

  static const _superAdminTab = (label: 'System Maintenance', icon: Icons.admin_panel_settings_outlined);

  @override
  void initState() {
    super.initState();
    _loadOverview();
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    super.dispose();
  }

  void _showFlash(String message, {bool isError = false}) {
    _flashTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _flashText = message;
      _flashIsError = isError;
    });
    _flashTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _flashText = null);
    });
  }

  Future<void> _loadOverview() async {
    if (!mounted) return;
    setState(() {
      _loadingOverview = true;
      _overviewError = null;
    });
    try {
      final data = await ref.read(systemAdminApiServiceProvider).getOverview();
      if (!mounted) return;
      setState(() {
        _overview = data;
        _loadingOverview = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _overviewError = AppErrorDetails.from(e).message;
        _loadingOverview = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final authState = ref.watch(authControllerProvider);
    final user = authState is AuthStateAuthenticated ? authState.user : null;

    ref.listen<int>(globalRefreshSignalProvider, (prev, next) {
      if (next != prev) {
        _loadOverview();
        ref.read(systemControlRefreshSignalProvider.notifier).state++;
      }
    });

    if (user == null || !IcareRoleUtils.isAdmin(user.role)) {
      return IcareCard(
        topAccentColor: tokens.dangerDot,
        child: Row(
          children: [
            Icon(Icons.gpp_bad_outlined, color: tokens.dangerDot, size: 22),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'You do not have permission to access System Control.',
                style: TextStyle(color: tokens.dangerText, fontSize: 14, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
    }

    final isSuperAdmin =
        _overview['is_super_admin'] == true || IcareRoleUtils.isSuperAdmin(user.role);
    final visibleTabs = <({String label, IconData icon})>[
      ..._baseTabs,
      if (isSuperAdmin) _superAdminTab,
    ];
    final safeActiveTab = _activeTab.clamp(0, visibleTabs.length - 1);
    final counts = (_overview['counts'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    final branches = (_overview['branches'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final officers = (_overview['officers'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final statuses = (_overview['client_statuses'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final inspectableTables = (_overview['inspectable_tables'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Compact Unified Header
        IcareCard(
          padding: const EdgeInsets.all(16),
          topAccentColor: isSuperAdmin ? tokens.brandPrimary : tokens.infoDot,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              'System Control Hub',
                              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                            ),
                            const SizedBox(width: 10),
                            IcareStatusBadge(
                              label: isSuperAdmin ? 'Super Admin Access' : 'Administrator Access',
                              variant: isSuperAdmin ? IcareBadgeVariant.success : IcareBadgeVariant.info,
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Manage loan products, interest rates, procurement SKUs, branch inventory, groups, members, and system configuration.',
                          style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: () {
                      _loadOverview();
                      ref.read(systemControlRefreshSignalProvider.notifier).state++;
                    },
                    icon: const Icon(Icons.refresh, size: 17),
                    label: const Text('Refresh All'),
                  ),
                ],
              ),
              if (counts.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    _MiniCountChip(label: 'Products', value: '${counts['products_active'] ?? 0}/${counts['products_total'] ?? 0}'),
                    _MiniCountChip(label: 'Catalog SKUs', value: '${counts['catalog_items'] ?? 0}'),
                    _MiniCountChip(label: 'Branch Stock Rows', value: '${counts['inventory_rows'] ?? 0}'),
                    _MiniCountChip(label: 'Groups', value: '${counts['groups'] ?? 0}'),
                    _MiniCountChip(label: 'Members', value: '${counts['members'] ?? 0}'),
                    _MiniCountChip(label: 'Branches', value: '${counts['branches'] ?? 0}'),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Flash Banner
        if (_flashText != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: _flashIsError ? tokens.dangerBg : tokens.successBg,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: _flashIsError ? tokens.dangerBorder : tokens.successBorder),
            ),
            child: Row(
              children: [
                Icon(
                  _flashIsError ? Icons.error_outline : Icons.check_circle_outline,
                  size: 18,
                  color: _flashIsError ? tokens.dangerDot : tokens.successDot,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _flashText!,
                    style: TextStyle(
                      color: _flashIsError ? tokens.dangerText : tokens.successText,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.close, size: 16, color: tokens.textMuted),
                  onPressed: () => setState(() => _flashText = null),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],

        // Clean Segmented Tab Strip
        IcareCard(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final tabButtons = List.generate(visibleTabs.length, (idx) {
                final tab = visibleTabs[idx];
                final selected = safeActiveTab == idx;
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: InkWell(
                    key: ValueKey<String>('sc_tab_${tab.label}'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => setState(() => _activeTab = idx),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                      decoration: BoxDecoration(
                        color: selected ? tokens.brandPrimary : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            tab.icon,
                            size: 16,
                            color: selected ? Colors.white : tokens.textSecondary,
                          ),
                          const SizedBox(width: 7),
                          Text(
                            tab.label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                              color: selected ? Colors.white : tokens.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              });
              if (constraints.maxWidth < 680) {
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(children: tabButtons),
                );
              }
              return Wrap(
                spacing: 4,
                runSpacing: 6,
                children: tabButtons,
              );
            },
          ),
        ),
        const SizedBox(height: 14),

        // Active Tab Body
        if (_loadingOverview && branches.isEmpty)
          const IcareDashboardSkeleton()
        else if (_overviewError != null && branches.isEmpty)
          ScEmptyState(icon: Icons.error_outline, title: 'Unable to Initialize System Control', subtitle: _overviewError!)
        else
          switch (safeActiveTab) {
            0 => ScProductsTab(isSuperAdmin: isSuperAdmin, onFlash: _showFlash),
            1 => ScProcurementTab(canWrite: isSuperAdmin, branches: branches, onFlash: _showFlash),
            2 => ScInventoryTab(canWrite: isSuperAdmin, branches: branches, onFlash: _showFlash),
            3 => ScGroupsTab(isSuperAdmin: isSuperAdmin, branches: branches, officers: officers, onFlash: _showFlash),
            4 => ScMembersTab(isSuperAdmin: isSuperAdmin, branches: branches, officers: officers, statuses: statuses, onFlash: _showFlash),
            5 => ScBranchesSystemTab(
                isSuperAdmin: isSuperAdmin,
                officers: officers,
                inspectableTables: inspectableTables,
                onOverviewRefreshRequested: _loadOverview,
                onOpenDatabaseExplorer: isSuperAdmin
                    ? () => setState(() {
                          _maintenanceSection = 3;
                          _activeTab = visibleTabs.length - 1;
                        })
                    : null,
                onFlash: _showFlash,
              ),
            6 => ScApprovalsReversalsTab(isSuperAdmin: isSuperAdmin, branches: branches, onFlash: _showFlash),
            7 => ScLoansSchedulesTab(isSuperAdmin: isSuperAdmin, branches: branches, officers: officers, onFlash: _showFlash),
            _ => ScMaintenanceTab(
                branches: branches,
                inspectableTables: inspectableTables,
                initialSection: _maintenanceSection,
                onOverviewRefreshRequested: _loadOverview,
                onFlash: _showFlash,
              ),
          },
      ],
    );
  }
}

class _MiniCountChip extends StatelessWidget {
  final String label;
  final String value;

  const _MiniCountChip({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('$label: ', style: TextStyle(fontSize: 12, color: tokens.textMuted, fontWeight: FontWeight.w500)),
          Text(value, style: TextStyle(fontSize: 12, color: tokens.textPrimary, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}
