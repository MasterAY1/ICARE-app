class AuthUser {
  final String id;
  final String username;
  final String fullName;
  final String role;
  final String branch;
  final String? branchId;
  final String orgScope;
  final String? headOfficeUnitId;
  final String headOfficeUnitName;
  final String headOfficeUnitCode;
  final List<String> assignedBranches;
  final List<String> assignedBranchIds;
  final List<String> allowedProducts;
  final String phone;
  final String email;
  final bool emailVerified;
  final String? emailVerifiedAt;
  final String avatarUrl;
  final String bio;
  final bool mfaEnabled;
  final String mfaMethod;
  final String? passwordChangedAt;
  final bool isMiscSavingsManager;
  final String? createdAt;
  final String? lastLogin;
  final Map<String, dynamic> preferences;

  AuthUser({
    required this.id,
    required this.username,
    required this.fullName,
    required this.role,
    required this.branch,
    this.branchId,
    this.orgScope = 'BRANCH',
    this.headOfficeUnitId,
    this.headOfficeUnitName = '',
    this.headOfficeUnitCode = '',
    this.assignedBranches = const [],
    this.assignedBranchIds = const [],
    this.allowedProducts = const [],
    this.phone = '',
    this.email = '',
    this.emailVerified = false,
    this.emailVerifiedAt,
    this.avatarUrl = '',
    this.bio = '',
    this.mfaEnabled = false,
    this.mfaMethod = '',
    this.passwordChangedAt,
    this.isMiscSavingsManager = false,
    this.createdAt,
    this.lastLogin,
    this.preferences = const {},
  });

  factory AuthUser.fromJson(Map<String, dynamic> json) {
    final rawPrefs = json['preferences'];
    final Map<String, dynamic> parsedPrefs = rawPrefs is Map
        ? Map<String, dynamic>.from(rawPrefs)
        : const <String, dynamic>{};

    final rawBid = json['branch_id']?.toString().trim();
    final cleanBid = (rawBid == null ||
            rawBid.isEmpty ||
            rawBid.toLowerCase() == 'none' ||
            rawBid.toLowerCase() == 'null')
        ? null
        : rawBid;

    final rawScope = json['org_scope']?.toString().trim().toUpperCase() ?? '';
    final parsedScope = (rawScope == 'HEAD_OFFICE' || rawScope == 'AREA' || rawScope == 'BRANCH')
        ? rawScope
        : 'BRANCH';

    return AuthUser(
      id: json['id']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      fullName: json['full_name']?.toString() ?? json['username']?.toString() ?? '',
      role: json['role']?.toString() ?? 'Credit Officer',
      branch: json['branch']?.toString() ?? json['branch_name']?.toString() ?? '',
      branchId: cleanBid,
      orgScope: parsedScope,
      headOfficeUnitId: json['head_office_unit_id']?.toString(),
      headOfficeUnitName: json['head_office_unit_name']?.toString() ?? '',
      headOfficeUnitCode: json['head_office_unit_code']?.toString() ?? '',
      assignedBranches: (json['assigned_branches'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      assignedBranchIds: (json['assigned_branch_ids'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      allowedProducts: (json['allowed_products'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [],
      phone: json['phone']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      emailVerified: json['email_verified'] == true,
      emailVerifiedAt: json['email_verified_at']?.toString(),
      avatarUrl: json['avatar_url']?.toString() ?? '',
      bio: json['bio']?.toString() ?? '',
      mfaEnabled: json['mfa_enabled'] == true,
      mfaMethod: json['mfa_method']?.toString() ?? '',
      passwordChangedAt: json['password_changed_at']?.toString(),
      isMiscSavingsManager: json['is_misc_savings_manager'] == true,
      createdAt: json['created_at']?.toString(),
      lastLogin: json['last_login']?.toString(),
      preferences: parsedPrefs,
    );
  }

  AuthUser copyWith({
    String? fullName,
    String? phone,
    String? email,
    bool? emailVerified,
    String? emailVerifiedAt,
    String? avatarUrl,
    String? bio,
    bool? mfaEnabled,
    String? mfaMethod,
    String? passwordChangedAt,
    Map<String, dynamic>? preferences,
  }) {
    return AuthUser(
      id: id,
      username: username,
      fullName: fullName ?? this.fullName,
      role: role,
      branch: branch,
      branchId: branchId,
      orgScope: orgScope,
      headOfficeUnitId: headOfficeUnitId,
      headOfficeUnitName: headOfficeUnitName,
      headOfficeUnitCode: headOfficeUnitCode,
      assignedBranches: assignedBranches,
      assignedBranchIds: assignedBranchIds,
      allowedProducts: allowedProducts,
      phone: phone ?? this.phone,
      email: email ?? this.email,
      emailVerified: emailVerified ?? this.emailVerified,
      emailVerifiedAt: emailVerifiedAt ?? this.emailVerifiedAt,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      bio: bio ?? this.bio,
      mfaEnabled: mfaEnabled ?? this.mfaEnabled,
      mfaMethod: mfaMethod ?? this.mfaMethod,
      passwordChangedAt: passwordChangedAt ?? this.passwordChangedAt,
      isMiscSavingsManager: isMiscSavingsManager,
      createdAt: createdAt,
      lastLogin: lastLogin,
      preferences: preferences ?? this.preferences,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'username': username,
      'full_name': fullName,
      'role': role,
      'branch': branch,
      'branch_id': branchId,
      'org_scope': orgScope,
      'head_office_unit_id': headOfficeUnitId,
      'head_office_unit_name': headOfficeUnitName,
      'head_office_unit_code': headOfficeUnitCode,
      'assigned_branches': assignedBranches,
      'assigned_branch_ids': assignedBranchIds,
      'allowed_products': allowedProducts,
      'phone': phone,
      'email': email,
      'email_verified': emailVerified,
      'email_verified_at': emailVerifiedAt,
      'avatar_url': avatarUrl,
      'bio': bio,
      'mfa_enabled': mfaEnabled,
      'mfa_method': mfaMethod,
      'password_changed_at': passwordChangedAt,
      'is_misc_savings_manager': isMiscSavingsManager,
      'created_at': createdAt,
      'last_login': lastLogin,
      'preferences': preferences,
    };
  }
}

abstract class AuthState {
  const AuthState();
}

class AuthStateInitial extends AuthState {
  const AuthStateInitial();
}

class AuthStateLoading extends AuthState {
  final String? statusMessage;
  const AuthStateLoading({this.statusMessage});
}

class AuthStateAuthenticated extends AuthState {
  final AuthUser user;
  final String token;
  const AuthStateAuthenticated({required this.user, required this.token});
}

class AuthStateMfaRequired extends AuthState {
  final String mfaToken;
  final String username;
  final String mfaMethod;
  final String? mfaDestination;
  final String message;
  final String? errorMessage;
  final bool isSubmitting;

  const AuthStateMfaRequired({
    required this.mfaToken,
    required this.username,
    this.mfaMethod = 'email_otp',
    this.mfaDestination,
    this.message = 'Enter the 6-digit verification code or a recovery backup code.',
    this.errorMessage,
    this.isSubmitting = false,
  });

  AuthStateMfaRequired copyWith({
    String? mfaToken,
    String? username,
    String? mfaMethod,
    String? mfaDestination,
    String? message,
    String? errorMessage,
    bool clearError = false,
    bool? isSubmitting,
  }) {
    return AuthStateMfaRequired(
      mfaToken: mfaToken ?? this.mfaToken,
      username: username ?? this.username,
      mfaMethod: mfaMethod ?? this.mfaMethod,
      mfaDestination: mfaDestination ?? this.mfaDestination,
      message: message ?? this.message,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      isSubmitting: isSubmitting ?? this.isSubmitting,
    );
  }
}

class AuthStatePasswordChangeRequired extends AuthState {
  final String tempToken;
  final String username;
  final AuthUser? user;
  final String message;
  final String? errorMessage;
  final bool isSubmitting;

  const AuthStatePasswordChangeRequired({
    required this.tempToken,
    required this.username,
    this.user,
    this.message = 'First-time login detected. Set a new password before continuing.',
    this.errorMessage,
    this.isSubmitting = false,
  });

  AuthStatePasswordChangeRequired copyWith({
    String? tempToken,
    String? username,
    AuthUser? user,
    String? message,
    String? errorMessage,
    bool clearError = false,
    bool? isSubmitting,
  }) {
    return AuthStatePasswordChangeRequired(
      tempToken: tempToken ?? this.tempToken,
      username: username ?? this.username,
      user: user ?? this.user,
      message: message ?? this.message,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      isSubmitting: isSubmitting ?? this.isSubmitting,
    );
  }
}

class AuthStateError extends AuthState {
  final String message;
  const AuthStateError(this.message);
}
