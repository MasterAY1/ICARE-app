import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/errors/app_error_formatter.dart';
import 'package:frontend_flutter/core/theme/icare_motion.dart';
import '../../../../core/theme/icare_theme_tokens.dart';
import '../../../../core/widgets/icare_status_badge.dart';
import '../../data/hr_api_service.dart';

Future<void> showStaffDossierDialog(
  BuildContext context,
  WidgetRef ref, {
  required String userId,
  VoidCallback? onSaved,
}) async {
  await showIcareDialog<void>(
    context: context,
    builder: (_) => _StaffDossierDialog(
      userId: userId,
      onSaved: onSaved,
    ),
  );
}

class _StaffDossierDialog extends ConsumerStatefulWidget {
  final String userId;
  final VoidCallback? onSaved;

  const _StaffDossierDialog({
    required this.userId,
    this.onSaved,
  });

  @override
  ConsumerState<_StaffDossierDialog> createState() =>
      _StaffDossierDialogState();
}

class _StaffDossierDialogState extends ConsumerState<_StaffDossierDialog> {
  final _empCodeCtrl = TextEditingController();
  final _jobTitleCtrl = TextEditingController();
  final _gradeCtrl = TextEditingController();
  final _hireDateCtrl = TextEditingController();
  final _confirmDateCtrl = TextEditingController();
  final _exitDateCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _guarantorNameCtrl = TextEditingController();
  final _guarantorPhoneCtrl = TextEditingController();
  final _guarantorRelCtrl = TextEditingController();
  final _nokNameCtrl = TextEditingController();
  final _nokPhoneCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  String _employmentType = 'Full-Time';
  String _employmentStatus = 'Active';
  bool _loading = true;
  bool _saving = false;
  String? _error;
  HrStaffDossierResponseModel? _data;

