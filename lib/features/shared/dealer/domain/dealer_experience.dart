import 'package:flutter/foundation.dart';

import '../../../../domain/enums/user_role.dart';

/// Role-specific navigation and quotation terms. All prices on these
/// routes are public customer prices.
@immutable
class DealerExperience {
  /// Creates the configuration for one dealer role.
  const DealerExperience({
    required this.role,
    required this.catalogueRoute,
    required this.scanRoute,
    required this.savedRoute,
    required this.accountRoute,
    required this.passwordRoute,
    required this.productRoute,
    required this.quotation,
  });

  /// Which role this configuration serves.
  ///
  /// Carried so a test can assert that the screen it pumped is the one it meant
  /// to pump; nothing in the running app branches on it.
  final UserRole role;

  /// Path of the catalogue tab.
  final String catalogueRoute;

  /// Path of the scanner tab.
  final String scanRoute;

  /// Path of the saved-list tab.
  final String savedRoute;

  /// Path of the account tab.
  final String accountRoute;

  /// Path of the change-password screen under the account tab.
  final String passwordRoute;

  /// Builds the path of the product screen for a printed product code.
  final String Function(String productCode) productRoute;

  /// The wording of the quotation this role exports.
  final QuotationStyle quotation;
}

/// The wording that turns a saved list into one role's document.
///
/// The layout — letterhead, table, total, notes — is identical for both roles
/// and lives in the builder. Only the sentences below the total change, because
/// only the reader changes: a wholesaler's sheet goes to a trade buyer, and a
/// retailer's goes to the person who will use the machine.
@immutable
class QuotationStyle {
  /// Creates a document style.
  const QuotationStyle({required this.documentTitle, required this.notes});

  /// The heading beside the date, and the word in the running header.
  final String documentTitle;

  /// The paragraphs printed in the box under the total, in order.
  final List<String> notes;
}
