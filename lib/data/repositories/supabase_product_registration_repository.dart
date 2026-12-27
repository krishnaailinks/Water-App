import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/errors/app_failure.dart';
import '../../core/errors/result.dart';
import '../../core/utils/app_logger.dart';
import '../../domain/enums/user_role.dart';
import '../../domain/models/product_lookup.dart';
import '../../domain/models/profile.dart';
import '../../domain/repositories/product_registration_repository.dart';
import '../../domain/repositories/unit_label_resolver.dart';
import '../../features/auth/application/session_controller.dart';
import '../supabase/supabase_providers.dart';

part 'supabase_product_registration_repository.g.dart';

/// Communication layer with Supabase for product warranty registrations and product lookup.
class SupabaseProductRegistrationRepository implements ProductRegistrationRepository, UnitLabelResolver {
  /// Creates a repository over an initialised client.
  SupabaseProductRegistrationRepository(this._client, {Profile? viewer})
      : _viewer = viewer;

  final Profile? _viewer;

  final SupabaseClient _client;

  // Match PostgreSQL date + interval: 31 January plus one month is
  // February's last day, not a day in March.
  static String _endDate(DateTime start, int months) {
    final last = DateTime.utc(start.year, start.month + months + 1, 0);
    final day = start.day > last.day ? last.day : start.day;
    return DateTime.utc(last.year, last.month, day).toIso8601String().substring(0, 10);
  }

  static Map<String, dynamic> sanitizeRegistrationJson(Map<String, dynamic> raw) {
    final nowStr = DateTime.now().toIso8601String().substring(0, 10);
    final instDate = raw['installation_date']?.toString() ?? raw['purchase_date']?.toString() ?? nowStr;
    final months = (raw['warranty_months'] as num?)?.toInt() ?? 12;

    final startDate = raw['warranty_start_date']?.toString() ?? instDate;
    final endDate = _endDate(DateTime.tryParse(startDate) ?? DateTime.now(), months);

    return <String, dynamic>{
      'id': raw['id']?.toString() ?? raw['unit_id']?.toString() ?? 'reg_${DateTime.now().millisecondsSinceEpoch}',
      'customer_name': raw['customer_name']?.toString(),
      'customer_phone': raw['customer_phone']?.toString(),
      'purchase_date': raw['purchase_date']?.toString() ?? instDate,
      'installation_date': instDate,
      'warranty_start_date': startDate,
      'warranty_months': months,
      'warranty_end_date': raw['warranty_end_date']?.toString() ?? endDate,
      'customer_city': raw['customer_city']?.toString(),
      'customer_address': raw['customer_address']?.toString(),
      'invoice_number': raw['invoice_number']?.toString(),
      'seller_name': raw['seller_name']?.toString() ?? raw['dealer_name']?.toString(),
      'seller_phone': raw['seller_phone']?.toString() ?? raw['dealer_phone']?.toString(),
      'registered_by': raw['registered_by']?.toString(),
      'created_at': raw['created_at']?.toString(),
    };
  }

  static bool isUuidString(String str) {
    return RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$').hasMatch(str.trim());
  }

  static String buildProductFilter(String input) {
    final clean = input.trim();
    // Quote values when constructing an OR expression from a manual code.
    final escaped = clean.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
    final codes = 'product_code.eq."$escaped",model_number.eq."$escaped"';
    return isUuidString(clean) ? 'id.eq.$clean,$codes' : codes;
  }

