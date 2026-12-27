import '../../core/router/app_routes.dart';
import '../../domain/enums/user_role.dart';
import '../shared/dealer/domain/dealer_experience.dart';

const DealerExperience retailerExperience = DealerExperience(
  role: UserRole.retailer,
  catalogueRoute: AppRoutes.retailerCatalogue,
  scanRoute: AppRoutes.retailerScan,
  savedRoute: AppRoutes.retailerSaved,
  accountRoute: AppRoutes.retailerAccount,
  passwordRoute: AppRoutes.retailerPassword,
  productRoute: AppRoutes.retailerProduct,
  quotation: _quotation,
);

/// The sheet a retailer hands to the customer standing in the shop.
///
/// It is read by someone who is buying one machine, not by a trade buyer
/// working from a price list, so it says what the figures cover and how long
/// they hold rather than talking about freight and order terms.
///
/// The validity note names no number of days. Nobody has set that policy, and a
/// period invented here would be quoted back at the client by a customer.
const QuotationStyle _quotation = QuotationStyle(
  documentTitle: 'Quotation',
  notes: <String>[
    'Each line is quoted for one unit. Quantities, taxes, delivery and '
        'installation charges are to be confirmed before an order is placed.',
    'Validity: the prices above hold on the date shown at the top of this '
        'quotation. Please confirm them with us before placing an order.',
  ],
);
