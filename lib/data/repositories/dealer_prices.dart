import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/errors/app_failure.dart';
import '../../domain/enums/user_role.dart';
import '../../features/auth/application/session_controller.dart';
import '../supabase/supabase_providers.dart';
import 'catalogue_pages.dart';

/// Identity is part of the provider key. A switch must never display a
/// previous account's rates, even while a request is still in flight.
typedef DealerIdentity = ({String id, UserRole role});

/// Eligibility for the private list. Customer prices are handled separately.
DealerIdentity? approvedDealer(SessionState? session) {
  if (session is! SessionSignedIn) return null;
  final profile = session.profile;
  if (!profile.isApproved || profile.role != UserRole.wholesaler) return null;
  return (id: profile.id, role: profile.role);
}

/// Intentionally separate from CatalogProduct and its offline store.
typedef DealerPrice = ({
  String code,
  String name,
  String? model,
  double price,
  String? primaryImagePath,
});

final dealerPricesProvider = FutureProvider.autoDispose
    .family<List<DealerPrice>, DealerIdentity>((ref, dealer) async {
  final session = ref.watch(sessionControllerProvider);
  if (session.isLoading || approvedDealer(session.asData?.value) != dealer) {
    throw const PermissionFailure();
  }

  final client = ref.watch(supabaseClientProvider);
  var active = true;
  ref.onDispose(() => active = false);
  void checkAccess() {
    if (!active || client.auth.currentUser?.id != dealer.id) {
      throw const PermissionFailure();
    }
    final current = ref.read(sessionControllerProvider);
    if (current.isLoading || approvedDealer(current.asData?.value) != dealer) {
      throw const PermissionFailure();
    }
  }

  // Approval and wholesale access are enforced again by the view.
  // The request supplies no role or user ID.
  final rows = await readCataloguePages(
    client
        .from('dealer_prices_view')
        .select('product_code,name,model_number,price,primary_image_path'),
    checkAccess: checkAccess,
  );
  return [
    for (final row in rows)
      (
        code: row['product_code'] as String,
        name: row['name'] as String,
        model: row['model_number'] as String?,
        price: (row['price'] as num).toDouble(),
        primaryImagePath: row['primary_image_path'] as String?,
      ),
  ];
});
