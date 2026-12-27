-- Install after 0031. The worker and its clock are enabled separately.
begin;

create table if not exists public.replacement_reminders (
  id uuid primary key default gen_random_uuid(),
  registration_id uuid references public.unit_registrations(id) on delete cascade,
  customer_name text not null,
  phone_e164 text not null check (phone_e164 ~ '^[+]91[6-9][0-9]{9}$'),
  product_name text not null,
  part_name text not null,
  scheduled_at timestamptz not null,
  opt_in boolean not null,
  confirmed_at timestamptz not null default now(),
  confirmed_by uuid references public.profiles(id) on delete set null,
  status text not null default 'pending'
    check (status in ('pending','sending','sent','failed','unknown','cancelled')),
  claimed_at timestamptz,
  sent_at timestamptz,
  cancelled_at timestamptz,
  provider_message_id text unique,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (opt_in or status = 'cancelled'),
  check ((status = 'sent') = (sent_at is not null and provider_message_id is not null))
);

create index if not exists replacement_reminders_due
  on public.replacement_reminders(scheduled_at, id) where status = 'pending';
create index if not exists replacement_reminders_registration
  on public.replacement_reminders(registration_id);
-- A timed-out Save followed by the same Save cannot queue a second message.
create unique index if not exists replacement_reminders_once
  on public.replacement_reminders(phone_e164, lower(product_name), lower(part_name),
    date_trunc('minute', scheduled_at at time zone 'UTC'))
  where status <> 'cancelled';

alter table public.replacement_reminders enable row level security;
drop policy if exists reminders_owner_read on public.replacement_reminders;
create policy reminders_owner_read on public.replacement_reminders
  for select to authenticated using (public.is_owner());
revoke all on public.replacement_reminders from public, anon, authenticated;
grant select on public.replacement_reminders to authenticated;

-- Match the app's national and international forms without silently
-- accepting an extension, a different country, or misplaced plus signs.
create or replace function public.reminder_mobile(p_phone text)
returns text language sql immutable strict set search_path = '' as $$
  select '+91' || substring(regexp_replace(p_phone, '[[:space:]()-]', '', 'g')
    from '^(?:[+]?91|0)?([6-9][0-9]{9})$');
$$;

-- A correction must never transfer opt-in to another person or leave a
-- scheduled delivery going to an obsolete number. Formatting is immaterial.
create or replace function public.cancel_changed_contact_reminders()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if public.reminder_mobile(old.customer_phone) is distinct from public.reminder_mobile(new.customer_phone)
      or btrim(old.customer_name) is distinct from btrim(new.customer_name) then
    update public.replacement_reminders set status = 'cancelled', opt_in = false,
      cancelled_at = now(), updated_at = now()
    where registration_id = new.id and status = 'pending';
  end if;
  return new;
end;
$$;
revoke all on function public.reminder_mobile(text), public.cancel_changed_contact_reminders()
  from public, anon, authenticated;
drop trigger if exists cancel_changed_contact_reminders on public.unit_registrations;
create trigger cancel_changed_contact_reminders
  after update of customer_name, customer_phone on public.unit_registrations
  for each row execute function public.cancel_changed_contact_reminders();

