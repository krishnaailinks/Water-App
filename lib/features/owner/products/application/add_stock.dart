import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../../data/repositories/supabase_product_repository.dart';
import '../../../../data/supabase/supabase_providers.dart';
import '../../../../domain/models/paged_result.dart';
import '../../../../domain/models/product.dart';
import '../../../../domain/models/product_query.dart';

/// Independent of the filters and pagination on the underlying owner list.
final stockCandidatesProvider = FutureProvider.autoDispose
    .family<PagedResult<Product>, ProductQuery>((ref, query) async {
  final result = await ref.watch(productRepositoryProvider).fetchPage(query);
  return result.fold(
      onSuccess: (page) => page, onFailure: (error) => throw error);
});

typedef StockReceipt = ({int stock, List<String> labels});

/// Identifies a single addition. Keep this object after a timeout so a retry
/// replays the same transaction, even if the first response was lost.
class StockAddition {
  StockAddition({
    required this.productId,
    required this.batch,
    required this.quantity,
  }) : requestId = const Uuid().v4();

  final String productId;
  final String batch;
  final int quantity;
  final String requestId;

  static bool validBatch(String text, String productCode) {
    final code = text.trim();
    return code.isNotEmpty &&
        (code == productCode ||
            RegExp(r'^[A-Za-z0-9][A-Za-z0-9._/-]{0,63}$').hasMatch(code));
  }

  static int? validQuantity(String text) {
    if (!RegExp(r'^\d+$').hasMatch(text.trim())) return null;
    final amount = int.tryParse(text.trim(), radix: 10);
    return amount != null && amount >= 1 && amount <= 1000 ? amount : null;
  }
}

final addStockProvider = Provider((ref) {
  final client = ref.watch(supabaseClientProvider);
  return (StockAddition request) async {
    final result = await client.rpc<Map<String, dynamic>>(
      'add_product_stock',
      params: {
        'p_product_id': request.productId,
        'p_batch_code': request.batch,
        'p_quantity': request.quantity,
        'p_request_id': request.requestId,
      },
    ).timeout(const Duration(seconds: 30));
    final labels = List<String>.from(result['labels'] as List);
    if (labels.length != request.quantity ||
        labels.isEmpty ||
        labels.first != result['first_code'] ||
        labels.last != result['last_code'] ||
        labels.toSet().length != labels.length ||
        labels.any((code) => code.trim().isEmpty)) {
      throw const FormatException('Unexpected stock receipt');
    }
    return (stock: result['stock_quantity'] as int, labels: labels);
  };
});
