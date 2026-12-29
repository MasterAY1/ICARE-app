import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/auth/auth_controller.dart';
import '../../../../core/auth/auth_state.dart';
import '../../../../core/auth/role_utils.dart';
import '../../../../core/errors/app_error_formatter.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';
import '../../../../core/theme/icare_spacing.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_card.dart';
import '../../../../core/widgets/icare_section_header.dart';
import '../../../../core/widgets/icare_sheet_container.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../data/datasources/user_management_api_service.dart';
import '../providers/user_management_providers.dart';
import 'um_shared_widgets.dart';

class UmCreateUserTab extends ConsumerStatefulWidget {
  final bool isAdmin;
  final bool isHr;
  final bool isBm;
  final bool isAm;
  final String callerBranchName;
  final UmFlashCallback onFlash;

  const UmCreateUserTab({
    super.key,
    required this.isAdmin,
    this.isHr = false,
    required this.isBm,
    required this.isAm,
    required this.callerBranchName,
    required this.onFlash,
  });

  @override
  ConsumerState<UmCreateUserTab> createState() => _UmCreateUserTabState();
}

class _UmCreateUserTabState extends ConsumerState<UmCreateUserTab> {
  final _formKey = GlobalKey<FormState>();
  final _usernameCtrl = TextEditingController();
  final _fullNameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();

  String _role = 'Credit Officer';
  String _branch = '';
  String? _headOfficeUnitId;
  bool _obscurePassword = true;
  bool _submitting = false;

  String? _defaultHoUnitIdForRole(String role, List<dynamic> units) {
    final targetCode = IcareRoleUtils.defaultHeadOfficeUnitCode(role);
    for (final u in units) {
      if (u.code == targetCode) return u.unitId as String;
    }
    return units.isNotEmpty ? units.first.unitId as String : null;
  }

