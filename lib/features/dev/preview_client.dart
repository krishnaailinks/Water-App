import 'package:http/http.dart' as http;

/// Restricts the camera test APK when the user opts into the online app.
/// In particular, a normal product scan can otherwise dispatch inventory.
class PreviewClient extends http.BaseClient {
  PreviewClient(this._inner, this._backend);

  final http.Client _inner;
  final Uri _backend;

  static const _readFunctions = {
    'lookup_product_by_barcode',
    'get_warranty_claim_details',
    'top_scanned_products',
    'dealer_counts',
    'dealer_activity',
    'recent_dealer_activity',
    'dealer_email',
    'fetch_product_qr_labels',
  };

  bool _allowed(http.BaseRequest request) {
    final uri = request.url;
    if (uri.origin != _backend.origin || uri.scheme != 'https') return false;
    final path = uri.path;
    final read = request.method == 'GET' || request.method == 'HEAD';
    final post = request.method == 'POST';
    if (path.startsWith('/rest/v1/rpc/')) {
      return (read || post) &&
          _readFunctions.contains(path.substring('/rest/v1/rpc/'.length));
    }
    if (read) {
      return path.startsWith('/rest/v1/') ||
          path.startsWith('/storage/v1/') ||
          path == '/auth/v1/user';
    }
    if (!post) return false;
    if (path == '/auth/v1/token') {
      return const {'password', 'refresh_token'}
          .contains(uri.queryParameters['grant_type']);
    }
    if (path == '/auth/v1/logout') {
      return uri.queryParameters['scope'] == 'local';
    }
    // A short-lived download URL lets the existing image widgets read files.
    return path.startsWith('/storage/v1/object/sign/');
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (!_allowed(request)) {
      throw http.ClientException(
          'Read-only camera test. Changes are disabled.');
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
