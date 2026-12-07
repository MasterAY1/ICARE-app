import '../../../../core/auth/auth_state.dart';

class LoginActivityItemModel {
  final String loginTime;
  final String status;
  final String? deviceName;
  final String? browser;
  final String? operatingSystem;

  const LoginActivityItemModel({
    required this.loginTime,
    required this.status,
    this.deviceName,
    this.browser,
    this.operatingSystem,
  });

  factory LoginActivityItemModel.fromJson(Map<String, dynamic> json) {
    return LoginActivityItemModel(
      loginTime: json['login_time']?.toString() ?? '',
      status: json['status']?.toString() ?? 'SUCCESS',
      deviceName: json['device_name']?.toString(),
      browser: json['browser']?.toString(),
      operatingSystem: json['operating_system']?.toString(),
    );
  }
}

class StaffProfileSnapshot {
  final AuthUser user;
  final String emergencyContact;
  final bool canSelfChangePassword;
  final int remainingBackupCodes;
  final String? mfaEnrolledAt;
  final List<LoginActivityItemModel> recentActivity;

  const StaffProfileSnapshot({
    required this.user,
    this.emergencyContact = '',
    this.canSelfChangePassword = false,
    this.remainingBackupCodes = 0,
    this.mfaEnrolledAt,
    this.recentActivity = const [],
  });

  factory StaffProfileSnapshot.fromJson(Map<String, dynamic> json) {
    final rawUser = json['user'];
    final userMap = rawUser is Map
        ? Map<String, dynamic>.from(rawUser)
        : <String, dynamic>{};

    final rawActivity = json['recent_activity'] as List<dynamic>? ?? const [];
    final activities = rawActivity
        .whereType<Map>()
        .map((m) => LoginActivityItemModel.fromJson(Map<String, dynamic>.from(m)))
        .toList();

    return StaffProfileSnapshot(
      user: AuthUser.fromJson(userMap),
      emergencyContact: json['emergency_contact']?.toString() ?? '',
      canSelfChangePassword: json['can_self_change_password'] == true,
      remainingBackupCodes: (json['remaining_backup_codes'] as num?)?.toInt() ?? 0,
      mfaEnrolledAt: json['mfa_enrolled_at']?.toString(),
      recentActivity: activities,
    );
  }
}

class MfaSetupBundle {
  final String secret;
  final String otpauthUri;
  final List<String> backupCodes;

  const MfaSetupBundle({
    required this.secret,
    required this.otpauthUri,
    required this.backupCodes,
  });

  factory MfaSetupBundle.fromJson(Map<String, dynamic> json) {
    return MfaSetupBundle(
      secret: json['secret']?.toString() ?? '',
      otpauthUri: json['otpauth_uri']?.toString() ?? '',
      backupCodes: (json['backup_codes'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
    );
  }
}

class EmailVerificationRequestResult {
  final bool success;
  final String message;
  final String maskedEmail;
  final int cooldownSeconds;

  const EmailVerificationRequestResult({
    required this.success,
    required this.message,
    required this.maskedEmail,
    this.cooldownSeconds = 60,
  });

  factory EmailVerificationRequestResult.fromJson(Map<String, dynamic> json) {
    return EmailVerificationRequestResult(
      success: json['success'] != false,
      message: json['message']?.toString() ?? 'Verification code sent.',
      maskedEmail: json['masked_email']?.toString() ?? '',
      cooldownSeconds: (json['cooldown_seconds'] as num?)?.toInt() ?? 60,
    );
  }
}

class Email2faEnableResult {
  final bool success;
  final String message;
  final String mfaMethod;
  final List<String> backupCodes;
  final AuthUser user;

  const Email2faEnableResult({
    required this.success,
    required this.message,
    required this.mfaMethod,
    required this.backupCodes,
    required this.user,
  });

  factory Email2faEnableResult.fromJson(Map<String, dynamic> json) {
    final rawUser = json['user'];
    final userMap = rawUser is Map
        ? Map<String, dynamic>.from(rawUser)
        : <String, dynamic>{};
    return Email2faEnableResult(
      success: json['success'] != false,
      message: json['message']?.toString() ?? 'Email Two-Factor Authentication enabled.',
      mfaMethod: json['mfa_method']?.toString() ?? 'email_otp',
      backupCodes: (json['backup_codes'] as List<dynamic>?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
      user: AuthUser.fromJson(userMap),
    );
  }
}

class SessionRevokeOthersResult {
  final bool success;
  final String message;
  final String? accessToken;
  final String? csrfToken;

  const SessionRevokeOthersResult({
    required this.success,
    required this.message,
    this.accessToken,
    this.csrfToken,
  });

  factory SessionRevokeOthersResult.fromJson(Map<String, dynamic> json) {
    return SessionRevokeOthersResult(
      success: json['success'] != false,
      message: json['message']?.toString() ?? 'All other active sessions have been signed out.',
      accessToken: json['access_token']?.toString(),
      csrfToken: json['csrf_token']?.toString(),
    );
  }
}
