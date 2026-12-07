import 'package:flutter_test/flutter_test.dart';
import 'package:frontend_flutter/core/auth/auth_state.dart';
import 'package:frontend_flutter/core/auth/role_utils.dart';
import 'package:frontend_flutter/features/bm/data/models/user_management_models.dart';
import 'package:frontend_flutter/features/hr/data/hr_api_service.dart';

void main() {
  group('IcareRoleUtils Head Office separation', () {
    test('normalizes new Head Office and Area roles cleanly', () {
      expect(IcareRoleUtils.normalizeKey('Auditor'), 'auditor');
      expect(IcareRoleUtils.normalizeKey('Internal Auditor'), 'auditor');
      expect(IcareRoleUtils.normalizeKey('HR'), 'hr');
      expect(IcareRoleUtils.normalizeKey('Human Resources'), 'hr');
      expect(IcareRoleUtils.normalizeKey('Director'), 'director');
      expect(IcareRoleUtils.normalizeKey('Executive Director'), 'director');
      expect(IcareRoleUtils.normalizeKey('Admin'), 'admin');
      expect(IcareRoleUtils.normalizeKey('Procurement Officer'), 'procurement');
      expect(IcareRoleUtils.normalizeKey('Area Manager'), 'am');
      expect(IcareRoleUtils.normalizeKey('Branch Manager'), 'bm');
      expect(IcareRoleUtils.normalizeKey('Account Manager'), 'account_manager');
      expect(IcareRoleUtils.normalizeKey('Credit Officer'), 'co');
    });

    test('identifies Head Office, Area, and operational branch requirements', () {
      expect(IcareRoleUtils.isAuditor('Auditor'), isTrue);
      expect(IcareRoleUtils.isHr('HR'), isTrue);

      for (final role in const [
        'Super Admin',
        'Admin',
        'Director',
        'Auditor',
        'HR',
        'Procurement Officer',
        'Account Manager',
      ]) {
        expect(IcareRoleUtils.isHeadOfficeRole(role), isTrue, reason: role);
        expect(IcareRoleUtils.requiresOperationalBranch(role), isFalse, reason: role);
      }

      expect(IcareRoleUtils.isAreaRole('Area Manager'), isTrue);
      expect(IcareRoleUtils.requiresOperationalBranch('Area Manager'), isFalse);

      for (final role in const [
        'Branch Manager',
        'Credit Officer',
      ]) {
        expect(IcareRoleUtils.isHeadOfficeRole(role), isFalse, reason: role);
        expect(IcareRoleUtils.isAreaRole(role), isFalse, reason: role);
        expect(IcareRoleUtils.requiresOperationalBranch(role), isTrue, reason: role);
      }
    });

    test('maps default Head Office unit codes and corporate display labels', () {
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('Director'), 'HO-EXEC');
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('Admin'), 'HO-ADMIN');
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('Super Admin'), 'HO-ADMIN');
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('Auditor'), 'HO-AUDIT');
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('Procurement Officer'), 'HO-PROC');
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('HR'), 'HO-HR');
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('Account Manager'), 'HO-FIN');
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('Accountant'), 'HO-FIN');
      expect(IcareRoleUtils.defaultHeadOfficeUnitCode('Area Manager'), 'HO-OPS');

      expect(IcareRoleUtils.displayLabel('Auditor'), 'Auditor');
      expect(IcareRoleUtils.displayLabel('HR'), 'Human Resources');
      expect(IcareRoleUtils.displayLabel('Director'), 'Director');
    });
  });

  group('AuthUser JSON parsing for Head Office separation', () {
    test('normalizes sentinel None/null/empty branchId to null and preserves HO metadata', () {
      for (final sentinel in const ['None', 'none', 'null', '', '  ']) {
        final user = AuthUser.fromJson({
          'id': 'u-ho-1',
          'username': 'auditor_1',
          'full_name': 'Chief Internal Auditor',
          'role': 'Auditor',
          'branch': 'Head Office',
          'branch_id': sentinel,
          'org_scope': 'HEAD_OFFICE',
          'head_office_unit_id': '10000000-0000-4000-8000-000000000003',
          'head_office_unit_name': 'Internal Audit',
          'head_office_unit_code': 'HO-AUDIT',
        });
        expect(user.branchId, isNull, reason: 'Failed for sentinel: "$sentinel"');
        expect(user.orgScope, 'HEAD_OFFICE');
        expect(user.headOfficeUnitId, '10000000-0000-4000-8000-000000000003');
        expect(user.headOfficeUnitName, 'Internal Audit');
        expect(user.headOfficeUnitCode, 'HO-AUDIT');
      }
    });

    test('parses Area Manager and Branch Manager scopes accurately', () {
      final am = AuthUser.fromJson({
        'id': 'u-am-1',
        'username': 'AM_Area_1',
        'full_name': 'Mrs. Shobande',
        'role': 'Area Manager',
        'branch': 'Head Office',
        'branch_id': null,
        'org_scope': 'AREA',
        'head_office_unit_id': '10000000-0000-4000-8000-000000000007',
        'head_office_unit_name': 'Regional Supervision',
        'head_office_unit_code': 'HO-OPS',
      });
      expect(am.branchId, isNull);
      expect(am.orgScope, 'AREA');
      expect(am.headOfficeUnitCode, 'HO-OPS');

      final bm = AuthUser.fromJson({
        'id': 'u-bm-1',
        'username': 'bm_ogijo',
        'full_name': 'Ogijo BM',
        'role': 'Branch Manager',
        'branch': 'Ogijo',
        'branch_id': 'b-ogi-1',
        'org_scope': 'BRANCH',
      });
      expect(bm.branchId, 'b-ogi-1');
      expect(bm.orgScope, 'BRANCH');
      expect(bm.headOfficeUnitId, isNull);
    });
  });

  group('User Management models for Head Office units', () {
    test('parses HeadOfficeUnitOptionModel and UserListItemModel location labels', () {
      final hoUser = UserListItemModel.fromJson({
        'id': 'u-dir-1',
        'username': 'director_1',
        'full_name': 'Managing Director',
        'role': 'Director',
        'branch_name': 'Head Office',
        'branch_id': null,
        'org_scope': 'HEAD_OFFICE',
        'head_office_unit_id': '10000000-0000-4000-8000-000000000001',
        'head_office_unit_name': 'Executive Office',
        'head_office_unit_code': 'HO-EXEC',
        'is_active': true,
      });
      expect(hoUser.isHeadOfficeOrArea, isTrue);
      expect(hoUser.displayLocationLabel, 'Head Office \u2022 Executive Office');

      final hoNoUnit = UserListItemModel.fromJson({
        'id': 'u-am-1',
        'username': 'AM_Area_1',
        'full_name': 'Area Mgr',
        'role': 'Area Manager',
        'branch_name': '',
        'branch_id': '',
        'org_scope': 'AREA',
        'is_active': true,
      });
      expect(hoNoUnit.isHeadOfficeOrArea, isTrue);
      expect(hoNoUnit.displayLocationLabel, 'Head Office');

      final branchUser = UserListItemModel.fromJson({
        'id': 'u-co-1',
        'username': 'co_ogi_1',
        'full_name': 'Credit Officer 1',
        'role': 'Credit Officer',
        'branch_name': 'Ogijo',
        'branch_id': 'b-ogi-1',
        'org_scope': 'BRANCH',
        'is_active': true,
      });
      expect(branchUser.isHeadOfficeOrArea, isFalse);
      expect(branchUser.displayLocationLabel, 'Ogijo');
    });

    test('parses UserListResponseModel with available_head_office_units', () {
      final resp = UserListResponseModel.fromJson({
        'users': [
          {
            'id': 'u-hr-1',
            'username': 'hr_lead',
            'full_name': 'HR Lead',
            'role': 'HR',
            'branch_name': 'Head Office',
            'org_scope': 'HEAD_OFFICE',
            'head_office_unit_id': '10000000-0000-4000-8000-000000000005',
            'head_office_unit_name': 'Human Resources',
            'head_office_unit_code': 'HO-HR',
            'is_active': true,
          },
        ],
        'available_branches': [
          {'branch_id': 'b-ogi-1', 'name': 'Ogijo', 'code': 'OGI'},
        ],
        'available_head_office_units': [
          {
            'unit_id': '10000000-0000-4000-8000-000000000005',
            'code': 'HO-HR',
            'name': 'Human Resources',
            'description': 'People & Workforce Administration',
          },
        ],
        'total_count': 1,
      });

      expect(resp.availableHeadOfficeUnits.length, 1);
      final unit = resp.availableHeadOfficeUnits.first;
      expect(unit, isA<HeadOfficeUnitOptionModel>());
      expect(unit.code, 'HO-HR');
      expect(unit.name, 'Human Resources');
      expect(unit.description, 'People & Workforce Administration');
      expect(resp.users.first.displayLocationLabel, 'Head Office \u2022 Human Resources');
    });

    test('parses HR dashboard summary, transfer history, and dossier payloads cleanly', () {
      final dash = HrDashboardSummaryModel.fromJson({
        'schema_ready': true,
        'total_staff': 24,
        'active_staff': 22,
        'inactive_staff': 2,
        'verified_email_count': 10,
        'unverified_email_count': 4,
        'email_2fa_enabled_count': 6,
        'incomplete_dossier_count': 12,
        'failed_logins_24h': 1,
        'by_role': [{'role': 'Credit Officer', 'count': 14}],
        'by_branch': [{'branch': 'Ogijo', 'count': 6}],
        'recent_transfers': [
          {
            'id': 'tr-1',
            'user_id': 'u-co-1',
            'username': 'co_ogi_1',
            'full_name': 'Ada Obi',
            'from_branch_name': 'Ikeja',
            'to_branch_name': 'Ogijo',
            'from_role': 'Credit Officer',
            'to_role': 'Credit Officer',
            'effective_date': '2026-12-01',
            'reason': 'Branch expansion',
            'transferred_by_name': 'HR Lead',
          },
        ],
      });
      expect(dash.totalStaff, 24);
      expect(dash.email2faEnabledCount, 6);
      expect(dash.recentTransfers.single.toBranchName, 'Ogijo');

      final dossier = HrStaffDossierResponseModel.fromJson({
        'schema_ready': true,
        'can_edit': false,
        'staff': {
          'id': 'u-co-1',
          'username': 'co_ogi_1',
          'full_name': 'Ada Obi',
          'role': 'Credit Officer',
          'branch_name': 'Ogijo',
          'is_active': true,
          'email_verified': true,
        },
        'dossier': {
          'user_id': 'u-co-1',
          'employee_code': 'IC-2026-014',
          'employment_type': 'Full-Time',
          'employment_status': 'Active',
        },
      });
      expect(dossier.canEdit, isFalse);
      expect(dossier.dossier.employeeCode, 'IC-2026-014');
    });
  });
}
