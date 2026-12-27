# Open in Android Studio

1. Install the Flutter SDK, the Flutter and Dart plugins, JDK 21 and Android SDK 36. The source was checked with Flutter 3.50.3 and Dart 3.14.3.
2. Open the project folder containing `pubspec.yaml` in Android Studio. Run `flutter doctor -v`, then `flutter pub get --enforce-lockfile`.
3. Configure a separate development database with the current schema. Copy `config/dev.json.example` to `config/dev.json` and supply the development endpoint and public client key. See [configuration](config/README.md).
4. Start the emulator or connect a phone. Select **Maruti Water Dev** and run it. This build has its own application ID. Sign in with an account provisioned on the development server.

From a terminal at the project root, the equivalent command is

```sh
flutter run --flavor dev --target lib/main.dart --dart-define-from-file=config/dev.json
```

Keep development accounts, photos and messages separate from production. On a physical device use the staging server's HTTPS address. An emulator's host alias points to the machine running the emulator.
