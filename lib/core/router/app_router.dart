import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../domain/enums/account_status.dart';
import '../../domain/enums/complaint_category.dart';
import '../../domain/enums/user_role.dart';
import '../../domain/models/profile.dart';
import '../../features/auth/application/session_controller.dart';
import '../../features/auth/presentation/account_blocked_screen.dart';
import '../../features/auth/presentation/login_screen.dart';
import '../../features/auth/presentation/pending_approval_screen.dart';
import '../../features/auth/presentation/signup_screen.dart';
import '../../features/auth/presentation/splash_screen.dart';
import '../../features/dev/presentation/components_gallery_screen.dart';
import '../../features/complaints/presentation/screens/complaint_detail_screen.dart';
import '../../features/complaints/presentation/screens/create_complaint_screen.dart';
import '../../features/complaints/presentation/screens/user_complaints_screen.dart';
import '../../features/owner/banners/presentation/manage_banners_screen.dart';
import '../../features/owner/complaints/presentation/screens/owner_complaint_detail_screen.dart';

import '../../features/owner/complaints/presentation/screens/owner_complaints_screen.dart';
import '../../features/owner/dashboard/presentation/dashboard_screen.dart';
import '../../features/owner/dealers/presentation/approval_queue_screen.dart';
import '../../features/owner/dealers/presentation/dealer_detail_screen.dart';
import '../../features/owner/dealers/presentation/dealers_screen.dart';

import '../../features/owner/more/presentation/more_screen.dart';
import '../../features/owner/presentation/owner_shell.dart';
import '../../features/owner/print_labels/presentation/print_labels_page.dart';
import '../../features/owner/products/presentation/product_detail_screen.dart';
import '../../features/owner/products/presentation/product_form_screen.dart';
import '../../features/owner/products/presentation/product_list_screen.dart';
import '../../features/owner/settings/presentation/business_details_screen.dart';
import '../../features/owner/settings/presentation/change_password_screen.dart';
import '../../features/owner/settings/presentation/owner_profile_screen.dart';
import '../../features/retailer/retailer_experience.dart';
import '../../features/shared/dealer/domain/dealer_experience.dart';
import '../../features/shared/dealer/presentation/account_screen.dart';
import '../../features/shared/dealer/presentation/catalogue_screen.dart';
import '../../features/shared/dealer/presentation/change_password_screen.dart';
import '../../features/shared/dealer/presentation/dealer_shell.dart';
import '../../features/shared/dealer/presentation/product_detail_screen.dart';
import '../../features/shared/dealer/presentation/saved_screen.dart';
import '../../features/shared/scanner/presentation/scanner_screen.dart';
import '../../features/shared/unit/presentation/product_registration_screen.dart';
import '../../features/shared/unit/presentation/unit_detail_screen.dart';
import '../../features/shared/unit/presentation/user_claims_screen.dart';
import '../../features/shared/unit/presentation/user_registrations_screen.dart';
import '../../features/shared/unit/presentation/warranty_claim_screen.dart';
import '../../features/wholesaler/wholesaler_experience.dart';
import '../../features/owner/claims/presentation/admin_claim_detail_screen.dart';
import '../../features/owner/claims/presentation/admin_claims_screen.dart';
import '../../features/owner/registrations/presentation/admin_registrations_screen.dart';
import 'app_routes.dart';
import 'router_refresh_notifier.dart';

part 'app_router.g.dart';

// GoRouter manages branch and root navigator keys dynamically to prevent
// Flutter keyReservation assertion collisions when providers rebuild.