  static const _employmentTypes = ['Full-Time', 'Contract', 'Part-Time', 'Probation'];
  static const _employmentStatuses = ['Active', 'On Leave', 'Suspended', 'Resigned', 'Terminated'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadDossier();
    });
  }

  @override
  void dispose() {
    _empCodeCtrl.dispose();
    _jobTitleCtrl.dispose();
    _gradeCtrl.dispose();
    _hireDateCtrl.dispose();
    _confirmDateCtrl.dispose();
    _exitDateCtrl.dispose();
    _addressCtrl.dispose();
    _guarantorNameCtrl.dispose();
    _guarantorPhoneCtrl.dispose();
    _guarantorRelCtrl.dispose();
    _nokNameCtrl.dispose();
    _nokPhoneCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDossier() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ref.read(hrApiServiceProvider).getStaffDossier(widget.userId);
      if (!mounted) return;
      final d = res.dossier;
      _empCodeCtrl.text = d.employeeCode;
      _jobTitleCtrl.text = d.jobTitle;
      _gradeCtrl.text = d.gradeLevel;
      _hireDateCtrl.text = d.hireDate ?? '';
      _confirmDateCtrl.text = d.confirmationDate ?? '';
      _exitDateCtrl.text = d.exitDate ?? '';
      _addressCtrl.text = d.residentialAddress;
      _guarantorNameCtrl.text = d.guarantorName;
      _guarantorPhoneCtrl.text = d.guarantorPhone;
      _guarantorRelCtrl.text = d.guarantorRelationship;
      _nokNameCtrl.text = d.nextOfKinName;
      _nokPhoneCtrl.text = d.nextOfKinPhone;
      _notesCtrl.text = d.notes;
      _employmentType = _employmentTypes.contains(d.employmentType)
          ? d.employmentType
          : _employmentTypes.first;
      _employmentStatus = _employmentStatuses.contains(d.employmentStatus)
          ? d.employmentStatus
          : _employmentStatuses.first;
      setState(() {
        _data = res;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = AppErrorDetails.from(e).message;
      });
    }
  }

  Future<void> _pickDate(TextEditingController ctrl) async {
    final now = DateTime.now();
    final parsed = DateTime.tryParse(ctrl.text.trim()) ?? now;
    final picked = await showDatePicker(
      context: context,
      initialDate: parsed,
      firstDate: DateTime(1990),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null && mounted) {
      final mm = picked.month.toString().padLeft(2, '0');
      final dd = picked.day.toString().padLeft(2, '0');
      ctrl.text = '${picked.year}-$mm-$dd';
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await ref.read(hrApiServiceProvider).saveStaffDossier(
        widget.userId,
        {
          'employee_code': _empCodeCtrl.text.trim(),
          'job_title': _jobTitleCtrl.text.trim(),
          'grade_level': _gradeCtrl.text.trim(),
          'employment_type': _employmentType,
          'employment_status': _employmentStatus,
          'hire_date': _hireDateCtrl.text.trim().isEmpty ? null : _hireDateCtrl.text.trim(),
          'confirmation_date':
              _confirmDateCtrl.text.trim().isEmpty ? null : _confirmDateCtrl.text.trim(),
          'exit_date': _exitDateCtrl.text.trim().isEmpty ? null : _exitDateCtrl.text.trim(),
          'residential_address': _addressCtrl.text.trim(),
          'guarantor_name': _guarantorNameCtrl.text.trim(),
          'guarantor_phone': _guarantorPhoneCtrl.text.trim(),
          'guarantor_relationship': _guarantorRelCtrl.text.trim(),
          'next_of_kin_name': _nokNameCtrl.text.trim(),
          'next_of_kin_phone': _nokPhoneCtrl.text.trim(),
          'notes': _notesCtrl.text.trim(),
        },
      );
      if (!mounted) return;
      setState(() {
        _data = res;
        _saving = false;
      });
      widget.onSaved?.call();
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('HR dossier saved for ${res.staff.fullName}.')),
      );
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = AppErrorDetails.from(e).message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = IcareSurfaceTokens.of(context);
    final data = _data;
    final canEdit = (data?.canEdit ?? false) && (data?.schemaReady ?? false);

    return AlertDialog(
      backgroundColor: tokens.surfaceElevated,
      title: Row(
        children: [
          Icon(Icons.folder_shared_outlined, color: tokens.brandPrimary, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  data != null
                      ? 'Staff Dossier · ${data.staff.fullName}'
                      : 'Staff HR Dossier',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: tokens.textPrimary,
                  ),
                ),
                if (data != null)
                  Text(
                    '@${data.staff.username} · ${data.staff.role} · ${data.staff.branchName}',
                    style: TextStyle(fontSize: 11.5, color: tokens.textMuted),
                  ),
              ],
            ),
          ),
          if (data != null)
            IcareStatusBadge.fromStatus(data.staff.isActive ? 'ACTIVE' : 'INACTIVE'),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (data != null && !data.schemaReady)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: tokens.warningBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: tokens.warningBorder),
                        ),
                        child: Text(
                          'HR Dossier storage is not initialized on this database yet. Apply the database upgrade to enable dossier editing.',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: tokens.warningText,
                          ),
                        ),
                      ),
                    if (data != null && data.schemaReady && !data.canEdit)
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: tokens.infoBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: tokens.infoBorder),
                        ),
                        child: Text(
                          'Read-only dossier view. Only Human Resources or Administrators may edit employment records.',
                          style: TextStyle(fontSize: 12, color: tokens.infoText),
                        ),
                      ),
                    if (_error != null) ...[
                      Container(
                        margin: const EdgeInsets.only(bottom: 12),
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
                    if (data != null) ...[
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          SizedBox(
                            width: 170,
                            child: TextField(
                              controller: _empCodeCtrl,
                              enabled: canEdit && !_saving,
                              decoration: const InputDecoration(
                                labelText: 'Employee Code',
                                hintText: 'IC-2026-014',
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 210,
                            child: TextField(
                              controller: _jobTitleCtrl,
                              enabled: canEdit && !_saving,
                              decoration: const InputDecoration(
                                labelText: 'Job Title',
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 140,
                            child: TextField(
                              controller: _gradeCtrl,
                              enabled: canEdit && !_saving,
                              decoration: const InputDecoration(
                                labelText: 'Grade / Level',
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          SizedBox(
                            width: 268,
                            child: DropdownButtonFormField<String>(
                              key: ValueKey('emp_type_$_employmentType'),
                              initialValue: _employmentType,
                              decoration: const InputDecoration(labelText: 'Employment Type'),
                              items: _employmentTypes
                                  .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                                  .toList(),
                              onChanged: (canEdit && !_saving)
                                  ? (v) => setState(() => _employmentType = v ?? _employmentType)
                                  : null,
                            ),
                          ),
                          SizedBox(
                            width: 268,
                            child: DropdownButtonFormField<String>(
                              key: ValueKey('emp_status_$_employmentStatus'),
                              initialValue: _employmentStatus,
                              decoration: const InputDecoration(labelText: 'Employment Status'),
                              items: _employmentStatuses
                                  .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                                  .toList(),
                              onChanged: (canEdit && !_saving)
                                  ? (v) => setState(() => _employmentStatus = v ?? _employmentStatus)
                                  : null,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          _DateField(
                            width: 172,
                            label: 'Hire Date',
                            controller: _hireDateCtrl,
                            enabled: canEdit && !_saving,
                            onPick: () => _pickDate(_hireDateCtrl),
                          ),
                          _DateField(
                            width: 172,
                            label: 'Confirmation Date',
                            controller: _confirmDateCtrl,
                            enabled: canEdit && !_saving,
                            onPick: () => _pickDate(_confirmDateCtrl),
                          ),
                          _DateField(
                            width: 172,
                            label: 'Exit Date',
                            controller: _exitDateCtrl,
                            enabled: canEdit && !_saving,
                            onPick: () => _pickDate(_exitDateCtrl),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _addressCtrl,
                        enabled: canEdit && !_saving,
                        decoration: const InputDecoration(
                          labelText: 'Residential Address',
                        ),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          SizedBox(
                            width: 200,
                            child: TextField(
                              controller: _guarantorNameCtrl,
                              enabled: canEdit && !_saving,
                              decoration: const InputDecoration(labelText: 'Guarantor Name'),
                            ),
                          ),
                          SizedBox(
                            width: 168,
                            child: TextField(
                              controller: _guarantorPhoneCtrl,
                              enabled: canEdit && !_saving,
                              decoration: const InputDecoration(labelText: 'Guarantor Phone'),
                            ),
                          ),
                          SizedBox(
                            width: 168,
                            child: TextField(
                              controller: _guarantorRelCtrl,
                              enabled: canEdit && !_saving,
                              decoration: const InputDecoration(labelText: 'Relationship'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        children: [
                          SizedBox(
                            width: 268,
                            child: TextField(
                              controller: _nokNameCtrl,
                              enabled: canEdit && !_saving,
                              decoration: const InputDecoration(labelText: 'Next of Kin Name'),
                            ),
                          ),
                          SizedBox(
                            width: 268,
                            child: TextField(
                              controller: _nokPhoneCtrl,
                              enabled: canEdit && !_saving,
                              decoration: const InputDecoration(labelText: 'Next of Kin Phone'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _notesCtrl,
                        enabled: canEdit && !_saving,
                        maxLines: 2,
                        decoration: const InputDecoration(labelText: 'HR File Notes'),
                      ),
                    ],
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(canEdit ? 'Cancel' : 'Close'),
        ),
        if (canEdit)
          ElevatedButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? 'Saving...' : 'Save Dossier'),
          ),
      ],
    );
  }
}

class _DateField extends StatelessWidget {
  final double width;
  final String label;
  final TextEditingController controller;
  final bool enabled;
  final VoidCallback onPick;

  const _DateField({
    required this.width,
    required this.label,
    required this.controller,
    required this.enabled,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: TextField(
        controller: controller,
        enabled: enabled,
        decoration: InputDecoration(
          labelText: label,
          hintText: 'YYYY-MM-DD',
          suffixIcon: IconButton(
            icon: const Icon(Icons.calendar_today_outlined, size: 16),
            onPressed: enabled ? onPick : null,
          ),
        ),
      ),
    );
  }
}
