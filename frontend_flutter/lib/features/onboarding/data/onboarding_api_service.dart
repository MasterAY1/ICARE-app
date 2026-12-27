import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/network/api_client.dart';

final onboardingApiServiceProvider = Provider<OnboardingApiService>((ref) {
  final client = ref.watch(apiClientProvider);
  return OnboardingApiService(client);
});

final adminOnboardingSessionsProvider = FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final api = ref.watch(onboardingApiServiceProvider);
  return api.listAdminSessions();
});

class OnboardingApiService {
  final ApiClient _client;

  OnboardingApiService(this._client);

  /// GET /api/v1/onboarding/session/{token}
  Future<Map<String, dynamic>> getSession(String token, {String? officer}) async {
    final response = await _client.get(
      '/api/v1/onboarding/session/$token',
      queryParameters: officer != null && officer.trim().isNotEmpty ? {'officer': officer.trim()} : null,
    );
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/session/{token}/save-draft
  Future<Map<String, dynamic>> saveDraft(
    String token,
    Map<String, dynamic> payload, {
    String? scopedOfficer,
    String? contactPerson,
    String? contactPhone,
  }) async {
    final response = await _client.post(
      '/api/v1/onboarding/session/$token/save-draft',
      data: {
        'payload': payload,
        if (scopedOfficer != null && scopedOfficer.trim().isNotEmpty)
          'scoped_officer': scopedOfficer.trim(),
        if (contactPerson != null && contactPerson.trim().isNotEmpty)
          'contact_person': contactPerson.trim(),
        if (contactPhone != null && contactPhone.trim().isNotEmpty)
          'contact_phone': contactPhone.trim(),
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/session/{token}/upload-excel
  Future<Map<String, dynamic>> uploadExcelBytes(
    String token,
    Uint8List fileBytes,
    String filename, {
    String? scopedOfficer,
  }) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        fileBytes,
        filename: filename,
      ),
    });

    final response = await _client.post(
      '/api/v1/onboarding/session/$token/upload-excel',
      data: formData,
      queryParameters: scopedOfficer != null && scopedOfficer.trim().isNotEmpty
          ? {'scoped_officer': scopedOfficer.trim()}
          : null,
      options: Options(
        contentType: 'multipart/form-data',
      ),
    );
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/session/{token}/submit
  Future<Map<String, dynamic>> submitSession(String token) async {
    final response = await _client.post('/api/v1/onboarding/session/$token/submit');
    return response.data as Map<String, dynamic>;
  }

  // =========================================================================
  // CREDIT OFFICER ENDPOINTS (100% Data Isolation)
  // =========================================================================

  /// GET /api/v1/onboarding/officer/{co_token}
  Future<Map<String, dynamic>> getOfficerWorkspace(String coToken) async {
    final response = await _client.get('/api/v1/onboarding/officer/$coToken');
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/officer/{co_token}/save-draft
  Future<Map<String, dynamic>> saveOfficerDraft(String coToken, Map<String, dynamic> payload) async {
    final response = await _client.post(
      '/api/v1/onboarding/officer/$coToken/save-draft',
      data: {'payload': payload},
    );
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/officer/{co_token}/upload-excel
  Future<Map<String, dynamic>> uploadOfficerExcelBytes(
    String coToken,
    Uint8List fileBytes,
    String filename,
  ) async {
    final formData = FormData.fromMap({
      'file': MultipartFile.fromBytes(
        fileBytes,
        filename: filename,
      ),
    });

    final response = await _client.post(
      '/api/v1/onboarding/officer/$coToken/upload-excel',
      data: formData,
      options: Options(
        contentType: 'multipart/form-data',
      ),
    );
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/officer/{co_token}/submit
  Future<Map<String, dynamic>> submitOfficerRoster(String coToken) async {
    final response = await _client.post('/api/v1/onboarding/officer/$coToken/submit');
    return response.data as Map<String, dynamic>;
  }

  // =========================================================================
  // BRANCH MANAGER & SUPERVISOR MANAGEMENT METHODS
  // =========================================================================

  /// POST /api/v1/onboarding/session/{token}/officers
  Future<Map<String, dynamic>> provisionOfficer(
    String branchToken, {
    required String name,
    String? phone,
    bool isMiscManager = false,
  }) async {
    final response = await _client.post(
      '/api/v1/onboarding/session/$branchToken/officers',
      data: {
        'name': name.trim(),
        'phone': phone?.trim(),
        'is_misc_savings_manager': isMiscManager,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/session/{token}/officers/{officer_id}/unlock
  Future<Map<String, dynamic>> unlockOfficer(String branchToken, String officerId) async {
    final response = await _client.post('/api/v1/onboarding/session/$branchToken/officers/$officerId/unlock');
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/session/{token}/bm-submit
  Future<Map<String, dynamic>> bmSubmitPackage(
    String branchToken, {
    String? contactPerson,
    String? contactPhone,
  }) async {
    final hasBmMeta = (contactPerson != null && contactPerson.trim().isNotEmpty) ||
        (contactPhone != null && contactPhone.trim().isNotEmpty);
    final response = await _client.post(
      '/api/v1/onboarding/session/$branchToken/bm-submit',
      data: hasBmMeta
          ? {
              if (contactPerson != null && contactPerson.trim().isNotEmpty)
                'contact_person': contactPerson.trim(),
              if (contactPhone != null && contactPhone.trim().isNotEmpty)
                'contact_phone': contactPhone.trim(),
            }
          : null,
    );
    return response.data as Map<String, dynamic>;
  }

  /// POST /api/v1/onboarding/session/{token}/am-approve
  Future<Map<String, dynamic>> amApprovePackage(
    String branchToken, {
    String? notes,
    String? contactPerson,
    String? contactPhone,
    List<Map<String, dynamic>>? coOpeningBalances,
    String? cutoverDate,
  }) async {
    final response = await _client.post(
      '/api/v1/onboarding/session/$branchToken/am-approve',
      data: {
        'approval_notes': notes,
        if (contactPerson != null && contactPerson.trim().isNotEmpty)
          'contact_person': contactPerson.trim(),
        if (contactPhone != null && contactPhone.trim().isNotEmpty)
          'contact_phone': contactPhone.trim(),
        if (coOpeningBalances != null)
          'co_opening_balances': coOpeningBalances,
        if (cutoverDate != null && cutoverDate.trim().isNotEmpty)
          'cutover_date': cutoverDate.trim(),
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// PUT /api/v1/onboarding/session/{token}/am-bf
  Future<Map<String, dynamic>> updateAmLockedBf(
    String token,
    Map<String, dynamic> bfData,
  ) async {
    final response = await _client.put(
      '/api/v1/onboarding/session/$token/am-bf',
      data: bfData,
    );
    return response.data as Map<String, dynamic>;
  }

  // =========================================================================
  // ADMINISTRATIVE METHODS (RBAC-Protected)
  // =========================================================================

  /// POST /api/v1/onboarding/admin/sessions/create
  Future<Map<String, dynamic>> createAdminSession({
    required String branchName,
    required String branchCode,
    String? contactPerson,
    String? contactPhone,
    Map<String, dynamic>? amLockedBf,
  }) async {
    final response = await _client.post(
      '/api/v1/onboarding/admin/sessions/create',
      data: {
        'branch_name': branchName,
        'branch_code': branchCode,
        'contact_person': contactPerson,
        'contact_phone': contactPhone,
        if (amLockedBf != null) 'am_locked_bf': amLockedBf,
      },
    );
    return response.data as Map<String, dynamic>;
  }

  /// GET /api/v1/onboarding/admin/sessions
  Future<List<Map<String, dynamic>>> listAdminSessions({String? statusFilter}) async {
    final response = await _client.get(
      '/api/v1/onboarding/admin/sessions',
      queryParameters: statusFilter != null ? {'status_filter': statusFilter} : null,
    );
    final data = response.data as Map<String, dynamic>;
    final list = data['sessions'] as List<dynamic>? ?? [];
    return list.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  /// Generates a unique idempotency key for an admin onboarding activation attempt.
  static String generateApprovalIdempotencyKey(String sessionId) {
    final clean = sessionId.trim();
    return 'ONB-APPROVE-$clean-${DateTime.now().microsecondsSinceEpoch}';
  }

  /// Queries backend transaction status to verify whether an interrupted approval committed.
  Future<Map<String, dynamic>?> checkApprovalStatus(String idempotencyKey) async {
    return _client.checkTransactionStatus(idempotencyKey);
  }

  /// Executes an onboarding approval call with safe network-dropout recovery semantics.
  Future<OnboardingApprovalOutcome> executeIdempotentApproval({
    required String idempotencyKey,
    required Future<Map<String, dynamic>> Function(String key) approveCall,
  }) async {
    try {
      final res = await approveCall(idempotencyKey);
      return OnboardingApprovalOutcome(isConfirmed: true, result: res);
    } on DioException catch (e) {
      if (ApiClient.isPermanentError(e) || e.response?.statusCode == 404) {
        rethrow;
      }
      try {
        final check = await checkApprovalStatus(idempotencyKey);
        final st = check?['status']?.toString() ?? 'NotFound';
        if (st == 'Confirmed') {
          return OnboardingApprovalOutcome(isConfirmed: true, result: check);
        }
        if (st == 'Processing') {
          return const OnboardingApprovalOutcome(
            isConfirmed: false,
            message: 'Activation is still processing on the server. Tap Verify Status before retrying.',
          );
        }
      } catch (_) {
        // Fall through to uncertain outcome so the UI prompts status verification before retry.
      }
      return const OnboardingApprovalOutcome(
        isConfirmed: false,
        message: 'Network interruption during activation. Tap Verify Status before retrying.',
      );
    }
  }

  /// POST /api/v1/onboarding/admin/sessions/{session_id}/approve
  Future<Map<String, dynamic>> approveAdminSession(
    String sessionId, {
    String? notes,
    String? contactPerson,
    String? contactPhone,
    List<Map<String, dynamic>>? coOpeningBalances,
    String? cutoverDate,
    String? idempotencyKey,
  }) async {
    final cleanKey = idempotencyKey?.trim();
    final hasKey = cleanKey != null && cleanKey.isNotEmpty;
    final response = await _client.post(
      '/api/v1/onboarding/admin/sessions/$sessionId/approve',
      data: {
        'approval_notes': notes,
        if (contactPerson != null && contactPerson.trim().isNotEmpty)
          'contact_person': contactPerson.trim(),
        if (contactPhone != null && contactPhone.trim().isNotEmpty)
          'contact_phone': contactPhone.trim(),
        if (coOpeningBalances != null)
          'co_opening_balances': coOpeningBalances,
        if (cutoverDate != null && cutoverDate.trim().isNotEmpty)
          'cutover_date': cutoverDate.trim(),
        if (hasKey) 'idempotency_key': cleanKey,
      },
      options: hasKey
          ? Options(headers: {'X-Idempotency-Key': cleanKey})
          : null,
    );
    return response.data as Map<String, dynamic>;
  }

  /// DELETE /api/v1/onboarding/admin/sessions/{session_id}
  Future<Map<String, dynamic>> deleteAdminSession(String sessionId) async {
    final response = await _client.delete('/api/v1/onboarding/admin/sessions/$sessionId');
    return response.data as Map<String, dynamic>;
  }
}

/// Outcome returned by [OnboardingApiService.executeIdempotentApproval].
class OnboardingApprovalOutcome {
  final bool isConfirmed;
  final Map<String, dynamic>? result;
  final String? message;

  const OnboardingApprovalOutcome({
    required this.isConfirmed,
    this.result,
    this.message,
  });
}

