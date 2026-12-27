# Mobile release and data transfer

The application upgrade and the database switch are separate operations. The previous Play release uses its original backend until users update. Changing GitHub or deploying a second database cannot redirect installed copies.

## Before connecting a new server

1. Confirm the source project against the existing Play bundle. Record an exact UTC backup time. Identify writes since the last backup. Check that the source export contains Auth users and identities, the public schema and data, roles and grants, policies, functions, sequences and Storage metadata. Copy the actual file objects separately. Secure and restrict access to these exports.
2. Back up the destination separately. Restore to a new isolated database and file namespace. Do not restore over an existing app or website. Keep scheduled sends disabled. Confirm Auth configuration, email delivery, RLS, bucket access, and a mobile-only HTTPS gateway. Never expose Postgres, Studio or a Docker management port to the internet.
3. Use the official [database restore](https://supabase.com/docs/guides/self-hosting/restore-from-platform) and [storage copy](https://supabase.com/docs/guides/self-hosting/copy-from-platform-s3) procedures. Verify readable object contents, counts and checksums for product-images, dashboard-banners and complaint-attachments. Preserve object paths, IDs and ownership. Check for absolute URLs in stored banner and product rows. Verify each file on the new host before changing a URL on the restored copy. Check Realtime WebSocket access through the gateway and the relevant publication. Reconfigure SMTP, email templates and the worker separately. The two-table CSV export in scripts/maruti-export.sh is insufficient for this transfer.
4. Run [migration_preflight.sql](supabase/migration_preflight.sql) with read-only access to the full source and restored database at the same cutoff. It expects the full set of legacy tables. Check the source schema against the previous release before use. Stop for missing tables, unexpected differences or incomplete access. Compare identifiers, dates, account links, labels, stock, registrations, warranties, complaints and any outstanding work in addition to aggregate counts. Never guess old serial suffixes.
5. Check actual migration history before applying changes. The previous master schema covered 0001–0027, with 0028–0030 supplied separately. At 0030, first apply 0031 on the isolated copy and verify account roles and lookup permissions. For an existing 0031 installation, apply migrations 0032 through 0038 in order on the restored copy. An earlier database needs its missing prerequisites first. The consolidated master schema is for empty databases only. A database with a different schema needs a reviewed mapping. Do not run the fresh schema over real data. Migration 0036 removes two historical inventory triggers. Migration 0037 stops warranty lookups from guessing a product from a partial code. Migration 0038 restores approval checks and the product code lock on installations with older functions. Verify rejected, suspended and pending accounts have no access to trade prices and never inherit owner privileges. Confirm the legacy trigger count reaches zero. Never recalculate historical stock from scans or registrations.
6. Validate all three roles, test a returning user's sign-in, QR, image downloads, complaints, price separation and recovery on staging. Expired sessions may require a new sign-in. Only enable customer email verification after the correct SMTP sender and templates have passed delivery checks. Keep automated messages off until the sender, template, consent and cancellation workflow have been tested.
7. Plan one authoritative writer. Before cutover, either synchronize changes continuously or arrange a maintenance window, stop writes on the old service and take a final incremental copy. Include changes to user accounts, files and records. Check counts and contents again. Keep old clients from writing to a divergent copy. Provide an upgrade path for old versions. Retain the old database and backups. If reverting after writes on the new service, reconcile them first.
8. Set the approved mobile URL and public key in the local production configuration. Test the signed bundle through Play internal testing before a staged rollout. Monitor sign-in, image access, registrations, stock and duplicate reminders.

## Collect a private source snapshot

When a full export is unavailable, use a private interactive Linux terminal on the destination server with Docker, Python 3 and a protected disk. Run the following from the checked-out source, with the verified project reference in place of PROJECT_REF.

```sh
python3 scripts/snapshot_mobile.py PROJECT_REF
```

This helper uses the official Supabase CLI 3.8.0 in a temporary directory and verifies the downloaded archive against its published SHA-256 digest. Follow the CLI sign-in link yourself. Enter its code only in the original terminal. The CLI may create a temporary database login. It may also need to download its PostgreSQL Docker image. If the project cannot issue a temporary login, stop and use the owner's private export procedure. Do not reset any production credentials.

After the attempt, revoke the specifically named export token in [Supabase account settings](https://supabase.com/dashboard/account/tokens). The helper removes its local temporary directory. Treat the resulting directory under the operator's private `maruti-private` folder as sensitive, including any partial output. Do not attach the directory to a chat, email, issue or repository.

A completed snapshot includes roles, schema, data, file copies and a private inventory with checksums. Stop if there is no inventory. Check the captured totals against the live project. This is the start of a rehearsal. It still requires an isolated restore, object verification and a second synchronization during the final write cutoff. Review the CLI instructions linked above for project-specific settings and objects outside the database export.

## Verify and rehearse

On the same private host, use the real snapshot directory path, with no symlinks. Run as the account that created it.

```sh
python3 -I scripts/verify_snapshot.py --summary-only /private/snapshot
```

The verifier checks file ownership and permissions, inventory and SQL counts, per-object sizes and checksums. A successful result only verifies the local copy. Compare it with the live inventory and record the cutoff. Never print SQL dumps, account details or keys.

The database schema export omits service-managed schemas. Bootstrap compatible Auth and Storage versions in the isolated instance first. After the data import and migration 0038, run [restore_mobile_policies.sql](supabase/restore_mobile_policies.sql) as a database administrator on that isolated copy. It checks existing policies, storage privacy and the signup trigger, then adds missing definitions. Stop and investigate conflicts. Check that all three buckets exist. Preserve original ownership, timestamps and paths while transferring object contents through the Storage API. Verify the downloaded bytes from that API and compare all original records before enabling access.

## Legacy data checks

Keep every storage object, including photos with no catalogue row. Treat registrations and claims without product links as existing records. Review them separately and preserve their unit IDs. Never infer a product link from a short suffix or automatically change a customer record during a restore.

Take two independent, private object exports using the Storage API or S3, one from each server at the same cutoff. Keep a subdirectory per bucket and the original object names. For each export, compare its per-bucket totals with the results from migration_preflight.sql. Pass the three source totals (product images, banners, complaint attachments) to the verifier in that order.

```sh
python3 scripts/compare_storage.py /private/source /private/restored --counts "$IMAGES" "$BANNERS" "$ATTACHMENTS"
```

The comparison reads each file and checks paths, sizes and SHA-256 digests without printing object names. It cannot validate Auth or the database. Re-run it after the final synchronization.

## Build and signing

The candidate is 1.0.4+7 for `com.krishnaailinks.marutiwater`. Check all Play tracks for a higher version code and bump both version fields if needed. Configure `android/key.properties` outside version control with storeFile, storePassword, keyAlias and keyPassword for the registered upload keystore. Use forward slashes for Windows paths. The build requires a release key and the verifier compares the resulting certificate with the previous signed bundle. When Play approves a future key reset, update that public certificate fingerprint.

Build using `python3 scripts/release.py`. Output is `build/app/outputs/bundle/prodRelease/app-prod-release.aab`. See [release testing](TESTING.md).

## Account emails on the self-hosted server

Use the [signup](supabase/templates/confirmation.html), [recovery](supabase/templates/recovery.html) and [reauthentication](supabase/templates/reauthentication.html) email templates. Serve these static files to the Auth container on its private network. Set the corresponding `GOTRUE_MAILER_TEMPLATES_CONFIRMATION`, `GOTRUE_MAILER_TEMPLATES_RECOVERY` and `GOTRUE_MAILER_TEMPLATES_REAUTHENTICATION` URLs. Keep the one-time code in the email body only. Turn off auto-confirmation. Test the actual code entry flow with a local mail capture service before connecting a real sender.

Check that SES has verified the domain and enabled DKIM in the sending region. Confirm production access for the AWS account before enabling customer email. Set the approved From address, sender name and regional SMTP host and port in the private Auth configuration. Use a dedicated, sender-restricted SMTP credential. Keep it off phones and out of Git. Check the bounce and complaint process, email limits and abuse controls. Test delivery only to an authorized recipient. Verify signup, a returning login, recovery and a password change that requires reauthentication.

For the final switch retain all source records in a private backup. Keep historical sign-in sessions, recovery codes and refresh tokens out of the new active service. Expect a new sign-in. Rehearse it before the update. Ensure the mobile HTTPS gateway supports every required Auth route, including recovery, verification, resend and reauthentication. A private rehearsal with restricted routes and a test certificate must stay isolated.
