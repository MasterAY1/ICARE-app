import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_sheet_container.dart';
import '../../../auth/presentation/widgets/auth_entry_components.dart';
import '../../../shared/utils/file_download_helper.dart';
import '../../data/models/profile_models.dart';

class SecurityMfaPasswordCard extends StatefulWidget {
  final bool mfaEnabled;
  final String mfaMethod;
  final bool emailVerified;
  final String recoveryEmail;
  final String? mfaEnrolledAt;
  final String? passwordChangedAt;
  final int remainingBackupCodes;
  final bool canSelfChangePassword;
  final bool isMfaBusy;
  final bool isPasswordBusy;
  final bool isSessionBusy;
  final VoidCallback onGoToEmailRecovery;
  final Future<Email2faEnableResult?> Function() onEnableEmail2fa;
  final Future<void> Function(String password) onDisableMfa;
  final Future<({bool success, String? errorMessage})> Function(
    String currentPassword,
    String newPassword,
  ) onChangePassword;
  final Future<void> Function() onRevokeOtherSessions;

  const SecurityMfaPasswordCard({
    super.key,
    required this.mfaEnabled,
    this.mfaMethod = '',
    this.emailVerified = false,
    this.recoveryEmail = '',
    this.mfaEnrolledAt,
    this.passwordChangedAt,
    this.remainingBackupCodes = 0,
    required this.canSelfChangePassword,
    required this.isMfaBusy,
    required this.isPasswordBusy,
    this.isSessionBusy = false,
    required this.onGoToEmailRecovery,
    required this.onEnableEmail2fa,
    required this.onDisableMfa,
    required this.onChangePassword,
    required this.onRevokeOtherSessions,
  });

  @override
  State<SecurityMfaPasswordCard> createState() =>
      _SecurityMfaPasswordCardState();
}

class _SecurityMfaPasswordCardState extends State<SecurityMfaPasswordCard> {
  String _formatDate(String? iso) {
    if (iso == null || iso.trim().isEmpty) return '';
    final clean = iso.trim();
    return clean.length >= 10 ? clean.substring(0, 10) : clean;
  }

