import 'dart:async';

import 'package:dio/dio.dart';

import 'package:flutter/material.dart';

import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:intl/intl.dart';

import '../../../core/widgets/icare_card.dart';

import '../../../core/widgets/icare_section_header.dart';

import '../../../core/widgets/icare_skeleton_loader.dart';

import '../../../core/widgets/icare_status_badge.dart';

import '../../../core/theme/icare_motion.dart';

import '../../../core/theme/icare_spacing.dart';

import '../../../core/theme/icare_theme_tokens.dart';

import 'widgets/co_collections_charts.dart';

import 'widgets/co_shared_widgets.dart';

import '../../../core/utils/currency_formatter.dart';

import '../../../core/offline/connectivity_service.dart';

import '../../../core/offline/offline_database_service.dart';

import '../../../core/offline/offline_sync_manager.dart';
import '../../../core/errors/app_error_formatter.dart';

import '../../../core/network/api_client.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/auth_state.dart';

import '../data/datasources/co_api_service.dart';

import '../../shared/presentation/co_app_scaffold.dart';

import 'co_dashboard_screen.dart';

import 'daily_cashbook_screen.dart';

import 'portfolio_overview_screen.dart';

import 'providers/co_collections_navigation_provider.dart';
export 'providers/co_collections_navigation_provider.dart';

// ==========================================

// STATE PROVIDERS

// ==========================================

final collectionsSelectedGroupProvider = StateProvider<String?>((ref) => null);

final collectionsBusinessDateProvider = StateProvider<DateTime?>((ref) => null);

final collectionsDateProvider = StateProvider<DateTime?>((ref) => null);

final effectiveCollectionsDateProvider = Provider<DateTime>((ref) {
  final manualDate = ref.watch(collectionsDateProvider);
  if (manualDate != null) return manualDate;
  final bizDate = ref.watch(collectionsBusinessDateProvider);
  if (bizDate != null) return bizDate;
  final dashIso = ref.watch(coDashboardProvider).valueOrNull?.welcome['date_iso']?.toString().trim();
  if (dashIso != null && dashIso.isNotEmpty) {
    final parsed = DateTime.tryParse(dashIso);
    if (parsed != null) return parsed;
  }
  return DateTime.now();
});

final collectionsLateEntryProvider = StateProvider<bool>((ref) => false);

bool _canAuthorizeLateEntry(AuthState authState) {
  if (authState is! AuthStateAuthenticated) return false;
  final normRole = authState.user.role.trim().toLowerCase();
  return normRole == 'admin' ||
      normRole == 'super admin' ||
      normRole == 'super_admin' ||
      normRole == 'superadmin' ||
      normRole == 'administrator' ||
      normRole == 'global_admin' ||
      normRole == 'global admin' ||
      normRole == 'system admin' ||
      normRole == 'system administrator';
}

// ==========================================

// ASYNC DATA PROVIDERS

// ==========================================

final collectionSheetFutureProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {

  final api = ref.watch(coApiServiceProvider);

  final grp = ref.watch(collectionsSelectedGroupProvider);

  final dt = ref.watch(collectionsDateProvider);

  final cachedBizDt = ref.read(collectionsBusinessDateProvider);

  final String? queryDateStr = dt != null ? DateFormat('yyyy-MM-dd').format(dt) : null;

  final String dateStr = queryDateStr ?? DateFormat('yyyy-MM-dd').format(cachedBizDt ?? DateTime.now());

  final isOnline = ref.watch(isOnlineProvider);

  final syncMgr = ref.watch(offlineSyncManagerProvider);

  final dbService = ref.watch(offlineDatabaseServiceProvider);

  Future<Map<String, dynamic>?> resolveOfflineSheet() async {
    final cachedGroups = await dbService.getCachedGroupNames();
    Map<String, dynamic>? cached;
    if (grp != null) {
      cached = await syncMgr.getOfflineSheet(grp, dateStr: dateStr);
    }
    if (cached == null && cachedGroups.isNotEmpty) {
      final fallbackGrp = cachedGroups.contains(grp) ? grp! : cachedGroups.first;
      cached = await syncMgr.getOfflineSheet(fallbackGrp, dateStr: dateStr);
    }
    if (cached != null) {
      final mutable = Map<String, dynamic>.from(cached);
      if (cachedGroups.isNotEmpty) {
        mutable['available_groups'] = cachedGroups;
      }
      return mutable;
    }
    return null;
  }

  if (!isOnline) {
    final offlineSheet = await resolveOfflineSheet();
    if (offlineSheet != null) {
      return offlineSheet;
    }
    throw DioException(
      requestOptions: RequestOptions(path: '/api/v1/co/collections/sheet'),
      error: 'Offline cache miss: No pre-cached group sheets found on this device. Connect to the internet once to sync your groups.',
      type: DioExceptionType.connectionError,
    );
  }

  try {
    final sheet = await api.getCollectionSheet(groupName: grp, date: queryDateStr);
    final serverDateStr = sheet['date']?.toString().trim();
    final effectiveDateStr = (serverDateStr != null && serverDateStr.isNotEmpty) ? serverDateStr : dateStr;
    if (serverDateStr != null && serverDateStr.isNotEmpty) {
      final parsedBizDate = DateTime.tryParse(serverDateStr);
      if (parsedBizDate != null) {
        Future.microtask(() {
          if (ref.read(collectionsBusinessDateProvider) != parsedBizDate) {
            ref.read(collectionsBusinessDateProvider.notifier).state = parsedBizDate;
          }
        });
      }
    }
    final effectiveGrp = (grp ?? sheet['group_name'])?.toString().trim();
    final hasMembers = sheet['members'] != null || sheet['clients'] != null;
    if (effectiveGrp != null && effectiveGrp.isNotEmpty && hasMembers) {
      await syncMgr.cacheLoadedGroupSheet(effectiveGrp, sheet, dateStr: effectiveDateStr);
    }
    final availGroups = (sheet['available_groups'] as List?)
            ?.map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList() ??
        <String>[];
    if (availGroups.isNotEmpty) {
      syncMgr.preCacheAllAvailableGroups(availGroups, effectiveDateStr, skipGroup: effectiveGrp).ignore();
    } else {
      syncMgr.preCacheSingleClients().ignore();
    }
    syncMgr.preCacheWithdrawalWorkspace(dateStr: effectiveDateStr).ignore();
    return sheet;
  } catch (e) {
    final offlineSheet = await resolveOfflineSheet();
    if (offlineSheet != null) {
      return offlineSheet;
    }
    rethrow;
  }

});

final singleClientOptionsProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {

  final api = ref.watch(coApiServiceProvider);

  final backdated = ref.watch(collectionsDateProvider);

  final dateStr = backdated != null ? DateFormat('yyyy-MM-dd').format(backdated) : null;

  return api.getSingleClientOptions(date: dateStr);

});

final collectionsHistoryProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, ({String dateStr, String search, String? officer})>((ref, args) async {

  final api = ref.watch(coApiServiceProvider);

  return api.getCollectionsHistory(date: args.dateStr, search: args.search, officer: args.officer);

});

final reversalOptionsProvider = FutureProvider.autoDispose.family<Map<String, dynamic>, ({String category, String dateStr, bool allRecent, String search})>((ref, args) async {

  final api = ref.watch(coApiServiceProvider);

  return api.getReversalOptions(

    category: args.category,

    date: args.dateStr,

    allRecent: args.allRecent,

    search: args.search,

  );

});

final reversalRequestsProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {

  final api = ref.watch(coApiServiceProvider);

  return api.getReversalRequests();

});

// ==========================================

// MAIN SCREEN COMPONENT

// ==========================================

/// 1:1 Streamlit replica of Credit Officer Daily Collections (app.py L4840–7259)

/// Strict institutional styling, zero emojis (Rule 10), atomic Account 1000 posting.

class DailyCollectionsScreen extends ConsumerStatefulWidget {

  const DailyCollectionsScreen({super.key});

  @override

  ConsumerState<DailyCollectionsScreen> createState() => _DailyCollectionsScreenState();

}

class _DailyCollectionsScreenState extends ConsumerState<DailyCollectionsScreen> {

  // Receipt State

  Map<String, dynamic>? _receiptData;

  // Staging / Review State for Mode 1

  bool _isOpeningBatchModal = false;

  bool _isOpeningSingleClientModal = false;

  String _lastSheetCtrlScopeKey = '';

  List<Map<String, dynamic>> _stagedTransactions = [];

  // Group Form Controllers (keyed by client_id or client_code)

  final TextEditingController _grpSavingsCtrl = TextEditingController();

  final Map<String, TextEditingController> _memberRepaymentCtrls = {};

  final Map<String, TextEditingController> _memberSavingsCtrls = {};

  final Map<String, bool> _memberNotPaidFlags = {};

  bool _expandAllMembers = false;

  bool _groupOverdueOnlyFilter = false;

  final Map<String, bool> _expandedMemberCards = {};

  // Single Client Form State (Mode 2)

  String? _scSelectedClientId;

  String? _scSelectedLoanId;

  String _scSelectedGroupFilter = 'All Groups';

  final TextEditingController _scSearchCtrl = TextEditingController();

  String _scSearchText = '';

  bool _scOverdueOnlyFilter = false;

  final TextEditingController _scPersonalSavCtrl = TextEditingController();

  final TextEditingController _scGroupSavCtrl = TextEditingController();

  final TextEditingController _scLoanRepCtrl = TextEditingController();

  final TextEditingController _scAppFeeCtrl = TextEditingController();

  final TextEditingController _scPbFeeCtrl = TextEditingController();

  final TextEditingController _scMiscFeeCtrl = TextEditingController();

  final TextEditingController _scCfdFeeCtrl = TextEditingController();

  final TextEditingController _scBonusFeeCtrl = TextEditingController();

  final TextEditingController _scNoteCtrl = TextEditingController(text: 'Single Client Collection');

  bool _scMarkNotPaid = false;

  // Tab 2 History State

  DateTime? _histDate;

  final TextEditingController _histSearchCtrl = TextEditingController();

  String _histOfficer = 'All Officers';

  List<String> _histAvailableOfficers = const ['All Officers'];

  int _histClientPage = 1;

  static const int _histPageSize = 10;

  String _histStatusFilter = 'ALL';

  // Tab 3 Reversal Hub State

  String _revCategory = 'Loan Repayments';

  DateTime? _revDate;

  final TextEditingController _revSearchCtrl = TextEditingController();

  bool _revAllRecent = false;

  String? _selectedReversalRefId;

  final TextEditingController _revReasonCtrl = TextEditingController();

  // Async submission state

  bool _isSubmitting = false;

  String? _statusBannerText;

  bool _isSuccessBanner = true;

  @override

  void initState() {

    super.initState();

    // Check if a preselected group was passed from Dashboard quick action

    WidgetsBinding.instance.addPostFrameCallback((_) {

      final preselected = ref.read(selectedCollectionGroupProvider);

      if (preselected != null && preselected.isNotEmpty) {

        ref.read(collectionsSelectedGroupProvider.notifier).state = preselected;

        ref.read(selectedCollectionGroupProvider.notifier).state = null;

      }

    });

  }

  @override

  void dispose() {

    _grpSavingsCtrl.dispose();

    for (var c in _memberRepaymentCtrls.values) {

      c.dispose();

    }

    for (var c in _memberSavingsCtrls.values) {

      c.dispose();

    }

    _scPersonalSavCtrl.dispose();

    _scGroupSavCtrl.dispose();

    _scLoanRepCtrl.dispose();

    _scAppFeeCtrl.dispose();

    _scPbFeeCtrl.dispose();

    _scMiscFeeCtrl.dispose();

    _scCfdFeeCtrl.dispose();

    _scBonusFeeCtrl.dispose();

    _scNoteCtrl.dispose();

    _scSearchCtrl.dispose();

    _histSearchCtrl.dispose();

    _revSearchCtrl.dispose();

    _revReasonCtrl.dispose();

    super.dispose();

  }

  void _showNotification(String message, {bool isSuccess = true}) {

    setState(() {

      _statusBannerText = message;

      _isSuccessBanner = isSuccess;

    });

  }

  /// Single-active accordion handler: Expands clicked member and auto-collapses others

  void _toggleMemberCard(String cid) {

    setState(() {

      final isCurrentlyExpanded = _expandedMemberCards[cid] == true;

      _expandAllMembers = false;

      _expandedMemberCards.clear();

      if (!isCurrentlyExpanded) {

        _expandedMemberCards[cid] = true;

      }

    });

  }

  // =========================================================================

  // SUBMISSION HANDLERS

  // =========================================================================

  /// Calculates staging totals and triggers Animated Collection Flow Modal

