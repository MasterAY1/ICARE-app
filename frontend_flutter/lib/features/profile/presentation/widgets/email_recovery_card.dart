import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/auth/auth_state.dart';
import '../../../../core/errors/app_error_formatter.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_sheet_container.dart';
import '../../data/models/profile_models.dart';

class EmailRecoveryCard extends StatelessWidget {
  final AuthUser user;
  final bool canSelfManageRecovery;
  final Future<EmailVerificationRequestResult> Function(String email)
      onRequestVerification;
  final Future<String> Function({
    required String email,
    required String code,
  }) onConfirmVerification;

  const EmailRecoveryCard({
    super.key,
    required this.user,
    required this.canSelfManageRecovery,
    required this.onRequestVerification,
    required this.onConfirmVerification,
  });

  String _formatDate(String? iso) {
    if (iso == null || iso.trim().isEmpty) return '';
    final clean = iso.trim();
    return clean.length >= 10 ? clean.substring(0, 10) : clean;
  }

  Future<void> _openVerificationModal(BuildContext context) async {
    final resultMsg = await showIcareAdaptiveSheet<String>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 440),
      builder: (_, isDialog) => _EmailOtpVerificationDialog(
        isDialog: isDialog,
        initialEmail: user.email,
        onRequestVerification: onRequestVerification,
        onConfirmVerification: onConfirmVerification,
      ),
    );
    if (resultMsg != null && resultMsg.isNotEmpty && context.mounted) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(resultMsg)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final hasEmail = user.email.trim().isNotEmpty;
    final verified = hasEmail && user.emailVerified;
    final verifiedDate = _formatDate(user.emailVerifiedAt);

    final String statusLabel = !canSelfManageRecovery
        ? 'Supervisor-Managed'
        : verified
            ? 'Verified'
            : hasEmail
                ? 'Pending Verification'
                : 'Not Set';

    final Color badgeBg = !canSelfManageRecovery
        ? tokens.infoBg
        : verified
            ? tokens.successBg
            : hasEmail
                ? tokens.warningBg
                : tokens.surfaceSubtle;

    final Color badgeBorder = !canSelfManageRecovery
        ? tokens.infoBorder
        : verified
            ? tokens.successBorder
            : hasEmail
                ? tokens.warningBorder
                : tokens.borderSubtle;

    final Color badgeText = !canSelfManageRecovery
        ? tokens.infoText
        : verified
            ? tokens.successText
            : hasEmail
                ? tokens.warningText
                : tokens.textMuted;

    final isMobile = IcareSpacing.isMobile(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = isMobile || constraints.maxWidth < 520;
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
                      Icons.mark_email_read_outlined,
                      size: 17,
                      color: tokens.brandSoftText,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isMobile ? 'Email Recovery' : 'Email & Account Recovery',
                      softWrap: true,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: badgeBg,
                      borderRadius: BorderRadius.circular(999),
                      border: isMobile ? null : Border.all(color: badgeBorder),
                    ),
                    child: Text(
                      statusLabel,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: badgeText,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (!canSelfManageRecovery) ...[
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
                              isMobile
                                  ? 'Supervisor-Managed Recovery'
                                  : 'Supervisor-Managed Recovery Policy',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: tokens.infoText,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              isMobile
                                  ? 'Managed by your BM or Area Manager.'
                                  : 'Credit Officer sign-in recovery is managed directly by your Branch Manager or Area Manager. You can still update a contact email in Account & Profile.',
                              softWrap: true,
                              style: TextStyle(
                                fontSize: 12,
                                color: tokens.textSecondary,
                                height: 1.4,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                _EmailSummaryRow(
                  email: hasEmail ? user.email : 'No contact email added',
                  subtitle: 'Contact email only',
                ),
              ] else ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 200),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Recovery & Verification Email',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: tokens.textMuted,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              hasEmail
                                  ? user.email
                                  : 'No recovery email linked',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: hasEmail
                                    ? tokens.textPrimary
                                    : tokens.textMuted,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              verified
                                  ? (verifiedDate.isNotEmpty
                                      ? (isMobile
                                          ? 'Verified $verifiedDate · Resets & 2FA active'
                                          : 'Confirmed on $verifiedDate for OTP sign-in and password resets.')
                                      : (isMobile
                                          ? 'Verified · Resets & 2FA active'
                                          : 'Confirmed for two-factor verification and password recovery.'))
                                  : (isMobile
                                      ? 'Verify with a 6-digit code.'
                                      : 'Confirm your email address with a 6-digit code to enable password recovery and Email 2FA.'),
                              softWrap: true,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: tokens.textMuted,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ),
                      ),
                      ElevatedButton.icon(
                        onPressed: () => _openVerificationModal(context),
                        style: ElevatedButton.styleFrom(
                          minimumSize: Size(isMobile ? double.infinity : 0, isMobile ? 44 : 40),
                        ),
                        icon: Icon(
                          verified
                              ? Icons.edit_outlined
                              : Icons.verified_outlined,
                          size: 16,
                        ),
                        label: Text(
                          verified
                              ? (isMobile ? 'Change Email' : 'Change & Verify Email')
                              : (isMobile ? 'Verify Email' : 'Verify Email Address'),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!isMobile) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: verified ? tokens.successBg : tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: verified
                            ? tokens.successBorder
                            : tokens.borderSubtle,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          verified
                              ? Icons.lock_reset_rounded
                              : Icons.info_outline_rounded,
                          size: 17,
                          color: verified
                              ? tokens.successText
                              : tokens.textMuted,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            verified
                                ? 'Self-service password recovery via Forgot Password and optional Email Two-Factor Authentication are unlocked for this account.'
                                : 'Once confirmed, this address receives single-use 6-digit verification codes and security alerts.',
                            softWrap: true,
                            style: TextStyle(
                              fontSize: 12,
                              color: verified
                                  ? tokens.successText
                                  : tokens.textSecondary,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ],
          ),
        );
      },
    );
  }
}

