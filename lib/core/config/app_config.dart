import 'dart:ui';

/// Fixed, non-secret facts about the client and the app shell.
abstract final class AppConfig {
  /// Legal name of the client, used in copy that is not localised per screen.
  static const String companyName = 'Maruti Water Solution';

  /// Client website, shown on the login screen footer.
  static const String websiteUrl = 'https://marutiwatersolution.com/';

  /// Number used by the "Contact us on WhatsApp" action, in international
  /// format without spaces or a leading plus.
  static const String supportWhatsAppNumber = '919081646467';

  /// Locale the app starts in. Gujarati is opt-in through device settings.
  static const Locale defaultLocale = Locale('en');

  /// Locales with a complete translation.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('gu'),
  ];

  /// State pre-filled on the sign-up form, matching the database default.
  static const String defaultState = 'Gujarat';

  /// Town shown under the company name in the brand lockup.
  static const String companyLocation = 'Botad, Gujarat';

  /// Keep in sync with the Play version in pubspec.yaml.
  static const String appVersion = '1.0.4+7';

  /// Minimum password length accepted at sign-up.
  static const int minPasswordLength = 8;
}
