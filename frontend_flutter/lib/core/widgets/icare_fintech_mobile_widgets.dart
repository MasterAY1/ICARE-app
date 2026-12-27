import 'package:flutter/material.dart';
import '../theme/icare_motion.dart';
import '../theme/icare_theme_tokens.dart';

/// Descriptor for a single action button inside [IcareQuickActionDock].
@immutable
class IcareQuickActionItem {
  final Key? key;
  final IconData icon;
  final String label;
  final Color iconBg;
  final Color iconColor;
  final VoidCallback? onTap;
  final String? tooltip;
  final int? badgeCount;

  const IcareQuickActionItem({
    this.key,
    required this.icon,
    required this.label,
    required this.iconBg,
    required this.iconColor,
    this.onTap,
    this.tooltip,
    this.badgeCount,
  });
}

/// 4-column consumer-fintech quick action dock designed to sit cleanly beneath
/// a mobile hero wallet card with zero outer box chrome.
class IcareQuickActionDock extends StatelessWidget {
  final List<IcareQuickActionItem> items;
  final EdgeInsetsGeometry padding;

  const IcareQuickActionDock({
    super.key,
    required this.items,
    this.padding = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final reduced = IcareFluidMotion.isReduced(context);

    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (int i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Expanded(
              child: _QuickActionDockButton(
                item: items[i],
                tokens: tokens,
                reduced: reduced,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _QuickActionDockButton extends StatelessWidget {
  final IcareQuickActionItem item;
  final IcareSurfaceTokens tokens;
  final bool reduced;

  const _QuickActionDockButton({
    required this.item,
    required this.tokens,
    required this.reduced,
  });

  @override
  Widget build(BuildContext context) {
    final disabled = item.onTap == null;
    final badge = item.badgeCount ?? 0;
    final badgeLabel = badge > 99 ? '99+' : '$badge';

    return Tooltip(
      message: item.tooltip ?? item.label,
      child: Opacity(
        opacity: disabled ? 0.5 : 1.0,
        child: IcareTactileScale(
          enabled: !disabled,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              key: item.key,
              borderRadius: BorderRadius.circular(14),
              onTap: disabled
                  ? null
                  : () {
                      IcareFluidMotion.lightImpactHaptic(!reduced);
                      item.onTap!();
                    },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        Container(
                          width: 48,
                          height: 48,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: item.iconBg,
                            border: Border.all(
                              color: item.iconColor.withValues(
                                alpha: tokens.isDark ? 0.28 : 0.16,
                              ),
                              width: 0.8,
                            ),
                          ),
                          child: Icon(
                            item.icon,
                            size: 22,
                            color: item.iconColor,
                          ),
                        ),
                        if (badge > 0)
                          Positioned(
                            right: -4,
                            top: -2,
                            child: Container(
                              constraints: const BoxConstraints(
                                minWidth: 18,
                                minHeight: 16,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4.5,
                                vertical: 1,
                              ),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: tokens.dangerDot,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: tokens.canvas,
                                  width: 1.5,
                                ),
                              ),
                              child: Text(
                                badgeLabel,
                                maxLines: 1,
                                softWrap: false,
                                style: const TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                  height: 1.0,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                        letterSpacing: -0.1,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Crisp, zero-paragraph mobile empty state with a centered soft icon badge.
class IcareCompactEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final Color? iconColor;
  final Color? iconBg;
  final Widget? action;
  final EdgeInsetsGeometry padding;

  const IcareCompactEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.iconColor,
    this.iconBg,
    this.action,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Center(
      child: Padding(
        padding: padding,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: iconBg ?? tokens.surfaceHover,
              ),
              child: Icon(
                icon,
                size: 20,
                color: iconColor ?? tokens.textMuted,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: tokens.textSecondary,
              ),
            ),
            if (action != null) ...[
              const SizedBox(height: 6),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}