class _EmailSummaryRow extends StatelessWidget {
  final String email;
  final String subtitle;

  const _EmailSummaryRow({required this.email, required this.subtitle});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        children: [
          Icon(Icons.mail_outline_rounded, size: 18, color: tokens.textMuted),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  email,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: tokens.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EmailOtpVerificationDialog extends StatefulWidget {
  final bool isDialog;
  final String initialEmail;
  final Future<EmailVerificationRequestResult> Function(String email)
      onRequestVerification;
  final Future<String> Function({
    required String email,
    required String code,
  }) onConfirmVerification;

  const _EmailOtpVerificationDialog({
    required this.isDialog,
    required this.initialEmail,
    required this.onRequestVerification,
    required this.onConfirmVerification,
  });

  @override
  State<_EmailOtpVerificationDialog> createState() =>
      _EmailOtpVerificationDialogState();
}

class _EmailOtpVerificationDialogState
    extends State<_EmailOtpVerificationDialog> {
  late final TextEditingController _emailCtrl;
  final TextEditingController _codeCtrl = TextEditingController();

  int _step = 0;
  bool _busy = false;
  String? _error;
  String? _maskedEmail;
  int _cooldownSeconds = 0;
  Timer? _cooldownTimer;

  @override
  void initState() {
    super.initState();
    _emailCtrl = TextEditingController(text: widget.initialEmail);
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _emailCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  void _startCooldown([int seconds = 60]) {
    _cooldownTimer?.cancel();
    if (!mounted || seconds <= 0) {
      setState(() => _cooldownSeconds = 0);
      return;
    }
    setState(() => _cooldownSeconds = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownSeconds <= 1) {
        timer.cancel();
        setState(() => _cooldownSeconds = 0);
      } else {
        setState(() => _cooldownSeconds -= 1);
      }
    });
  }

  Future<void> _sendCode() async {
    final cleanEmail = _emailCtrl.text.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(cleanEmail)) {
      setState(() => _error = 'Enter a valid email address.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await widget.onRequestVerification(cleanEmail);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _maskedEmail =
            res.maskedEmail.isNotEmpty ? res.maskedEmail : cleanEmail;
        _step = 1;
      });
      _startCooldown(res.cooldownSeconds > 0 ? res.cooldownSeconds : 60);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = AppErrorDetails.from(e).message;
      });
    }
  }

  Future<void> _confirmCode() async {
    final cleanEmail = _emailCtrl.text.trim();
    final cleanCode = _codeCtrl.text.trim();
    if (cleanCode.length < 6) {
      setState(() => _error = 'Enter the 6-digit verification code.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final msg = await widget.onConfirmVerification(
        email: cleanEmail,
        code: cleanCode,
      );
      if (!mounted) return;
      Navigator.of(context).pop(msg);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = AppErrorDetails.from(e).message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return IcareSheetContainer(
      isDialog: widget.isDialog,
      title: _step == 0 ? 'Verify Email' : 'Enter 6-Digit Code',
      metaLabel: _step == 1 ? (_maskedEmail ?? _emailCtrl.text.trim()) : null,
      icon: _step == 0 ? Icons.mail_outline_rounded : Icons.pin_outlined,
      onClose: _busy ? null : () => Navigator.of(context).pop(null),
      showCloseButton: !_busy,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _step == 0
                ? 'We will send a 6-digit code to this email.'
                : 'Code sent to ${_maskedEmail ?? _emailCtrl.text.trim()}.',
            softWrap: true,
            style: TextStyle(fontSize: 12.5, color: tokens.textSecondary),
          ),
          const SizedBox(height: 14),
          if (_step == 0)
            TextField(
              controller: _emailCtrl,
              enabled: !_busy,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                labelText: 'Email Address',
                hintText: 'name@gmail.com',
                prefixIcon: Icon(Icons.mail_outline_rounded, size: 18),
              ),
            )
          else ...[
            TextField(
              controller: _codeCtrl,
              enabled: !_busy,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(
                labelText: '6-Digit Verification Code',
                hintText: '123456',
                counterText: '',
                prefixIcon: Icon(Icons.pin_outlined, size: 18),
              ),
            ),
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              children: [
                TextButton(
                  onPressed: _busy
                      ? null
                      : () {
                          setState(() {
                            _step = 0;
                            _error = null;
                          });
                        },
                  child: const Text('Change Email'),
                ),
                TextButton(
                  onPressed:
                      (_busy || _cooldownSeconds > 0) ? null : _sendCode,
                  child: Text(
                    _cooldownSeconds > 0
                        ? 'Resend (${_cooldownSeconds}s)'
                        : 'Resend Code',
                  ),
                ),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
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
        onPressed: _busy ? null : () => Navigator.of(context).pop(null),
        style: IcareSheetContainer.secondaryButtonStyle(
          tokens,
          isDialog: widget.isDialog,
        ),
        child: const Text('Cancel'),
      ),
      primaryAction: ElevatedButton(
        onPressed: _busy ? null : (_step == 0 ? _sendCode : _confirmCode),
        style: IcareSheetContainer.primaryButtonStyle(
          tokens,
          isDialog: widget.isDialog,
        ),
        child: Text(
          _busy
              ? 'Please Wait...'
              : (_step == 0 ? 'Send Code' : 'Confirm'),
        ),
      ),
    );
  }
}