-- Only an approved owner may confirm WhatsApp permission and change a schedule.
-- Retain a snapshot so a change to a registration cannot redirect a message.
create or replace function public.save_replacement_reminder(
  p_id uuid, p_registration_id uuid, p_customer_name text, p_phone_e164 text,
  p_product_name text, p_part_name text, p_scheduled_at timestamptz, p_opt_in boolean
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
  v_field text;
begin
  if not public.is_owner() then
    raise exception 'Owner access required' using errcode = '42501';
  end if;
  if p_opt_in is not true or p_scheduled_at is null or not isfinite(p_scheduled_at)
     or p_scheduled_at <= clock_timestamp()
     or coalesce(p_phone_e164,'') !~ '^[+]91[6-9][0-9]{9}$' then
    raise exception 'Check permission, mobile number and future date' using errcode = '22023';
  end if;
  foreach v_field in array array[p_customer_name,p_product_name,p_part_name] loop
    if coalesce(length(btrim(v_field)),0) not between 1 and 100
       or v_field ~ '[[:cntrl:]]' then
      raise exception 'Enter a short single-line name' using errcode = '22023';
    end if;
  end loop;
  p_customer_name := regexp_replace(btrim(p_customer_name), ' +', ' ', 'g');
  p_product_name := regexp_replace(btrim(p_product_name), ' +', ' ', 'g');
  p_part_name := regexp_replace(btrim(p_part_name), ' +', ' ', 'g');

  -- Serialize with edits to the registration. A stale form must not
  -- re-create a cancelled job for the old contact after an edit commits.
  if p_registration_id is not null then
    perform 1 from public.unit_registrations u
     where u.id = p_registration_id
       and public.reminder_mobile(u.customer_phone) = p_phone_e164
       and regexp_replace(btrim(u.customer_name), ' +', ' ', 'g') = p_customer_name
     for share;
    if not found then
      raise exception 'Registration or contact changed' using errcode = '23503';
    end if;
  end if;

  if p_id is null then
    insert into public.replacement_reminders
      (registration_id, customer_name, phone_e164, product_name, part_name,
       scheduled_at, opt_in, confirmed_by)
      values (p_registration_id, p_customer_name, p_phone_e164, p_product_name,
              p_part_name, p_scheduled_at, true, auth.uid())
      returning id into v_id;
  else
    update public.replacement_reminders set
      registration_id = p_registration_id, customer_name = p_customer_name,
      phone_e164 = p_phone_e164, product_name = p_product_name, part_name = p_part_name,
      scheduled_at = p_scheduled_at, opt_in = true, confirmed_by = auth.uid(),
      confirmed_at = now(), updated_at = now()
    where id = p_id and status = 'pending'
      and registration_id is not distinct from p_registration_id
    returning id into v_id;
    if not found then
      raise exception 'Reminder no longer pending' using errcode = 'P0002';
    end if;
  end if;
  return v_id;
end;
$$;

create or replace function public.cancel_replacement_reminder(p_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if not public.is_owner() then
    raise exception 'Owner access required' using errcode = '42501';
  end if;
  update public.replacement_reminders set status = 'cancelled', opt_in = false,
    cancelled_at = now(), updated_at = now() where id = p_id and status = 'pending';
  if not found then
    raise exception 'Reminder no longer pending' using errcode = 'P0002';
  end if;
end;
$$;

create or replace function public.cancel_phone_reminders(p_phone_e164 text)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_count integer;
begin
  if not public.is_owner() then
    raise exception 'Owner access required' using errcode = '42501';
  end if;
  update public.replacement_reminders set status = 'cancelled', opt_in = false,
    cancelled_at = now(), updated_at = now()
    where phone_e164 = p_phone_e164 and status = 'pending';
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Claim exactly one job just before its HTTP request. Concurrent invocations
-- skip locked rows. Never replay in-flight requests after an ambiguous outcome.
create or replace function public.claim_replacement_reminder()
returns table (id uuid, customer_name text, phone_e164 text, product_name text,
               part_name text, scheduled_at timestamptz)
language plpgsql security definer set search_path = '' as $$
begin
  update public.replacement_reminders r
     set status = 'unknown', last_error = 'Check WhatsApp before rescheduling', updated_at = now()
   where r.status = 'sending' and r.claimed_at < now() - interval '5 minutes';
  -- Do not deliver stale reminders after an extended outage or disabled job.
  update public.replacement_reminders r
     set status = 'failed', last_error = 'Reminder overdue by more than a day', updated_at = now()
   where r.status = 'pending' and r.scheduled_at < now() - interval '24 hours';
  return query
    with next_job as (
      select r.id from public.replacement_reminders r
       where r.status = 'pending' and r.opt_in and r.scheduled_at <= now()
       order by r.scheduled_at, r.id limit 1 for update skip locked
    )
    update public.replacement_reminders r
       set status = 'sending', claimed_at = now(), updated_at = now()
      from next_job j where j.id = r.id
    returning r.id, r.customer_name, r.phone_e164, r.product_name, r.part_name, r.scheduled_at;
end;
$$;

create or replace function public.finish_replacement_reminder(
  p_id uuid, p_status text, p_message_id text, p_error text
) returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if p_status is null or p_status not in ('sent','failed','unknown')
     or (p_status = 'sent' and nullif(btrim(p_message_id),'') is null) then
    raise exception 'Invalid send result' using errcode = '22023';
  end if;
  update public.replacement_reminders set
      status = p_status, updated_at = now(),
      provider_message_id = case when p_status = 'sent' then p_message_id end,
      sent_at = case when p_status = 'sent' then now() end,
      last_error = case when p_status <> 'sent' then left(p_error, 150) end
    where id = p_id and status = 'sending';
  return found;
end;
$$;

revoke all on function
  public.save_replacement_reminder(uuid,uuid,text,text,text,text,timestamptz,boolean),
  public.cancel_replacement_reminder(uuid), public.cancel_phone_reminders(text)
  from public, anon, authenticated;
grant execute on function
  public.save_replacement_reminder(uuid,uuid,text,text,text,text,timestamptz,boolean),
  public.cancel_replacement_reminder(uuid), public.cancel_phone_reminders(text)
  to authenticated;
revoke all on function public.claim_replacement_reminder(),
  public.finish_replacement_reminder(uuid,text,text,text) from public, anon, authenticated;
-- Standalone Postgres test databases may not supply the Supabase service role.
do $grant_worker$
begin
  if exists (select from pg_roles where rolname = 'service_role') then
    grant execute on function public.claim_replacement_reminder(),
      public.finish_replacement_reminder(uuid,text,text,text) to service_role;
  end if;
end;
$grant_worker$;

commit;