/// The application router.
///
/// Access is decided in one place, [_redirect], which runs on every navigation.
/// Screens therefore never check a role themselves, and a status change that
/// arrives mid-session moves the user immediately, because the session provider
/// notifies the refresh listenable.
///
/// None of this is a security boundary. It decides what to show; row level
/// security decides what can be read.
@Riverpod(keepAlive: true)
GoRouter appRouter(Ref<GoRouter> ref) {
  final refreshNotifier = RouterRefreshNotifier();

  ref.listen<AsyncValue<SessionState>>(
    sessionControllerProvider,
    (AsyncValue<SessionState>? previous, AsyncValue<SessionState> next) {
      refreshNotifier.refresh();
    },
  );
  ref.onDispose(refreshNotifier.dispose);

  return GoRouter(
    initialLocation: AppRoutes.splash,
    refreshListenable: refreshNotifier,
    // Pass the full Uri so redirect can read both the path and query
    // parameters (such as ?from=) without string-matching the location.
    redirect: (BuildContext context, GoRouterState state) =>
        _redirect(ref, state.uri),
    routes: <RouteBase>[
      GoRoute(path: AppRoutes.splash, builder: (_, __) => const SplashScreen()),
      GoRoute(path: AppRoutes.login, builder: (_, __) => const LoginScreen()),
      GoRoute(path: AppRoutes.signup, builder: (_, __) => const SignupScreen()),
      GoRoute(
        path: AppRoutes.pending,
        builder: (_, __) => const PendingApprovalScreen(),
      ),
      GoRoute(
        path: AppRoutes.rejected,
        builder: (_, __) =>
            const AccountBlockedScreen(reason: BlockedReason.rejected),
      ),
      GoRoute(
        path: AppRoutes.suspended,
        builder: (_, __) =>
            const AccountBlockedScreen(reason: BlockedReason.suspended),
      ),
      // Complaint routes for authenticated dealers
      GoRoute(
        path: AppRoutes.complaints,
        builder: (_, __) => const UserComplaintsScreen(),
      ),
      GoRoute(
        path: AppRoutes.createComplaint,
        builder: (BuildContext context, GoRouterState state) {
          final categoryStr = state.uri.queryParameters['category'];
          ComplaintCategory? category;
          if (categoryStr != null) {
            category = ComplaintCategory.values.firstWhere(
              (c) => c.name == categoryStr || c.value == categoryStr,
              orElse: () => ComplaintCategory.productIssue,
            );
          }
          return CreateComplaintScreen(
            initialUnitId: state.uri.queryParameters['unitId'],
            initialReference: state.uri.queryParameters['reference'],
            initialCategory: category,
          );
        },
      ),
      GoRoute(
        path: '/complaint/:id',
        builder: (BuildContext context, GoRouterState state) =>
            ComplaintDetailScreen(
          complaintId: state.pathParameters['id']!,
        ),
      ),
      // Owner Complaint Management routes
      GoRoute(
        path: AppRoutes.ownerComplaints,
        builder: (_, __) => const OwnerComplaintsScreen(),
      ),
      GoRoute(
        path: '/owner/complaints/:id',
        builder: (BuildContext context, GoRouterState state) =>
            OwnerComplaintDetailScreen(
          complaintId: state.pathParameters['id']!,
        ),
      ),
      GoRoute(
        path: '/owner/claims/:id',
        builder: (BuildContext context, GoRouterState state) =>
            AdminWarrantyClaimDetailScreen(
          claimId: state.pathParameters['id']!,
        ),
      ),
      GoRoute(
        path: AppRoutes.ownerPrintLabels,
        builder: (_, __) => const PrintLabelsPage(),
      ),
      GoRoute(
        path: AppRoutes.ownerBanners,
        builder: (_, __) => const ManageBannersScreen(),
      ),
      GoRoute(
        path: AppRoutes.ownerRegistrations,
        builder: (_, __) => const AdminRegistrationsScreen(),
      ),
      GoRoute(
        path: AppRoutes.ownerClaims,
        builder: (_, __) => const AdminWarrantyClaimsScreen(),
      ),

      // The owner area is a four-branch shell. Each branch keeps its own
      // navigation stack, so switching tabs does not lose a scroll position or
      // a half-read dealer record.
      StatefulShellRoute.indexedStack(
        builder: (
          BuildContext context,
          GoRouterState state,
          StatefulNavigationShell navigationShell,
        ) =>
            OwnerShell(navigationShell: navigationShell),
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.owner,
                builder: (_, __) => const DashboardScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.ownerProducts,
                builder: (_, __) => const ProductListScreen(),
                routes: <RouteBase>[
                  GoRoute(
                    path: 'new',
                    builder: (_, __) => const ProductFormScreen(),
                  ),
                  GoRoute(
                    path: ':productId',
                    builder: (BuildContext context, GoRouterState state) =>
                        ProductDetailScreen(
                      productId: state.pathParameters['productId']!,
                    ),
                    routes: <RouteBase>[
                      GoRoute(
                        path: 'edit',
                        builder: (BuildContext context, GoRouterState state) =>
                            ProductFormScreen(
                          productId: state.pathParameters['productId'],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.ownerDealers,
                builder: (_, __) => const DealersScreen(),
                routes: <RouteBase>[
                  // Declared before ':userId' so the literal wins: a dealer id
                  // is a uuid and can never be the word "requests", but
                  // relying on that rather than on order would be fragile.
                  GoRoute(
                    path: 'requests',
                    builder: (_, __) => const ApprovalQueueScreen(),
                  ),
                  GoRoute(
                    path: ':userId',
                    builder: (BuildContext context, GoRouterState state) =>
                        DealerDetailScreen(
                      userId: state.pathParameters['userId']!,
                    ),
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.ownerMore,
                builder: (_, __) => const MoreScreen(),
                routes: <RouteBase>[
                  GoRoute(
                    path: 'profile',
                    builder: (_, __) => const OwnerProfileScreen(),
                  ),
                  GoRoute(
                    path: 'password',
                    builder: (_, __) => const ChangePasswordScreen(),
                  ),
                  GoRoute(
                    path: 'business',
                    builder: (_, __) => const BusinessDetailsScreen(),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),

      // The two dealer areas. Both are built by the same function, because they
      // are the same four screens: only the paths they sit on and the wording
      // those screens carry differ, and a second hand-written copy of this tree
      // would be the first thing to drift out of step.
      _dealerShell(wholesalerExperience),
      _dealerProductRoute(wholesalerExperience),
      _dealerShell(retailerExperience),
      _dealerProductRoute(retailerExperience),
      GoRoute(
        path: AppRoutes.productRegistration,
        builder: (BuildContext context, GoRouterState state) =>
            ProductRegistrationScreen(
          initialSerial: state.uri.queryParameters['serialNumber'],
        ),
      ),
      GoRoute(
        path: AppRoutes.warrantyClaim,
        builder: (BuildContext context, GoRouterState state) =>
            WarrantyClaimScreen(
          initialSerial: state.uri.queryParameters['serialNumber'],
        ),
      ),
      GoRoute(
        path: AppRoutes.userRegistrations,
        builder: (_, __) => const UserRegistrationsScreen(),
      ),
      GoRoute(
        path: AppRoutes.userClaims,
        builder: (_, __) => const UserWarrantyClaimsScreen(),
      ),
      GoRoute(
        path: AppRoutes.serialScanRegister,
        builder: (_, __) => const ScannerScreen(
          mode: ScanMode.registerProduct,
          productRoute: _noOpProductRoute,
        ),
      ),
      GoRoute(
        path: AppRoutes.serialScanClaim,
        builder: (_, __) => const ScannerScreen(
          mode: ScanMode.warrantyClaim,
          productRoute: _noOpProductRoute,
        ),
      ),
      GoRoute(
        path: '/unit/:serial',
        builder: (BuildContext context, GoRouterState state) =>
            UnitDetailScreen(serialNumber: state.pathParameters['serial']!),
      ),
      GoRoute(
        path: AppRoutes.components,
        builder: (_, __) => const ComponentsGalleryScreen(),
      ),
    ],
  );
}

/// The four-branch shell one dealer role lives in.
///
/// Each branch keeps its own navigation stack, so a dealer who scans a product
/// and then checks their saved list comes back to the product they were looking
/// at rather than to a fresh camera.
StatefulShellRoute _dealerShell(DealerExperience experience) {
  return StatefulShellRoute.indexedStack(
    builder: (
      BuildContext context,
      GoRouterState state,
      StatefulNavigationShell navigationShell,
    ) =>
        DealerShell(navigationShell: navigationShell),
    branches: <StatefulShellBranch>[
      StatefulShellBranch(
        routes: <RouteBase>[
          GoRoute(
            path: experience.catalogueRoute,
            builder: (_, __) => CatalogueScreen(experience: experience),
          ),
        ],
      ),
      StatefulShellBranch(
        routes: <RouteBase>[
          GoRoute(
            path: experience.scanRoute,
            builder: (_, __) =>
                ScannerScreen(productRoute: experience.productRoute),
          ),
        ],
      ),
      StatefulShellBranch(
        routes: <RouteBase>[
          GoRoute(
            path: experience.savedRoute,
            builder: (_, __) => SavedScreen(experience: experience),
          ),
        ],
      ),
      StatefulShellBranch(
        routes: <RouteBase>[
          GoRoute(
            path: experience.accountRoute,
            builder: (_, __) => DealerAccountScreen(experience: experience),
            routes: <RouteBase>[
              GoRoute(
                path: 'password',
                builder: (_, __) => const DealerChangePasswordScreen(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

/// Pushed on top of the shell so a product screen can be opened by code.
///
/// Outside the shell on purpose: it covers the whole UI including the
/// navigation bar. A dealer who scanned a label is looking at one product, and
/// the tab bar is not what they need next.
GoRoute _dealerProductRoute(DealerExperience experience) => GoRoute(
      // Encode values only when creating a concrete route. GoRouter needs
      // the literal :code placeholder in the path pattern.
      path: experience.role == UserRole.wholesaler
          ? '/wholesaler/product/:code'
          : '/retailer/product/:code',
      builder: (BuildContext context, GoRouterState state) =>
          DealerProductDetailScreen(
        productCode: state.pathParameters['code']!,
        experience: experience,
      ),
    );

String? _redirect(Ref<GoRouter> ref, Uri uri) {
  final session = ref.read(sessionControllerProvider);
  final path = uri.path.isEmpty ? AppRoutes.splash : uri.path;

  // The gallery is a developer tool reached by typing the path. It is not part
  // of the signed-in experience and is never redirected away from.
  if (path == AppRoutes.components) {
    return null;
  }

  return session.when(
    // Must not skip loading on refresh/reload. After sign-in the previous
    // value is still SessionSignedOut; skipping loading would tell GoRouter
    // to stay on /login (a guest path) and the subsequent SignedIn update
    // can be dropped by AsyncValue's loading→loading notify filter.
    skipLoadingOnRefresh: false,
    skipLoadingOnReload: false,
    // Hold on the splash screen until the restored session has resolved, so no
    // screen belonging to the wrong role is ever shown, even briefly.
    loading: () => path == AppRoutes.splash ? null : AppRoutes.splash,
    error: (Object _, StackTrace __) =>
        path == AppRoutes.splash ? null : AppRoutes.splash,
    data: (SessionState sessionState) => switch (sessionState) {
      SessionSignedOut() => _redirectForSignedOut(uri),
      SessionSignedIn(:final profile) => redirectForProfile(profile, uri),
    },
  );
}

String? _redirectForSignedOut(Uri uri) {
  final path = uri.path.isEmpty ? AppRoutes.splash : uri.path;
  if (path == AppRoutes.splash) {
    return AppRoutes.wholesalerCatalogue;
  }
  if (AppRoutes.isGuestPath(path)) {
    return null;
  }
  return AppRoutes.login;
}

/// Routes a resolved account, including a return from sign-in.
@visibleForTesting
String? redirectForProfile(Profile profile, Uri uri) {
  final fromParam = uri.queryParameters['from'];

  // Two values, not one. `area` is everything this role may reach; `landing`
  // is where they are sent when they are outside it. They differ for a
  // wholesaler, whose area is /wholesaler but whose landing tab is
  // /wholesaler/catalogue — collapsing them into a single prefix would bounce
  // the dealer off /wholesaler/product/<code> straight back to the grid on
  // every scan.
  final (String area, String landing) = switch (profile.role) {
    UserRole.owner => (AppRoutes.owner, AppRoutes.owner),
    UserRole.wholesaler => (
        AppRoutes.wholesaler,
        AppRoutes.wholesalerCatalogue,
      ),
    UserRole.retailer => (
        AppRoutes.retailer,
        AppRoutes.retailerCatalogue,
      ),
  };

  final isDealer =
      profile.role == UserRole.wholesaler || profile.role == UserRole.retailer;

  // Account approval & status redirection
  switch (profile.status) {
    case AccountStatus.pending:
      return uri.path == AppRoutes.pending ? null : AppRoutes.pending;
    case AccountStatus.rejected:
      return uri.path == AppRoutes.rejected ? null : AppRoutes.rejected;
    case AccountStatus.suspended:
      return uri.path == AppRoutes.suspended ? null : AppRoutes.suspended;
    case AccountStatus.approved:
      break;
  }

  // If user is on an account status route but is now approved, send to landing.
  if (uri.path == AppRoutes.pending ||
      uri.path == AppRoutes.rejected ||
      uri.path == AppRoutes.suspended) {
    return landing;
  }

  // Product Registration is disabled for Retailer.
  if (profile.role == UserRole.retailer &&
      (uri.path == AppRoutes.productRegistration ||
          uri.path == AppRoutes.serialScanRegister)) {
    return landing;
  }

  // Warranty claim features are only accessible to approved dealers (wholesalers / retailers).
  final isDealerClaimRoute = uri.path == AppRoutes.warrantyClaim ||
      uri.path == AppRoutes.userClaims ||
      uri.path == AppRoutes.serialScanClaim;

  if (isDealerClaimRoute && !isDealer) {
    return landing;
  }

  // Never interpret a nested, absolute or malformed return URL as a route.
  // Take guest product links into the signed-in dealer's own price view.
  if (uri.path == AppRoutes.login || uri.path == AppRoutes.signup) {
    final from = fromParam == null ? null : Uri.tryParse(fromParam);
    if (from != null &&
        !from.hasScheme &&
        !from.hasAuthority &&
        !from.queryParameters.containsKey('from') &&
        from.path.startsWith('/')) {
      final parts = from.pathSegments;
      if (isDealer &&
          parts.length == 3 &&
          (parts.first == 'wholesaler' || parts.first == 'retailer') &&
          parts[1] == 'product' &&
          parts.last.isNotEmpty) {
        final path = profile.role == UserRole.retailer
            ? AppRoutes.retailerProduct(parts.last)
            : AppRoutes.wholesalerProduct(parts.last);
        return from.queryParameters['autoEnquire'] == 'true'
            ? '$path?autoEnquire=true'
            : path;
      }
      if (from.path == AppRoutes.complaints) return AppRoutes.complaints;
    }
  }

  if (uri.path == landing ||
      uri.path.startsWith('$area/') ||
      uri.path == AppRoutes.complaints ||
      uri.path.startsWith('/complaint/') ||
      uri.path.startsWith('/unit/') ||
      uri.path == AppRoutes.warrantyClaim ||
      uri.path == AppRoutes.userRegistrations ||
      uri.path == AppRoutes.userClaims ||
      uri.path == AppRoutes.serialScanRegister ||
      uri.path == AppRoutes.serialScanClaim) {
    return null;
  }
  return landing;
}

/// A no-op product route used by serial-scan mode scanners.
String _noOpProductRoute(String _) => '';
