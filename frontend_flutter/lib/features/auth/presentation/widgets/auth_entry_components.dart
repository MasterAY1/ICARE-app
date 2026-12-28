import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/icare_theme_tokens.dart';

/// Supported authentication & activation modes inside the unified entry flow.
enum AuthEntryMode {
  signIn,
  onboardingAccess,
}

/// Reduced-motion-aware segmented mode selector between Staff Sign-In and Onboarding Access.
class IcareAuthModeSegmentedBar extends StatelessWidget {
  final AuthEntryMode activeMode;
  final ValueChanged<AuthEntryMode> onModeChanged;
  final bool enabled;

  const IcareAuthModeSegmentedBar({
    super.key,
    required this.activeMode,
    required this.onModeChanged,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    final Duration animDuration =
        reduceMotion ? Duration.zero : const Duration(milliseconds: 220);

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceHover,
        borderRadius: BorderRadius.circular(14),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double segmentWidth = constraints.maxWidth / 2;
          return Stack(
            children: [
              AnimatedAlign(
                duration: animDuration,
                curve: Curves.easeOutCubic,
                alignment: activeMode == AuthEntryMode.signIn
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                child: Container(
                  width: segmentWidth,
                  height: 44,
                  decoration: BoxDecoration(
                    color: tokens.surface,
                    borderRadius: BorderRadius.circular(11),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black
                            .withValues(alpha: tokens.isDark ? 0.28 : 0.07),
                        blurRadius: 10,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: _SegmentButton(
                      label: 'Staff Sign-In',
                      icon: Icons.lock_outline_rounded,
                      selected: activeMode == AuthEntryMode.signIn,
                      enabled: enabled,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onModeChanged(AuthEntryMode.signIn);
                      },
                    ),
                  ),
                  Expanded(
                    child: _SegmentButton(
                      label: 'Onboarding Access',
                      icon: Icons.badge_outlined,
                      selected: activeMode == AuthEntryMode.onboardingAccess,
                      enabled: enabled,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        onModeChanged(AuthEntryMode.onboardingAccess);
                      },
                    ),
                  ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SegmentButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  const _SegmentButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final Color iconColor = selected ? tokens.brandPrimary : tokens.textMuted;
    final Color textColor = selected ? tokens.textPrimary : tokens.textMuted;

    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: label,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: iconColor),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                    color: textColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Modern soft-filled, focus-aware input field built for bright sunlight & desktop web.
class IcareAuthField extends StatefulWidget {
  final TextEditingController controller;
  final String label;
  final Widget? labelTrailing;
  final String hint;
  final IconData prefixIcon;
  final bool obscureText;
  final TextInputAction textInputAction;
  final TextInputType keyboardType;
  final Iterable<String>? autofillHints;
  final Widget? suffixIcon;
  final FocusNode? focusNode;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final bool tabularDigits;
  final bool enabled;

  const IcareAuthField({
    super.key,
    required this.controller,
    required this.label,
    this.labelTrailing,
    required this.hint,
    required this.prefixIcon,
    this.obscureText = false,
    this.textInputAction = TextInputAction.next,
    this.keyboardType = TextInputType.text,
    this.autofillHints,
    this.suffixIcon,
    this.focusNode,
    this.onSubmitted,
    this.onChanged,
    this.tabularDigits = false,
    this.enabled = true,
  });

  @override
  State<IcareAuthField> createState() => _IcareAuthFieldState();
}

class _IcareAuthFieldState extends State<IcareAuthField> {
  FocusNode? _internalFocusNode;
  bool _isFocused = false;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_internalFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _effectiveFocusNode.addListener(_handleFocusChange);
    _isFocused = _effectiveFocusNode.hasFocus;
  }

  @override
  void didUpdateWidget(covariant IcareAuthField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      final oldNode = oldWidget.focusNode ?? _internalFocusNode;
      oldNode?.removeListener(_handleFocusChange);
      if (widget.focusNode != null && _internalFocusNode != null) {
        _internalFocusNode!.dispose();
        _internalFocusNode = null;
      }
      _effectiveFocusNode.addListener(_handleFocusChange);
      _isFocused = _effectiveFocusNode.hasFocus;
    }
  }

  void _handleFocusChange() {
    if (!mounted) return;
    final hasFocus = _effectiveFocusNode.hasFocus;
    if (_isFocused != hasFocus) {
      setState(() => _isFocused = hasFocus);
    }
  }

  @override
  void dispose() {
    (widget.focusNode ?? _internalFocusNode)
        ?.removeListener(_handleFocusChange);
    _internalFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final Color fillColor = !widget.enabled
        ? tokens.surfaceHover.withValues(alpha: 0.65)
        : (_isFocused ? tokens.surface : tokens.surfaceHover);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                  letterSpacing: 0.05,
                ),
              ),
            ),
            if (widget.labelTrailing != null) ...[
              const SizedBox(width: 8),
              Flexible(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: widget.labelTrailing!,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        TextField(
          controller: widget.controller,
          focusNode: _effectiveFocusNode,
          enabled: widget.enabled,
          obscureText: widget.obscureText,
          textInputAction: widget.textInputAction,
          keyboardType: widget.keyboardType,
          autofillHints: widget.autofillHints,
          onSubmitted: widget.onSubmitted,
          onChanged: widget.onChanged,
          cursorColor: tokens.brandPrimary,
          style: TextStyle(
            color: tokens.textPrimary,
            fontSize: 14.5,
            fontWeight: FontWeight.w500,
            fontFeatures: widget.tabularDigits
                ? const [FontFeature.tabularFigures()]
                : null,
          ),
          decoration: InputDecoration(
            hintText: widget.hint,
            hintStyle: TextStyle(
              color: tokens.textLight,
              fontSize: 13.5,
              fontWeight: FontWeight.w400,
            ),
            filled: true,
            fillColor: fillColor,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            prefixIcon: Icon(
              widget.prefixIcon,
              size: 18,
              color: _isFocused ? tokens.brandPrimary : tokens.textMuted,
            ),
            suffixIcon: widget.suffixIcon,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(
                color: tokens.borderSubtle.withValues(alpha: 0.9),
                width: 0.8,
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(
                color: tokens.borderSubtle.withValues(alpha: 0.9),
                width: 0.8,
              ),
            ),
            disabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(
                color: tokens.borderSubtle.withValues(alpha: 0.5),
                width: 0.8,
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(
                color: tokens.brandPrimary,
                width: 1.6,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Tactile full-width primary CTA button with press micro-scale and inline loading state.
class IcareTactilePrimaryButton extends StatefulWidget {
  final bool isLoading;
  final String label;
  final String? loadingLabel;
  final VoidCallback onPressed;
  final IconData trailingIcon;

  const IcareTactilePrimaryButton({
    super.key,
    required this.isLoading,
    required this.label,
    this.loadingLabel,
    required this.onPressed,
    this.trailingIcon = Icons.arrow_forward_rounded,
  });

  @override
  State<IcareTactilePrimaryButton> createState() =>
      _IcareTactilePrimaryButtonState();
}

class _IcareTactilePrimaryButtonState extends State<IcareTactilePrimaryButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pressController;
  late final Animation<double> _scaleAnim;

  @override
  void initState() {
    super.initState();
    _pressController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 80),
    );
    _scaleAnim = Tween<double>(begin: 1.0, end: 0.982).animate(
      CurvedAnimation(parent: _pressController, curve: Curves.easeOut),
    );
  }

  @override
  void dispose() {
    _pressController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    final Duration switchDuration =
        reduceMotion ? Duration.zero : const Duration(milliseconds: 180);
    final String activeLoadingLabel = widget.loadingLabel ?? 'Signing in...';

    return Semantics(
      button: true,
      enabled: !widget.isLoading,
      label: widget.isLoading ? activeLoadingLabel : widget.label,
      child: AnimatedBuilder(
        animation: _scaleAnim,
        builder: (context, child) {
          return Transform.scale(
            scale: reduceMotion ? 1.0 : _scaleAnim.value,
            child: child,
          );
        },
        child: MouseRegion(
          cursor: widget.isLoading
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: widget.isLoading || reduceMotion
                ? null
                : (_) => _pressController.forward(),
            onTapUp: widget.isLoading
                ? null
                : (_) {
                    if (!reduceMotion) {
                      _pressController.reverse();
                    }
                    HapticFeedback.mediumImpact();
                    widget.onPressed();
                  },
            onTapCancel: () {
              if (!reduceMotion) {
                _pressController.reverse();
              }
            },
            child: Container(
              height: 52,
              width: double.infinity,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    tokens.brandPrimaryDark,
                    tokens.brandPrimary,
                  ],
                ),
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: tokens.brandPrimary
                        .withValues(alpha: tokens.isDark ? 0.34 : 0.24),
                    blurRadius: 14,
                    offset: const Offset(0, 5),
                  ),
                ],
              ),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: AnimatedSwitcher(
                duration: switchDuration,
                child: widget.isLoading
                    ? Row(
                        key: ValueKey('btn_loading_$activeLoadingLabel'),
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(Colors.white),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(
                              activeLoadingLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.1,
                              ),
                            ),
                          ),
                        ],
                      )
                    : Row(
                        key: ValueKey('btn_idle_${widget.label}'),
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              widget.label,
                              softWrap: true,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.15,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                            widget.trailingIcon,
                            size: 17,
                            color: Colors.white,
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

/// Real-time accessible password criteria checklist matching backend policy.
class PasswordRequirementsChecklist extends StatelessWidget {
  final String currentPassword;
  final String newPassword;
  final String confirmPassword;

  const PasswordRequirementsChecklist({
    super.key,
    required this.currentPassword,
    required this.newPassword,
    required this.confirmPassword,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final String trimmed = newPassword.trim();
    final bool hasMinLength = trimmed.length >= 8;
    final bool differsFromTemp =
        trimmed.isNotEmpty && trimmed != currentPassword.trim();
    final bool matchesConfirm =
        trimmed.isNotEmpty && trimmed == confirmPassword.trim();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: tokens.surfaceHover,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: tokens.borderSubtle.withValues(alpha: 0.9),
          width: 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ACTIVATION PASSWORD REQUIREMENTS',
            style: TextStyle(
              color: tokens.textMuted,
              fontSize: 10,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.7,
            ),
          ),
          const SizedBox(height: 8),
          _RequirementItem(
            label: 'At least 8 characters',
            met: hasMinLength,
          ),
          const SizedBox(height: 5),
          _RequirementItem(
            label: 'Different from your temporary password',
            met: differsFromTemp,
          ),
          const SizedBox(height: 5),
          _RequirementItem(
            label: 'Matches confirmation field',
            met: matchesConfirm,
          ),
        ],
      ),
    );
  }
}

class _RequirementItem extends StatelessWidget {
  final String label;
  final bool met;

  const _RequirementItem({required this.label, required this.met});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final Color iconColor = met ? tokens.successDot : tokens.textLight;
    final Color textColor = met ? tokens.successText : tokens.textMuted;

    return Row(
      children: [
        Icon(
          met
              ? Icons.check_circle_rounded
              : Icons.radio_button_unchecked_rounded,
          size: 15,
          color: iconColor,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            softWrap: true,
            style: TextStyle(
              fontSize: 12,
              fontWeight: met ? FontWeight.w600 : FontWeight.w400,
              color: textColor,
            ),
          ),
        ),
      ],
    );
  }
}