  static String detectCategoryFromSerial(String serial, {String? defaultCategory, String? productName}) {
    if (defaultCategory != null && defaultCategory.isNotEmpty) {
      return defaultCategory.toLowerCase();
    }
    if (productName != null && productName.isNotEmpty) {
      final pUpper = productName.toUpperCase();
      if (pUpper.contains('PUMP') || pUpper.contains('ACCESSORY') || pUpper.contains('ACCESSORIES') || pUpper.contains('ADAPTER') || pUpper.contains('SMPS') || pUpper.contains('TWISTER')) {
        return 'accessory';
      }
      if (pUpper.contains('SPARE') || pUpper.contains('FILTER') || pUpper.contains('MEMBRANE') || pUpper.contains('CARTRIDGE') || pUpper.contains('FITTING')) {
        return 'spare_part';
      }
    }
    final s = serial.toUpperCase();
    if (s.contains('-ACC-') || s.contains('ACCESSORY') || s.contains('ACCESSORIES') || s.startsWith('ACC-') || s.startsWith('ACC')) {
      return 'accessory';
    }
    if (s.contains('-SPR-') || s.contains('SPARE') || s.contains('SPARES') || s.startsWith('SPR-') || s.startsWith('SPR')) {
      return 'spare_part';
    }
    if (s.contains('-DOM-') || s.contains('DOMESTIC') || s.startsWith('DOM-') || s.startsWith('DOM')) {
      return 'domestic';
    }
    if (s.contains('-COM-') || s.contains('COMMERCIAL') || s.startsWith('COM-') || s.startsWith('COM')) {
      return 'commercial';
    }
    if (s.contains('-IND-') || s.contains('INDUSTRIAL') || s.startsWith('IND-') || s.startsWith('IND')) {
      return 'industrial';
    }
    return defaultCategory?.toLowerCase() ?? 'domestic';
  }

  static Map<String, dynamic> sanitizeUnitJson(Map<String, dynamic> raw) {
    final nowIso = DateTime.now().toIso8601String();
    var serial = raw['serial_number']?.toString() ??
        raw['product_code']?.toString() ??
        raw['model_number']?.toString() ??
        '';
    final unitId = raw['unit_id']?.toString() ?? raw['id']?.toString() ?? serial;

    Map<String, dynamic>? regMap;
    final rawReg = raw['registration'] ?? raw['unit_registrations'];
    if (rawReg is Map) {
      regMap = sanitizeRegistrationJson(Map<String, dynamic>.from(rawReg));
    } else if (rawReg is List && rawReg.isNotEmpty) {
      regMap = sanitizeRegistrationJson(Map<String, dynamic>.from(rawReg.first as Map));
    }

    final rawProdName = raw['product_name']?.toString();
    final cleanProdName = (rawProdName != null && rawProdName.isNotEmpty && !isUuidString(rawProdName))
        ? rawProdName
        : null;

    final rawCategory = raw['category']?.toString();
    final category = (rawCategory != null && rawCategory.isNotEmpty)
        ? rawCategory.toLowerCase()
        : 'domestic';

    if (isUuidString(serial)) {
      final codeCandidate = raw['product_code']?.toString() ?? raw['model_number']?.toString();
      if (codeCandidate != null && codeCandidate.isNotEmpty && !isUuidString(codeCandidate)) {
        serial = codeCandidate;
      } else {
        serial = '';
      }
    }

    final productId = raw['product_id']?.toString() ?? '';

    return <String, dynamic>{
      'unit_id': unitId,
      'serial_number': serial,
      'product_id': productId,
      'product_name': cleanProdName ?? (serial.isNotEmpty ? serial : 'Unresolved Product'),
      'category': category,
      'status': raw['status']?.toString() ?? (regMap != null ? 'registered' : 'available'),
      'manufactured_at': raw['manufactured_at']?.toString() ?? nowIso,
      'model_number': raw['model_number']?.toString() ?? serial,
      'product_code': raw['product_code']?.toString() ?? serial,
      'stock_quantity': (raw['stock_quantity'] as num?)?.toInt() ?? 0,
      'default_warranty_months': (raw['default_warranty_months'] as num?)?.toInt() ?? 12,
      'registration': regMap,
    };
  }

