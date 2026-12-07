import 'package:flutter/material.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../bm/presentation/widgets/um_governance_tabs.dart';
import '../../bm/presentation/widgets/um_transfer_history_tab.dart';

class HrWorkforceLogsScreen extends StatefulWidget {
  const HrWorkforceLogsScreen({super.key});

  @override
  State<HrWorkforceLogsScreen> createState() => _HrWorkforceLogsScreenState();
}

class _HrWorkforceLogsScreenState extends State<HrWorkforceLogsScreen> {
  int _tabIndex = 0;

  static const _tabs = [
    (label: 'Staff Activity Logs', icon: Icons.receipt_long_outlined),
    (label: 'Login History', icon: Icons.login_outlined),
    (label: 'Transfer History', icon: Icons.compare_arrows_rounded),
  ];

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Workforce Logs & Authentication Telemetry',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w800,
            color: tokens.textPrimary,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Non-financial staff governance events, branch transfer records, and authentication history.',
          style: TextStyle(fontSize: 13, color: tokens.textMuted),
        ),
        const SizedBox(height: 16),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: List.generate(_tabs.length, (i) {
              final tab = _tabs[i];
              final selected = _tabIndex == i;
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: InkWell(
                  onTap: () => setState(() => _tabIndex = i),
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color:
                          selected ? tokens.brandPrimaryDark : tokens.surface,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: selected
                            ? tokens.brandPrimaryDark
                            : tokens.borderSubtle,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          tab.icon,
                          size: 15,
                          color: selected ? Colors.white : tokens.textSecondary,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          tab.label,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? Colors.white : tokens.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
        const SizedBox(height: 18),
        if (_tabIndex == 0)
          const UmAuditLogsTab(isBm: false, branchName: '')
        else if (_tabIndex == 1)
          const UmLoginHistoryTab()
        else
          const UmTransferHistoryTab(),
      ],
    );
  }
}
