import 'package:flutter/material.dart';

import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../auth/presentation/widgets/auth_entry_components.dart';
import '../../../auth/presentation/widgets/icare_brand_crest.dart';

/// Shared modern fintech token-entry gate matching [LoginScreen] across Light/Dark themes
/// and all accent presets. Used by both Branch Manager and Credit Officer onboarding portals.
class IcareOnboardingTokenGate extends StatelessWidget {
  final String title;
  final String subtitle;
  final String fieldLabel;
  final String fieldHint;
  final String submitLabel;
  final TextEditingController tokenController;
  final String? errorMessage;
  final bool isLoading;
  final VoidCallback onSubmit;
  final VoidCallback onBackToLogin;
  final String? badgeLabel;
  final IconData portalIcon;

  const IcareOnboardingTokenGate({
    super.key,
    required this.title,
    required this.subtitle,
    required this.fieldLabel,
    required this.fieldHint,
    required this.submitLabel,
    required this.tokenController,
    this.errorMessage,
    this.isLoading = false,
    required this.onSubmit,
    required this.onBackToLogin,
    this.badgeLabel,
    this.portalIcon = Icons.vpn_key_outlined,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final hasError = errorMessage != null && errorMessage!.trim().isNotEmpty;

    return Scaffold(
      backgroundColor: tokens.canvas,
      body: Stack(
        children: [
          Positioned(
            top: -120,
            left: -80,
            right: -80,
            height: 360,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.topCenter,
                    radius: 0.95,
                    colors: [
                      tokens.brandPrimary.withValues(alpha: tokens.isDark ? 0.22 : 0.14),
                      tokens.brandPrimary.withValues(alpha: 0.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: EdgeInsets.symmetric(
                  horizontal: isMobile ? 16 : 24,
                  vertical: isMobile ? 20 : 32,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Container(
                    padding: EdgeInsets.fromLTRB(
                      isMobile ? 20 : 28,
                      isMobile ? 24 : 32,
                      isMobile ? 20 : 28,
                      isMobile ? 20 : 26,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: tokens.borderSubtle.withValues(alpha: 0.75),
                        width: 0.75,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: tokens.isDark ? 0.34 : 0.06,
                          ),
                          blurRadius: 28,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: IcareBrandCrest(
                            size: isMobile ? 64 : 76,
                            heroTag: null,
                            animateSweep: false,
                          ),
                        ),
                        const SizedBox(height: 16),
                        if (badgeLabel != null && badgeLabel!.trim().isNotEmpty) ...[
                          Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.brandSoftBg,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    portalIcon,
                                    size: 13,
                                    color: tokens.brandPrimary,
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    badgeLabel!,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.brandPrimary,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: isMobile ? 20 : 22,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          subtitle,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.4,
                            color: tokens.textSecondary,
                          ),
                        ),
                        if (hasError) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.dangerBg,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: tokens.dangerBorder.withValues(alpha: 0.7),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.error_outline_rounded,
                                  size: 17,
                                  color: tokens.dangerDot,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    errorMessage!.trim(),
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: tokens.dangerText,
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        IcareAuthField(
                          controller: tokenController,
                          label: fieldLabel,
                          hint: fieldHint,
                          prefixIcon: portalIcon,
                          textInputAction: TextInputAction.done,
                          enabled: !isLoading,
                          onSubmitted: (_) => onSubmit(),
                        ),
                        const SizedBox(height: 16),
                        IcareTactilePrimaryButton(
                          isLoading: isLoading,
                          label: submitLabel,
                          loadingLabel: 'Verifying...',
                          trailingIcon: Icons.arrow_forward_rounded,
                          onPressed: onSubmit,
                        ),
                        const SizedBox(height: 12),
                        Center(
                          child: TextButton.icon(
                            onPressed: isLoading ? null : onBackToLogin,
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 44),
                              foregroundColor: tokens.textSecondary,
                            ),
                            icon: const Icon(Icons.arrow_back_rounded, size: 16),
                            label: const Text(
                              'Back to Staff Sign-In',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
