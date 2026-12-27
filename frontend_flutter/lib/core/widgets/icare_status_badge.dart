import 'package:flutter/material.dart';
import '../theme/icare_typography.dart';
import '../theme/icare_spacing.dart';
import '../theme/icare_theme_tokens.dart';

enum IcareBadgeVariant {
  success,
  warning,
  danger,
  info,
  neutral,
}

/// Zero-Emoji Canonical Status Badge with Dot Indicator
class IcareStatusBadge extends StatelessWidget {
  final String label;
  final IcareBadgeVariant? variant;
  final bool showDot;

  const IcareStatusBadge({
    super.key,
    required this.label,
    this.variant,
    this.showDot = true,
  });

  factory IcareStatusBadge.fromStatus(String status, {bool showDot = true}) {
    final s = status.toLowerCase().trim();
    IcareBadgeVariant v;

    if (s.contains('inactive') ||
        s.contains('savings only') ||
        s.contains('dormant') ||
        s.contains('closed')) {
      v = IcareBadgeVariant.neutral;
    } else if (s.contains('suspend')) {
      v = IcareBadgeVariant.danger;
    } else if (s.contains('complet') ||
        (s.contains('balanc') && !s.contains('unbal')) ||
        s.contains('approv') ||
        s.contains('active') ||
        (s.contains('paid') && !s.contains('not') && !s.contains('part'))) {
      v = IcareBadgeVariant.success;
    } else if (s.contains('unbal') || s.contains('overdue') || s.contains('danger') || s.contains('reject') || s.contains('defaulter') || s.contains('not paid')) {
      v = IcareBadgeVariant.danger;
    } else if (s.contains('part') || s.contains('pend') || s.contains('warn') || s.contains('register')) {
      v = IcareBadgeVariant.warning;
    } else if (s.contains('on loan') || s.contains('excess') || s.contains('info')) {
      v = IcareBadgeVariant.info;
    } else {
      v = IcareBadgeVariant.neutral;
    }

    return IcareStatusBadge(
      label: status,
      variant: v,
      showDot: showDot,
    );
  }

  @override
  Widget build(BuildContext context) {
    final v = variant ?? IcareBadgeVariant.neutral;
    final tokens = IcareSurfaceTokens.of(context);

    Color bg;
    Color text;
    Color border;
    Color dot;

    switch (v) {
      case IcareBadgeVariant.success:
        bg = tokens.successBg;
        text = tokens.successText;
        border = tokens.successBorder;
        dot = tokens.successDot;
        break;
      case IcareBadgeVariant.warning:
        bg = tokens.warningBg;
        text = tokens.warningText;
        border = tokens.warningBorder;
        dot = tokens.warningDot;
        break;
      case IcareBadgeVariant.danger:
        bg = tokens.dangerBg;
        text = tokens.dangerText;
        border = tokens.dangerBorder;
        dot = tokens.dangerDot;
        break;
      case IcareBadgeVariant.info:
        bg = tokens.infoBg;
        text = tokens.infoText;
        border = tokens.infoBorder;
        dot = tokens.infoDot;
        break;
      case IcareBadgeVariant.neutral:
        bg = tokens.neutralBg;
        text = tokens.neutralText;
        border = tokens.neutralBorder;
        dot = tokens.neutralDot;
        break;
    }

    final isMobile = IcareSpacing.isMobile(context);

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isMobile ? 8 : 9,
        vertical: isMobile ? 3.5 : 4,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: IcareSpacing.roundedPill,
        border: isMobile ? null : Border.all(color: border, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (showDot) ...[
            Container(
              width: isMobile ? 5 : 6,
              height: isMobile ? 5 : 6,
              decoration: BoxDecoration(
                color: dot,
                shape: BoxShape.circle,
              ),
            ),
            SizedBox(width: isMobile ? 4.5 : 5),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: IcareTypography.statusBadge.copyWith(
                color: text,
                fontSize: isMobile ? 10.5 : 11,
                fontWeight: isMobile ? FontWeight.w700 : FontWeight.w600,
                letterSpacing: isMobile ? 0.05 : 0.1,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
