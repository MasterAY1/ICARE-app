import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';
import '../../../core/auth/role_utils.dart';
import '../../../core/errors/app_error_formatter.dart';
import '../../../core/offline/connectivity_service.dart';
import '../../../core/offline/offline_database_service.dart';
import '../../../core/offline/offline_sync_manager.dart';
import '../../../core/theme/icare_theme_tokens.dart';
import '../../../core/theme/theme_controller.dart';
import '../../../core/utils/image_picker_helper.dart';
import '../../../core/widgets/icare_sheet_container.dart';
import '../../../core/widgets/icare_skeleton_loader.dart';
import '../data/models/profile_models.dart';
import '../data/profile_api_service.dart';
import 'widgets/appearance_theme_studio_card.dart';
import 'widgets/device_session_activity_card.dart';
import 'widgets/email_recovery_card.dart';
import 'widgets/profile_identity_hero_card.dart';
import 'widgets/profile_personal_details_card.dart';
import 'widgets/security_mfa_password_card.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';

enum _SettingsSection {
  account(
    'Account & Profile',
    'Personal details & desk note',
    Icons.person_outline_rounded,
  ),
  email(
    'Email & Recovery',
    'Confirmed inbox & reset access',
    Icons.mark_email_read_outlined,
  ),
  security(
    'Security & Sign-In',
    'Password, Email 2FA & sessions',
    Icons.verified_user_outlined,
  ),
  appearance(
    'Appearance & Device',
    'Theme, offline sync & sign-ins',
    Icons.palette_outlined,
  );

  final String label;
  final String subtitle;
  final IconData icon;
  const _SettingsSection(this.label, this.subtitle, this.icon);
}

/// Unified two-tier Staff Settings & Profile workspace accessible to ALL ICARE roles.
/// Wide containers (>= 880px) render a sticky left section navigation rail beside a
/// max-820px content pane; compact screens render an ordered top tab strip.
class SettingsProfileScreen extends ConsumerStatefulWidget {
  final Future<void> Function()? onRequestSignOut;
  final VoidCallback? onOpenOutboxSync;

  const SettingsProfileScreen({
    super.key,
    this.onRequestSignOut,
    this.onOpenOutboxSync,
  });

  @override
  ConsumerState<SettingsProfileScreen> createState() =>
      _SettingsProfileScreenState();
}

class _SettingsProfileScreenState extends ConsumerState<SettingsProfileScreen> {
  final _formKey = GlobalKey<FormState>();
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _emergencyCtrl = TextEditingController();
  final _bioCtrl = TextEditingController();

  bool _isLoading = true;
  String? _loadError;
  bool _isSavingProfile = false;
  bool _isUploadingAvatar = false;
  bool _isMfaBusy = false;
  bool _isPasswordBusy = false;
  bool _isSessionBusy = false;
  bool _hasUnsavedChanges = false;
  bool _hydratedFieldsOnce = false;
  _SettingsSection _activeSection = _SettingsSection.account;

  ThemeSyncStatus _themeSyncStatus = ThemeSyncStatus.idle;
  String? _themeSyncError;

  StaffProfileSnapshot? _snapshot;

