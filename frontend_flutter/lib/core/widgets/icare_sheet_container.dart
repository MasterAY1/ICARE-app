import 'package:flutter/material.dart';
import '../theme/icare_theme_tokens.dart';
import '../theme/icare_typography.dart';

/// Modern fintech modal container used inside [showIcareAdaptiveSheet].
///
/// - Mobile (`!isDialog`): top drag handle, compact 1-line header with optional
///   rounded icon badge and close button, keyboard-safe `viewInsets.bottom`
///   padding, hairline dividers, and a sticky bottom action row (46px buttons).
/// - Desktop (`isDialog`): clean dialog layout with optional subtitle, hairline
///   divider, scrollable/padded body, and right-aligned action row (42px).
class IcareSheetContainer extends StatelessWidget {
  final bool isDialog;
  final String title;
  final String? subtitle;
  final String? metaLabel;
  final IconData? icon;
  final Color? iconColor;
  final Color? iconBg;
  final Color? titleColor;
  final Widget body;
  final Widget? secondaryAction;
  final Widget? primaryAction;
  final Widget? footer;
  final bool scrollableBody;
  final VoidCallback? onClose;
  final bool showCloseButton;

  const IcareSheetContainer({
    super.key,
    required this.isDialog,
    required this.title,
    this.subtitle,
    this.metaLabel,
    this.icon,
    this.iconColor,
    this.iconBg,
    this.titleColor,
    required this.body,
    this.secondaryAction,
    this.primaryAction,
    this.footer,
    this.scrollableBody = true,
    this.onClose,
    this.showCloseButton = true,
  });

  static ButtonStyle primaryButtonStyle(
    IcareSurfaceTokens tokens, {
    Color? backgroundColor,
    required bool isDialog,
  }) {
    return ElevatedButton.styleFrom(
      backgroundColor: backgroundColor ?? tokens.brandPrimaryDark,
      foregroundColor: Colors.white,
      disabledBackgroundColor: tokens.surfaceHover,
      disabledForegroundColor: tokens.textMuted,
      elevation: 0,
      minimumSize: Size(0, isDialog ? 42 : 46),
      padding: EdgeInsets.symmetric(
        horizontal: isDialog ? 18 : 16,
        vertical: isDialog ? 10 : 12,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
    );
  }

  static ButtonStyle secondaryButtonStyle(
    IcareSurfaceTokens tokens, {
    required bool isDialog,
  }) {
    return OutlinedButton.styleFrom(
      minimumSize: Size(0, isDialog ? 42 : 46),
      side: BorderSide(color: tokens.borderStrong),
      foregroundColor: tokens.textSecondary,
      padding: EdgeInsets.symmetric(
        horizontal: isDialog ? 16 : 14,
        vertical: isDialog ? 10 : 12,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final hasActions = footer != null || primaryAction != null || secondaryAction != null;

    final headerIcon = icon != null
        ? Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: iconBg ?? tokens.brandSoftBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                icon,
                size: 19,
                color: iconColor ?? tokens.brandPrimary,
              ),
            ),
          )
        : const SizedBox.shrink();

    final bodyContent = scrollableBody
        ? Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                isDialog ? 20 : 16,
                isDialog ? 16 : 14,
                isDialog ? 20 : 16,
                isDialog ? 18 : 16,
              ),
              child: body,
            ),
          )
        : Flexible(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                isDialog ? 20 : 16,
                12,
                isDialog ? 20 : 16,
                12,
              ),
              child: body,
            ),
          );

    if (!isDialog) {
      return Material(
        color: tokens.surfaceElevated,
        child: AnimatedPadding(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 4),
                child: Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: tokens.borderStrong.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 8, 10),
                child: Row(
                  children: [
                    headerIcon,
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: IcareTypography.sheetTitleMobile.copyWith(
                              color: titleColor ?? tokens.textPrimary,
                            ),
                          ),
                          if (metaLabel != null && metaLabel!.trim().isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              metaLabel!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.textMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (showCloseButton)
                      IconButton(
                        tooltip: 'Close',
                        onPressed: onClose ?? () => Navigator.of(context).maybePop(),
                        icon: Icon(Icons.close_rounded, size: 20, color: tokens.textMuted),
                        constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                      ),
                  ],
                ),
              ),
              Divider(height: 0.8, thickness: 0.8, color: tokens.borderSubtle),
              bodyContent,
              if (hasActions)
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                  decoration: BoxDecoration(
                    color: tokens.surfaceElevated,
                    border: Border(
                      top: BorderSide(color: tokens.borderSubtle, width: 0.8),
                    ),
                  ),
                  child: footer ??
                      (secondaryAction != null && primaryAction != null
                          ? Row(
                              children: [
                                Expanded(flex: 2, child: secondaryAction!),
                                const SizedBox(width: 10),
                                Expanded(flex: 3, child: primaryAction!),
                              ],
                            )
                          : SizedBox(
                              width: double.infinity,
                              child: primaryAction ?? secondaryAction,
                            )),
                ),
            ],
          ),
        ),
      );
    }

    return Material(
      color: tokens.surfaceElevated,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 12, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                headerIcon,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                          color: titleColor ?? tokens.textPrimary,
                        ),
                      ),
                      if (metaLabel != null && metaLabel!.trim().isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          metaLabel!,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textMuted,
                          ),
                        ),
                      ],
                      if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          subtitle!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: tokens.textSecondary,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (showCloseButton)
                  IconButton(
                    tooltip: 'Close',
                    onPressed: onClose ?? () => Navigator.of(context).maybePop(),
                    icon: Icon(Icons.close_rounded, size: 20, color: tokens.textMuted),
                  ),
              ],
            ),
          ),
          Divider(height: 0.8, thickness: 0.8, color: tokens.borderSubtle),
          bodyContent,
          if (hasActions)
            Container(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated,
                border: Border(
                  top: BorderSide(color: tokens.borderSubtle, width: 0.8),
                ),
              ),
              child: footer ??
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      if (secondaryAction != null) secondaryAction!,
                      if (secondaryAction != null && primaryAction != null)
                        const SizedBox(width: 10),
                      if (primaryAction != null) primaryAction!,
                    ],
                  ),
            ),
        ],
      ),
    );
  }
}