  @override
  Future<Result<List<ProductLookup>>> fetchRegistrations({String? userId}) async {
    try {
      final dbUnits = <ProductLookup>[];
      // Page by immutable ID so the server row limit cannot hide older
      // purchases, and a change in list position cannot skip a registration.
      const pageSize = 200;
      const productFields =
          'id, product_code, model_number, name, category, warranty_months, stock_quantity';
      final rows = <Map<String, dynamic>>[];
      while (true) {
        var query = _client.from('unit_registrations')
            .select('*, products($productFields)');
        if (userId != null && userId.isNotEmpty) {
          query = query.eq('registered_by', userId);
        }
        if (rows.isNotEmpty) {
          query = query.gt('id', rows.last['id'] as String);
        }
        final page = await query.order('id', ascending: true).limit(pageSize);
        rows.addAll(page);
        if (page.length < pageSize) break;
      }

      final ids = rows.where((r) => r['products'] == null)
          .map((r) => r['product_id']).whereType<String>().toSet().toList();
      final visible = <String, Map<String, dynamic>>{};
      // Dealers no longer have raw product access. Resolve their registrations
      // through the same projection used by the customer catalogue.
      for (var i=0; i<ids.length; i+=75) {
        final products = await _client.from('catalog_view')
            .select(productFields)
            .inFilter('id',ids.skip(i).take(75).toList());
        for (final product in products) {
          visible[product['id'] as String] = product;
        }
      }

      for (final regMap in rows) {
        final regId = regMap['id']?.toString() ?? '';
        final uId = regMap['unit_id']?.toString() ?? regId;
        final regProductId = regMap['product_id']?.toString();

        Map<String, dynamic>? prod = regMap['products'] as Map<String, dynamic>? ?? visible[regProductId];

        if (prod == null && regProductId != null && regProductId.isNotEmpty && isUuidString(regProductId)) {
          try {
            prod = await _client
                .from('catalog_view')
                .select('*')
                .eq('id', regProductId)
                .maybeSingle();
          } catch (_) {}
        }

        if (prod == null && uId.isNotEmpty) {
          try {
            final qrRows = await _client
                .from('product_qr_labels')
                .select('product_id')
                .eq('qr_code', uId)
                .limit(1);
            if (qrRows.isNotEmpty) {
              final qrProdId = qrRows.first['product_id'] as String;
              prod = await _client
                  .from('catalog_view')
                  .select('*')
                  .eq('id', qrProdId)
                  .maybeSingle();
            }
          } catch (_) {}
        }

        if (prod == null && uId.isNotEmpty && !isUuidString(uId)) {
          try {
            prod = await _client
                .from('catalog_view')
                .select('*')
                .or(buildProductFilter(uId))
                .maybeSingle();
          } catch (_) {}
        }

        final String displayProductCode = prod?['product_code']?.toString() ??
            prod?['model_number']?.toString() ??
            (!isUuidString(uId) ? uId : '');

        final categoryStr = prod?['category']?.toString() ?? 'domestic';
        final prodName = prod?['name']?.toString() ??
            (displayProductCode.isNotEmpty ? displayProductCode : 'Unresolved Product');

        final combined = <String, dynamic>{
          'unit_id': uId,
          'serial_number': uId.isNotEmpty && !isUuidString(uId) ? uId : displayProductCode,
          'manufactured_at': regMap['created_at'] ?? DateTime.now().toIso8601String(),
          'product_id': prod?['id'] ?? regProductId ?? uId,
          'product_name': prodName,
          'model_number': prod?['model_number'] ?? displayProductCode,
          'product_code': displayProductCode,
          'category': categoryStr,
          'default_warranty_months': prod?['warranty_months'] ?? 12,
          'stock_quantity': (prod?['stock_quantity'] as num?)?.toInt() ?? 0,
          'registration': regMap,
        };
        dbUnits.add(ProductLookup.fromJson(sanitizeUnitJson(combined)));
      }
      // Restore newest-first display order, breaking ties deterministically.
      dbUnits.sort((a, b) {
        final left = a.registration!;
        final right = b.registration!;
        final byDate = (right.createdAt?.microsecondsSinceEpoch ?? 0)
            .compareTo(left.createdAt?.microsecondsSinceEpoch ?? 0);
        return byDate != 0 ? byDate : left.id.compareTo(right.id);
      });
      return Success<List<ProductLookup>>(dbUnits);
    } on Object catch (error, stackTrace) {
      return ResultFailure<List<ProductLookup>>(_map(error, stackTrace));
    }
  }

