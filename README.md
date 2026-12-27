# Maruti Water Solution

Flutter Android application for the Maruti Water Solution catalogue, dealer accounts, product registration, service reminders, warranty and complaints. The application ID is `com.krishnaailinks.marutiwater`. All builds start at `lib/main.dart` and use a Supabase-compatible backend.

- [Android Studio setup](START-HERE.md)
- [Backend configuration](config/README.md)
- [Deployment and data transfer](HANDOVER.md)
- [Test checklist](TESTING.md)
- [WhatsApp delivery](supabase/REMINDERS.md)
- [Google Play listing](store/play-listing.md)

## Business rules

The catalogue shows Domestic, Commercial and Industrial products first. Spare parts and accessories follow. Manual price and name sorting override the default grouping. The public price is the customer price, then a positive MRP, otherwise “Ask for price”. Retailers and wholesalers see the same catalogue, shares and quotations. Approved wholesalers see their own rates and product photos under **Account → My prices**.

Only the owner can change stock. Scanning a label for warranty or registration leaves stock unchanged. When a short number matches several units, select the complete serial. For a purchase, the owner or registering wholesaler can set a filter reminder. The owner can also choose other parts and manage the queue.

Choose 1, 2, 3, 6 or 12 months or 2 years. A shortcut counts from the installation date on a purchase, or from today in India in the admin reminders list. It selects 10 am IST and uses the last day of a shorter month when needed. Custom dates and times remain available. A change clears consent. Each reminder is a single message. Delivery needs a separately configured server worker.

## Release

Run the checks in [TESTING.md](TESTING.md) before uploading a bundle. Use a private configuration file and the registered Play upload keystore. Keep the signing key, database exports, customer files and server credentials outside Git.

```sh
python3 scripts/release.py --check
python3 scripts/release.py
```

The second command builds and checks the signed Android App Bundle. It does not publish, deploy migrations or switch servers. Keep the old service available until data reconciliation and the transition for old app versions have been verified.
