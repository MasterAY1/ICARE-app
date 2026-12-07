import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/datasources/groups_directory_api_service.dart';
import '../../data/models/groups_directory_models.dart';

/// Filter & pagination states for Groups & Members Directory.
final gdSelectedBranchProvider = StateProvider.autoDispose<String?>((ref) => null);

final gdGroupOfficerFilterProvider = StateProvider.autoDispose<String?>((ref) => null);
final gdGroupMeetingDayFilterProvider = StateProvider.autoDispose<String?>((ref) => null);
final gdGroupStatusFilterProvider = StateProvider.autoDispose<String?>((ref) => null);
final gdGroupSearchProvider = StateProvider.autoDispose<String>((ref) => '');
final gdGroupOffsetProvider = StateProvider.autoDispose<int>((ref) => 0);

final gdMemberGroupFilterProvider = StateProvider.autoDispose<String?>((ref) => null);
final gdMemberOfficerFilterProvider = StateProvider.autoDispose<String?>((ref) => null);
final gdMemberMeetingDayFilterProvider = StateProvider.autoDispose<String?>((ref) => null);
final gdMemberStatusFilterProvider = StateProvider.autoDispose<String?>((ref) => null);
final gdMemberOverdueOnlyProvider = StateProvider.autoDispose<bool>((ref) => false);
final gdMemberSearchProvider = StateProvider.autoDispose<String>((ref) => '');
final gdMemberOffsetProvider = StateProvider.autoDispose<int>((ref) => 0);

final groupsDirectoryListProvider =
    FutureProvider.autoDispose<GroupDirectoryListResponseModel>((ref) {
  final api = ref.watch(groupsDirectoryApiServiceProvider);
  return api.listGroups(
    branchId: ref.watch(gdSelectedBranchProvider),
    officerId: ref.watch(gdGroupOfficerFilterProvider),
    meetingDay: ref.watch(gdGroupMeetingDayFilterProvider),
    statusFilter: ref.watch(gdGroupStatusFilterProvider),
    search: ref.watch(gdGroupSearchProvider),
    limit: 25,
    offset: ref.watch(gdGroupOffsetProvider),
  );
});

final membersDirectoryListProvider =
    FutureProvider.autoDispose<MemberDirectoryListResponseModel>((ref) {
  final api = ref.watch(groupsDirectoryApiServiceProvider);
  return api.listMembers(
    branchId: ref.watch(gdSelectedBranchProvider),
    groupId: ref.watch(gdMemberGroupFilterProvider),
    officerId: ref.watch(gdMemberOfficerFilterProvider),
    meetingDay: ref.watch(gdMemberMeetingDayFilterProvider),
    statusFilter: ref.watch(gdMemberStatusFilterProvider),
    overdueOnly: ref.watch(gdMemberOverdueOnlyProvider),
    search: ref.watch(gdMemberSearchProvider),
    limit: 25,
    offset: ref.watch(gdMemberOffsetProvider),
  );
});

final pendingProfileRequestsProvider =
    FutureProvider.autoDispose<List<PendingClientProfileRequestModel>>((ref) {
  final api = ref.watch(groupsDirectoryApiServiceProvider);
  return api.getPendingProfileRequests(branchId: ref.watch(gdSelectedBranchProvider));
});

void invalidateGroupsDirectoryProviders(WidgetRef ref) {
  ref.invalidate(groupsDirectoryListProvider);
  ref.invalidate(membersDirectoryListProvider);
  ref.invalidate(pendingProfileRequestsProvider);
}