  void _calculateAndReviewGroup(

    List<dynamic> members,

    String groupName,

    String dateStr, [

    bool isOpen = true,

    String openReason = 'Open',

    bool isGroupMeetingToday = true,

    String? groupMeetingDay,

  ]) {

    final toInsert = <Map<String, dynamic>>[];

    final allMembersLocked = members.isNotEmpty && members.every((m) => m['is_off_meeting_locked'] == true);

    final overdueMembers = members.where((m) =>
        m['has_overdue'] == true ||
        ((m['overdue_arrears'] as num?)?.toDouble() ?? 0.0) > 0 ||
        m['can_record_off_meeting_recovery'] == true).toList();

    final isGroupSavingsLocked = !isGroupMeetingToday && overdueMembers.isEmpty && allMembersLocked;

    final grpSavAmt = isGroupSavingsLocked ? 0.0 : (double.tryParse(_grpSavingsCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    for (var m in members) {

      if (m['is_off_meeting_locked'] == true) {
        continue;
      }

      final cid = m['client_id']?.toString() ?? '';

      final cname = m['client_name']?.toString() ?? '';

      final code = m['client_code']?.toString() ?? cid;

      final rawLoanId = m['loan_id']?.toString().trim() ?? '';

      final hasActiveLoan = rawLoanId.isNotEmpty && rawLoanId.toLowerCase() != 'null';

      final canOffMeeting = m['can_record_off_meeting_recovery'] == true ||
          (m['collection_mode']?.toString().toUpperCase() ?? '') == 'OFF_MEETING_RECOVERY';

      final cycle = (m['repayment_cycle']?.toString() ?? 'Weekly').trim().toLowerCase();

      final expRep = hasActiveLoan ? ((m['expected_repayment'] as num?)?.toDouble() ?? 0.0) : 0.0;

      final isNotPaid = hasActiveLoan && !canOffMeeting && (_memberNotPaidFlags[cid] == true);

      final repStr = _memberRepaymentCtrls[cid]?.text.replaceAll(',', '').trim() ?? '';

      final savStr = _memberSavingsCtrls[cid]?.text.replaceAll(',', '').trim() ?? '';

      final repAmt = hasActiveLoan
          ? (isNotPaid ? 0.0 : (repStr.isEmpty ? 0.0 : (double.tryParse(repStr) ?? 0.0)))
          : (repStr.isEmpty ? 0.0 : (double.tryParse(repStr) ?? 0.0));

      final savAmt = double.tryParse(savStr) ?? 0.0;

      if (!hasActiveLoan && (repAmt > 0 || _memberNotPaidFlags[cid] == true)) {

        _showNotification('$cname has no active loan and cannot receive a loan repayment or unpaid mark. Enter Savings only.', isSuccess: false);

        return;

      }

      if (canOffMeeting && cycle == 'weekly' && savAmt > 0 && repAmt <= 0) {
        _showNotification('$cname: On an off-meeting day, savings may only be recorded alongside an overdue loan arrears recovery payment.', isSuccess: false);
        return;
      }

      if (repAmt > 0 || savAmt > 0 || isNotPaid) {

        String pStatus = 'PAID';

        double overdueVal = 0.0;

        if (hasActiveLoan) {

          if (isNotPaid) {

            pStatus = 'NOT_PAID';

            overdueVal = expRep;

          } else if (repAmt < expRep) {

            pStatus = 'PART_PAID';

            overdueVal = expRep - repAmt;

          } else if (repAmt > expRep && expRep > 0) {

            pStatus = 'EXCESS';

          }

        }

        toInsert.add({

          'client_id': cid,

          'client_name': cname,

          'client_code': code,

          'loan_id': hasActiveLoan ? rawLoanId : null,

          'loan_product': m['loan_product'] ?? 'Standard Loan',

          'loan_repayment_amount': hasActiveLoan ? repAmt : 0.0,

          'savings_deposit_amount': savAmt,

          'expected_amount': hasActiveLoan ? expRep : 0.0,

          'payment_status': pStatus,

          'overdue_amount': overdueVal,

          'mark_not_paid': isNotPaid,

        });

      }

    }

    if (!isGroupMeetingToday && grpSavAmt > 0) {
      final hasRecoveryRep = toInsert.any((item) => ((item['loan_repayment_amount'] as num?)?.toDouble() ?? 0.0) > 0);
      if (!hasRecoveryRep) {
        _showNotification(
          'Off-meeting day (${groupMeetingDay ?? groupName}): Group savings may only be recorded alongside an overdue arrears recovery.',
          isSuccess: false,
        );
        return;
      }
    }

    if (toInsert.isEmpty && grpSavAmt == 0) {

      _showNotification('Please enter at least one repayment or savings deposit before reviewing.', isSuccess: false);

      return;

    }

    setState(() {

      _stagedTransactions = toInsert;

    });

    final isLateEntry = _canAuthorizeLateEntry(ref.read(authControllerProvider)) && ref.read(collectionsLateEntryProvider);

    _showAnimatedCollectionFlowModal(

      context: context,

      groupName: groupName,

      dateStr: dateStr,

      isOpen: isOpen,

      openReason: openReason,

      isLateEntry: isLateEntry,

    );

  }

  void _invalidateCollectionRelatedProviders() {
    ref.invalidate(collectionSheetFutureProvider);
    ref.invalidate(singleClientOptionsProvider);
    ref.invalidate(collectionsHistoryProvider);
    ref.invalidate(reversalOptionsProvider);
    ref.invalidate(coDashboardProvider);
    ref.invalidate(coCashbookDataProvider);
    ref.invalidate(portfolioDataProvider);
    ref.read(globalRefreshSignalProvider.notifier).state++;
  }

  /// Displays the 4-phase animated collection confirmation, posting, and receipt modal

  void _showAnimatedCollectionFlowModal({

    required BuildContext context,

    required String groupName,

    required String dateStr,

    required bool isOpen,

    required String openReason,

    required bool isLateEntry,

  }) {

    if (_isOpeningBatchModal) return;

    _isOpeningBatchModal = true;

    final grpSavAmt = double.tryParse(_grpSavingsCtrl.text.replaceAll(',', '').trim()) ?? 0.0;

    final isOnline = ref.read(isOnlineProvider);

    showGroupCollectionFlowSheet(

      context: context,

      groupName: groupName,

      dateStr: dateStr,

      isOpen: isOpen,

      openReason: openReason,

      isLateEntry: isLateEntry,

      stagedTransactions: List<Map<String, dynamic>>.from(_stagedTransactions),

      grpSavings: grpSavAmt,

      isOnline: isOnline,

      onConfirmPost: () => _executeBatchPost(groupName, dateStr),

      onDismissAndReset: (dialogCtx) {

        Navigator.of(dialogCtx).pop();

        setState(() {

          _stagedTransactions = [];

          _grpSavingsCtrl.clear();

          _memberRepaymentCtrls.clear();

          _memberSavingsCtrls.clear();

          _memberNotPaidFlags.clear();

          _expandedMemberCards.clear();

        });

        _invalidateCollectionRelatedProviders();

      },

      onViewHistory: (dialogCtx) {

        Navigator.of(dialogCtx).pop();

        setState(() {

          _stagedTransactions = [];

          ref.read(collectionsTabProvider.notifier).state = 1; // Tab 1: History

        });

        _invalidateCollectionRelatedProviders();

      },

    ).then((_) {

      if (mounted) _isOpeningBatchModal = false;

    });

  }

  /// Internal batch submission worker executing backend posting or offline queuing

  Future<Map<String, dynamic>> _executeBatchPost(String groupName, String dateStr) async {

    final grpSavAmt = double.tryParse(_grpSavingsCtrl.text.replaceAll(',', '').trim()) ?? 0.0;

    final isLateEntry = _canAuthorizeLateEntry(ref.read(authControllerProvider)) && ref.read(collectionsLateEntryProvider);
    final payload = {

      'group_name': groupName,

      'date': dateStr,

      'is_late_entry': isLateEntry,

      'group_savings_deposit': grpSavAmt,

      'group_savings_withdrawal': 0.0,

      'collections': _stagedTransactions,

    };

    final isOnline = ref.read(isOnlineProvider);
    final syncMgr = ref.read(offlineSyncManagerProvider);

    // Pre-generate stable idempotency key before transmission to ensure safe retry identity
    final batchKey = payload['idempotency_key']?.toString() ?? syncMgr.generateIdempotencyKey(groupName);
    payload['idempotency_key'] = batchKey;
    payload['batch_id'] = batchKey;

    if (!isOnline) {
      final offlineRes = await syncMgr.queueOfflineBatch(
        groupName: groupName,
        collectionDate: dateStr,
        payload: payload,
      );
      _invalidateCollectionRelatedProviders();
      return offlineRes;
    }

    try {
      final api = ref.read(coApiServiceProvider);
      final res = await api.submitBatchCollections(payload);
      _invalidateCollectionRelatedProviders();
      return res;
    } catch (e) {
      // Permanent errors (400, 401, 403, 422) must NEVER be queued or retried automatically
      if (ApiClient.isPermanentError(e)) {
        rethrow;
      }

      if (e is DioException) {
        // Network drop during response or timeout: Outcome is unknown. Attempt status recovery
        // unless it was an immediate connectionError where the request never reached the server.
        if (e.type != DioExceptionType.connectionError) {
          final client = ref.read(apiClientProvider);
          try {
            final statusCheck = await client.checkTransactionStatus(batchKey);
            if (statusCheck != null && statusCheck['status'] == 'Confirmed') {
              final body = statusCheck['response_body'] as Map<String, dynamic>? ?? {};
              _invalidateCollectionRelatedProviders();
              return body;
            }
          } catch (_) {}
        }

        // Enqueue into offline outbox preserving the EXACT original idempotency key
        final offlineRes = await syncMgr.queueOfflineBatch(
          groupName: groupName,
          collectionDate: dateStr,
          payload: payload,
        );
        _invalidateCollectionRelatedProviders();
        return offlineRes;
      }
      rethrow;
    }

  }

  /// Launches 4-phase animated confirmation flow modal for single client collection

  void _submitSingleClient(
    Map<String, dynamic> clientObj,
    String dateStr, [
    double expRep = 0.0,
    bool canPost = true,
    String openReason = 'Operations Suspended',
    bool isOffMeetingLocked = false,
    String lockReason = 'Off-meeting day — only overdue arrears recovery is permitted.',
    bool isOffMeetingRecovery = false,
    String repaymentCycle = 'Weekly',
  ]) {
    if (!canPost) {
      _showNotification(
        'Operations suspended ($openReason). Collections cannot be posted today.',
        isSuccess: false,
      );
      return;
    }

    final savVal = isOffMeetingLocked ? 0.0 : (double.tryParse(_scPersonalSavCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    final grpSavVal = isOffMeetingLocked ? 0.0 : (double.tryParse(_scGroupSavCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    final repVal = (isOffMeetingLocked || _scMarkNotPaid) ? 0.0 : (double.tryParse(_scLoanRepCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    final appVal = _scMarkNotPaid ? 0.0 : (double.tryParse(_scAppFeeCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    final pbVal = _scMarkNotPaid ? 0.0 : (double.tryParse(_scPbFeeCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    final miscVal = _scMarkNotPaid ? 0.0 : (double.tryParse(_scMiscFeeCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    final cfdVal = _scMarkNotPaid ? 0.0 : (double.tryParse(_scCfdFeeCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    final bonVal = _scMarkNotPaid ? 0.0 : (double.tryParse(_scBonusFeeCtrl.text.replaceAll(',', '').trim()) ?? 0.0);

    final rawTypedSav = double.tryParse(_scPersonalSavCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final rawTypedGrpSav = double.tryParse(_scGroupSavCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
    final rawTypedRep = double.tryParse(_scLoanRepCtrl.text.replaceAll(',', '').trim()) ?? 0.0;

    if (isOffMeetingLocked && (rawTypedSav > 0 || rawTypedGrpSav > 0 || rawTypedRep > 0 || _scMarkNotPaid)) {
      _showNotification(lockReason, isSuccess: false);
      return;
    }

    if (isOffMeetingRecovery) {
      if (_scMarkNotPaid) {
        _showNotification('Cannot mark a client as NOT PAID on an off-meeting day.', isSuccess: false);
        return;
      }
      if (repaymentCycle.trim().toLowerCase() == 'weekly' && (savVal > 0 || grpSavVal > 0) && repVal <= 0) {
        _showNotification(
          'On an off-meeting day, savings may only be recorded alongside an overdue loan arrears recovery payment.',
          isSuccess: false,
        );
        return;
      }
    }

    final hasSelectedLoan = _scSelectedLoanId != null && _scSelectedLoanId!.trim().isNotEmpty;

    if (!hasSelectedLoan && (repVal > 0 || _scMarkNotPaid)) {

      _showNotification('This client has no active loan and cannot record a loan repayment or unpaid mark. Record Savings or Fees instead.', isSuccess: false);

      return;

    }

    if (!_scMarkNotPaid && savVal == 0 && grpSavVal == 0 && repVal == 0 && appVal == 0 && pbVal == 0 && miscVal == 0 && cfdVal == 0 && bonVal == 0) {

      _showNotification(
        isOffMeetingLocked
            ? 'Off-meeting day restriction active. Enter Client Fees below or switch to an overdue client for arrears recovery.'
            : 'Please enter a Personal Savings Deposit, Group Savings Deposit, Loan Repayment, or Fee amount greater than ₦0.',
        isSuccess: false,
      );

      return;

    }

    _showAnimatedSingleClientFlowModal(

      context: context,

      clientObj: clientObj,

      dateStr: dateStr,

      expRep: expRep,

      savVal: savVal,

      grpSavVal: grpSavVal,

      repVal: repVal,

      appVal: appVal,

      pbVal: pbVal,

      miscVal: miscVal,

      cfdVal: cfdVal,

      bonVal: bonVal,

      isNotPaid: _scMarkNotPaid,

      note: _scMarkNotPaid ? 'Marked NOT PAID (Single Client Collection)' : _scNoteCtrl.text.trim(),

    );

  }

  /// Displays the 4-phase animated single client collection confirmation modal

  void _showAnimatedSingleClientFlowModal({

    required BuildContext context,

    required Map<String, dynamic> clientObj,

    required String dateStr,

    required double expRep,

    required double savVal,

    required double grpSavVal,

    required double repVal,

    required double appVal,

    required double pbVal,

    required double miscVal,

    required double cfdVal,

    required double bonVal,

    required bool isNotPaid,

    required String note,

  }) {

    if (_isOpeningSingleClientModal) return;

    _isOpeningSingleClientModal = true;

    final isOnline = ref.read(isOnlineProvider);

    final isLateEntry = _canAuthorizeLateEntry(ref.read(authControllerProvider)) && ref.read(collectionsLateEntryProvider);

    showSingleClientCollectionFlowSheet(

      context: context,

      clientObj: clientObj,

      dateStr: dateStr,

      loanId: _scSelectedLoanId,

      expRep: expRep,

      savVal: savVal,

      grpSavVal: grpSavVal,

      repVal: repVal,

      appVal: appVal,

      pbVal: pbVal,

      miscVal: miscVal,

      cfdVal: cfdVal,

      bonVal: bonVal,

      isNotPaid: isNotPaid,

      note: note,

      isOnline: isOnline,

      onConfirmPost: () async {
        final isOnline = ref.read(isOnlineProvider);
        final syncMgr = ref.read(offlineSyncManagerProvider);
        final api = ref.read(coApiServiceProvider);
        final authorizedLateEntry = _canAuthorizeLateEntry(ref.read(authControllerProvider)) && isLateEntry;
        final payload = {
          'client_id': clientObj['client_id'],
          'client_name': clientObj['client_name'],
          'group_id': clientObj['group_id'],
          'group_name': clientObj['group_name'],
          'loan_id': _scSelectedLoanId,
          'date': dateStr,
          'is_late_entry': authorizedLateEntry,
          'savings_deposit': savVal,
          'group_savings_deposit': grpSavVal,
          'loan_repayment': repVal,
          'app_fee': appVal,
          'passbook_fee': pbVal,
          'misc_fee': miscVal,
          'credit_form_damage': cfdVal,
          'bonus': bonVal,
          'note': note,
          'mark_not_paid': isNotPaid,
          'expected_amount': expRep,
        };

            final singleClientName = clientObj['client_name']?.toString() ?? 'Client';
            final singleKey = payload['idempotency_key']?.toString() ?? syncMgr.generateIdempotencyKey('SC_$singleClientName');
            payload['idempotency_key'] = singleKey;
            payload['batch_id'] = singleKey;

            if (!isOnline) {
              final offlineRes = await syncMgr.queueOfflineSingleCollection(
                clientName: singleClientName,
                collectionDate: dateStr,
                payload: payload,
              );
              _invalidateCollectionRelatedProviders();
              return offlineRes;
            }

            try {
              final res = await api.submitSingleCollection(payload);
              _invalidateCollectionRelatedProviders();
              return res;
            } catch (e) {
              // Permanent errors must NEVER be retried or queued
              if (ApiClient.isPermanentError(e)) {
                rethrow;
              }

              if (e is DioException) {
                if (e.type != DioExceptionType.connectionError) {
                  final client = ref.read(apiClientProvider);
                  try {
                    final statusCheck = await client.checkTransactionStatus(singleKey);
                    if (statusCheck != null && statusCheck['status'] == 'Confirmed') {
                      final body = statusCheck['response_body'] as Map<String, dynamic>? ?? {};
                      _invalidateCollectionRelatedProviders();
                      return body;
                    }
                  } catch (_) {}
                }

                final offlineRes = await syncMgr.queueOfflineSingleCollection(
                  clientName: singleClientName,
                  collectionDate: dateStr,
                  payload: payload,
                );
                _invalidateCollectionRelatedProviders();
                return offlineRes;
              }
              rethrow;
            }
          },
          onDismissAndReset: (dialogCtx) {

            Navigator.of(dialogCtx).pop();

            setState(() {

              _scPersonalSavCtrl.clear();

              _scGroupSavCtrl.clear();

              _scLoanRepCtrl.clear();

              _scAppFeeCtrl.clear();

              _scPbFeeCtrl.clear();

              _scMiscFeeCtrl.clear();

              _scCfdFeeCtrl.clear();

              _scBonusFeeCtrl.clear();

              _scNoteCtrl.clear();

              _scMarkNotPaid = false;

              _receiptData = null;

            });

            _invalidateCollectionRelatedProviders();

          },

          onViewHistory: (dialogCtx) {

            Navigator.of(dialogCtx).pop();

            setState(() {

              _scPersonalSavCtrl.clear();

              _scGroupSavCtrl.clear();

              _scLoanRepCtrl.clear();

              _scAppFeeCtrl.clear();

              _scPbFeeCtrl.clear();

              _scMiscFeeCtrl.clear();

              _scCfdFeeCtrl.clear();

              _scBonusFeeCtrl.clear();

              _scNoteCtrl.clear();

              _scMarkNotPaid = false;

              _receiptData = null;

              ref.read(collectionsTabProvider.notifier).state = 1;

            });

            _invalidateCollectionRelatedProviders();

          },

    ).then((_) {

      if (mounted) _isOpeningSingleClientModal = false;

    });

  }

  /// Submits reversal request to BM (app.py L7204)

  Future<void> _submitReversalRequest() async {

    final refId = _selectedReversalRefId;

    final reason = _revReasonCtrl.text.trim();

    if (refId == null || refId.isEmpty) {

      _showNotification('Please select a transaction to flag for reversal.', isSuccess: false);

      return;

    }

    if (reason.isEmpty) {

      _showNotification('Please provide a valid reason for the reversal.', isSuccess: false);

      return;

    }

    setState(() => _isSubmitting = true);

    try {

      final api = ref.read(coApiServiceProvider);

      final res = await api.requestRepaymentReversal({

        'record_id': refId,

        'record_type': _revCategory == 'Loan Repayments'
            ? 'Repayment'
            : (_revCategory == 'Savings Withdrawals' ? 'SavingsWithdrawal' : 'Savings Deposit'),

        'reason': reason,

      });

      final reqId = res['request_id']?.toString() ?? 'REQ';

      _showNotification('Reversal request submitted to Branch Manager for approval! (Ref: #${reqId.length > 8 ? reqId.substring(0, 8) : reqId})', isSuccess: true);

      _revReasonCtrl.clear();

      setState(() => _selectedReversalRefId = null);

      ref.invalidate(reversalRequestsProvider);

      ref.invalidate(reversalOptionsProvider);

      ref.invalidate(coDashboardProvider);

      ref.read(globalRefreshSignalProvider.notifier).state++;

    } catch (e) {

      _showNotification('Failed to submit reversal request: ${AppErrorDetails.from(e).message}', isSuccess: false);

    } finally {

      setState(() => _isSubmitting = false);

    }

  }

  // =========================================================================

  // MAIN BUILD

  // =========================================================================

  @override

  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final activeTab = ref.watch(collectionsTabProvider);

    return Stack(
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!IcareSpacing.isMobile(context)) ...[
              const IcareSectionHeader(
                title: 'Daily Collections',
              ),
              const SizedBox(height: 12),
            ],

            // Notification / Flash Alert Banner
            if (_statusBannerText != null) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: _isSuccessBanner ? tokens.successBg : tokens.dangerBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _isSuccessBanner ? tokens.successBorder : tokens.dangerBorder,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _isSuccessBanner ? Icons.check_circle_outline : Icons.error_outline,
                      color: _isSuccessBanner ? tokens.successDot : tokens.dangerDot,
                      size: 18,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _statusBannerText!,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: _isSuccessBanner ? tokens.successText : tokens.dangerText,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close, size: 16, color: tokens.textMuted),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () => setState(() => _statusBannerText = null),
                    ),
                  ],
                ),
              ),
            ],

            // 3. Primary Navigation Tabs
            _buildPrimaryTabs(activeTab),
            const SizedBox(height: 16),

            // 4. Tab Body Content
            if (activeTab == 0)
              _buildTab1RecordCollections()
            else if (activeTab == 1)
              _buildTab2HistoryAndAudit()
            else
              _buildTab3ErrorCorrection(),
          ],
        ),

        // Full Screen Posting Overlay with animated spinner & ledger commit status
        if (_isSubmitting)
          _buildFullScreenPostingOverlay(),
      ],
    );
  }

  /// Full-screen animated overlay shown when posting collections to General Ledger
  Widget _buildFullScreenPostingOverlay() {
    final tokens = IcareSurfaceTokens.of(context);
    return Positioned.fill(
      child: Container(
        color: const Color(0xD90F172A),
        child: Center(
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 24),
            padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 26),
            constraints: const BoxConstraints(maxWidth: 380),
            decoration: BoxDecoration(
              color: tokens.surfaceElevated,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: tokens.borderSubtle),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x33000000),
                  blurRadius: 28,
                  offset: Offset(0, 10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 68,
                  height: 68,
                  decoration: BoxDecoration(
                    color: tokens.brandSoftBg,
                    shape: BoxShape.circle,
                    border: Border.all(color: tokens.brandSoftBorder, width: 2),
                  ),
                  child: Center(
                    child: SizedBox(
                      width: 32,
                      height: 32,
                      child: CircularProgressIndicator(
                        strokeWidth: 3.5,
                        valueColor: AlwaysStoppedAnimation<Color>(tokens.brandAccent),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  'Posting Collections to Ledger',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    color: tokens.textPrimary,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Committing atomic journal entries to Primary Vault Cash and updating client balances...',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: tokens.textSecondary,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.lock_outline, size: 13, color: tokens.textSecondary),
                      const SizedBox(width: 6),
                      Text(
                        'Idempotency lock active • Do not close',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // =========================================================================
  // TOP CONTROL BAR & TABS
  // =========================================================================
  Widget _buildCompactOperationsBar({
    required String mode,
    required DateTime activeDate,
    required bool isLateEntry,
    required bool isMobile,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final modes = ['Group Collection Sheet', 'Single Client Quick Entry'];

    // 1. Sleek Mode Segmented Pill
    final modeSegment = Container(
      height: 36,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: isMobile ? MainAxisSize.max : MainAxisSize.min,
        children: modes.map((m) {
          final isSel = mode == m;
          final isGroup = m == 'Group Collection Sheet';
          final btn = InkWell(
            onTap: () {
              ref.read(collectionsModeProvider.notifier).state = m;
            },
            borderRadius: BorderRadius.circular(6),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: EdgeInsets.symmetric(horizontal: isMobile ? 8 : 12, vertical: 5),
              decoration: BoxDecoration(
                color: isSel ? tokens.brandPrimaryDark : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                boxShadow: isSel
                    ? const [
                        BoxShadow(
                          color: Color(0x140F172A),
                          blurRadius: 3,
                          offset: Offset(0, 1),
                        ),
                      ]
                    : null,
              ),
              child: Row(
                mainAxisSize: isMobile ? MainAxisSize.max : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    isGroup ? Icons.groups_rounded : Icons.person_rounded,
                    size: 14,
                    color: isSel ? const Color(0xFFA7F3D0) : tokens.textMuted,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      isGroup ? 'Group Sheet' : (isMobile ? 'Single' : 'Single Entry'),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isSel ? FontWeight.w700 : FontWeight.w600,
                        color: isSel ? Colors.white : tokens.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
          return isMobile ? Expanded(child: btn) : btn;
        }).toList(),
      ),
    );

    // 2. Ultra-Compact Unified Backdate / Date Pill
    Widget backdateWidget;
    if (isLateEntry) {
      backdateWidget = Container(
        height: 36,
        decoration: BoxDecoration(
          color: tokens.infoBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.infoBorder, width: 1.2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: () async {
                final now = DateTime.now();
                final firstDt = now.subtract(const Duration(days: 365));
                final safeInit = activeDate.isAfter(now)
                    ? now
                    : (activeDate.isBefore(firstDt) ? firstDt : activeDate);
                final picked = await showDatePicker(
                  context: context,
                  initialDate: safeInit,
                  firstDate: firstDt,
                  lastDate: now,
                );
                if (picked != null) {
                  ref.read(collectionsDateProvider.notifier).state = picked;
                }
              },
              borderRadius: const BorderRadius.horizontal(left: Radius.circular(8)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.edit_calendar_rounded, size: 14, color: tokens.infoText),
                    const SizedBox(width: 5),
                    Text(
                      DateFormat('dd MMM yyyy').format(activeDate),
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.infoText),
                    ),
                    const SizedBox(width: 2),
                    Icon(Icons.arrow_drop_down, size: 15, color: tokens.infoText),
                  ],
                ),
              ),
            ),
            Container(width: 1, height: 20, color: tokens.infoBorder),
            InkWell(
              onTap: () {
                ref.read(collectionsLateEntryProvider.notifier).state = false;
                ref.read(collectionsDateProvider.notifier).state = null;
              },
              borderRadius: const BorderRadius.horizontal(right: Radius.circular(8)),
              child: Tooltip(
                message: 'Reset backdated date to today',
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: Icon(Icons.close_rounded, size: 14, color: tokens.infoText),
                ),
              ),
            ),
          ],
        ),
      );
    } else {
      backdateWidget = InkWell(
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: DateTime.now().subtract(const Duration(days: 1)),
            firstDate: DateTime.now().subtract(const Duration(days: 365)),
            lastDate: DateTime.now(),
          );
          if (picked != null) {
            ref.read(collectionsLateEntryProvider.notifier).state = true;
            ref.read(collectionsDateProvider.notifier).state = picked;
          }
        },
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: tokens.surfaceSubtle,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: tokens.borderStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.history_rounded, size: 14, color: tokens.textMuted),
              const SizedBox(width: 5),
              Text(
                'Backdate Entry',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary),
              ),
            ],
          ),
        ),
      );
    }

    if (isMobile) {
      return Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: tokens.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: tokens.borderSubtle),
        ),
        child: Row(
          children: [
            Expanded(child: modeSegment),
            if (_canAuthorizeLateEntry(ref.watch(authControllerProvider))) ...[
              const SizedBox(width: 8),
              backdateWidget,
            ],
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: const [
          BoxShadow(
            color: Color(0x040F172A),
            blurRadius: 4,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Text(
                'Collection Mode:',
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
              ),
              const SizedBox(width: 10),
              modeSegment,
            ],
          ),
          if (_canAuthorizeLateEntry(ref.watch(authControllerProvider))) backdateWidget,
        ],
      ),
    );
  }

  Widget _buildPrimaryTabs(int activeTab) {
    final tokens = IcareSurfaceTokens.of(context);
    final tabs = [
      {'label': 'Record Collections', 'icon': Icons.edit_note_rounded},
      {'label': 'Collection History & Audit', 'icon': Icons.receipt_long_outlined},
      {'label': 'Error Correction & Reversals', 'icon': Icons.rule_folder_outlined},
    ];

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const BouncingScrollPhysics(),
        child: Row(
          children: List.generate(tabs.length, (idx) {
            final isSel = activeTab == idx;
            final item = tabs[idx];
            return Padding(
              padding: const EdgeInsets.only(right: 4),
              child: InkWell(
                onTap: () => ref.read(collectionsTabProvider.notifier).state = idx,
                borderRadius: BorderRadius.circular(8),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: isSel ? tokens.brandPrimaryDark : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: isSel
                        ? const [
                            BoxShadow(
                              color: Color(0x140F172A),
                              blurRadius: 4,
                              offset: Offset(0, 1),
                            ),
                          ]
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        item['icon'] as IconData,
                        size: 15,
                        color: isSel ? const Color(0xFFA7F3D0) : tokens.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        item['label'] as String,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: isSel ? FontWeight.w700 : FontWeight.w600,
                          color: isSel ? Colors.white : tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }

  // =========================================================================
  // TAB 1: RECORD COLLECTIONS
  // =========================================================================
  Widget _buildTab1RecordCollections() {
    final mode = ref.watch(collectionsModeProvider);
    final activeDate = ref.watch(effectiveCollectionsDateProvider);
    final isLateEntry = ref.watch(collectionsLateEntryProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_receiptData != null) ...[
          _buildPersistentReceiptCard(),
          const SizedBox(height: 16),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final isMobile = IcareSpacing.isMobile(context);
            return _buildCompactOperationsBar(
              mode: mode,
              activeDate: activeDate,
              isLateEntry: isLateEntry,
              isMobile: isMobile,
            );
          },
        ),
        const SizedBox(height: 14),
        if (mode == 'Group Collection Sheet')
          _buildGroupCollectionSheetMode()
        else
          _buildSingleClientQuickEntryMode(),
      ],
    );
  }

  // =========================================================================
  // PERSISTENT RECEIPT CONFIRMATION CARD
  // =========================================================================
  Widget _buildPersistentReceiptCard() {
    final tokens = IcareSurfaceTokens.of(context);
    final r = _receiptData!;
    final batchId = r['batch_id']?.toString() ?? 'N/A';
    final groupName = r['group_name']?.toString() ?? 'N/A';
    final officer = r['officer']?.toString() ?? 'Credit Officer';
    final branch = r['branch']?.toString() ?? '';
    final recordedAt = r['timestamp']?.toString() ?? DateFormat('dd MMM yyyy, hh:mm a').format(DateTime.now());
    final totalCash = (r['total_cash'] as num?)?.toDouble() ?? 0.0;
    final totalRep = (r['total_repayment'] as num?)?.toDouble() ?? 0.0;
    final totalSav = (r['total_savings'] as num?)?.toDouble() ?? 0.0;
    final totalRecs = r['total_submitted'] ?? 0;
    final alreadySaved = (r['already_saved'] as num?)?.toInt() ?? 0;
    final items = (r['items'] as List<dynamic>?) ?? [];
    final String dStr = r['date'] ?? DateFormat('yyyy-MM-dd').format(DateTime.now());
    final String ofcStr = '$officer ($branch)';
    final String totStr = CurrencyFormatter.formatNaira(totalCash, showDecimals: true);
    final String repStr = CurrencyFormatter.formatNaira(totalRep, showDecimals: true);
    final String savStr = CurrencyFormatter.formatNaira(totalSav, showDecimals: true);
    final isOfflineQueued = r['status'] == 'QUEUED_LOCAL' || r['watermark'] != null;

    final whatsappText = isOfflineQueued ? '''

ICARE FIELD COLLECTION RECEIPT (OFFLINE)

Batch ID: $batchId

Group: $groupName

Date: $dStr | Time: $recordedAt

Officer: $ofcStr

Total Collected: $totStr

- Loan Repayments: $repStr

- Savings Deposits: $savStr

Records: $totalRecs

Status: PENDING SERVER SYNCHRONIZATION (NOT YET POSTED TO LEDGER)''' : '''

ICARE COLLECTION RECEIPT

Batch ID: $batchId

Group: $groupName

Date: $dStr | Time: $recordedAt

Officer: $ofcStr

Total Collected: $totStr

- Loan Repayments: $repStr

- Savings Deposits: $savStr

Records: $totalRecs

Status: CONFIRMED & POSTED TO LEDGER''';

    final screenWidth = MediaQuery.of(context).size.width;
    final isMobile = screenWidth < 600;

    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isOfflineQueued ? tokens.warningDot : tokens.brandAccent,
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: (isOfflineQueued ? tokens.warningDot : tokens.brandAccent).withValues(alpha: 0.08),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header Banner
          Container(
            padding: EdgeInsets.all(isMobile ? 14 : 20),
            decoration: BoxDecoration(
              color: isOfflineQueued ? tokens.warningBg : tokens.successBg,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(14),
                topRight: Radius.circular(14),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isOfflineQueued ? tokens.warningBg : tokens.successBg,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isOfflineQueued ? tokens.warningBorder : tokens.successBorder,
                      width: 1.5,
                    ),
                  ),
                  child: Icon(
                    isOfflineQueued ? Icons.cloud_upload_outlined : Icons.check_circle_outline,
                    color: isOfflineQueued ? tokens.warningDot : tokens.successDot,
                    size: isMobile ? 22 : 28,
                  ),
                ),
                SizedBox(width: isMobile ? 10 : 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isOfflineQueued
                            ? 'COLLECTION QUEUED LOCALLY (PENDING SYNC)'
                            : 'COLLECTION POSTED & CONFIRMED IN GENERAL LEDGER',
                        style: TextStyle(
                          fontSize: isMobile ? 13.5 : 16,
                          fontWeight: FontWeight.w800,
                          color: isOfflineQueued ? tokens.warningText : tokens.successText,
                          letterSpacing: 0.1,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        isOfflineQueued
                            ? 'Batch stored in local outbox on device. Final ledger posting to Primary Vault Cash will occur upon network synchronization.'
                            : 'All member repayments and savings deposits have been committed to the ledger with physical cash recorded in Primary Vault Cash.',
                        style: TextStyle(
                          fontSize: isMobile ? 11.5 : 12.5,
                          color: isOfflineQueued ? tokens.warningText : tokens.successText,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: isOfflineQueued ? tokens.warningBorder : tokens.successBorder),

          // Metadata Grid
          Padding(
            padding: EdgeInsets.all(isMobile ? 12 : 16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final m1 = _buildReceiptMetaItem('Batch Reference', batchId, isCopyable: true);
                final m2 = _buildReceiptMetaItem('Group / Source', groupName);
                final m3 = _buildReceiptMetaItem('Officer / Branch', ofcStr);
                final m4 = _buildReceiptMetaItem('Recorded At', recordedAt);
                if (IcareSpacing.isMobile(context)) {
                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: m1),
                          const SizedBox(width: 10),
                          Expanded(child: m2),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(child: m3),
                          const SizedBox(width: 10),
                          Expanded(child: m4),
                        ],
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: m1),
                    const SizedBox(width: 12),
                    Expanded(child: m2),
                    const SizedBox(width: 12),
                    Expanded(child: m3),
                    const SizedBox(width: 12),
                    Expanded(child: m4),
                  ],
                );
              },
            ),
          ),
          Divider(height: 1, color: tokens.borderSubtle),

          // 4 Executive KPI Summary Cards
          Padding(
            padding: EdgeInsets.all(isMobile ? 12 : 16),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final c1 = _buildReceiptKpiCard('Total Cash Collected', CurrencyFormatter.formatNaira(totalCash, showDecimals: true), tokens.brandAccent, isHero: true);
                final c2 = _buildReceiptKpiCard('Loan Repayments', CurrencyFormatter.formatNaira(totalRep, showDecimals: true), tokens.infoDot);
                final c3 = _buildReceiptKpiCard('Savings Deposits', CurrencyFormatter.formatNaira(totalSav, showDecimals: true), tokens.brandPrimary);
                final c4 = _buildReceiptKpiCard('Members Accounted', '$totalRecs records', tokens.textSecondary);
                if (w < 600) {
                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: c1),
                          const SizedBox(width: 8),
                          Expanded(child: c2),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(child: c3),
                          const SizedBox(width: 8),
                          Expanded(child: c4),
                        ],
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    Expanded(child: c1),
                    const SizedBox(width: 12),
                    Expanded(child: c2),
                    const SizedBox(width: 12),
                    Expanded(child: c3),
                    const SizedBox(width: 12),
                    Expanded(child: c4),
                  ],
                );
              },
            ),
          ),
          if (alreadySaved > 0) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: tokens.infoBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.infoBorder),
                ),
                child: Row(
                  children: [
                    Icon(Icons.shield_outlined, size: 16, color: tokens.infoText),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Idempotency Protection Active: $alreadySaved records were safely identified from an earlier network attempt and skipped to guarantee zero duplicate postings.',
                        style: TextStyle(fontSize: 12, color: tokens.infoText, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],

          // Itemized Expander Table

          if (items.isNotEmpty) ...[

            Material(

              color: Colors.transparent,

              child: Theme(

                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),

                child: ExpansionTile(

                initiallyExpanded: true,

                title: Text(

                  'View Itemized Member Verification Breakdown',

                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.successText),

                ),

                children: [

                  Container(

                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),

                    decoration: BoxDecoration(

                      color: tokens.surfaceElevated,

                      borderRadius: BorderRadius.circular(10),

                      border: Border.all(color: tokens.borderSubtle),

                    ),

                    child: CoControlledHorizontalScroll(

                      child: ConstrainedBox(

                        constraints: const BoxConstraints(minWidth: 550),

                        child: Table(

                          border: TableBorder.all(color: tokens.borderSubtle),

                          columnWidths: const {

                            0: FlexColumnWidth(2.2),

                            1: FlexColumnWidth(1.4),

                            2: FlexColumnWidth(1.4),

                            3: FlexColumnWidth(1.2),

                          },

                          children: [

                            TableRow(

                              decoration: BoxDecoration(color: tokens.surfaceSubtle),

                              children: [

                                Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text('Client / Member', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                                Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text('Repayment (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                                Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text('Savings (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                                Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text('Posting Status', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                              ],

                            ),

                            ...items.map((it) {

                              final cName = it['client']?.toString() ?? 'Member';

                              final rep = (it['repayment'] as num?)?.toDouble() ?? 0.0;

                              final sav = (it['savings'] as num?)?.toDouble() ?? 0.0;

                              final stat = it['status']?.toString() ?? 'UNRECORDED';

                              return TableRow(

                                children: [

                                  Padding(

                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),

                                    child: Text(cName, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textPrimary), softWrap: true),

                                  ),

                                  Padding(

                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),

                                    child: Text(rep > 0 ? CurrencyFormatter.formatNaira(rep, showDecimals: true) : '—', style: coTabularStyle(fontSize: 12, color: tokens.textPrimary)),

                                  ),

                                  Padding(

                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),

                                    child: Text(sav > 0 ? CurrencyFormatter.formatNaira(sav, showDecimals: true) : '—', style: coTabularStyle(fontSize: 12, color: tokens.textPrimary)),

                                  ),

                                  Padding(

                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),

                                    child: Container(

                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),

                                      decoration: BoxDecoration(color: tokens.successBg, borderRadius: BorderRadius.circular(4), border: Border.all(color: tokens.successBorder)),

                                      child: Text(stat, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: tokens.successText), textAlign: TextAlign.center),

                                    ),

                                  ),

                                ],

                              );

                            }),

                          ],

                        ),

                      ),

                    ),

                  ),

                ],

              ),

            ),

            ),

          ],

          // Formatted WhatsApp Receipt Expander

          Material(

            color: Colors.transparent,

            child: Theme(

              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),

              child: ExpansionTile(

              title: Text(

                'View / Copy WhatsApp Summary',

                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.successText),

              ),

              children: [

                Container(

                  margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),

                  padding: EdgeInsets.all(isMobile ? 12 : 14),

                  decoration: BoxDecoration(

                    color: const Color(0xFF0F172A),

                    borderRadius: BorderRadius.circular(10),

                    border: tokens.isDark ? Border.all(color: tokens.borderSubtle) : null,

                  ),

                  child: Column(

                    crossAxisAlignment: CrossAxisAlignment.start,

                    children: [

                      Row(

                        mainAxisAlignment: MainAxisAlignment.spaceBetween,

                        children: [

                          const Text('Official WhatsApp Digital Receipt', style: TextStyle(color: Color(0xFF94A3B8), fontSize: 12, fontWeight: FontWeight.w600)),

                          TextButton.icon(

                            icon: const Icon(Icons.copy, size: 14, color: Color(0xFF10B981)),

                            label: const Text('Copy Receipt', style: TextStyle(color: Color(0xFF10B981), fontSize: 12, fontWeight: FontWeight.w700)),

                            style: TextButton.styleFrom(

                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),

                              minimumSize: Size.zero,

                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,

                            ),

                            onPressed: () {

                              Clipboard.setData(ClipboardData(text: whatsappText));

                              ScaffoldMessenger.of(context).showSnackBar(

                                const SnackBar(content: Text('WhatsApp receipt copied to clipboard!'), duration: Duration(seconds: 2)),

                              );

                            },

                          ),

                        ],

                      ),

                      const SizedBox(height: 8),

                      SelectableText(

                        whatsappText,

                        style: coTabularStyle(fontSize: 12, fontWeight: FontWeight.w500, color: const Color(0xFFF1F5F9), height: 1.4),

                      ),

                    ],

                  ),

                ),

              ],

            ),

          ),

          ),

          // Return / Record Next Group Actions

          Padding(

            padding: EdgeInsets.fromLTRB(16, 0, 16, isMobile ? 14 : 20),

            child: LayoutBuilder(

              builder: (context, constraints) {

                final isCompact = IcareSpacing.isMobile(context);

                final nextBtn = SizedBox(

                  height: 46,

                  child: ElevatedButton.icon(

                    onPressed: () {

                      setState(() {

                        _receiptData = null;

                        _grpSavingsCtrl.clear();

                        _memberRepaymentCtrls.clear();

                        _memberSavingsCtrls.clear();

                        _memberNotPaidFlags.clear();

                      });

                    },

                    icon: const Icon(Icons.refresh, size: 18),

                    label: const Text(

                      'Record Next Group / Return',

                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),

                    ),

                    style: ElevatedButton.styleFrom(

                      backgroundColor: tokens.isDark ? tokens.brandPrimaryDark : tokens.brandPrimary,

                      foregroundColor: Colors.white,

                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),

                      elevation: 1,

                    ),

                  ),

                );

                final historyBtn = SizedBox(

                  height: 46,

                  child: OutlinedButton.icon(

                    onPressed: () {

                      setState(() {

                        _receiptData = null;

                      });

                      ref.read(collectionsTabProvider.notifier).state = 1;

                    },

                    icon: const Icon(Icons.history, size: 18),

                    label: const Text(

                      'View in History & Audit',

                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),

                    ),

                    style: OutlinedButton.styleFrom(

                      foregroundColor: tokens.textSecondary,

                      side: BorderSide(color: tokens.borderStrong, width: 1.2),

                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),

                    ),

                  ),

                );

                if (isCompact) {

                  return Column(

                    crossAxisAlignment: CrossAxisAlignment.stretch,

                    children: [

                      nextBtn,

                      const SizedBox(height: 10),

                      historyBtn,

                    ],

                  );

                }

                return Row(

                  children: [

                    Expanded(child: nextBtn),

                    const SizedBox(width: 12),

                    Expanded(child: historyBtn),

                  ],

                );

              },

            ),

          ),

        ],

      ),

    );

  }

  Widget _buildReceiptMetaItem(String label, String value, {bool isCopyable = false}) {

    final tokens = IcareSurfaceTokens.of(context);

    return Container(

      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),

      decoration: BoxDecoration(

        color: tokens.surfaceSubtle,

        borderRadius: BorderRadius.circular(8),

        border: Border.all(color: tokens.borderSubtle),

      ),

      child: Column(

        crossAxisAlignment: CrossAxisAlignment.start,

        children: [

          Text(

            label,

            style: TextStyle(fontSize: 10.5, color: tokens.textMuted, fontWeight: FontWeight.w600),

            maxLines: 1,

            overflow: TextOverflow.ellipsis,

          ),

          const SizedBox(height: 2),

          Row(

            children: [

              Expanded(

                child: Text(

                  value,

                  style: TextStyle(fontSize: 12.5, color: tokens.textPrimary, fontWeight: FontWeight.w700),

                  maxLines: 1,

                  overflow: TextOverflow.ellipsis,

                ),

              ),

              if (isCopyable) ...[

                const SizedBox(width: 4),

                InkWell(

                  onTap: () {

                    Clipboard.setData(ClipboardData(text: value));

                    ScaffoldMessenger.of(context).showSnackBar(

                      SnackBar(content: Text('$label copied to clipboard!'), duration: const Duration(seconds: 1)),

                    );

                  },

                  child: Icon(Icons.copy, size: 14, color: tokens.textMuted),

                ),

              ],

            ],

          ),

        ],

      ),

    );

  }

  Widget _buildReceiptKpiCard(String label, String value, Color valueColor, {bool isHero = false}) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border(
          top: BorderSide(color: valueColor, width: 3),
          left: BorderSide(color: isHero ? tokens.brandSoftBorder : tokens.borderSubtle),
          right: BorderSide(color: isHero ? tokens.brandSoftBorder : tokens.borderSubtle),
          bottom: BorderSide(color: isHero ? tokens.brandSoftBorder : tokens.borderSubtle),
        ),
        boxShadow: const [
          BoxShadow(color: Color(0x060F172A), blurRadius: 4, offset: Offset(0, 1)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: tokens.textMuted, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: coTabularStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPulseKpiCard(
    String label,
    String value,
    String subtitle, {
    Color? accentColor,
    bool isAlert = false,
    IconData? icon,
  }) {
    final tokens = IcareSurfaceTokens.of(context);
    final effectiveColor = isAlert ? tokens.dangerText : (accentColor ?? tokens.infoDot);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      decoration: BoxDecoration(
        color: isAlert ? tokens.dangerBg : tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isAlert ? tokens.dangerBorder : tokens.borderSubtle,
          width: 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x060F172A),
            blurRadius: 4,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                    color: isAlert ? tokens.dangerText : tokens.textMuted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (icon != null) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: effectiveColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Icon(icon, size: 12, color: effectiveColor),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: isAlert ? tokens.dangerText : tokens.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 11,
              color: isAlert ? tokens.dangerText : tokens.textMuted,
              fontWeight: FontWeight.w500,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // MODE 1: GROUP COLLECTION SHEET
  // =========================================================================
  Widget _buildGroupCollectionSheetMode() {
    final tokens = IcareSurfaceTokens.of(context);
    final sheetAsync = ref.watch(collectionSheetFutureProvider);
    final selectedDate = ref.watch(effectiveCollectionsDateProvider);
    final dateStr = DateFormat('yyyy-MM-dd').format(selectedDate);

    return sheetAsync.when(
      loading: () => const IcareFormSkeleton(fieldCount: 5),
      error: (err, _) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: tokens.dangerBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.dangerBorder),
        ),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: tokens.dangerDot, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Error loading collection sheet: ${AppErrorDetails.from(err).message}',
                style: TextStyle(color: tokens.dangerText, fontSize: 13),
              ),
            ),
          ],
        ),
      ),
      data: (sheetData) {
        final availableGroups = (sheetData['available_groups'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? ['Ungrouped'];
        final currentGroup = sheetData['group_name']?.toString() ?? availableGroups.first;
        final meetingDay = sheetData['meeting_day']?.toString() ?? DateFormat('EEEE').format(selectedDate);
        final isOpen = sheetData['is_open'] == true;
        final openReason = sheetData['open_reason']?.toString() ?? 'Closed';
        final grpSavingsBal = (sheetData['group_savings_balance'] as num?)?.toDouble() ?? 0.0;
        final members = (sheetData['members'] as List<dynamic>?) ?? [];
        final groupMeetingDay = sheetData['group_meeting_day']?.toString().trim();
        final isGroupMeetingToday = sheetData['is_group_meeting_today'] != false;
        final overdueMembers = members.where((m) =>
            m['has_overdue'] == true ||
            ((m['overdue_arrears'] as num?)?.toDouble() ?? 0.0) > 0 ||
            m['can_record_off_meeting_recovery'] == true).toList();
        final allMembersLocked = members.isNotEmpty && members.every((m) => m['is_off_meeting_locked'] == true);
        final isGroupSavingsLocked = !isGroupMeetingToday && overdueMembers.isEmpty && allMembersLocked;
        final displayedMembers = _groupOverdueOnlyFilter ? overdueMembers : members;
        final nextScopeKey = '$currentGroup::$dateStr';

        if (_lastSheetCtrlScopeKey.isNotEmpty && _lastSheetCtrlScopeKey != nextScopeKey) {
          for (final c in _memberRepaymentCtrls.values) {
            c.dispose();
          }
          for (final c in _memberSavingsCtrls.values) {
            c.dispose();
          }
          _memberRepaymentCtrls.clear();
          _memberSavingsCtrls.clear();
          _memberNotPaidFlags.clear();
          _grpSavingsCtrl.clear();
          _stagedTransactions = [];
        }
        _lastSheetCtrlScopeKey = nextScopeKey;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Group Selection Card & Meeting Day
            Container(
              padding: EdgeInsets.all(IcareSpacing.isMobile(context) ? 10 : 16),
              decoration: BoxDecoration(
                color: tokens.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isMobile = IcareSpacing.isMobile(context);
                  if (isMobile) {
                    return Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            isExpanded: true,
                            value: availableGroups.contains(currentGroup) ? currentGroup : availableGroups.first,
                            dropdownColor: tokens.surfaceElevated,
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                            decoration: InputDecoration(
                              isDense: true,
                              filled: true,
                              fillColor: tokens.surfaceSubtle,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                              enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                            ),
                            items: availableGroups.map((g) => DropdownMenuItem(value: g, child: Text(g, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary), overflow: TextOverflow.ellipsis))).toList(),
                            onChanged: (val) {
                              if (val != null) {
                                ref.read(collectionsSelectedGroupProvider.notifier).state = val;
                                setState(() {
                                  _expandedMemberCards.clear();
                                  _groupOverdueOnlyFilter = false;
                                });
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
                          decoration: BoxDecoration(
                            color: (!isGroupMeetingToday && groupMeetingDay != null && groupMeetingDay.isNotEmpty)
                                ? tokens.warningBg
                                : tokens.surfaceSubtle,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: (!isGroupMeetingToday && groupMeetingDay != null && groupMeetingDay.isNotEmpty)
                                  ? tokens.warningBorder
                                  : tokens.borderSubtle,
                            ),
                          ),
                          child: Text(
                            (groupMeetingDay != null && groupMeetingDay.isNotEmpty && !isGroupMeetingToday)
                                ? 'Off-Day · $groupMeetingDay'
                                : DateFormat('EEE, d MMM').format(selectedDate),
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: (!isGroupMeetingToday && groupMeetingDay != null && groupMeetingDay.isNotEmpty)
                                  ? tokens.warningText
                                  : tokens.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Select Solidarity Group', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary)),
                            const SizedBox(height: 6),
                            DropdownButtonFormField<String>(
                              isExpanded: true,
                              value: availableGroups.contains(currentGroup) ? currentGroup : availableGroups.first,
                              dropdownColor: tokens.surfaceElevated,
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                              decoration: InputDecoration(
                                filled: true,
                                fillColor: tokens.surfaceSubtle,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                                enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                              ),
                              items: availableGroups.map((g) => DropdownMenuItem(value: g, child: Text(g, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary), overflow: TextOverflow.ellipsis))).toList(),
                              onChanged: (val) {
                                if (val != null) {
                                  ref.read(collectionsSelectedGroupProvider.notifier).state = val;
                                  setState(() {
                                    _expandedMemberCards.clear();
                                    _groupOverdueOnlyFilter = false;
                                  });
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Meeting Day', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary)),
                            const SizedBox(height: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                              decoration: BoxDecoration(
                                color: tokens.surfaceSubtle,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: tokens.borderStrong),
                              ),
                              child: Text(
                                (groupMeetingDay != null && groupMeetingDay.isNotEmpty && !isGroupMeetingToday)
                                    ? '$meetingDay (${DateFormat('dd MMM').format(selectedDate)}) • Meets $groupMeetingDay'
                                    : '$meetingDay (${DateFormat('dd MMM').format(selectedDate)})',
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            if (!isGroupMeetingToday && groupMeetingDay != null && groupMeetingDay.isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: EdgeInsets.symmetric(
                  horizontal: IcareSpacing.isMobile(context) ? 11 : 14,
                  vertical: IcareSpacing.isMobile(context) ? 9 : 11,
                ),
                decoration: BoxDecoration(
                  color: overdueMembers.isNotEmpty ? tokens.warningBg : tokens.dangerBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: overdueMembers.isNotEmpty ? tokens.warningBorder : tokens.dangerBorder),
                ),
                child: Row(
                  crossAxisAlignment: IcareSpacing.isMobile(context) ? CrossAxisAlignment.center : CrossAxisAlignment.start,
                  children: [
                    Icon(
                      overdueMembers.isNotEmpty ? Icons.event_busy_outlined : Icons.lock_outline_rounded,
                      size: IcareSpacing.isMobile(context) ? 16 : 18,
                      color: overdueMembers.isNotEmpty ? tokens.warningDot : tokens.dangerDot,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        IcareSpacing.isMobile(context)
                            ? (overdueMembers.isNotEmpty
                                ? 'Off-meeting · ${overdueMembers.length} arrears open'
                                : 'Off-meeting · Locked until $groupMeetingDay')
                            : (overdueMembers.isNotEmpty
                                ? 'Off-Meeting Day (Group meets $groupMeetingDay) — ${overdueMembers.length} member(s) have overdue arrears open for recovery alongside flexible savings. Non-overdue members remain locked until $groupMeetingDay.'
                                : 'Off-Meeting Day (Group meets $groupMeetingDay) — No overdue arrears to recover today. All repayment and savings inputs are locked until $groupMeetingDay.'),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: overdueMembers.isNotEmpty ? tokens.warningText : tokens.dangerText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),

            // Communal Group Savings Row
            Container(
              padding: EdgeInsets.all(IcareSpacing.isMobile(context) ? 12 : 16),
              decoration: BoxDecoration(
                color: tokens.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.borderSubtle),
                boxShadow: const [
                  BoxShadow(color: Color(0x060F172A), blurRadius: 4, offset: Offset(0, 1)),
                ],
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isMobile = IcareSpacing.isMobile(context);
                  final headerSection = Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: tokens.brandSoftBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: tokens.brandSoftBorder),
                        ),
                        child: Icon(Icons.account_balance_outlined, size: 18, color: tokens.brandSoftText),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Group Communal Savings',
                                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: tokens.brandSoftBg,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text('Reserve', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.brandSoftText)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              isMobile
                                  ? 'Reserve: ${CurrencyFormatter.formatNaira(grpSavingsBal)}'
                                  : 'Available Vault Reserve: ${CurrencyFormatter.formatNaira(grpSavingsBal)}',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.brandAccent, fontFeatures: const [FontFeature.tabularFigures()]),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                  final inputField = SizedBox(
                    width: isMobile ? double.infinity : 240,
                    child: TextField(
                      controller: _grpSavingsCtrl,
                      enabled: !isGroupSavingsLocked && isOpen,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: TextStyle(color: isGroupSavingsLocked ? tokens.textMuted : tokens.textPrimary),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: isGroupSavingsLocked ? tokens.surfaceElevated : tokens.surfaceSubtle,
                        labelText: 'Group Savings (₦)',
                        hintText: isGroupSavingsLocked ? 'Locked until ${groupMeetingDay ?? "meeting"}' : '0',
                        helperText: (!isMobile && !isGroupMeetingToday && !isGroupSavingsLocked)
                            ? 'Optional alongside member arrears recovery'
                            : null,
                        helperMaxLines: 2,
                        helperStyle: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                        prefixIcon: Icon(Icons.payments_outlined, size: 16, color: tokens.textMuted),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                        disabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandAccent, width: 1.5)),
                      ),
                    ),
                  );
                  if (isMobile) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        headerSection,
                        const SizedBox(height: 12),
                        inputField,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: headerSection),
                      const SizedBox(width: 16),
                      inputField,
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 16),

            // Group Meeting Pulse Bar
            Builder(
              builder: (context) {
                final totalExpRep = members.fold<double>(0.0, (acc, m) => acc + ((m['expected_repayment'] as num?)?.toDouble() ?? 0.0));
                final totalArrears = members.fold<double>(0.0, (acc, m) => acc + ((m['overdue_arrears'] as num?)?.toDouble() ?? 0.0));
                final payingCount = members.where((m) => ((m['expected_repayment'] as num?)?.toDouble() ?? 0.0) > 0).length;
                final p1 = _buildPulseKpiCard('Expected Repayment', CurrencyFormatter.formatNaira(totalExpRep), '$payingCount Members Due', accentColor: tokens.brandAccent, icon: Icons.event_note_outlined);
                final p2 = _buildPulseKpiCard('Overdue Arrears', CurrencyFormatter.formatNaira(totalArrears), totalArrears > 0 ? 'Action Needed' : 'None in Group', accentColor: tokens.dangerText, isAlert: totalArrears > 0, icon: Icons.warning_amber_rounded);
                final p3 = _buildPulseKpiCard('Communal Savings', CurrencyFormatter.formatNaira(grpSavingsBal), 'Group Reserve Fund', accentColor: tokens.infoDot, icon: Icons.savings_outlined);
                final p4 = _buildPulseKpiCard('Group Size', '${members.length} Members', 'Active in Meeting', accentColor: tokens.textSecondary, icon: Icons.groups_outlined);
                return LayoutBuilder(
                  builder: (context, constraints) {
                    if (constraints.maxWidth >= 800) {
                      return IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(child: p1),
                            const SizedBox(width: 10),
                            Expanded(child: p2),
                            const SizedBox(width: 10),
                            Expanded(child: p3),
                            const SizedBox(width: 10),
                            Expanded(child: p4),
                          ],
                        ),
                      );
                    }
                    return Column(
                      children: [
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: p1),
                              const SizedBox(width: 10),
                              Expanded(child: p2),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: p3),
                              const SizedBox(width: 10),
                              Expanded(child: p4),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                );
              },
            ),
            const SizedBox(height: 16),

            // Section Header, Overdue Quick Filter Chip & Expand Toggle
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Members in $currentGroup (${members.length})',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                ),

                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    InkWell(
                      onTap: () {
                        setState(() {
                          _groupOverdueOnlyFilter = !_groupOverdueOnlyFilter;
                        });
                      },
                      borderRadius: BorderRadius.circular(18),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: _groupOverdueOnlyFilter ? tokens.warningBg : tokens.surfaceSubtle,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: _groupOverdueOnlyFilter ? tokens.warningDot : tokens.borderStrong,
                            width: _groupOverdueOnlyFilter ? 1.4 : 1.0,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.filter_list_rounded,
                              size: 14,
                              color: _groupOverdueOnlyFilter ? tokens.warningText : tokens.textSecondary,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                'Overdue / Recovery (${overdueMembers.length})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: _groupOverdueOnlyFilter ? FontWeight.w700 : FontWeight.w600,
                                  color: _groupOverdueOnlyFilter ? tokens.warningText : tokens.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Checkbox(
                          value: _expandAllMembers,
                          activeColor: tokens.brandAccent,
                          onChanged: (val) {
                            final nextVal = val == true;
                            setState(() {
                              _expandAllMembers = nextVal;
                              for (final m in displayedMembers) {
                                final cid = m['client_id']?.toString() ?? '';
                                if (cid.isNotEmpty) {
                                  _expandedMemberCards[cid] = nextVal;
                                }
                              }
                            });
                          },
                        ),
                        Text('Expand All Members', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.textSecondary)),
                      ],
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),

            // Empty State Check
            if (displayedMembers.isEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(32),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Center(
                  child: Column(
                    children: [
                      Icon(Icons.people_outline, size: 36, color: tokens.textMuted),
                      const SizedBox(height: 8),
                      Text(
                        _groupOverdueOnlyFilter
                            ? 'No members with overdue arrears in this group.'
                            : 'No active members in this group.',
                        style: TextStyle(color: tokens.textMuted, fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
            ] else ...[
              // Live Collection Progress Dock
              Builder(
                builder: (context) {
                  double liveRep = 0.0;
                  double liveSav = isGroupSavingsLocked ? 0.0 : (double.tryParse(_grpSavingsCtrl.text.replaceAll(',', '').trim()) ?? 0.0);
                  int accountedCount = 0;
                  int alreadyRecordedCount = 0;
                  double alreadyRecordedTotal = 0.0;

                  for (final m in members) {
                    final tTot = (m['today_collected_total'] as num?)?.toDouble() ?? 0.0;
                    final tStat = m['today_status']?.toString();
                    if (tTot > 0 || tStat == 'PAID' || tStat == 'NOT_PAID') {
                      alreadyRecordedCount++;
                      alreadyRecordedTotal += tTot;
                    }

                    if (m['is_off_meeting_locked'] == true) {
                      continue;
                    }

                    final cid = m['client_id']?.toString() ?? '';
                    final isNotPaid = _memberNotPaidFlags[cid] == true;
                    if (isNotPaid) {
                      accountedCount++;
                    } else {
                      final rep = double.tryParse(_memberRepaymentCtrls[cid]?.text.replaceAll(',', '').trim() ?? '') ?? 0.0;
                      final sav = double.tryParse(_memberSavingsCtrls[cid]?.text.replaceAll(',', '').trim() ?? '') ?? 0.0;
                      if (rep > 0 || sav > 0) accountedCount++;
                      liveRep += rep;
                      liveSav += sav;
                    }
                  }

                  final liveTotal = liveRep + liveSav;
                  final totalTarget = members.fold<double>(0.0, (acc, m) => acc + ((m['expected_repayment'] as num?)?.toDouble() ?? 0.0));
                  final progressPct = totalTarget > 0 ? (liveRep / totalTarget).clamp(0.0, 1.0) : 0.0;
                  final isMobile = IcareSpacing.isMobile(context);

                  return Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: tokens.successBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: tokens.successBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: tokens.successDot,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      isMobile ? 'Progress' : 'Live Collection Progress',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.successText),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                isMobile
                                    ? '$accountedCount/${members.length}'
                                    : '$accountedCount / ${members.length} Accounted',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.right,
                                style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.successText),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: progressPct,
                            minHeight: 6,
                            backgroundColor: tokens.successBorder,
                            valueColor: AlwaysStoppedAnimation<Color>(tokens.successDot),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  'Collected: ${CurrencyFormatter.formatNaira(liveTotal)}',
                                  maxLines: 1,
                                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: tokens.successText),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  'Target: ${CurrencyFormatter.formatNaira(totalTarget)}',
                                  maxLines: 1,
                                  style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textMuted),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (alreadyRecordedCount > 0) ...[
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: tokens.surface,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: tokens.successBorder),
                            ),
                            child: Row(
                              children: [
                                Icon(Icons.check_circle_outline, size: 14, color: tokens.successText),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Already Recorded Today: $alreadyRecordedCount of ${members.length} Members (${CurrencyFormatter.formatNaira(alreadyRecordedTotal)})',
                                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.successText),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),

              // Member Collection Cards
              ...displayedMembers.map((m) => _buildMemberCollectionCard(m)),
              const SizedBox(height: 20),

              // Calculate Totals & Review Members Button
              Builder(
                builder: (context) {
                  double liveRep = 0.0;
                  double liveSav = isGroupSavingsLocked ? 0.0 : (double.tryParse(_grpSavingsCtrl.text.replaceAll(',', '').trim()) ?? 0.0);
                  for (final m in members) {
                    if (m['is_off_meeting_locked'] == true) continue;
                    final cid = m['client_id']?.toString() ?? '';
                    final isNotPaid = _memberNotPaidFlags[cid] == true;
                    if (!isNotPaid) {
                      final rep = double.tryParse(_memberRepaymentCtrls[cid]?.text.replaceAll(',', '').trim() ?? '') ?? 0.0;
                      final sav = double.tryParse(_memberSavingsCtrls[cid]?.text.replaceAll(',', '').trim() ?? '') ?? 0.0;
                      liveRep += rep;
                      liveSav += sav;
                    }
                  }
                  final liveTotal = liveRep + liveSav;
                  if (IcareSpacing.isMobile(context)) {
                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: tokens.surfaceElevated,
                        borderRadius: IcareSpacing.roundedCardMobile,
                        border: Border.all(
                          color: tokens.brandPrimary.withValues(
                            alpha: tokens.isDark ? 0.36 : 0.22,
                          ),
                          width: 1.0,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: tokens.isDark ? 0.34 : 0.10,
                            ),
                            blurRadius: 18,
                            offset: const Offset(0, 6),
                          ),
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: tokens.isDark ? 0.18 : 0.04,
                            ),
                            blurRadius: 4,
                            offset: const Offset(0, 1),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Total Collected',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.textMuted,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Rep ${CurrencyFormatter.formatNaira(liveRep)} · Sav ${CurrencyFormatter.formatNaira(liveSav)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w500,
                                        color: tokens.textSecondary,
                                        fontFeatures: const [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              Flexible(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerRight,
                                  child: Text(
                                    CurrencyFormatter.formatNaira(liveTotal),
                                    style: TextStyle(
                                      fontSize: 20,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: -0.5,
                                      color: tokens.textPrimary,
                                      fontFeatures: const [FontFeature.tabularFigures()],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            width: double.infinity,
                            height: 48,
                            child: ElevatedButton.icon(
                              onPressed: allMembersLocked
                                  ? null
                                  : () {
                                      IcareFluidMotion.lightImpactHaptic(
                                        !IcareFluidMotion.isReduced(context),
                                      );
                                      _calculateAndReviewGroup(
                                        members,
                                        currentGroup,
                                        dateStr,
                                        isOpen,
                                        openReason,
                                        isGroupMeetingToday,
                                        groupMeetingDay,
                                      );
                                    },
                              style: ElevatedButton.styleFrom(
                                backgroundColor: tokens.brandPrimaryDark,
                                foregroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: IcareSpacing.roundedInputMobile,
                                ),
                                elevation: 0,
                              ),
                              icon: Icon(
                                allMembersLocked
                                    ? Icons.lock_outline_rounded
                                    : Icons.check_circle_outline,
                                size: 18,
                              ),
                              label: Text(
                                allMembersLocked
                                    ? 'Locked Until ${groupMeetingDay ?? "Meeting Day"}'
                                    : 'Review & Submit',
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  return SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton.icon(
                      onPressed: allMembersLocked
                          ? null
                          : () => _calculateAndReviewGroup(
                                members,
                                currentGroup,
                                dateStr,
                                isOpen,
                                openReason,
                                isGroupMeetingToday,
                                groupMeetingDay,
                              ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimaryDark,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        elevation: 1,
                      ),
                      icon: Icon(allMembersLocked ? Icons.lock_outline_rounded : Icons.check_circle_outline, size: 18),
                      label: Text(
                        allMembersLocked
                            ? 'Locked Until ${groupMeetingDay ?? "Meeting Day"}'
                            : 'Review & Post Collections (${CurrencyFormatter.formatNaira(liveTotal)})',
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
                      ),
                    ),
                  );
                },
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildMemberCollectionCard(dynamic m) {
    final tokens = IcareSurfaceTokens.of(context);
    final cid = m['client_id']?.toString() ?? '';
    final code = m['client_code']?.toString() ?? cid;
    final name = m['client_name']?.toString() ?? 'Client';
    final rawLoanId = m['loan_id']?.toString().trim() ?? '';
    final hasActiveLoan = rawLoanId.isNotEmpty && rawLoanId.toLowerCase() != 'null';
    final actCred = (m['active_credit'] as num?)?.toDouble() ?? 0.0;
    final remBal = (m['remaining_balance'] as num?)?.toDouble() ?? 0.0;
    final expRep = hasActiveLoan ? ((m['expected_repayment'] as num?)?.toDouble() ?? 0.0) : 0.0;
    final savBal = (m['savings_balance'] as num?)?.toDouble() ?? 0.0;
    final hasOverdue = m['has_overdue'] == true;
    final overdueArrears = (m['overdue_arrears'] as num?)?.toDouble() ?? 0.0;
    final colMode = m['collection_mode']?.toString().toUpperCase() ?? 'NONE';
    final canOffMeeting = m['can_record_off_meeting_recovery'] == true || colMode == 'OFF_MEETING_RECOVERY';
    final isOffMeetingLocked = m['is_off_meeting_locked'] == true;
    final lockReason = m['lock_reason']?.toString() ?? 'Off-meeting day — only overdue arrears recovery is permitted.';
    final isLoanMeetingToday = m['is_meeting_today'] != false;
    final loanStatusStr = m['loan_status']?.toString() ?? 'Active';
    final isDefaulterLoan = loanStatusStr.trim().toLowerCase() == 'defaulter';
    final prefillRep = canOffMeeting ? (overdueArrears > 0 ? overdueArrears : expRep) : expRep;
    final prodName = m['loan_product']?.toString() ?? 'Loan';
    final isFutureLoan = m['is_future_loan'] == true;
    final tRep = (m['today_repayment'] as num?)?.toDouble() ?? 0.0;
    final tSav = (m['today_savings'] as num?)?.toDouble() ?? 0.0;
    final tStat = m['today_status']?.toString() ?? 'UNRECORDED';
    final tTot = (m['today_collected_total'] as num?)?.toDouble() ?? (tRep + tSav);
    final isAlreadyRecorded = tTot > 0 || tStat == 'PAID' || tStat == 'NOT_PAID';

    // Initialize state controllers for member
    if (!hasActiveLoan || isOffMeetingLocked || canOffMeeting) {
      _memberNotPaidFlags[cid] = false;
    }
    _memberRepaymentCtrls.putIfAbsent(
      cid,
      () => TextEditingController(text: (hasActiveLoan && !isOffMeetingLocked && prefillRep > 0) ? prefillRep.toStringAsFixed(0) : '0'),
    );
    if ((!hasActiveLoan || isOffMeetingLocked) && _memberRepaymentCtrls[cid]!.text != '0') {
      _memberRepaymentCtrls[cid]!.text = '0';
    }
    _memberSavingsCtrls.putIfAbsent(cid, () => TextEditingController());
    _memberNotPaidFlags.putIfAbsent(cid, () => false);

    final isNotPaid = hasActiveLoan && !isOffMeetingLocked && !canOffMeeting && (_memberNotPaidFlags[cid] == true);
    final isExpanded = _expandedMemberCards[cid] == true;
    final repCtrl = _memberRepaymentCtrls[cid]!;
    final savCtrl = _memberSavingsCtrls[cid]!;
    final currentRep = (isNotPaid || isOffMeetingLocked) ? 0.0 : (double.tryParse(repCtrl.text.replaceAll(',', '').trim()) ?? 0.0);
    final currentSav = isOffMeetingLocked ? 0.0 : (double.tryParse(savCtrl.text.replaceAll(',', '').trim()) ?? 0.0);
    final clientTotal = currentRep + currentSav;

    // Client Initials
    final nameParts = name.trim().split(RegExp(r'\s+'));
    final initials = nameParts.length >= 2
        ? '${nameParts[0][0]}${nameParts[1][0]}'.toUpperCase()
        : (nameParts.isNotEmpty && nameParts[0].isNotEmpty ? nameParts[0][0].toUpperCase() : 'C');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isExpanded
              ? tokens.brandAccent
              : (isNotPaid
                  ? tokens.dangerBorder
                  : (isAlreadyRecorded
                      ? tokens.successBorder
                      : (hasOverdue ? tokens.warningBorder : (clientTotal > 0 ? tokens.successBorder : tokens.borderSubtle)))),
          width: isExpanded ? 1.8 : (isAlreadyRecorded || isNotPaid || hasOverdue || clientTotal > 0 ? 1.5 : 1),
        ),
        boxShadow: [
          BoxShadow(
            color: isExpanded ? tokens.brandAccent.withValues(alpha: 0.08) : const Color(0x080F172A),
            blurRadius: isExpanded ? 8 : 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: isExpanded ? null : () => _toggleMemberCard(cid),
          child: Padding(
            padding: EdgeInsets.all(MediaQuery.of(context).size.width < 600 ? 12 : 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top Row: Client Avatar, Name, Code, Product, Status Pill & Expand Toggle
                InkWell(
                  onTap: () => _toggleMemberCard(cid),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      children: [
                        // Initials Circle
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: isNotPaid
                                ? tokens.dangerBg
                                : (isAlreadyRecorded
                                    ? tokens.successBg
                                    : (hasOverdue ? tokens.warningBg : (isExpanded ? tokens.brandSoftBg : tokens.successBg))),
                            border: Border.all(
                              color: isNotPaid
                                  ? tokens.dangerBorder
                                  : (hasOverdue ? tokens.warningBorder : tokens.successBorder),
                              width: 1.2,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              initials,
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: isNotPaid
                                    ? tokens.dangerText
                                    : (hasOverdue ? tokens.warningText : tokens.successText),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),

                        // Client Name & Details
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text.rich(
                                TextSpan(
                                  text: name,
                                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14, color: tokens.textPrimary),
                                  children: [
                                    TextSpan(
                                      text: ' ($code)',
                                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textMuted),
                                    ),
                                  ],
                                ),
                                softWrap: true,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 3),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(color: tokens.surfaceSubtle, borderRadius: BorderRadius.circular(4)),
                                    child: Text(prodName, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: tokens.textSecondary)),
                                  ),
                                  if (isDefaulterLoan)
                                    const IcareStatusBadge(
                                      label: 'Defaulter',
                                      variant: IcareBadgeVariant.danger,
                                      showDot: false,
                                    ),
                                  if (canOffMeeting)
                                    const IcareStatusBadge(
                                      label: 'Off-Meeting Recovery',
                                      variant: IcareBadgeVariant.warning,
                                      showDot: false,
                                    ),
                                  if (isOffMeetingLocked)
                                    const IcareStatusBadge(
                                      label: 'Off-Meeting Locked',
                                      variant: IcareBadgeVariant.neutral,
                                      showDot: false,
                                    ),
                                  if (expRep > 0)
                                    Text(
                                      canOffMeeting
                                          ? 'Arrears Due: ${CurrencyFormatter.formatNaira(prefillRep)}'
                                          : 'Exp: ${CurrencyFormatter.formatNaira(expRep)}',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: canOffMeeting ? tokens.warningText : tokens.successText,
                                      ),
                                    ),
                                  if (isAlreadyRecorded) ...[
                                    if (tStat == 'NOT_PAID')
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: tokens.warningBg,
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: tokens.warningBorder),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.info_outline, size: 11, color: tokens.warningText),
                                            const SizedBox(width: 3),
                                            Text('Marked Unpaid Today', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.warningText)),
                                          ],
                                        ),
                                      )
                                    else
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: tokens.successBg,
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: tokens.successBorder),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.check_circle_outline, size: 11, color: tokens.successText),
                                            const SizedBox(width: 3),
                                            Text(
                                              'Recorded Today: ${tRep > 0 ? CurrencyFormatter.formatNaira(tRep) + " Rep" : ""}${tRep > 0 && tSav > 0 ? " · " : ""}${tSav > 0 ? CurrencyFormatter.formatNaira(tSav) + " Sav" : ""}',
                                              style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.successText),
                                            ),
                                          ],
                                        ),
                                      ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),

                        // Collapsed Status Pill
                        if (!isExpanded) ...[
                          if (isAlreadyRecorded && tTot > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                              decoration: BoxDecoration(
                                color: tokens.successBg,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: tokens.successBorder),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.check, size: 12, color: tokens.successText),
                                  const SizedBox(width: 4),
                                  Text(CurrencyFormatter.formatNaira(tTot), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: tokens.successText)),
                                ],
                              ),
                            )
                          else if (isNotPaid)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                              decoration: BoxDecoration(
                                color: tokens.dangerBg,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: tokens.dangerBorder),
                              ),
                              child: Text('Unpaid (₦0)', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.dangerText)),
                            )
                          else if (clientTotal > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                              decoration: BoxDecoration(
                                color: tokens.successBg,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: tokens.successBorder),
                              ),
                              child: Text(CurrencyFormatter.formatNaira(clientTotal), style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: tokens.successText)),
                            ),
                          const SizedBox(width: 6),
                        ],
                        Icon(
                          isExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                          color: tokens.textMuted,
                          size: 22,
                        ),
                      ],
                    ),
                  ),
                ),

                if (!isExpanded &&
                    IcareSpacing.isMobile(context) &&
                    hasActiveLoan &&
                    !isOffMeetingLocked &&
                    prefillRep > 0) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      InkWell(
                        key: Key('exact_due_btn_$cid'),
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          IcareFluidMotion.lightImpactHaptic(
                            !IcareFluidMotion.isReduced(context),
                          );
                          setState(() {
                            _memberNotPaidFlags[cid] = false;
                            repCtrl.text = prefillRep.toStringAsFixed(0);
                          });
                        },
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 34),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: (!isNotPaid && (currentRep - prefillRep).abs() < 0.01)
                                ? tokens.successBg
                                : tokens.brandSoftBg,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.bolt_rounded,
                                size: 14,
                                color: (!isNotPaid && (currentRep - prefillRep).abs() < 0.01)
                                    ? tokens.successText
                                    : tokens.brandPrimary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Exact Due',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: (!isNotPaid && (currentRep - prefillRep).abs() < 0.01)
                                      ? tokens.successText
                                      : tokens.brandPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (currentRep > 0 || isNotPaid)
                        InkWell(
                          key: Key('clear_rep_btn_$cid'),
                          borderRadius: BorderRadius.circular(10),
                          onTap: () {
                            IcareFluidMotion.selectionHaptic(
                              !IcareFluidMotion.isReduced(context),
                            );
                            setState(() {
                              _memberNotPaidFlags[cid] = false;
                              repCtrl.text = '0';
                            });
                          },
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 34),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: tokens.surfaceHover,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'Clear',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: tokens.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      if (!canOffMeeting && isLoanMeetingToday)
                        InkWell(
                          borderRadius: BorderRadius.circular(10),
                          onTap: () {
                            IcareFluidMotion.selectionHaptic(
                              !IcareFluidMotion.isReduced(context),
                            );
                            setState(() {
                              final nextVal = !isNotPaid;
                              _memberNotPaidFlags[cid] = nextVal;
                              repCtrl.text = nextVal ? '0' : expRep.toStringAsFixed(0);
                            });
                          },
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 34),
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(
                              color: isNotPaid ? tokens.dangerBg : tokens.surfaceHover,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'Unpaid',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: isNotPaid ? tokens.dangerText : tokens.textSecondary,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],

                if (isExpanded) ...[
                  const SizedBox(height: 10),

                  // Financial Micro-Metrics Strip
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('ACTIVE CREDIT', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: tokens.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
                              const SizedBox(height: 2),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  CurrencyFormatter.formatNaira(actCred),
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary, fontFeatures: const [FontFeature.tabularFigures()]),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(width: 1, height: 22, color: tokens.borderSubtle),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('REMAINING', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: tokens.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
                              const SizedBox(height: 2),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  CurrencyFormatter.formatNaira(remBal),
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary, fontFeatures: const [FontFeature.tabularFigures()]),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Container(width: 1, height: 22, color: tokens.borderSubtle),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('SAVINGS BAL', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: tokens.successText), maxLines: 1, overflow: TextOverflow.ellipsis),
                              const SizedBox(height: 2),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  CurrencyFormatter.formatNaira(savBal),
                                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.successText, fontFeatures: const [FontFeature.tabularFigures()]),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),

                  if (hasOverdue && overdueArrears > 0) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: tokens.warningBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: tokens.warningBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.warning_amber_rounded, size: 15, color: tokens.warningText),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Overdue Arrears: ${CurrencyFormatter.formatNaira(overdueArrears)}',
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: tokens.warningText),
                              softWrap: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (isOffMeetingLocked) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: tokens.borderStrong),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.lock_outline_rounded, size: 15, color: tokens.textMuted),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              lockReason,
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                              softWrap: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (isFutureLoan) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: tokens.infoBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: tokens.infoBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.info_outline, size: 15, color: tokens.infoText),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'First installment starts on ${m['start_date'] ?? 'next meeting'}',
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.infoText),
                              softWrap: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),

                  // Repayment Fast-Entry Shortcuts
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Text(
                        hasActiveLoan ? 'Loan Repayment' : 'No Active Loan (Savings Only)',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: hasActiveLoan ? tokens.textPrimary : tokens.textMuted,
                        ),
                      ),
                      if (hasActiveLoan && !isOffMeetingLocked)
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (prefillRep > 0)
                              InkWell(
                                onTap: () {
                                  IcareFluidMotion.lightImpactHaptic(
                                    !IcareFluidMotion.isReduced(context),
                                  );
                                  setState(() {
                                    _memberNotPaidFlags[cid] = false;
                                    repCtrl.text = prefillRep.toStringAsFixed(0);
                                  });
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                                  decoration: BoxDecoration(
                                    color: canOffMeeting ? tokens.warningBg : tokens.successBg,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: canOffMeeting ? tokens.warningBorder : tokens.successBorder),
                                  ),
                                  child: Text(
                                    IcareSpacing.isMobile(context)
                                        ? 'Exact Due (${CurrencyFormatter.formatNaira(prefillRep)})'
                                        : (canOffMeeting
                                            ? 'Arrears Due: ₦${prefillRep.toStringAsFixed(0)}'
                                            : 'Expected: ₦${expRep.toStringAsFixed(0)}'),
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: canOffMeeting ? tokens.warningText : tokens.successText,
                                    ),
                                  ),
                                ),
                              ),
                            if (remBal > 0 && !canOffMeeting)
                              InkWell(
                                onTap: () {
                                  setState(() {
                                    _memberNotPaidFlags[cid] = false;
                                    repCtrl.text = remBal.toStringAsFixed(0);
                                  });
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                                  decoration: BoxDecoration(
                                    color: tokens.infoBg,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: tokens.infoBorder),
                                  ),
                                  child: Text(
                                    'Payoff: ₦${remBal.toStringAsFixed(0)}',
                                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: tokens.infoText),
                                  ),
                                ),
                              ),
                            if (!canOffMeeting && isLoanMeetingToday)
                              InkWell(
                                onTap: () {
                                  setState(() {
                                    final nextVal = !isNotPaid;
                                    _memberNotPaidFlags[cid] = nextVal;
                                    if (nextVal) {
                                      repCtrl.text = '0';
                                    } else {
                                      repCtrl.text = expRep.toStringAsFixed(0);
                                    }
                                  });
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                                  decoration: BoxDecoration(
                                    color: isNotPaid ? tokens.dangerBg : tokens.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: isNotPaid ? tokens.dangerBorder : tokens.borderStrong),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        isNotPaid ? Icons.check_circle : Icons.circle_outlined,
                                        size: 11,
                                        color: isNotPaid ? tokens.dangerText : tokens.textMuted,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'Unpaid (₦0)',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: isNotPaid ? tokens.dangerText : tokens.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),

                  // Repayment Input
                  TextField(
                    controller: repCtrl,
                    enabled: hasActiveLoan && !isNotPaid && !isOffMeetingLocked,
                    readOnly: !hasActiveLoan || isOffMeetingLocked,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: TextStyle(color: (hasActiveLoan && !isNotPaid && !isOffMeetingLocked) ? tokens.textPrimary : tokens.textMuted),
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: (hasActiveLoan && !isNotPaid && !isOffMeetingLocked) ? tokens.surface : tokens.surfaceSubtle,
                      prefixText: '₦ ',
                      prefixStyle: TextStyle(fontWeight: FontWeight.w700, color: (hasActiveLoan && !isOffMeetingLocked) ? tokens.textPrimary : tokens.textMuted),
                      hintText: isOffMeetingLocked
                          ? 'Locked until group meeting day'
                          : (hasActiveLoan
                              ? (canOffMeeting ? 'Arrears Due: ${prefillRep.toStringAsFixed(0)}' : 'Expected: ${expRep.toStringAsFixed(0)}')
                              : 'No active loan — record savings below'),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                      disabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandAccent, width: 1.8)),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Savings Fast-Add Shortcuts
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Text('Savings Deposit', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: isOffMeetingLocked ? tokens.textMuted : tokens.textPrimary)),
                      if (!isOffMeetingLocked)
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            ...[500, 1000, 2000].map((amt) {
                              return InkWell(
                                onTap: () {
                                  final cur = double.tryParse(savCtrl.text.replaceAll(',', '').trim()) ?? 0.0;
                                  final nextVal = cur + amt;
                                  setState(() {
                                    savCtrl.text = nextVal.toStringAsFixed(0);
                                  });
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: tokens.borderStrong),
                                  ),
                                  child: Text(
                                    '+₦$amt',
                                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                                  ),
                                ),
                              );
                            }),
                            if (currentSav > 0)
                              InkWell(
                                onTap: () {
                                  setState(() {
                                    savCtrl.text = '';
                                  });
                                },
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3.5),
                                  decoration: BoxDecoration(
                                    color: tokens.dangerBg,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: tokens.dangerBorder),
                                  ),
                                  child: Text(
                                    'Clear',
                                    style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: tokens.dangerText),
                                  ),
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),

                  // Savings Input
                  TextField(
                    controller: savCtrl,
                    enabled: !isOffMeetingLocked,
                    readOnly: isOffMeetingLocked,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: TextStyle(color: isOffMeetingLocked ? tokens.textMuted : tokens.textPrimary),
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: isOffMeetingLocked ? tokens.surfaceSubtle : tokens.surface,
                      prefixText: '₦ ',
                      prefixStyle: TextStyle(fontWeight: FontWeight.w700, color: isOffMeetingLocked ? tokens.textMuted : tokens.textPrimary),
                      hintText: isOffMeetingLocked ? 'Locked until group meeting day' : '0',
                      helperText: (!IcareSpacing.isMobile(context) && canOffMeeting) ? 'Optional flexible savings alongside arrears recovery' : null,
                      helperMaxLines: 2,
                      helperStyle: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                      disabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderSubtle)),
                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandAccent, width: 1.8)),
                    ),
                  ),
                  const SizedBox(height: 10),

                  // Member Card Footer Summary
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: clientTotal > 0 ? tokens.successBg : tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: clientTotal > 0 ? tokens.successBorder : tokens.borderSubtle,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Rep: ${CurrencyFormatter.formatNaira(currentRep)} · Sav: ${CurrencyFormatter.formatNaira(currentSav)}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: clientTotal > 0 ? tokens.successText : tokens.textMuted,
                          ),
                        ),
                        Text(
                          'Total: ${CurrencyFormatter.formatNaira(clientTotal)}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            color: clientTotal > 0 ? tokens.successText : tokens.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // =========================================================================
  // MODE 2: SINGLE CLIENT QUICK ENTRY
  // =========================================================================
  Widget _buildSingleClientQuickEntryMode() {
    final tokens = IcareSurfaceTokens.of(context);
    final optsAsync = ref.watch(singleClientOptionsProvider);
    final selectedDate = ref.watch(effectiveCollectionsDateProvider);
    final dateStr = DateFormat('yyyy-MM-dd').format(selectedDate);

    return optsAsync.when(
      loading: () => const IcareFormSkeleton(fieldCount: 4),
      error: (err, _) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: tokens.dangerBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: tokens.dangerBorder),
        ),
        child: Text(
          'Error loading clients: ${AppErrorDetails.from(err).message}',
          style: TextStyle(color: tokens.dangerText),
        ),
      ),
      data: (data) {
        final clients = (data['clients'] as List<dynamic>?) ?? [];
        final isOpen = data['is_open'] != false;
        final openReason = data['open_reason']?.toString() ?? 'Branch Operations Suspended';
        final isLateEntry = _canAuthorizeLateEntry(ref.watch(authControllerProvider)) &&
            ref.read(collectionsLateEntryProvider);
        final canPostClientTx = isOpen || isLateEntry;

        if (clients.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!canPostClientTx)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: tokens.warningBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.warningBorder),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.lock_clock_outlined, size: 18, color: tokens.warningDot),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          IcareSpacing.isMobile(context)
                              ? 'Branch closed · $openReason'
                              : 'Operations Suspended ($openReason) — Collections and field receipts cannot be posted on closed days or weekends.',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.warningText),
                        ),
                      ),
                    ],
                  ),
                ),
              Container(
                padding: const EdgeInsets.all(32),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Center(
                  child: Text('No registered active clients found.', style: TextStyle(color: tokens.textMuted)),
                ),
              ),
            ],
          );
        }

        final Set<String> groupNames = {'All Groups'};
        for (final c in clients) {
          final g = c['group_name']?.toString().trim();
          if (g != null && g.isNotEmpty) {
            groupNames.add(g);
          } else {
            groupNames.add('Ungrouped');
          }
        }
        final sortedGroups = groupNames.toList()..sort((a, b) {
          if (a == 'All Groups') return -1;
          if (b == 'All Groups') return 1;
          return a.compareTo(b);
        });

        bool scClientHasOverdue(dynamic c) {
          final cLoans = (c['loans'] as List<dynamic>?) ?? [];
          return cLoans.any((l) =>
              l['has_overdue'] == true ||
              ((l['overdue_arrears'] as num?)?.toDouble() ?? 0.0) > 0 ||
              l['can_record_off_meeting_recovery'] == true);
        }

        final scOverdueCount = clients.where(scClientHasOverdue).length;

        final filteredClients = clients.where((c) {
          if (_scOverdueOnlyFilter && !scClientHasOverdue(c)) {
            return false;
          }
          final cgName = c['group_name']?.toString().trim() ?? '';
          if (_scSelectedGroupFilter != 'All Groups') {
            if (_scSelectedGroupFilter == 'Ungrouped') {
              if (cgName.isNotEmpty) return false;
            } else {
              if (cgName.toLowerCase() != _scSelectedGroupFilter.toLowerCase()) return false;
            }
          }
          if (_scSearchText.trim().isNotEmpty) {
            final query = _scSearchText.trim().toLowerCase();
            final name = (c['client_name']?.toString() ?? '').toLowerCase();
            final code = (c['client_code']?.toString() ?? '').toLowerCase();
            if (!name.contains(query) && !code.contains(query)) return false;
          }
          return true;
        }).toList();

        Map<String, dynamic>? selClient;
        if (filteredClients.isNotEmpty) {
          final matchIdx = filteredClients.indexWhere(
            (c) => (c is Map ? c['client_id']?.toString() : null) == _scSelectedClientId,
          );
          final picked = matchIdx >= 0 ? filteredClients[matchIdx] : filteredClients.first;
          if (picked is Map) {
            selClient = Map<String, dynamic>.from(picked);
          }
        }
        if (selClient != null) {
          _scSelectedClientId = selClient['client_id']?.toString();
        } else {
          _scSelectedClientId = null;
        }

        final isInGroup = selClient != null && selClient['is_in_group'] == true;
        final grpName = selClient != null ? (selClient['group_name']?.toString() ?? 'Ungrouped') : 'Ungrouped';
        final pSav = selClient != null ? ((selClient['personal_savings_balance'] as num?)?.toDouble() ?? 0.0) : 0.0;
        final gSav = selClient != null ? ((selClient['group_savings_balance'] as num?)?.toDouble() ?? 0.0) : 0.0;
        final loans = selClient != null ? ((selClient['loans'] as List<dynamic>?) ?? []) : [];

        Map<String, dynamic>? activeLoan;
        if (loans.isNotEmpty) {
          final loanIdx = loans.indexWhere(
            (l) => (l is Map ? l['loan_id']?.toString() : null) == _scSelectedLoanId,
          );
          final found = loanIdx >= 0 ? loans[loanIdx] : loans.first;
          if (found is Map) {
            activeLoan = Map<String, dynamic>.from(found);
            _scSelectedLoanId = activeLoan['loan_id']?.toString();
          } else {
            _scSelectedLoanId = null;
          }
        } else {
          _scSelectedLoanId = null;
        }

        final remBal = activeLoan != null ? (activeLoan['remaining_balance'] as num?)?.toDouble() ?? 0.0 : 0.0;
        final expRep = activeLoan != null ? (activeLoan['expected_repayment'] as num?)?.toDouble() ?? 0.0 : 0.0;
        final scOverdueArrears = activeLoan != null ? (activeLoan['overdue_arrears'] as num?)?.toDouble() ?? 0.0 : 0.0;
        final scHasOverdue = activeLoan != null && (activeLoan['has_overdue'] == true || scOverdueArrears > 0);
        final scCurrentInstallment = activeLoan != null ? (activeLoan['current_installment'] as num?)?.toDouble() ?? expRep : 0.0;
        final scColMode = activeLoan != null ? (activeLoan['collection_mode']?.toString().toUpperCase() ?? 'NONE') : 'NONE';
        final scCanOffMeeting = activeLoan != null && (activeLoan['can_record_off_meeting_recovery'] == true || scColMode == 'OFF_MEETING_RECOVERY');
        final scLoanStatus = activeLoan != null ? (activeLoan['loan_status']?.toString() ?? 'Active') : 'Active';
        final scIsDefaulter = scLoanStatus.trim().toLowerCase() == 'defaulter';
        final scEffectiveExpected = scCanOffMeeting ? (scOverdueArrears > 0 ? scOverdueArrears : expRep) : expRep;
        final scIsOffMeetingLocked = activeLoan != null
            ? (activeLoan['is_off_meeting_locked'] == true)
            : (selClient != null && selClient['is_off_meeting_locked'] == true);
        final scLockReason = (activeLoan != null
                ? activeLoan['lock_reason']?.toString()
                : selClient?['lock_reason']?.toString()) ??
            'Off-meeting day — only overdue arrears recovery is permitted.';
        final scRepaymentCycle = activeLoan != null ? (activeLoan['repayment_cycle']?.toString() ?? 'Weekly') : 'Weekly';
        final scCanMarkNotPaid = activeLoan != null &&
            !scIsOffMeetingLocked &&
            !scCanOffMeeting &&
            (activeLoan['is_meeting_today'] != false);
        final scEffectiveMarkNotPaid = scCanMarkNotPaid && _scMarkNotPaid;
        final prodName = activeLoan != null ? activeLoan['product']?.toString() ?? 'Loan' : 'No Active Loan';
        final scTodayRep = selClient != null ? ((selClient['today_repayment'] as num?)?.toDouble() ?? 0.0) : 0.0;
        final scTodaySav = selClient != null ? ((selClient['today_savings'] as num?)?.toDouble() ?? 0.0) : 0.0;
        final scTodayTot = selClient != null ? ((selClient['today_collected_total'] as num?)?.toDouble() ?? (scTodayRep + scTodaySav)) : 0.0;
        final scTodayStat = selClient != null ? (selClient['today_status']?.toString() ?? 'UNRECORDED') : 'UNRECORDED';
        final scIsRecordedToday = selClient != null && (selClient['today_collected'] == true || scTodayTot > 0 || scTodayStat == 'PAID' || scTodayStat == 'NOT_PAID');

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!IcareSpacing.isMobile(context)) ...[
              Text(
                'Single Client Quick Entry',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: tokens.textPrimary),
              ),
              const SizedBox(height: 16),
            ],

            if (!canPostClientTx)
              Container(
                width: double.infinity,
                padding: EdgeInsets.all(IcareSpacing.isMobile(context) ? 10 : 14),
                margin: EdgeInsets.only(bottom: IcareSpacing.isMobile(context) ? 12 : 16),
                decoration: BoxDecoration(
                  color: tokens.warningBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.warningBorder),
                ),
                child: Row(
                  children: [
                    Icon(Icons.lock_clock_outlined, size: 18, color: tokens.warningDot),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        IcareSpacing.isMobile(context)
                            ? 'Branch closed · $openReason'
                            : 'Operations Suspended ($openReason) — Collections and field receipts cannot be posted on closed days or weekends.',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.warningText),
                      ),
                    ),
                  ],
                ),
              ),

            // Search & Group Filter Card
            Container(
              padding: EdgeInsets.all(IcareSpacing.isMobile(context) ? 12 : 16),
              decoration: BoxDecoration(
                color: tokens.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!IcareSpacing.isMobile(context)) ...[
                    Text('Filter & Search Clients', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                    const SizedBox(height: 12),
                  ],
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final groupDropdown = DropdownButtonFormField<String>(
                        isExpanded: true,
                        value: sortedGroups.contains(_scSelectedGroupFilter) ? _scSelectedGroupFilter : 'All Groups',
                        dropdownColor: tokens.surfaceElevated,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'Solidarity Group',
                          filled: true,
                          fillColor: tokens.surfaceSubtle,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                        ),
                        items: sortedGroups.map((g) => DropdownMenuItem(value: g, child: Text(g, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary), overflow: TextOverflow.ellipsis))).toList(),
                        onChanged: (val) {
                          setState(() {
                            _scSelectedGroupFilter = val ?? 'All Groups';
                            _scSelectedClientId = null;
                            _scSelectedLoanId = null;
                            _scMarkNotPaid = false;
                            _scLoanRepCtrl.clear();
                          });
                        },
                      );

                      final searchBox = TextField(
                        controller: _scSearchCtrl,
                        style: TextStyle(color: tokens.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'Search Client Name / Code',
                          hintText: 'e.g. Adebayo or CL-010',
                          filled: true,
                          fillColor: tokens.surfaceSubtle,
                          prefixIcon: Icon(Icons.search, size: 20, color: tokens.textMuted),
                          suffixIcon: _scSearchText.isNotEmpty
                              ? IconButton(
                                  icon: Icon(Icons.clear, size: 18, color: tokens.textMuted),
                                  onPressed: () {
                                    setState(() {
                                      _scSearchCtrl.clear();
                                      _scSearchText = '';
                                    });
                                  },
                                )
                              : null,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                        ),
                        onChanged: (val) {
                          setState(() {
                            _scSearchText = val;
                          });
                        },
                      );

                      if (IcareSpacing.isMobile(context)) {
                        return Column(
                          children: [
                            groupDropdown,
                            const SizedBox(height: 10),
                            searchBox,
                          ],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(child: groupDropdown),
                          const SizedBox(width: 12),
                          Expanded(child: searchBox),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      InkWell(
                        onTap: () {
                          setState(() {
                            _scOverdueOnlyFilter = !_scOverdueOnlyFilter;
                            _scSelectedClientId = null;
                            _scSelectedLoanId = null;
                            _scMarkNotPaid = false;
                            _scLoanRepCtrl.clear();
                          });
                        },
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                          decoration: BoxDecoration(
                            color: _scOverdueOnlyFilter ? tokens.warningBg : tokens.surfaceSubtle,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: _scOverdueOnlyFilter ? tokens.warningDot : tokens.borderStrong,
                              width: _scOverdueOnlyFilter ? 1.4 : 1.0,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.filter_list_rounded,
                                size: 14,
                                color: _scOverdueOnlyFilter ? tokens.warningText : tokens.textSecondary,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  'Overdue / Recovery ($scOverdueCount)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: _scOverdueOnlyFilter ? FontWeight.w700 : FontWeight.w600,
                                    color: _scOverdueOnlyFilter ? tokens.warningText : tokens.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text('Select Client', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                  const SizedBox(height: 6),
                  if (filteredClients.isEmpty)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: tokens.dangerBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: tokens.dangerBorder),
                      ),
                      child: Text(
                        'No matching clients found. Select "All Groups" or clear search.',
                        style: TextStyle(fontSize: 12.5, color: tokens.dangerText),
                      ),
                    )
                  else
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      value: filteredClients.any((c) => c['client_id']?.toString() == _scSelectedClientId)
                          ? _scSelectedClientId
                          : (filteredClients.isNotEmpty ? filteredClients.first['client_id']?.toString() : null),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: tokens.surfaceSubtle,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                      ),
                      selectedItemBuilder: (BuildContext context) {
                        return filteredClients.map((c) {
                          final cid = c['client_id']?.toString() ?? '';
                          final ccode = c['client_code']?.toString() ?? cid;
                          final cname = c['client_name']?.toString() ?? '';
                          final cgname = c['group_name']?.toString() ?? 'Ungrouped';
                          return Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              '$cname ($ccode) — $cgname',
                              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          );
                        }).toList();
                      },
                      items: filteredClients.map((c) {
                        final cid = c['client_id']?.toString() ?? '';
                        final ccode = c['client_code']?.toString() ?? cid;
                        final cname = c['client_name']?.toString() ?? '';
                        final cgname = c['group_name']?.toString() ?? 'Ungrouped';
                        final cLoans = (c['loans'] as List<dynamic>?) ?? [];
                        final totalClientArrears = cLoans.fold<double>(
                          0.0,
                          (acc, l) => acc + ((l['overdue_arrears'] as num?)?.toDouble() ?? 0.0),
                        );
                        final isDone = c['today_collected'] == true ||
                            ((c['today_collected_total'] as num?)?.toDouble() ?? 0.0) > 0 ||
                            c['today_status'] == 'PAID' ||
                            c['today_status'] == 'NOT_PAID';
                        return DropdownMenuItem(
                          value: cid,
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '$cname ($ccode) — Group: $cgname',
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                                  overflow: TextOverflow.ellipsis,
                                  maxLines: 1,
                                ),
                              ),
                              if (totalClientArrears > 0)
                                Container(
                                  margin: const EdgeInsets.only(left: 6),
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: tokens.warningBg,
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(color: tokens.warningBorder),
                                  ),
                                  child: Text(
                                    'Arrears: ${CurrencyFormatter.formatNaira(totalClientArrears)}',
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.warningText),
                                  ),
                                ),
                              if (isDone)
                                Container(
                                  margin: const EdgeInsets.only(left: 6),
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: tokens.successBg,
                                    borderRadius: BorderRadius.circular(4),
                                    border: Border.all(color: tokens.successBorder),
                                  ),
                                  child: Text(
                                    'Recorded Today',
                                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.successText),
                                  ),
                                ),
                            ],
                          ),
                        );
                      }).toList(),
                      onChanged: (val) {
                        setState(() {
                          _scSelectedClientId = val;
                          _scSelectedLoanId = null;
                          _scMarkNotPaid = false;
                          _scLoanRepCtrl.clear();
                        });
                      },
                    ),
                ],
              ),
            ),

            if (selClient == null) ...[
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: tokens.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.borderSubtle),
                ),
                child: Center(
                  child: Text('No client selected. Choose a group or search client.', style: TextStyle(color: tokens.textMuted, fontWeight: FontWeight.w600)),
                ),
              ),
            ] else ...[
            const SizedBox(height: 16),

            // Client Overview Cards
            LayoutBuilder(
              builder: (context, constraints) {
                final kpis = isInGroup
                    ? [
                        _buildSingleClientKpiCard('Group Name', grpName),
                        _buildSingleClientKpiCard('Personal Savings', CurrencyFormatter.formatNaira(pSav)),
                        _buildSingleClientKpiCard('Group Savings Fund', CurrencyFormatter.formatNaira(gSav)),
                        _buildSingleClientKpiCard('Outstanding Loan', activeLoan != null ? CurrencyFormatter.formatNaira(remBal) : 'No Active Loan'),
                      ]
                    : [
                        _buildSingleClientKpiCard('Membership', 'Individual (Ungrouped)'),
                        _buildSingleClientKpiCard('Personal Savings', CurrencyFormatter.formatNaira(pSav)),
                        _buildSingleClientKpiCard('Outstanding Loan', activeLoan != null ? CurrencyFormatter.formatNaira(remBal) : 'No Active Loan'),
                      ];

                if (constraints.maxWidth < 900) {
                  if (kpis.length == 4) {
                    return Column(
                      children: [
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: kpis[0]),
                              const SizedBox(width: 10),
                              Expanded(child: kpis[1]),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: kpis[2]),
                              const SizedBox(width: 10),
                              Expanded(child: kpis[3]),
                            ],
                          ),
                        ),
                      ],
                    );
                  } else {
                    return Column(
                      children: [
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(child: kpis[0]),
                              const SizedBox(width: 10),
                              Expanded(child: kpis[1]),
                            ],
                          ),
                        ),
                        const SizedBox(height: 10),
                        SizedBox(width: double.infinity, child: kpis[2]),
                      ],
                    );
                  }
                }
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (int i = 0; i < kpis.length; i++) ...[
                        if (i > 0) const SizedBox(width: 12),
                        Expanded(child: kpis[i]),
                      ],
                    ],
                  ),
                );
              },
            ),

            // Today's Collection Status Banner
            Container(
              margin: const EdgeInsets.only(top: 14),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: scIsRecordedToday
                    ? (scTodayStat == 'NOT_PAID' ? tokens.warningBg : tokens.successBg)
                    : tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: scIsRecordedToday
                      ? (scTodayStat == 'NOT_PAID' ? tokens.warningBorder : tokens.successBorder)
                      : tokens.borderSubtle,
                  width: scIsRecordedToday ? 1.5 : 1.0,
                ),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: scIsRecordedToday
                          ? (scTodayStat == 'NOT_PAID' ? tokens.warningBg : tokens.successBg)
                          : tokens.neutralBg,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: scIsRecordedToday
                            ? (scTodayStat == 'NOT_PAID' ? tokens.warningBorder : tokens.successBorder)
                            : tokens.borderSubtle,
                      ),
                    ),
                    child: Icon(
                      scIsRecordedToday
                          ? (scTodayStat == 'NOT_PAID' ? Icons.info_outline : Icons.check_circle_outline)
                          : Icons.schedule,
                      size: 18,
                      color: scIsRecordedToday
                          ? (scTodayStat == 'NOT_PAID' ? tokens.warningDot : tokens.successDot)
                          : tokens.textMuted,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                scIsRecordedToday
                                    ? (scTodayStat == 'NOT_PAID'
                                        ? 'MARKED UNPAID TODAY ($dateStr)'
                                        : 'RECORDED TODAY ($dateStr)')
                                    : 'NOT YET RECORDED TODAY ($dateStr)',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: scIsRecordedToday
                                      ? (scTodayStat == 'NOT_PAID' ? tokens.warningText : tokens.successText)
                                      : tokens.textSecondary,
                                  letterSpacing: 0.3,
                                ),
                              ),
                            ),
                            if (scIsDefaulter) ...[
                              const SizedBox(width: 6),
                              const IcareStatusBadge(label: 'Defaulter', variant: IcareBadgeVariant.danger, showDot: false),
                            ],
                            if (scCanOffMeeting) ...[
                              const SizedBox(width: 6),
                              const IcareStatusBadge(label: 'Off-Meeting Recovery', variant: IcareBadgeVariant.warning, showDot: false),
                            ],
                            if (scIsOffMeetingLocked) ...[
                              const SizedBox(width: 6),
                              const IcareStatusBadge(label: 'Off-Meeting Locked', variant: IcareBadgeVariant.neutral, showDot: false),
                            ],
                            if (scIsRecordedToday && scTodayStat != 'NOT_PAID') ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: tokens.brandPrimaryDark,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  CurrencyFormatter.formatNaira(scTodayTot),
                                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.white),
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          IcareSpacing.isMobile(context)
                              ? (scIsRecordedToday
                                  ? (scTodayStat == 'NOT_PAID'
                                      ? 'Marked unpaid · ₦0'
                                      : 'Recorded today · Rep ${CurrencyFormatter.formatNaira(scTodayRep)} · Sav ${CurrencyFormatter.formatNaira(scTodaySav)}')
                                  : (scIsOffMeetingLocked
                                      ? 'Off-meeting · Fees available below'
                                      : (scCanOffMeeting
                                          ? 'Off-meeting · Arrears: ${CurrencyFormatter.formatNaira(scEffectiveExpected)}'
                                          : (expRep > 0
                                              ? 'Due today: ${CurrencyFormatter.formatNaira(expRep)}'
                                              : 'No installment due today'))))
                              : (scIsRecordedToday
                                  ? (scTodayStat == 'NOT_PAID'
                                      ? 'Client attendance logged with ₦0 payment. Overdue tracked in arrears.'
                                      : 'Loan Repayment: ${CurrencyFormatter.formatNaira(scTodayRep)} · Personal Savings: ${CurrencyFormatter.formatNaira(scTodaySav)} · Confirmed to Primary Vault Cash.')
                                  : (scIsOffMeetingLocked
                                      ? '$scLockReason Client fees below remain available if needed.'
                                      : (scCanOffMeeting
                                          ? 'Off-Meeting Recovery Mode: Overdue Arrears Due ${CurrencyFormatter.formatNaira(scEffectiveExpected)}. Flexible savings may be recorded alongside arrears recovery.'
                                          : (expRep > 0
                                              ? (scHasOverdue
                                                  ? 'Total Due Today: ${CurrencyFormatter.formatNaira(expRep)} (Installment: ${CurrencyFormatter.formatNaira(scCurrentInstallment)} + Overdue Arrears: ${CurrencyFormatter.formatNaira(scOverdueArrears)}).'
                                                  : 'Expected loan repayment for this meeting cycle: ${CurrencyFormatter.formatNaira(expRep)}.')
                                              : 'No scheduled installment due today. You may record savings deposit or custom repayment below.')))),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: scIsRecordedToday
                                ? (scTodayStat == 'NOT_PAID' ? tokens.warningText : tokens.successText)
                                : (scHasOverdue || scIsOffMeetingLocked ? tokens.warningText : tokens.textMuted),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // Form Inputs Container (app.py L5347)
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: tokens.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Loan Selector if multiple loans
                  if (loans.length > 1) ...[
                    Text('Select Active Loan to Repay', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary)),
                    const SizedBox(height: 6),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: _scSelectedLoanId,
                      dropdownColor: tokens.surfaceElevated,
                      style: TextStyle(fontSize: 13, color: tokens.textPrimary),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: tokens.surfaceSubtle,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(6), borderSide: BorderSide(color: tokens.borderStrong)),
                      ),
                      items: loans.map((l) {
                        return DropdownMenuItem<String>(
                          value: l['loan_id']?.toString(),
                          child: Text(l['label']?.toString() ?? 'Loan', style: TextStyle(fontSize: 13, color: tokens.textPrimary), overflow: TextOverflow.ellipsis),
                        );
                      }).toList(),
                      onChanged: (val) => setState(() => _scSelectedLoanId = val),
                    ),
                    const SizedBox(height: 16),
                  ],

                  if (scIsOffMeetingLocked) ...[
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: tokens.warningBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.warningBorder),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.lock_outline_rounded, size: 18, color: tokens.warningDot),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '$scLockReason Client fees below remain open if needed.',
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tokens.warningText),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Delinquency Toggle (Mark as NOT PAID — meeting/due day only)
                  if (scCanMarkNotPaid) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      decoration: BoxDecoration(
                        color: _scMarkNotPaid ? tokens.dangerBg : tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: _scMarkNotPaid ? tokens.dangerBorder : tokens.borderSubtle,
                          width: _scMarkNotPaid ? 1.5 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Checkbox(
                            value: _scMarkNotPaid,
                            activeColor: tokens.dangerDot,
                            onChanged: (val) {
                              setState(() {
                                _scMarkNotPaid = val ?? false;
                                if (_scMarkNotPaid) {
                                  _scLoanRepCtrl.text = '0';
                                } else {
                                  _scLoanRepCtrl.clear();
                                }
                              });
                            },
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Mark as NOT PAID today (₦0 Collection)',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: _scMarkNotPaid ? tokens.dangerText : tokens.textPrimary,
                                  ),
                                ),
                                if (_scMarkNotPaid) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    'Recorded ₦0 delinquency • Overdue Arrears: ${CurrencyFormatter.formatNaira(expRep)}',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: tokens.dangerText,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Core Inputs: Personal Savings, Group Savings, Loan Repayment
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final savingsEnabled = !scIsOffMeetingLocked;
                      final personalSavDeco = InputDecoration(
                        filled: true,
                        fillColor: savingsEnabled ? tokens.surfaceSubtle : tokens.surfaceElevated,
                        labelText: 'Personal Savings Deposit (₦)',
                        labelStyle: TextStyle(color: tokens.textMuted),
                        hintText: savingsEnabled ? '0' : 'Locked until meeting day',
                        hintStyle: TextStyle(color: tokens.textMuted),
                        helperText: scCanOffMeeting ? 'Optional flexible savings alongside arrears recovery' : null,
                        helperMaxLines: 2,
                        helperStyle: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                        border: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                        enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                        disabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderSubtle)),
                      );
                      final groupSavDeco = InputDecoration(
                        filled: true,
                        fillColor: savingsEnabled ? tokens.surfaceSubtle : tokens.surfaceElevated,
                        labelText: 'Group Savings Deposit (₦)',
                        labelStyle: TextStyle(color: tokens.textMuted),
                        hintText: savingsEnabled ? '0' : 'Locked until meeting day',
                        hintStyle: TextStyle(color: tokens.textMuted),
                        helperText: scCanOffMeeting ? 'Optional flexible savings alongside arrears recovery' : null,
                        helperMaxLines: 2,
                        helperStyle: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                        border: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                        enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                        disabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderSubtle)),
                      );
                      final loanEnabled = activeLoan != null && !scEffectiveMarkNotPaid && !scIsOffMeetingLocked;
                      final loanRepDeco = InputDecoration(
                        filled: true,
                        fillColor: loanEnabled ? tokens.surfaceSubtle : tokens.surfaceElevated,
                        labelText: activeLoan != null ? 'Loan Repayment ($prodName) (₦)' : 'No Active Loan (₦0)',
                        labelStyle: TextStyle(color: tokens.textMuted),
                        hintText: scIsOffMeetingLocked
                            ? 'Locked until meeting day'
                            : (activeLoan != null
                                ? (scCanOffMeeting
                                    ? 'Arrears Due: ${CurrencyFormatter.formatNaira(scEffectiveExpected)}'
                                    : 'Expected: ${CurrencyFormatter.formatNaira(expRep)}')
                                : '0'),
                        hintStyle: TextStyle(color: tokens.textMuted),
                        border: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                        enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                        disabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderSubtle)),
                      );

                      if (IcareSpacing.isMobile(context)) {
                        return Column(
                          children: [
                            TextField(
                              controller: _scPersonalSavCtrl,
                              enabled: savingsEnabled,
                              keyboardType: TextInputType.number,
                              style: TextStyle(color: savingsEnabled ? tokens.textPrimary : tokens.textMuted),
                              decoration: personalSavDeco,
                            ),
                            if (isInGroup) ...[
                              const SizedBox(height: 12),
                              TextField(
                                controller: _scGroupSavCtrl,
                                enabled: savingsEnabled,
                                keyboardType: TextInputType.number,
                                style: TextStyle(color: savingsEnabled ? tokens.textPrimary : tokens.textMuted),
                                decoration: groupSavDeco,
                              ),
                            ],
                            const SizedBox(height: 12),
                            if (!scIsOffMeetingLocked)
                              _buildSingleClientFastEntryPills(scEffectiveExpected, remBal, isOffMeetingRecovery: scCanOffMeeting),
                            TextField(
                              controller: _scLoanRepCtrl,
                              enabled: loanEnabled,
                              keyboardType: TextInputType.number,
                              style: TextStyle(color: loanEnabled ? tokens.textPrimary : tokens.textMuted),
                              decoration: loanRepDeco,
                            ),
                          ],
                        );
                      }

                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _scPersonalSavCtrl,
                              enabled: savingsEnabled,
                              keyboardType: TextInputType.number,
                              style: TextStyle(color: savingsEnabled ? tokens.textPrimary : tokens.textMuted),
                              decoration: personalSavDeco,
                            ),
                          ),
                          if (isInGroup) ...[
                            const SizedBox(width: 16),
                            Expanded(
                              child: TextField(
                                controller: _scGroupSavCtrl,
                                enabled: savingsEnabled,
                                keyboardType: TextInputType.number,
                                style: TextStyle(color: savingsEnabled ? tokens.textPrimary : tokens.textMuted),
                                decoration: groupSavDeco,
                              ),
                            ),
                          ],
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (!scIsOffMeetingLocked)
                                  _buildSingleClientFastEntryPills(scEffectiveExpected, remBal, isOffMeetingRecovery: scCanOffMeeting),
                                TextField(
                                  controller: _scLoanRepCtrl,
                                  enabled: loanEnabled,
                                  keyboardType: TextInputType.number,
                                  style: TextStyle(color: loanEnabled ? tokens.textPrimary : tokens.textMuted),
                                  decoration: loanRepDeco,
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),

                  const SizedBox(height: 16),

                  // Client Fees (All 5 fee types visible directly on Single Client Collection for 100% client attribution)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: tokens.surfaceSubtle.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.receipt_long_outlined, size: 16, color: tokens.brandPrimary),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Client Fees (Optional — Attributed & Audited)',
                                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                              ),
                            ),
                          ],
                        ),
                        if (!IcareSpacing.isMobile(context)) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Record App Fee, Pass Book, Misc Fee (Misc Savings pool), Credit Form Damage, or Bonus directly for this client—standalone or alongside savings/repayment.',
                            style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                          ),
                        ],
                        const SizedBox(height: 12),
                        LayoutBuilder(
                          builder: (context, constraints) {
                            InputDecoration feeDeco(String label, {String? helper}) => InputDecoration(
                                  filled: true,
                                  fillColor: tokens.surfaceSubtle,
                                  labelText: label,
                                  labelStyle: TextStyle(color: tokens.textMuted),
                                  helperText: helper,
                                  helperMaxLines: 2,
                                  helperStyle: TextStyle(fontSize: 10.5, color: tokens.textMuted),
                                  prefixText: '₦ ',
                                  prefixStyle: TextStyle(color: tokens.textSecondary),
                                  hintText: '0',
                                  hintStyle: TextStyle(color: tokens.textMuted),
                                  border: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                                  enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                                );

                            final appField = TextField(
                              controller: _scAppFeeCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              style: TextStyle(color: tokens.textPrimary),
                              decoration: feeDeco('Credit Form / App Fee (₦)'),
                            );
                            final pbField = TextField(
                              controller: _scPbFeeCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              style: TextStyle(color: tokens.textPrimary),
                              decoration: feeDeco('Pass Book (₦)'),
                            );
                            final miscField = TextField(
                              controller: _scMiscFeeCtrl,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              style: TextStyle(color: tokens.textPrimary),
                              decoration: feeDeco(
                                'Misc Fee (₦)',
                                helper: IcareSpacing.isMobile(context)
                                    ? null
                                    : 'Routed to branch Misc Savings custody',
                              ),
                            );
                            final cfdField = TextField(
                              controller: _scCfdFeeCtrl,
                              keyboardType: TextInputType.number,
                              style: TextStyle(color: tokens.textPrimary),
                              decoration: feeDeco('Credit Form Damage (₦)'),
                            );
                            final bonusField = TextField(
                              controller: _scBonusFeeCtrl,
                              keyboardType: TextInputType.number,
                              style: TextStyle(color: tokens.textPrimary),
                              decoration: feeDeco('Bonus (₦)'),
                            );

                            if (IcareSpacing.isMobile(context)) {
                              return Column(
                                children: [
                                  appField,
                                  const SizedBox(height: 12),
                                  pbField,
                                  const SizedBox(height: 12),
                                  miscField,
                                  const SizedBox(height: 12),
                                  cfdField,
                                  const SizedBox(height: 12),
                                  bonusField,
                                ],
                              );
                            }

                            return Column(
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: appField),
                                    const SizedBox(width: 12),
                                    Expanded(child: pbField),
                                    const SizedBox(width: 12),
                                    Expanded(child: miscField),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(child: cfdField),
                                    const SizedBox(width: 12),
                                    Expanded(child: bonusField),
                                    const Expanded(child: SizedBox()),
                                  ],
                                ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),

                  // Transaction Note Input
                  TextField(
                    controller: _scNoteCtrl,
                    style: TextStyle(color: tokens.textPrimary),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: tokens.surfaceSubtle,
                      labelText: 'Transaction Note / Remarks',
                      labelStyle: TextStyle(color: tokens.textMuted),
                      border: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                      enabledBorder: OutlineInputBorder(borderSide: BorderSide(color: tokens.borderStrong)),
                    ),
                  ),

                  const SizedBox(height: 20),

                  // Submit Button (app.py L5375)
                  SizedBox(
                    width: double.infinity,
                    height: 46,

                    child: ElevatedButton(
                      onPressed: (_isSubmitting || !canPostClientTx)
                          ? null
                          : () {
                              final clientObj = selClient;
                              if (clientObj != null) {
                                _submitSingleClient(
                                  clientObj,
                                  dateStr,
                                  expRep,
                                  canPostClientTx,
                                  openReason,
                                  scIsOffMeetingLocked,
                                  scLockReason,
                                  scCanOffMeeting,
                                  scRepaymentCycle,
                                );
                              }
                            },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: tokens.brandPrimaryDark,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                        elevation: 0,
                      ),
                      child: _isSubmitting
                          ? const CircularProgressIndicator(color: Colors.white)
                          : Text(
                              canPostClientTx
                                  ? 'Post Client Transaction'
                                  : 'Suspended ($openReason)',
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
    },
  );
}

  Widget _buildSingleClientKpiCard(String label, String value, {Color? accentColor}) {
    final tokens = IcareSurfaceTokens.of(context);
    IconData effectiveIcon = Icons.analytics_outlined;
    Color effectiveColor = accentColor ?? tokens.brandPrimary;
    if (label.contains('Group Name') || label.contains('Membership')) {
      effectiveIcon = Icons.groups_rounded;
      effectiveColor = tokens.brandAccent;
    } else if (label.contains('Personal Savings')) {
      effectiveIcon = Icons.account_balance_wallet_rounded;
      effectiveColor = tokens.brandPrimary;
    } else if (label.contains('Group Savings Fund')) {
      effectiveIcon = Icons.savings_rounded;
      effectiveColor = tokens.infoDot;
    } else if (label.contains('Outstanding Loan')) {
      effectiveIcon = Icons.pending_actions_rounded;
      effectiveColor = value.contains('No Active') ? tokens.textMuted : tokens.warningDot;
    }

    final isLoanOutstanding = label.contains('Outstanding Loan') && !value.contains('No Active');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.isDark
            ? null
            : const [
                BoxShadow(color: Color(0x05000000), blurRadius: 4, offset: Offset(0, 1)),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: effectiveColor.withValues(alpha: tokens.isDark ? 0.18 : 0.10),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Icon(effectiveIcon, size: 14, color: effectiveColor),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10.5,
                    color: tokens.textMuted,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.4,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: coTabularStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: isLoanOutstanding ? tokens.dangerText : tokens.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSingleClientFastEntryPills(double expRep, double remBal, {bool isOffMeetingRecovery = false}) {
    if (_scMarkNotPaid || (expRep <= 0 && remBal <= 0)) {
      return const SizedBox.shrink();
    }
    final tokens = IcareSurfaceTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (expRep > 0)
            InkWell(
              onTap: () {
                setState(() {
                  _scLoanRepCtrl.text = expRep.toStringAsFixed(0);
                });
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                decoration: BoxDecoration(
                  color: isOffMeetingRecovery ? tokens.warningBg : tokens.brandSoftBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: isOffMeetingRecovery ? tokens.warningBorder : tokens.brandSoftBorder),
                ),
                child: Text(
                  isOffMeetingRecovery
                      ? 'Arrears Due: ₦${expRep.toStringAsFixed(0)}'
                      : 'Expected: ₦${expRep.toStringAsFixed(0)}',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: isOffMeetingRecovery ? tokens.warningText : tokens.brandSoftText,
                  ),
                ),
              ),
            ),
          if (expRep > 0)
            InkWell(
              onTap: () {
                setState(() {
                  _scLoanRepCtrl.text = (expRep / 2).toStringAsFixed(0);
                });
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                decoration: BoxDecoration(
                  color: tokens.successBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: tokens.successBorder),
                ),
                child: Text(
                  'Half: ₦${(expRep / 2).toStringAsFixed(0)}',
                  style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: tokens.successText),
                ),
              ),
            ),
          if (remBal > 0 && !isOffMeetingRecovery)
            InkWell(
              onTap: () {
                setState(() {
                  _scLoanRepCtrl.text = remBal.toStringAsFixed(0);
                });
              },
              borderRadius: BorderRadius.circular(12),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                decoration: BoxDecoration(
                  color: tokens.infoBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: tokens.infoBorder),
                ),
                child: Text(
                  'Payoff: ₦${remBal.toStringAsFixed(0)}',
                  style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: tokens.infoText),
                ),
              ),
            ),
          InkWell(
            onTap: () {
              setState(() {
                _scLoanRepCtrl.clear();
              });
            },
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: tokens.borderStrong),
              ),
              child: Text(
                'Clear',
                style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: tokens.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // =========================================================================
  // TAB 2: COLLECTION HISTORY & AUDIT (app.py L6382–6978)
  // =========================================================================
  Widget _buildTab2HistoryAndAudit() {
    final tokens = IcareSurfaceTokens.of(context);
    final DateTime effHistDate = _histDate ?? ref.watch(effectiveCollectionsDateProvider);
    final dateStr = DateFormat('yyyy-MM-dd').format(effHistDate);
    final search = _histSearchCtrl.text.trim();
    final histAsync = ref.watch(collectionsHistoryProvider((dateStr: dateStr, search: search, officer: _histOfficer)));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Collection History & Audit',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: tokens.textPrimary, letterSpacing: -0.3),
        ),
        const SizedBox(height: 3),
        Text(
          'Audit posted repayments and savings.',
          style: TextStyle(fontSize: 13, color: tokens.textMuted),
        ),
        const SizedBox(height: 16),

        // Filter Controls: Filter Date & Search (app.py L6387-6398)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: tokens.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: tokens.borderSubtle),
            boxShadow: tokens.isDark
                ? null
                : const [
                    BoxShadow(color: Color(0x060F172A), blurRadius: 6, offset: Offset(0, 2)),
                  ],
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isMobile = IcareSpacing.isMobile(context);
              final datePicker = InkWell(
                onTap: () async {
                  final picked = await showDatePicker(
                    context: context,
                    initialDate: effHistDate,
                    firstDate: DateTime.now().subtract(const Duration(days: 365)),
                    lastDate: effHistDate.isAfter(DateTime.now()) ? effHistDate : DateTime.now(),
                  );
                  if (picked != null) {
                    setState(() {
                      _histDate = picked;
                      _histClientPage = 1;
                    });
                  }
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: tokens.surfaceSubtle,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: tokens.borderStrong),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.calendar_today_outlined, size: 15, color: tokens.textSecondary),
                      const SizedBox(width: 8),
                      Text(DateFormat('dd MMM yyyy').format(effHistDate), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                      const SizedBox(width: 4),
                      Icon(Icons.arrow_drop_down, size: 16, color: tokens.textMuted),
                    ],
                  ),
                ),
              );

              final searchField = TextField(
                controller: _histSearchCtrl,
                style: TextStyle(color: tokens.textPrimary),
                decoration: InputDecoration(
                  hintText: 'Search Client Name / Code / Group / Ref...',
                  hintStyle: TextStyle(color: tokens.textMuted),
                  prefixIcon: Icon(Icons.search, size: 18, color: tokens.textMuted),
                  filled: true,
                  fillColor: tokens.surfaceSubtle,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                  focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),
                ),
                onChanged: (_) => setState(() => _histClientPage = 1),
                onSubmitted: (_) => setState(() => _histClientPage = 1),
              );

              final officerFilter = SizedBox(
                width: isMobile ? double.infinity : 190,
                child: DropdownButtonFormField<String>(
                  value: _histAvailableOfficers.contains(_histOfficer) ? _histOfficer : 'All Officers',
                  isExpanded: true,
                  dropdownColor: tokens.surfaceElevated,
                  decoration: InputDecoration(
                    labelText: 'Officer',
                    labelStyle: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                    filled: true,
                    fillColor: tokens.surfaceSubtle,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),
                    isDense: true,
                  ),
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: tokens.textPrimary),
                  items: _histAvailableOfficers
                      .map((o) => DropdownMenuItem<String>(
                            value: o,
                            child: Text(o, style: TextStyle(color: tokens.textPrimary), overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: (val) {
                    if (val != null) {
                      setState(() {
                        _histOfficer = val;
                        _histClientPage = 1;
                      });
                    }
                  },
                ),
              );

              final refreshBtn = Container(
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: IconButton(
                  icon: Icon(Icons.refresh, color: tokens.textSecondary, size: 20),
                  tooltip: 'Refresh History',
                  onPressed: () => ref.invalidate(collectionsHistoryProvider),
                ),
              );

              if (isMobile) {
                return Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: datePicker),
                        const SizedBox(width: 8),
                        refreshBtn,
                      ],
                    ),
                    const SizedBox(height: 10),
                    searchField,
                    if (_histAvailableOfficers.length > 1) ...[
                      const SizedBox(height: 10),
                      officerFilter,
                    ],
                  ],
                );
              }

              return Row(
                children: [
                  datePicker,
                  const SizedBox(width: 12),
                  Expanded(child: searchField),
                  if (_histAvailableOfficers.length > 1) ...[
                    const SizedBox(width: 10),
                    officerFilter,
                  ],
                  const SizedBox(width: 10),
                  refreshBtn,
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 16),

        histAsync.when(
          loading: () => const IcareTableSkeleton(rowCount: 6, hasFilterBar: false),
          error: (err, _) => Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(10), border: Border.all(color: tokens.dangerBorder)),
            child: Text('Error loading history: ${AppErrorDetails.from(err).message}', style: TextStyle(color: tokens.dangerText, fontWeight: FontWeight.w600)),
          ),
          data: (hData) {
            final rawOfficers = (hData['available_officers'] as List<dynamic>?)
                    ?.map((e) => e.toString().trim())
                    .where((e) => e.isNotEmpty)
                    .toList() ??
                <String>[];
            final nextOfficers = <String>[
              'All Officers',
              ...rawOfficers.where((o) => o != 'All Officers'),
            ];
            if (!nextOfficers.contains(_histOfficer)) {
              nextOfficers.add(_histOfficer);
            }
            if (nextOfficers.length != _histAvailableOfficers.length ||
                !List.generate(nextOfficers.length, (i) => nextOfficers[i] == _histAvailableOfficers[i]).every((e) => e)) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  setState(() => _histAvailableOfficers = nextOfficers);
                }
              });
            }
            final totReps = (hData['total_repayments'] as num?)?.toDouble() ?? 0.0;
            final paidCnt = hData['paid_repayments_count'] ?? 0;
            final notPaidCnt = hData['not_paid_repayments_count'] ?? 0;
            final totSav = (hData['total_savings'] as num?)?.toDouble() ?? 0.0;
            final savCnt = hData['savings_deposits_count'] ?? 0;
            final totFees = (hData['total_fees'] as num?)?.toDouble() ?? 0.0;
            final grandTotal = (hData['grand_total_cash'] as num?)?.toDouble() ?? 0.0;
            final groups = (hData['groups'] as List<dynamic>?) ?? [];
            final repayments = (hData['repayments'] as List<dynamic>?) ?? [];
            final savings = (hData['savings'] as List<dynamic>?) ?? [];
            final fees = (hData['fees'] as List<dynamic>?) ?? [];
            final reversals = (hData['reversed_records'] as List<dynamic>?) ?? [];
            final eodSummary = hData['eod_summary'] as Map<String, dynamic>? ?? {};
            final eodLog = (hData['eod_log'] as List<dynamic>?) ?? [];

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top 5 Metric Summary Cards (Unified summary incl. Client Fees)
                LayoutBuilder(
                  builder: (context, constraints) {
                    final k1 = _buildHistoryKpiCard('Total Repayments', CurrencyFormatter.formatNaira(totReps), '$paidCnt Paid • $notPaidCnt Arrears', accentColor: tokens.brandPrimary, icon: Icons.assignment_turned_in_outlined);
                    final k2 = _buildHistoryKpiCard('Total Savings', CurrencyFormatter.formatNaira(totSav), '$savCnt Deposits', accentColor: tokens.infoDot, icon: Icons.savings_outlined);
                    final kFees = _buildHistoryKpiCard('Total Client Fees', CurrencyFormatter.formatNaira(totFees), '${fees.length} ${fees.length == 1 ? 'Fee Entry' : 'Fee Entries'}', accentColor: tokens.warningDot, icon: Icons.receipt_long_outlined);
                    final k3 = _buildHistoryKpiCard('Grand Total Inflow', CurrencyFormatter.formatNaira(grandTotal), 'Total Cash Collected', isGrand: true, accentColor: tokens.brandPrimary, icon: Icons.payments_outlined);
                    final k4 = _buildHistoryKpiCard('Active Groups', '${groups.length} ${groups.length == 1 ? 'Group' : 'Groups'}', '${repayments.length + savings.length + fees.length} Total Txns', accentColor: tokens.brandAccent, icon: Icons.groups_outlined);
                    if (IcareSpacing.isMobile(context)) {
                      return Column(
                        children: [
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: k1),
                                const SizedBox(width: 10),
                                Expanded(child: k2),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: kFees),
                                const SizedBox(width: 10),
                                Expanded(child: k4),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          k3,
                        ],
                      );
                    } else if (constraints.maxWidth < 900) {
                      return Column(
                        children: [
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: k1),
                                const SizedBox(width: 12),
                                Expanded(child: k2),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          IntrinsicHeight(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Expanded(child: kFees),
                                const SizedBox(width: 12),
                                Expanded(child: k4),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          k3,
                        ],
                      );
                    }
                    return IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: k1),
                          const SizedBox(width: 12),
                          Expanded(child: k2),
                          const SizedBox(width: 12),
                          Expanded(child: kFees),
                          const SizedBox(width: 12),
                          Expanded(child: k4),
                          const SizedBox(width: 12),
                          Expanded(child: k3),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 20),

                // Group Summary Section (if groups exist)
                if (!IcareSpacing.isMobile(context)) ...[
                  CoCollectionsHistoryAnalyticsSection(
                    totalRepayments: totReps,
                    totalSavings: totSav,
                    groups: groups,
                    paidCount: paidCnt is int ? paidCnt : int.tryParse('$paidCnt') ?? 0,
                    notPaidCount: notPaidCnt is int ? notPaidCnt : int.tryParse('$notPaidCnt') ?? 0,
                  ),
                  const SizedBox(height: 16),
                ],

                if (groups.isNotEmpty) ...[
                  _buildGroupSummarySection(groups, repayments.length, savings.length),
                  const SizedBox(height: 20),
                ],

                // Unified Client Collections Ledger (repayment and savings in one row)
                _buildUnifiedClientCollectionsTable(repayments, savings, dateStr),
                const SizedBox(height: 20),

                // Itemized Client Fees & Charges Audit Register
                _buildHistoryFeesAuditSection(fees, totFees, dateStr),
                const SizedBox(height: 20),

                // EOD Summary Section & Historical Log
                _buildEodSummarySection(eodSummary, eodLog, dateStr),

                // Audit Expander: Reversed Records on this Date (app.py L6947-6978)
                if (reversals.isNotEmpty) ...[
                  const SizedBox(height: 20),
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: Material(
                      color: tokens.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(color: tokens.dangerBorder),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: ExpansionTile(
                        iconColor: tokens.dangerText,
                        collapsedIconColor: tokens.dangerText,
                        title: Text(
                          'Reversed Records on this Date (Audit Trail: ${reversals.length})',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.dangerText),
                        ),
                        children: [
                          if (IcareSpacing.isMobile(context))
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                              child: Column(
                                children: reversals.map((rev) {
                                  final reason = (rev['reason'] ?? rev['note'] ?? '').toString();
                                  final refId = (rev['ref_id'] ?? '').toString();
                                  return Container(
                                    margin: const EdgeInsets.only(bottom: 8),
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: tokens.surfaceSubtle,
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(color: tokens.dangerBorder.withValues(alpha: 0.6)),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    (rev['client'] ?? '').toString(),
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                                  ),
                                                  Text(
                                                    (rev['type'] ?? '').toString(),
                                                    style: TextStyle(fontSize: 11, color: tokens.textMuted),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Column(
                                              crossAxisAlignment: CrossAxisAlignment.end,
                                              children: [
                                                Text(
                                                  CurrencyFormatter.formatNaira((rev['amount'] as num?)?.toDouble() ?? 0),
                                                  style: coTabularStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                                                ),
                                                const SizedBox(height: 2),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                  decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(4)),
                                                  child: Text('Reversed', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: tokens.dangerText)),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                        if (refId.isNotEmpty || reason.isNotEmpty) ...[
                                          const SizedBox(height: 6),
                                          Text(
                                            [if (refId.isNotEmpty) 'Ref: $refId', if (reason.isNotEmpty) reason].join(' · '),
                                            style: TextStyle(fontSize: 11, color: tokens.textSecondary),
                                          ),
                                        ],
                                      ],
                                    ),
                                  );
                                }).toList(),
                              ),
                            )
                          else
                            CoControlledHorizontalScroll(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minWidth: 680),
                              child: Table(
                                border: TableBorder.all(color: tokens.borderSubtle),
                                columnWidths: const {
                                  0: FlexColumnWidth(1.2),
                                  1: FlexColumnWidth(2),
                                  2: FlexColumnWidth(1.2),
                                  3: FlexColumnWidth(1),
                                  4: FlexColumnWidth(1.2),
                                  5: FlexColumnWidth(2.5),
                                },
                                children: [
                                  TableRow(
                                    decoration: BoxDecoration(color: tokens.dangerBg),
                                    children: [
                                      Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text('Type', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.dangerText))),
                                      Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text('Client', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.dangerText))),
                                      Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text('Amount', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.dangerText))),
                                      Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text('Status', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.dangerText))),
                                      Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text('Ref ID', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.dangerText))),
                                      Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text('Note / Reason', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.dangerText))),
                                    ],
                                  ),
                                  ...reversals.map((rev) {
                                    return TableRow(
                                      children: [
                                        Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text(rev['type'] ?? '', style: TextStyle(fontSize: 11, color: tokens.textPrimary))),
                                        Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text(rev['client'] ?? '', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary))),
                                        Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text(CurrencyFormatter.formatNaira((rev['amount'] as num?)?.toDouble() ?? 0), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary))),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(4)),
                                            child: Text('Reversed', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.dangerText), textAlign: TextAlign.center),
                                          ),
                                        ),
                                        Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text((rev['ref_id'] ?? '').toString(), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textSecondary))),
                                        Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8), child: Text(rev['reason'] ?? rev['note'] ?? '', style: TextStyle(fontSize: 11, color: tokens.textSecondary))),
                                      ],
                                    );
                                  }),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildHistoryKpiCard(String label, String value, String subtitle, {bool isGrand = false, Color? accentColor, IconData? icon}) {
    final tokens = IcareSurfaceTokens.of(context);
    final effectiveColor = accentColor ?? (isGrand ? tokens.brandPrimary : tokens.infoDot);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isGrand ? tokens.brandSoftBg : tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isGrand ? tokens.brandSoftBorder : tokens.borderSubtle,
          width: 1,
        ),
        boxShadow: tokens.isDark
            ? null
            : const [
                BoxShadow(color: Color(0x060F172A), blurRadius: 4, offset: Offset(0, 1)),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                    color: isGrand ? tokens.brandSoftText : tokens.textMuted,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (icon != null) ...[
                const SizedBox(width: 4),
                Container(
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: effectiveColor.withValues(alpha: tokens.isDark ? 0.18 : 0.08),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Icon(icon, size: 14, color: effectiveColor),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: isGrand ? tokens.brandSoftText : tokens.textPrimary,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 11,
              color: isGrand ? tokens.brandPrimary : tokens.textMuted,
              fontWeight: FontWeight.w500,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildGroupSummarySection(List<dynamic> groups, int repCount, int savCount) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.isDark
            ? null
            : const [
                BoxShadow(color: Color(0x040F172A), blurRadius: 4, offset: Offset(0, 1)),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: tokens.infoBg,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Icon(Icons.workspaces_outlined, size: 16, color: tokens.infoDot),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Group Breakdown (${groups.length})',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: tokens.surfaceSubtle,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  '${groups.fold<int>(0, (acc, g) => acc + ((g['paying_members_count'] as num?)?.toInt() ?? 0))} Paying Clients',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final isMobile = IcareSpacing.isMobile(context);
              if (isMobile) {
                return Column(
                  children: groups.map((g) {
                    final gName = g['group_name'] ?? 'Unnamed Group';
                    final totRep = (g['total_repayment'] as num?)?.toDouble() ?? 0.0;
                    final memSav = (g['member_savings'] as num?)?.toDouble() ?? 0.0;
                    final grpSav = (g['group_savings'] as num?)?.toDouble() ?? 0.0;
                    final totSav = (g['total_savings'] as num?)?.toDouble() ?? 0.0;
                    final grpTotal = (g['grand_total'] as num?)?.toDouble() ?? 0.0;
                    final payingCnt = g['paying_members_count'] ?? 0;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.surfaceSubtle,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Expanded(
                                child: Text(
                                  gName,
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: tokens.successBg,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  '$payingCnt Clients',
                                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: tokens.successText),
                                ),
                              ),
                            ],
                          ),
                          Divider(height: 16, color: tokens.borderSubtle),
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Loan Repayment', style: TextStyle(fontSize: 10, color: tokens.textMuted)),
                                    const SizedBox(height: 2),
                                    Text(
                                      CurrencyFormatter.formatNaira(totRep),
                                      style: coTabularStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.brandPrimary),
                                    ),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('Total Savings', style: TextStyle(fontSize: 10, color: tokens.textMuted)),
                                    const SizedBox(height: 2),
                                    Text(
                                      CurrencyFormatter.formatNaira(totSav),
                                      style: coTabularStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.infoText),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              Text(
                                'Mem: ${CurrencyFormatter.formatNaira(memSav)} • Grp: ${CurrencyFormatter.formatNaira(grpSav)}',
                                style: TextStyle(fontSize: 10, color: tokens.textMuted),
                              ),
                              Text(
                                'Total: ${CurrencyFormatter.formatNaira(grpTotal)}',
                                style: coTabularStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                );
              }

              return CoControlledHorizontalScroll(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: constraints.maxWidth > 780 ? constraints.maxWidth : 780),
                  child: Table(
                    border: TableBorder.all(color: tokens.borderSubtle),
                    columnWidths: const {
                      0: FlexColumnWidth(2.2),
                      1: FlexColumnWidth(1.6),
                      2: FlexColumnWidth(1.4),
                      3: FlexColumnWidth(1.4),
                      4: FlexColumnWidth(1.4),
                      5: FlexColumnWidth(1.8),
                      6: FlexColumnWidth(1.3),
                    },
                    children: [
                      TableRow(
                        decoration: BoxDecoration(color: tokens.surfaceSubtle),
                        children: [
                          Padding(padding: const EdgeInsets.all(10), child: Text('Group Name', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                          Padding(padding: const EdgeInsets.all(10), child: Text('Total Repayment (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                          Padding(padding: const EdgeInsets.all(10), child: Text('Member Savings (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                          Padding(padding: const EdgeInsets.all(10), child: Text('Group Savings (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                          Padding(padding: const EdgeInsets.all(10), child: Text('Total Savings (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                          Padding(padding: const EdgeInsets.all(10), child: Text('Grand Total Collected (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                          Padding(padding: const EdgeInsets.all(10), child: Text('Paying Members', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                        ],
                      ),
                      ...groups.map((g) {
                        return TableRow(
                          children: [
                            Padding(padding: const EdgeInsets.all(10), child: Text(g['group_name'] ?? '', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text(CurrencyFormatter.formatNaira((g['total_repayment'] as num?)?.toDouble() ?? 0), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text(CurrencyFormatter.formatNaira((g['member_savings'] as num?)?.toDouble() ?? 0), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text(CurrencyFormatter.formatNaira((g['group_savings'] as num?)?.toDouble() ?? 0), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text(CurrencyFormatter.formatNaira((g['total_savings'] as num?)?.toDouble() ?? 0), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text(CurrencyFormatter.formatNaira((g['grand_total'] as num?)?.toDouble() ?? 0), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('${g['paying_members_count'] ?? 0} Clients', style: TextStyle(fontSize: 11, color: tokens.textSecondary))),
                          ],
                        );
                      }),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildUnifiedClientCollectionsTable(List<dynamic> repayments, List<dynamic> savings, String dateStr) {
    final tokens = IcareSurfaceTokens.of(context);
    final Map<String, Map<String, dynamic>> clientMap = {};

    for (final r in repayments) {
      final cid = (r['client_id'] ?? r['client_code'] ?? r['client_name'] ?? '').toString();
      if (cid.isEmpty) continue;
      final cname = r['client_name']?.toString() ?? 'Client';
      final ccode = r['client_code']?.toString() ?? cid;
      final gname = r['group_name']?.toString() ?? '-';
      final prod = r['product']?.toString() ?? '-';
      final exp = (r['expected_amount'] ?? r['expected'] as num?)?.toDouble() ?? 0.0;
      final paid = (r['amount_paid'] as num?)?.toDouble() ?? 0.0;
      final stat = (r['status'] ?? (paid > 0 ? 'PAID' : 'NOT PAID')).toString();
      final rawRepTime = r['time']?.toString() ?? '';
      final time = (rawRepTime == '00:00' || rawRepTime == '0:00' || rawRepTime == '—') ? '' : rawRepTime;
      final off = r['officer']?.toString() ?? '';
      final note = r['note']?.toString() ?? '';
      final refId = (r['ref_id'] ?? '').toString();
      if (!clientMap.containsKey(cid)) {
        clientMap[cid] = {
          'client_id': cid,
          'client_name': cname,
          'client_code': ccode,
          'group_name': gname,
          'product': prod,
          'expected_repayment': exp,
          'repayment_paid': paid,
          'repayment_status': stat,
          'savings_deposited': 0.0,
          'time': time,
          'officer': off,
          'note': note,
          'ref_id': refId,
          'is_off_meeting_recovery': note.toLowerCase().contains('off-meeting overdue recovery'),
        };
      } else {
        final entry = clientMap[cid]!;
        entry['expected_repayment'] = (entry['expected_repayment'] as double) + exp;
        entry['repayment_paid'] = (entry['repayment_paid'] as double) + paid;
        if (entry['product'] == '-' && prod != '-') entry['product'] = prod;
        if (entry['group_name'] == '-' && gname != '-') entry['group_name'] = gname;
        if (entry['repayment_status'] == 'NOT PAID' && paid > 0) entry['repayment_status'] = stat;
        if (note.toLowerCase().contains('off-meeting overdue recovery')) {
          entry['is_off_meeting_recovery'] = true;
        }
        final currTime = entry['time'] as String? ?? '';
        if (time.isNotEmpty && (currTime.isEmpty || currTime == '00:00' || currTime == '0:00' || currTime == '—')) {
          entry['time'] = time;
        }
        if (off.isNotEmpty && (entry['officer'] as String).isEmpty) entry['officer'] = off;
      }
    }

    for (final s in savings) {
      final cid = (s['client_id'] ?? s['client_code'] ?? s['client_name'] ?? '').toString();
      if (cid.isEmpty) continue;
      final cname = s['client_name']?.toString() ?? 'Client';
      final ccode = s['client_code']?.toString() ?? cid;
      final gname = s['group_name']?.toString() ?? '-';
      final savAmt = (s['deposit_amount'] as num?)?.toDouble() ?? 0.0;
      final rawSavTime = s['time']?.toString() ?? '';
      final time = (rawSavTime == '00:00' || rawSavTime == '0:00' || rawSavTime == '—') ? '' : rawSavTime;
      final off = s['officer']?.toString() ?? '';
      final note = s['remarks']?.toString() ?? '';
      final refId = (s['ref_id'] ?? '').toString();
      if (!clientMap.containsKey(cid)) {
        clientMap[cid] = {
          'client_id': cid,
          'client_name': cname,
          'client_code': ccode,
          'group_name': gname,
          'product': '-',
          'expected_repayment': 0.0,
          'repayment_paid': 0.0,
          'repayment_status': '-',
          'savings_deposited': savAmt,
          'time': time,
          'officer': off,
          'note': note,
          'ref_id': refId,
          'is_off_meeting_recovery': note.toLowerCase().contains('off-meeting overdue recovery'),
        };
      } else {
        final entry = clientMap[cid]!;
        entry['savings_deposited'] = (entry['savings_deposited'] as double) + savAmt;
        if (entry['group_name'] == '-' && gname != '-') entry['group_name'] = gname;
        if (note.toLowerCase().contains('off-meeting overdue recovery')) {
          entry['is_off_meeting_recovery'] = true;
        }
        final currTime = entry['time'] as String? ?? '';
        if (time.isNotEmpty && (currTime.isEmpty || currTime == '00:00' || currTime == '0:00' || currTime == '—')) {
          entry['time'] = time;
        }
        if (off.isNotEmpty && (entry['officer'] as String).isEmpty) entry['officer'] = off;
      }
    }

    final allList = clientMap.values.toList();
    final search = _histSearchCtrl.text.trim().toLowerCase();

    // Counts for filter chips
    final totalCount = allList.length;
    final paidCount = allList.where((c) {
      final rep = (c['repayment_paid'] as num?)?.toDouble() ?? 0.0;
      final stat = (c['repayment_status'] ?? '').toString().toUpperCase();
      return rep > 0 || stat == 'PAID';
    }).length;
    final arrearsCount = allList.where((c) {
      final stat = (c['repayment_status'] ?? '').toString().toUpperCase();
      final exp = (c['expected_repayment'] as num?)?.toDouble() ?? 0.0;
      final rep = (c['repayment_paid'] as num?)?.toDouble() ?? 0.0;
      return stat == 'NOT PAID' || (exp > 0 && rep < exp);
    }).length;
    final savingsCount = allList.where((c) {
      final sav = (c['savings_deposited'] as num?)?.toDouble() ?? 0.0;
      return sav > 0;
    }).length;

    // Filter by search text
    var filteredList = allList;
    if (search.isNotEmpty) {
      filteredList = filteredList.where((c) {
        final cname = (c['client_name'] ?? '').toString().toLowerCase();
        final ccode = (c['client_code'] ?? '').toString().toLowerCase();
        final gname = (c['group_name'] ?? '').toString().toLowerCase();
        final note = (c['note'] ?? '').toString().toLowerCase();
        final refId = (c['ref_id'] ?? '').toString().toLowerCase();
        return cname.contains(search) || ccode.contains(search) || gname.contains(search) || note.contains(search) || refId.contains(search);
      }).toList();
    }

    // Filter by status chip
    if (_histStatusFilter == 'PAID') {
      filteredList = filteredList.where((c) {
        final rep = (c['repayment_paid'] as num?)?.toDouble() ?? 0.0;
        final stat = (c['repayment_status'] ?? '').toString().toUpperCase();
        return rep > 0 || stat == 'PAID';
      }).toList();
    } else if (_histStatusFilter == 'ARREARS') {
      filteredList = filteredList.where((c) {
        final stat = (c['repayment_status'] ?? '').toString().toUpperCase();
        final exp = (c['expected_repayment'] as num?)?.toDouble() ?? 0.0;
        final rep = (c['repayment_paid'] as num?)?.toDouble() ?? 0.0;
        return stat == 'NOT PAID' || (exp > 0 && rep < exp);
      }).toList();
    } else if (_histStatusFilter == 'SAVINGS') {
      filteredList = filteredList.where((c) {
        final sav = (c['savings_deposited'] as num?)?.toDouble() ?? 0.0;
        return sav > 0;
      }).toList();
    }

    // Pagination calculations (limits long scrolling to 10 clients per page)
    final totalFiltered = filteredList.length;
    final totalPages = totalFiltered == 0 ? 1 : ((totalFiltered - 1) ~/ _histPageSize) + 1;
    if (_histClientPage > totalPages) _histClientPage = totalPages;
    if (_histClientPage < 1) _histClientPage = 1;
    final startIndex = (totalFiltered == 0) ? 0 : (_histClientPage - 1) * _histPageSize;
    final endIndex = (startIndex + _histPageSize).clamp(0, totalFiltered);
    final pageItems = (totalFiltered == 0) ? <Map<String, dynamic>>[] : filteredList.sublist(startIndex, endIndex);

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: tokens.isDark
            ? null
            : const [
                BoxShadow(color: Color(0x040F172A), blurRadius: 4, offset: Offset(0, 1)),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Section Title & Counter
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Client Collection & Savings Ledger', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
                    const SizedBox(height: 2),
                    Text('Client Collections & Savings • $totalCount Records', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Filter Chips Row
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _buildHistFilterChip('ALL', 'All ($totalCount)'),
                const SizedBox(width: 8),
                _buildHistFilterChip('PAID', 'Paid ($paidCount)'),
                const SizedBox(width: 8),
                _buildHistFilterChip('ARREARS', 'Arrears ($arrearsCount)'),
                const SizedBox(width: 8),
                _buildHistFilterChip('SAVINGS', 'Savings ($savingsCount)'),
              ],
            ),
          ),
          const SizedBox(height: 14),

          // Data Body: Empty vs Mobile Cards vs Desktop Table
          if (filteredList.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(32),
              decoration: BoxDecoration(color: tokens.surfaceSubtle, borderRadius: BorderRadius.circular(8)),
              child: Center(
                child: Text('No client repayments or savings deposits match this filter.', style: TextStyle(color: tokens.textMuted, fontSize: 13)),
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final isMobile = IcareSpacing.isMobile(context);
                if (isMobile) {
                  return Column(
                    children: pageItems.map((c) => _buildMobileClientHistoryCard(c)).toList(),
                  );
                }

                return CoControlledHorizontalScroll(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: constraints.maxWidth > 920 ? constraints.maxWidth : 920),
                    child: Table(
                      border: TableBorder.all(color: tokens.borderSubtle),
                      columnWidths: const {
                        0: FlexColumnWidth(2.2), // Client
                        1: FlexColumnWidth(1.4), // Group
                        2: FlexColumnWidth(1.2), // Product
                        3: FlexColumnWidth(1.4), // Expected
                        4: FlexColumnWidth(1.4), // Rep Paid
                        5: FlexColumnWidth(1.1), // Status
                        6: FlexColumnWidth(1.4), // Savings
                        7: FlexColumnWidth(1.5), // Total
                        8: FlexColumnWidth(1.6), // Officer / Time
                      },
                      children: [
                        TableRow(
                          decoration: BoxDecoration(color: tokens.surfaceSubtle),
                          children: [
                            Padding(padding: const EdgeInsets.all(10), child: Text('Client Name (Code)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('Group', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('Product', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('Expected Rep. (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('Loan Repayment (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('Status', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('Savings Deposit (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('Total Cash (₦)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(10), child: Text('Officer / Time', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                          ],
                        ),
                        ...pageItems.map((c) {
                          final cname = c['client_name']?.toString() ?? '';
                          final ccode = c['client_code']?.toString() ?? '';
                          final gname = c['group_name']?.toString() ?? '-';
                          final prod = c['product']?.toString() ?? '-';
                          final exp = (c['expected_repayment'] as num?)?.toDouble() ?? 0.0;
                          final repPaid = (c['repayment_paid'] as num?)?.toDouble() ?? 0.0;
                          final stat = c['repayment_status']?.toString() ?? '-';
                          final savPaid = (c['savings_deposited'] as num?)?.toDouble() ?? 0.0;
                          final isOffMtgRec = c['is_off_meeting_recovery'] == true ||
                              (c['note']?.toString().toLowerCase().contains('off-meeting overdue recovery') ?? false);
                          final totalCash = repPaid + savPaid;
                          final off = c['officer']?.toString() ?? '';
                          final time = c['time']?.toString() ?? '';

                          return TableRow(
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(10),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(cname, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                                    const SizedBox(height: 2),
                                    Text(ccode, style: TextStyle(fontSize: 10.5, color: tokens.textMuted)),
                                  ],
                                ),
                              ),
                              Padding(padding: const EdgeInsets.all(10), child: Text(gname, style: TextStyle(fontSize: 11, color: tokens.textSecondary))),
                              Padding(padding: const EdgeInsets.all(10), child: Text(prod, style: TextStyle(fontSize: 11, color: tokens.textSecondary))),
                              Padding(padding: const EdgeInsets.all(10), child: Text(exp > 0 ? CurrencyFormatter.formatNaira(exp) : '—', style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                              Padding(padding: const EdgeInsets.all(10), child: Text(repPaid > 0 ? CurrencyFormatter.formatNaira(repPaid) : '—', style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w600, color: repPaid > 0 ? tokens.textPrimary : tokens.textMuted))),
                              Padding(
                                padding: const EdgeInsets.all(10),
                                child: Wrap(
                                  spacing: 4,
                                  runSpacing: 4,
                                  children: [
                                    _buildStatusBadge(stat),
                                    if (isOffMtgRec)
                                      const IcareStatusBadge(
                                        label: 'Off-Meeting Recovery',
                                        variant: IcareBadgeVariant.warning,
                                        showDot: false,
                                      ),
                                  ],
                                ),
                              ),
                              Padding(padding: const EdgeInsets.all(10), child: Text(savPaid > 0 ? CurrencyFormatter.formatNaira(savPaid) : '—', style: coTabularStyle(fontSize: 11, color: savPaid > 0 ? tokens.brandPrimary : tokens.textMuted, fontWeight: FontWeight.w600))),
                              Padding(padding: const EdgeInsets.all(10), child: Text(totalCash > 0 ? CurrencyFormatter.formatNaira(totalCash) : '—', style: coTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: totalCash > 0 ? tokens.textPrimary : tokens.textMuted))),
                              Padding(
                                padding: const EdgeInsets.all(10),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (off.isNotEmpty) Text(off, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                                    if (time.isNotEmpty && time != '00:00' && time != '0:00')
                                      Text(time, style: TextStyle(fontSize: 10, color: tokens.textMuted))
                                    else
                                      Text('—', style: TextStyle(fontSize: 10, color: tokens.textMuted)),
                                  ],
                                ),
                              ),
                            ],
                          );
                        }),
                      ],
                    ),
                  ),
                );
              },
            ),

          // Pagination Bar (Eliminates long scrolling)
          if (totalFiltered > 0)
            Container(
              margin: const EdgeInsets.only(top: 14),
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: tokens.borderSubtle, width: 1)),
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  Text(
                    'Showing ${startIndex + 1}–$endIndex of $totalFiltered',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: tokens.textMuted),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _histClientPage > 1
                            ? () => setState(() => _histClientPage--)
                            : null,
                        icon: const Icon(Icons.chevron_left, size: 16),
                        label: const Text('Prev', style: TextStyle(fontSize: 12)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: tokens.textSecondary,
                          side: BorderSide(color: tokens.borderStrong),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Text(
                          '$_histClientPage / $totalPages',
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                        ),
                      ),
                      OutlinedButton.icon(
                        onPressed: _histClientPage < totalPages
                            ? () => setState(() => _histClientPage++)
                            : null,
                        icon: const Icon(Icons.chevron_right, size: 16),
                        label: const Text('Next', style: TextStyle(fontSize: 12)),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: tokens.textSecondary,
                          side: BorderSide(color: tokens.borderStrong),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHistFilterChip(String filterKey, String label) {
    final tokens = IcareSurfaceTokens.of(context);
    final isSelected = _histStatusFilter == filterKey;
    return InkWell(
      onTap: () {
        setState(() {
          _histStatusFilter = filterKey;
          _histClientPage = 1;
        });
      },
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected ? tokens.brandSoftBg : tokens.surfaceSubtle,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isSelected ? tokens.brandPrimary : tokens.borderStrong,
            width: isSelected ? 1.5 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            color: isSelected ? tokens.brandSoftText : tokens.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildMobileClientHistoryCard(Map<String, dynamic> c) {
    final tokens = IcareSurfaceTokens.of(context);
    final cname = c['client_name']?.toString() ?? '';
    final ccode = c['client_code']?.toString() ?? '';
    final gname = c['group_name']?.toString() ?? '-';
    final prod = c['product']?.toString() ?? '-';
    final exp = (c['expected_repayment'] as num?)?.toDouble() ?? 0.0;
    final repPaid = (c['repayment_paid'] as num?)?.toDouble() ?? 0.0;
    final stat = c['repayment_status']?.toString() ?? '-';
    final savPaid = (c['savings_deposited'] as num?)?.toDouble() ?? 0.0;
    final isOffMtgRec = c['is_off_meeting_recovery'] == true ||
        (c['note']?.toString().toLowerCase().contains('off-meeting overdue recovery') ?? false);
    final totalCash = repPaid + savPaid;
    final off = c['officer']?.toString() ?? '';
    final time = c['time']?.toString() ?? '';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cname,
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$ccode • $gname${prod != '-' ? ' • $prod' : ''}',
                      style: TextStyle(fontSize: 11, color: tokens.textMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                alignment: WrapAlignment.end,
                children: [
                  _buildStatusBadge(stat),
                  if (isOffMtgRec)
                    const IcareStatusBadge(
                      label: 'Off-Meeting Recovery',
                      variant: IcareBadgeVariant.warning,
                      showDot: false,
                    ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Loan Repaid', style: TextStyle(fontSize: 10, color: tokens.textMuted)),
                      const SizedBox(height: 1),
                      Text(
                        repPaid > 0 ? CurrencyFormatter.formatNaira(repPaid) : '—',
                        overflow: TextOverflow.ellipsis,
                        style: coTabularStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: repPaid > 0 ? tokens.brandPrimary : tokens.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Text('Savings Deposit', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10, color: tokens.textMuted)),
                      const SizedBox(height: 1),
                      Text(
                        savPaid > 0 ? CurrencyFormatter.formatNaira(savPaid) : '—',
                        overflow: TextOverflow.ellipsis,
                        style: coTabularStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: savPaid > 0 ? tokens.infoText : tokens.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('Total Cash', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                      const SizedBox(height: 1),
                      Text(
                        totalCash > 0 ? CurrencyFormatter.formatNaira(totalCash) : '—',
                        overflow: TextOverflow.ellipsis,
                        style: coTabularStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: totalCash > 0 ? tokens.textPrimary : tokens.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (exp > 0) ...[
            const SizedBox(height: 6),
            Text(
              'Expected Repayment: ${CurrencyFormatter.formatNaira(exp)}',
              style: TextStyle(fontSize: 10.5, color: tokens.textMuted),
            ),
          ],
          if (off.isNotEmpty || (time.isNotEmpty && time != '00:00' && time != '0:00')) ...[
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                if (off.isNotEmpty)
                  Text('Officer: $off', style: TextStyle(fontSize: 10.5, color: tokens.textMuted, fontWeight: FontWeight.w500))
                else
                  const SizedBox.shrink(),
                if (time.isNotEmpty && time != '00:00' && time != '0:00')
                  Text(time, style: coTabularStyle(fontSize: 10.5, fontWeight: FontWeight.w500, color: tokens.textMuted))
                else
                  const SizedBox.shrink(),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _formatFeeTypeLabel(String rawType, dynamic feeLabel) {
    final explicit = feeLabel?.toString().trim() ?? '';
    if (explicit.isNotEmpty) return explicit;
    return switch (rawType.trim().toUpperCase()) {
      'PROCESSING_FEE' || 'APP_FEE' || 'CREDIT_FORM' => 'Credit Form / App Fee',
      'PASSBOOK' => 'Pass Book',
      'MISC_FEE' => 'Misc Fee (Misc Savings)',
      'CREDIT_FORM_DAMAGE' => 'Credit Form Damage',
      'BONUS' => 'Bonus',
      _ => rawType.isEmpty ? 'Client Fee' : rawType,
    };
  }

  Widget _buildHistoryFeesAuditSection(List<dynamic> fees, double totFees, String dateStr) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Recorded Client Fees & Charges',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    'Itemized client-attributed fee register for $dateStr',
                    style: TextStyle(fontSize: 12, color: tokens.textMuted),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: tokens.warningBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: tokens.warningBorder),
                ),
                child: Text(
                  '${CurrencyFormatter.formatNaira(totFees)} · ${fees.length} ${fees.length == 1 ? 'Entry' : 'Entries'}',
                  style: coTabularStyle(fontSize: 12, fontWeight: FontWeight.w800, color: tokens.warningText),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (fees.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Text(
                'No client fees recorded on $dateStr for the selected filter.',
                style: TextStyle(fontSize: 12, color: tokens.textMuted),
              ),
            )
          else
            LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth < 680) {
                  return Column(
                    children: fees.map((raw) {
                      final f = raw as Map<String, dynamic>;
                      final cName = f['client_name']?.toString() ?? 'Unknown Client';
                      final cCode = f['client_code']?.toString() ?? '';
                      final fTypeRaw = f['fee_type']?.toString() ?? '';
                      final fLabel = _formatFeeTypeLabel(fTypeRaw, f['fee_label']);
                      final amt = (f['amount'] as num?)?.toDouble() ?? 0.0;
                      final colOff = f['collecting_officer']?.toString() ?? '';
                      final manOff = f['managing_officer']?.toString() ?? '';
                      final ref = f['reference']?.toString() ?? '';
                      final rem = f['remarks']?.toString() ?? '';

                      return Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: tokens.surfaceSubtle,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: tokens.borderSubtle),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(cName, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                                      if (cCode.isNotEmpty)
                                        Text(cCode, style: coTabularStyle(fontSize: 11, color: tokens.textMuted)),
                                    ],
                                  ),
                                ),
                                Text(
                                  CurrencyFormatter.formatNaira(amt, showDecimals: true),
                                  style: coTabularStyle(fontSize: 13, fontWeight: FontWeight.w800, color: tokens.warningText),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                IcareStatusBadge(label: fLabel, variant: IcareBadgeVariant.warning),
                                if (colOff.isNotEmpty)
                                  Text('Collector: $colOff', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textSecondary)),
                                if (manOff.isNotEmpty)
                                  Text('Custodian: $manOff', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.brandPrimary)),
                              ],
                            ),
                            if (ref.isNotEmpty || rem.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                [if (ref.isNotEmpty) ref, if (rem.isNotEmpty) rem].join(' · '),
                                style: TextStyle(fontSize: 11, color: tokens.textMuted),
                              ),
                            ],
                          ],
                        ),
                      );
                    }).toList(),
                  );
                }

                return CoControlledHorizontalScroll(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 760),
                    child: Table(
                      border: TableBorder.all(color: tokens.borderSubtle),
                      columnWidths: const {
                        0: FlexColumnWidth(2.0),
                        1: FlexColumnWidth(1.6),
                        2: FlexColumnWidth(1.1),
                        3: FlexColumnWidth(1.8),
                        4: FlexColumnWidth(2.3),
                      },
                      children: [
                        TableRow(
                          decoration: BoxDecoration(color: tokens.surfaceElevated),
                          children: [
                            Padding(padding: const EdgeInsets.all(8), child: Text('Client', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(8), child: Text('Fee Category', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(8), child: Text('Amount', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(8), child: Text('Officer / Custody', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                            Padding(padding: const EdgeInsets.all(8), child: Text('Reference / Remarks', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                          ],
                        ),
                        ...fees.map((raw) {
                          final f = raw as Map<String, dynamic>;
                          final cName = f['client_name']?.toString() ?? 'Unknown Client';
                          final cCode = f['client_code']?.toString() ?? '';
                          final fTypeRaw = f['fee_type']?.toString() ?? '';
                          final fLabel = _formatFeeTypeLabel(fTypeRaw, f['fee_label']);
                          final amt = (f['amount'] as num?)?.toDouble() ?? 0.0;
                          final colOff = f['collecting_officer']?.toString() ?? '-';
                          final manOff = f['managing_officer']?.toString() ?? '';
                          final ref = f['reference']?.toString() ?? '';
                          final rem = f['remarks']?.toString() ?? '';
                          final officerText = manOff.isNotEmpty ? '$colOff\nCustodian: $manOff' : colOff;
                          final refRem = [if (ref.isNotEmpty) ref, if (rem.isNotEmpty) rem].join('\n');

                          return TableRow(
                            children: [
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(cCode.isNotEmpty ? '$cName\n$cCode' : cName, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary)),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(fLabel, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.warningText)),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(CurrencyFormatter.formatNaira(amt, showDecimals: true), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(officerText, style: TextStyle(fontSize: 11, color: tokens.textSecondary)),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(refRem.isEmpty ? '-' : refRem, style: TextStyle(fontSize: 11, color: tokens.textMuted)),
                              ),
                            ],
                          );
                        }),
                      ],
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildEodSummarySection(Map<String, dynamic> eodSummary, List<dynamic> eodLog, String dateStr) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: tokens.surface, borderRadius: BorderRadius.circular(8), border: Border.all(color: tokens.borderSubtle)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('End of Day (EOD) Inputs & Fee Summary', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: tokens.textPrimary)),
          const SizedBox(height: 4),
          Text('Daily cash inputs & auxiliary fees for $dateStr', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final isMobile = IcareSpacing.isMobile(context);
              final itemWidth = isMobile
                  ? ((constraints.maxWidth - 10) / 2).floorToDouble()
                  : (constraints.maxWidth >= 900
                      ? ((constraints.maxWidth - 36) / 4).floorToDouble()
                      : ((constraints.maxWidth - 24) / 3).floorToDouble());
              return Wrap(
                spacing: isMobile ? 10 : 12,
                runSpacing: 10,
                children: [
                  _buildEodMetricItem('B/F Opening Cash', eodSummary['opening_cash'], width: itemWidth),
                  _buildEodMetricItem('Bank Deposited', eodSummary['bank_deposit'], width: itemWidth),
                  _buildEodMetricItem('Office Expenses', eodSummary['office_expenses'], width: itemWidth),
                  _buildEodMetricItem('Credit Form / App Fee', eodSummary['app_fee'], width: itemWidth),
                  _buildEodMetricItem('Passbook Fees', eodSummary['passbook'], width: itemWidth),
                  _buildEodMetricItem('Misc Fees', eodSummary['misc_fees'], width: itemWidth),
                  _buildEodMetricItem('Credit Form Damage', eodSummary['form_damage'], width: itemWidth),
                  _buildEodMetricItem('Staff Bonus', eodSummary['bonus'], width: itemWidth),
                ],
              );
            },
          ),
          const SizedBox(height: 16),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: Material(
              color: tokens.surfaceSubtle,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
                side: BorderSide(color: tokens.borderSubtle),
              ),
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                iconColor: tokens.textMuted,
                collapsedIconColor: tokens.textMuted,
                title: Text('Daily EOD Inputs History Log', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary)),
                children: [
                  if (eodLog.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text('No historical EOD inputs found for this filter.', style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                    )
                  else
                    CoControlledHorizontalScroll(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minWidth: 960),
                        child: Table(
                          border: TableBorder.all(color: tokens.borderSubtle),
                          columnWidths: const {
                            0: FlexColumnWidth(1.2),
                            1: FlexColumnWidth(1.8),
                            2: FlexColumnWidth(1.2),
                            3: FlexColumnWidth(1.2),
                            4: FlexColumnWidth(1.2),
                            5: FlexColumnWidth(1.1),
                            6: FlexColumnWidth(1.1),
                            7: FlexColumnWidth(1.1),
                            8: FlexColumnWidth(1.2),
                            9: FlexColumnWidth(1.1),
                            10: FlexColumnWidth(1.3),
                          },
                          children: [
                            TableRow(
                              decoration: BoxDecoration(color: tokens.surfaceElevated),
                              children: [
                                Padding(padding: const EdgeInsets.all(8), child: Text('Date', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('Officer', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('B/F Cash', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('Bank Deposit', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('Expenses', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('App Fee', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('Passbook', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('Misc Fees', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('Form Damage', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('Bonus', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                                Padding(padding: const EdgeInsets.all(8), child: Text('Closing Cash', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11, color: tokens.textSecondary))),
                              ],
                            ),
                            ...eodLog.map((log) {
                              final bf = (log['B/F Cash'] as num?)?.toDouble() ?? 0.0;
                              final bd = (log['Bank Deposit'] as num?)?.toDouble() ?? 0.0;
                              final exp = (log['Expenses'] as num?)?.toDouble() ?? 0.0;
                              final appF = (log['App Fee'] as num?)?.toDouble() ?? 0.0;
                              final pb = (log['Passbook'] as num?)?.toDouble() ?? 0.0;
                              final misc = (log['Misc Fees'] as num?)?.toDouble() ?? 0.0;
                              final fd = (log['Form Damage'] as num?)?.toDouble() ?? 0.0;
                              final bon = (log['Bonus'] as num?)?.toDouble() ?? 0.0;
                              final cc = (log['Closing Cash'] as num?)?.toDouble() ?? 0.0;
                              return TableRow(
                                children: [
                                  Padding(padding: const EdgeInsets.all(8), child: Text(log['Date']?.toString() ?? '', style: TextStyle(fontSize: 11, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(log['Officer']?.toString() ?? '', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(bf), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(bd), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(exp), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(appF), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(pb), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(misc), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(fd), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(bon), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textPrimary))),
                                  Padding(padding: const EdgeInsets.all(8), child: Text(CurrencyFormatter.formatNaira(cc), style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w700, color: tokens.textPrimary))),
                                ],
                              );
                            }),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEodMetricItem(String label, dynamic val, {double? width}) {
    final tokens = IcareSurfaceTokens.of(context);
    final dVal = (val as num?)?.toDouble() ?? 0.0;
    return Container(
      width: width ?? 160,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: tokens.surfaceSubtle, borderRadius: BorderRadius.circular(6), border: Border.all(color: tokens.borderSubtle)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 10, color: tokens.textMuted, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              CurrencyFormatter.formatNaira(dVal),
              maxLines: 1,
              softWrap: false,
              style: coTabularStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBadge(String status) {
    final tokens = IcareSurfaceTokens.of(context);
    final clean = status.replaceAll('_', ' ').trim().toUpperCase();
    Color bg = tokens.successBg;
    Color fg = tokens.successText;
    if (clean == 'NOT PAID') {
      bg = tokens.dangerBg;
      fg = tokens.dangerText;
    } else if (clean == 'PART PAID') {
      bg = tokens.warningBg;
      fg = tokens.warningText;
    } else if (clean == 'EXCESS') {
      bg = tokens.infoBg;
      fg = tokens.infoText;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        clean.isEmpty ? 'PAID' : clean,
        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: fg),
        textAlign: TextAlign.center,
      ),
    );
  }

  // =========================================================================

  // TAB 3: ERROR CORRECTION & REVERSAL HUB (app.py L6980–7259)

  // =========================================================================

  Widget _buildTab3ErrorCorrection() {

    final tokens = IcareSurfaceTokens.of(context);

    final DateTime effRevDate = _revDate ?? ref.watch(effectiveCollectionsDateProvider);

    final dateStr = DateFormat('yyyy-MM-dd').format(effRevDate);

    final search = _revSearchCtrl.text.trim();

    final revOptsAsync = ref.watch(reversalOptionsProvider((category: _revCategory, dateStr: dateStr, allRecent: _revAllRecent, search: search)));

    final revReqsAsync = ref.watch(reversalRequestsProvider);

    return Column(

      crossAxisAlignment: CrossAxisAlignment.start,

      children: [

        // Title & Description

        Text(

          'Error Correction & Reversal Hub',

          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: tokens.textPrimary, letterSpacing: -0.3),

        ),

        const SizedBox(height: 3),

        Text(

          'Flag erroneous collections for review.',

          style: TextStyle(fontSize: 13, color: tokens.textMuted),

        ),

        const SizedBox(height: 16),

        // 1. Category & Date Filter Bar (app.py L6987-7000)

        Container(

          padding: const EdgeInsets.all(16),

          decoration: BoxDecoration(

            color: tokens.surfaceElevated,

            borderRadius: BorderRadius.circular(12),

            border: Border.all(color: tokens.borderSubtle),

            boxShadow: [

              BoxShadow(color: Colors.black.withValues(alpha: tokens.isDark ? 0.18 : 0.03), blurRadius: 6, offset: const Offset(0, 2)),

            ],

          ),

          child: Column(

            crossAxisAlignment: CrossAxisAlignment.start,

            children: [

              Text('Transaction Category:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tokens.textSecondary)),

              const SizedBox(height: 8),

              Wrap(

                spacing: 10,

                runSpacing: 8,

                children: [

                  _buildReversalCategoryButton('Loan Repayments', Icons.assignment_return_outlined),

                  _buildReversalCategoryButton('Savings Deposits', Icons.savings_outlined),

                  _buildReversalCategoryButton('Savings Withdrawals', Icons.account_balance_wallet_outlined),

                ],

              ),

              const SizedBox(height: 16),

              Divider(height: 1, color: tokens.borderSubtle),

              const SizedBox(height: 14),

              LayoutBuilder(

                builder: (context, constraints) {

                  final isMobile = IcareSpacing.isMobile(context);

                  final datePicker = InkWell(

                    onTap: () async {

                      final picked = await showDatePicker(

                        context: context,

                        initialDate: effRevDate,

                        firstDate: DateTime.now().subtract(const Duration(days: 365)),

                        lastDate: effRevDate.isAfter(DateTime.now()) ? effRevDate : DateTime.now(),

                      );

                      if (picked != null) {

                        setState(() {

                          _revDate = picked;

                          _selectedReversalRefId = null;

                        });

                      }

                    },

                    borderRadius: BorderRadius.circular(8),

                    child: Container(

                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),

                      decoration: BoxDecoration(

                        color: tokens.surfaceSubtle,

                        borderRadius: BorderRadius.circular(8),

                        border: Border.all(color: tokens.borderStrong),

                      ),

                      child: Row(

                        mainAxisSize: MainAxisSize.min,

                        children: [

                          Icon(Icons.calendar_today_outlined, size: 15, color: tokens.textSecondary),

                          const SizedBox(width: 8),

                          Text(DateFormat('dd MMM yyyy').format(effRevDate), style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary)),

                          const SizedBox(width: 4),

                          Icon(Icons.arrow_drop_down, size: 16, color: tokens.textMuted),

                        ],

                      ),

                    ),

                  );

                  final searchField = TextField(

                    controller: _revSearchCtrl,

                    style: TextStyle(color: tokens.textPrimary),

                    decoration: InputDecoration(

                      hintText: 'Filter by Client Name / Code / Ref...',

                      hintStyle: TextStyle(color: tokens.textMuted),

                      prefixIcon: Icon(Icons.search, size: 18, color: tokens.textMuted),

                      filled: true,

                      fillColor: tokens.surfaceSubtle,

                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),

                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),

                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),

                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),

                    ),

                    onSubmitted: (_) => setState(() => _selectedReversalRefId = null),

                  );

                  final allRecentCheckbox = InkWell(

                    onTap: () {

                      setState(() {

                        _revAllRecent = !_revAllRecent;

                        _selectedReversalRefId = null;

                      });

                    },

                    borderRadius: BorderRadius.circular(6),

                    child: Container(

                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),

                      decoration: BoxDecoration(

                        color: _revAllRecent ? tokens.successBg : tokens.surfaceSubtle,

                        borderRadius: BorderRadius.circular(8),

                        border: Border.all(color: _revAllRecent ? tokens.successBorder : tokens.borderSubtle),

                      ),

                      child: Row(

                        mainAxisSize: MainAxisSize.min,

                        children: [

                          Icon(

                            _revAllRecent ? Icons.check_box : Icons.check_box_outline_blank,

                            size: 18,

                            color: _revAllRecent ? tokens.successDot : tokens.textMuted,

                          ),

                          const SizedBox(width: 6),

                          Text(

                            'All Recent (14 Days)',

                            style: TextStyle(

                              fontSize: 12,

                              fontWeight: FontWeight.w600,

                              color: _revAllRecent ? tokens.successText : tokens.textSecondary,

                            ),

                          ),

                        ],

                      ),

                    ),

                  );

                  if (isMobile) {

                    return Column(

                      crossAxisAlignment: CrossAxisAlignment.stretch,

                      children: [

                        Row(

                          children: [

                            Expanded(child: datePicker),

                            const SizedBox(width: 8),

                            allRecentCheckbox,

                          ],

                        ),

                        const SizedBox(height: 10),

                        searchField,

                      ],

                    );

                  }

                  return Row(

                    children: [

                      datePicker,

                      const SizedBox(width: 12),

                      Expanded(child: searchField),

                      const SizedBox(width: 12),

                      allRecentCheckbox,

                    ],

                  );

                },

              ),

            ],

          ),

        ),

        const SizedBox(height: 16),

        // 2. Options Dropdown & Details Card (app.py L7187-7225)

        revOptsAsync.when(

          loading: () => const IcareTableSkeleton(rowCount: 4, hasFilterBar: false),

          error: (err, _) => Container(

            padding: const EdgeInsets.all(16),

            decoration: BoxDecoration(
              color: tokens.dangerBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: tokens.dangerBorder),
            ),

            child: Text('Error loading options: ${AppErrorDetails.from(err).message}', style: TextStyle(color: tokens.dangerText)),

          ),

          data: (optData) {

            final items = (optData['items'] as List<dynamic>?) ?? [];

            if (items.isEmpty) {

              final dateLbl = _revAllRecent ? 'all recent dates (last 14 days)' : dateStr;

              return Container(

                width: double.infinity,

                padding: const EdgeInsets.all(28),

                decoration: BoxDecoration(

                  color: tokens.surfaceElevated,

                  borderRadius: BorderRadius.circular(12),

                  border: Border.all(color: tokens.borderSubtle),

                ),

                child: Center(

                  child: Column(

                    children: [

                      Icon(Icons.search_off_outlined, size: 36, color: tokens.textMuted),

                      const SizedBox(height: 8),

                      Text(

                        'No ${_revCategory.toLowerCase()} found for $dateLbl matching your criteria.',

                        textAlign: TextAlign.center,

                        style: TextStyle(color: tokens.textMuted, fontSize: 13, fontWeight: FontWeight.w600),

                      ),

                    ],

                  ),

                ),

              );

            }

            final selItem = items.firstWhere(

              (it) => it['ref_id']?.toString() == _selectedReversalRefId,

              orElse: () => items.first,

            );

            _selectedReversalRefId = selItem['ref_id']?.toString();

            return Container(

              padding: const EdgeInsets.all(20),

              decoration: BoxDecoration(

                color: tokens.surfaceElevated,

                borderRadius: BorderRadius.circular(12),

                border: Border.all(color: tokens.borderSubtle),

                boxShadow: [

                  BoxShadow(color: Colors.black.withValues(alpha: tokens.isDark ? 0.18 : 0.03), blurRadius: 6, offset: const Offset(0, 2)),

                ],

              ),

              child: Column(

                crossAxisAlignment: CrossAxisAlignment.start,

                children: [

                  Row(

                    mainAxisAlignment: MainAxisAlignment.spaceBetween,

                    children: [

                      Text(

                        'Select Record to Flag (${items.length} Available)',

                        style: TextStyle(fontSize: 13, color: tokens.textPrimary, fontWeight: FontWeight.w700),

                      ),

                      Container(

                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),

                        decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(4), border: Border.all(color: tokens.dangerBorder)),

                        child: Text('Reversal Request', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: tokens.dangerText)),

                      ),

                    ],

                  ),

                  const SizedBox(height: 8),

                  DropdownButtonFormField<String>(

                    isExpanded: true,

                    initialValue: _selectedReversalRefId,

                    dropdownColor: tokens.surfaceElevated,

                    decoration: InputDecoration(

                      filled: true,

                      fillColor: tokens.surfaceSubtle,

                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),

                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),

                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),

                    ),

                    selectedItemBuilder: (BuildContext context) {

                      return items.map((it) {

                        return Align(

                          alignment: Alignment.centerLeft,

                          child: Text(

                            it['label']?.toString() ?? 'Tx',

                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),

                            overflow: TextOverflow.ellipsis,

                            maxLines: 1,

                          ),

                        );

                      }).toList();

                    },

                    items: items.map((it) {

                      return DropdownMenuItem<String>(

                        value: it['ref_id']?.toString(),

                        child: Text(

                          it['label']?.toString() ?? 'Tx',

                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tokens.textPrimary),

                          overflow: TextOverflow.ellipsis,

                          maxLines: 1,

                        ),

                      );

                    }).toList(),

                    onChanged: (val) => setState(() => _selectedReversalRefId = val),

                  ),

                  const SizedBox(height: 16),

                  // Selected Transaction Details Card

                  Container(

                    padding: const EdgeInsets.all(16),

                    decoration: BoxDecoration(

                      color: tokens.surfaceSubtle,

                      borderRadius: BorderRadius.circular(10),

                      border: Border.all(color: tokens.borderSubtle),

                    ),

                    child: Column(

                      crossAxisAlignment: CrossAxisAlignment.start,

                      children: [

                        Row(

                          mainAxisAlignment: MainAxisAlignment.spaceBetween,

                          children: [

                            Text('Selected Transaction Details', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: tokens.textPrimary)),

                            Container(

                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),

                              decoration: BoxDecoration(color: tokens.neutralBg, borderRadius: BorderRadius.circular(4)),

                              child: Text(selItem['category'] ?? _revCategory, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: tokens.neutralText)),

                            ),

                          ],

                        ),

                        const SizedBox(height: 12),

                        LayoutBuilder(

                          builder: (context, constraints) {

                            final isMobile = IcareSpacing.isMobile(context);

                            final kpi1 = _buildReversalDetailKpi('Amount', CurrencyFormatter.formatNaira((selItem['amount'] as num?)?.toDouble() ?? 0), isAmount: true);

                            final kpi2 = _buildReversalDetailKpi('Client Code', selItem['client_code']?.toString() ?? '—');

                            final kpi3 = _buildReversalDetailKpi('Date', selItem['date']?.toString() ?? '—');

                            if (isMobile) {

                              return Column(

                                children: [

                                  Row(

                                    children: [

                                      Expanded(child: kpi1),

                                      const SizedBox(width: 8),

                                      Expanded(child: kpi2),

                                    ],

                                  ),

                                  const SizedBox(height: 8),

                                  kpi3,

                                ],

                              );

                            }

                            return Row(

                              children: [

                                Expanded(child: kpi1),

                                const SizedBox(width: 10),

                                Expanded(child: kpi2),

                                const SizedBox(width: 10),

                                Expanded(child: kpi3),

                              ],

                            );

                          },

                        ),

                        const SizedBox(height: 12),

                        Text(

                          'Client Name: ${selItem['client_name'] ?? 'Unknown'}',

                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: tokens.textPrimary),

                        ),

                        const SizedBox(height: 4),

                        Row(

                          children: [

                            Expanded(

                              child: Text(

                                'Full Ref ID: ${selItem['ref_id']} • Note: ${selItem['note'] ?? '—'}',

                                style: coTabularStyle(fontSize: 11, fontWeight: FontWeight.w500, color: tokens.textMuted),

                                overflow: TextOverflow.ellipsis,

                              ),

                            ),

                            InkWell(

                              onTap: () {

                                final refId = selItem['ref_id']?.toString() ?? '';

                                if (refId.isNotEmpty) {

                                  Clipboard.setData(ClipboardData(text: refId));

                                  ScaffoldMessenger.of(context).showSnackBar(

                                    const SnackBar(content: Text('Reference ID copied!'), duration: Duration(seconds: 1)),

                                  );

                                }

                              },

                              child: Icon(Icons.copy, size: 14, color: tokens.textMuted),

                            ),

                          ],

                        ),

                      ],

                    ),

                  ),

                  const SizedBox(height: 16),

                  // Reason Input

                  TextField(

                    controller: _revReasonCtrl,

                    style: TextStyle(color: tokens.textPrimary),

                    decoration: InputDecoration(

                      filled: true,

                      fillColor: tokens.surfaceSubtle,

                      labelText: 'Reason for Reversal *',

                      labelStyle: TextStyle(color: tokens.textMuted),

                      hintText: 'e.g., Wrong payment entered. Entered 50,000 instead of 5,000.',

                      hintStyle: TextStyle(color: tokens.textMuted),

                      prefixIcon: Icon(Icons.edit_note, size: 20, color: tokens.textMuted),

                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),

                      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.borderStrong)),

                      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide(color: tokens.brandPrimary, width: 1.5)),

                    ),

                  ),

                  const SizedBox(height: 16),

                  // Submit Button

                  SizedBox(

                    width: double.infinity,

                    height: 46,

                    child: ElevatedButton.icon(

                      onPressed: _isSubmitting ? null : _submitReversalRequest,

                      icon: _isSubmitting

                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))

                          : const Icon(Icons.report_problem_outlined, size: 18),

                      style: ElevatedButton.styleFrom(

                        backgroundColor: const Color(0xFFDC2626),

                        foregroundColor: Colors.white,

                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),

                        elevation: 1,

                      ),

                      label: Text(

                        _isSubmitting ? 'Submitting Request...' : 'Submit Reversal Request to BM',

                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),

                      ),

                    ),

                  ),

                ],

              ),

            );

          },

        ),

        const SizedBox(height: 24),

        // 3. Submitted Reversal Requests History Table (app.py L7229-7258)

        Row(

          mainAxisAlignment: MainAxisAlignment.spaceBetween,

          children: [

            Text(

              'Submitted Reversal Requests',

              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: tokens.textPrimary),

            ),

            IconButton(

              icon: Icon(Icons.refresh, size: 18, color: tokens.textMuted),

              tooltip: 'Refresh Reversals',

              onPressed: () => ref.invalidate(reversalRequestsProvider),

            ),

          ],

        ),

        const SizedBox(height: 10),

        revReqsAsync.when(

          loading: () => const IcareTableSkeleton(rowCount: 3, hasFilterBar: false),

          error: (err, _) => Container(

            padding: const EdgeInsets.all(16),

            decoration: BoxDecoration(color: tokens.dangerBg, borderRadius: BorderRadius.circular(10), border: Border.all(color: tokens.dangerBorder)),

            child: Text('Error loading requests: ${AppErrorDetails.from(err).message}', style: TextStyle(color: tokens.dangerText)),

          ),

          data: (reqData) {

            final requests = (reqData['requests'] as List<dynamic>?) ?? [];

            if (requests.isEmpty) {

              return Container(

                width: double.infinity,

                padding: const EdgeInsets.all(28),

                decoration: BoxDecoration(color: tokens.surfaceElevated, borderRadius: BorderRadius.circular(12), border: Border.all(color: tokens.borderSubtle)),

                child: Center(

                  child: Text('You have not submitted any reversal requests yet.', style: TextStyle(color: tokens.textMuted, fontSize: 13, fontWeight: FontWeight.w600)),

                ),

              );

            }

            return Container(

              decoration: BoxDecoration(

                color: tokens.surfaceElevated,

                borderRadius: BorderRadius.circular(12),

                border: Border.all(color: tokens.borderSubtle),

                boxShadow: [

                  BoxShadow(color: Colors.black.withValues(alpha: tokens.isDark ? 0.18 : 0.03), blurRadius: 6, offset: const Offset(0, 2)),

                ],

              ),

              child: CoControlledHorizontalScroll(

                child: ConstrainedBox(

                  constraints: const BoxConstraints(minWidth: 700),

                  child: Table(

                    columnWidths: const {

                      0: FlexColumnWidth(1.4),

                      1: FlexColumnWidth(1.2),

                      2: FlexColumnWidth(1.2),

                      3: FlexColumnWidth(2.8),

                      4: FlexColumnWidth(1.2),

                      5: FlexColumnWidth(1.4),

                    },

                    children: [

                      TableRow(

                        decoration: BoxDecoration(color: tokens.surfaceSubtle),

                        children: [

                          Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11), child: Text('Date', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                          Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11), child: Text('Type', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                          Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11), child: Text('Record Ref', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                          Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11), child: Text('Reason', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                          Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11), child: Text('Status', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                          Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11), child: Text('Reviewed By', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 11.5, color: tokens.textSecondary))),

                        ],

                      ),

                      ...requests.map((r) {

                        final stat = r['status']?.toString() ?? 'Pending';

                        Color statBg = tokens.warningBg;

                        Color statFg = tokens.warningText;

                        Color statBorder = tokens.warningBorder;

                        if (stat == 'Approved') {

                          statBg = tokens.successBg;

                          statFg = tokens.successText;

                          statBorder = tokens.successBorder;

                        } else if (stat == 'Rejected') {

                          statBg = tokens.dangerBg;

                          statFg = tokens.dangerText;

                          statBorder = tokens.dangerBorder;

                        }

                        return TableRow(

                          decoration: BoxDecoration(

                            border: Border(top: BorderSide(color: tokens.borderSubtle)),

                          ),

                          children: [

                            Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text(r['date'] ?? '', style: TextStyle(fontSize: 11.5, color: tokens.textPrimary))),

                            Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text(r['record_type'] ?? '', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: tokens.textSecondary))),

                            Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text(r['record_ref'] ?? '', style: coTabularStyle(fontSize: 11.5, fontWeight: FontWeight.w500, color: tokens.textPrimary))),

                            Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text(r['reason'] ?? '', style: TextStyle(fontSize: 11.5, color: tokens.textPrimary), softWrap: true)),

                            Padding(

                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),

                              child: Container(

                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),

                                decoration: BoxDecoration(color: statBg, borderRadius: BorderRadius.circular(6), border: Border.all(color: statBorder)),

                                child: Text(stat, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: statFg), textAlign: TextAlign.center),

                              ),

                            ),

                            Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text(r['approved_by'] ?? '—', style: TextStyle(fontSize: 11.5, color: tokens.textMuted))),

                          ],

                        );

                      }),

                    ],

                  ),

                ),

              ),

            );

          },

        ),

      ],

    );

  }

  Widget _buildReversalCategoryButton(String title, IconData icon) {

    final tokens = IcareSurfaceTokens.of(context);

    final isSel = _revCategory == title;

    final selectedBg = tokens.isDark ? tokens.brandPrimaryDark : tokens.brandPrimary;

    return InkWell(

      onTap: () => setState(() {

        _revCategory = title;

        _selectedReversalRefId = null;

      }),

      borderRadius: BorderRadius.circular(8),

      child: AnimatedContainer(

        duration: const Duration(milliseconds: 150),

        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),

        decoration: BoxDecoration(

          color: isSel ? selectedBg : tokens.surfaceSubtle,

          borderRadius: BorderRadius.circular(8),

          border: Border.all(

            color: isSel ? selectedBg : tokens.borderSubtle,

            width: 1.2,

          ),

        ),

        child: Row(

          mainAxisSize: MainAxisSize.min,

          children: [

            Icon(icon, size: 15, color: isSel ? Colors.white : tokens.textMuted),

            const SizedBox(width: 6),

            Text(

              title,

              style: TextStyle(

                fontSize: 12.5,

                fontWeight: isSel ? FontWeight.w700 : FontWeight.w600,

                color: isSel ? Colors.white : tokens.textSecondary,

              ),

            ),

          ],

        ),

      ),

    );

  }

  Widget _buildReversalDetailKpi(String label, String val, {bool isAmount = false}) {

    final tokens = IcareSurfaceTokens.of(context);

    return Container(

      width: double.infinity,

      padding: const EdgeInsets.all(10),

      decoration: BoxDecoration(

        color: tokens.surfaceElevated,

        borderRadius: BorderRadius.circular(8),

        border: Border(

          top: BorderSide(color: isAmount ? tokens.dangerDot : tokens.borderStrong, width: 2.5),

          left: BorderSide(color: tokens.borderSubtle),

          right: BorderSide(color: tokens.borderSubtle),

          bottom: BorderSide(color: tokens.borderSubtle),

        ),

        boxShadow: [

          BoxShadow(color: Colors.black.withValues(alpha: tokens.isDark ? 0.14 : 0.02), blurRadius: 3, offset: const Offset(0, 1)),

        ],

      ),

      child: Column(

        crossAxisAlignment: CrossAxisAlignment.start,

        children: [

          Text(label, style: TextStyle(fontSize: 10, color: tokens.textMuted, fontWeight: FontWeight.w600)),

          const SizedBox(height: 2),

          FittedBox(

            fit: BoxFit.scaleDown,

            alignment: Alignment.centerLeft,

            child: Text(

              val,

              maxLines: 1,

              softWrap: false,

              style: coTabularStyle(

                fontSize: 13,

                fontWeight: FontWeight.w800,

                color: isAmount ? tokens.dangerText : tokens.textPrimary,

              ),

            ),

          ),

        ],

      ),

    );

  }

}

