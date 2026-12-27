# Replacement reminders on WhatsApp

An approved owner can manage reminders for filters, nozzles and other parts. An approved wholesaler can schedule a filter for a unit they registered. Once configured, a Supabase job checks the queue every minute and a server function submits each due message to the WhatsApp Cloud API. The phone can be offline when the reminder is due.

**Sending starts disabled.** Installing the APK or running the database migration alone cannot send messages.

## From registration to the queue

1. Scan a label or resolve a serial, confirm the unit, and save the customer registration. The optional reminder opens after the registration succeeds. Dismissing it or encountering a scheduling error leaves the registration in place. For a skipped reminder, rescan the unit or use the admin registrations list.
2. Confirm the displayed name, mobile number and product with the customer. Choose 1, 2, 3, 6 or 12 months or 2 years. Shortcuts count from the installation date on a purchase and from today in India when opened from the admin reminders list. They use 10 am IST, clamp to the last day of a shorter month and hide past choices. A custom time overrides the shortcut. Each reminder is a single message.
3. Record explicit permission for this number and reminder. Consent starts unchecked and changes to content or scheduling clear it. The backend stores the confirming account and timestamp. The checkbox records staff confirmation. Maintain any additional proof of permission in the client's own records.
4. The wholesaler RPC `schedule_registration_filter` verifies the active product and the caller's own registration, checks the contact and product against what was displayed, and derives the recipient and part on the server. The part sent to the template is `Filter`. A pending or sending filter for that registration blocks a second wholesaler request. Only an approved owner can see the queue, change a reminder, or cancel it. Direct dealer access to the owner's scheduling RPC remains blocked.

## Setup still required

The app can save a queue entry while the worker is disabled. Verify the target project's migrations, approved wholesaler accounts, template language, sender, secrets, scheduler, monitoring and opt-out handling separately before activation. Confirm actual delivery on a test phone. Review pending jobs before enabling an existing worker. No credentials are included here.

## Configure the client's account

1. Start on an isolated Supabase project. Use the fresh master schema or apply [0032](migrations/0032_replacement_reminders.sql), [0033](migrations/0033_catalogue_and_product_fixes.sql), [0034](migrations/0034_stock_and_unit_codes.sql), [0035](migrations/0035_wholesale_prices_and_filter_reminders.sql), [0036](migrations/0036_remove_legacy_stock_triggers.sql), [0037](migrations/0037_exact_warranty_links.sql) and [0038](migrations/0038_recheck_account_and_label_guards.sql) in order after 0031. Migration 0035 restricts the price view, adds the image path and enables registration-linked filter scheduling. Confirm owners and approved wholesalers before activating any scheduler.
2. Register the client's WhatsApp Business sender and arrange a monitored inbox for replies. Use its phone number ID, its access token with WhatsApp messaging permission and an API version supported by that Meta app.
3. Submit a service reminder template for approval in WhatsApp Manager. Use three numbered body parameters in this order — customer name, product name and part name. The worker uses one approved language per deployment. An example follows.

> Hello {{1}}, this is your requested service reminder from Maruti Water Solution for {{2}}. Please check whether the {{3}} needs replacing. Reply here for service or reply STOP to cancel reminders.

For STOP or any other withdrawal, have the admin promptly cancel all pending reminders for that phone in the app and record the withdrawal in your customer records. The worker does not process inbound replies or maintain a suppression list. Require fresh consent before scheduling again. Already submitted messages cannot be recalled.

## Deploy without exposing keys

Set the following **Edge Function secrets** in the managed dashboard or the AWS runtime's secret store. Keep keys out of the Flutter app, version control and screenshots.

| Secret | Value |
| --- | --- |
| REMINDER_SEND_ENABLED | Start with `false`. Set to `true` only when sending is authorized. |
| REMINDER_CRON_SECRET | A unique, random scheduler token with at least 32 characters. Use a different token for each environment. |
| REMINDER_GATEWAY_URL | For a self-hosted runtime that supplies an internal HTTP `SUPABASE_URL`, set the exact trusted public HTTPS origin of the mobile API. Otherwise omit this override. |
| WA_ACCESS_TOKEN | Client's WhatsApp Cloud API token |
| WA_PHONE_NUMBER_ID | Numeric sender ID from Meta |
| WA_GRAPH_VERSION | Supported Graph API version with the leading `v` |
| WA_TEMPLATE_NAME | Exact approved template name |
| WA_TEMPLATE_LANGUAGE | Approved language code, for example `en_US` |

The function uses the configured HTTPS gateway with the default server secret key or the legacy `SUPABASE_SERVICE_ROLE_KEY` from that same project. The worker rejects insecure addresses and redirects. Only the function handles privileged database access. The dedicated scheduler token authorizes a queue check. Request bodies cannot choose recipients or content.

