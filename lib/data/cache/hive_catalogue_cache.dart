import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/utils/app_logger.dart';
import '../../domain/enums/account_status.dart';
import '../../domain/models/catalogue_snapshot.dart';
import '../../domain/repositories/catalogue_cache.dart';
import '../../features/auth/application/session_controller.dart';

part 'hive_catalogue_cache.g.dart';

/// Hive-backed offline storage for the dealer catalogue.
///
/// Three boxes, deliberately separate:
///
/// * `catalogue` holds one JSON blob and its timestamp. Storing the whole
///   catalogue as a single value rather than a row per product means a read is
///   one disk hit and a write is atomic — a half-written catalogue is not a
///   state a dealer in a godown can recover from.
/// * `catalogue_images` holds raw JPEG bytes keyed by STORAGE PATH. Not by
///   signed URL: those expire within the hour, so a URL-keyed cache misses on
///   every cold start, which is exactly when it is needed.
/// * `saved_products` holds the dealer's own list. It is not a cache and is
///   never cleared by "clear cache".
class HiveCatalogueCache implements CatalogueCache {
  /// Creates a cache. Call [initialise] before any other method.
  HiveCatalogueCache()
      : _snapshotKey = 'customer-v2:guest',
        _savedKey = 'saved:guest';

  HiveCatalogueCache._scoped(
    HiveCatalogueCache source,
    this._snapshotKey,
    this._savedKey,
  )   : _catalogue = source._catalogue,
        _images = source._images,
        _saved = source._saved;

  /// A new view of the already-open boxes, fixed for the request's lifetime.
  /// A role change invalidates prices but keeps that dealer's shortlist.
  /// Never guess the owner of old unscoped entries on a shared phone.
  HiveCatalogueCache forSession(SessionState? session) => switch (session) {
        SessionSignedOut() => HiveCatalogueCache._scoped(
            this,
            'customer-v2:guest',
            'saved:guest',
          ),
        SessionSignedIn(:final profile)
            when profile.status == AccountStatus.approved =>
          HiveCatalogueCache._scoped(
            this,
            'customer-v2:${profile.id}:${profile.role.name}',
            'saved:${profile.id}',
          ),
        // No price data while a profile is loading, unavailable or blocked.
        _ => HiveCatalogueCache(),
      };

  static const String _catalogueBox = 'catalogue';
  static const String _imageBox = 'catalogue_images';
  static const String _savedBox = 'saved_products';

  final String _snapshotKey;
  final String _savedKey;

  Box<String>? _catalogue;
  Box<Uint8List>? _images;
  Box<String>? _saved;

  @override
  Future<void> initialise() async {
    _catalogue = await Hive.openBox<String>(_catalogueBox);
    // A previous build cached private trade prices. Drop those snapshots
    // before serving any offline hits. Saved codes and images are separate.
    final oldKeys = _catalogue!.keys
        .where((key) => key is String &&
            (key == 'snapshot' || key.startsWith('snapshot:')))
        .toList();
    if (oldKeys.isNotEmpty) await _catalogue!.deleteAll(oldKeys);
    _images = await Hive.openBox<Uint8List>(_imageBox);
    _saved = await Hive.openBox<String>(_savedBox);
  }

  @override
  CatalogueSnapshot? readCatalogue() {
    final raw = _catalogue?.get(_snapshotKey);
    if (raw == null) {
      return null;
    }
    try {
      return CatalogueSnapshot.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } on Object catch (error, stackTrace) {
      // A cache written by an older build with a different shape must not
      // crash the app on launch. Dropping it costs one refetch.
      AppLog.warn(
        'Discarding an unreadable catalogue cache',
        error,
        stackTrace,
      );
      final box = _catalogue;
      if (box != null) {
        unawaited(box.delete(_snapshotKey));
      }
      return null;
    }
  }

  @override
  Future<void> writeCatalogue(CatalogueSnapshot snapshot) async {
    await _catalogue?.put(_snapshotKey, jsonEncode(snapshot.toJson()));
  }

  @override
  Uint8List? readImage(String storagePath) => _images?.get(storagePath);

  @override
  Future<void> writeImage(String storagePath, Uint8List bytes) async {
    await _images?.put(storagePath, bytes);
  }

  @override
  List<String> readSavedCodes() {
    final raw = _saved?.get(_savedKey);
    if (raw == null) return const <String>[];
    try {
      return List<String>.from(jsonDecode(raw) as List);
    } on Object catch (error, stackTrace) {
      AppLog.warn('Unreadable saved product list', error, stackTrace);
      return const <String>[];
    }
  }

  @override
  Future<void> addSavedCode(String productCode) async {
    final codes = readSavedCodes();
    if (codes.contains(productCode)) {
      return;
    }
    await _saved?.put(_savedKey, jsonEncode([...codes, productCode]));
  }

  @override
  Future<void> removeSavedCode(String productCode) async {
    final codes =
        readSavedCodes().where((code) => code != productCode).toList();
    await _saved?.put(_savedKey, jsonEncode(codes));
  }

  @override
  Future<int> approximateSizeInBytes() async {
    var total = 0;
    for (final bytes in _images?.values ?? const <Uint8List>[]) {
      total += bytes.lengthInBytes;
    }
    final catalogue = _catalogue?.get(_snapshotKey);
    if (catalogue != null) {
      total += catalogue.length;
    }
    return total;
  }

  @override
  Future<void> clearCachedCatalogue() async {
    await _catalogue?.delete(_snapshotKey);
    await _images?.clear();
  }

  /// Number of products currently held offline.
  int get cachedProductCount => readCatalogue()?.products.length ?? 0;
}

/// The application-wide [CatalogueCache].
///
/// Deliberately unimplemented here. `main()` opens the Hive boxes before the
/// first frame and overrides this provider with the ready instance, so no
/// screen can ever reach a cache whose boxes are still opening — a race that
/// would surface as an empty catalogue on a slow phone rather than as an
/// error anybody would notice.
@Riverpod(keepAlive: true)
CatalogueCache catalogueCache(Ref<CatalogueCache> ref) =>
    throw UnimplementedError(
      'catalogueCacheProvider must be overridden in main() with an '
      'initialised HiveCatalogueCache',
    );

/// Products currently held in the offline cache, for the account screen.
@riverpod
CatalogueSnapshot? cachedCatalogueSnapshot(
  Ref<CatalogueSnapshot?> ref,
) =>
    ref.watch(catalogueCacheProvider).readCatalogue();