// =========================================================================
// ANIMATED COLLECTION CONFIRMATION, LIVE POSTING & SUCCESS MODAL
// =========================================================================

enum _ModalStage { confirmation, posting, success, error }

@visibleForTesting
Future<void> showGroupCollectionFlowSheet({
  required BuildContext context,
  required String groupName,
  required String dateStr,
  required bool isOpen,
  required String openReason,
  required bool isLateEntry,
  required List<Map<String, dynamic>> stagedTransactions,
  required double grpSavings,
  required bool isOnline,
  required Future<Map<String, dynamic>> Function() onConfirmPost,
  required void Function(BuildContext sheetContext) onDismissAndReset,
  required void Function(BuildContext sheetContext) onViewHistory,
}) {
  return showIcareAdaptiveSheet<void>(
    context: context,
    mobileBreakpoint: 700,
    mobileHeightFactor: 0.94,
    enablePeekSnap: false,
    desktopConstraints: const BoxConstraints(maxWidth: 720, maxHeight: 760),
    builder: (dialogCtx, isDialog) {
      return _CollectionFlowModal(
        groupName: groupName,
        dateStr: dateStr,
        isOpen: isOpen,
        openReason: openReason,
        isLateEntry: isLateEntry,
        stagedTransactions: stagedTransactions,
        grpSavings: grpSavings,
        isOnline: isOnline,
        isDialog: isDialog,
        onConfirmPost: onConfirmPost,
        onDismissAndReset: () => onDismissAndReset(dialogCtx),
        onViewHistory: () => onViewHistory(dialogCtx),
      );
    },
  );
}

