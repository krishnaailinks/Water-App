import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:maruti_water/core/errors/app_failure.dart';
import 'package:maruti_water/core/errors/result.dart';
import 'package:maruti_water/data/cache/hive_catalogue_cache.dart';
import 'package:maruti_water/data/repositories/supabase_auth_repository.dart';
import 'package:maruti_water/data/repositories/supabase_catalog_repository.dart';
import 'package:maruti_water/domain/enums/account_status.dart';
import 'package:maruti_water/domain/enums/product_category.dart';
import 'package:maruti_water/domain/enums/user_role.dart';
import 'package:maruti_water/domain/models/catalog_product.dart';
import 'package:maruti_water/domain/models/catalogue_snapshot.dart';
import 'package:maruti_water/domain/models/profile.dart';
import 'package:maruti_water/domain/repositories/auth_repository.dart';
import 'package:maruti_water/domain/repositories/catalog_repository.dart';
import 'package:maruti_water/features/auth/application/session_controller.dart';
import 'package:maruti_water/features/shared/dealer/application/catalogue_controller.dart';
import 'package:maruti_water/features/shared/dealer/application/saved_controller.dart';

final _dealer = Profile(
  id: 'dealer-a',
  role: UserRole.wholesaler,
  status: AccountStatus.approved,
  fullName: 'A',
  firmName: 'Firm',
  phone: '',
  city: '',
  state: '',
  createdAt: DateTime.utc(2026),
);

const _product = CatalogProduct(
  id: '1',
  productCode: 'MWS-1',
  name: 'Filter',
  category: ProductCategory.domestic,
  price: 400,
);

class _Auth extends Fake implements AuthRepository {
  @override
  String? currentUserId = _dealer.id;
  final changes = StreamController<String?>.broadcast();
  @override
  Stream<String?> get userIdChanges => changes.stream;
  Result<Profile> response = Success(_dealer);
  @override
  Future<Result<Profile>> fetchProfile(String userId) async => response;
}

class _Catalogue extends Fake implements CatalogRepository {
  Future<Result<List<CatalogProduct>>> response =
      Future.value(const Success([_product]));
  @override
  Future<Result<List<CatalogProduct>>> fetchCatalogue() => response;
}

void main() {
  late HiveCatalogueCache cache;
  late Directory directory;
  late _Auth auth;
  late _Catalogue catalogue;
  late ProviderContainer container;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('maruti-hive-');
    Hive.init(directory.path);
    cache = HiveCatalogueCache();
    await cache.initialise();
    auth = _Auth();
    catalogue = _Catalogue();
    container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(auth),
      catalogRepositoryProvider.overrideWithValue(catalogue),
      connectivityProvider.overrideWith((_) => const Stream.empty()),
      catalogueCacheProvider.overrideWith(
        (ref) => cache
            .forSession(ref.watch(sessionControllerProvider).asData?.value),
      ),
    ]);
    await container.read(authUserIdProvider.future);
  });

  tearDown(() async {
    container.dispose();
    await auth.changes.close();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('a failed profile fetch can be retried without losing the account',
      () async {
    auth.response = const ResultFailure(NetworkFailure());
    await expectLater(container.read(sessionControllerProvider.future),
        throwsA(isA<NetworkFailure>()));
    auth.response = Success(_dealer);
    await container.read(sessionControllerProvider.notifier).reload();
    final session = await container.read(sessionControllerProvider.future);
    expect((session as SessionSignedIn).profile.id, _dealer.id);
  });

  test('upgrade drops old trade snapshots and keeps saved product codes', () async {
    final box = Hive.box<String>('catalogue');
    await box.put('snapshot:dealer-a:wholesaler', '{"price":400}');
    await box.put('snapshot:guest', '{"price":525}');
    final dealer = cache.forSession(SessionSignedIn(_dealer));
    await dealer.addSavedCode('saved-product');
    await cache.initialise();
    expect(box.containsKey('snapshot:dealer-a:wholesaler'), isFalse);
    expect(box.containsKey('snapshot:guest'), isFalse);
    expect(dealer.readCatalogue(), isNull);
    expect(dealer.readSavedCodes(), ['saved-product']);
  });

  test('prices belong to the account and role, saved codes to the account',
      () async {
    final first = cache.forSession(SessionSignedIn(_dealer));
    await first.writeCatalogue(CatalogueSnapshot(
      products: const [_product],
      fetchedAt: DateTime.utc(2026),
    ));
    await first.addSavedCode('one');
    await first.addSavedCode('two');
    await first.addSavedCode('one');
    for (final session in [
      null,
      const SessionSignedOut(),
      SessionSignedIn(_dealer.copyWith(id: 'dealer-b')),
      SessionSignedIn(_dealer.copyWith(status: AccountStatus.suspended)),
    ]) {
      final other = cache.forSession(session);
      expect(other.readCatalogue(), isNull);
      expect(other.readSavedCodes(), isEmpty);
    }
    final switched = cache.forSession(
      SessionSignedIn(_dealer.copyWith(role: UserRole.retailer)),
    );
    expect(switched.readCatalogue(), isNull);
    expect(switched.readSavedCodes(), ['one', 'two']);
    await switched.removeSavedCode('one');
    expect(first.readSavedCodes(), ['two']);
    expect(first.readCatalogue()?.products.single.price, 400);
    await first.clearCachedCatalogue();
    expect(first.readCatalogue(), isNull);
    expect(first.readSavedCodes(), ['two']);
  });

  test('denied access must not fall back to an offline price list', () async {
    await container.read(sessionControllerProvider.future);
    await container.read(catalogueControllerProvider.future);
    catalogue.response = Future.value(const ResultFailure(PermissionFailure()));
    final controller = container.read(catalogueControllerProvider.notifier);
    await controller.refreshSilently();
    expect(controller.findInLoaded('MWS-1'), isNull);
    await controller.refresh();
    expect(container.read(catalogueControllerProvider).error,
        isA<PermissionFailure>());
  });

  test('a delayed refresh cannot publish dealer prices after sign-out',
      () async {
    await container.read(sessionControllerProvider.future);
    await container.read(catalogueControllerProvider.future);
    await container.read(savedControllerProvider.notifier).save('MWS-1');
    final pending = Completer<Result<List<CatalogProduct>>>();
    catalogue.response = pending.future;
    final refresh =
        container.read(catalogueControllerProvider.notifier).refreshSilently();
    catalogue.response = Future.value(const Success([]));
    auth.currentUserId = null;
    auth.changes.add(null);
    await container.pump();
    await container.read(sessionControllerProvider.future);
    await container.read(catalogueControllerProvider.future);
    pending.complete(const Success([_product]));
    await refresh;
    expect(container.read(savedControllerProvider), isEmpty);
    expect(container.read(catalogueControllerProvider).requireValue.products,
        isEmpty);
    expect(cache.forSession(const SessionSignedOut()).readCatalogue()?.products,
        isEmpty);
  });
}
