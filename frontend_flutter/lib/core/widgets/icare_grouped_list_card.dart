import 'package:flutter/material.dart';
import '../theme/icare_spacing.dart';
import '../theme/icare_theme_tokens.dart';

/// Single rounded fintech container with inset hairline dividers between rows.
/// Eliminates nested "card soup" on mobile transaction feeds, meeting rosters,
/// and approval queues across both Light and Dark modes.
class IcareGroupedListCard extends StatelessWidget {
  final List<Widget> children;
  final Widget? header;
  final Widget? footer;
  final Widget? emptyState;
  final double dividerIndent;
  final double dividerEndIndent;
  final Color? backgroundColor;
  final EdgeInsetsGeometry? margin;

  const IcareGroupedListCard({
    super.key,
    required this.children,
    this.header,
    this.footer,
    this.emptyState,
    this.dividerIndent = 16.0,
    this.dividerEndIndent = 16.0,
    this.backgroundColor,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final effectiveRadius =
        isMobile ? IcareSpacing.roundedCardMobile : IcareSpacing.roundedLg;
    final hasChildren = children.isNotEmpty;

    Widget card = Container(
      margin: margin,
      decoration: BoxDecoration(
        color: backgroundColor ?? tokens.surface,
        borderRadius: effectiveRadius,
        border: Border.all(
          color: tokens.borderSubtle.withValues(alpha: 0.7),
          width: 0.75,
        ),
        boxShadow: [
          BoxShadow(
            color: tokens.isDark
                ? const Color(0x2E000000)
                : const Color(0x0A0F172A),
            blurRadius: tokens.isDark ? 14 : 12,
            offset: const Offset(0, 3),
          ),
          BoxShadow(
            color: tokens.isDark
                ? const Color(0x18000000)
                : const Color(0x050F172A),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: effectiveRadius,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (header != null) ...[
              header!,
              if (hasChildren || emptyState != null)
                Divider(
                  height: 0.5,
                  thickness: 0.5,
                  color: tokens.borderSubtle.withValues(alpha: 0.75),
                ),
            ],
            if (!hasChildren && emptyState != null)
              emptyState!
            else
              for (int i = 0; i < children.length; i++) ...[
                children[i],
                if (i < children.length - 1)
                  Divider(
                    height: 0.5,
                    thickness: 0.5,
                    indent: dividerIndent,
                    endIndent: dividerEndIndent,
                    color: tokens.borderSubtle.withValues(alpha: 0.75),
                  ),
              ],
            if (footer != null) ...[
              if (hasChildren || emptyState != null)
                Divider(
                  height: 0.5,
                  thickness: 0.5,
                  color: tokens.borderSubtle.withValues(alpha: 0.75),
                ),
              footer!,
            ],
          ],
        ),
      ),
    );

    return card;
  }
}

/// Companion two-line fintech row designed to live inside [IcareGroupedListCard].
/// Anatomy: optional 38px circular monogram/icon, title + 1-line metadata,
/// and right-aligned tabular Naira amount + optional borderless status badge.
class IcareGroupedListTile extends StatelessWidget {
  final Widget? leading;
  final IconData? leadingIcon;
  final String? monogramText;
  final Color? leadingColor;
  final Color? leadingBg;
  final String title;
  final String? subtitle;
  final String? trailingAmount;
  final Color? trailingAmountColor;
  final Widget? trailingBadge;
  final Widget? trailing;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  const IcareGroupedListTile({
    super.key,
    this.leading,
    this.leadingIcon,
    this.monogramText,
    this.leadingColor,
    this.leadingBg,
    required this.title,
    this.subtitle,
    this.trailingAmount,
    this.trailingAmountColor,
    this.trailingBadge,
    this.trailing,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
  });

  Widget? _buildLeading(IcareSurfaceTokens tokens) {
    if (leading != null) return leading;
    if (leadingIcon == null && (monogramText == null || monogramText!.trim().isEmpty)) {
      return null;
    }
    final fg = leadingColor ?? tokens.brandPrimary;
    final bg = leadingBg ?? tokens.brandSoftBg;
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
      ),
      child: leadingIcon != null
          ? Icon(leadingIcon, size: 19, color: fg)
          : Text(
              monogramText!.trim(),
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: fg,
                letterSpacing: 0.2,
              ),
            ),
    );
  }

  Widget? _buildTrailing(IcareSurfaceTokens tokens) {
    if (trailing != null) return trailing;
    if (trailingAmount == null && trailingBadge == null) return null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (trailingAmount != null)
          Text(
            trailingAmount!,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: trailingAmountColor ?? tokens.textPrimary,
              letterSpacing: -0.2,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        if (trailingAmount != null && trailingBadge != null)
          const SizedBox(height: 4),
        if (trailingBadge != null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: trailingBadge!,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final leadingWidget = _buildLeading(tokens);
    final trailingWidget = _buildTrailing(tokens);

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: padding,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (leadingWidget != null) ...[
                  leadingWidget,
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.textPrimary,
                          letterSpacing: -0.15,
                          height: 1.2,
                        ),
                      ),
                      if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                        const SizedBox(height: 2.5),
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w400,
                            color: tokens.textMuted,
                            height: 1.2,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailingWidget != null) ...[
                  const SizedBox(width: 10),
                  trailingWidget,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
