import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/extensions/build_context_x.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/app_snackbar.dart';
import '../../../../core/errors/failure_presentation.dart';
import '../../../../data/repositories/supabase_product_registration_repository.dart';
import '../../../../domain/models/product_lookup.dart';

/// Screen for registering a physical RO machine unit by serial number (MWS-SN).
///
/// The scanner tab can prefill [initialSerial]. Opening the scanner from
/// this form returns a serial to the existing form, preserving other entries.
class ProductRegistrationScreen extends ConsumerStatefulWidget {
  /// Creates product registration screen.
  const ProductRegistrationScreen({
    super.key,
    this.initialSerial,
  });

  /// Pre-filled unit serial number (MWS-SN), typically from a QR scan.
  final String? initialSerial;

  @override
  ConsumerState<ProductRegistrationScreen> createState() =>
      _ProductRegistrationScreenState();
}

class _ProductRegistrationScreenState
    extends ConsumerState<ProductRegistrationScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _serialController;
  final _sellerNameController = TextEditingController();
  final _sellerPhoneController = TextEditingController();
  final _customerNameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _cityController = TextEditingController();
  final _addressController = TextEditingController();
  final _invoiceController = TextEditingController();
  DateTime _installationDate = DateTime.now();

  int _lookupId = 0;
  bool _isSearching = false;
  bool _isSubmitting = false;
  ProductLookup? _foundUnit;
  String? _searchError;

  @override
  void initState() {
    super.initState();
    _serialController = TextEditingController(text: widget.initialSerial ?? '');
    if (widget.initialSerial != null &&
        widget.initialSerial!.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _lookupUnit(_serialController.text);
      });
    }
  }

  @override
  void dispose() {
    _serialController.dispose();
    _sellerNameController.dispose();
    _sellerPhoneController.dispose();
    _customerNameController.dispose();
    _phoneController.dispose();
    _cityController.dispose();
    _addressController.dispose();
    _invoiceController.dispose();
    super.dispose();
  }

  // A late response for a previous scan must never attach the form to
  // a different physical unit, even when the customer retypes the same code.
  void _serialEdited(String _) {
    _lookupId++;
    if (_foundUnit != null || _isSearching || _searchError != null) {
      setState(() {
        _isSearching = false;
        _foundUnit = null;
        _searchError = null;
      });
    }
  }

  Future<void> _lookupUnit(String serial) async {
    final clean = serial.trim().toUpperCase();
    if (clean.isEmpty || _isSubmitting) return;
    final requestId = ++_lookupId;

    setState(() {
      _isSearching = true;
      _searchError = null;
      _foundUnit = null;
    });

    final repository = ref.read(productRegistrationRepositoryProvider);
    final result = await repository.findProductByBarcode(clean);

    if (!mounted || requestId != _lookupId) return;

    result.fold(
      onSuccess: (unit) {
        setState(() {
          _isSearching = false;
          if (unit != null) {
            _foundUnit = unit;
          } else {
            _foundUnit = null;
            _searchError = 'No matching product found for: $clean';
          }
        });
      },
      onFailure: (failure) {
        setState(() {
          _isSearching = false;
          _foundUnit = null;
          _searchError = 'Failed to find product: ${failure.message(context.l10n)}';
        });
      },
    );
  }

  Future<void> _selectInstallationDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _installationDate,
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
    );
    if (mounted && picked != null) {
      setState(() {
        _installationDate = picked;
      });
    }
  }

  Future<void> _submitRegistration() async {
    if (_isSubmitting || _isSearching) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final unit = _foundUnit;
    if (unit == null) {
      AppSnackbar.error(
          context, 'Please scan or enter a valid serial number first.');
      return;
    }

    if (unit.registration != null || unit.status == 'registered') {
      AppSnackbar.error(context, 'This unit is already registered!');
      return;
    }

    setState(() => _isSubmitting = true);

    final repository = ref.read(productRegistrationRepositoryProvider);
    final result = await repository.registerUnit(
      unitId: unit.unitId,
      customerName: _customerNameController.text.trim(),
      customerPhone: _phoneController.text.trim(),
      customerCity: _cityController.text.trim().isEmpty
          ? null
          : _cityController.text.trim(),
      customerAddress: _addressController.text.trim().isEmpty
          ? null
          : _addressController.text.trim(),
      sellerName: _sellerNameController.text.trim().isEmpty
          ? null
          : _sellerNameController.text.trim(),
      sellerPhone: _sellerPhoneController.text.trim().isEmpty
          ? null
          : _sellerPhoneController.text.trim(),
      purchaseDate: _installationDate,
      installationDate: _installationDate,
      warrantyMonths: unit.defaultWarrantyMonths ?? 12,
      invoiceNumber: _invoiceController.text.trim().isEmpty
          ? null
          : _invoiceController.text.trim(),
    );

    if (!mounted) return;
    setState(() => _isSubmitting = false);

    result.fold(
      onSuccess: (regInfo) {
        AppSnackbar.success(
          context,
          'Unit ${unit.serialNumber} registered for ${regInfo.customerName}!',
        );
        context.pop();
      },
      onFailure: (failure) {
        AppSnackbar.error(
          context,
          'Registration failed: ${failure.message(context.l10n)}',
        );
      },
    );
  }

  /// Opens the dedicated serial-scanner route.
  Future<void> _openSerialScanner() async {
    final serial = await context.push<String>(AppRoutes.serialScanRegister);
    if (!mounted || serial == null || serial.trim().isEmpty) return;
    _serialController.text = serial;
    await _lookupUnit(serial);
  }

  @override
  Widget build(BuildContext context) {
    final registration = _foundUnit?.registration;
    final isAlreadyRegistered = registration != null || _foundUnit?.status == 'registered';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Register Product Unit'),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(Spacing.x4),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // ── Step 1: Scan or enter the physical unit serial ─────────────
              AppCard(
                child: Padding(
                  padding: const EdgeInsets.all(Spacing.x4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          const Icon(
                            Icons.qr_code_2_rounded,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: Spacing.x2),
                          Text(
                            'Step 1 — Physical Unit',
                            style: context.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: Spacing.x1),
                      Text(
                        'Scan the QR code on the unit/box or type the serial manually.',
                        style: context.textTheme.bodySmall?.copyWith(
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: Spacing.x3),

                      // Primary action: scan button
                      AppButton(
                        label: 'Scan Physical Unit QR',
                        icon: Icons.qr_code_scanner_rounded,
                        onPressed: _isSearching || _isSubmitting ? null : _openSerialScanner,
                      ),

                      const SizedBox(height: Spacing.x3),

                      // Manual serial entry
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(
                            child: TextFormField(
                              controller: _serialController,
                              enabled: !_isSubmitting,
                              onChanged: _serialEdited,
                              textCapitalization: TextCapitalization.characters,
                              decoration: const InputDecoration(
                                labelText: 'Physical Unit Serial (MWS-SN-...)',
                                hintText: 'e.g. MWS-SN-DOM-001001-K',
                                prefixIcon: Icon(
                                    Icons.confirmation_number_outlined),
                              ),
                              validator: (value) {
                                if (value == null || value.trim().isEmpty) {
                                  return 'Serial number is required';
                                }
                                return null;
                              },
                            ),
                          ),
                          const SizedBox(width: Spacing.x2),
                          // Search/verify button
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: IconButton.filled(
                              style: IconButton.styleFrom(
                                backgroundColor: AppColors.primary,
                                foregroundColor: Colors.white,
                              ),
                              onPressed: _isSearching || _isSubmitting
                                  ? null
                                  : () =>
                                      _lookupUnit(_serialController.text),
                              icon: _isSearching
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Icon(Icons.search_rounded, color: Colors.white),
                              tooltip: 'Look up serial',
                            ),
                          ),
                        ],
                      ),

                      if (_searchError != null) ...<Widget>[
                        const SizedBox(height: Spacing.x2),
                        Container(
                          padding: const EdgeInsets.all(Spacing.x3),
                          decoration: BoxDecoration(
                            color: AppColors.danger.withOpacity(0.08),
                            borderRadius: AppRadius.cardAll,
                            border: Border.all(
                                color: AppColors.danger.withOpacity(0.3)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              const Icon(Icons.error_outline_rounded,
                                  color: AppColors.danger, size: 18),
                              const SizedBox(width: Spacing.x2),
                              Expanded(
                                child: Text(
                                  _searchError!,
                                  style: context.textTheme.bodySmall?.copyWith(
                                    color: AppColors.danger,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),

              // ── Resolved physical unit details ──────────────────────────────
              if (_foundUnit != null) ...<Widget>[
                const SizedBox(height: Spacing.x4),
                AppCard(
                  child: Padding(
                    padding: const EdgeInsets.all(Spacing.x4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: AppColors.primary.withOpacity(0.1),
                                borderRadius: AppRadius.cardAll,
                              ),
                              child: const Icon(
                                Icons.water_drop_outlined,
                                color: AppColors.primary,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: Spacing.x3),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    _foundUnit!.productName,
                                    style: context.textTheme.titleSmall
                                        ?.copyWith(
                                            fontWeight: FontWeight.bold),
                                  ),
                                  Text(
                                    _foundUnit!.modelNumber != null
                                        ? 'Model: ${_foundUnit!.modelNumber}'
                                        : 'Standard RO',
                                    style: context.textTheme.bodySmall
                                        ?.copyWith(color: AppColors.textSecondary),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: Spacing.x2, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.green.shade50,
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: Colors.green.shade200),
                              ),
                              child: Text(
                                'Found',
                                style: context.textTheme.labelSmall?.copyWith(
                                  color: Colors.green.shade800,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Spacing.x3),
                        const Divider(),
                        const SizedBox(height: Spacing.x2),
                        _InfoRow(
                          label: 'Serial Number',
                          value: _foundUnit!.serialNumber,
                          icon: Icons.confirmation_number_outlined,
                        ),
                        const SizedBox(height: Spacing.x2),
                        _InfoRow(
                          label: 'Default Warranty',
                          value:
                              '${_foundUnit!.defaultWarrantyMonths ?? 12} months',
                          icon: Icons.verified_outlined,
                        ),
                      ],
                    ),
                  ),
                ),
              ],

              // ── Already registered warning ──────────────────────────────────
              if (isAlreadyRegistered) ...<Widget>[
                const SizedBox(height: Spacing.x4),
                Container(
                  padding: const EdgeInsets.all(Spacing.x4),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade50,
                    borderRadius: AppRadius.cardAll,
                    border: Border.all(color: Colors.amber.shade300),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          const Icon(Icons.warning_amber_rounded,
                              color: Colors.amber),
                          const SizedBox(width: Spacing.x2),
                          Text(
                            'Unit Already Registered',
                            style: context.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: Colors.amber.shade900,
                            ),
                          ),
                        ],
                      ),
                      if (registration != null) ...<Widget>[
                        const SizedBox(height: Spacing.x2),
                        Text(
                          'Registered to: ${registration.customerName}',
                          style: context.textTheme.bodyMedium,
                        ),
                        Text(
                          'Phone: ${registration.customerPhone}',
                          style: context.textTheme.bodySmall
                              ?.copyWith(color: Colors.grey.shade700),
                        ),
                        Text(
                          'Date: ${registration.installationDate.day}/${registration.installationDate.month}/${registration.installationDate.year}',
                          style: context.textTheme.bodySmall
                              ?.copyWith(color: Colors.grey.shade700),
                        ),
                      ],
                    ],
                  ),
                ),
              ],

              // ── Retailer / Wholesaler Details & Customer Details ───────────
              if (!isAlreadyRegistered) ...<Widget>[
                const SizedBox(height: Spacing.x4),

                // Retailer / Wholesaler Card (Seller Information)
                AppCard(
                  child: Padding(
                    padding: const EdgeInsets.all(Spacing.x4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            const Icon(
                              Icons.storefront_outlined,
                              color: AppColors.primary,
                            ),
                            const SizedBox(width: Spacing.x2),
                            Text(
                              'Retailer / Wholesaler Details',
                              style: context.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Spacing.x1),
                        Text(
                          'Information of retailer, wholesaler or distributor (optional).',
                          style: context.textTheme.bodySmall?.copyWith(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: Spacing.x3),
                        TextFormField(
                          controller: _sellerNameController,
                          decoration: const InputDecoration(
                            labelText: 'Retailer / Wholesaler Name',
                            hintText: 'Shop / Dealer / Wholesaler Name',
                            prefixIcon: Icon(Icons.store_outlined),
                          ),
                          textCapitalization: TextCapitalization.words,
                        ),
                        const SizedBox(height: Spacing.x3),
                        TextFormField(
                          controller: _sellerPhoneController,
                          keyboardType: TextInputType.phone,
                          decoration: const InputDecoration(
                            labelText: 'Retailer / Wholesaler Mobile',
                            hintText: '10-digit mobile number',
                            prefixIcon: Icon(Icons.phone_android_outlined),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: Spacing.x4),

                // Customer Information Card
                AppCard(
                  child: Padding(
                    padding: const EdgeInsets.all(Spacing.x4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            const Icon(Icons.person_outline,
                                color: AppColors.primary),
                            const SizedBox(width: Spacing.x2),
                            Text(
                              'Step 2 — Customer Information',
                              style: context.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Spacing.x3),
                        TextFormField(
                          controller: _customerNameController,
                          decoration: const InputDecoration(
                            labelText: 'Customer Name',
                            hintText: 'Full name',
                            prefixIcon: Icon(Icons.person_outline),
                          ),
                          validator: (value) {
                            if (value == null || value.trim().isEmpty) {
                              return 'Customer name is required';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: Spacing.x3),
                        TextFormField(
                          controller: _phoneController,
                          keyboardType: TextInputType.phone,
                          decoration: const InputDecoration(
                            labelText: 'Contact Mobile',
                            hintText: '10-digit mobile number',
                            prefixIcon: Icon(Icons.phone_outlined),
                          ),
                          validator: (value) {
                            if (value == null || value.trim().length < 10) {
                              return 'Valid 10-digit mobile number required';
                            }
                            return null;
                          },
                        ),
                        const SizedBox(height: Spacing.x3),
                        TextFormField(
                          controller: _cityController,
                          decoration: const InputDecoration(
                            labelText: 'City / Town',
                            hintText: 'e.g. Botad, Ahmedabad',
                            prefixIcon:
                                Icon(Icons.location_city_outlined),
                          ),
                        ),
                        const SizedBox(height: Spacing.x3),
                        TextFormField(
                          controller: _addressController,
                          maxLines: 2,
                          decoration: const InputDecoration(
                            labelText: 'Installation Address',
                            hintText: 'Area, Street, Pincode',
                            prefixIcon:
                                Icon(Icons.location_on_outlined),
                          ),
                        ),
                        const SizedBox(height: Spacing.x3),
                        TextFormField(
                          controller: _invoiceController,
                          decoration: const InputDecoration(
                            labelText: 'Invoice / Bill Number',
                            hintText: 'e.g. INV-99382',
                            prefixIcon:
                                Icon(Icons.receipt_long_outlined),
                          ),
                        ),
                        const SizedBox(height: Spacing.x3),
                        InkWell(
                          onTap: _selectInstallationDate,
                          borderRadius: AppRadius.cardAll,
                          child: InputDecorator(
                            decoration: const InputDecoration(
                              labelText: 'Installation Date',
                              prefixIcon:
                                  Icon(Icons.calendar_today_outlined),
                            ),
                            child: Text(
                              '${_installationDate.day}/${_installationDate.month}/${_installationDate.year}',
                              style: context.textTheme.bodyMedium,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: Spacing.x6),
                AppButton(
                  label: 'Register Product Unit',
                  isLoading: _isSubmitting,
                  onPressed: (_isSubmitting || _foundUnit == null)
                      ? null
                      : _submitRegistration,
                ),
                const SizedBox(height: Spacing.x4),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A small label + value row for the unit details card.
class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.value,
    required this.icon,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(icon, size: 16, color: AppColors.textSecondary),
        const SizedBox(width: Spacing.x2),
        Text(
          '$label: ',
          style: context.textTheme.bodySmall
              ?.copyWith(color: AppColors.textSecondary),
        ),
        Expanded(
          child: Text(
            value,
            style: context.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: AppColors.ink,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}
