import 'package:flutter_test/flutter_test.dart';
import 'package:maruti_water/core/router/app_router.dart';
import 'package:maruti_water/core/router/app_routes.dart';
import 'package:maruti_water/domain/enums/account_status.dart';
import 'package:maruti_water/domain/enums/user_role.dart';
import 'package:maruti_water/domain/models/profile.dart';

Profile _profile(UserRole role,
        [AccountStatus status = AccountStatus.approved]) =>
    Profile(
        id: '1',
        role: role,
        status: status,
        fullName: 'Test',
        firmName: 'Test',
        phone: '',
        city: '',
        state: '',
        createdAt: DateTime.utc(2026));

void main() {
  test('pending and blocked profiles never reach private routes', () {
    for (final role in UserRole.values) {
      for (final status
          in AccountStatus.values.where((s) => s != AccountStatus.approved)) {
        final profile = _profile(role, status);
        expect(profile.isApproved, isFalse);
        expect(redirectForProfile(profile, Uri.parse('/owner/claims/abc')),
            '/${status.name}');
      }
    }
  });
  test('owner details and password screens have role checks', () {
    for (final path in ['/owner/claims/abc', '/owner/complaints/abc', AppRoutes.ownerReminders]) {
      expect(redirectForProfile(_profile(UserRole.retailer), Uri.parse(path)),
          AppRoutes.retailerCatalogue);
      expect(redirectForProfile(_profile(UserRole.owner), Uri.parse(path)),
          isNull);
      expect(AppRoutes.isGuestPath(path), isFalse);
    }
    expect(AppRoutes.isGuestPath(AppRoutes.retailerPassword), isFalse);
    expect(AppRoutes.isGuestPath(AppRoutes.wholesalerPassword), isFalse);
  });
  test('codes with slashes retain a single segment in the correct price view',
      () {
    const code = 'RO/A-20';
    final path = AppRoutes.wholesalerProduct(code);
    expect(Uri.parse(path).pathSegments.last, code);
    final login = Uri(
        path: AppRoutes.login,
        queryParameters: {'from': '$path?autoEnquire=true'});
    expect(redirectForProfile(_profile(UserRole.retailer), login),
        '${AppRoutes.retailerProduct(code)}?autoEnquire=true');
    for (final dest in [
      '//host/complaints',
      'https://example.invalid/wholesaler/product/X',
      '/owner/claims/abc',
      '/login?from=/login'
    ]) {
      expect(
          redirectForProfile(_profile(UserRole.retailer),
              Uri(path: AppRoutes.login, queryParameters: {'from': dest})),
          AppRoutes.retailerCatalogue);
    }
  });
}
