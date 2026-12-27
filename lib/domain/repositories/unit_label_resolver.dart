import '../../core/errors/result.dart';

/// A public label and occupancy flag. Never include the registered customer's
/// details in a list used to disambiguate partial input.
class UnitLabel {
  final String serial;
  final String productCode;
  final String productName;
  final bool registered;

  const UnitLabel({
    required this.serial,
    required this.productCode,
    required this.productName,
    required this.registered,
  });

  factory UnitLabel.fromJson(Map<String, dynamic> data) {
    final serial = (data['serial_number'] as String).trim().toUpperCase();
    if (serial.isEmpty) throw const FormatException('Empty unit serial');
    return UnitLabel(
      serial: serial,
      productCode: data['product_code'] as String,
      productName: data['product_name'] as String,
      registered: data['registered'] as bool,
    );
  }
}

/// Optional capability for repositories that support batch and suffix search.
abstract interface class UnitLabelResolver {
  Future<Result<List<UnitLabel>>> resolveUnitLabels(String input);
}