For Supabase Cloud, deploy to the selected project with the Supabase CLI.

```sh
supabase functions deploy send-replacement-reminders --project-ref "$PROJECT_REF"
```

For self-hosted Supabase on AWS, install the [worker directory](functions/send-replacement-reminders/) in the server's Edge Runtime. Route its `/functions/v1/send-replacement-reminders` endpoint on the same verified mobile origin that serves `/rest/v1/`. Confirm DNS, certificate ownership, private-key handling and access logs before installing server credentials. Both endpoints must work directly over HTTPS, without redirects. Keep sending disabled until the old scheduler is off, existing jobs have been reconciled and the test run has succeeded.

The matching entry in [config.toml](config.toml) turns off platform JWT checks for this function. On AWS configure the equivalent route for this function only. The handler verifies its own scheduler token before reading the queue.

1. Enable Cron, pg_net and Vault. On Supabase Cloud set Vault's `reminder_project_url` to the project HTTPS origin with no trailing slash. On AWS set that value to the verified mobile API origin and independently confirm the identical value in Vault as `reminder_mobile_origin`. Use the exact lowercase HTTPS domain from the mobile app configuration, without port, path or trailing slash. Verify the domain belongs to this deployment. The scheduler pins that public origin and stops dispatch if either URL changes. Review and rerun the schedule script after an intentional change.
2. Set `reminder_cron_secret` in Vault to the same value as `REMINDER_CRON_SECRET`. The scheduler sends only this dedicated token through pg_net. Limit database login access and rotate this token in both places if exposed.
3. Run [the schedule script](schedule_replacement_reminders.sql) as the project database administrator. Check the Edge Function invocation logs. A disabled worker responds with `{"enabled":false}`. An unauthorized request returns HTTP 401.
4. On staging, use synthetic purchase data and an authorized test recipient. Check opt-in, cancel a second reminder, enable sending, verify a single receipt on the test phone and check the status in the app. Before production activation, review any pending rows created while sending was off.
5. To pause new dispatches, set `REMINDER_SEND_ENABLED` to `false`. To remove the timer, run `select cron.unschedule('dispatch-replacement-reminders')` in the selected project.

## Operations

- The worker claims one reminder at a time. Parallel calls skip locked rows. The limit is 25 jobs or 35 seconds before starting another job per run. Monitor overdue pending reminders if traffic increases.
- A pending reminder can be changed or cancelled. Deleting a linked registration removes its linked reminders, including history. A change to the registered name or mobile number cancels pending linked reminders. Create new ones with fresh consent. Changes in phone formatting alone do not cancel a reminder. Manual reminders have independent contact details. A message already submitted to WhatsApp cannot be recalled.
- **Sent** means WhatsApp accepted the submission and returned a message ID. For delivery confirmation check the provider's delivery records. Handset delivery receipts are outside this integration.
- **Failed** means a provider rejection or an overdue reminder older than 24 hours. Check the approved template, token, language, account and last error before rescheduling. **Unknown** means the request may have succeeded. Check WhatsApp before sending anything again. A worker interruption leaves the job in **Sending** until the next active run after five minutes.
- An uncertain response or explicit rejection ends that batch and returns HTTP 502. A worker or database error returns HTTP 503. Check alerts and reconcile affected rows. The worker never automatically replays an ambiguous send.

The following diagnostic query uses counts only.

```sql
select status, count(*) as reminders, min(scheduled_at) as earliest
from public.replacement_reminders
where status in ('sending','failed','unknown')
   or (status = 'pending' and scheduled_at < now() - interval '5 minutes')
group by status;
```

## Local checks

Run from the repository root with Node 22 and Deno 2. Tests run on an in-memory database and mocked HTTP responses. The test runner requires no production credentials.

```sh
npm install --prefix supabase/tests --no-save --no-package-lock @electric-sql/pglite@0.6.3
node supabase/tests/reminders.mjs
node supabase/tests/guards.mjs
deno check supabase/functions/send-replacement-reminders/index.ts
deno test supabase/tests/reminder_worker_test.ts
```

With Node 24, the same mocked worker tests can also run with network access disabled. Deno type checking is a separate check.

```sh
node --permission --allow-fs-read=./supabase --input-type=module -e "import test from 'node:test'; globalThis.Deno={test}; globalThis.fetch=()=>{throw new Error('network disabled')}; await import('./supabase/tests/reminder_worker_test.ts')"
```

See [Supabase scheduling](https://supabase.com/docs/guides/functions/schedule-functions), [function secrets](https://supabase.com/docs/guides/functions/secrets), [Meta's template request](https://www.postman.com/meta/whatsapp-business-platform/request/o65u5m5/send-message-template-text) and the [WhatsApp Business Messaging Policy](https://business.whatsapp.com/policy).
