import 'package:flutter/material.dart';
import '../theme/icare_motion.dart';
import '../theme/icare_spacing.dart';
import '../theme/icare_theme_tokens.dart';

/// Universal institutional banking card container
class IcareCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final Color? backgroundColor;
  final Color? topAccentColor;
  final double topAccentHeight;
  final VoidCallback? onTap;
  final Border? border;
  final BorderRadius? borderRadius;

  const IcareCard({
    super.key,
    required this.child,
    this.padding,
    this.backgroundColor,
    this.topAccentColor,
    this.topAccentHeight = 3.0,
    this.onTap,
    this.border,
    this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final effectivePadding = padding ?? IcareSpacing.cardPadding(context);
    final effectiveRadius = borderRadius ??
        (isMobile ? IcareSpacing.roundedCardMobile : IcareSpacing.roundedMd);

    Widget cardBody = Container(
      decoration: BoxDecoration(
        color: backgroundColor ?? tokens.surface,
        borderRadius: effectiveRadius,
        border: border ??
            Border.all(
              color: isMobile
                  ? tokens.borderSubtle.withValues(alpha: 0.7)
                  : tokens.borderSubtle,
              width: isMobile ? 0.75 : 1.0,
            ),
        boxShadow: isMobile
            ? [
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
              ]
            : [
                BoxShadow(
                  color: tokens.isDark
                      ? const Color(0x28000000)
                      : const Color(0x0A0F172A),
                  blurRadius: tokens.isDark ? 8 : 4,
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
            if (topAccentColor != null && !isMobile)
              Container(
                height: topAccentHeight,
                color: topAccentColor,
              ),
            Padding(
              padding: effectivePadding,
              child: child,
            ),
          ],
        ),
      ),
    );

    if (onTap != null) {
      return IcareTactileScale(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: effectiveRadius,
            child: cardBody,
          ),
        ),
      );
    }

    return cardBody;
  }
}
