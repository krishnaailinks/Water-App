-- Run separately in the selected Supabase project after reviewing REMINDERS.md.
-- Only the scheduler token travels through pg_net. Never put a Meta token or a
-- Supabase admin key in the queue. This file is deliberately outside migrations.
begin;
do $checks$
declare
  origin text := (select decrypted_secret from vault.decrypted_secrets where name = 'reminder_project_url');
  mobile text := (select decrypted_secret from vault.decrypted_secrets where name = 'reminder_mobile_origin');
begin
  if not exists (select from pg_extension where extname = 'pg_cron')
    or not exists (select from pg_extension where extname = 'pg_net') then
    raise exception 'Enable pg_cron and pg_net first';
  end if;
  if origin is null or not exists (
    select from vault.decrypted_secrets where name = 'reminder_cron_secret'
      and length(decrypted_secret) >= 32
  ) then
    raise exception 'Set reminder_project_url and reminder_cron_secret in Vault first';
  end if;

  -- The DBA independently confirms a custom origin. Do not allow ports,
  -- credentials, IPs, paths or suffix matches. Keep the Cloud default.
  if length(origin) > 261
     or origin !~ '^https://([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+[a-z]{2,63}$'
     or origin ~ '[.](local|localhost|internal|lan|home[.]arpa)$'
     or (mobile is null and origin !~ '^https://[a-z0-9-]+[.]supabase[.]co$')
     or (mobile is not null and origin <> mobile)
  then
    raise exception 'Expected the approved HTTPS mobile origin or a Supabase Cloud project';
  end if;

  -- Pin the validated public origin into the command. Changing either URL
  -- stops dispatch until the DBA approves it again. Token rotation is live.
  perform cron.schedule(
    'dispatch-replacement-reminders',
    '* * * * *',
    format($job$
      select net.http_post(
        url := %1$L || '/functions/v1/send-replacement-reminders',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-reminder-token', token.decrypted_secret
        ),
        body := '{}'::jsonb,
        timeout_milliseconds := 55000
      )
      from vault.decrypted_secrets token
      where token.name = 'reminder_cron_secret' and length(token.decrypted_secret) >= 32
        and (select decrypted_secret from vault.decrypted_secrets
             where name = 'reminder_project_url') = %1$L
        and (select decrypted_secret from vault.decrypted_secrets
             where name = 'reminder_mobile_origin') is not distinct from %2$L;
    $job$, origin, mobile)
  );
end;
$checks$;
commit;