  Future<void> _handleEnableEmail2fa() async {
    final result = await widget.onEnableEmail2fa();
    if (result == null || !mounted) return;
    await showIcareAdaptiveSheet<void>(
      context: context,
      barrierDismissible: false,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460),
      builder: (_, isDialog) => _BackupCodesModalDialog(
        isDialog: isDialog,
        backupCodes: result.backupCodes,
        destinationEmail: widget.recoveryEmail,
      ),
    );
  }

  Future<void> _promptDisableMfa() async {
    final ctrl = TextEditingController();
    bool obscure = true;
    final confirmedPassword = await showIcareAdaptiveSheet<String>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 420),
      builder: (dialogCtx, isDialog) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return IcareSheetContainer(
            isDialog: isDialog,
            title: 'Disable 2FA',
            icon: Icons.shield_outlined,
            iconColor: tokens.dangerDot,
            iconBg: tokens.dangerBg,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Enter your password to disable 2FA.',
                  style: TextStyle(fontSize: 13, color: tokens.textSecondary),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  obscureText: obscure,
                  decoration: InputDecoration(
                    labelText: 'Account Password',
                    prefixIcon: const Icon(Icons.lock_outline, size: 18),
                    suffixIcon: IconButton(
                      icon: Icon(
                        obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                      onPressed: () =>
                          setDialogState(() => obscure = !obscure),
                    ),
                  ),
                ),
              ],
            ),
            secondaryAction: OutlinedButton(
              onPressed: () => Navigator.of(dialogCtx).pop(null),
              style: IcareSheetContainer.secondaryButtonStyle(
                tokens,
                isDialog: isDialog,
              ),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              style: IcareSheetContainer.primaryButtonStyle(
                tokens,
                backgroundColor: tokens.dangerDot,
                isDialog: isDialog,
              ),
              onPressed: () => Navigator.of(dialogCtx).pop(ctrl.text),
              child: const Text('Disable 2FA'),
            ),
          );
        },
      ),
    );
    ctrl.dispose();

    if (confirmedPassword != null && confirmedPassword.trim().isNotEmpty) {
      await widget.onDisableMfa(confirmedPassword);
    }
  }

  Future<void> _openChangePasswordModal() async {
    await showIcareAdaptiveSheet<void>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 460),
      builder: (_, isDialog) => _ChangePasswordModalDialog(
        isDialog: isDialog,
        onSubmit: widget.onChangePassword,
      ),
    );
  }

  Future<void> _confirmRevokeOtherSessions() async {
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 420),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: 'Sign Out Other Devices',
          icon: Icons.devices_other_outlined,
          iconColor: tokens.dangerDot,
          iconBg: tokens.dangerBg,
          body: Text(
            'Ends all other active sessions. This device stays signed in.',
            style: TextStyle(fontSize: 13, color: tokens.textSecondary, height: 1.4),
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
            style: IcareSheetContainer.primaryButtonStyle(
              tokens,
              backgroundColor: tokens.dangerDot,
              isDialog: isDialog,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Sign Out Others'),
          ),
        );
      },
    );
    if (confirm == true) {
      await widget.onRevokeOtherSessions();
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final pwRotated = _formatDate(widget.passwordChangedAt);
    final mfaDate = _formatDate(widget.mfaEnrolledAt);
    final isTotp = widget.mfaMethod.trim().toLowerCase() == 'totp';

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 520;

        return IcareCard(
          padding: EdgeInsets.all(isCompact ? 14 : 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: tokens.brandSoftBg,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: tokens.brandSoftBorder),
                    ),
                    child: Icon(
                      Icons.verified_user_outlined,
                      size: 17,
                      color: tokens.brandSoftText,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Security & Sign-In',
                      softWrap: true,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // 1. Account Password Row / Supervisor Banner
              if (!widget.canSelfChangePassword)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: tokens.infoBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tokens.infoBorder),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.admin_panel_settings_outlined,
                          size: 18, color: tokens.infoText),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Supervisor-Managed Password Policy',
                              softWrap: true,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: tokens.infoText,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Passwords are reset by your Branch or Area Manager.',
                              softWrap: true,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: tokens.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Account Password',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            pwRotated.isNotEmpty
                                ? 'Last updated $pwRotated (min 8 characters).'
                                : 'Rotate your password anytime. Other devices sign out automatically.',
                            softWrap: true,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: tokens.textMuted,
                            ),
                          ),
                        ],
                      ),
                      ElevatedButton.icon(
                        onPressed: widget.isPasswordBusy
                            ? null
                            : _openChangePasswordModal,
                        style: ElevatedButton.styleFrom(
                          minimumSize: const Size(0, 40),
                        ),
                        icon: const Icon(Icons.key_outlined, size: 16),
                        label: const Text('Change Password'),
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 12),

              // 2. Two-Factor Authentication (Email OTP)
              if (!widget.canSelfChangePassword)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.shield_outlined,
                          size: 18, color: tokens.textMuted),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Credit Officer sign-in security is managed by your branch supervisor.',
                          softWrap: true,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: widget.mfaEnabled
                        ? tokens.successBg
                        : tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: widget.mfaEnabled
                          ? tokens.successBorder
                          : tokens.borderSubtle,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 200),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  widget.mfaEnabled
                                      ? Icons.mark_email_read_outlined
                                      : Icons.shield_outlined,
                                  size: 20,
                                  color: widget.mfaEnabled
                                      ? tokens.successText
                                      : tokens.textMuted,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        widget.mfaEnabled
                                            ? (isTotp
                                                ? 'Two-Factor Authentication: Enabled (Authenticator)'
                                                : 'Email Two-Factor Authentication: Enabled')
                                            : 'Email Two-Factor Authentication: Not Enrolled',
                                        softWrap: true,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: widget.mfaEnabled
                                              ? tokens.successText
                                              : tokens.textPrimary,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        widget.mfaEnabled
                                            ? '${widget.remainingBackupCodes} recovery backup codes remaining${mfaDate.isNotEmpty ? ' · Enrolled $mfaDate' : ''}'
                                            : (widget.emailVerified
                                                ? 'Receive a 6-digit login code at ${widget.recoveryEmail}.'
                                                : 'Verify your recovery email first to turn on Email 2FA.'),
                                        softWrap: true,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: widget.mfaEnabled
                                              ? tokens.successText
                                                  .withValues(alpha: 0.9)
                                              : tokens.textMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (widget.mfaEnabled)
                            OutlinedButton(
                              onPressed:
                                  widget.isMfaBusy ? null : _promptDisableMfa,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: tokens.dangerText,
                                side: BorderSide(color: tokens.dangerBorder),
                                minimumSize: const Size(0, 40),
                              ),
                              child: const Text('Disable 2FA'),
                            )
                          else if (widget.emailVerified)
                            ElevatedButton.icon(
                              onPressed: widget.isMfaBusy
                                  ? null
                                  : _handleEnableEmail2fa,
                              style: ElevatedButton.styleFrom(
                                minimumSize: const Size(0, 40),
                              ),
                              icon: const Icon(Icons.verified_user_outlined,
                                  size: 16),
                              label: Text(widget.isMfaBusy
                                  ? 'Enabling...'
                                  : 'Enable Email 2FA'),
                            )
                          else
                            OutlinedButton.icon(
                              onPressed: widget.onGoToEmailRecovery,
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 40),
                              ),
                              icon: const Icon(
                                  Icons.mark_email_unread_outlined,
                                  size: 16),
                              label: const Text('Verify Email First'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),

              const SizedBox(height: 12),

              // 3. Active Session Controls
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Active Devices & Sessions',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Revoke access on any unattended desktop or mobile device.',
                          softWrap: true,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.textMuted,
                          ),
                        ),
                      ],
                    ),
                    OutlinedButton.icon(
                      onPressed: widget.isSessionBusy
                          ? null
                          : _confirmRevokeOtherSessions,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: tokens.dangerText,
                        side: BorderSide(color: tokens.dangerBorder),
                        minimumSize: const Size(0, 40),
                      ),
                      icon: const Icon(Icons.devices_fold_outlined, size: 16),
                      label: Text(widget.isSessionBusy
                          ? 'Revoking...'
                          : 'Sign Out All Other Devices'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ChangePasswordModalDialog extends StatefulWidget {
  final bool isDialog;
  final Future<({bool success, String? errorMessage})> Function(
    String currentPassword,
    String newPassword,
  ) onSubmit;

  const _ChangePasswordModalDialog({
    required this.isDialog,
    required this.onSubmit,
  });

  @override
  State<_ChangePasswordModalDialog> createState() =>
      _ChangePasswordModalDialogState();
}

class _ChangePasswordModalDialogState
    extends State<_ChangePasswordModalDialog> {
  final _curCtrl = TextEditingController();
  final _newCtrl = TextEditingController();
  final _confCtrl = TextEditingController();

  bool _obscureCur = true;
  bool _obscureNew = true;
  bool _obscureConf = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _curCtrl.dispose();
    _newCtrl.dispose();
    _confCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final cur = _curCtrl.text;
    final nw = _newCtrl.text.trim();
    final conf = _confCtrl.text.trim();

    if (cur.isEmpty) {
      setState(() => _error = 'Enter your current password.');
      return;
    }
    if (nw.length < 8) {
      setState(() => _error = 'New password must be at least 8 characters long.');
      return;
    }
    if (nw == cur.trim()) {
      setState(() => _error = 'New password must differ from current password.');
      return;
    }
    if (nw != conf) {
      setState(() => _error = 'New password and confirmation do not match.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    final res = await widget.onSubmit(cur, nw);
    if (!mounted) return;
    if (res.success) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _busy = false;
        _error = res.errorMessage ?? 'Unable to update password.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareSheetContainer(
      isDialog: widget.isDialog,
      title: 'Change Password',
      icon: Icons.vpn_key_outlined,
      onClose: _busy ? null : () => Navigator.of(context).pop(),
      showCloseButton: !_busy,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _curCtrl,
            enabled: !_busy,
            obscureText: _obscureCur,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Current Password',
              prefixIcon: const Icon(Icons.lock_outline, size: 18),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureCur
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _obscureCur = !_obscureCur),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _newCtrl,
            enabled: !_busy,
            obscureText: _obscureNew,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'New Password',
              prefixIcon: const Icon(Icons.vpn_key_outlined, size: 18),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureNew
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _obscureNew = !_obscureNew),
              ),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _confCtrl,
            enabled: !_busy,
            obscureText: _obscureConf,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Confirm New Password',
              prefixIcon: const Icon(Icons.verified_outlined, size: 18),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscureConf
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _obscureConf = !_obscureConf),
              ),
            ),
          ),
          const SizedBox(height: 12),
          PasswordRequirementsChecklist(
            currentPassword: _curCtrl.text,
            newPassword: _newCtrl.text,
            confirmPassword: _confCtrl.text,
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: tokens.dangerBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.dangerBorder),
              ),
              child: Text(
                _error!,
                softWrap: true,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: tokens.dangerText,
                ),
              ),
            ),
          ],
        ],
      ),
      secondaryAction: OutlinedButton(
        onPressed: _busy ? null : () => Navigator.of(context).pop(),
        style: IcareSheetContainer.secondaryButtonStyle(
          tokens,
          isDialog: widget.isDialog,
        ),
        child: const Text('Cancel'),
      ),
      primaryAction: ElevatedButton(
        onPressed: _busy ? null : _submit,
        style: IcareSheetContainer.primaryButtonStyle(
          tokens,
          isDialog: widget.isDialog,
        ),
        child: Text(_busy ? 'Updating...' : 'Update Password'),
      ),
    );
  }
}

