import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import '../../../../core/theme/icare_motion.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/utils/currency_formatter.dart';
import '../../../../core/widgets/icare_sheet_container.dart';
import '../../../../core/widgets/icare_skeleton_loader.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/datasources/groups_directory_api_service.dart';
import '../../data/models/groups_directory_models.dart';
import 'um_shared_widgets.dart';

typedef GdFlashCallback = void Function(String message, {bool isError});

const List<String> gdMeetingDays = [
  'Daily',
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
];

Future<bool?> showCreateOrEditGroupDialog({
  required BuildContext context,
  required WidgetRef ref,
  required bool isAdmin,
  required List<DirectoryBranchOptionModel> availableBranches,
  required List<DirectoryOfficerOptionModel> availableOfficers,
  required String? defaultBranchId,
  GroupDirectoryItemModel? existing,
  required GdFlashCallback onFlash,
}) {
  final isEdit = existing != null;
  final nameCtrl = TextEditingController(text: existing?.name ?? '');
  final numCtrl = TextEditingController(text: existing?.groupNumber ?? '');
  final locCtrl = TextEditingController(text: existing?.meetingLocation ?? '');
  String selectedDay = gdMeetingDays.contains(existing?.meetingDay)
      ? existing!.meetingDay
      : 'Monday';
  String selectedStatus = (existing?.status.isNotEmpty == true) ? existing!.status : 'Active';
  String? selectedBranchId = existing?.branchId ??
      (defaultBranchId != null && defaultBranchId.isNotEmpty
          ? defaultBranchId
          : (availableBranches.isNotEmpty ? availableBranches.first.branchId : null));
  String? selectedOfficerId;
  String? selectedLeaderClientId = existing?.leaderClientId;
  bool clearLeader = false;
  bool isSaving = false;
  bool loadedMembers = !isEdit;
  List<MemberDirectoryItemModel> groupMembers = const [];
  final formKey = GlobalKey<FormState>();

  return showIcareAdaptiveSheet<bool>(
    context: context,
    enablePeekSnap: false,
    desktopConstraints: const BoxConstraints(maxWidth: 520, maxHeight: 680),
    builder: (dialogCtx, isDialog) {
      return StatefulBuilder(
        builder: (ctx, setDlg) {
          final tokens = IcareSurfaceTokens.of(ctx);
          final api = ref.read(groupsDirectoryApiServiceProvider);

          if (isEdit && !loadedMembers) {
            loadedMembers = true;
            api.getGroupMembers(existing.groupId).then((detail) {
              if (!ctx.mounted) return;
              setDlg(() {
                groupMembers = detail.members;
                if (selectedLeaderClientId != null &&
                    !groupMembers.any((m) => m.clientId == selectedLeaderClientId)) {
                  selectedLeaderClientId = null;
                }
              });
            }).catchError((_) {});
          }

          final branchOfficers = availableOfficers
              .where((o) => selectedBranchId == null || o.branchId == selectedBranchId)
              .toList();
          if (!isEdit &&
              selectedOfficerId != null &&
              !branchOfficers.any((o) => o.officerId == selectedOfficerId)) {
            selectedOfficerId = null;
          }

          return IcareSheetContainer(
            isDialog: isDialog,
            title: isDialog
                ? (isEdit ? 'Edit Group Details' : 'Create Operational Group')
                : (isEdit ? 'Edit Group' : 'New Group'),
            icon: isEdit ? Icons.edit_outlined : Icons.group_add_outlined,
            onClose: isSaving ? () {} : () => Navigator.of(dialogCtx).pop(false),
            showCloseButton: !isSaving,
            body: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isEdit && isAdmin && availableBranches.isNotEmpty) ...[
                    DropdownButtonFormField<String>(
                      key: ValueKey('branch_$selectedBranchId'),
                      initialValue: availableBranches.any((b) => b.branchId == selectedBranchId)
                          ? selectedBranchId
                          : availableBranches.first.branchId,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(ctx, label: 'Operational Branch'),
                      items: availableBranches
                          .map((b) => DropdownMenuItem(value: b.branchId, child: Text(b.name)))
                          .toList(),
                      onChanged: (v) => setDlg(() {
                        selectedBranchId = v;
                        selectedOfficerId = null;
                      }),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextFormField(
                    controller: nameCtrl,
                    decoration: umInputDecoration(ctx, label: 'Group Name *'),
                    validator: (v) =>
                        (v == null || v.trim().isEmpty) ? 'Group name is required' : null,
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: numCtrl,
                          decoration: umInputDecoration(
                            ctx,
                            label: 'Group Number',
                            hint: 'G-012',
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          key: ValueKey('day_$selectedDay'),
                          initialValue: selectedDay,
                          isExpanded: true,
                          dropdownColor: tokens.surfaceElevated,
                          decoration: umInputDecoration(ctx, label: 'Meeting Day'),
                          items: gdMeetingDays
                              .map((d) => DropdownMenuItem(value: d, child: Text(d)))
                              .toList(),
                          onChanged: (v) => setDlg(() => selectedDay = v ?? 'Monday'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: locCtrl,
                    decoration: umInputDecoration(
                      ctx,
                      label: 'Meeting Location',
                      hint: isDialog ? 'Street, hall, or landmark where members meet' : 'Hall or landmark',
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (!isEdit) ...[
                    DropdownButtonFormField<String>(
                      key: ValueKey('co_$selectedOfficerId'),
                      initialValue: branchOfficers.any((o) => o.officerId == selectedOfficerId)
                          ? selectedOfficerId
                          : '__UNASSIGNED__',
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(ctx, label: 'Assigned Credit Officer'),
                      items: [
                        const DropdownMenuItem(
                          value: '__UNASSIGNED__',
                          child: Text('Assign Later (Unassigned)'),
                        ),
                        ...branchOfficers.map(
                          (o) => DropdownMenuItem(
                            value: o.officerId,
                            child: Text('${o.displayLabel} (${o.username})'),
                          ),
                        ),
                      ],
                      onChanged: (v) => setDlg(
                        () => selectedOfficerId = (v == '__UNASSIGNED__') ? null : v,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (isEdit) ...[
                    DropdownButtonFormField<String>(
                      key: ValueKey('leader_${clearLeader ? 'CLEAR' : selectedLeaderClientId}'),
                      initialValue: clearLeader
                          ? '__CLEAR__'
                          : (groupMembers.any((m) => m.clientId == selectedLeaderClientId)
                              ? selectedLeaderClientId
                              : '__UNCHANGED__'),
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(ctx, label: isDialog ? 'Group Leader (Must Be Member)' : 'Group Leader'),
                      items: [
                        if (!clearLeader && selectedLeaderClientId == null)
                          DropdownMenuItem(
                            value: '__UNCHANGED__',
                            child: Text(
                              existing.leaderName.isNotEmpty
                                  ? 'Keep unlinked: ${existing.leaderName}'
                                  : 'No leader selected',
                            ),
                          ),
                        const DropdownMenuItem(
                          value: '__CLEAR__',
                          child: Text('Clear / No Assigned Leader'),
                        ),
                        ...groupMembers.map(
                          (m) => DropdownMenuItem(
                            value: m.clientId,
                            child: Text(
                              '${m.name} (${m.clientCode.isNotEmpty ? m.clientCode : 'Member'}) • ${m.phone ?? 'No phone'}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                      onChanged: (v) => setDlg(() {
                        if (v == '__CLEAR__') {
                          clearLeader = true;
                          selectedLeaderClientId = null;
                        } else if (v == '__UNCHANGED__') {
                          clearLeader = false;
                        } else {
                          clearLeader = false;
                          selectedLeaderClientId = v;
                        }
                      }),
                    ),
                    const SizedBox(height: 12),
                  ],
                  DropdownButtonFormField<String>(
                    key: ValueKey('st_$selectedStatus'),
                    initialValue:
                        (selectedStatus == 'Active' || selectedStatus == 'Inactive')
                            ? selectedStatus
                            : 'Active',
                    isExpanded: true,
                    dropdownColor: tokens.surfaceElevated,
                    decoration: umInputDecoration(ctx, label: 'Group Status'),
                    items: const [
                      DropdownMenuItem(value: 'Active', child: Text('Active')),
                      DropdownMenuItem(value: 'Inactive', child: Text('Inactive')),
                    ],
                    onChanged: (v) => setDlg(() => selectedStatus = v ?? 'Active'),
                  ),
                ],
              ),
            ),
            secondaryAction: OutlinedButton(
              onPressed: isSaving ? null : () => Navigator.of(dialogCtx).pop(false),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              onPressed: isSaving
                  ? null
                  : () async {
                      if (!(formKey.currentState?.validate() ?? false)) return;
                      setDlg(() => isSaving = true);
                      try {
                        if (isEdit) {
                          await api.updateGroup(
                            groupId: existing.groupId,
                            name: nameCtrl.text.trim(),
                            groupNumber: numCtrl.text.trim(),
                            meetingDay: selectedDay,
                            meetingLocation: locCtrl.text.trim(),
                            leaderClientId: clearLeader ? null : selectedLeaderClientId,
                            clearLeader: clearLeader,
                            status: selectedStatus,
                          );
                          if (dialogCtx.mounted) Navigator.of(dialogCtx).pop(true);
                          onFlash('Updated group ${nameCtrl.text.trim()} successfully.');
                        } else {
                          await api.createGroup(
                            name: nameCtrl.text.trim(),
                            branchId: selectedBranchId,
                            groupNumber: numCtrl.text.trim(),
                            meetingDay: selectedDay,
                            meetingLocation: locCtrl.text.trim(),
                            officerId: selectedOfficerId,
                            status: selectedStatus,
                          );
                          if (dialogCtx.mounted) Navigator.of(dialogCtx).pop(true);
                          onFlash('Created group ${nameCtrl.text.trim()} successfully.');
                        }
                      } catch (e) {
                        setDlg(() => isSaving = false);
                        onFlash(AppErrorDetails.from(e).message, isError: true);
                      }
                    },
              style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
              child: isSaving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Text(isEdit ? 'Save Changes' : 'Create Group'),
            ),
          );
        },
      );
    },
  );
}

Future<bool?> showReassignGroupOfficerDialog({
  required BuildContext context,
  required WidgetRef ref,
  required GroupDirectoryItemModel group,
  required List<DirectoryOfficerOptionModel> availableOfficers,
  required GdFlashCallback onFlash,
}) {
  final candidates = availableOfficers
      .where((o) => o.branchId == group.branchId && o.officerId != group.officerId)
      .toList();
  String? targetOfficerId = candidates.isNotEmpty ? candidates.first.officerId : null;
  final reasonCtrl = TextEditingController();
  final formKey = GlobalKey<FormState>();
  bool isSaving = false;

  return showIcareAdaptiveSheet<bool>(
    context: context,
    fitContent: true,
    desktopConstraints: const BoxConstraints(maxWidth: 480, maxHeight: 560),
    builder: (dialogCtx, isDialog) {
      return StatefulBuilder(
        builder: (ctx, setDlg) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return IcareSheetContainer(
            isDialog: isDialog,
            title: isDialog ? 'Reassign Group Credit Officer' : 'Reassign Officer',
            metaLabel: '${group.name} · ${group.memberCount} members',
            icon: Icons.swap_horiz_rounded,
            onClose: isSaving ? () {} : () => Navigator.of(dialogCtx).pop(false),
            showCloseButton: !isSaving,
            body: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isDialog) ...[
                    buildUmInfoCard(
                      ctx,
                      'Reassigning "${group.name}" moves the group, its ${group.memberCount} members, and all open loans in the group to the new Credit Officer.',
                    ),
                    const SizedBox(height: 12),
                  ],
                  Text(
                    'Current Officer: ${group.officerName}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (candidates.isEmpty)
                    Text(
                      'No other active Credit Officers are stationed in ${group.branchName}.',
                      style: TextStyle(color: tokens.dangerText, fontSize: 13),
                    )
                  else
                    DropdownButtonFormField<String>(
                      key: ValueKey('reassign_$targetOfficerId'),
                      initialValue: targetOfficerId,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(ctx, label: 'Destination Credit Officer *'),
                      items: candidates
                          .map((o) => DropdownMenuItem(
                                value: o.officerId,
                                child: Text('${o.displayLabel} (${o.username})'),
                              ))
                          .toList(),
                      onChanged: (v) => setDlg(() => targetOfficerId = v),
                    ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: reasonCtrl,
                    maxLines: 2,
                    decoration: umInputDecoration(
                      ctx,
                      label: 'Reassignment Reason *',
                      hint: isDialog ? 'e.g. Portfolio rebalancing or officer handover' : 'Reason for handover',
                    ),
                    validator: (v) => (v == null || v.trim().length < 3)
                        ? 'Provide at least 3 characters'
                        : null,
                  ),
                ],
              ),
            ),
            secondaryAction: OutlinedButton(
              onPressed: isSaving ? null : () => Navigator.of(dialogCtx).pop(false),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              onPressed: isSaving || targetOfficerId == null
                  ? null
                  : () async {
                      if (!(formKey.currentState?.validate() ?? false)) return;
                      setDlg(() => isSaving = true);
                      try {
                        final api = ref.read(groupsDirectoryApiServiceProvider);
                        final res = await api.reassignGroupOfficer(
                          groupId: group.groupId,
                          toOfficerId: targetOfficerId!,
                          reason: reasonCtrl.text.trim(),
                        );
                        if (dialogCtx.mounted) Navigator.of(dialogCtx).pop(true);
                        onFlash(
                          'Reassigned ${group.name} to ${res['to_officer_name'] ?? 'new officer'} '
                          '(${res['members_updated'] ?? 0} members, ${res['loans_updated'] ?? 0} open loans updated).',
                        );
                      } catch (e) {
                        setDlg(() => isSaving = false);
                        onFlash(AppErrorDetails.from(e).message, isError: true);
                      }
                    },
              style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
              child: isSaving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Confirm Reassignment'),
            ),
          );
        },
      );
    },
  );
}

Future<bool?> showMoveMemberGroupDialog({
  required BuildContext context,
  required WidgetRef ref,
  required MemberDirectoryItemModel member,
  required List<MemberGroupFilterOptionModel> availableGroups,
  required GdFlashCallback onFlash,
}) {
  final eligible = availableGroups.where((g) {
    if (g.branchId != member.branchId || g.groupId == member.groupId) return false;
    if (member.officerId != null && member.officerId!.isNotEmpty) {
      return g.officerId == member.officerId;
    }
    return g.officerId != null && g.officerId!.isNotEmpty;
  }).toList();

  String? targetGroupId = eligible.isNotEmpty ? eligible.first.groupId : null;
  final reasonCtrl = TextEditingController();
  final formKey = GlobalKey<FormState>();
  bool isSaving = false;

  return showIcareAdaptiveSheet<bool>(
    context: context,
    fitContent: true,
    desktopConstraints: const BoxConstraints(maxWidth: 480, maxHeight: 580),
    builder: (dialogCtx, isDialog) {
      return StatefulBuilder(
        builder: (ctx, setDlg) {
          final tokens = IcareSurfaceTokens.of(ctx);
          return IcareSheetContainer(
            isDialog: isDialog,
            title: isDialog ? 'Move Member to Another Group' : 'Move Member',
            metaLabel: '${member.name} · ${member.groupName}',
            icon: Icons.drive_file_move_outlined,
            onClose: isSaving ? () {} : () => Navigator.of(dialogCtx).pop(false),
            showCloseButton: !isSaving,
            body: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isDialog) ...[
                    buildUmInfoCard(
                      ctx,
                      'Moving ${member.name} (${member.clientCode}) preserves their existing client code, loan schedule, and savings history.',
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (member.isGroupLeader) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: tokens.warningBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: tokens.warningBorder),
                      ),
                      child: Text(
                        isDialog
                            ? 'This member is currently the assigned leader of ${member.groupName}. Moving them will clear leadership on the source group so a replacement leader can be selected.'
                            : 'Clears source group leadership.',
                        style: TextStyle(fontSize: 12, color: tokens.warningText),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Text(
                    'Current: ${member.groupName} · ${member.officerName}',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (eligible.isEmpty)
                    Text(
                      'No eligible destination groups under ${member.officerName}.',
                      style: TextStyle(color: tokens.dangerText, fontSize: 13),
                    )
                  else
                    DropdownButtonFormField<String>(
                      key: ValueKey('move_$targetGroupId'),
                      initialValue: targetGroupId,
                      isExpanded: true,
                      dropdownColor: tokens.surfaceElevated,
                      decoration: umInputDecoration(
                        ctx,
                        label: isDialog ? 'Destination Group (Same Credit Officer) *' : 'Destination Group *',
                      ),
                      items: eligible
                          .map((g) => DropdownMenuItem(
                                value: g.groupId,
                                child: Text(
                                  '${g.name}${g.groupNumber.isNotEmpty ? ' (#${g.groupNumber})' : ''} • ${g.memberCount} members',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ))
                          .toList(),
                      onChanged: (v) => setDlg(() => targetGroupId = v),
                    ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: reasonCtrl,
                    maxLines: 2,
                    decoration: umInputDecoration(
                      ctx,
                      label: 'Movement Reason *',
                      hint: isDialog ? 'e.g. Member switched meeting day group' : 'Reason for move',
                    ),
                    validator: (v) => (v == null || v.trim().length < 3)
                        ? 'Provide at least 3 characters'
                        : null,
                  ),
                ],
              ),
            ),
            secondaryAction: OutlinedButton(
              onPressed: isSaving ? null : () => Navigator.of(dialogCtx).pop(false),
              style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
              child: const Text('Cancel'),
            ),
            primaryAction: ElevatedButton(
              onPressed: isSaving || targetGroupId == null
                  ? null
                  : () async {
                      if (!(formKey.currentState?.validate() ?? false)) return;
                      setDlg(() => isSaving = true);
                      try {
                        final api = ref.read(groupsDirectoryApiServiceProvider);
                        final res = await api.moveMemberGroup(
                          clientId: member.clientId,
                          targetGroupId: targetGroupId!,
                          reason: reasonCtrl.text.trim(),
                        );
                        if (dialogCtx.mounted) Navigator.of(dialogCtx).pop(true);
                        final extra = res['source_leader_cleared'] == true
                            ? ' Source group leader was cleared.'
                            : '';
                        onFlash(
                          'Moved ${member.name} to ${res['to_group_name'] ?? 'destination group'}.$extra',
                        );
                      } catch (e) {
                        setDlg(() => isSaving = false);
                        onFlash(AppErrorDetails.from(e).message, isError: true);
                      }
                    },
              style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
              child: isSaving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Text('Move Member'),
            ),
          );
        },
      );
    },
  );
}

Future<void> showGroupRosterDialog({
  required BuildContext context,
  required WidgetRef ref,
  required GroupDirectoryItemModel group,
}) {
  final api = ref.read(groupsDirectoryApiServiceProvider);
  final displayTitle =
      '${group.name}${group.groupNumber.isNotEmpty ? ' (#${group.groupNumber})' : ''}';
  return showIcareAdaptiveSheet<void>(
    context: context,
    enablePeekSnap: false,
    mobileHeightFactor: 0.88,
    desktopConstraints: const BoxConstraints(maxWidth: 720, maxHeight: 620),
    builder: (dialogCtx, isDialog) {
      final tokens = IcareSurfaceTokens.of(dialogCtx);
      final rosterHeight = isDialog
          ? 440.0
          : (MediaQuery.sizeOf(dialogCtx).height * 0.62).clamp(280.0, 560.0);
      return IcareSheetContainer(
        isDialog: isDialog,
        title: displayTitle,
        metaLabel: '${group.branchName} · ${group.officerName}',
        icon: Icons.groups_outlined,
        scrollableBody: false,
        onClose: () => Navigator.of(dialogCtx).pop(),
        body: SizedBox(
          height: rosterHeight,
          child: FutureBuilder<GroupMembersDetailResponseModel>(
            future: api.getGroupMembers(group.groupId),
            builder: (ctx, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const IcareSkeletonLoader(height: 220);
              }
              if (snap.hasError) {
                return buildUmErrorCard(ctx, snap.error);
              }
              final data = snap.data!;
              final g = data.group;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: EdgeInsets.all(isDialog ? 12 : 10),
                    decoration: BoxDecoration(
                      color: tokens.surfaceSubtle,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Wrap(
                      spacing: isDialog ? 18 : 12,
                      runSpacing: 6,
                      children: [
                        _RosterMetaChip(label: 'Branch', value: g.branchName),
                        _RosterMetaChip(label: 'Officer', value: g.officerName),
                        _RosterMetaChip(
                          label: 'Meeting',
                          value: g.meetingLocation.isNotEmpty
                              ? '${g.meetingDay} · ${g.meetingLocation}'
                              : g.meetingDay,
                        ),
                        _RosterMetaChip(
                          label: 'Leader',
                          value: g.leaderName.isNotEmpty
                              ? '${g.leaderName} (${g.leaderPhone ?? 'Not on file'})'
                              : 'Not assigned',
                        ),
                        _RosterMetaChip(
                          label: 'Group Savings',
                          value: CurrencyFormatter.formatNaira(g.groupSavingsBalance),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: data.members.isEmpty
                        ? Center(
                            child: Text(
                              isDialog
                                  ? 'This group currently has no registered members.'
                                  : 'No registered members',
                              style: TextStyle(color: tokens.textMuted),
                            ),
                          )
                        : ListView.separated(
                            itemCount: data.members.length,
                            separatorBuilder: (_, __) => Divider(height: 1, color: tokens.borderSubtle),
                            itemBuilder: (_, idx) {
                              final m = data.members[idx];
                              return ListTile(
                                dense: true,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                title: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${m.name} (${m.clientCode})',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: tokens.textPrimary,
                                        ),
                                      ),
                                    ),
                                    if (m.isGroupLeader) ...[
                                      const SizedBox(width: 6),
                                      const IcareStatusBadge(
                                        label: 'Leader',
                                        variant: IcareBadgeVariant.info,
                                      ),
                                    ],
                                    const SizedBox(width: 6),
                                    IcareStatusBadge.fromStatus(m.displayStatus),
                                  ],
                                ),
                                subtitle: Text(
                                  isDialog
                                      ? 'Phone: ${m.phone ?? 'Not on file'} • Outstanding: ${CurrencyFormatter.formatNaira(m.outstandingBalance)} • Savings: ${CurrencyFormatter.formatNaira(m.savingsBalance)}'
                                      : 'Loan: ${CurrencyFormatter.formatNaira(m.outstandingBalance)} · Savings: ${CurrencyFormatter.formatNaira(m.savingsBalance)}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: tokens.textSecondary),
                                ),
                                trailing: m.clientCode.isNotEmpty
                                    ? IconButton(
                                        tooltip: 'Inspect Dossier',
                                        icon: const Icon(Icons.visibility_outlined, size: 18),
                                        onPressed: () => showMemberDossierDialog(
                                          context: context,
                                          ref: ref,
                                          clientCode: m.clientCode,
                                          memberName: m.name,
                                        ),
                                      )
                                    : null,
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          ),
        ),
        secondaryAction: OutlinedButton(
          onPressed: () => Navigator.of(dialogCtx).pop(),
          style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
          child: const Text('Close'),
        ),
      );
    },
  );
}

Future<void> showMemberDossierDialog({
  required BuildContext context,
  required WidgetRef ref,
  required String clientCode,
  required String memberName,
}) {
  final api = ref.read(groupsDirectoryApiServiceProvider);
  return showIcareAdaptiveSheet<void>(
    context: context,
    enablePeekSnap: false,
    mobileHeightFactor: 0.88,
    desktopConstraints: const BoxConstraints(maxWidth: 680, maxHeight: 600),
    builder: (dialogCtx, isDialog) {
      final tokens = IcareSurfaceTokens.of(dialogCtx);
      return IcareSheetContainer(
        isDialog: isDialog,
        title: isDialog ? '$memberName ($clientCode)' : memberName,
        metaLabel: isDialog ? null : clientCode,
        icon: Icons.badge_outlined,
        scrollableBody: true,
        onClose: () => Navigator.of(dialogCtx).pop(),
        body: FutureBuilder<Map<String, dynamic>>(
          future: api.getClientDossier(clientCode),
          builder: (ctx, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const IcareSkeletonLoader(height: 200);
            }
            if (snap.hasError) {
              return buildUmErrorCard(ctx, snap.error);
            }
            final data = snap.data ?? const {};
            final info = data['customer_info'] is Map
                ? Map<String, dynamic>.from(data['customer_info'] as Map)
                : const <String, dynamic>{};
            final banner = data['executive_banner'] is Map
                ? Map<String, dynamic>.from(data['executive_banner'] as Map)
                : const <String, dynamic>{};
            final guarantor = data['guarantor_info'] is Map
                ? Map<String, dynamic>.from(data['guarantor_info'] as Map)
                : const <String, dynamic>{};
            final lifecycle = data['lifecycle_status'] is Map
                ? Map<String, dynamic>.from(data['lifecycle_status'] as Map)
                : const <String, dynamic>{};
            final loans = data['loan_history'] as List? ?? const [];
            final savings = data['savings_ledger'] as List? ?? const [];

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: isDialog ? 12 : 8,
                  runSpacing: isDialog ? 12 : 8,
                  children: [
                    _DossierMetricPill(
                      label: 'Remaining Balance',
                      value: CurrencyFormatter.formatNaira(
                        ((banner['outstanding_balance'] ?? banner['remaining_balance']) as num?)?.toDouble() ?? 0.0,
                      ),
                    ),
                    _DossierMetricPill(
                      label: 'Active Credit',
                      value: CurrencyFormatter.formatNaira(
                        ((banner['total_active_credit'] ?? banner['active_credit']) as num?)?.toDouble() ?? 0.0,
                      ),
                    ),
                    _DossierMetricPill(
                      label: 'Savings Balance',
                      value: CurrencyFormatter.formatNaira(
                        (banner['savings_balance'] as num?)?.toDouble() ?? 0.0,
                      ),
                    ),
                    _DossierMetricPill(
                      label: 'Status',
                      value: lifecycle['current_status']?.toString() ??
                          info['status']?.toString() ??
                          'Registered',
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _DossierSectionCard(
                  title: 'Member Profile',
                  rows: [
                    ('Phone', info['phone']?.toString().trim().isNotEmpty == true ? info['phone'].toString() : 'Not on file'),
                    ('Address', info['address']?.toString().trim().isNotEmpty == true ? info['address'].toString() : 'Not on file'),
                    ('Occupation', info['occupation']?.toString().trim().isNotEmpty == true ? info['occupation'].toString() : 'Not on file'),
                    ('Business Type', info['business_type']?.toString().trim().isNotEmpty == true ? info['business_type'].toString() : 'Not on file'),
                    ('Group', info['group_name']?.toString().trim().isNotEmpty == true ? info['group_name'].toString() : 'Ungrouped / Individual'),
                  ],
                ),
                const SizedBox(height: 12),
                _DossierSectionCard(
                  title: 'Guarantor Information',
                  rows: [
                    ('Name', guarantor['name']?.toString().trim().isNotEmpty == true ? guarantor['name'].toString() : 'Not on file'),
                    ('Phone', guarantor['phone']?.toString().trim().isNotEmpty == true ? guarantor['phone'].toString() : 'Not on file'),
                    ('Relationship', guarantor['relationship']?.toString().trim().isNotEmpty == true ? guarantor['relationship'].toString() : 'Not specified'),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  'Recorded Loans: ${loans.length} • Savings Ledger Entries: ${savings.length}',
                  style: TextStyle(fontSize: 12, color: tokens.textMuted),
                ),
              ],
            );
          },
        ),
        secondaryAction: OutlinedButton(
          onPressed: () => Navigator.of(dialogCtx).pop(),
          style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
          child: const Text('Close'),
        ),
      );
    },
  );
}

Future<String?> showRejectProfileRequestDialog(BuildContext context, String clientName) {
  final reasonCtrl = TextEditingController();
  final formKey = GlobalKey<FormState>();
  return showIcareAdaptiveSheet<String>(
    context: context,
    fitContent: true,
    desktopConstraints: const BoxConstraints(maxWidth: 460, maxHeight: 420),
    builder: (dialogCtx, isDialog) {
      final tokens = IcareSurfaceTokens.of(dialogCtx);
      return IcareSheetContainer(
        isDialog: isDialog,
        title: isDialog ? 'Reject Profile Update ($clientName)' : 'Reject Profile Update',
        metaLabel: isDialog ? null : clientName,
        icon: Icons.cancel_outlined,
        iconColor: tokens.dangerDot,
        iconBg: tokens.dangerBg,
        onClose: () => Navigator.of(dialogCtx).pop(),
        body: Form(
          key: formKey,
          child: TextFormField(
            controller: reasonCtrl,
            maxLines: 3,
            decoration: umInputDecoration(
              dialogCtx,
              label: 'Rejection Justification *',
              hint: isDialog
                  ? 'Provide reason for rejecting proposed profile edit'
                  : 'Reason for rejection',
            ),
            validator: (v) =>
                (v == null || v.trim().length < 2) ? 'Justification is required' : null,
          ),
        ),
        secondaryAction: OutlinedButton(
          onPressed: () => Navigator.of(dialogCtx).pop(),
          style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
          child: const Text('Cancel'),
        ),
        primaryAction: ElevatedButton(
          style: IcareSheetContainer.primaryButtonStyle(
            tokens,
            backgroundColor: tokens.dangerDot,
            isDialog: isDialog,
          ),
          onPressed: () {
            if (!(formKey.currentState?.validate() ?? false)) return;
            Navigator.of(dialogCtx).pop(reasonCtrl.text.trim());
          },
          child: const Text('Reject Request'),
        ),
      );
    },
  );
}

class _RosterMetaChip extends StatelessWidget {
  final String label;
  final String value;

  const _RosterMetaChip({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return RichText(
      text: TextSpan(
        style: TextStyle(fontSize: 12, color: tokens.textSecondary),
        children: [
          TextSpan(
            text: '$label: ',
            style: TextStyle(fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          TextSpan(text: value),
        ],
      ),
    );
  }
}

class _DossierMetricPill extends StatelessWidget {
  final String label;
  final String value;

  const _DossierMetricPill({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 11, color: tokens.textMuted)),
          const SizedBox(height: 2),
          Text(
            value,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _DossierSectionCard extends StatelessWidget {
  final String title;
  final List<(String, String)> rows;

  const _DossierSectionCard({required this.title, required this.rows});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: tokens.textPrimary),
          ),
          const SizedBox(height: 8),
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 120,
                    child: Text(row.$1, style: TextStyle(fontSize: 12, color: tokens.textMuted)),
                  ),
                  Expanded(
                    child: Text(
                      row.$2,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

Future<bool?> showPortfolioTransferDialog({
  required BuildContext context,
  required WidgetRef ref,
  required bool canSelectBranch,
  required List<DirectoryBranchOptionModel> availableBranches,
  required List<DirectoryOfficerOptionModel> availableOfficers,
  required String? defaultBranchId,
  required GdFlashCallback onFlash,
}) {
  return showIcareAdaptiveSheet<bool>(
    context: context,
    barrierDismissible: false,
    enablePeekSnap: false,
    mobileHeightFactor: 0.90,
    desktopConstraints: const BoxConstraints(maxWidth: 560, maxHeight: 700),
    builder: (_, isDialog) => _PortfolioTransferDialog(
      ref: ref,
      isDialog: isDialog,
      canSelectBranch: canSelectBranch,
      availableBranches: availableBranches,
      availableOfficers: availableOfficers,
      defaultBranchId: defaultBranchId,
      onFlash: onFlash,
    ),
  );
}

class _PortfolioTransferDialog extends StatefulWidget {
  final WidgetRef ref;
  final bool isDialog;
  final bool canSelectBranch;
  final List<DirectoryBranchOptionModel> availableBranches;
  final List<DirectoryOfficerOptionModel> availableOfficers;
  final String? defaultBranchId;
  final GdFlashCallback onFlash;

  const _PortfolioTransferDialog({
    required this.ref,
    required this.isDialog,
    required this.canSelectBranch,
    required this.availableBranches,
    required this.availableOfficers,
    required this.defaultBranchId,
    required this.onFlash,
  });

  @override
  State<_PortfolioTransferDialog> createState() =>
      _PortfolioTransferDialogState();
}

class _PortfolioTransferDialogState extends State<_PortfolioTransferDialog> {
  final _reasonCtrl = TextEditingController();
  String _mode = 'transfer';
  String? _branchId;
  String? _fromOfficerId;
  String? _toOfficerId;
  bool _includeUngrouped = true;
  bool _previewing = false;
  bool _executing = false;
  String? _error;
  PortfolioTransferPreviewModel? _preview;

  @override
  void initState() {
    super.initState();
    _branchId = (widget.defaultBranchId != null &&
            widget.defaultBranchId!.isNotEmpty)
        ? widget.defaultBranchId
        : (widget.availableBranches.isNotEmpty
            ? widget.availableBranches.first.branchId
            : null);
    _syncOfficerDefaults();
  }

  @override
  void dispose() {
    _reasonCtrl.dispose();
    super.dispose();
  }

  List<DirectoryOfficerOptionModel> get _branchOfficers {
    if (_branchId == null || _branchId!.isEmpty) {
      return widget.availableOfficers;
    }
    return widget.availableOfficers
        .where((o) => o.branchId == _branchId)
        .toList();
  }

  void _syncOfficerDefaults() {
    final officers = _branchOfficers;
    if (!officers.any((o) => o.officerId == _fromOfficerId)) {
      _fromOfficerId = officers.isNotEmpty ? officers.first.officerId : null;
    }
    if (!officers.any((o) =>
        o.officerId == _toOfficerId && o.officerId != _fromOfficerId)) {
      final other = officers.where((o) => o.officerId != _fromOfficerId).toList();
      _toOfficerId = other.isNotEmpty ? other.first.officerId : null;
    }
    _preview = null;
  }

  Future<void> _runPreview() async {
    if (_fromOfficerId == null ||
        _toOfficerId == null ||
        _fromOfficerId == _toOfficerId) {
      setState(() =>
          _error = 'Select two distinct active Credit Officers in the branch.');
      return;
    }
    setState(() {
      _previewing = true;
      _error = null;
    });
    try {
      final res = await widget.ref
          .read(groupsDirectoryApiServiceProvider)
          .previewPortfolioTransfer(
            mode: _mode,
            branchId: _branchId,
            fromOfficerId: _fromOfficerId!,
            toOfficerId: _toOfficerId!,
            includeUngrouped: _includeUngrouped,
          );
      if (!mounted) return;
      setState(() {
        _preview = res;
        _previewing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _previewing = false;
        _error = AppErrorDetails.from(e).message;
      });
    }
  }

  Future<void> _execute() async {
    if (_fromOfficerId == null ||
        _toOfficerId == null ||
        _fromOfficerId == _toOfficerId) {
      setState(() =>
          _error = 'Select two distinct active Credit Officers in the branch.');
      return;
    }
    final cleanReason = _reasonCtrl.text.trim();
    if (cleanReason.length < 3) {
      setState(() => _error =
          'Provide a clear handover reason (minimum 3 characters).');
      return;
    }

    setState(() {
      _executing = true;
      _error = null;
    });
    try {
      final res = await widget.ref
          .read(groupsDirectoryApiServiceProvider)
          .executePortfolioTransfer(
            mode: _mode,
            branchId: _branchId,
            fromOfficerId: _fromOfficerId!,
            toOfficerId: _toOfficerId!,
            includeUngrouped: _includeUngrouped,
            reason: cleanReason,
          );
      if (!mounted) return;
      widget.onFlash(res.message, isError: false);
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _executing = false;
        _error = AppErrorDetails.from(e).message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final isDialog = widget.isDialog;
    final officers = _branchOfficers;
    final destOfficers =
        officers.where((o) => o.officerId != _fromOfficerId).toList();
    final busy = _previewing || _executing;

    return IcareSheetContainer(
      isDialog: isDialog,
      title: isDialog ? 'Transfer or Swap Officer Portfolio' : 'Transfer / Swap Portfolio',
      icon: Icons.swap_horiz_rounded,
      onClose: busy ? () {} : () => Navigator.of(context).pop(false),
      showCloseButton: !busy,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isDialog) ...[
            buildUmInfoCard(
              context,
              _mode == 'swap'
                  ? 'Swap atomically exchanges all active groups, members, and open loans between the two Credit Officers without collisions.'
                  : 'Transfer moves all active groups, members, and open loans from the outgoing officer to the receiving officer.',
            ),
            const SizedBox(height: 12),
          ],
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ChoiceChip(
                label: const Text('Transfer (CO1 -> CO2)'),
                selected: _mode == 'transfer',
                onSelected: busy
                    ? null
                    : (sel) {
                        if (sel) {
                          setState(() {
                            _mode = 'transfer';
                            _preview = null;
                          });
                        }
                      },
              ),
              ChoiceChip(
                label: const Text('Swap (CO1 <-> CO2)'),
                selected: _mode == 'swap',
                onSelected: busy
                    ? null
                    : (sel) {
                        if (sel) {
                          setState(() {
                            _mode = 'swap';
                            _preview = null;
                          });
                        }
                      },
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (widget.canSelectBranch && widget.availableBranches.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: DropdownButtonFormField<String>(
                key: ValueKey('pf_br_$_branchId'),
                initialValue: widget.availableBranches.any((b) => b.branchId == _branchId)
                    ? _branchId
                    : widget.availableBranches.first.branchId,
                isExpanded: true,
                dropdownColor: tokens.surfaceElevated,
                decoration:
                    umInputDecoration(context, label: 'Operational Branch'),
                items: widget.availableBranches
                    .map((b) => DropdownMenuItem(
                        value: b.branchId, child: Text(b.name)))
                    .toList(),
                onChanged: busy
                    ? null
                    : (val) => setState(() {
                          _branchId = val;
                          _syncOfficerDefaults();
                        }),
              ),
            ),
          if (officers.length < 2)
            buildUmInfoCard(
              context,
              isDialog
                  ? 'At least two active Credit Officers must be stationed in the selected branch to transfer or swap portfolios.'
                  : 'Need at least two active officers in this branch.',
            )
          else ...[
            DropdownButtonFormField<String>(
              key: ValueKey('pf_from_$_fromOfficerId'),
              initialValue: officers.any((o) => o.officerId == _fromOfficerId)
                  ? _fromOfficerId
                  : officers.first.officerId,
              isExpanded: true,
              dropdownColor: tokens.surfaceElevated,
              decoration: umInputDecoration(
                context,
                label: _mode == 'swap' ? 'First Credit Officer' : 'From Credit Officer',
              ),
              items: officers
                  .map((o) => DropdownMenuItem(
                        value: o.officerId,
                        child: Text('${o.displayLabel} (${o.username})'),
                      ))
                  .toList(),
              onChanged: busy
                  ? null
                  : (val) => setState(() {
                        _fromOfficerId = val;
                        _syncOfficerDefaults();
                      }),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              key: ValueKey('pf_to_$_toOfficerId'),
              initialValue: destOfficers.any((o) => o.officerId == _toOfficerId)
                  ? _toOfficerId
                  : (destOfficers.isNotEmpty
                      ? destOfficers.first.officerId
                      : null),
              isExpanded: true,
              dropdownColor: tokens.surfaceElevated,
              decoration: umInputDecoration(
                context,
                label: _mode == 'swap' ? 'Second Credit Officer' : 'To Receiving Credit Officer',
              ),
              items: destOfficers
                  .map((o) => DropdownMenuItem(
                        value: o.officerId,
                        child: Text('${o.displayLabel} (${o.username})'),
                      ))
                  .toList(),
              onChanged: busy
                  ? null
                  : (val) => setState(() {
                        _toOfficerId = val;
                        _preview = null;
                      }),
            ),
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: _includeUngrouped,
              onChanged: busy
                  ? null
                  : (v) => setState(() {
                        _includeUngrouped = v;
                        _preview = null;
                      }),
              title: const Text(
                'Include ungrouped individual members',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: busy ? null : _runPreview,
                icon: const Icon(Icons.preview_outlined, size: 16),
                label: Text(_previewing ? 'Calculating...' : 'Preview Impact'),
              ),
            ),
            if (_preview != null) ...[
              const SizedBox(height: 12),
              _PortfolioImpactSummaryBox(preview: _preview!),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _reasonCtrl,
              enabled: !busy,
              maxLines: 2,
              decoration: umInputDecoration(
                context,
                label: 'Handover / Transfer Reason *',
                hint: isDialog
                    ? 'e.g. Territory rebalancing or officer leave coverage'
                    : 'Reason for handover',
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: tokens.dangerBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: tokens.dangerBorder),
              ),
              child: Text(
                _error!,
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
        onPressed: busy ? null : () => Navigator.of(context).pop(false),
        style: IcareSheetContainer.secondaryButtonStyle(tokens, isDialog: isDialog),
        child: const Text('Cancel'),
      ),
      primaryAction: officers.length >= 2
          ? ElevatedButton(
              onPressed: busy ? null : _execute,
              style: IcareSheetContainer.primaryButtonStyle(tokens, isDialog: isDialog),
              child: Text(
                _executing
                    ? 'Processing...'
                    : (_mode == 'swap'
                        ? (isDialog ? 'Confirm Portfolio Swap' : 'Confirm Swap')
                        : (isDialog ? 'Confirm Portfolio Transfer' : 'Confirm Transfer')),
              ),
            )
          : null,
    );
  }
}

class _PortfolioImpactSummaryBox extends StatelessWidget {
  final PortfolioTransferPreviewModel preview;

  const _PortfolioImpactSummaryBox({required this.preview});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceSubtle,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Impact Preview · ${preview.branchName.isNotEmpty ? preview.branchName : 'Branch'}',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          _OfficerSummaryLine(officer: preview.fromOfficer, roleTag: 'First / Source'),
          if (preview.mode == 'swap') ...[
            const SizedBox(height: 6),
            _OfficerSummaryLine(officer: preview.toOfficer, roleTag: 'Second / Counterparty'),
          ],
        ],
      ),
    );
  }
}

class _OfficerSummaryLine extends StatelessWidget {
  final PortfolioOfficerSummaryModel officer;
  final String roleTag;

  const _OfficerSummaryLine({required this.officer, required this.roleTag});

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${officer.fullName} (@${officer.username}) · $roleTag',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: tokens.textPrimary,
          ),
        ),
        Text(
          '${officer.groupsCount} groups · ${officer.affectedClientsCount} members (${officer.ungroupedClientsCount} ungrouped) · ${officer.openLoansCount} open loans',
          style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
        ),
      ],
    );
  }
}