/// Interactive Onboarding & Invitation Access hub routed directly to real portals.
class OnboardingAccessPanel extends StatelessWidget {
  final TextEditingController tokenController;
  final VoidCallback onSubmitToken;
  final VoidCallback onOpenBranchPortal;
  final VoidCallback onOpenOfficerPortal;
  final VoidCallback onSwitchToSignIn;

  const OnboardingAccessPanel({
    super.key,
    required this.tokenController,
    required this.onSubmitToken,
    required this.onOpenBranchPortal,
    required this.onOpenOfficerPortal,
    required this.onSwitchToSignIn,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IcareAuthField(
          controller: tokenController,
          label: 'Invitation Token',
          hint: 'e.g. onb_branch_... or onb_co_...',
          prefixIcon: Icons.vpn_key_outlined,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => onSubmitToken(),
        ),
        const SizedBox(height: 12),
        IcareTactilePrimaryButton(
          isLoading: false,
          label: 'Open Onboarding Workspace',
          trailingIcon: Icons.launch_rounded,
          onPressed: onSubmitToken,
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _PortalShortcutButton(
                title: 'Branch Portal',
                subtitle: 'Branch token lookup',
                icon: Icons.apartment_rounded,
                onTap: onOpenBranchPortal,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _PortalShortcutButton(
                title: 'Officer Portal',
                subtitle: 'Officer workspace',
                icon: Icons.person_pin_outlined,
                onTap: onOpenOfficerPortal,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: tokens.infoBg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                size: 16,
                color: tokens.infoText,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'New staff with temporary credentials?',
                      softWrap: true,
                      style: TextStyle(
                        color: tokens.infoText,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Sign in with your temporary password to activate your account.',
                      softWrap: true,
                      style: TextStyle(
                        color: tokens.textSecondary,
                        fontSize: 11.5,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 4),
                    InkWell(
                      onTap: onSwitchToSignIn,
                      borderRadius: BorderRadius.circular(6),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          'Go to Staff Sign-In',
                          style: TextStyle(
                            color: tokens.infoText,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PortalShortcutButton extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  final VoidCallback onTap;

  const _PortalShortcutButton({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Material(
      color: tokens.surfaceHover,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: () {
          HapticFeedback.lightImpact();
          onTap();
        },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: tokens.borderSubtle.withValues(alpha: 0.9),
              width: 0.8,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: tokens.brandSoftBg,
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Icon(icon, size: 17, color: tokens.brandPrimary),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      softWrap: true,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                    Text(
                      subtitle,
                      softWrap: true,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: tokens.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