  ProductLookup _lookupResult(Map<String, dynamic> raw) {
    final data = sanitizeUnitJson(raw);
    final registration = data['registration'] as Map<String, dynamic>?;
    if (registration != null) {
      // Legacy RPCs include private registration fields even for guests.
      // Keep the duplicate-registration guard independent from visibility.
      final viewer = _viewer;
      data['status'] = 'registered';
      if (viewer == null ||
          !viewer.isApproved ||
          viewer.id != _client.auth.currentUser?.id ||
          (viewer.role != UserRole.owner && viewer.id != registration['registered_by'])) {
        data['registration'] = null;
      }
    }
    return ProductLookup.fromJson(data);
  }

  @override
  Future<Result<List<UnitLabel>>> resolveUnitLabels(String input) async {
    final code = input.trim().toUpperCase();
    final user = _client.auth.currentUser;
    // Guests retain exact catalogue lookups without unit enumeration.
    if (user == null || code.isEmpty) return const Success([]);
    final viewer = _viewer;
    if (viewer != null && (viewer.id != user.id || !viewer.isApproved)) {
      return const ResultFailure(PermissionFailure());
    }
    try {
      final rows = await _client.rpc<List<dynamic>>(
        'resolve_unit_labels',
        params: {'p_input': code},
      );
      if (user.id != _client.auth.currentUser?.id) {
        return const ResultFailure(AuthFailure(AuthFailureReason.sessionExpired));
      }
      return Success(rows.map((row) =>
          UnitLabel.fromJson(row as Map<String, dynamic>)).toList());
    } on Object catch (error, stackTrace) {
      return ResultFailure(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<ProductLookup?>> findProductByBarcode(String barcode) async {
    try {
      final cleanBarcode = barcode.trim().toUpperCase();
      if (cleanBarcode.isEmpty) {
        return const Success<ProductLookup?>(null);
      }

      // 1. Try authoritative RPC lookup first
      try {
        final response = await _client.rpc<dynamic>(
          'lookup_product_by_barcode',
          params: <String, dynamic>{'p_barcode': cleanBarcode},
        );

        if (response != null) {
          final data = Map<String, dynamic>.from(response as Map);
          final unit = _lookupResult(data);
          return Success<ProductLookup?>(unit);
        }
      } catch (rpcError) {
        AppLog.warn('lookup_product_by_barcode RPC call failed, falling back to direct query: $rpcError');
      }

      // 2. Direct fallback query (exact matches only)
      Map<String, dynamic>? matchedProduct;

      // Check persistent product_qr_labels table
      try {
        final qrRows = await _client
            .from('product_qr_labels')
            .select('product_id')
            .eq('qr_code', cleanBarcode)
            .limit(1);
        if (qrRows.isNotEmpty) {
          final qrProdId = qrRows.first['product_id'] as String;
          final prodRows = await _client
              .from('catalog_view')
              .select('*')
              .eq('id', qrProdId)
              .limit(1);
          if (prodRows.isNotEmpty) {
            matchedProduct = Map<String, dynamic>.from(prodRows.first as Map);
          }
        }
      } catch (_) {}

      // If not in QR labels, check exact product_code, model_number, or id
      if (matchedProduct == null) {
        final exactProds = await _client
            .from('catalog_view')
            .select('*')
            .or(buildProductFilter(cleanBarcode))
            .limit(1);

        if (exactProds.isNotEmpty) {
          matchedProduct = Map<String, dynamic>.from(exactProds.first as Map);
        }
      }

      if (matchedProduct != null) {
        final prodId = matchedProduct['id'] as String;
        final categoryStr = matchedProduct['category'] as String? ?? 'domestic';
        final prodName = matchedProduct['name'] as String? ?? cleanBarcode;
        final modelNum = matchedProduct['model_number'] as String? ?? matchedProduct['product_code'] as String? ?? cleanBarcode;
        final warranty = (matchedProduct['warranty_months'] as num?)?.toInt() ?? 12;

        Map<String, dynamic>? regMap;
        try {
          final regRow = await _client
              .from('unit_registrations')
              .select('*')
              .eq('unit_id', cleanBarcode)
              .maybeSingle();
          if (regRow != null) {
            regMap = sanitizeRegistrationJson(Map<String, dynamic>.from(regRow));
          }
        } catch (_) {}

        final combined = <String, dynamic>{
          'unit_id': cleanBarcode,
          'serial_number': cleanBarcode,
          'manufactured_at': DateTime.now().toIso8601String(),
          'product_id': prodId,
          'product_name': prodName,
          'product_code': matchedProduct['product_code'] as String?,
          'model_number': modelNum,
          'category': categoryStr,
          'description': matchedProduct['description'] as String?,
          'stock_quantity': (matchedProduct['stock_quantity'] as num?)?.toInt() ?? 0,
          'default_warranty_months': warranty,
          'registration': regMap,
        };

        final unit = _lookupResult(combined);
        return Success<ProductLookup?>(unit);
      }

      // If no exact match is found, return null (NO fake fallback)
      return const Success<ProductLookup?>(null);
    } on Object catch (error, stackTrace) {
      return ResultFailure<ProductLookup?>(_map(error, stackTrace));
    }
  }

  // The original table has no end-date column. Other installations use a
  // generated column or require the client to supply the date.
  static bool _rejectsWarrantyEndDate(PostgrestException error) {
    final message = error.message;
    return switch (error.code) {
      'PGRST204' => message.contains(
          "'warranty_end_date' column of 'unit_registrations'",
        ),
      '42703' => message.contains(
            'column "warranty_end_date" of relation "unit_registrations" does not exist',
          ) ||
          message == 'column "warranty_end_date" does not exist',
      '428C9' => message.contains('column "warranty_end_date"'),
      _ => false,
    };
  }

  @override
  Future<Result<ProductRegistrationInfo>> registerUnit({
    required String unitId,
    required String customerName,
    required String customerPhone,
    required DateTime purchaseDate,
    required DateTime installationDate,
    required int warrantyMonths,
    String? customerCity,
    String? customerAddress,
    String? invoiceNumber,
    String? sellerName,
    String? sellerPhone,
    String? registeredRole,
  }) async {
    final userId = _client.auth.currentUser?.id;
    final cleanUnitId = unitId.trim().toUpperCase();

    final warrantyStartDate = installationDate;

    try {
      if (userId == null) {
        return const ResultFailure<ProductRegistrationInfo>(
          AuthFailure(AuthFailureReason.sessionExpired),
        );
      }
      // Dealers can look up a serial via the RPC, but cannot read the
      // owner-only QR label table directly. Revalidate before registering.
      final lookup = await findProductByBarcode(cleanUnitId);
      final unit = lookup.valueOrNull;
      if (unit == null || unit.status == 'registered' || unit.registration != null || unit.productId.isEmpty) {
        return ResultFailure<ProductRegistrationInfo>(
          lookup.failureOrNull ?? const ServerFailure(),
        );
      }

      final insertData = <String, dynamic>{
        'unit_id': cleanUnitId,
        'registered_by': userId,
        'customer_name': customerName,
        'customer_phone': customerPhone,
        'customer_city': customerCity ?? '',
        'customer_address': customerAddress ?? '',
        'seller_name': sellerName,
        'seller_phone': sellerPhone,
        'purchase_date': purchaseDate.toIso8601String().substring(0, 10),
        'installation_date': installationDate.toIso8601String().substring(0, 10),
        'warranty_start_date': warrantyStartDate.toIso8601String().substring(0, 10),
        'warranty_months': warrantyMonths,
        'warranty_end_date': _endDate(warrantyStartDate, warrantyMonths),
        'product_id': unit.productId,
        'invoice_number': invoiceNumber,
      };
      if (registeredRole != null) {
        insertData['registered_role'] = registeredRole;
      }

      Future<Map<String, dynamic>> insert() async => await _client
          .from('unit_registrations')
          .insert(insertData)
          .select()
          .single();

      late final Map<String, dynamic> res;
      try {
        res = await insert();
      } on PostgrestException catch (error) {
        // Only retry an explicit database rejection, never a lost response.
        if (!_rejectsWarrantyEndDate(error)) rethrow;
        insertData.remove('warranty_end_date');
        res = await insert();
      }

      final sanitizedReg = sanitizeRegistrationJson(Map<String, dynamic>.from(res));
      final regInfo = ProductRegistrationInfo.fromJson(sanitizedReg);

      return Success<ProductRegistrationInfo>(regInfo);
    } on Object catch (error, stackTrace) {
      AppLog.error('Unit registration error', error, stackTrace);
      return ResultFailure<ProductRegistrationInfo>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<ProductRegistrationInfo>> updateRegistration({
    required String registrationId,
    required String customerName,
    required String customerPhone,
    String? customerCity,
    String? customerAddress,
    String? invoiceNumber,
    String? sellerName,
    String? sellerPhone,
  }) async {
    try {
      final updateData = <String, dynamic>{
        'customer_name': customerName,
        'customer_phone': customerPhone,
        'customer_city': customerCity ?? '',
        'customer_address': customerAddress ?? '',
        'invoice_number': invoiceNumber,
        'seller_name': sellerName,
        'seller_phone': sellerPhone,
      };

      final res = await _client
          .from('unit_registrations')
          .update(updateData)
          .eq('id', registrationId)
          .select()
          .single();
      return Success<ProductRegistrationInfo>(
        ProductRegistrationInfo.fromJson(sanitizeRegistrationJson(res)),
      );
    } on Object catch (error, stackTrace) {
      return ResultFailure<ProductRegistrationInfo>(_map(error, stackTrace));
    }
  }

  @override
  Future<Result<void>> deleteRegistration(String registrationId) async {
    try {
      // Callers pass the registration primary key, never a barcode.
      // A denied or missing row must produce a failure, not a local deletion.
      await _client
          .from('unit_registrations')
          .delete()
          .eq('id', registrationId.trim())
          .select('id')
          .single();
      return const Success<void>(null);
    } on Object catch (error, stackTrace) {
      return ResultFailure<void>(_map(error, stackTrace));
    }
  }

  AppFailure _map(Object error, StackTrace stackTrace) {
    AppLog.error('Product registration repository operation failed', error, stackTrace);
    if (error is PostgrestException) {
      if (error.code == '42501' || error.code == 'P0001') {
        return PermissionFailure(cause: error, stackTrace: stackTrace);
      }
      return ServerFailure(cause: error, stackTrace: stackTrace);
    }
    if (error is SocketException || error is HttpException) {
      return NetworkFailure(cause: error, stackTrace: stackTrace);
    }
    return UnexpectedFailure(cause: error, stackTrace: stackTrace);
  }
}

/// The application-wide [ProductRegistrationRepository].
@Riverpod(keepAlive: true)
ProductRegistrationRepository productRegistrationRepository(Ref<ProductRegistrationRepository> ref) {
  final session = ref.watch(sessionControllerProvider).valueOrNull;
  return SupabaseProductRegistrationRepository(
    ref.watch(supabaseClientProvider),
    viewer: session is SessionSignedIn ? session.profile : null,
  );
}