  @override
  void initState() {
    super.initState();
    _phoneCtrl.addListener(_markDirty);
    _emailCtrl.addListener(_markDirty);
    _emergencyCtrl.addListener(_markDirty);
    _bioCtrl.addListener(_markDirty);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _loadProfile();
      }
    });
  }

  void _markDirty() {
    if (_hydratedFieldsOnce && !_hasUnsavedChanges && mounted) {
      setState(() => _hasUnsavedChanges = true);
    }
  }

  @override
  void dispose() {
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _emergencyCtrl.dispose();
    _bioCtrl.dispose();
    super.dispose();
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    final tokens = IcareSurfaceTokens.of(context);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError
            ? tokens.dangerDot
            : (tokens.isDark ? tokens.brandPrimaryDark : tokens.brandPrimary),
      ),
    );
  }

  void _hydrateControllersFromUser(AuthUser user, String emergencyContact) {
    _hydratedFieldsOnce = false;
    _phoneCtrl.text = user.phone;
    _emailCtrl.text = user.email;
    _emergencyCtrl.text = emergencyContact;
    _bioCtrl.text = user.bio;
    _hasUnsavedChanges = false;
    _hydratedFieldsOnce = true;
  }

  Future<void> _loadProfile({bool forceHydrateFields = true}) async {
    if (!mounted) return;
    setState(() {
      _isLoading = _snapshot == null;
      _loadError = null;
    });

    try {
      final api = ref.read(profileApiServiceProvider);
      final snap = await api.fetchProfile();
      if (!mounted) return;

      if (forceHydrateFields || !_hasUnsavedChanges) {
        _hydrateControllersFromUser(snap.user, snap.emergencyContact);
      }

      setState(() {
        _snapshot = snap;
        _isLoading = false;
      });

      await ref
          .read(authControllerProvider.notifier)
          .updateAuthenticatedUser(snap.user);
      if (snap.user.preferences.isNotEmpty) {
        await ref
            .read(themeControllerProvider.notifier)
            .applyRemotePreferences(snap.user.preferences);
      }
    } catch (e) {
      if (!mounted) return;
      final authState = ref.read(authControllerProvider);
      if (authState is AuthStateAuthenticated && !_hydratedFieldsOnce) {
        _hydrateControllersFromUser(authState.user, '');
      }
      setState(() {
        _isLoading = false;
        _loadError = AppErrorDetails.from(e).message;
      });
    }
  }

  Future<void> _handlePickAndUploadAvatar() async {
    try {
      final picked = await IcareAvatarPicker.pickProfilePhoto(context);
      if (picked == null || !mounted) return;

      if (picked.bytes.length > 5 * 1024 * 1024) {
        _showSnack('Profile photo must be under 5 MB.', isError: true);
        return;
      }

      setState(() => _isUploadingAvatar = true);
      final api = ref.read(profileApiServiceProvider);
      final result = await api.uploadAvatar(
        bytes: picked.bytes,
        fileName: picked.fileName,
      );
      if (!mounted) return;

      if (ref.read(themeControllerProvider).hapticsEnabled) {
        HapticFeedback.mediumImpact();
      }

      final currentAuth = ref.read(authControllerProvider);
      if (currentAuth is AuthStateAuthenticated) {
        final updated = currentAuth.user.copyWith(avatarUrl: result.avatarUrl);
        await ref
            .read(authControllerProvider.notifier)
            .updateAuthenticatedUser(updated);
      }

      _showSnack('${result.message} (${result.sizeKb} KB)');
      await _loadProfile(forceHydrateFields: false);
    } catch (e) {
      _showSnack(AppErrorDetails.from(e).message, isError: true);
    } finally {
      if (mounted) {
        setState(() => _isUploadingAvatar = false);
      }
    }
  }

  Future<void> _handleRemoveAvatar() async {
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 400),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: 'Remove Photo',
          icon: Icons.delete_outline_rounded,
          iconColor: tokens.dangerDot,
          iconBg: tokens.dangerBg,
          body: Text(
            'Revert your avatar to account initials?',
            style: TextStyle(fontSize: 13, color: tokens.textSecondary),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: IcareSheetContainer.secondaryButtonStyle(
              tokens,
              isDialog: isDialog,
            ),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: IcareSheetContainer.primaryButtonStyle(
              tokens,
              backgroundColor: tokens.dangerDot,
              isDialog: isDialog,
            ),
            child: const Text('Remove Photo'),
          ),
        );
      },
    );
    if (confirm != true || !mounted) return;

    setState(() => _isUploadingAvatar = true);
    try {
      final api = ref.read(profileApiServiceProvider);
      final updatedUser = await api.removeAvatar();
      if (!mounted) return;
      await ref
          .read(authControllerProvider.notifier)
          .updateAuthenticatedUser(updatedUser);
      await _loadProfile(forceHydrateFields: false);
      _showSnack('Profile photograph removed.');
    } catch (e) {
      _showSnack(AppErrorDetails.from(e).message, isError: true);
    } finally {
      if (mounted) {
        setState(() => _isUploadingAvatar = false);
      }
    }
  }

  Future<void> _handleSavePersonalDetails() async {
    final formState = _formKey.currentState;
    if (formState != null && !formState.validate()) {
      return;
    }

    final currentAuth = ref.read(authControllerProvider);
    final currentRole = _snapshot?.user.role ??
        (currentAuth is AuthStateAuthenticated ? currentAuth.user.role : '');
    final isCo = IcareRoleUtils.isCo(currentRole);

    setState(() => _isSavingProfile = true);
    try {
      final api = ref.read(profileApiServiceProvider);
      final prefsJson =
          ref.read(themeControllerProvider).toPreferencesJson();
      final res = await api.updateProfile(
        phone: _phoneCtrl.text.trim(),
        email: isCo ? _emailCtrl.text.trim() : null,
        bio: _bioCtrl.text.trim(),
        emergencyContact: _emergencyCtrl.text.trim(),
        preferences: prefsJson,
      );
      if (!mounted) return;

      if (ref.read(themeControllerProvider).hapticsEnabled) {
        HapticFeedback.mediumImpact();
      }

      await ref
          .read(authControllerProvider.notifier)
          .updateAuthenticatedUser(res.user);

      setState(() {
        _hasUnsavedChanges = false;
        _snapshot = _snapshot != null
            ? StaffProfileSnapshot(
                user: res.user,
                emergencyContact: res.emergencyContact,
                canSelfChangePassword: _snapshot!.canSelfChangePassword,
                remainingBackupCodes: _snapshot!.remainingBackupCodes,
                mfaEnrolledAt: _snapshot!.mfaEnrolledAt,
                recentActivity: _snapshot!.recentActivity,
              )
            : null;
      });
      _showSnack(res.message);
    } catch (e) {
      _showSnack(AppErrorDetails.from(e).message, isError: true);
    } finally {
      if (mounted) {
        setState(() => _isSavingProfile = false);
      }
    }
  }

  void _handleDiscardChanges() {
    final authState = ref.read(authControllerProvider);
    final user = _snapshot?.user ??
        (authState is AuthStateAuthenticated ? authState.user : null);
    if (user == null) return;
    setState(() {
      _hydrateControllersFromUser(user, _snapshot?.emergencyContact ?? '');
    });
  }

  Future<void> _syncPreferencesToServer() async {
    if (!mounted) return;
    final isOnline = ref.read(isOnlineProvider);
    if (!isOnline) {
      setState(() {
        _themeSyncStatus = ThemeSyncStatus.error;
        _themeSyncError = 'Offline - changes kept locally until online';
      });
      return;
    }

    setState(() {
      _themeSyncStatus = ThemeSyncStatus.saving;
      _themeSyncError = null;
    });
    try {
      final api = ref.read(profileApiServiceProvider);
      final res = await api.updateProfile(
        preferences: ref.read(themeControllerProvider).toPreferencesJson(),
      );
      if (!mounted) return;
      await ref
          .read(authControllerProvider.notifier)
          .updateAuthenticatedUser(res.user);
      if (!mounted) return;
      setState(() {
        _themeSyncStatus = ThemeSyncStatus.saved;
        _themeSyncError = null;
        if (_snapshot != null) {
          _snapshot = StaffProfileSnapshot(
            user: res.user,
            emergencyContact: _snapshot!.emergencyContact,
            canSelfChangePassword: _snapshot!.canSelfChangePassword,
            remainingBackupCodes: _snapshot!.remainingBackupCodes,
            mfaEnrolledAt: _snapshot!.mfaEnrolledAt,
            recentActivity: _snapshot!.recentActivity,
          );
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _themeSyncStatus = ThemeSyncStatus.error;
        _themeSyncError = AppErrorDetails.from(e).message;
      });
    }
  }

  Future<EmailVerificationRequestResult> _handleRequestEmailVerification(
      String email) async {
    final api = ref.read(profileApiServiceProvider);
    return api.requestEmailVerification(email);
  }

  Future<String> _handleConfirmEmailVerification({
    required String email,
    required String code,
  }) async {
    final api = ref.read(profileApiServiceProvider);
    final res = await api.confirmEmailVerification(email: email, code: code);
    if (!mounted) return res.message;

    await ref
        .read(authControllerProvider.notifier)
        .updateAuthenticatedUser(res.user);
    _hydrateControllersFromUser(res.user, _emergencyCtrl.text.trim());
    await _loadProfile(forceHydrateFields: false);
    return res.message;
  }

  Future<Email2faEnableResult?> _handleEnableEmail2fa() async {
    setState(() => _isMfaBusy = true);
    try {
      final api = ref.read(profileApiServiceProvider);
      final res = await api.enableEmail2fa();
      if (!mounted) return res;
      if (ref.read(themeControllerProvider).hapticsEnabled) {
        HapticFeedback.mediumImpact();
      }
      await ref
          .read(authControllerProvider.notifier)
          .updateAuthenticatedUser(res.user);
      await _loadProfile(forceHydrateFields: false);
      _showSnack(res.message);
      return res;
    } catch (e) {
      _showSnack(AppErrorDetails.from(e).message, isError: true);
      return null;
    } finally {
      if (mounted) setState(() => _isMfaBusy = false);
    }
  }

  Future<void> _handleDisableMfa(String password) async {
    setState(() => _isMfaBusy = true);
    try {
      final api = ref.read(profileApiServiceProvider);
      final msg = await api.disableEmail2fa(password);
      if (!mounted) return;
      await _loadProfile(forceHydrateFields: false);
      _showSnack(msg);
    } catch (e) {
      _showSnack(AppErrorDetails.from(e).message, isError: true);
    } finally {
      if (mounted) setState(() => _isMfaBusy = false);
    }
  }

  Future<({bool success, String? errorMessage})> _handleChangePassword(
    String currentPassword,
    String newPassword,
  ) async {
    setState(() => _isPasswordBusy = true);
    try {
      final api = ref.read(profileApiServiceProvider);
      final res = await api.changeOwnPassword(
        currentPassword: currentPassword,
        newPassword: newPassword,
      );
      if (!mounted) return (success: true, errorMessage: null);
      final currentAuth = ref.read(authControllerProvider);
      if (currentAuth is AuthStateAuthenticated) {
        await ref.read(authControllerProvider.notifier).updateAuthenticatedUser(
              currentAuth.user,
              refreshedBearerToken: res.accessToken,
              refreshedCsrfToken: res.csrfToken,
            );
      }
      await _loadProfile(forceHydrateFields: false);
      if (ref.read(themeControllerProvider).hapticsEnabled) {
        HapticFeedback.mediumImpact();
      }
      _showSnack(res.message);
      return (success: true, errorMessage: null);
    } catch (e) {
      final msg = AppErrorDetails.from(e).message;
      _showSnack(msg, isError: true);
      return (success: false, errorMessage: msg);
    } finally {
      if (mounted) setState(() => _isPasswordBusy = false);
    }
  }

  Future<void> _handleRevokeOtherSessions() async {
    setState(() => _isSessionBusy = true);
    try {
      final api = ref.read(profileApiServiceProvider);
      final res = await api.revokeOtherSessions();
      if (!mounted) return;
      final currentAuth = ref.read(authControllerProvider);
      if (currentAuth is AuthStateAuthenticated) {
        await ref.read(authControllerProvider.notifier).updateAuthenticatedUser(
              currentAuth.user,
              refreshedBearerToken: res.accessToken,
              refreshedCsrfToken: res.csrfToken,
            );
      }
      _showSnack(res.message);
    } catch (e) {
      _showSnack(AppErrorDetails.from(e).message, isError: true);
    } finally {
      if (mounted) setState(() => _isSessionBusy = false);
    }
  }

  Future<void> _handleClearReadCache() async {
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 420),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: 'Clear Read Cache',
          icon: Icons.cleaning_services_outlined,
          body: Text(
            'Removes cached lists. Outbox items stay safe.',
            style: TextStyle(fontSize: 13, color: tokens.textSecondary),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: IcareSheetContainer.secondaryButtonStyle(
              tokens,
              isDialog: isDialog,
            ),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: IcareSheetContainer.primaryButtonStyle(
              tokens,
              isDialog: isDialog,
            ),
            child: const Text('Clear Read Cache'),
          ),
        );
      },
    );
    if (confirm != true || !mounted) return;
    try {
      await ref
          .read(offlineDatabaseServiceProvider)
          .clearSessionStorage(clearOutbox: false);
      _showSnack('Read cache cleared. Outbox preserved.');
    } catch (e) {
      _showSnack(
        'Could not clear read cache: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    }
  }

  Widget _buildDesktopSidebar(
    IcareSurfaceTokens tokens,
    bool haptics,
    bool showEmailWarningDot,
  ) {
    final activeBg = tokens.brandSoftBg;
    return Container(
      width: 224,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Text(
              'SETTINGS',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.9,
                color: tokens.textMuted,
              ),
            ),
          ),
          const SizedBox(height: 4),
          ..._SettingsSection.values.map((section) {
            final selected = _activeSection == section;
            final showDot =
                section == _SettingsSection.email && showEmailWarningDot;
            return Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Semantics(
                button: true,
                selected: selected,
                label: section.label,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    if (haptics) HapticFeedback.selectionClick();
                    setState(() => _activeSection = section);
                  },
                  child: AnimatedContainer(
                    duration: IcareMotion.resolve(context, IcareMotion.fast),
                    curve: IcareMotion.standardCurve,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 10),
                    decoration: BoxDecoration(
                      color: selected ? activeBg : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: selected
                            ? tokens.brandSoftBorder
                            : Colors.transparent,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Icon(
                          section.icon,
                          size: 18,
                          color: selected
                              ? tokens.brandPrimary
                              : tokens.textMuted,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                section.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w600,
                                  color: selected
                                      ? tokens.textPrimary
                                      : tokens.textSecondary,
                                ),
                              ),
                              Text(
                                section.subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: tokens.textMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (showDot)
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: tokens.warningDot,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }),
          if (widget.onRequestSignOut != null) ...[
            const SizedBox(height: 6),
            Divider(color: tokens.borderSubtle, height: 1),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: () => widget.onRequestSignOut?.call(),
              style: OutlinedButton.styleFrom(
                foregroundColor: tokens.dangerText,
                side: BorderSide(color: tokens.dangerBorder),
                minimumSize: const Size(0, 38),
              ),
              icon: const Icon(Icons.logout, size: 15),
              label: const Text('Sign Out'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMobileSectionBar(
    IcareSurfaceTokens tokens,
    bool haptics,
    bool showEmailWarningDot,
  ) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceHover,
        borderRadius: BorderRadius.circular(14),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: _SettingsSection.values.map((section) {
            final selected = _activeSection == section;
            final activeBg =
                tokens.isDark ? tokens.brandPrimary : tokens.brandPrimaryDark;
            final showDot =
                section == _SettingsSection.email && showEmailWarningDot;
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Semantics(
                button: true,
                selected: selected,
                label: section.label,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () {
                    if (haptics) HapticFeedback.selectionClick();
                    setState(() => _activeSection = section);
                  },
                  child: AnimatedContainer(
                    duration: IcareMotion.resolve(context, IcareMotion.fast),
                    curve: IcareMotion.standardCurve,
                    constraints: const BoxConstraints(minHeight: 40),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 13, vertical: 8),
                    decoration: BoxDecoration(
                      color: selected ? activeBg : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      boxShadow: selected
                          ? [
                              BoxShadow(
                                color: activeBg.withValues(alpha: 0.24),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ]
                          : null,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          section.icon,
                          size: 15,
                          color: selected
                              ? (tokens.isDark
                                  ? const Color(0xFF042F2E)
                                  : Colors.white)
                              : tokens.textMuted,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          section.label,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight:
                                selected ? FontWeight.w700 : FontWeight.w600,
                            color: selected
                                ? (tokens.isDark
                                    ? const Color(0xFF042F2E)
                                    : Colors.white)
                                : tokens.textSecondary,
                          ),
                        ),
                        if (showDot && !selected) ...[
                          const SizedBox(width: 5),
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: tokens.warningDot,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildUnsavedBar(IcareSurfaceTokens tokens) {
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tokens.warningBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tokens.warningBorder),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 8,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.edit_note_rounded, size: 18, color: tokens.warningText),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  'You have unsaved changes in Account & Profile.',
                  softWrap: true,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.warningText,
                  ),
                ),
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton(
                onPressed: _isSavingProfile ? null : _handleDiscardChanges,
                child: const Text('Discard'),
              ),
              const SizedBox(width: 6),
              ElevatedButton(
                onPressed:
                    _isSavingProfile ? null : _handleSavePersonalDetails,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(0, 36),
                ),
                child: Text(_isSavingProfile ? 'Saving...' : 'Save Changes'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    if (authState is! AuthStateAuthenticated) {
      return const SizedBox.shrink();
    }

    final appearance = ref.watch(themeControllerProvider);
    final isOnline = ref.watch(isOnlineProvider);
    final pendingOutbox = ref.watch(pendingOutboxCountProvider);
    final tokens = IcareSurfaceTokens.of(context);

    final user = _snapshot?.user ?? authState.user;
    final canSelfChangePw = _snapshot?.canSelfChangePassword ??
        !IcareRoleUtils.isCo(user.role);
    final showEmailWarningDot =
        canSelfChangePw && (!user.emailVerified || user.email.trim().isEmpty);

    if (_isLoading && _snapshot == null) {
      return const IcareFormSkeleton(fieldCount: 4);
    }

    final heroCard = ProfileIdentityHeroCard(
      user: user,
      isUploadingAvatar: _isUploadingAvatar,
      onPickAvatar: _handlePickAndUploadAvatar,
      onRemoveAvatar: _handleRemoveAvatar,
      isOnline: isOnline,
    );

    final accountCard = ProfilePersonalDetailsCard(
      user: user,
      canSelfManageRecoveryEmail: canSelfChangePw,
      phoneController: _phoneCtrl,
      emailController: _emailCtrl,
      emergencyController: _emergencyCtrl,
      bioController: _bioCtrl,
      formKey: _formKey,
      isSaving: _isSavingProfile,
      hasUnsavedChanges: _hasUnsavedChanges,
      onSave: _handleSavePersonalDetails,
      onOpenEmailRecovery: () {
        setState(() => _activeSection = _SettingsSection.email);
      },
    );

    final emailCard = EmailRecoveryCard(
      user: user,
      canSelfManageRecovery: canSelfChangePw,
      onRequestVerification: _handleRequestEmailVerification,
      onConfirmVerification: _handleConfirmEmailVerification,
    );

    final securityCard = SecurityMfaPasswordCard(
      mfaEnabled: user.mfaEnabled,
      mfaMethod: user.mfaMethod,
      emailVerified: user.emailVerified,
      recoveryEmail: user.email,
      mfaEnrolledAt: _snapshot?.mfaEnrolledAt,
      passwordChangedAt: user.passwordChangedAt,
      remainingBackupCodes: _snapshot?.remainingBackupCodes ?? 0,
      canSelfChangePassword: canSelfChangePw,
      isMfaBusy: _isMfaBusy,
      isPasswordBusy: _isPasswordBusy,
      isSessionBusy: _isSessionBusy,
      onGoToEmailRecovery: () {
        setState(() => _activeSection = _SettingsSection.email);
      },
      onEnableEmail2fa: _handleEnableEmail2fa,
      onDisableMfa: _handleDisableMfa,
      onChangePassword: _handleChangePassword,
      onRevokeOtherSessions: _handleRevokeOtherSessions,
    );

    final appearanceAndDeviceSection = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppearanceThemeStudioCard(
          settings: appearance,
          syncStatus: _themeSyncStatus,
          syncErrorMessage: _themeSyncError,
          onRetrySync: _syncPreferencesToServer,
          onThemeModeChanged: (m) async {
            await ref.read(themeControllerProvider.notifier).setThemeMode(m);
            await _syncPreferencesToServer();
          },
          onAccentPresetChanged: (p) async {
            await ref.read(themeControllerProvider.notifier).setAccentPreset(p);
            await _syncPreferencesToServer();
          },
          onCompactDensityChanged: (v) async {
            await ref
                .read(themeControllerProvider.notifier)
                .setCompactDensity(v);
            await _syncPreferencesToServer();
          },
          onReduceMotionChanged: (v) async {
            await ref.read(themeControllerProvider.notifier).setReduceMotion(v);
            await _syncPreferencesToServer();
          },
          onHapticsChanged: (v) async {
            await ref
                .read(themeControllerProvider.notifier)
                .setHapticsEnabled(v);
            await _syncPreferencesToServer();
          },
          onResetDefaults: () async {
            await ref.read(themeControllerProvider.notifier).resetToDefaults();
            await _syncPreferencesToServer();
            _showSnack('Theme preferences reset to default.');
          },
        ),
        const SizedBox(height: 16),
        DeviceSessionActivityCard(
          isOnline: isOnline,
          pendingOutboxCount: pendingOutbox,
          recentActivity: _snapshot?.recentActivity ?? const [],
          onOpenOutboxSync: widget.onOpenOutboxSync,
          onClearLocalCache: _handleClearReadCache,
          onSignOut: () => widget.onRequestSignOut?.call(),
        ),
      ],
    );

    Widget activeSectionWidget;
    switch (_activeSection) {
      case _SettingsSection.account:
        activeSectionWidget = accountCard;
        break;
      case _SettingsSection.email:
        activeSectionWidget = emailCard;
        break;
      case _SettingsSection.security:
        activeSectionWidget = securityCard;
        break;
      case _SettingsSection.appearance:
        activeSectionWidget = appearanceAndDeviceSection;
        break;
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final isTwoColumn = constraints.maxWidth >= 880;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_loadError != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: tokens.warningBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.warningBorder),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline,
                        size: 16, color: tokens.warningText),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Showing cached profile ($_loadError)',
                        softWrap: true,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: tokens.warningText,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _loadProfile(forceHydrateFields: false),
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ],
            if (isTwoColumn)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildDesktopSidebar(
                    tokens,
                    appearance.hapticsEnabled,
                    showEmailWarningDot,
                  ),
                  const SizedBox(width: 20),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 820),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            heroCard,
                            const SizedBox(height: 16),
                            activeSectionWidget,
                            if (_hasUnsavedChanges) _buildUnsavedBar(tokens),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              )
            else ...[
              heroCard,
              const SizedBox(height: 12),
              _buildMobileSectionBar(
                tokens,
                appearance.hapticsEnabled,
                showEmailWarningDot,
              ),
              const SizedBox(height: 12),
              activeSectionWidget,
              if (_hasUnsavedChanges) _buildUnsavedBar(tokens),
            ],
          ],
        );
      },
    );
  }
}