@visibleForTesting
Future<void> showSingleClientCollectionFlowSheet({
  required BuildContext context,
  required Map<String, dynamic> clientObj,
  required String dateStr,
  required String? loanId,
  required double expRep,
  required double savVal,
  required double grpSavVal,
  required double repVal,
  required double appVal,
  required double pbVal,
  required double miscVal,
  double cfdVal = 0.0,
  double bonVal = 0.0,
  required bool isNotPaid,
  required String note,
  required bool isOnline,
  required Future<Map<String, dynamic>> Function() onConfirmPost,
  required void Function(BuildContext sheetContext) onDismissAndReset,
  required void Function(BuildContext sheetContext) onViewHistory,
}) {
  return showIcareAdaptiveSheet<void>(
    context: context,
    mobileBreakpoint: 700,
    mobileHeightFactor: 0.94,
    enablePeekSnap: false,
    desktopConstraints: const BoxConstraints(maxWidth: 680, maxHeight: 760),
    builder: (dialogCtx, isDialog) {
      return _SingleClientFlowModal(
        clientObj: clientObj,
        dateStr: dateStr,
        loanId: loanId,
        expRep: expRep,
        savVal: savVal,
        grpSavVal: grpSavVal,
        repVal: repVal,
        appVal: appVal,
        pbVal: pbVal,
        miscVal: miscVal,
        cfdVal: cfdVal,
        bonVal: bonVal,
        isNotPaid: isNotPaid,
        note: note,
        isOnline: isOnline,
        isDialog: isDialog,
        onConfirmPost: onConfirmPost,
        onDismissAndReset: () => onDismissAndReset(dialogCtx),
        onViewHistory: () => onViewHistory(dialogCtx),
      );
    },
  );
}

