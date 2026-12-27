import 'package:supabase_flutter/supabase_flutter.dart';

/// The project caps a response at 1,000 rows. Page by the unique, immutable
/// code so a product name edit cannot move a row between requests.
Future<PostgrestList> readCataloguePages(
  PostgrestFilterBuilder<PostgrestList> query, {
  void Function()? checkAccess,
}) async {
  const pageSize = 500;
  final rows = <Map<String, dynamic>>[];
  String? cursor;
  while (true) {
    checkAccess?.call();
    final request = cursor == null ? query : query.gt('product_code', cursor);
    final page =
        await request.order('product_code', ascending: true).limit(pageSize);
    checkAccess?.call();
    rows.addAll(page);
    if (page.length < pageSize) break;
    final next = page.last['product_code'] as String;
    if (next == cursor) throw StateError('Catalogue cursor did not advance.');
    cursor = next;
  }

  rows.sort((a, b) {
    final name = (a['name'] as String).compareTo(b['name'] as String);
    return name != 0
        ? name
        : (a['product_code'] as String).compareTo(b['product_code'] as String);
  });
  return rows;
}