  @override
  void dispose() {
    _usernameCtrl.dispose();
    _fullNameCtrl.dispose();
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final asyncUsers = ref.watch(userDirectoryProvider);

    return asyncUsers.when(
      loading: () => const IcareFormSkeleton(fieldCount: 5),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(userDirectoryProvider),
      ),
      data: (data) {
        final authState = ref.watch(authControllerProvider);
        final callerRole = authState is AuthStateAuthenticated ? authState.user.role : '';
        final callerIsSuper = IcareRoleUtils.isSuperAdmin(callerRole);

        final List<String> roleOptions;
        if (widget.isBm) {
          roleOptions = const ['Credit Officer'];
        } else if (widget.isAm) {
          roleOptions = const ['Credit Officer', 'Branch Manager'];
        } else if (widget.isHr) {
          roleOptions = const [
            'Credit Officer',
            'Branch Manager',
            'Area Manager',
            'Account Manager',
            'Procurement Officer',
            'HR',
          ];
        } else {
          roleOptions = [
            'Credit Officer',
            'Branch Manager',
            'Area Manager',
            'Account Manager',
            'Procurement Officer',
            'HR',
            'Auditor',
            'Director',
            'Admin',
            if (callerIsSuper) 'Super Admin',
          ];
        }

        if (!roleOptions.contains(_role)) {
          _role = roleOptions.first;
        }

        final requiresBranch = IcareRoleUtils.requiresOperationalBranch(_role);
        final dynamicBranches = <String>{
          ...data.availableBranches
              .map((b) => b.name.trim())
              .where((b) => b.isNotEmpty && b.toLowerCase() != 'head office'),
          if (widget.callerBranchName.trim().isNotEmpty &&
              !widget.isAdmin &&
              !widget.isHr &&
              widget.callerBranchName.trim().toLowerCase() != 'head office')
            widget.callerBranchName.trim(),
        }.toList()
          ..sort();

        final List<String> branchOptions;
        if (widget.isBm) {
          branchOptions = [
            widget.callerBranchName.trim().isNotEmpty
                ? widget.callerBranchName.trim()
                : (dynamicBranches.isNotEmpty ? dynamicBranches.first : ''),
          ].where((b) => b.isNotEmpty).toList();
        } else {
          branchOptions = dynamicBranches;
        }

        if (branchOptions.isNotEmpty && !branchOptions.contains(_branch)) {
          _branch = branchOptions.first;
        }

        final hoUnits = data.availableHeadOfficeUnits;
        if (!requiresBranch) {
          final validUnit = hoUnits.any((u) => u.unitId == _headOfficeUnitId);
          if (!validUnit) {
            _headOfficeUnitId = _defaultHoUnitIdForRole(_role, hoUnits);
          }
        }

        final infoMsg = widget.isBm
            ? 'Register a new Credit Officer for ${widget.callerBranchName.isNotEmpty ? widget.callerBranchName : 'your branch'}.'
            : (widget.isAm
                ? 'Provision a Branch Manager or Credit Officer inside your supervised branches.'
                : 'Select the account role to assign either an operational branch or a Head Office controlling unit.');

        final canSubmit = !_submitting && (!requiresBranch || branchOptions.isNotEmpty);

        final isMobile = IcareSpacing.isMobile(context);

        return IcareCard(
          padding: EdgeInsets.all(isMobile ? 14 : 20),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IcareSectionHeader(
                  title: 'Provision New Staff Account',
                  subtitle: isMobile
                      ? null
                      : 'Creates an operational login profile scoped to role and branch governance.',
                ),
                if (!isMobile) ...[
                  const SizedBox(height: 12),
                  buildUmInfoCard(context, infoMsg),
                ],
                SizedBox(height: isMobile ? 14 : 18),
                TextFormField(
                  controller: _usernameCtrl,
                  decoration: umInputDecoration(
                    context,
                    label: 'Username',
                    hint: 'e.g. CO5 or BM_Ogijo',
                  ),
                  validator: (val) =>
                      (val == null || val.trim().length < 2)
                          ? 'Username must be at least 2 characters'
                          : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _fullNameCtrl,
                  decoration: umInputDecoration(
                    context,
                    label: 'Full Name',
                    hint: 'e.g. Mrs. Funmilayo Adeleke',
                  ),
                  validator: (val) =>
                      (val == null || val.trim().length < 2)
                          ? 'Full Name is required'
                          : null,
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  value: _role,
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: umInputDecoration(context, label: 'Assigned Role'),
                  items: roleOptions
                      .map((r) => DropdownMenuItem(value: r, child: Text(r)))
                      .toList(),
                  onChanged: widget.isBm
                      ? null
                      : (val) => setState(() {
                            _role = val ?? roleOptions.first;
                            if (!IcareRoleUtils.requiresOperationalBranch(_role)) {
                              _headOfficeUnitId = _defaultHoUnitIdForRole(_role, hoUnits);
                            }
                          }),
                ),
                const SizedBox(height: 14),
                if (requiresBranch) ...[
                  if (branchOptions.isEmpty)
                    buildUmInfoCard(
                      context,
                      'No active operational branches returned for your scope. Confirm branch assignment before creating users.',
                    )
                  else
                    DropdownButtonFormField<String>(
                      value: _branch,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration:
                          umInputDecoration(context, label: 'Assigned Operational Branch'),
                      items: branchOptions
                          .map((b) => DropdownMenuItem(value: b, child: Text(b)))
                          .toList(),
                      onChanged: widget.isBm
                          ? null
                          : (val) => setState(
                                () => _branch = val ?? branchOptions.first,
                              ),
                    ),
                ] else ...[
                  if (hoUnits.isNotEmpty)
                    DropdownButtonFormField<String>(
                      value: hoUnits.any((u) => u.unitId == _headOfficeUnitId)
                          ? _headOfficeUnitId
                          : hoUnits.first.unitId,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration:
                          umInputDecoration(context, label: 'Head Office Controlling Unit'),
                      items: hoUnits
                          .map((u) => DropdownMenuItem(
                                value: u.unitId,
                                child: Text('${u.name} (${u.code})'),
                              ))
                          .toList(),
                      onChanged: (val) => setState(() => _headOfficeUnitId = val),
                    )
                  else
                    buildUmInfoCard(
                      context,
                      'Assigned to Head Office (${IcareRoleUtils.defaultHeadOfficeUnitCode(_role)}).',
                    ),
                  if (!isMobile && IcareRoleUtils.isAreaRole(_role)) ...[
                    const SizedBox(height: 8),
                    buildUmInfoCard(
                      context,
                      'Area Managers operate from Regional Supervision at Head Office. Assign supervised operational branches in the AM Assignments tab after creating the account.',
                    ),
                  ],
                ],
                const SizedBox(height: 14),
                TextFormField(
                  controller: _emailCtrl,
                  keyboardType: TextInputType.emailAddress,
                  decoration: umInputDecoration(
                    context,
                    label: 'Work Email (Optional)',
                    hint: 'staff.name@gmail.com',
                  ),
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _passwordCtrl,
                  obscureText: _obscurePassword,
                  decoration: umInputDecoration(
                    context,
                    label: 'Initial Temporary Password',
                    hint: 'Minimum 8 characters',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscurePassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                      onPressed: () =>
                          setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                  validator: (val) => (val == null || val.trim().length < 8)
                      ? 'Password must be at least 8 characters'
                      : null,
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: canSubmit ? _submit : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimaryDark,
                      foregroundColor: Colors.white,
                      minimumSize: isMobile ? const Size.fromHeight(46) : null,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    icon: _submitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.person_add_alt_1, size: 18),
                    label: Text(
                      _submitting ? 'Creating Account...' : 'Create User Account',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _submitting = true);
    try {
      final requiresBranch = IcareRoleUtils.requiresOperationalBranch(_role);
      final res =
          await ref.read(userManagementApiServiceProvider).createUser(
                username: _usernameCtrl.text.trim(),
                fullName: _fullNameCtrl.text.trim(),
                password: _passwordCtrl.text,
                role: _role,
                branchName: requiresBranch && _branch.isNotEmpty ? _branch : null,
                headOfficeUnitId: !requiresBranch ? _headOfficeUnitId : null,
                email: _emailCtrl.text.trim(),
              );
      _usernameCtrl.clear();
      _fullNameCtrl.clear();
      _emailCtrl.clear();
      _passwordCtrl.clear();
      invalidateAllUserManagementProviders(ref);
      widget.onFlash(res.message, isError: false);
    } catch (e) {
      widget.onFlash(
        'Failed to create user: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

class UmPasswordResetTab extends ConsumerStatefulWidget {
  final bool isHr;
  final bool isBm;
  final bool isAm;
  final UmFlashCallback onFlash;

  const UmPasswordResetTab({
    super.key,
    this.isHr = false,
    required this.isBm,
    required this.isAm,
    required this.onFlash,
  });

  @override
  ConsumerState<UmPasswordResetTab> createState() => _UmPasswordResetTabState();
}

class _UmPasswordResetTabState extends ConsumerState<UmPasswordResetTab> {
  final _pwCtrl = TextEditingController();
  String? _selectedUsername;
  bool _obscure = true;
  bool _submitting = false;
  bool _superAdminOverride = false;

  @override
  void dispose() {
    _pwCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final asyncUsers = ref.watch(userDirectoryProvider);
    final authState = ref.watch(authControllerProvider);
    final currentUid =
        authState is AuthStateAuthenticated ? authState.user.id : null;
    final callerRole =
        authState is AuthStateAuthenticated ? authState.user.role : '';
    final callerIsSuper = IcareRoleUtils.isSuperAdmin(callerRole);

    return asyncUsers.when(
      loading: () => const IcareFormSkeleton(fieldCount: 3),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(userDirectoryProvider),
      ),
      data: (data) {
        final scoped = filterScopedUsers(
          data.users,
          isBm: widget.isBm,
          isAm: widget.isAm,
          currentUserId: currentUid,
        ).where((u) {
          final isTargetSuper = IcareRoleUtils.isSuperAdmin(u.role);
          if (isTargetSuper && !callerIsSuper) return false;
          if (widget.isHr) {
            final rk = IcareRoleUtils.normalizeKey(u.role);
            if (isTargetSuper ||
                rk == 'admin' ||
                rk == 'director' ||
                rk == 'auditor') {
              return false;
            }
          }
          return true;
        }).toList();

        if (scoped.isEmpty) {
          return buildUmInfoCard(
            context,
            'No eligible accounts available for password reset in your scope.',
          );
        }

        if (_selectedUsername == null ||
            !scoped.any((u) => u.username == _selectedUsername)) {
          _selectedUsername = scoped.first.username;
        }
        final target = scoped.firstWhere((u) => u.username == _selectedUsername);
        final targetIsCo = IcareRoleUtils.isCo(target.role);
        final extra = target.extraFields ?? const <String, dynamic>{};
        final targetEmail = (extra['email']?.toString() ?? '').trim();
        final hasVerifiedEmail =
            targetEmail.isNotEmpty && extra['email_verified'] == true;
        final useOtpWorkflow = !targetIsCo && hasVerifiedEmail;

        final isMobile = IcareSpacing.isMobile(context);

        return IcareCard(
          padding: EdgeInsets.all(isMobile ? 14 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IcareSectionHeader(
                title: 'Administrative Password Reset',
                subtitle: isMobile
                    ? null
                    : 'Send a verified email recovery code or issue temporary supervisor credentials for Credit Officers.',
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: _selectedUsername,
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                decoration:
                    umInputDecoration(context, label: 'Select Staff Account'),
                items: scoped
                    .map(
                      (u) => DropdownMenuItem(
                        value: u.username,
                        child: Text(
                          '${u.username} — ${u.fullName} (${IcareRoleUtils.displayLabel(u.role)})',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (val) => setState(() {
                  _selectedUsername = val;
                  _superAdminOverride = false;
                }),
              ),
              const SizedBox(height: 14),
              if (useOtpWorkflow) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: tokens.successBg,
                    borderRadius: isMobile
                        ? IcareSpacing.roundedInputMobile
                        : BorderRadius.circular(10),
                    border: isMobile
                        ? null
                        : Border.all(color: tokens.successBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Verified Email Reset Enabled',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: tokens.successText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        isMobile
                            ? 'Code will be sent to $targetEmail.'
                            : 'A 6-digit password reset code will be delivered to $targetEmail. Blind temporary password resets are blocked for verified staff accounts.',
                        style: TextStyle(
                          fontSize: 12,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed:
                        _submitting ? null : () => _submitOtpReset(target),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimaryDark,
                      foregroundColor: Colors.white,
                      minimumSize: isMobile ? const Size.fromHeight(46) : null,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    icon: const Icon(Icons.mark_email_read_outlined, size: 18),
                    label: Text(
                      _submitting
                          ? 'Sending Code...'
                          : (isMobile
                              ? 'Send Reset Code'
                              : 'Send Reset Code to Verified Email'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                if (callerIsSuper) ...[
                  const SizedBox(height: 14),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    value: _superAdminOverride,
                    onChanged: (v) => setState(() => _superAdminOverride = v),
                    title: const Text(
                      'Emergency Temporary Password Override',
                      style:
                          TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    subtitle: isMobile
                        ? null
                        : const Text(
                            'Use only when staff cannot access their verified inbox.',
                            style: TextStyle(fontSize: 11.5),
                          ),
                  ),
                ],
              ],
              if (!useOtpWorkflow || (callerIsSuper && _superAdminOverride)) ...[
                if (!isMobile && !targetIsCo && !hasVerifiedEmail) ...[
                  buildUmInfoCard(
                    context,
                    'This staff account has no confirmed email yet. Issuing a temporary password requires them to rotate it at next sign-in.',
                  ),
                  const SizedBox(height: 12),
                ],
                TextFormField(
                  controller: _pwCtrl,
                  obscureText: _obscure,
                  decoration: umInputDecoration(
                    context,
                    label: 'New Temporary Password',
                    hint: 'Minimum 8 characters',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        size: 18,
                      ),
                      onPressed: () => setState(() => _obscure = !_obscure),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _submitting ? null : () => _submit(target),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: tokens.brandPrimaryDark,
                      foregroundColor: Colors.white,
                      minimumSize: isMobile ? const Size.fromHeight(46) : null,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    icon: const Icon(Icons.lock_reset, size: 18),
                    label: Text(
                      _submitting
                          ? 'Resetting...'
                          : 'Set Temporary Password',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Future<void> _submitOtpReset(dynamic target) async {
    final uname = target.username.toString();
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 360),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: isDialog ? 'Send Password Reset Code' : 'Send Reset Code',
          metaLabel: isDialog ? null : '@$uname',
          icon: Icons.mark_email_read_outlined,
          onClose: () => Navigator.of(ctx).pop(false),
          body: Text(
            isDialog
                ? 'Send a 6-digit password reset OTP to the verified email on record for @$uname?'
                : 'Email a 6-digit reset code to @$uname?',
            style: TextStyle(fontSize: 13.5, color: tokens.textSecondary),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Send Reset Code'),
          ),
        );
      },
    );
    if (confirm != true) return;
    setState(() => _submitting = true);
    try {
      final res = await ref
          .read(userManagementApiServiceProvider)
          .sendPasswordResetOtp(username: uname);
      widget.onFlash(res.message, isError: false);
    } catch (e) {
      widget.onFlash(
        'Failed to send reset code: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _submit(dynamic target) async {
    final uname = _selectedUsername;
    final pw = _pwCtrl.text;
    if (uname == null || pw.trim().length < 8) {
      widget.onFlash(
        'Select a user and provide a password of at least 8 characters.',
        isError: true,
      );
      return;
    }
    final confirm = await showIcareAdaptiveSheet<bool>(
      context: context,
      fitContent: true,
      desktopConstraints: const BoxConstraints(maxWidth: 440, maxHeight: 360),
      builder: (ctx, isDialog) {
        final tokens = IcareSurfaceTokens.of(ctx);
        return IcareSheetContainer(
          isDialog: isDialog,
          title: isDialog ? 'Confirm Temporary Password' : 'Reset Password',
          metaLabel: isDialog ? null : '@$uname',
          icon: Icons.lock_reset_rounded,
          onClose: () => Navigator.of(ctx).pop(false),
          body: Text(
            isDialog
                ? 'Set a temporary password for @$uname? Active sessions will be signed out immediately.'
                : 'Set temporary password and sign out active sessions.',
            style: TextStyle(fontSize: 13.5, color: tokens.textSecondary),
          ),
          secondaryAction: OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Cancel'),
          ),
          primaryAction: ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
            child: const Text('Confirm Reset'),
          ),
        );
      },
    );
    if (confirm != true) return;

    setState(() => _submitting = true);
    try {
      final res = await ref
          .read(userManagementApiServiceProvider)
          .resetPassword(username: uname, newPassword: pw);
      _pwCtrl.clear();
      invalidateAllUserManagementProviders(ref);
      widget.onFlash(res.message, isError: false);
    } catch (e) {
      widget.onFlash(
        'Failed to reset password: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}

class UmOfficerTurnoverTab extends ConsumerStatefulWidget {
  final UmFlashCallback onFlash;

  const UmOfficerTurnoverTab({super.key, required this.onFlash});

  @override
  ConsumerState<UmOfficerTurnoverTab> createState() =>
      _UmOfficerTurnoverTabState();
}

class _UmOfficerTurnoverTabState extends ConsumerState<UmOfficerTurnoverTab> {
  final _newNameCtrl = TextEditingController();
  String? _selectedUsername;
  bool _submitting = false;

  @override
  void dispose() {
    _newNameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = IcareSpacing.isMobile(context);
    final asyncUsers = ref.watch(userDirectoryProvider);

    return asyncUsers.when(
      loading: () => const IcareFormSkeleton(fieldCount: 3),
      error: (err, _) => buildUmErrorCard(
        context,
        err,
        onRetry: () => ref.invalidate(userDirectoryProvider),
      ),
      data: (data) {
        final coUsers = data.users
            .where((u) => IcareRoleUtils.isCo(u.role))
            .toList();

        if (coUsers.isEmpty) {
          return buildUmEmptyState(
            context,
            icon: Icons.swap_horiz_rounded,
            mobileTitle: 'No Credit Officers',
            desktopMessage:
                'No Credit Officer accounts found for officer turnover.',
          );
        }

        if (_selectedUsername == null ||
            !coUsers.any((u) => u.username == _selectedUsername)) {
          _selectedUsername = coUsers.first.username;
        }

        final selectedCo = coUsers.firstWhere(
          (u) => u.username == _selectedUsername,
          orElse: () => coUsers.first,
        );

        return IcareCard(
          padding: EdgeInsets.all(isMobile ? 14 : 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IcareSectionHeader(
                title: 'Officer Handover & Name Update',
                subtitle: isMobile
                    ? null
                    : 'Update the officer full name linked to a standing generic desk username so historical ledgers remain intact.',
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: _selectedUsername,
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                decoration:
                    umInputDecoration(context, label: 'Select Officer Desk'),
                items: coUsers
                    .map(
                      (u) => DropdownMenuItem(
                        value: u.username,
                        child: Text(
                          '${u.username} — ${u.fullName} (${u.branchName ?? 'Unassigned'})',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    )
                    .toList(),
                onChanged: (val) => setState(() => _selectedUsername = val),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: isMobile
                      ? IcareSpacing.roundedInputMobile
                      : BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Row(
                  children: [
                    Text(
                      'Current Holder: ',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.textMuted,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        selectedCo.fullName,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: tokens.brandPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              TextFormField(
                controller: _newNameCtrl,
                decoration: umInputDecoration(
                  context,
                  label: 'New Incoming Officer Full Name',
                  hint: 'e.g. Mr. Emmanuel Ojo',
                ),
              ),
              const SizedBox(height: 20),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _submitting ? null : _submit,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: tokens.brandPrimaryDark,
                    foregroundColor: Colors.white,
                    minimumSize: isMobile ? const Size.fromHeight(46) : null,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                  label: Text(
                    _submitting ? 'Updating...' : 'Update Officer Identity',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _submit() async {
    final uname = _selectedUsername;
    final newName = _newNameCtrl.text.trim();
    if (uname == null || newName.length < 2) {
      widget.onFlash(
        'Select an officer and enter a new full name (min 2 characters).',
        isError: true,
      );
      return;
    }
    setState(() => _submitting = true);
    try {
      final res = await ref
          .read(userManagementApiServiceProvider)
          .updateOfficerTurnover(username: uname, newName: newName);
      _newNameCtrl.clear();
      invalidateAllUserManagementProviders(ref);
      widget.onFlash(res.message, isError: false);
    } catch (e) {
      widget.onFlash(
        'Failed to update officer name: ${AppErrorDetails.from(e).message}',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }
}