bool _isReceiptOfflineQueued(Map<String, dynamic>? receipt) {
  if (receipt == null) return false;
  return receipt['is_offline_queued'] == true ||
      receipt['offline_queued'] == true ||
      receipt['status'] == 'QUEUED_LOCAL' ||
      receipt['watermark'] != null;
}

double _toDouble(dynamic value) => (value as num?)?.toDouble() ?? 0.0;

class _CollectionModalShell extends StatelessWidget {
  final bool isDialog;
  final String title;
  final String subtitle;
  final IconData iconData;
  final Color iconBg;
  final Color iconColor;
  final bool showClose;
  final Widget child;

  const _CollectionModalShell({
    required this.isDialog,
    required this.title,
    required this.subtitle,
    required this.iconData,
    required this.iconBg,
    required this.iconColor,
    required this.showClose,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = !isDialog || MediaQuery.sizeOf(context).width < 700;

    return Material(
      color: tokens.surface,
      borderRadius: isDialog
          ? BorderRadius.circular(18)
          : const BorderRadius.vertical(top: Radius.circular(18)),
      child: ClipRRect(
        borderRadius: isDialog
            ? BorderRadius.circular(18)
            : const BorderRadius.vertical(top: Radius.circular(18)),
        child: Column(
          children: [
            if (!isDialog)
              Padding(
                padding: const EdgeInsets.only(top: 9, bottom: 2),
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: tokens.borderStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            Container(
              color: tokens.surface,
              padding: EdgeInsets.fromLTRB(
                isMobile ? 16 : 20,
                isDialog ? 16 : 10,
                isMobile ? 8 : 14,
                14,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: iconBg,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: iconColor.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Icon(iconData, size: 20, color: iconColor),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: isMobile ? 15.5 : 17.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.textPrimary,
                            letterSpacing: -0.25,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          subtitle,
                          maxLines: 2,
                          softWrap: true,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: isMobile ? 12 : 12.5,
                            color: tokens.textMuted,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (showClose)
                    IconButton(
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: tokens.textMuted,
                      ),
                      tooltip: 'Close',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: tokens.borderSubtle),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

class _CollectionModalFooterBar extends StatelessWidget {
  final bool isMobile;
  final String secondaryLabel;
  final IconData secondaryIcon;
  final VoidCallback onSecondary;
  final String primaryLabel;
  final IconData primaryIcon;
  final VoidCallback? onPrimary;
  final int secondaryFlex;
  final int primaryFlex;

  const _CollectionModalFooterBar({
    required this.isMobile,
    required this.secondaryLabel,
    required this.secondaryIcon,
    required this.onSecondary,
    required this.primaryLabel,
    required this.primaryIcon,
    required this.onPrimary,
    this.secondaryFlex = 2,
    this.primaryFlex = 3,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final primaryBg =
        tokens.isDark ? tokens.brandPrimaryDark : tokens.brandPrimary;

    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border(top: BorderSide(color: tokens.borderSubtle)),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: isMobile ? 16 : 20,
        vertical: 12,
      ),
      child: Row(
        children: [
          Expanded(
            flex: secondaryFlex,
            child: OutlinedButton.icon(
              onPressed: onSecondary,
              icon: Icon(secondaryIcon, size: 16),
              label: Text(
                secondaryLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 46),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                foregroundColor: tokens.textSecondary,
                side: BorderSide(color: tokens.borderStrong, width: 1.2),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            flex: primaryFlex,
            child: ElevatedButton.icon(
              onPressed: onPrimary,
              icon: Icon(primaryIcon, size: 17),
              label: Text(
                primaryLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                ),
              ),
              style: ElevatedButton.styleFrom(
                minimumSize: const Size(0, 46),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                backgroundColor: primaryBg,
                foregroundColor: Colors.white,
                disabledBackgroundColor: tokens.surfaceSubtle,
                disabledForegroundColor: tokens.textMuted,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                elevation: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CollectionPaymentStatusBadge extends StatelessWidget {
  final String rawStatus;
  final double loanRepayment;
  final double expectedAmount;
  final double overdueAmount;
  final bool markNotPaid;
  final bool compact;

  const _CollectionPaymentStatusBadge({
    required this.rawStatus,
    this.loanRepayment = 0.0,
    this.expectedAmount = 0.0,
    this.overdueAmount = 0.0,
    this.markNotPaid = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final norm = rawStatus.trim().toUpperCase();
    if (norm == 'GROUP_SAVINGS') {
      return const IcareStatusBadge(
        label: 'Group Savings',
        variant: IcareBadgeVariant.info,
      );
    }
    if (norm == 'NOT_PAID' || (loanRepayment == 0 && markNotPaid)) {
      final lbl = !compact && overdueAmount > 0
          ? 'Not Paid (${CurrencyFormatter.formatNaira(overdueAmount)} Arr)'
          : 'Not Paid';
      return IcareStatusBadge(
        label: lbl,
        variant: IcareBadgeVariant.danger,
      );
    }
    if (norm == 'PART_PAID') {
      final lbl = overdueAmount > 0
          ? 'Part Paid (${CurrencyFormatter.formatNaira(overdueAmount)} Arr)'
          : 'Part Paid';
      return IcareStatusBadge(
        label: lbl,
        variant: IcareBadgeVariant.warning,
      );
    }
    if (norm == 'EXCESS') {
      final surplus = loanRepayment - expectedAmount;
      final lbl = surplus > 0
          ? 'Excess (+${CurrencyFormatter.formatNaira(surplus)})'
          : 'Excess';
      return IcareStatusBadge(
        label: lbl,
        variant: IcareBadgeVariant.info,
      );
    }
    if (norm == 'PAID' || norm == 'FULL' || norm == 'FULL PAID') {
      return const IcareStatusBadge(
        label: 'Full Paid',
        variant: IcareBadgeVariant.success,
      );
    }
    return IcareStatusBadge.fromStatus(rawStatus);
  }
}

class _CollectionReceiptMetaRow extends StatelessWidget {
  final String label;
  final String value;
  final bool isCopyable;

  const _CollectionReceiptMetaRow({
    required this.label,
    required this.value,
    this.isCopyable = false,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 92, maxWidth: 128),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: tokens.textMuted,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              softWrap: true,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: coTabularStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: tokens.textPrimary,
                height: 1.3,
              ),
            ),
          ),
          if (isCopyable) ...[
            const SizedBox(width: 6),
            Tooltip(
              message: 'Copy Reference',
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: value));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Reference copied to clipboard'),
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    Icons.copy_rounded,
                    size: 14,
                    color:
                        tokens.isDark ? tokens.brandSoftText : tokens.brandPrimary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CollectionReceiptRow extends StatelessWidget {
  final String label;
  final String value;
  final Color? valueColor;
  final bool showDivider;

  const _CollectionReceiptRow({
    required this.label,
    required this.value,
    this.valueColor,
    this.showDivider = false,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: Text(
                  label,
                  softWrap: true,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Flexible(
                flex: 2,
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  softWrap: true,
                  style: coTabularStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: valueColor ?? tokens.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (showDivider) Divider(height: 1, color: tokens.borderSubtle),
      ],
    );
  }
}

class _CollectionContextChip extends StatelessWidget {
  final IconData icon;
  final String label;

  const _CollectionContextChip({
    required this.icon,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13.5, color: tokens.textSecondary),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: coTabularStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: tokens.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CollectionFlowModal extends StatefulWidget {
  final String groupName;
  final String dateStr;
  final bool isOpen;
  final String openReason;
  final bool isLateEntry;
  final List<Map<String, dynamic>> stagedTransactions;
  final double grpSavings;
  final bool isOnline;
  final Future<Map<String, dynamic>> Function() onConfirmPost;
  final VoidCallback onDismissAndReset;
  final VoidCallback onViewHistory;
  final bool isDialog;

  const _CollectionFlowModal({
    required this.groupName,
    required this.dateStr,
    required this.isOpen,
    required this.openReason,
    required this.isLateEntry,
    required this.stagedTransactions,
    required this.grpSavings,
    required this.isOnline,
    required this.onConfirmPost,
    required this.onDismissAndReset,
    required this.onViewHistory,
    this.isDialog = true,
  });

  @override
  State<_CollectionFlowModal> createState() => _CollectionFlowModalState();
}

class _CollectionFlowModalState extends State<_CollectionFlowModal> {
  _ModalStage _phase = _ModalStage.confirmation;
  Map<String, dynamic>? _receiptData;
  String? _errorMessage;
  int _postingStep = 0;
  Timer? _stepTimer;
  bool _itemizedExpanded = true;
  bool _whatsappExpanded = false;

  @override
  void dispose() {
    _stepTimer?.cancel();
    super.dispose();
  }

  Future<void> _startPosting() async {
    HapticFeedback.mediumImpact();
    setState(() {
      _phase = _ModalStage.posting;
      _postingStep = 0;
      _errorMessage = null;
    });

    _stepTimer?.cancel();
    _stepTimer = Timer.periodic(const Duration(milliseconds: 750), (t) {
      if (mounted && _phase == _ModalStage.posting) {
        setState(() {
          _postingStep = (_postingStep + 1) % 3;
        });
      }
    });

    try {
      final res = await widget.onConfirmPost();
      _stepTimer?.cancel();
      if (mounted) {
        setState(() {
          _receiptData = res['receipt'] as Map<String, dynamic>? ?? res;
          _phase = _ModalStage.success;
        });
        HapticFeedback.heavyImpact();
      }
    } catch (e) {
      _stepTimer?.cancel();
      if (mounted) {
        String cleanMessage =
            'An error occurred while posting collections to the ledger.';
        if (e is DioException) {
          final resData = e.response?.data;
          if (resData is Map) {
            if (resData['message'] != null &&
                resData['message'].toString().trim().isNotEmpty) {
              cleanMessage = resData['message'].toString();
            } else if (resData['detail'] != null &&
                resData['detail'].toString().trim().isNotEmpty) {
              cleanMessage = resData['detail'].toString();
            }
          } else if (e.response?.statusCode == 403) {
            cleanMessage =
                'Operational Restriction: Branch collections are closed for this date. Enable Late Entry or select an open working day.';
          } else if (e.message != null && e.message!.isNotEmpty) {
            cleanMessage = e.message!;
          }
        } else {
          cleanMessage = AppErrorDetails.from(e).message;
        }
        setState(() {
          _errorMessage = cleanMessage;
          _phase = _ModalStage.error;
        });
        HapticFeedback.vibrate();
      }
    }
  }

  ({
    double totalRep,
    double totalSav,
    double netCash,
    int paidCount,
    int notPaidCount,
  }) _computeTotals() {
    double totalRep = 0.0;
    double totalSav = widget.grpSavings;
    int paidCount = 0;
    int notPaidCount = 0;

    for (final tx in widget.stagedTransactions) {
      final rep = _toDouble(tx['loan_repayment_amount']);
      final sav = _toDouble(tx['savings_deposit_amount']);
      totalRep += rep;
      totalSav += sav;
      if (rep > 0) {
        paidCount++;
      } else if (tx['payment_status'] == 'NOT_PAID' ||
          tx['mark_not_paid'] == true) {
        notPaidCount++;
      }
    }

    return (
      totalRep: totalRep,
      totalSav: totalSav,
      netCash: totalRep + totalSav,
      paidCount: paidCount,
      notPaidCount: notPaidCount,
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = !widget.isDialog || MediaQuery.sizeOf(context).width < 700;
    final isOfflineQueued = _isReceiptOfflineQueued(_receiptData);
    final brandFg = tokens.isDark ? tokens.brandSoftText : tokens.brandPrimary;

    final title = switch (_phase) {
      _ModalStage.confirmation => 'Review Group Collections',
      _ModalStage.posting => 'Posting Collections',
      _ModalStage.success =>
        isOfflineQueued ? 'Batch Queued Offline' : 'Collection Confirmed',
      _ModalStage.error => 'Posting Interrupted',
    };

    final subtitle = switch (_phase) {
      _ModalStage.confirmation =>
        'Verify staged entries for ${widget.groupName} before ledger commitment.',
      _ModalStage.posting =>
        'Committing atomic entries to Primary Vault Cash.',
      _ModalStage.success => isOfflineQueued
          ? 'Saved to device outbox and queued for automatic synchronization.'
          : 'All entries committed to Primary Vault Cash.',
      _ModalStage.error => 'Unable to complete ledger submission.',
    };

    final iconData = switch (_phase) {
      _ModalStage.confirmation => Icons.fact_check_outlined,
      _ModalStage.posting => Icons.sync_rounded,
      _ModalStage.success => isOfflineQueued
          ? Icons.cloud_upload_outlined
          : Icons.check_circle_outline_rounded,
      _ModalStage.error => Icons.error_outline_rounded,
    };

    final iconBg = switch (_phase) {
      _ModalStage.confirmation => tokens.brandSoftBg,
      _ModalStage.posting => tokens.brandSoftBg,
      _ModalStage.success =>
        isOfflineQueued ? tokens.warningBg : tokens.successBg,
      _ModalStage.error => tokens.dangerBg,
    };

    final iconColor = switch (_phase) {
      _ModalStage.confirmation => brandFg,
      _ModalStage.posting => brandFg,
      _ModalStage.success =>
        isOfflineQueued ? tokens.warningDot : tokens.successDot,
      _ModalStage.error => tokens.dangerDot,
    };

    return _CollectionModalShell(
      isDialog: widget.isDialog,
      title: title,
      subtitle: subtitle,
      iconData: iconData,
      iconBg: iconBg,
      iconColor: iconColor,
      showClose: _phase != _ModalStage.posting,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, anim) => FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.97, end: 1.0).animate(anim),
            child: child,
          ),
        ),
        child: switch (_phase) {
          _ModalStage.confirmation => _buildConfirmationView(isMobile),
          _ModalStage.posting => _buildPostingView(isMobile),
          _ModalStage.success => _buildSuccessView(isMobile),
          _ModalStage.error => _buildErrorView(isMobile),
        },
      ),
    );
  }

  Widget _buildConfirmationView(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final brandFg = tokens.isDark ? tokens.brandSoftText : tokens.brandPrimary;
    final totals = _computeTotals();
    final canSubmit = widget.isOpen || widget.isLateEntry;
    final txCount = widget.stagedTransactions.length;

    return Column(
      key: const ValueKey('group-confirmation'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(isMobile ? 14 : 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _CollectionContextChip(
                      icon: Icons.groups_outlined,
                      label: widget.groupName,
                    ),
                    _CollectionContextChip(
                      icon: Icons.calendar_today_outlined,
                      label: widget.dateStr,
                    ),
                    if (!canSubmit)
                      IcareStatusBadge(
                        label: 'Closed (${widget.openReason})',
                        variant: IcareBadgeVariant.danger,
                      )
                    else if (!widget.isOnline)
                      const IcareStatusBadge(
                        label: 'Offline Outbox',
                        variant: IcareBadgeVariant.warning,
                      )
                    else if (widget.isLateEntry)
                      const IcareStatusBadge(
                        label: 'Late Entry',
                        variant: IcareBadgeVariant.info,
                      )
                    else
                      const IcareStatusBadge(
                        label: 'Primary Vault',
                        variant: IcareBadgeVariant.success,
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                IcareCard(
                  padding: EdgeInsets.zero,
                  topAccentColor: tokens.brandPrimary,
                  topAccentHeight: 3.5,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: double.infinity,
                        color: tokens.brandSoftBg.withValues(
                          alpha: tokens.isDark ? 0.55 : 0.7,
                        ),
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'NET CASH EXPECTED',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.45,
                                      color: brandFg,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.centerLeft,
                                    child: Text(
                                      CurrencyFormatter.formatNaira(
                                        totals.netCash,
                                        showDecimals: true,
                                      ),
                                      style: coTabularStyle(
                                        fontSize: 24,
                                        fontWeight: FontWeight.w900,
                                        color: brandFg,
                                        letterSpacing: -0.5,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Gross physical cash payable to Primary Vault',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 10),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: tokens.surfaceElevated,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: tokens.brandSoftBorder),
                              ),
                              child: Icon(
                                Icons.payments_outlined,
                                size: 22,
                                color: brandFg,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: tokens.borderSubtle),
                      IntrinsicHeight(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Loan Repayments',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.textMuted,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        CurrencyFormatter.formatNaira(
                                          totals.totalRep,
                                          showDecimals: true,
                                        ),
                                        style: coTabularStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w800,
                                          color: tokens.textPrimary,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${totals.paidCount} ${totals.paidCount == 1 ? 'paying member' : 'paying members'}${totals.notPaidCount > 0 ? ' · ${totals.notPaidCount} arrears' : ''}',
                                      maxLines: 2,
                                      softWrap: true,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: tokens.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            VerticalDivider(
                              width: 1,
                              color: tokens.borderSubtle,
                            ),
                            Expanded(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 12,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Total Net Savings',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.textMuted,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: Text(
                                        CurrencyFormatter.formatNaira(
                                          totals.totalSav,
                                          showDecimals: true,
                                        ),
                                        style: coTabularStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w800,
                                          color: tokens.successText,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      widget.grpSavings > 0
                                          ? 'Incl. ${CurrencyFormatter.formatNaira(widget.grpSavings)} communal'
                                          : 'Individual deposits',
                                      maxLines: 2,
                                      softWrap: true,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: tokens.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.grpSavings > 0) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.infoBg,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tokens.infoBorder),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.account_balance_outlined,
                          size: 16,
                          color: tokens.infoText,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Group Communal Savings of ${CurrencyFormatter.formatNaira(widget.grpSavings)} for ${widget.groupName} will be posted with member entries.',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: tokens.infoText,
                              height: 1.35,
                            ),
                            softWrap: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                IcareCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Staged Checklist',
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.textPrimary,
                                    ),
                                  ),
                                  Text(
                                    '$txCount ${txCount == 1 ? 'Member' : 'Members'} verified for posting',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: tokens.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            const IcareStatusBadge(
                              label: 'Primary Vault',
                              variant: IcareBadgeVariant.success,
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: tokens.borderSubtle),
                      if (isMobile)
                        _buildMobileChecklist(tokens)
                      else
                        _buildDesktopChecklist(tokens),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        _CollectionModalFooterBar(
          isMobile: isMobile,
          secondaryLabel: isMobile ? 'Edit' : 'Edit / Go Back',
          secondaryIcon: Icons.arrow_back_rounded,
          onSecondary: () => Navigator.of(context).pop(),
          primaryLabel: canSubmit
              ? (isMobile
                  ? 'Confirm (${CurrencyFormatter.formatNaira(totals.netCash)})'
                  : 'Confirm & Save (${CurrencyFormatter.formatNaira(totals.netCash)})')
              : 'Suspended (${widget.openReason})',
          primaryIcon: Icons.check_circle_outline_rounded,
          onPrimary: canSubmit ? _startPosting : null,
          secondaryFlex: 2,
          primaryFlex: 3,
        ),
      ],
    );
  }

  Widget _buildMobileChecklist(IcareSurfaceTokens tokens) {
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          if (widget.grpSavings > 0)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: tokens.infoBg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.infoBorder),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${widget.groupName} (Communal)',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                        color: tokens.infoText,
                      ),
                      softWrap: true,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    CurrencyFormatter.formatNaira(widget.grpSavings),
                    style: coTabularStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: tokens.infoText,
                    ),
                  ),
                ],
              ),
            ),
          ...widget.stagedTransactions.asMap().entries.map((entry) {
            final idx = entry.key;
            final tx = entry.value;
            final cName = tx['client_name']?.toString() ?? 'Member';
            final cCode = tx['client_code']?.toString() ?? '';
            final sDep = _toDouble(tx['savings_deposit_amount']);
            final lRep = _toDouble(tx['loan_repayment_amount']);
            final expAmt = _toDouble(tx['expected_amount']);
            final ovAmt = _toDouble(tx['overdue_amount']);
            final pStat = tx['payment_status']?.toString() ?? 'UNRECORDED';
            final markNotPaid = tx['mark_not_paid'] == true;
            final isNotPaid = pStat == 'NOT_PAID' || (lRep == 0 && markNotPaid);

            final repDisplay = (isNotPaid || lRep == 0)
                ? '₦0.00'
                : CurrencyFormatter.formatNaira(lRep, showDecimals: true);

            return Container(
              margin: EdgeInsets.only(
                bottom: idx == widget.stagedTransactions.length - 1 ? 0 : 8,
              ),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              cName,
                              maxLines: 2,
                              softWrap: true,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 13,
                                color: tokens.textPrimary,
                              ),
                            ),
                            if (cCode.isNotEmpty) ...[
                              const SizedBox(height: 1),
                              Text(
                                cCode,
                                style: coTabularStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.textMuted,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _CollectionPaymentStatusBadge(
                        rawStatus: pStat,
                        loanRepayment: lRep,
                        expectedAmount: expAmt,
                        overdueAmount: ovAmt,
                        markNotPaid: markNotPaid,
                        compact: true,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Repayment',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: tokens.textMuted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              repDisplay,
                              style: coTabularStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: isNotPaid
                                    ? tokens.dangerText
                                    : tokens.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Savings Deposit',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: tokens.textMuted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              sDep > 0
                                  ? CurrencyFormatter.formatNaira(
                                      sDep,
                                      showDecimals: true,
                                    )
                                  : '₦0.00',
                              style: coTabularStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: sDep > 0
                                    ? tokens.successText
                                    : tokens.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildDesktopChecklist(IcareSurfaceTokens tokens) {
    return CoControlledHorizontalScroll(
      child: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 580),
        child: Table(
          columnWidths: const {
            0: FlexColumnWidth(2.6),
            1: FlexColumnWidth(1.4),
            2: FlexColumnWidth(1.8),
            3: FlexColumnWidth(1.8),
          },
          children: [
            TableRow(
              decoration: BoxDecoration(color: tokens.surfaceSubtle),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Text(
                    'Client / Code',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 11.5,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Text(
                    'Savings (₦)',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 11.5,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Text(
                    'Repayment (₦)',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 11.5,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  child: Text(
                    'Payment Status',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 11.5,
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
            if (widget.grpSavings > 0)
              TableRow(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: tokens.borderSubtle)),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Text(
                      '${widget.groupName} (Communal)',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        color: tokens.infoText,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Text(
                      CurrencyFormatter.formatNaira(widget.grpSavings),
                      style: coTabularStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Text(
                      '—',
                      style: TextStyle(fontSize: 12, color: tokens.textMuted),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _CollectionPaymentStatusBadge(
                        rawStatus: 'GROUP_SAVINGS',
                      ),
                    ),
                  ),
                ],
              ),
            ...widget.stagedTransactions.map((tx) {
              final cName = tx['client_name']?.toString() ?? '';
              final cCode = tx['client_code']?.toString() ?? '';
              final sDep = _toDouble(tx['savings_deposit_amount']);
              final lRep = _toDouble(tx['loan_repayment_amount']);
              final expAmt = _toDouble(tx['expected_amount']);
              final ovAmt = _toDouble(tx['overdue_amount']);
              final pStat = tx['payment_status']?.toString() ?? 'UNRECORDED';
              final markNotPaid = tx['mark_not_paid'] == true;
              final repDisplay = pStat == 'NOT_PAID'
                  ? '₦0 (Exp ${CurrencyFormatter.formatNaira(expAmt)})'
                  : CurrencyFormatter.formatNaira(lRep);

              return TableRow(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: tokens.borderSubtle)),
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          cName,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                            color: tokens.textPrimary,
                          ),
                          softWrap: true,
                        ),
                        Text(
                          cCode,
                          style: coTabularStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: tokens.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Text(
                      sDep > 0 ? CurrencyFormatter.formatNaira(sDep) : '—',
                      style: coTabularStyle(
                        fontSize: 12,
                        fontWeight: sDep > 0 ? FontWeight.w700 : FontWeight.w500,
                        color: sDep > 0 ? tokens.textPrimary : tokens.textMuted,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Text(
                      repDisplay,
                      style: coTabularStyle(
                        fontSize: 12,
                        fontWeight: lRep > 0 ? FontWeight.w700 : FontWeight.w500,
                        color: pStat == 'NOT_PAID'
                            ? tokens.dangerText
                            : tokens.textPrimary,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _CollectionPaymentStatusBadge(
                        rawStatus: pStat,
                        loanRepayment: lRep,
                        expectedAmount: expAmt,
                        overdueAmount: ovAmt,
                        markNotPaid: markNotPaid,
                      ),
                    ),
                  ),
                ],
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildPostingView(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final totals = _computeTotals();
    final txCount = widget.stagedTransactions.length;

    return Center(
      key: const ValueKey('group-posting'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const _AnimatedPulsingVaultIcon(),
            const SizedBox(height: 22),
            Text(
              'Posting Collections to Ledger',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: tokens.textPrimary,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 8),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: Text(
                switch (_postingStep) {
                  0 => 'Connecting to Core Banking Engine...',
                  1 => 'Committing entries to Primary Vault Cash...',
                  _ => 'Locking double-entry journal & member balances...',
                },
                key: ValueKey<int>(_postingStep),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: tokens.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.group_outlined,
                    size: 14,
                    color: tokens.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '${widget.groupName} · $txCount ${txCount == 1 ? 'Member' : 'Members'} · ${CurrencyFormatter.formatNaira(totals.netCash)}',
                      overflow: TextOverflow.ellipsis,
                      style: coTabularStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline, size: 13, color: tokens.textMuted),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'Idempotency lock active · Please keep screen open',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: tokens.textMuted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSuccessView(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final brandFg = tokens.isDark ? tokens.brandSoftText : tokens.brandPrimary;
    final r = _receiptData ?? const <String, dynamic>{};
    final batchId = r['batch_id']?.toString() ?? 'COL-OK';
    final groupName = r['group_name']?.toString() ?? widget.groupName;
    final fallbackTotals = _computeTotals();
    final totalCash =
        (r['total_cash'] as num?)?.toDouble() ?? fallbackTotals.netCash;
    final totalRep =
        ((r['total_repayment'] ?? r['total_repayments']) as num?)?.toDouble() ??
            fallbackTotals.totalRep;
    final totalSav =
        (r['total_savings'] as num?)?.toDouble() ?? fallbackTotals.totalSav;
    final totalRecs = (r['total_submitted'] ??
            r['items_processed'] ??
            widget.stagedTransactions.length) as num? ??
        widget.stagedTransactions.length;
    final ofcStr = r['officer_name']?.toString() ?? 'Field Credit Officer';
    final recordedAt = r['timestamp']?.toString() ??
        DateFormat('dd MMM yyyy, hh:mm a').format(DateTime.now());
    final isOfflineQueued = _isReceiptOfflineQueued(r);
    final items = (r['items'] as List<dynamic>?) ?? widget.stagedTransactions;

    final totStr = CurrencyFormatter.formatNaira(totalCash, showDecimals: true);
    final repStr = CurrencyFormatter.formatNaira(totalRep, showDecimals: true);
    final savStr = CurrencyFormatter.formatNaira(totalSav, showDecimals: true);

    final whatsappText = 'ICARE COLLECTION RECEIPT\n'
        'Batch Reference: $batchId\n'
        'Group: $groupName\n'
        'Recorded: $recordedAt\n'
        'Officer: $ofcStr\n'
        'Total Collected: $totStr\n'
        '- Loan Repayments: $repStr\n'
        '- Savings Deposits: $savStr\n'
        'Records: ${totalRecs.toInt()}\n'
        'Status: ${isOfflineQueued ? 'QUEUED LOCALLY (PENDING SYNC)' : 'COMMITTED TO PRIMARY VAULT CASH'}';

    return Column(
      key: const ValueKey('group-success'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(isMobile ? 14 : 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IcareCard(
                  padding: EdgeInsets.zero,
                  topAccentColor:
                      isOfflineQueued ? tokens.warningDot : tokens.successDot,
                  topAccentHeight: 3.5,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            if (isOfflineQueued)
                              Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: tokens.warningBg,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: tokens.warningBorder,
                                    width: 1.5,
                                  ),
                                ),
                                child: Icon(
                                  Icons.cloud_upload_outlined,
                                  color: tokens.warningDot,
                                  size: 22,
                                ),
                              )
                            else
                              const _AnimatedSuccessCheckmark(size: 44),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  IcareStatusBadge(
                                    label: isOfflineQueued
                                        ? 'Queued Offline'
                                        : 'Posted to Vault',
                                    variant: isOfflineQueued
                                        ? IcareBadgeVariant.warning
                                        : IcareBadgeVariant.success,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    isOfflineQueued
                                        ? 'Stored in Device Outbox'
                                        : 'Committed to Primary Vault',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    isOfflineQueued
                                        ? 'Will synchronize automatically once online.'
                                        : 'All member repayments & savings are balanced.',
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
                      ),
                      Divider(height: 1, color: tokens.borderSubtle),
                      Container(
                        width: double.infinity,
                        color: tokens.brandSoftBg.withValues(
                          alpha: tokens.isDark ? 0.5 : 0.65,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Expanded(
                                  child: Text(
                                    'TOTAL CASH COLLECTED',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.4,
                                      color: brandFg,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    '${totalRecs.toInt()} ${totalRecs.toInt() == 1 ? 'Record' : 'Records'}',
                                    textAlign: TextAlign.end,
                                    style: coTabularStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                totStr,
                                style: coTabularStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w900,
                                  color: brandFg,
                                  letterSpacing: -0.4,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              children: [
                                Text(
                                  'Repayments: $repStr',
                                  style: coTabularStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.textSecondary,
                                  ),
                                ),
                                Text(
                                  'Savings: $savStr',
                                  style: coTabularStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.successText,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                IcareCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _CollectionReceiptMetaRow(
                        label: 'Batch Reference',
                        value: batchId,
                        isCopyable: true,
                      ),
                      Divider(height: 10, color: tokens.borderSubtle),
                      _CollectionReceiptMetaRow(
                        label: 'Group / Source',
                        value: groupName,
                      ),
                      Divider(height: 10, color: tokens.borderSubtle),
                      _CollectionReceiptMetaRow(
                        label: 'Officer / Branch',
                        value: ofcStr,
                      ),
                      Divider(height: 10, color: tokens.borderSubtle),
                      _CollectionReceiptMetaRow(
                        label: 'Recorded At',
                        value: recordedAt,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                IcareCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      InkWell(
                        onTap: () => setState(
                          () => _itemizedExpanded = !_itemizedExpanded,
                        ),
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.list_alt_rounded,
                                size: 17,
                                color: brandFg,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Member Verification (${items.length})',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.textPrimary,
                                  ),
                                ),
                              ),
                              Icon(
                                _itemizedExpanded
                                    ? Icons.expand_less_rounded
                                    : Icons.expand_more_rounded,
                                size: 19,
                                color: tokens.textMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_itemizedExpanded) ...[
                        Divider(height: 1, color: tokens.borderSubtle),
                        if (isMobile)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              children: items.asMap().entries.map((entry) {
                                final idx = entry.key;
                                final it = entry.value;
                                final cName = (it['client_name'] ??
                                        it['client'] ??
                                        'Member')
                                    .toString();
                                final rep = _toDouble(
                                  it['loan_repayment_amount'] ?? it['repayment'],
                                );
                                final sav = _toDouble(
                                  it['savings_deposit_amount'] ?? it['savings'],
                                );
                                final stat = (it['status'] ??
                                        it['payment_status'] ??
                                        'POSTED')
                                    .toString();

                                return Container(
                                  margin: EdgeInsets.only(
                                    bottom: idx == items.length - 1 ? 0 : 8,
                                  ),
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceSubtle,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: tokens.borderSubtle,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              cName,
                                              maxLines: 2,
                                              softWrap: true,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w700,
                                                color: tokens.textPrimary,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              'Rep ${rep > 0 ? CurrencyFormatter.formatNaira(rep, showDecimals: true) : '—'} · Sav ${sav > 0 ? CurrencyFormatter.formatNaira(sav, showDecimals: true) : '—'}',
                                              style: coTabularStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: tokens.textSecondary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      _CollectionPaymentStatusBadge(
                                        rawStatus: stat,
                                        loanRepayment: rep,
                                        compact: true,
                                      ),
                                    ],
                                  ),
                                );
                              }).toList(),
                            ),
                          )
                        else
                          CoControlledHorizontalScroll(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minWidth: 500),
                              child: Table(
                                columnWidths: const {
                                  0: FlexColumnWidth(2.4),
                                  1: FlexColumnWidth(1.4),
                                  2: FlexColumnWidth(1.4),
                                  3: FlexColumnWidth(1.3),
                                },
                                children: [
                                  TableRow(
                                    decoration: BoxDecoration(
                                      color: tokens.surfaceSubtle,
                                    ),
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          'Client / Member',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 11,
                                            color: tokens.textSecondary,
                                          ),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          'Repayment (₦)',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 11,
                                            color: tokens.textSecondary,
                                          ),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          'Savings (₦)',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 11,
                                            color: tokens.textSecondary,
                                          ),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 8,
                                        ),
                                        child: Text(
                                          'Posting Status',
                                          style: TextStyle(
                                            fontWeight: FontWeight.w700,
                                            fontSize: 11,
                                            color: tokens.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  ...items.map((it) {
                                    final cName = (it['client_name'] ??
                                            it['client'] ??
                                            'Member')
                                        .toString();
                                    final rep = _toDouble(
                                      it['loan_repayment_amount'] ??
                                          it['repayment'],
                                    );
                                    final sav = _toDouble(
                                      it['savings_deposit_amount'] ??
                                          it['savings'],
                                    );
                                    final stat = (it['status'] ??
                                            it['payment_status'] ??
                                            'POSTED')
                                        .toString();

                                    return TableRow(
                                      decoration: BoxDecoration(
                                        border: Border(
                                          top: BorderSide(
                                            color: tokens.borderSubtle,
                                          ),
                                        ),
                                      ),
                                      children: [
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          child: Text(
                                            cName,
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color: tokens.textPrimary,
                                            ),
                                          ),
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          child: Text(
                                            rep > 0
                                                ? CurrencyFormatter.formatNaira(
                                                    rep,
                                                    showDecimals: true,
                                                  )
                                                : '—',
                                            style: coTabularStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w500,
                                              color: tokens.textPrimary,
                                            ),
                                          ),
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          child: Text(
                                            sav > 0
                                                ? CurrencyFormatter.formatNaira(
                                                    sav,
                                                    showDecimals: true,
                                                  )
                                                : '—',
                                            style: coTabularStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w500,
                                              color: tokens.textPrimary,
                                            ),
                                          ),
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 6,
                                          ),
                                          child: Align(
                                            alignment: Alignment.centerLeft,
                                            child: _CollectionPaymentStatusBadge(
                                              rawStatus: stat,
                                              loanRepayment: rep,
                                            ),
                                          ),
                                        ),
                                      ],
                                    );
                                  }),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                IcareCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    children: [
                      InkWell(
                        onTap: () => setState(
                          () => _whatsappExpanded = !_whatsappExpanded,
                        ),
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.share_outlined,
                                size: 17,
                                color: brandFg,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'WhatsApp Receipt Summary',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.textPrimary,
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                icon: Icon(
                                  Icons.copy_rounded,
                                  size: 13,
                                  color: brandFg,
                                ),
                                label: Text(
                                  'Copy',
                                  style: TextStyle(
                                    color: brandFg,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  minimumSize: Size.zero,
                                ),
                                onPressed: () {
                                  Clipboard.setData(
                                    ClipboardData(text: whatsappText),
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'WhatsApp receipt copied to clipboard',
                                      ),
                                      duration: Duration(seconds: 2),
                                    ),
                                  );
                                },
                              ),
                              Icon(
                                _whatsappExpanded
                                    ? Icons.expand_less_rounded
                                    : Icons.expand_more_rounded,
                                size: 19,
                                color: tokens.textMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_whatsappExpanded) ...[
                        Divider(height: 1, color: tokens.borderSubtle),
                        Container(
                          width: double.infinity,
                          color: tokens.surfaceSubtle,
                          padding: const EdgeInsets.all(14),
                          child: SelectableText(
                            whatsappText,
                            style: coTabularStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: tokens.textPrimary,
                              height: 1.45,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        _CollectionModalFooterBar(
          isMobile: isMobile,
          secondaryLabel:
              isMobile ? 'View History' : 'View in History & Audit',
          secondaryIcon: Icons.history_rounded,
          onSecondary: widget.onViewHistory,
          primaryLabel: isMobile ? 'Record Next' : 'Record Next Group',
          primaryIcon: Icons.refresh_rounded,
          onPrimary: widget.onDismissAndReset,
          secondaryFlex: 1,
          primaryFlex: 1,
        ),
      ],
    );
  }

  Widget _buildErrorView(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final primaryBg =
        tokens.isDark ? tokens.brandPrimaryDark : tokens.brandPrimary;

    return Center(
      key: const ValueKey('group-error'),
      child: SingleChildScrollView(
        padding: EdgeInsets.all(isMobile ? 16 : 24),
        child: IcareCard(
          topAccentColor: tokens.dangerDot,
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: tokens.dangerBg,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.error_outline_rounded,
                  size: 28,
                  color: tokens.dangerDot,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Posting Interrupted',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: tokens.dangerBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.dangerBorder),
                ),
                child: Text(
                  _errorMessage ??
                      'An error occurred while posting collections to the ledger. Staged entries were preserved.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: tokens.dangerText,
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () =>
                          setState(() => _phase = _ModalStage.confirmation),
                      icon: const Icon(Icons.arrow_back_rounded, size: 16),
                      label: const Text(
                        'Edit Entries',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        foregroundColor: tokens.textSecondary,
                        side: BorderSide(color: tokens.borderStrong),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _startPosting,
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text(
                        'Retry',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        backgroundColor: primaryBg,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        elevation: 0,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// =========================================================================
// SINGLE CLIENT 4-PHASE ANIMATED CONFIRMATION & RECEIPT MODAL
// =========================================================================

class _SingleClientFlowModal extends StatefulWidget {
  final Map<String, dynamic> clientObj;
  final String dateStr;
  final String? loanId;
  final double expRep;
  final double savVal;
  final double grpSavVal;
  final double repVal;
  final double appVal;
  final double pbVal;
  final double miscVal;
  final double cfdVal;
  final double bonVal;
  final bool isNotPaid;
  final String note;
  final bool isOnline;
  final Future<Map<String, dynamic>> Function() onConfirmPost;
  final VoidCallback onDismissAndReset;
  final VoidCallback onViewHistory;
  final bool isDialog;

  const _SingleClientFlowModal({
    required this.clientObj,
    required this.dateStr,
    required this.loanId,
    required this.expRep,
    required this.savVal,
    required this.grpSavVal,
    required this.repVal,
    required this.appVal,
    required this.pbVal,
    required this.miscVal,
    this.cfdVal = 0.0,
    this.bonVal = 0.0,
    required this.isNotPaid,
    required this.note,
    required this.isOnline,
    required this.onConfirmPost,
    required this.onDismissAndReset,
    required this.onViewHistory,
    this.isDialog = true,
  });

  @override
  State<_SingleClientFlowModal> createState() => _SingleClientFlowModalState();
}

class _SingleClientFlowModalState extends State<_SingleClientFlowModal> {
  _ModalStage _phase = _ModalStage.confirmation;
  Map<String, dynamic>? _receiptData;
  String? _errorMessage;
  int _postingStep = 0;
  Timer? _stepTimer;

  @override
  void dispose() {
    _stepTimer?.cancel();
    super.dispose();
  }

  Future<void> _startPosting() async {
    HapticFeedback.mediumImpact();
    setState(() {
      _phase = _ModalStage.posting;
      _postingStep = 0;
      _errorMessage = null;
    });

    _stepTimer?.cancel();
    _stepTimer = Timer.periodic(const Duration(milliseconds: 750), (t) {
      if (mounted && _phase == _ModalStage.posting) {
        setState(() {
          _postingStep = (_postingStep + 1) % 3;
        });
      }
    });

    try {
      final res = await widget.onConfirmPost();
      _stepTimer?.cancel();
      if (mounted) {
        setState(() {
          _receiptData = res['receipt'] as Map<String, dynamic>? ?? res;
          _phase = _ModalStage.success;
        });
        HapticFeedback.heavyImpact();
      }
    } catch (e) {
      _stepTimer?.cancel();
      if (mounted) {
        setState(() {
          _errorMessage = AppErrorDetails.from(e).message;
          _phase = _ModalStage.error;
        });
        HapticFeedback.vibrate();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isMobile = !widget.isDialog || MediaQuery.sizeOf(context).width < 700;
    final clientName = widget.clientObj['client_name']?.toString() ?? 'Client';
    final isOfflineQueued = _isReceiptOfflineQueued(_receiptData);
    final brandFg = tokens.isDark ? tokens.brandSoftText : tokens.brandPrimary;

    final title = switch (_phase) {
      _ModalStage.confirmation => 'Review Client Collection',
      _ModalStage.posting => 'Posting to Vault',
      _ModalStage.success => isOfflineQueued
          ? 'Client Entry Queued Offline'
          : 'Client Collection Confirmed',
      _ModalStage.error => 'Posting Interrupted',
    };

    final subtitle = switch (_phase) {
      _ModalStage.confirmation =>
        'Verify entries for $clientName before ledger commitment.',
      _ModalStage.posting =>
        'Committing journal entries to Primary Vault Cash.',
      _ModalStage.success => isOfflineQueued
          ? 'Saved to device outbox for synchronization when online.'
          : 'Successfully committed to Primary Vault Cash.',
      _ModalStage.error => 'Unable to complete ledger submission.',
    };

    final iconData = switch (_phase) {
      _ModalStage.confirmation => Icons.person_outline_rounded,
      _ModalStage.posting => Icons.sync_rounded,
      _ModalStage.success => isOfflineQueued
          ? Icons.cloud_upload_outlined
          : Icons.check_circle_outline_rounded,
      _ModalStage.error => Icons.error_outline_rounded,
    };

    final iconBg = switch (_phase) {
      _ModalStage.confirmation => tokens.brandSoftBg,
      _ModalStage.posting => tokens.brandSoftBg,
      _ModalStage.success =>
        isOfflineQueued ? tokens.warningBg : tokens.successBg,
      _ModalStage.error => tokens.dangerBg,
    };

    final iconColor = switch (_phase) {
      _ModalStage.confirmation => brandFg,
      _ModalStage.posting => brandFg,
      _ModalStage.success =>
        isOfflineQueued ? tokens.warningDot : tokens.successDot,
      _ModalStage.error => tokens.dangerDot,
    };

    return _CollectionModalShell(
      isDialog: widget.isDialog,
      title: title,
      subtitle: subtitle,
      iconData: iconData,
      iconBg: iconBg,
      iconColor: iconColor,
      showClose: _phase != _ModalStage.posting,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 280),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, anim) => FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.97, end: 1.0).animate(anim),
            child: child,
          ),
        ),
        child: switch (_phase) {
          _ModalStage.confirmation => _buildConfirmationView(isMobile),
          _ModalStage.posting => _buildPostingView(isMobile),
          _ModalStage.success => _buildSuccessView(isMobile),
          _ModalStage.error => _buildErrorView(isMobile),
        },
      ),
    );
  }

  List<({String label, String value, Color color})> _buildItemizedEntries(
    IcareSurfaceTokens tokens,
  ) {
    final entries = <({String label, String value, Color color})>[];
    if (widget.isNotPaid) {
      entries.add((
        label: 'Loan Repayment',
        value:
            'Marked NOT PAID (${CurrencyFormatter.formatNaira(widget.expRep)} Arrears)',
        color: tokens.dangerText,
      ));
    } else if (widget.repVal > 0) {
      entries.add((
        label: 'Loan Repayment',
        value: CurrencyFormatter.formatNaira(widget.repVal, showDecimals: true),
        color: tokens.textPrimary,
      ));
    }
    if (widget.savVal > 0) {
      entries.add((
        label: 'Personal Savings',
        value: CurrencyFormatter.formatNaira(widget.savVal, showDecimals: true),
        color: tokens.successText,
      ));
    }
    if (widget.grpSavVal > 0) {
      entries.add((
        label: 'Group Savings',
        value:
            CurrencyFormatter.formatNaira(widget.grpSavVal, showDecimals: true),
        color: tokens.successText,
      ));
    }
    if (widget.appVal > 0) {
      entries.add((
        label: 'Application Fee',
        value: CurrencyFormatter.formatNaira(widget.appVal, showDecimals: true),
        color: tokens.warningText,
      ));
    }
    if (widget.pbVal > 0) {
      entries.add((
        label: 'Pass Book Fee',
        value: CurrencyFormatter.formatNaira(widget.pbVal, showDecimals: true),
        color: tokens.warningText,
      ));
    }
    if (widget.miscVal > 0) {
      entries.add((
        label: 'Misc Fee (Misc Savings)',
        value: CurrencyFormatter.formatNaira(widget.miscVal, showDecimals: true),
        color: tokens.textSecondary,
      ));
    }
    if (widget.cfdVal > 0) {
      entries.add((
        label: 'Credit Form Damage',
        value: CurrencyFormatter.formatNaira(widget.cfdVal, showDecimals: true),
        color: tokens.warningText,
      ));
    }
    if (widget.bonVal > 0) {
      entries.add((
        label: 'Bonus Fee',
        value: CurrencyFormatter.formatNaira(widget.bonVal, showDecimals: true),
        color: tokens.warningText,
      ));
    }
    return entries;
  }

  Widget _buildConfirmationView(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final brandFg = tokens.isDark ? tokens.brandSoftText : tokens.brandPrimary;
    final clientName = widget.clientObj['client_name']?.toString() ?? 'Client';
    final clientCode = widget.clientObj['client_code']?.toString() ?? 'CLI-N/A';
    final groupName = widget.clientObj['group_name']?.toString() ?? 'Ungrouped';
    final totalFees =
        widget.appVal + widget.pbVal + widget.miscVal + widget.cfdVal + widget.bonVal;
    final totalSavings = widget.savVal + widget.grpSavVal;
    final totalCash = widget.repVal + totalSavings + totalFees;
    final entries = _buildItemizedEntries(tokens);

    return Column(
      key: const ValueKey('single-confirmation'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(isMobile ? 14 : 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IcareCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: tokens.brandSoftBg,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: tokens.brandSoftBorder),
                            ),
                            child: Icon(
                              Icons.badge_outlined,
                              size: 20,
                              color: brandFg,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  clientName,
                                  maxLines: 2,
                                  softWrap: true,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                    color: tokens.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '$clientCode · $groupName',
                                  maxLines: 2,
                                  softWrap: true,
                                  overflow: TextOverflow.ellipsis,
                                  style: coTabularStyle(
                                    fontSize: 12,
                                    color: tokens.textMuted,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          _CollectionContextChip(
                            icon: Icons.calendar_today_outlined,
                            label: widget.dateStr,
                          ),
                          if (widget.isNotPaid)
                            const IcareStatusBadge(
                              label: 'Marked Not Paid',
                              variant: IcareBadgeVariant.danger,
                            )
                          else if (!widget.isOnline)
                            const IcareStatusBadge(
                              label: 'Offline Outbox',
                              variant: IcareBadgeVariant.warning,
                            )
                          else
                            const IcareStatusBadge(
                              label: 'Primary Vault',
                              variant: IcareBadgeVariant.success,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                IcareCard(
                  padding: EdgeInsets.zero,
                  topAccentColor: tokens.brandPrimary,
                  topAccentHeight: 3.5,
                  child: Container(
                    width: double.infinity,
                    color: tokens.brandSoftBg.withValues(
                      alpha: tokens.isDark ? 0.55 : 0.7,
                    ),
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'TOTAL PHYSICAL CASH',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.45,
                                  color: brandFg,
                                ),
                              ),
                              const SizedBox(height: 4),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  CurrencyFormatter.formatNaira(
                                    totalCash,
                                    showDecimals: true,
                                  ),
                                  style: coTabularStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w900,
                                    color: brandFg,
                                    letterSpacing: -0.5,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                'Rep ${CurrencyFormatter.formatNaira(widget.repVal)} · Sav ${CurrencyFormatter.formatNaira(totalSavings)} · Fees ${CurrencyFormatter.formatNaira(totalFees)}',
                                softWrap: true,
                                style: coTabularStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: tokens.surfaceElevated,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: tokens.brandSoftBorder),
                          ),
                          child: Icon(
                            Icons.payments_outlined,
                            size: 22,
                            color: brandFg,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                IcareCard(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Transaction Breakdown',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: tokens.textPrimary,
                              ),
                            ),
                          ),
                          Text(
                            '${entries.length} ${entries.length == 1 ? 'Item' : 'Items'}',
                            style: coTabularStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: tokens.textMuted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Divider(height: 1, color: tokens.borderSubtle),
                      ...entries.asMap().entries.map((entry) {
                        final idx = entry.key;
                        final item = entry.value;
                        return _CollectionReceiptRow(
                          label: item.label,
                          value: item.value,
                          valueColor: item.color,
                          showDivider: idx < entries.length - 1,
                        );
                      }),
                      if (widget.note.isNotEmpty) ...[
                        Divider(height: 12, color: tokens.borderSubtle),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: tokens.surfaceSubtle,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Remarks:',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.textMuted,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  widget.note,
                                  softWrap: true,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: tokens.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        _CollectionModalFooterBar(
          isMobile: isMobile,
          secondaryLabel: isMobile ? 'Edit' : 'Edit Entry',
          secondaryIcon: Icons.arrow_back_rounded,
          onSecondary: () => Navigator.of(context).pop(),
          primaryLabel: isMobile
              ? 'Confirm (${CurrencyFormatter.formatNaira(totalCash)})'
              : 'Confirm & Post (${CurrencyFormatter.formatNaira(totalCash)})',
          primaryIcon: Icons.check_circle_outline_rounded,
          onPrimary: _startPosting,
          secondaryFlex: 2,
          primaryFlex: 3,
        ),
      ],
    );
  }

  Widget _buildPostingView(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final clientName = widget.clientObj['client_name']?.toString() ?? 'Client';
    final totalCash = widget.repVal +
        widget.savVal +
        widget.grpSavVal +
        widget.appVal +
        widget.pbVal +
        widget.miscVal +
        widget.cfdVal +
        widget.bonVal;

    return Center(
      key: const ValueKey('single-posting'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const _AnimatedPulsingVaultIcon(),
            const SizedBox(height: 22),
            Text(
              'Posting Collection to Vault',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: tokens.textPrimary,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 8),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: Text(
                switch (_postingStep) {
                  0 => 'Verifying client portfolio & balances...',
                  1 => 'Committing entries to Primary Vault Cash...',
                  _ => 'Securing double-entry ledger & fee trail...',
                },
                key: ValueKey<int>(_postingStep),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: tokens.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.surfaceSubtle,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.person_outline_rounded,
                    size: 14,
                    color: tokens.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '$clientName · ${CurrencyFormatter.formatNaira(totalCash)}',
                      overflow: TextOverflow.ellipsis,
                      style: coTabularStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_outline, size: 13, color: tokens.textMuted),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'Idempotency lock active · Please keep screen open',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: tokens.textMuted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSuccessView(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final brandFg = tokens.isDark ? tokens.brandSoftText : tokens.brandPrimary;
    final r = _receiptData ?? const <String, dynamic>{};
    final batchId = r['batch_id']?.toString() ?? 'COL-SC-OK';
    final clientName = widget.clientObj['client_name']?.toString() ?? 'Client';
    final clientCode = widget.clientObj['client_code']?.toString() ?? 'CLI-N/A';
    final groupName = widget.clientObj['group_name']?.toString() ?? 'Ungrouped';
    final totalCash = (r['total_cash'] as num?)?.toDouble() ??
        (widget.repVal +
            widget.savVal +
            widget.grpSavVal +
            widget.appVal +
            widget.pbVal +
            widget.miscVal +
            widget.cfdVal +
            widget.bonVal);
    final recordedAt = r['timestamp']?.toString() ??
        DateFormat('dd MMM yyyy, hh:mm a').format(DateTime.now());
    final isOfflineQueued = _isReceiptOfflineQueued(r);
    final entries = _buildItemizedEntries(tokens);
    final totalStr =
        CurrencyFormatter.formatNaira(totalCash, showDecimals: true);

    final receiptCopyText = [
      'ICARE DIGITAL VAULT RECEIPT',
      'Receipt Reference: $batchId',
      'Client: $clientName ($clientCode)',
      'Group: $groupName',
      'Recorded At: $recordedAt',
      ...entries.map((e) => '${e.label}: ${e.value}'),
      'Total Cash Collected: $totalStr',
      'Status: ${isOfflineQueued ? 'QUEUED OFFLINE' : 'POSTED TO PRIMARY VAULT'}',
    ].join('\n');

    return Column(
      key: const ValueKey('single-success'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.all(isMobile ? 14 : 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                IcareCard(
                  padding: EdgeInsets.zero,
                  topAccentColor:
                      isOfflineQueued ? tokens.warningDot : tokens.successDot,
                  topAccentHeight: 3.5,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            if (isOfflineQueued)
                              Container(
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: tokens.warningBg,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: tokens.warningBorder,
                                    width: 1.5,
                                  ),
                                ),
                                child: Icon(
                                  Icons.cloud_upload_outlined,
                                  color: tokens.warningDot,
                                  size: 22,
                                ),
                              )
                            else
                              const _AnimatedSuccessCheckmark(size: 44),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  IcareStatusBadge(
                                    label: isOfflineQueued
                                        ? 'Queued Offline'
                                        : 'Posted to Vault',
                                    variant: isOfflineQueued
                                        ? IcareBadgeVariant.warning
                                        : IcareBadgeVariant.success,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    isOfflineQueued
                                        ? 'Stored in Device Outbox'
                                        : 'Committed to Primary Vault Cash',
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.textPrimary,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    isOfflineQueued
                                        ? 'Will synchronize automatically once connected.'
                                        : 'Recorded with client attribution & ledger entry.',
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
                      ),
                      Divider(height: 1, color: tokens.borderSubtle),
                      Container(
                        width: double.infinity,
                        color: tokens.brandSoftBg.withValues(
                          alpha: tokens.isDark ? 0.5 : 0.65,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'TOTAL CASH COLLECTED',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.4,
                                  color: brandFg,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              totalStr,
                              style: coTabularStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w900,
                                color: brandFg,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                IcareCard(
                  padding: EdgeInsets.zero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        color: tokens.surfaceSubtle,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 9,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                'DIGITAL VAULT RECEIPT',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.45,
                                  color: tokens.textSecondary,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: () {
                                Clipboard.setData(
                                  ClipboardData(text: receiptCopyText),
                                );
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'Client receipt copied to clipboard',
                                    ),
                                    duration: Duration(seconds: 2),
                                  ),
                                );
                              },
                              icon: Icon(
                                Icons.copy_rounded,
                                size: 13,
                                color: brandFg,
                              ),
                              label: Text(
                                'Copy Receipt',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                  color: brandFg,
                                ),
                              ),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 4,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Divider(height: 1, color: tokens.borderSubtle),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (isOfflineQueued) ...[
                              Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(bottom: 10),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.warningBg,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: tokens.warningBorder,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.access_time_filled,
                                      size: 14,
                                      color: tokens.warningText,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        'Offline receipt queued locally · pending sync to Vault Cash',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: tokens.warningText,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                            _CollectionReceiptMetaRow(
                              label: 'Receipt Reference',
                              value: batchId,
                              isCopyable: true,
                            ),
                            Divider(height: 10, color: tokens.borderSubtle),
                            _CollectionReceiptMetaRow(
                              label: 'Client',
                              value: '$clientName ($clientCode)',
                            ),
                            Divider(height: 10, color: tokens.borderSubtle),
                            _CollectionReceiptMetaRow(
                              label: 'Group',
                              value: groupName,
                            ),
                            Divider(height: 10, color: tokens.borderSubtle),
                            _CollectionReceiptMetaRow(
                              label: 'Recorded At',
                              value: recordedAt,
                            ),
                            if (entries.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Divider(height: 1, color: tokens.borderStrong),
                              ...entries.asMap().entries.map((entry) {
                                final idx = entry.key;
                                final item = entry.value;
                                return _CollectionReceiptRow(
                                  label: item.label,
                                  value: item.value,
                                  valueColor: item.color,
                                  showDivider: idx < entries.length - 1,
                                );
                              }),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        _CollectionModalFooterBar(
          isMobile: isMobile,
          secondaryLabel: 'View History',
          secondaryIcon: Icons.history_rounded,
          onSecondary: widget.onViewHistory,
          primaryLabel: isMobile ? 'Record Next' : 'Record Next Client',
          primaryIcon: Icons.check_rounded,
          onPrimary: widget.onDismissAndReset,
          secondaryFlex: 1,
          primaryFlex: 1,
        ),
      ],
    );
  }

  Widget _buildErrorView(bool isMobile) {
    final tokens = IcareSurfaceTokens.of(context);
    final primaryBg =
        tokens.isDark ? tokens.brandPrimaryDark : tokens.brandPrimary;

    return Center(
      key: const ValueKey('single-error'),
      child: SingleChildScrollView(
        padding: EdgeInsets.all(isMobile ? 16 : 24),
        child: IcareCard(
          topAccentColor: tokens.dangerDot,
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: tokens.dangerBg,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.error_outline_rounded,
                  size: 28,
                  color: tokens.dangerDot,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Posting Failed',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: tokens.dangerBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: tokens.dangerBorder),
                ),
                child: Text(
                  _errorMessage ?? 'An unknown error occurred.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: tokens.dangerText,
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        foregroundColor: tokens.textSecondary,
                        side: BorderSide(color: tokens.borderStrong),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      onPressed: () =>
                          setState(() => _phase = _ModalStage.confirmation),
                      child: const Text(
                        'Edit Entry',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _startPosting,
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        backgroundColor: primaryBg,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        elevation: 0,
                      ),
                      child: const Text(
                        'Retry Posting',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// =========================================================================
// CELEBRATORY CHECKMARK & PULSING VAULT ANIMATION WIDGETS
// =========================================================================

class _AnimatedSuccessCheckmark extends StatefulWidget {
  final double size;

  const _AnimatedSuccessCheckmark({this.size = 54});

  @override
  State<_AnimatedSuccessCheckmark> createState() =>
      _AnimatedSuccessCheckmarkState();
}

class _AnimatedSuccessCheckmarkState extends State<_AnimatedSuccessCheckmark>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _scaleAnim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _scaleAnim = CurvedAnimation(parent: _ctrl, curve: Curves.easeOutBack);
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return ScaleTransition(
      scale: _scaleAnim,
      child: Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          color: tokens.successBg,
          shape: BoxShape.circle,
          border: Border.all(color: tokens.successBorder, width: 2),
          boxShadow: tokens.isDark
              ? null
              : const [
                  BoxShadow(
                    color: Color(0x1F059669),
                    blurRadius: 12,
                    offset: Offset(0, 4),
                  ),
                ],
        ),
        child: Icon(
          Icons.check_rounded,
          color: tokens.successDot,
          size: widget.size * 0.56,
        ),
      ),
    );
  }
}

class _AnimatedPulsingVaultIcon extends StatefulWidget {
  const _AnimatedPulsingVaultIcon();

  @override
  State<_AnimatedPulsingVaultIcon> createState() =>
      _AnimatedPulsingVaultIconState();
}

class _AnimatedPulsingVaultIconState extends State<_AnimatedPulsingVaultIcon>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseCtrl;
  late Animation<double> _pulseAnim;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.94, end: 1.06).animate(
      CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return ScaleTransition(
      scale: _pulseAnim,
      child: Container(
        width: 72,
        height: 72,
        decoration: BoxDecoration(
          color: tokens.brandSoftBg,
          shape: BoxShape.circle,
          border: Border.all(color: tokens.brandSoftBorder, width: 2),
          boxShadow: tokens.isDark
              ? null
              : const [
                  BoxShadow(
                    color: Color(0x1F059669),
                    blurRadius: 16,
                    offset: Offset(0, 6),
                  ),
                ],
        ),
        child: Center(
          child: SizedBox(
            width: 38,
            height: 38,
            child: CircularProgressIndicator(
              strokeWidth: 3.5,
              valueColor: AlwaysStoppedAnimation<Color>(tokens.brandPrimary),
            ),
          ),
        ),
      ),
    );
  }
}
