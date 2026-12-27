# Mobile API configuration

The app uses the Supabase client for Auth, PostgREST, database functions and Storage. The endpoint can be an AWS-hosted Supabase gateway behind HTTPS. Use the root origin without a trailing slash or path. The website API and the Android application database are separate services.

Copy the matching example file to `dev.json` or `prod.json` in this directory. Both local files are ignored by Git. Use separate endpoints and separate accounts for testing. The example production hostname is reserved and cannot pass release checks.

| Setting | Purpose |
| --- | --- |
| APP_FLAVOR | Match the selected Android flavor, dev or prod |
| SUPABASE_URL | The verified mobile gateway origin |
| SUPABASE_ANON_KEY | Only the public publishable or anon key from that gateway |
| SENTRY_DSN | Optional client crash reporting DSN. Leave empty to disable |
| SENTRY_RELEASE | Android application ID for crash reporting |

For development only, Android allows HTTP on the emulator host or loopback. The Android production build needs HTTPS. Do not add database passwords, signing credentials, service keys or WhatsApp credentials to any Dart configuration.

The deployment owner must verify the endpoint against the restored data. The release script checks the bundled hostname and public key type. It cannot certify that a separate server has all customer data.