class _BackupCodesModalDialog extends StatelessWidget {
  final bool isDialog;
  final List<String> backupCodes;
  final String destinationEmail;

  const _BackupCodesModalDialog({
    required this.isDialog,
    required this.backupCodes,
    required this.destinationEmail,
  });

  Future<void> _copyCodes(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: backupCodes.join('\n')));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Recovery backup codes copied.')),
    );
  }

  Future<void> _downloadCodes(BuildContext context) async {
    final text = StringBuffer()
      ..writeln('ICARE CORE BANKING - EMAIL 2FA RECOVERY BACKUP CODES')
      ..writeln('Save these single-use recovery codes securely.')
      ..writeln('------------------------------------------------------------')
      ..writeAll(
        backupCodes.asMap().entries.map((e) => '${e.key + 1}. ${e.value}'),
        '\n',
      );
    final saved = await downloadBlobFile(
      utf8.encode(text.toString()),
      'icare_email_2fa_backup_codes.txt',
      'text/plain',
    );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(saved != null
            ? 'Backup codes saved ($saved).'
            : 'Unable to save file on this device; use Copy All instead.'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareSheetContainer(
      isDialog: isDialog,
      title: '2FA Backup Codes',
      metaLabel: destinationEmail.isNotEmpty ? destinationEmail : null,
      icon: Icons.key_rounded,
      showCloseButton: false,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Save these single-use codes in a safe place.',
            softWrap: true,
            style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.surfaceSubtle,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: backupCodes.map((code) {
                return Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: tokens.surface,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Text(
                    code,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: tokens.textPrimary,
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: () => _copyCodes(context),
                icon: const Icon(Icons.copy_all_outlined, size: 15),
                label: const Text('Copy All'),
              ),
              TextButton.icon(
                onPressed: () => _downloadCodes(context),
                icon: const Icon(Icons.download_outlined, size: 15),
                label: const Text('Save .txt'),
              ),
            ],
          ),
        ],
      ),
      primaryAction: ElevatedButton(
        onPressed: () => Navigator.of(context).pop(),
        style: IcareSheetContainer.primaryButtonStyle(
          tokens,
          isDialog: isDialog,
        ),
        child: const Text('I Have Saved These Codes'),
      ),
    );
  }
}
