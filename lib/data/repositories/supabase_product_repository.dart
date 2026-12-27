import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/errors/app_failure.dart';
import '../../core/errors/result.dart';
import '../../core/utils/app_logger.dart';
import '../../domain/enums/product_category.dart';
import '../../domain/enums/product_sort.dart';
import '../../domain/enums/product_status_filter.dart';
import '../../domain/models/dealer_activity.dart';
import '../../domain/models/paged_result.dart';
import '../../domain/models/product.dart';
import '../../domain/models/product_draft.dart';
import '../../domain/models/product_query.dart';
import '../../domain/repositories/product_repository.dart';
import '../../features/owner/labels/domain/product_label_tracker.dart';
import '../supabase/supabase_providers.dart';

part 'supabase_product_repository.g.dart';

/// Supabase-backed catalogue access.
///
/// Reads hit the `products` table directly, which row level security exposes
/// to the owner alone. Nothing here filters a price: dealers never reach this
/// class, they read `catalog_view`.
class SupabaseProductRepository implements ProductRepository {
  /// Creates a repository over an initialised client.
  SupabaseProductRepository(this._client);

  final SupabaseClient _client;

  static const String _table = 'products';

  @override
  Future<Result<PagedResult<Product>>> fetchPage(ProductQuery query) async {
    try {
      var filter = _client.from(_table).select();

      final term = _escapeForOrFilter(query.searchTerm.trim());
      if (term.isNotEmpty) {
        filter = filter.or(
          'name.ilike.%$term%,'
          'model_number.ilike.%$term%,'
          'product_code.ilike.%$term%',
        );
      }

      if (query.category != null) {
        filter = filter.eq('category', query.category!.wireValue);
      }

      filter = switch (query.status) {
        ProductStatusFilter.all => filter,
        ProductStatusFilter.active => filter.eq('is_active', true),
        ProductStatusFilter.inactive => filter.eq('is_active', false),
        ProductStatusFilter.outOfStock =>
          filter.eq('is_active', true).eq('in_stock', false),
      };

      // One row beyond the page is requested so "is there more" needs no
      // separate count query.
      final rows = await filter
          .order(query.sort.column, ascending: query.sort.isAscending)
          .range(query.rangeFrom, query.rangeTo + 1);

      final hasMore = rows.length > query.pageSize;
      final page = rows.take(query.pageSize).map(Product.fromJson).toList();

      return Success<PagedResult<Product>>(
        PagedResult<Product>(items: page, page: query.page, hasMore: hasMore),
      );
    } on Object catch (error, stackTrace) {
      return ResultFailure<PagedResult<Product>>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<Product>> fetchById(String id) async {
    try {
      final row = await _client
          .from(_table)
          .select()
          .eq('id', id)
          .maybeSingle();
      if (row == null) {
        return const ResultFailure<Product>(ServerFailure());
      }
      return Success<Product>(Product.fromJson(row));
    } on Object catch (error, stackTrace) {
      return ResultFailure<Product>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<Product>> create(ProductDraft draft) async {
    try {
      final payload = _payload(draft);
      final hasCustomCode = draft.customCode.trim().isNotEmpty;
      final customCodeUpper = draft.customCode.trim().toUpperCase();

      if (hasCustomCode) {
        payload['product_code'] = customCodeUpper;
      }

      Map<String, dynamic> row = await _client
          .from(_table)
          .insert(payload)
          .select()
          .single();

      // Older triggers may generate a different code. Never manufacture a
      // local code that would print labels the database cannot resolve.
      if (hasCustomCode && row['product_code'] != customCodeUpper) {
        final override = await _patch(row['id'] as String, {
          'product_code': customCodeUpper,
        });
        if (override.isSuccess) {
          row = override.valueOrNull!.toJson();
        } else {
          AppLog.warn('Keeping the product code assigned by the server');
        }
      }

      var product = Product.fromJson(row);
      final rawTracker = product.specifications['_label_tracker'];
      if (rawTracker == null) {
        final tracker = ProductLabelTracker.forNewProduct(
          productId: product.id,
          productCode: product.productCode,
          initialStock: product.stockQuantity ?? 0,
        ).copyWith(totalCapacity: product.stockQuantity ?? 0);
        final specs = Map<String, dynamic>.from(product.specifications);
        specs['_label_tracker'] = tracker.toJson();
        try {
          await _client
              .from(_table)
              .update(<String, dynamic>{'specifications': specs})
              .eq('id', product.id)
              .timeout(const Duration(seconds: 2));
          product = product.copyWith(specifications: specs);
        } catch (_) {}
      }

      return Success<Product>(product);
    } on Object catch (error, stackTrace) {
      return ResultFailure<Product>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<Product>> update(ProductDraft draft, {int? expectedStock}) async {
    try {
      final payload = _payload(draft);
      final hasCustomCode = draft.customCode.trim().isNotEmpty;
      final customCodeUpper = draft.customCode.trim().toUpperCase();

      if (hasCustomCode && draft.customCode.trim() != draft.productCode) {
        payload['product_code'] = customCodeUpper;
      }

      // Guard against overwriting a batch added from another admin screen.
      var write = _client.from(_table).update(payload).eq('id', draft.id!);
      if (expectedStock != null) {
        write = write.eq('stock_quantity', expectedStock);
      }
      final row = await write.select().single();

      final product = Product.fromJson(row);
      return Success<Product>(product);
    } on Object catch (error, stackTrace) {
      return ResultFailure<Product>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<void>> delete(String id) async {
    try {
      // The database cascades image metadata and preserves scan history by
      // nulling its product_id. Do not delete dependent rows on a failed save.
      await _client.from(_table).delete().eq('id', id).select('id').single();
      return const Success<void>(null);
    } on Object catch (error, stackTrace) {
      return ResultFailure<void>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<Product>> setInStock(String id, {required bool inStock}) =>
      _patch(id, <String, dynamic>{'in_stock': inStock});

  @override
  Future<Result<Product>> setActive(String id, {required bool isActive}) =>
      _patch(id, <String, dynamic>{'is_active': isActive});

  @override
  Future<Result<int>> scanCount(String productId) async {
    try {
      final response = await _client
          .from('scan_events')
          .select('id')
          .eq('product_id', productId)
          .count(CountOption.exact);
      return Success<int>(response.count);
    } on Object catch (error, stackTrace) {
      return ResultFailure<int>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<ProductCounts>> counts() async {
    try {
      final total = await _client
          .from(_table)
          .select('id')
          .count(CountOption.exact);
      final outOfStock = await _client
          .from(_table)
          .select('id')
          .eq('is_active', true)
          .eq('in_stock', false)
          .count(CountOption.exact);
      final inactive = await _client
          .from(_table)
          .select('id')
          .eq('is_active', false)
          .count(CountOption.exact);

      return Success<ProductCounts>(
        ProductCounts(
          total: total.count,
          outOfStock: outOfStock.count,
          inactive: inactive.count,
        ),
      );
    } on Object catch (error, stackTrace) {
      return ResultFailure<ProductCounts>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<List<ScannedProduct>>> topScanned({
    int days = 30,
    int limit = 5,
  }) async {
    try {
      final rows = await _client.rpc<List<dynamic>>(
        'top_scanned_products',
        params: <String, dynamic>{'p_days': days, 'p_limit': limit},
      );
      return Success<List<ScannedProduct>>(<ScannedProduct>[
        for (final row in rows.cast<Map<String, dynamic>>())
          ScannedProduct(
            productId: (row['product_id'] ?? row['id'] ?? '').toString(),
            name: (row['product_name'] ?? row['name'] ?? 'Product').toString(),
            productCode: (row['product_code'] ?? row['code'] ?? '').toString(),
            scanCount: (row['scan_count'] as num?)?.toInt() ?? 0,
          ),
      ]);
    } on Object catch (error, stackTrace) {
      return ResultFailure<List<ScannedProduct>>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<List<Product>>> fetchAllForExport() async {
    try {
      final rows = await _client
          .from(_table)
          .select()
          .eq('is_active', true)
          .order('category')
          .order('name');
      return Success<List<Product>>(rows.map(Product.fromJson).toList());
    } on Object catch (error, stackTrace) {
      return ResultFailure<List<Product>>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<Product>> updateLabelSequence(
    String productId,
    Map<String, dynamic> trackerJson,
  ) async {
    try {
      final existingResult = await fetchById(productId);
      if (existingResult.failureOrNull != null) {
        return existingResult;
      }
      final product = existingResult.valueOrNull!;
      final specs = Map<String, dynamic>.from(product.specifications);
      specs['_label_tracker'] = trackerJson;

      final row = await _client
          .from(_table)
          .update(<String, dynamic>{'specifications': specs})
          .eq('id', productId)
          .eq('updated_at', product.updatedAt.toUtc().toIso8601String())
          .select()
          .single();

      return Success<Product>(Product.fromJson(row));
    } on Object catch (error, stackTrace) {
      return ResultFailure<Product>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<List<String>>> ensureLabelRange(String productId, int first, int count) async {
    try {
      final rows = await _client.rpc<List<dynamic>>(
        'ensure_product_label_range',
        params: {'p_product_id': productId, 'p_first': first, 'p_count': count},
      );
      final labels = rows.cast<String>();
      if (count < 1 || labels.length != count || labels.toSet().length != count ||
          labels.any((label) => label.trim().isEmpty)) {
        throw const FormatException('Incomplete label range');
      }
      return Success<List<String>>(labels);
    } on Object catch (error, stackTrace) {
      return ResultFailure<List<String>>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<List<String>>> allocateQrLabels(String productId, int count) async {
    try {
      if (count <= 0) {
        return const Success<List<String>>(<String>[]);
      }

      try {
        final dynamic res = await _client.rpc<dynamic>(
          'allocate_product_qr_labels',
          params: <String, dynamic>{
            'p_product_id': productId,
            'p_count': count,
          },
        );

        if (res is! List || res.length != count || res.toSet().length != count ||
            res.any((value) => value is! String || value.isEmpty)) {
          throw const FormatException('Invalid QR allocation response');
        }
        return Success<List<String>>(List<String>.from(res));
      } on PostgrestException catch (error) {
        // An interrupted response may already have committed. Only a missing
        // function proves the call did not allocate anything.
        if (error.code != 'PGRST202') rethrow;
      }

      // Compatibility with older installations missing the allocation RPC.
      final prodRow = await _client
          .from(_table)
          .select('id, product_code')
          .eq('id', productId)
          .single();
      final code = prodRow['product_code'] as String;

      final existingRows = await _client
          .from('product_qr_labels')
          .select('sequence_number')
          .eq('product_id', productId)
          .order('sequence_number', ascending: false)
          .limit(1);

      final startSeq = existingRows.isNotEmpty
          ? (existingRows.first['sequence_number'] as num).toInt()
          : 0;

      final newLabels = <String>[];
      final insertPayloads = <Map<String, dynamic>>[];
      for (var i = 1; i <= count; i++) {
        final seq = startSeq + i;
        final label = '$code-${seq.toString().padLeft(3, '0')}';
        newLabels.add(label);
        insertPayloads.add(<String, dynamic>{
          'product_id': productId,
          'qr_code': label,
          'sequence_number': seq,
        });
      }

      await _client.from('product_qr_labels').insert(insertPayloads);
      return Success<List<String>>(newLabels);
    } on Object catch (error, stackTrace) {
      return ResultFailure<List<String>>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<List<String>>> fetchQrLabels(String productId) async {
    try {
      try {
        final dynamic res = await _client.rpc<dynamic>(
          'fetch_product_qr_labels',
          params: <String, dynamic>{
            'p_product_id': productId,
          },
        );
        if (res is List) {
          final labels = res.map((e) => e.toString()).toList();
          return Success<List<String>>(labels);
        }
      } catch (_) {}

      final rows = await _client
          .from('product_qr_labels')
          .select('qr_code, sequence_number')
          .eq('product_id', productId)
          .order('sequence_number', ascending: true);

      final labels = (rows as List)
          .map((row) => (row as Map)['qr_code'] as String)
          .toList();
      return Success<List<String>>(labels);
    } on Object catch (error, stackTrace) {
      return ResultFailure<List<String>>(_map(error, stackTrace));
    }
  }

  Future<Result<Product>> _patch(String id, Map<String, dynamic> values) async {
    try {
      final row = await _client
          .from(_table)
          .update(values)
          .eq('id', id)
          .select()
          .single();
      return Success<Product>(Product.fromJson(row));
    } on Object catch (error, stackTrace) {
      return ResultFailure<Product>(_map(error, stackTrace));
    }
  }

  Map<String, dynamic> _payload(ProductDraft draft) => <String, dynamic>{
    'name': draft.name.trim(),
    'model_number': _nullIfBlank(draft.modelNumber),
    'category': draft.category!.wireValue,
    'description': _nullIfBlank(draft.description),
    'capacity': _nullIfBlank(draft.capacity),
    'specifications': draft.specificationsMap,
    'mrp': draft.mrpValue,
    'customer_price': draft.customerValue,
    'wholesale_price': draft.wholesaleValue,
    'retail_price': draft.retailValue,
    'warranty_months': draft.warrantyMonths,
    'stock_quantity': draft.stockQuantityValue ?? (draft.inStock ? 1 : 0),
    'in_stock': (draft.stockQuantityValue ?? 1) > 0 && draft.inStock,
    'is_active': draft.isActive,
  };

  static String? _nullIfBlank(String value) =>
      value.trim().isEmpty ? null : value.trim();

  /// Strips the characters PostgREST treats as structure inside an `or` filter.
  ///
  /// A product name containing a comma or bracket would otherwise be parsed as
  /// extra filter clauses and the query would fail or, worse, match wrongly.
  static String _escapeForOrFilter(String term) =>
      term.replaceAll(RegExp(r'[,()%\\]'), ' ').trim();

  AppFailure _map(Object error, StackTrace stackTrace) {
    if (error is SocketException || error is HttpException) {
      return NetworkFailure(cause: error, stackTrace: stackTrace);
    }
    if (error is PostgrestException) {
      if (error.code == '42501') {
        return PermissionFailure(cause: error, stackTrace: stackTrace);
      }
      return ServerFailure(cause: error, stackTrace: stackTrace);
    }
    AppLog.error('Unmapped product repository error', error, stackTrace);
    return UnexpectedFailure(cause: error, stackTrace: stackTrace);
  }
}

/// The application-wide [ProductRepository].
@Riverpod(keepAlive: true)
ProductRepository productRepository(Ref<ProductRepository> ref) =>
    SupabaseProductRepository(ref.watch(supabaseClientProvider));
