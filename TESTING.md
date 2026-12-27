# Release testing

Use synthetic records on an isolated server, with outbound messages disabled. From the project root run

```sh
flutter pub get --enforce-lockfile
dart analyze lib test
flutter test --no-pub --concurrency=1
python3 -m unittest discover -s scripts -p 'test_*.py'
npm install --prefix supabase/tests --no-save --no-package-lock @electric-sql/pglite@0.6.3
node supabase/tests/guards.mjs
node supabase/tests/reminders.mjs
deno check supabase/functions/send-replacement-reminders/index.ts
deno test supabase/tests/reminder_worker_test.ts
```

For the upgrade fixture, pass the previous master schema file as an argument to guards.mjs. Do not use live customer exports as test fixtures.

- Install through Play internal testing over the previously published version. Confirm that sign-in, account editing, password change, signup codes, resend and recovery work. Check approval and blocked-account restrictions.
- Create a product, edit its photos, duplicate it and verify that internal stock trackers stay hidden. Check catalogue order, quotation and sharing prices for both dealer roles. Read private prices only as an approved wholesaler.
- Add stock twice with the same request ID. Confirm one receipt. Scan the same label several times, deny camera access, retry, background the phone, and use a photo. Stock must not change on scan. Check exact serial matching, warranty and registration history on the prior and new versions.
- Schedule and cancel a replacement in English and Gujarati. Verify all six shortcuts, custom scheduling, the time zone, permission reset, duplicates and owner-only queue access. Confirm receipt on an authorized phone before enabling any customer sends.
- Verify app access instructions, data safety and privacy disclosures in Play Console. Keep production release separate from internal testing.
