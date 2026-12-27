-- =============================================================================
-- MARUTI WATER SOLUTION — MASTER SCHEMA
-- =============================================================================
-- Consolidated schema for fresh projects through 0036. For upgrades, run migrations
-- in order after verifying a full backup and rehearsing on an isolated restore.
-- Do not use this fresh-install script to upgrade an existing database.
--
-- HOW TO USE
-- ----------
-- Open the Supabase SQL editor for your project and run this entire script
-- in one shot. It replaces the need to run individual migration files.
--
-- After running on a FRESH database you must also bootstrap the owner account.
-- Public signup creates dealers only. The account script rejects owner and
-- admin requests. Verify the account UUID before promoting it with trusted SQL.
--
--   update public.profiles
--      set role = 'owner', status = 'approved', approved_at = now()
--    where id = '<verified-user-uuid>';
--
-- SECTIONS
-- --------
--  §1  Extensions
--  §2  Domain enums
--  §3  Sequences
--  §5  Core tables            (profiles, products, product_qr_labels, product_images, scan_events,
--                              audit_log, business_settings, dashboard_banners)
--  §4  Auth helper functions  (is_owner, is_approved, auth_role, auth_status)
--                              Deliberately after §5 -- see the note at that section.
--  §6  Product code functions and triggers
--  §7  Profile triggers and guards
--  §8  Business settings trigger
--  §9  Catalog views          (catalog_view, catalog_images_view)
--  §10 Complaints module      (complaints, messages, attachments)
--  §11 Product registration & warranty module (unit_registrations, unit_services,
--                              warranty_claims)
--  §12 Row-Level Security policies
--  §13 Storage buckets and policies
--  §14 Owner-only RPCs        (dealer management, analytics)
--  §15 Product / warranty / QR RPCs (allocate_product_qr_labels, fetch_product_qr_labels, lookup_product_by_barcode)
--  §16 Realtime publication
--  §17 Grant / Revoke lockdown
--  §18 Seed: single business_settings row
-- =============================================================================


-- =============================================================================
-- §1  EXTENSIONS
-- =============================================================================

create extension if not exists pgcrypto;


-- =============================================================================
-- §2  DOMAIN ENUMS
-- =============================================================================

do $$
begin
  if not exists (select 1 from pg_type where typname = 'user_role') then
    create type public.user_role as enum ('owner', 'wholesaler', 'retailer');
  end if;

  if not exists (select 1 from pg_type where typname = 'account_status') then
    create type public.account_status as enum
      ('pending', 'approved', 'rejected', 'suspended');
  end if;

  if not exists (select 1 from pg_type where typname = 'product_category') then
    create type public.product_category as enum
      ('domestic', 'commercial', 'industrial', 'spare_part', 'accessory');
  end if;

  if not exists (select 1 from pg_type where typname = 'complaint_category') then
    create type public.complaint_category as enum (
      'product_issue', 'installation_issue', 'warranty_issue',
      'delivery_issue', 'billing_issue', 'technical_issue', 'other'
    );
  end if;

  if not exists (select 1 from pg_type where typname = 'complaint_priority') then
    create type public.complaint_priority as enum ('low', 'medium', 'high', 'urgent');
  end if;

  if not exists (select 1 from pg_type where typname = 'complaint_status') then
    create type public.complaint_status as enum
      ('open', 'in_progress', 'resolved', 'closed');
  end if;
end
$$;


-- =============================================================================
-- §3  SEQUENCES
-- =============================================================================

create sequence if not exists public.product_code_seq    start 1001;
create sequence if not exists public.complaint_ticket_seq start 1001;
create sequence if not exists public.warranty_claim_seq   start 1001;

create or replace function public.generate_ticket_number()
returns text language plpgsql volatile
as $$
declare v_seq bigint;
begin
  v_seq := nextval('public.complaint_ticket_seq');
  return 'CMP-' || lpad(v_seq::text, 6, '0');
end;
$$;

create or replace function public.generate_claim_number()
returns text language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare v_seq bigint;
begin
  v_seq := nextval('public.warranty_claim_seq');
  return 'CLM-' || lpad(v_seq::text, 6, '0');
end;
$$;


-- =============================================================================
-- §5  CORE TABLES
-- =============================================================================

-- ── Profiles ─────────────────────────────────────────────────────────────────
create table if not exists public.profiles (
  id               uuid primary key references auth.users (id) on delete cascade,
  role             public.user_role      not null default 'retailer',
  status           public.account_status not null default 'pending',
  full_name        text        not null,
  firm_name        text        not null,
  phone            text        not null,
  city             text        not null,
  state            text        not null default 'Gujarat',
  gst_number       text,
  address          text,
  created_at       timestamptz not null default now(),
  approved_at      timestamptz,
  approved_by      uuid references auth.users (id),
  rejection_reason text
);

create index if not exists profiles_status_idx on public.profiles (status);
create index if not exists profiles_role_idx   on public.profiles (role);

-- ── Products ──────────────────────────────────────────────────────────────────
create table if not exists public.products (
  id              uuid primary key default gen_random_uuid(),
  product_code    text not null unique,
  name            text not null,
  model_number    text,
  category        public.product_category not null,
  description     text,
  capacity        text,
  specifications  jsonb       not null default '{}'::jsonb,
  mrp             numeric(10, 2),
  wholesale_price numeric(10, 2) not null check (wholesale_price >= 0),
  retail_price    numeric(10, 2) not null check (retail_price    >= 0),
  warranty_months int check (warranty_months is null or warranty_months >= 0),
  in_stock        boolean     not null default true,
  is_active       boolean     not null default true,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  created_by      uuid references auth.users (id)
);

alter table public.products
  add column if not exists stock_quantity integer
    check (stock_quantity is null or stock_quantity >= 0);

create index if not exists products_category_idx  on public.products (category);
create index if not exists products_active_idx    on public.products (is_active);
create index if not exists products_stock_qty_idx on public.products (stock_quantity);

update public.products
set stock_quantity = case when in_stock then 1 else 0 end
where stock_quantity is null;

update public.products
set in_stock = (stock_quantity > 0)
where stock_quantity is not null;

-- ── Product Label Sequences ───────────────────────────────────────────────────
create table if not exists public.product_label_sequences (
  product_id          uuid primary key references public.products (id) on delete cascade,
  prefix              text not null,
  start_number        integer not null default 1 check (start_number >= 0),
  pad_length          integer not null default 3 check (pad_length >= 1),
  last_sequence       integer not null default 0 check (last_sequence >= 0),
  total_generated     integer not null default 0 check (total_generated >= 0),
  unprinted_count     integer not null default 0 check (unprinted_count >= 0),
  last_allocated_labels jsonb not null default '[]'::jsonb,
  updated_at          timestamptz not null default now()
);

-- ── Product QR Labels (Authoritative persistent QR mappings) ─────────────────
create table if not exists public.product_qr_labels (
  id              uuid primary key default gen_random_uuid(),
  product_id      uuid not null references public.products (id) on delete cascade,
  qr_code         text not null unique,
  sequence_number integer not null,
  created_at      timestamptz not null default now(),
  constraint uq_product_qr_labels_product_seq unique (product_id, sequence_number)
);

create index if not exists idx_product_qr_labels_product_id on public.product_qr_labels (product_id);
create index if not exists idx_product_qr_labels_qr_code    on public.product_qr_labels (qr_code);

-- ── Product Images ────────────────────────────────────────────────────────────
create table if not exists public.product_images (
  id           uuid primary key default gen_random_uuid(),
  product_id   uuid not null references public.products (id) on delete cascade,
  storage_path text not null,
  sort_order   int     not null default 0,
  is_primary   boolean not null default false,
  created_at   timestamptz not null default now()
);

create index if not exists product_images_product_idx
  on public.product_images (product_id, sort_order);

create unique index if not exists product_images_one_primary_idx
  on public.product_images (product_id)
  where is_primary;

-- ── Scan Events ───────────────────────────────────────────────────────────────
create table if not exists public.scan_events (
  id           uuid primary key default gen_random_uuid(),
  product_id   uuid references public.products (id) on delete set null,
  scanned_by   uuid references auth.users (id) on delete set null,
  scanned_role public.user_role,
  scanned_at   timestamptz not null default now(),
  source       text not null check (source in ('camera', 'manual'))
);

create index if not exists scan_events_scanned_at_idx on public.scan_events (scanned_at desc);
create index if not exists scan_events_product_idx    on public.scan_events (product_id);

-- ── Audit Log ─────────────────────────────────────────────────────────────────
create table if not exists public.audit_log (
  id         uuid primary key default gen_random_uuid(),
  actor      uuid references auth.users (id) on delete set null,
  action     text not null,
  entity     text not null,
  entity_id  uuid,
  metadata   jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists audit_log_created_at_idx on public.audit_log (created_at desc);
create index if not exists audit_log_entity_idx     on public.audit_log (entity, entity_id);

-- ── Business Settings (singleton) ────────────────────────────────────────────
create table if not exists public.business_settings (
  id            boolean primary key default true,
  business_name text        not null default 'Maruti Water Solution',
  phone         text        not null default '9081646467',
  address       text        not null default '',
  updated_at    timestamptz not null default now(),
  updated_by    uuid references auth.users (id),
  constraint business_settings_singleton check (id)
);

-- ── Dashboard Banners ─────────────────────────────────────────────────────────
create table if not exists public.dashboard_banners (
  id           uuid primary key default gen_random_uuid(),
  storage_path text not null,
  title        text,
  link_url     text,
  sort_order   integer     not null default 0,
  is_active    boolean     not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

-- ── Complaints ────────────────────────────────────────────────────────────────
create table if not exists public.complaints (
  id              uuid primary key default gen_random_uuid(),
  ticket_number   text not null unique default public.generate_ticket_number(),
  user_id         uuid not null references public.profiles (id) on delete cascade,
  subject         text not null,
  category        public.complaint_category not null,
  product_id      uuid references public.products (id) on delete set null,
  description     text not null,
  priority        public.complaint_priority not null default 'medium',
  status          public.complaint_status   not null default 'open',
  contact_phone   text not null,
  contact_email   text,
  admin_notes     text,
  resolved_at     timestamptz,
  resolved_by     uuid references auth.users (id),
  resolution_notes text,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create index if not exists complaints_user_idx   on public.complaints (user_id);
create index if not exists complaints_status_idx on public.complaints (status);

-- ── Complaint Messages ────────────────────────────────────────────────────────
create table if not exists public.complaint_messages (
  id           uuid primary key default gen_random_uuid(),
  complaint_id uuid not null references public.complaints (id) on delete cascade,
  sender_id    uuid not null references auth.users (id),
  message      text not null,
  is_internal  boolean not null default false,
  created_at   timestamptz not null default now()
);

create index if not exists complaint_messages_complaint_idx
  on public.complaint_messages (complaint_id, created_at);

-- ── Complaint Attachments ─────────────────────────────────────────────────────
create table if not exists public.complaint_attachments (
  id           uuid primary key default gen_random_uuid(),
  complaint_id uuid not null references public.complaints (id) on delete cascade,
  storage_path text not null,
  file_name    text not null,
  file_size    int,
  content_type text,
  created_at   timestamptz not null default now()
);

create index if not exists complaint_attachments_complaint_idx
  on public.complaint_attachments (complaint_id);

-- ── Unit Registrations ────────────────────────────────────────────────────────
create table if not exists public.unit_registrations (
  id                  uuid primary key default gen_random_uuid(),
  unit_id             text,
  product_id          uuid references public.products (id) on delete set null,
  registered_by       uuid not null references public.profiles (id),
  customer_name       text not null,
  customer_phone      text not null,
  customer_city       text not null,
  customer_address    text not null,
  purchase_date       date not null,
  installation_date   date not null,
  warranty_start_date date not null,
  warranty_months     int  not null check (warranty_months >= 0),
  warranty_end_date   date not null,
  invoice_number      text,
  seller_name         text,
  seller_phone        text,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);

create index if not exists unit_registrations_unit_idx    on public.unit_registrations (unit_id);
create index if not exists unit_registrations_product_idx on public.unit_registrations (product_id);
create index if not exists unit_registrations_phone_idx   on public.unit_registrations (customer_phone);

-- ── Unit Services ─────────────────────────────────────────────────────────────
create table if not exists public.unit_services (
  id              uuid primary key default gen_random_uuid(),
  unit_id         text not null,
  service_type    text not null,
  service_date    date not null,
  technician_name text,
  technician_phone text,
  notes           text,
  cost            numeric(10, 2) check (cost is null or cost >= 0),
  created_at      timestamptz not null default now()
);

create index if not exists unit_services_unit_idx on public.unit_services (unit_id);

-- ── Warranty Claims ───────────────────────────────────────────────────────────
create table if not exists public.warranty_claims (
  id              uuid primary key default gen_random_uuid(),
  claim_number    text not null unique default public.generate_claim_number(),
  user_id         uuid not null references public.profiles (id) on delete cascade,
  unit_id         text not null,
  product_id      uuid references public.products (id) on delete set null,
  claim_type      text not null check (claim_type in ('replacement', 'repair', 'refund', 'missing_part', 'other')),
  description     text not null,
  contact_phone   text not null,
  status          text not null default 'submitted' check (status in ('submitted', 'under_review', 'approved', 'rejected', 'in_repair', 'completed')),
  admin_notes     text,
  resolved_at     timestamptz,
  resolved_by     uuid references auth.users (id),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create index if not exists warranty_claims_user_idx   on public.warranty_claims (user_id);
create index if not exists warranty_claims_unit_idx   on public.warranty_claims (unit_id);
create index if not exists warranty_claims_status_idx on public.warranty_claims (status);


-- =============================================================================
-- §4  AUTH HELPER FUNCTIONS
-- =============================================================================
-- Runs after the core tables on purpose. These four are `language sql`, and
-- PostgreSQL parses and validates a SQL-language body at CREATE time rather
-- than on first call, so creating them before public.profiles exists fails
-- outright with:
--
--   ERROR:  relation "public.profiles" does not exist
--
-- which is why this script would not run on a fresh database while they sat
-- in §4's original position. Nothing in §5 calls them, so the order is free.

create or replace function public.auth_role()
returns public.user_role
language sql stable security definer
set search_path = public, pg_temp
as $$
  select p.role from public.profiles p where p.id = auth.uid();
$$;

create or replace function public.auth_status()
returns public.account_status
language sql stable security definer
set search_path = public, pg_temp
as $$
  select p.status from public.profiles p where p.id = auth.uid();
$$;

create or replace function public.is_owner()
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.role   = 'owner'
      and p.status = 'approved'
  );
$$;

create or replace function public.is_approved()
returns boolean
language sql stable security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.profiles p
    where p.id = auth.uid()
      and p.status = 'approved'
  );
$$;

comment on function public.is_owner() is
  'True only for an approved owner. A suspended owner loses all owner rights.';

comment on function public.is_approved() is
  'True only for a signed-in account whose status is approved. Returns false '
  'for anonymous callers, so every policy that must still serve the public '
  'catalogue spells that out as (auth.uid() is null or public.is_approved()).';


-- =============================================================================
-- §6  PRODUCT CODE FUNCTIONS AND TRIGGERS
-- =============================================================================

create or replace function public.product_code_check_char(p_digits text)
returns text language plpgsql immutable as $$
declare
  v_sum int := 0;
  v_len int := length(p_digits);
  v_mod int;
  c char;
begin
  for i in 1..v_len loop
    c := substr(p_digits, i, 1);
    v_sum := v_sum + (ascii(c) - 48) * (v_len - i + 1);
  end loop;
  v_mod := v_sum % 36;
  if v_mod < 10 then
    return chr(48 + v_mod);
  else
    return chr(55 + v_mod);
  end if;
end;
$$;

create or replace function public.generate_product_code(p_category public.product_category)
returns text language plpgsql volatile as $$
declare
  v_prefix text;
  v_digits text;
begin
  v_prefix := case p_category
                when 'domestic'   then 'DOM'
                when 'commercial' then 'COM'
                when 'industrial' then 'IND'
                when 'spare_part' then 'SPR'
                when 'accessory'  then 'ACC'
              end;
  if v_prefix is null then
    raise exception 'Unmapped product category: %', p_category using errcode = '22023';
  end if;
  v_digits := lpad(nextval('public.product_code_seq')::text, 6, '0');
  return 'MWS-' || v_prefix || '-' || v_digits || '-'
        || public.product_code_check_char(v_digits);
end;
$$;

create or replace function public.set_product_code()
returns trigger language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  if new.product_code is null or trim(new.product_code) = '' then
    new.product_code := public.generate_product_code(new.category);
  else
    new.product_code := trim(new.product_code);
  end if;
  return new;
end;
$$;

drop trigger if exists set_product_code on public.products;
create trigger set_product_code
  before insert on public.products
  for each row execute function public.set_product_code();

create or replace function public.freeze_product_code()
returns trigger language plpgsql as $$
begin
  -- Codes stay editable until labels exist, because the owner product form
  -- deliberately supports setting a custom code (see
  -- SupabaseProductRepository.update). Once allocate_product_qr_labels has run
  -- the code is on printed stickers and is a barcode that
  -- lookup_product_by_barcode matches on in its fallback path, so from that
  -- point a change makes the physical labels disagree with the row.
  --
  -- product_qr_labels keys on product_id, not product_code, so existing QR
  -- scans keep resolving either way. It is the printed human-readable code and
  -- the bare-code scan path that break.
  if new.product_code is distinct from old.product_code
     and exists (select 1 from public.product_qr_labels q
                  where q.product_id = old.id)
  then
    raise exception
      'product_code cannot change once QR labels are allocated (% -> %)',
      old.product_code, new.product_code using errcode = '23514';
  end if;

  new.updated_at := now();
  return new;
end;
$$;

drop trigger if exists freeze_product_code on public.products;
create trigger freeze_product_code
  before update on public.products
  for each row execute function public.freeze_product_code();


-- =============================================================================
-- §7  PROFILE TRIGGERS AND GUARDS
-- =============================================================================

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_metadata jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  v_role     public.user_role;
  v_status   public.account_status;
  v_name     text;
  v_firm     text;
  v_phone    text;
  v_city     text;
  v_state    text;
begin
  -- Signup metadata is user-controlled. Owner provisioning requires trusted SQL.
  v_role := case lower(trim(v_metadata ->> 'role'))
              when 'wholesaler' then 'wholesaler'::public.user_role
              else 'retailer'::public.user_role
            end;
  v_status := case v_role
                when 'wholesaler' then 'pending'::public.account_status
                else 'approved'::public.account_status
              end;

  v_name  := coalesce(nullif(trim(v_metadata ->> 'full_name'), ''), nullif(split_part(new.email, '@', 1), ''), 'User');
  v_firm  := coalesce(nullif(trim(v_metadata ->> 'firm_name'), ''), 'Business');
  v_phone := coalesce(trim(v_metadata ->> 'phone'), '');
  v_city  := coalesce(trim(v_metadata ->> 'city'), '');
  v_state := coalesce(nullif(trim(v_metadata ->> 'state'), ''), 'Gujarat');

  insert into public.profiles (
    id, role, status, full_name, firm_name, phone, city, state,
    gst_number, address, created_at, approved_at
  )
  values (
    new.id, v_role, v_status, v_name, v_firm, v_phone, v_city, v_state,
    nullif(trim(v_metadata ->> 'gst_number'), ''),
    nullif(trim(v_metadata ->> 'address'), ''),
    coalesce(new.created_at, now()),
    case when v_status = 'approved' then now() else null end
  )
  on conflict (id) do nothing;

  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();


-- =============================================================================
-- §8  BUSINESS SETTINGS TRIGGER
-- =============================================================================

create or replace function public.touch_business_settings()
returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  new.updated_by := auth.uid();
  return new;
end;
$$;

drop trigger if exists business_settings_touch on public.business_settings;
create trigger business_settings_touch
  before update on public.business_settings
  for each row execute function public.touch_business_settings();


-- =============================================================================
-- §9  CATALOG VIEWS
-- =============================================================================

create or replace view public.catalog_images_view as
select
  pi.id,
  pi.product_id,
  pi.storage_path,
  pi.sort_order,
  pi.is_primary
from public.product_images pi
join public.products p on p.id = pi.product_id
where p.is_active = true
  and (auth.uid() is null or public.is_approved());

alter table public.products add column if not exists customer_price numeric(10,2)
  check (customer_price is null or customer_price > 0);

-- Keep server writes consistent with the owner form, even during an upgrade.
do $price_limit$
begin
  if not exists (select from pg_constraint where conrelid = 'public.products'::regclass
                 and conname = 'products_customer_price_limit') then
    alter table public.products add constraint products_customer_price_limit
      check (customer_price is null or
        (customer_price > 0 and customer_price < 'NaN'::numeric
          and (mrp is null or (mrp > 0 and customer_price <= mrp))));
  end if;
end;
$price_limit$;

-- Keep existing clients' column order. Both old trade columns are deliberately
-- blank. Only the owner can query the products table, including via Realtime.
create or replace view public.catalog_view with (security_barrier=true) as
select p.id, p.product_code, p.name, p.model_number, p.category, p.description,
       p.capacity, p.specifications, p.mrp,
       coalesce(p.customer_price, case when p.mrp > 0 then p.mrp end)::numeric(10,2) as price,
       null::numeric(10,2) as wholesale_price, null::numeric(10,2) as retail_price,
       p.warranty_months, p.in_stock, p.is_active, p.stock_quantity, p.created_at, p.updated_at,
       (select pi.storage_path from public.product_images pi where pi.product_id = p.id
        order by pi.is_primary desc, pi.sort_order, pi.id limit 1) as primary_image_path,
       coalesce(p.customer_price, case when p.mrp > 0 then p.mrp end)::numeric(10,2) as customer_price
from public.products p
where p.is_active and (auth.uid() is null or public.is_approved());

create or replace view public.dealer_prices_view with (security_barrier=true) as
select p.product_code, p.name, p.model_number,
       case public.auth_role() when 'wholesaler' then p.wholesale_price end as price,
       (select pi.storage_path from public.product_images pi where pi.product_id = p.id
        order by pi.is_primary desc, pi.sort_order, pi.id limit 1) as primary_image_path
from public.products p
where p.is_active and auth.uid() is not null and public.is_approved()
  and public.auth_role() = 'wholesaler';

revoke all on public.catalog_view, public.catalog_images_view, public.dealer_prices_view
  from public, anon, authenticated;
grant select on public.catalog_view, public.catalog_images_view to anon, authenticated;
grant select on public.dealer_prices_view to authenticated;

-- =============================================================================
-- §10  AUDIT LOG WRITER
-- =============================================================================

create or replace function public.write_audit_log(
  p_action    text,
  p_entity    text,
  p_entity_id uuid,
  p_metadata  jsonb default '{}'::jsonb
)
returns void language plpgsql security definer
set search_path = public, pg_temp
as $$
begin
  insert into public.audit_log (actor, action, entity, entity_id, metadata)
  values (auth.uid(), p_action, p_entity, p_entity_id,
          coalesce(p_metadata, '{}'::jsonb));
end;
$$;


-- =============================================================================
-- §11  ROW-LEVEL SECURITY POLICIES
-- =============================================================================

alter table public.profiles             enable row level security;
alter table public.products             enable row level security;
alter table public.product_qr_labels    enable row level security;
alter table public.product_images       enable row level security;
alter table public.scan_events          enable row level security;
alter table public.audit_log            enable row level security;
alter table public.business_settings    enable row level security;
alter table public.dashboard_banners    enable row level security;
alter table public.complaints           enable row level security;
alter table public.complaint_messages   enable row level security;
alter table public.complaint_attachments enable row level security;
alter table public.unit_registrations   enable row level security;
alter table public.unit_services        enable row level security;
alter table public.warranty_claims      enable row level security;

-- ── profiles ──
drop policy if exists profiles_select_own   on public.profiles;
drop policy if exists profiles_select_owner on public.profiles;
drop policy if exists profiles_update_own   on public.profiles;
drop policy if exists profiles_update_owner on public.profiles;

create policy profiles_select_own on public.profiles
  for select to authenticated using (id = auth.uid());

create policy profiles_select_owner on public.profiles
  for select to authenticated using (public.is_owner());

create policy profiles_update_own on public.profiles
  for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create policy profiles_update_owner on public.profiles
  for update to authenticated
  using (public.is_owner()) with check (public.is_owner());

-- ── products ──
drop policy if exists products_select       on public.products;
drop policy if exists products_owner_insert on public.products;
drop policy if exists products_owner_update on public.products;
drop policy if exists products_owner_delete on public.products;

create policy products_select on public.products for select to authenticated using (public.is_owner());
-- Enforce owner access even if legacy permissive policies remain in place.
alter table public.products enable row level security;
drop policy if exists products_owner_read_only on public.products;
drop policy if exists products_owner_guard on public.products;
create policy products_owner_guard on public.products as restrictive for all
  to anon, authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.products from public, anon, authenticated;
grant select, insert, update, delete on public.products to authenticated;

create policy products_owner_insert on public.products
  for insert to authenticated with check (public.is_owner());

create policy products_owner_update on public.products
  for update to authenticated
  using (public.is_owner()) with check (public.is_owner());

create policy products_owner_delete on public.products
  for delete to authenticated using (public.is_owner());

-- ── product_qr_labels (Owner only direct table access) ──
drop policy if exists product_qr_labels_owner_all on public.product_qr_labels;
drop policy if exists product_qr_labels_select    on public.product_qr_labels;
drop policy if exists product_qr_labels_insert    on public.product_qr_labels;
drop policy if exists product_qr_labels_update    on public.product_qr_labels;
drop policy if exists product_qr_labels_delete    on public.product_qr_labels;

create policy product_qr_labels_owner_all on public.product_qr_labels
  for all to authenticated
  using (public.is_owner())
  with check (public.is_owner());

-- ── product_images ──
drop policy if exists product_images_owner_select on public.product_images;
drop policy if exists product_images_owner_insert on public.product_images;
drop policy if exists product_images_owner_update on public.product_images;
drop policy if exists product_images_owner_delete on public.product_images;

create policy product_images_owner_select on public.product_images
  for select to authenticated using (public.is_owner());

create policy product_images_owner_insert on public.product_images
  for insert to authenticated with check (public.is_owner());

create policy product_images_owner_update on public.product_images
  for update to authenticated
  using (public.is_owner()) with check (public.is_owner());

create policy product_images_owner_delete on public.product_images
  for delete to authenticated using (public.is_owner());

-- ── scan_events ──
drop policy if exists scan_events_insert_approved on public.scan_events;
drop policy if exists scan_events_select_owner    on public.scan_events;

create policy scan_events_insert_approved on public.scan_events
  for insert to authenticated
  with check (public.is_approved() and scanned_by = auth.uid());

create policy scan_events_select_owner on public.scan_events
  for select to authenticated using (public.is_owner());

-- ── audit_log ──
drop policy if exists audit_log_select_owner on public.audit_log;
create policy audit_log_select_owner on public.audit_log
  for select to authenticated using (public.is_owner());

-- ── business_settings ──
drop policy if exists business_settings_select on public.business_settings;
drop policy if exists business_settings_update on public.business_settings;

create policy business_settings_select on public.business_settings
  for select to authenticated using (public.is_approved());

create policy business_settings_update on public.business_settings
  for update to authenticated
  using (public.is_owner()) with check (public.is_owner());

-- ── dashboard_banners ──
drop policy if exists dashboard_banners_select on public.dashboard_banners;
drop policy if exists dashboard_banners_insert on public.dashboard_banners;
drop policy if exists dashboard_banners_update on public.dashboard_banners;
drop policy if exists dashboard_banners_delete on public.dashboard_banners;

create policy dashboard_banners_select on public.dashboard_banners
  for select using (is_active = true or public.is_owner());

create policy dashboard_banners_insert on public.dashboard_banners
  for insert to authenticated with check (public.is_owner());

create policy dashboard_banners_update on public.dashboard_banners
  for update to authenticated
  using (public.is_owner()) with check (public.is_owner());

create policy dashboard_banners_delete on public.dashboard_banners
  for delete to authenticated using (public.is_owner());

-- ── complaints ──
drop policy if exists complaints_select on public.complaints;
drop policy if exists complaints_insert on public.complaints;
drop policy if exists complaints_update on public.complaints;

create policy complaints_select on public.complaints
  for select to authenticated
  using (public.is_owner() or (public.is_approved() and user_id = auth.uid()));

create policy complaints_insert on public.complaints
  for insert to authenticated
  with check (public.is_approved() and user_id = auth.uid());

create policy complaints_update on public.complaints
  for update to authenticated using (public.is_owner());

-- ── complaint_messages ──
drop policy if exists complaint_messages_select on public.complaint_messages;
drop policy if exists complaint_messages_insert on public.complaint_messages;

create policy complaint_messages_select on public.complaint_messages
  for select to authenticated
  using (
    public.is_owner()
    or (
      public.is_approved()
      and not is_internal
      and exists (
        select 1 from public.complaints c
        where c.id = complaint_id and c.user_id = auth.uid()
      )
    )
  );

create policy complaint_messages_insert on public.complaint_messages
  for insert to authenticated
  with check (
    sender_id = auth.uid()
    and (
      public.is_owner()
      or (
        public.is_approved()
        and not is_internal
        and exists (
          select 1 from public.complaints c
          where c.id = complaint_id and c.user_id = auth.uid()
        )
      )
    )
  );

-- ── complaint_attachments ──
drop policy if exists complaint_attachments_select on public.complaint_attachments;
drop policy if exists complaint_attachments_insert on public.complaint_attachments;

create policy complaint_attachments_select on public.complaint_attachments
  for select to authenticated
  using (
    public.is_owner()
    or (
      public.is_approved()
      and exists (
        select 1 from public.complaints c
        where c.id = complaint_id and c.user_id = auth.uid()
      )
    )
  );

create policy complaint_attachments_insert on public.complaint_attachments
  for insert to authenticated
  with check (
    public.is_owner()
    or (
      public.is_approved()
      and exists (
        select 1 from public.complaints c
        where c.id = complaint_id and c.user_id = auth.uid()
      )
    )
  );

-- ── unit_registrations ──
drop policy if exists unit_registrations_select on public.unit_registrations;
drop policy if exists unit_registrations_insert on public.unit_registrations;
drop policy if exists unit_registrations_update on public.unit_registrations;
drop policy if exists unit_registrations_delete on public.unit_registrations;

create policy unit_registrations_select on public.unit_registrations
  for select to authenticated
  using (public.is_owner() or (public.is_approved() and registered_by = auth.uid()));

create policy unit_registrations_insert on public.unit_registrations
  for insert to authenticated
  with check (public.is_owner() or (public.is_approved() and registered_by = auth.uid()));

create policy unit_registrations_update on public.unit_registrations
  for update to authenticated
  using (public.is_owner() or (public.is_approved() and registered_by = auth.uid()))
  with check (public.is_owner() or (public.is_approved() and registered_by = auth.uid()));

create policy unit_registrations_delete on public.unit_registrations
  for delete to authenticated
  using (public.is_owner() or (public.is_approved() and registered_by = auth.uid()));

-- ── unit_services ──
drop policy if exists unit_services_select on public.unit_services;
drop policy if exists unit_services_insert on public.unit_services;

create policy unit_services_select on public.unit_services
  for select using (public.is_approved());

create policy unit_services_insert on public.unit_services
  for insert with check (public.is_approved());

-- ── warranty_claims ──
drop policy if exists warranty_claims_select on public.warranty_claims;
drop policy if exists warranty_claims_insert on public.warranty_claims;
drop policy if exists warranty_claims_update on public.warranty_claims;

create policy warranty_claims_select on public.warranty_claims
  for select to authenticated
  using (public.is_owner() or (public.is_approved() and user_id = auth.uid()));

create policy warranty_claims_insert on public.warranty_claims
  for insert to authenticated
  with check (public.is_approved() and user_id = auth.uid());

create policy warranty_claims_update on public.warranty_claims
  for update to authenticated using (public.is_owner());


-- =============================================================================
-- §12  STORAGE BUCKETS AND POLICIES
-- =============================================================================

insert into storage.buckets (id, name, public)
values ('product-images', 'product-images', false)
on conflict (id) do update set public = excluded.public;

drop policy if exists product_images_read   on storage.objects;
drop policy if exists product_images_insert on storage.objects;
drop policy if exists product_images_update on storage.objects;
drop policy if exists product_images_delete on storage.objects;

create policy product_images_read on storage.objects
  for select to public
  using (bucket_id = 'product-images'
        and (auth.uid() is null or public.is_approved()));

create policy product_images_insert on storage.objects
  for insert to authenticated
  with check (bucket_id = 'product-images' and public.is_owner());

create policy product_images_update on storage.objects
  for update to authenticated
  using   (bucket_id = 'product-images' and public.is_owner())
  with check (bucket_id = 'product-images' and public.is_owner());

create policy product_images_delete on storage.objects
  for delete to authenticated
  using (bucket_id = 'product-images' and public.is_owner());

insert into storage.buckets (id, name, public)
values ('dashboard-banners', 'dashboard-banners', true)
on conflict (id) do update set public = true;

drop policy if exists dashboard_banners_storage_read   on storage.objects;
drop policy if exists dashboard_banners_storage_insert on storage.objects;
drop policy if exists dashboard_banners_storage_update on storage.objects;
drop policy if exists dashboard_banners_storage_delete on storage.objects;

create policy dashboard_banners_storage_read on storage.objects
  for select to public
  using (bucket_id = 'dashboard-banners');

create policy dashboard_banners_storage_insert on storage.objects
  for insert to authenticated
  with check (bucket_id = 'dashboard-banners' and public.is_owner());

create policy dashboard_banners_storage_update on storage.objects
  for update to authenticated
  using   (bucket_id = 'dashboard-banners' and public.is_owner())
  with check (bucket_id = 'dashboard-banners' and public.is_owner());

create policy dashboard_banners_storage_delete on storage.objects
  for delete to authenticated
  using (bucket_id = 'dashboard-banners' and public.is_owner());

insert into storage.buckets (id, name, public)
values ('complaint-attachments', 'complaint-attachments', false)
on conflict (id) do update set public = false;

drop policy if exists complaint_attachments_storage_read   on storage.objects;
drop policy if exists complaint_attachments_storage_insert on storage.objects;
drop policy if exists complaint_attachments_storage_delete on storage.objects;

create policy complaint_attachments_storage_read on storage.objects
  for select to authenticated
  using (
    bucket_id = 'complaint-attachments'
    and (
      public.is_owner()
      or (
        public.is_approved()
        and exists (
          select 1 from public.complaints c
          where c.id::text = (storage.foldername(name))[1]
            and c.user_id = auth.uid()
        )
      )
    )
  );

create policy complaint_attachments_storage_insert on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'complaint-attachments'
    and (
      public.is_owner()
      or (
        public.is_approved()
        and exists (
          select 1 from public.complaints c
          where c.id::text = (storage.foldername(name))[1]
            and c.user_id = auth.uid()
        )
      )
    )
  );

create policy complaint_attachments_storage_delete on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'complaint-attachments'
    and (
      public.is_owner()
      or (
        public.is_approved()
        and exists (
          select 1 from public.complaints c
          where c.id::text = (storage.foldername(name))[1]
            and c.user_id = auth.uid()
        )
      )
    )
  );


-- =============================================================================
-- §13  OWNER-ONLY RPCs
-- =============================================================================

create or replace function public.approve_dealer(p_user uuid, p_role public.user_role)
returns public.profiles language plpgsql security definer
set search_path = public, pg_temp
as $fn$
declare v_profile public.profiles;
begin
  if not public.is_owner() then
    raise exception 'Only the owner may approve dealers' using errcode = '42501';
  end if;
  if p_role not in ('wholesaler', 'retailer') then
    raise exception 'A dealer may only be approved as wholesaler or retailer' using errcode = '22023';
  end if;
  update public.profiles
    set role = p_role, status = 'approved', approved_at = now(),
        approved_by = auth.uid(), rejection_reason = null
  where id = p_user returning * into v_profile;
  if v_profile.id is null then
    raise exception 'No profile found for user %', p_user using errcode = 'P0002';
  end if;
  perform public.write_audit_log('dealer.approved', 'profile', p_user,
    jsonb_build_object('role', p_role));
  return v_profile;
end; $fn$;

create or replace function public.reject_dealer(p_user uuid, p_reason text)
returns public.profiles language plpgsql security definer
set search_path = public, pg_temp
as $fn$
declare v_profile public.profiles;
begin
  if not public.is_owner() then
    raise exception 'Only the owner may reject dealers' using errcode = '42501';
  end if;
  if coalesce(trim(p_reason), '') = '' then
    raise exception 'A rejection reason is required' using errcode = '22023';
  end if;
  update public.profiles
    set status = 'rejected', rejection_reason = trim(p_reason),
        approved_at = null, approved_by = auth.uid()
  where id = p_user returning * into v_profile;
  if v_profile.id is null then
    raise exception 'No profile found for user %', p_user using errcode = 'P0002';
  end if;
  perform public.write_audit_log('dealer.rejected', 'profile', p_user,
    jsonb_build_object('reason', trim(p_reason)));
  return v_profile;
end; $fn$;

create or replace function public.suspend_dealer(p_user uuid)
returns public.profiles language plpgsql security definer
set search_path = public, pg_temp
as $fn$
declare v_profile public.profiles;
begin
  if not public.is_owner() then
    raise exception 'Only the owner may suspend dealers' using errcode = '42501';
  end if;
  if p_user = auth.uid() then
    raise exception 'The owner cannot suspend their own account' using errcode = '22023';
  end if;
  update public.profiles set status = 'suspended'
  where id = p_user returning * into v_profile;
  if v_profile.id is null then
    raise exception 'No profile found for user %', p_user using errcode = 'P0002';
  end if;
  perform public.write_audit_log('dealer.suspended', 'profile', p_user);
  return v_profile;
end; $fn$;

create or replace function public.reactivate_dealer(p_user uuid)
returns public.profiles language plpgsql security definer
set search_path = public, pg_temp
as $fn$
declare v_profile public.profiles;
begin
  if not public.is_owner() then
    raise exception 'Only the owner may reactivate dealers' using errcode = '42501';
  end if;
  update public.profiles
    set status = 'approved', rejection_reason = null
  where id = p_user returning * into v_profile;
  if v_profile.id is null then
    raise exception 'No profile found for user %', p_user using errcode = 'P0002';
  end if;
  perform public.write_audit_log('dealer.reactivated', 'profile', p_user);
  return v_profile;
end; $fn$;

create or replace function public.set_dealer_role(p_user uuid, p_role public.user_role)
returns public.profiles language plpgsql security definer
set search_path = public, pg_temp
as $fn$
declare v_profile public.profiles;
begin
  if not public.is_owner() then
    raise exception 'Only the owner may change dealer roles' using errcode = '42501';
  end if;
  if p_role not in ('wholesaler', 'retailer') then
    raise exception 'A dealer role may only be changed to wholesaler or retailer' using errcode = '22023';
  end if;
  update public.profiles set role = p_role
  where id = p_user returning * into v_profile;
  if v_profile.id is null then
    raise exception 'No profile found for user %', p_user using errcode = 'P0002';
  end if;
  perform public.write_audit_log('dealer.role_changed', 'profile', p_user,
    jsonb_build_object('new_role', p_role));
  return v_profile;
end; $fn$;

drop function if exists public.top_scanned_products(int, int);
create or replace function public.top_scanned_products(p_limit int default 5, p_days int default 30)
returns table (
  product_id uuid, product_name text, product_code text,
  category public.product_category, scan_count bigint
) language plpgsql security definer
set search_path = public, pg_temp
as $fn$
begin
  if not public.is_owner() then
    raise exception 'Only the owner may access scan analytics' using errcode = '42501';
  end if;
  return query
  select p.id, p.name, p.product_code, p.category, count(s.id) as scan_count
  from public.scan_events s
  join public.products p on p.id = s.product_id
  where s.scanned_at >= (now() - (p_days || ' days')::interval)
  group by p.id, p.name, p.product_code, p.category
  order by scan_count desc, p.name asc
  limit p_limit;
end; $fn$;

drop function if exists public.recent_dealer_activity(int);
create or replace function public.recent_dealer_activity(p_limit int default 10)
returns table (
  user_id uuid, full_name text, firm_name text, phone text,
  role public.user_role, status public.account_status,
  last_activity timestamptz, activity_type text
) language plpgsql security definer
set search_path = public, pg_temp
as $fn$
begin
  if not public.is_owner() then
    raise exception 'Only the owner may access dealer analytics' using errcode = '42501';
  end if;
  return query
  with latest as (
    select distinct on (p.id)
      p.id as user_id, p.full_name, p.firm_name, p.phone, p.role, p.status,
      coalesce(s.scanned_at, p.created_at) as last_activity,
      case when s.scanned_at is not null then 'scan' else 'signup' end as activity_type
    from public.profiles p
    left join public.scan_events s on s.scanned_by = p.id
    where p.role <> 'owner'
    order by p.id, s.scanned_at desc nulls last
  )
  select l.* from latest l order by l.last_activity desc limit p_limit;
end; $fn$;

drop function if exists public.dealer_counts();
create or replace function public.dealer_counts()
returns table (wholesaler_count bigint, retailer_count bigint, pending_count bigint, suspended_count bigint)
language plpgsql security definer
set search_path = public, pg_temp
as $fn$
begin
  if not public.is_owner() then
    raise exception 'Only the owner may view dealer counts' using errcode = '42501';
  end if;
  return query
  select
    count(*) filter (where role = 'wholesaler' and status = 'approved') as wholesaler_count,
    count(*) filter (where role = 'retailer'   and status = 'approved') as retailer_count,
    count(*) filter (where status = 'pending') as pending_count,
    count(*) filter (where status = 'suspended' and role <> 'owner') as suspended_count
  from public.profiles;
end; $fn$;

drop function if exists public.dealer_activity(uuid);
create or replace function public.dealer_activity(p_user uuid)
returns jsonb language plpgsql security definer
set search_path = public, pg_temp
as $fn$
declare
  v_scan_count bigint;
  v_last_scan  timestamptz;
  v_registered timestamptz;
begin
  if not public.is_owner() then
    raise exception 'Only the owner may view dealer activity' using errcode = '42501';
  end if;
  select created_at into v_registered from public.profiles where id = p_user;
  if v_registered is null then
    raise exception 'No profile found for user %', p_user using errcode = 'P0002';
  end if;
  select count(*), max(scanned_at) into v_scan_count, v_last_scan
  from public.scan_events where scanned_by = p_user;
  return jsonb_build_object(
    'registered_at', v_registered,
    'total_scans',   v_scan_count,
    'last_scan_at',  v_last_scan
  );
end; $fn$;

drop function if exists public.dealer_email(uuid);
create or replace function public.dealer_email(p_user uuid)
returns text language plpgsql security definer
set search_path = public, pg_temp
as $fn$
declare v_email text;
begin
  if not public.is_owner() then
    raise exception 'Only the owner may view dealer email addresses' using errcode = '42501';
  end if;
  select email into v_email from auth.users where id = p_user;
  if v_email is null then
    raise exception 'No auth record found for user %', p_user using errcode = 'P0002';
  end if;
  return v_email;
end; $fn$;


-- =============================================================================
-- §14  UNIT / WARRANTY / QR RPCs
-- =============================================================================

-- ── allocate_product_qr_labels ──
drop function if exists public.allocate_product_qr_labels(uuid, int);
create or replace function public.allocate_product_qr_labels(
  p_product_id uuid,
  p_count int
)
returns jsonb
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_prefix text;
  v_start_seq int;
  v_labels jsonb;
begin
  if not public.is_owner() then
    raise exception 'Owner required' using errcode = '42501';
  end if;
  if coalesce(p_count, 0) <= 0 then
    return '[]'::jsonb;
  end if;

  -- Serialize allocations per product before reading the latest sequence.
  select product_code into v_prefix
  from public.products where id = p_product_id for update;
  if not found then
    raise exception 'Product not found' using errcode = 'P0002';
  end if;

  select coalesce(max(sequence_number), 0) into v_start_seq
  from public.product_qr_labels
  where product_id = p_product_id;

  -- lpad truncates longer input. Keep at least three digits, including 1000+.
  with inserted as (
    insert into public.product_qr_labels (product_id, qr_code, sequence_number)
    select p_product_id, v_prefix || '-' || lpad(n::text, greatest(3, length(n::text)), '0'), n
    from generate_series(v_start_seq + 1, v_start_seq + p_count) as batch(n)
    returning qr_code, sequence_number
  )
  select jsonb_agg(qr_code order by sequence_number) into v_labels from inserted;

  return v_labels;
end;
$$;

-- ── fetch_product_qr_labels ──
drop function if exists public.fetch_product_qr_labels(uuid);
create or replace function public.fetch_product_qr_labels(p_product_id uuid)
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_labels jsonb;
begin
  if not public.is_owner() then
    raise exception 'Owner required' using errcode = '42501';
  end if;

  select jsonb_agg(qr_code order by sequence_number asc) into v_labels
  from public.product_qr_labels
  where product_id = p_product_id;

  return coalesce(v_labels, '[]'::jsonb);
end;
$$;

-- ── lookup_product_by_barcode ──
drop function if exists public.lookup_product_by_barcode(text);
create or replace function public.lookup_product_by_barcode(p_barcode text)
returns jsonb
language plpgsql volatile security definer
set search_path = public, pg_temp
as $$
declare
  v_reg          record;
  v_prod         record;
  v_clean_serial text;
begin
  v_clean_serial := upper(trim(p_barcode));

  if v_clean_serial is null or v_clean_serial = ''
     or (auth.uid() is not null and not public.is_approved()) then
    return null;
  end if;

  -- 1. Check dedicated product_qr_labels table first (Authoritative mapping)
  select p.id, p.name, p.product_code, p.model_number, p.category, p.warranty_months, p.description, p.stock_quantity
  into v_prod
  from public.product_qr_labels q
  join public.products p on p.id = q.product_id
  where upper(q.qr_code) = v_clean_serial
    and (p.is_active or public.is_owner())
  limit 1;

  -- 2. If not found in product_qr_labels, check products table exact matches
  if v_prod.id is null then
    select p.id, p.name, p.product_code, p.model_number, p.category, p.warranty_months, p.description, p.stock_quantity
    into v_prod
    from public.products p
    where (upper(p.product_code) = v_clean_serial
        or upper(p.model_number) = v_clean_serial
        or p.id::text = lower(trim(p_barcode)))
      and (p.is_active or public.is_owner())
    limit 1;
  end if;

  if v_prod.id is not null then
    select r.* into v_reg
    from public.unit_registrations r
    where upper(trim(r.unit_id::text)) = v_clean_serial
      and (r.product_id is null or r.product_id = v_prod.id)
    order by r.created_at desc, r.id desc
    limit 1;

    return jsonb_build_object(
      'unit_id',                coalesce(v_clean_serial, v_prod.product_code),
      'serial_number',          coalesce(v_clean_serial, v_prod.product_code),
      'status',                 case when v_reg.id is not null then 'registered' else 'available' end,
      'manufactured_at',        now(),
      'product_id',             v_prod.id,
      'product_name',           v_prod.name,
      'product_code',           v_prod.product_code,
      'model_number',           v_prod.model_number,
      'category',               v_prod.category,
      'description',            v_prod.description,
      'stock_quantity',         coalesce(v_prod.stock_quantity, 0),
      'default_warranty_months', coalesce(v_prod.warranty_months, 12),
      -- Keep registered status visible so a redacted unit cannot look available.
      'registration', case when v_reg.id is not null and
        (public.is_owner() or (public.is_approved() and v_reg.registered_by = auth.uid()))
      then jsonb_build_object(
        'id',                 v_reg.id,
        'registered_by',      v_reg.registered_by,
        'customer_name',      v_reg.customer_name,
        'customer_phone',     v_reg.customer_phone,
        'customer_city',      v_reg.customer_city,
        'customer_address',   v_reg.customer_address,
        'purchase_date',      v_reg.purchase_date,
        'installation_date',  v_reg.installation_date,
        'warranty_start_date',v_reg.warranty_start_date,
        'warranty_months',    v_reg.warranty_months,
        'warranty_end_date',  (v_reg.warranty_start_date + (v_reg.warranty_months || ' months')::interval),
        'invoice_number',     v_reg.invoice_number,
        'seller_name',        v_reg.seller_name,
        'seller_phone',       v_reg.seller_phone,
        'created_at',         v_reg.created_at
      ) else null end
    );
  end if;

  return null;
end;
$$;

-- ── record_product_scan_dispatch is installed below with stock controls.

-- ── get_warranty_claim_details ──
drop function if exists public.get_warranty_claim_details(uuid);
create or replace function public.get_warranty_claim_details(p_claim_id uuid)
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_claim record;
  v_prod  record;
  v_serial text;
  v_product_id uuid;
  v_user  record;
  v_reg   record;
  v_res   jsonb;
begin
  select c.* into v_claim from public.warranty_claims c
  where c.id = p_claim_id
    and (public.is_owner() or (public.is_approved() and c.user_id = auth.uid()));
  if not found then return null; end if;

  -- Retain the saved product. For an unlinked claim, only use a single
  -- exact match. A batch prefix can belong to a different product.
  v_serial := nullif(upper(btrim(v_claim.unit_id)), '');
  v_product_id := v_claim.product_id;
  if v_product_id is null and v_serial is not null then
    select (array_agg(matches.product_id))[1] into v_product_id
    from (
      select q.product_id from public.product_qr_labels q
       where upper(btrim(q.qr_code)) = v_serial
      union
      select p.id from public.products p
       where upper(btrim(p.product_code)) = v_serial
          or upper(btrim(p.model_number)) = v_serial
          or upper(p.id::text) = v_serial
    ) matches
    having count(*) = 1;
  end if;

  select p.id, p.name, p.model_number, p.product_code, p.category, p.description
  into v_prod from public.products p
  where p.id = v_product_id;

  select pr.full_name, pr.phone, pr.firm_name, pr.role
  into v_user from public.profiles pr where pr.id = v_claim.user_id;

  select r.* into v_reg from public.unit_registrations r
  where upper(btrim(r.unit_id)) = v_serial
    and (r.product_id is null or r.product_id = v_product_id)
    and (public.is_owner() or (public.is_approved() and r.registered_by = auth.uid()))
  order by r.created_at desc, r.id desc
  limit 1;

  v_res := jsonb_build_object(
    'id',             v_claim.id,
    'claim_number',   v_claim.claim_number,
    'claim_type',     v_claim.claim_type,
    'description',    v_claim.description,
    'contact_phone',  v_claim.contact_phone,
    'status',         v_claim.status,
    'admin_notes',    v_claim.admin_notes,
    'created_at',     v_claim.created_at,
    'updated_at',     v_claim.updated_at,
    'user_id',        v_claim.user_id,
    'user_full_name', v_user.full_name,
    'user_company',   v_user.firm_name,
    'user_phone',     v_user.phone,
    'user_role',      v_user.role,
    'unit_id',        v_claim.unit_id,
    'serial_number',  v_claim.unit_id,
    'product_id',     v_prod.id,
    'product_name',   v_prod.name,
    'model_number',   v_prod.model_number,
    'category',       v_prod.category,
    'registration', case when v_reg.id is not null then jsonb_build_object(
      'id',               v_reg.id,
      'customer_name',    v_reg.customer_name,
      'customer_phone',   v_reg.customer_phone,
      'installation_date',v_reg.installation_date,
      'warranty_months',  v_reg.warranty_months
    ) else null end
  );

  return v_res;
end;
$$;


-- =============================================================================
-- §15  REALTIME PUBLICATION
-- =============================================================================

do $$
declare
  t text;
  tables text[] := array[
    'profiles', 'products', 'product_images', 'scan_events',
    'business_settings', 'dashboard_banners', 'complaints',
    'complaint_messages', 'complaint_attachments', 'unit_registrations',
    'unit_services', 'warranty_claims'
  ];
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    create publication supabase_realtime;
  end if;

  foreach t in array tables loop
    if not exists (
      select 1 from pg_publication_tables
      where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t
    ) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end
$$;


-- =============================================================================
-- §16  GRANT / REVOKE LOCKDOWN
-- =============================================================================

do $revoke_anon$
declare v_sig text;
begin
  for v_sig in
    select p.oid::regprocedure::text
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
  loop
    execute format('revoke all on function %s from public, anon', v_sig);
  end loop;
end $revoke_anon$;

grant execute on function public.auth_role()   to anon, authenticated;
grant execute on function public.auth_status() to anon, authenticated;
grant execute on function public.is_owner()    to anon, authenticated;
grant execute on function public.is_approved() to anon, authenticated;

grant execute on function public.approve_dealer(uuid, public.user_role)  to authenticated;
grant execute on function public.reject_dealer(uuid, text)               to authenticated;
grant execute on function public.suspend_dealer(uuid)                    to authenticated;
grant execute on function public.reactivate_dealer(uuid)                 to authenticated;
grant execute on function public.set_dealer_role(uuid, public.user_role) to authenticated;
grant execute on function public.top_scanned_products(int, int)          to authenticated;
grant execute on function public.recent_dealer_activity(int)             to authenticated;
grant execute on function public.dealer_counts()                         to authenticated;
grant execute on function public.dealer_activity(uuid)                   to authenticated;
grant execute on function public.dealer_email(uuid)                      to authenticated;

grant execute on function public.product_code_check_char(text) to authenticated;

grant execute on function public.generate_ticket_number()           to authenticated;
grant execute on function public.generate_claim_number()            to authenticated;
grant usage, select on sequence public.complaint_ticket_seq         to authenticated;
grant usage, select on sequence public.warranty_claim_seq           to authenticated;
grant execute on function public.get_warranty_claim_details(uuid)   to authenticated;
grant execute on function public.lookup_product_by_barcode(text)    to authenticated, anon;
grant execute on function public.allocate_product_qr_labels(uuid, int) to authenticated;
grant execute on function public.fetch_product_qr_labels(uuid)      to authenticated;

-- Table and view grants (RLS policies govern row-level access)
-- Owner access to products and read-only catalogue grants are defined above.
grant select, insert, update, delete on public.product_images  to authenticated, anon;
grant select, insert, update, delete on public.product_qr_labels to authenticated;
grant select                         on public.catalog_view     to authenticated, anon;
grant select                         on public.catalog_images_view to authenticated, anon;
-- Role changes and approvals go through the owner-only RPCs.
revoke insert, update, delete, truncate on public.profiles from public, anon, authenticated;
grant select on public.profiles to authenticated;
grant update (full_name, firm_name, phone, city, state, gst_number, address)
  on public.profiles to authenticated;

-- Internal functions kept revoked:
revoke all on function public.handle_new_user()                 from public, authenticated;
revoke all on function public.set_product_code()                from public, authenticated;
revoke all on function public.freeze_product_code()             from public, authenticated;
revoke all on function public.touch_business_settings()         from public, authenticated;
revoke all on function public.write_audit_log(text, text, uuid, jsonb) from public, authenticated;
revoke all on function public.generate_product_code(public.product_category) from public, authenticated;
revoke all on sequence public.product_code_seq from public, anon, authenticated;


-- =============================================================================
-- §17  SEED
-- =============================================================================

insert into public.business_settings (id) values (true)
  on conflict (id) do nothing;

-- Product image management and complaint fields (0033)
-- Restore fields used by the existing complaint search and form.
alter table public.complaints add column if not exists reference_number text;
alter table public.complaints add column if not exists unit_id text;

-- Swap image metadata in a single database transaction after storage copies
-- have succeeded. Any validation/constraint failure preserves the old gallery.
create or replace function public.set_product_images(p_product_id uuid, p_images jsonb)
returns void language plpgsql security definer set search_path = public, pg_temp as $fn$
declare item jsonb;
begin
  if not public.is_owner() then raise exception 'Owner required' using errcode='42501'; end if;
  perform 1 from public.products where id=p_product_id for update;
  if not found then raise exception 'Product unavailable' using errcode='P0002'; end if;
  if jsonb_typeof(p_images) is distinct from 'array' or jsonb_array_length(p_images)>6 then
    raise exception 'Invalid gallery' using errcode='22023';
  end if;
  if jsonb_array_length(p_images)>0 and
     (select count(*) from jsonb_array_elements(p_images) i where i->'is_primary'='true'::jsonb) <> 1 then
    raise exception 'Choose one primary image' using errcode='22023';
  end if;
  if (select count(distinct i->>'storage_path') from jsonb_array_elements(p_images) i) <> jsonb_array_length(p_images) then
    raise exception 'Invalid or duplicate image' using errcode='22023';
  end if;
  for item in select value from jsonb_array_elements(p_images) loop
    if not exists(select 1 from public.product_images where product_id=p_product_id and storage_path=item->>'storage_path')
       and (item->>'storage_path' !~ ('^products/'||p_product_id::text||'/[a-zA-Z0-9_-]+[.]jpg$')
            or not exists(select 1 from storage.objects o where o.bucket_id='product-images' and o.name=item->>'storage_path')) then
       raise exception 'Unknown product photo' using errcode='22023';
    end if;
  end loop;
  delete from public.product_images where product_id=p_product_id;
  insert into public.product_images(product_id,storage_path,sort_order,is_primary)
    select p_product_id,i->>'storage_path',n-1,(i->>'is_primary')::boolean
    from jsonb_array_elements(p_images) with ordinality imgs(i,n);
end; $fn$;
revoke all on function public.set_product_images(uuid,jsonb) from public,anon,authenticated;
grant execute on function public.set_product_images(uuid,jsonb) to authenticated;

-- Replacement reminders (0032)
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

-- 0034 | New stock and unit codes
-- Add stock to an existing product without renaming the product or earlier units.
begin;
create table if not exists public.product_stock_receipts (
  request_id uuid primary key,
  actor uuid not null,
  product_id uuid not null references public.products(id) on delete cascade,
  batch_code text not null,
  quantity int not null check (quantity between 1 and 1000),
  result jsonb not null,
  created_at timestamptz not null default now()
);
alter table public.product_stock_receipts enable row level security;
revoke all on table public.product_stock_receipts from public,anon,authenticated;

create index if not exists qr_labels_serial_folded on public.product_qr_labels (upper(qr_code));
create index if not exists qr_labels_by_number on public.product_qr_labels
  ((substring(qr_code from '-([0-9]{1,10})$')::bigint));
create index if not exists registrations_serial_folded on public.unit_registrations (upper(btrim(unit_id)));

-- Keep old registrations readable even if the product never had a printed QR.
create or replace function public.freeze_product_code()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.product_code is distinct from old.product_code and (
       exists (select from public.product_qr_labels where product_id=old.id)
       or exists (select from public.unit_registrations where product_id=old.id
                  or (product_id is null and upper(btrim(unit_id))=upper(old.product_code)))
  ) then
    raise exception 'product_code is locked after labels or purchases. Use Add new stock.' using errcode='23514';
  end if;
  new.updated_at := now();
  return new;
end;
$$;
revoke all on function public.freeze_product_code() from public, anon, authenticated;

create or replace function public.add_product_stock(
  p_product_id uuid, p_batch_code text, p_quantity int, p_request_id uuid
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_product public.products%rowtype;
  v_receipt public.product_stock_receipts%rowtype;
  v_batch text := btrim(p_batch_code);
  v_start int;
  v_stock int;
  v_labels jsonb;
  v_result jsonb;
  v_tracker jsonb;
  v_capacity int;
begin
  if not public.is_owner() then
    raise exception 'Owner required' using errcode='42501';
  end if;
  if p_request_id is null or p_quantity is null or p_quantity not between 1 and 1000
      or nullif(v_batch,'') is null then
    raise exception 'Invalid stock request' using errcode='22023';
  end if;
  -- Use the same lock as the Print labels action. A retry waits for a
  -- previous commit and returns that exact receipt, including its serials.
  select * into v_product from public.products where id=p_product_id for update;
  if not found then raise exception 'Unknown product' using errcode='P0002'; end if;
  if v_batch <> v_product.product_code and v_batch !~ '^[A-Za-z0-9][A-Za-z0-9._/-]{0,63}$' then
    raise exception 'Invalid batch code' using errcode='22023';
  end if;
  select * into v_receipt from public.product_stock_receipts where request_id=p_request_id;
  if found then
    if (v_receipt.actor,v_receipt.product_id,v_receipt.batch_code,v_receipt.quantity)
        is distinct from (auth.uid(),p_product_id,v_batch,p_quantity) then
      raise exception 'Request already used for another stock entry' using errcode='22023';
    end if;
    return v_receipt.result;
  end if;
  if exists (select from public.products where id<>p_product_id and upper(product_code)=upper(v_batch))
     or exists (select from public.product_qr_labels where product_id<>p_product_id
                and upper(regexp_replace(qr_code, '-[0-9]+$', ''))=upper(v_batch)) then
    raise exception 'Batch code belongs to another product' using errcode='23505';
  end if;
  v_tracker := coalesce(v_product.specifications->'_label_tracker','{}'::jsonb);
  select greatest(coalesce(max(sequence_number),0), coalesce((v_tracker->>'last_sequence')::int,0),
                  coalesce((v_tracker->>'total_capacity')::int,0),coalesce(v_product.stock_quantity,0))
    into v_start from public.product_qr_labels where product_id=p_product_id;
  v_stock := coalesce(v_product.stock_quantity,0)+p_quantity;
  v_capacity := greatest(v_start, coalesce((v_tracker->>'total_capacity')::int,0),
                         coalesce(v_product.stock_quantity,0)) + p_quantity;

  with inserted as (
    insert into public.product_qr_labels(product_id,qr_code,sequence_number)
    select p_product_id, v_batch || '-' || lpad(n::text,greatest(3,length(n::text)),'0'), n
    from generate_series(v_start+1,v_start+p_quantity) batch(n)
    returning qr_code,sequence_number
  )
  select jsonb_agg(qr_code order by sequence_number) into v_labels from inserted;
  if exists (
    select from jsonb_array_elements_text(v_labels) as generated(code)
    where exists (select from public.unit_registrations where upper(btrim(unit_id))=upper(code))
      or exists (select from public.products where upper(product_code)=upper(code))
      or exists (select from public.product_qr_labels where upper(qr_code)=upper(code) and qr_code<>code)
  ) then
    raise exception 'Serial already in use' using errcode='23505';
  end if;

  update public.products set stock_quantity=v_stock,in_stock=true,
    specifications=jsonb_set(specifications,'{_label_tracker}',jsonb_build_object(
      'prefix',v_product.product_code||'-','start_number',1,'pad_length',3,
      'last_sequence',v_start+p_quantity,'total_capacity',v_capacity,
      'total_generated',v_start+p_quantity))
  where id=p_product_id;
  v_result := jsonb_build_object('stock_quantity',v_stock,'first_code',v_labels->>0,
                                'last_code',v_labels->>(p_quantity-1),'labels',v_labels);
  insert into public.product_stock_receipts(request_id,actor,product_id,batch_code,quantity,result)
  values(p_request_id,auth.uid(),p_product_id,v_batch,p_quantity,v_result);
  return v_result;
end;
$$;

-- Short numbers repeat across products. Offer choices rather than guessing.
-- No names, mobile numbers or account details of buyers leave this function.
create or replace function public.resolve_unit_labels(p_input text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_input text := upper(btrim(p_input));
  v_number bigint;
  v_exact boolean;
  v_result jsonb;
begin
  if not public.is_approved() then raise exception 'Approval required' using errcode='42501'; end if;
  if nullif(v_input,'') is null or length(v_input)>75 then return '[]'::jsonb; end if;
  if v_input ~ '^[0-9]{1,10}$' then v_number := v_input::bigint; end if;
  select exists(select from public.product_qr_labels where upper(qr_code)=v_input) into v_exact;
  select coalesce(jsonb_agg(row_to_json(matches)),'[]'::jsonb) into v_result
  from (
    select q.qr_code as serial_number,p.product_code,p.name as product_name,
      exists(select from public.unit_registrations r
             where upper(btrim(r.unit_id)) = upper(q.qr_code)
             and (r.product_id is null or r.product_id=p.id)) as registered
    from public.product_qr_labels q join public.products p on p.id=q.product_id
    where (p.is_active or public.is_owner()) and
      (upper(q.qr_code)=v_input or (not v_exact and (
        substring(q.qr_code from '-([0-9]{1,10})$')::bigint=v_number or upper(p.product_code)=v_input or upper(p.model_number)=v_input
        or upper(regexp_replace(q.qr_code,'-[0-9]+$',''))=v_input)))
    order by p.name,p.product_code,q.sequence_number limit 100
  ) matches;
  return v_result;
end;
$$;

revoke all on function public.resolve_unit_labels(text), public.add_product_stock(uuid,text,int,uuid)
  from public,anon,authenticated;
grant execute on function public.resolve_unit_labels(text), public.add_product_stock(uuid,text,int,uuid)
  to authenticated;
grant insert on public.scan_events to authenticated;

-- Lock the unit identity for new sales and reject duplicate registrations.
-- Leave historical records untouched, including records without a product ID.
create or replace function public.guard_unit_registration()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_code text := upper(btrim(new.unit_id));
  v_product public.products%rowtype;
  v_label public.product_qr_labels%rowtype;
begin
  if tg_op='UPDATE' then
    if new.unit_id is distinct from old.unit_id or
       (new.product_id is distinct from old.product_id and new.product_id is not null) then
      raise exception 'A registered unit cannot be renumbered' using errcode='23514';
    end if;
    return new;
  end if;
  if auth.uid() is not null and (not public.is_approved() or
      (not public.is_owner() and new.registered_by is distinct from auth.uid())) then
    raise exception 'Registration not allowed' using errcode='42501';
  end if;
  if new.product_id is null and auth.uid() is null then return new; end if;
  if nullif(v_code,'') is null then raise exception 'Serial required' using errcode='22023'; end if;
  select * into v_product from public.products where id=new.product_id for update;
  if not found or (not v_product.is_active and not public.is_owner()) then
    raise exception 'Unknown product' using errcode='P0002';
  end if;
  select * into v_label from public.product_qr_labels
    where upper(qr_code)=v_code and product_id=new.product_id;
  if found then
    new.unit_id := v_label.qr_code;
  elsif exists(select from public.product_qr_labels where product_id=new.product_id or upper(qr_code)=v_code)
        or v_code not in (upper(v_product.product_code),upper(coalesce(v_product.model_number,'')),
                          upper(v_product.id::text)) then
    raise exception 'Select the full unit serial' using errcode='22023';
  else
    new.unit_id := v_product.product_code;
    v_code := upper(new.unit_id);
  end if;
  if exists (select from public.unit_registrations where upper(btrim(unit_id))=v_code) then
    raise exception 'This unit has already been registered' using errcode='23505';
  end if;
  return new;
end;
$$;
drop trigger if exists guard_unit_registration on public.unit_registrations;
create trigger guard_unit_registration before insert or update of unit_id,product_id
  on public.unit_registrations for each row execute function public.guard_unit_registration();
revoke all on function public.guard_unit_registration() from public,anon,authenticated;

-- Keep older Android installations compatible. The legacy RPC name mentions
-- dispatch, but all scans are read-only for inventory, even at zero stock.
create or replace function public.record_product_scan_dispatch(
  p_product_identifier text, p_source text default 'camera'
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_product jsonb;
  v_scan_id uuid;
begin
  if not public.is_approved() then raise exception 'Approval required' using errcode='42501'; end if;
  v_product := public.lookup_product_by_barcode(p_product_identifier);
  if v_product is null then raise exception 'Product not found' using errcode='P0002'; end if;
  insert into public.scan_events(product_id,scanned_by,scanned_role,source)
    values((v_product->>'product_id')::uuid,auth.uid(),public.auth_role(),
      case when p_source='manual' then 'manual' else 'camera' end)
    returning id into v_scan_id;
  return jsonb_build_object('success',true,'scan_id',v_scan_id,'product_id',v_product->'product_id',
    'product_code',v_product->'product_code','product_name',v_product->'product_name',
    'previous_stock',v_product->'stock_quantity','new_stock',v_product->'stock_quantity');
end;
$$;
revoke all on function public.record_product_scan_dispatch(text,text) from public,anon;
grant execute on function public.record_product_scan_dispatch(text,text) to authenticated;
drop policy if exists owner_only_inventory_update on public.products;
create policy owner_only_inventory_update on public.products as restrictive for update
  to authenticated,anon using(public.is_owner()) with check(public.is_owner());

-- Printing the same range twice must return the same serials. Mixed batches
-- keep their actual prefixes and gaps can be filled without renumbering.
create or replace function public.ensure_product_label_range(
  p_product_id uuid, p_first int, p_count int
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_product public.products%rowtype;
  v_last bigint := p_first::bigint + p_count - 1;
  v_labels jsonb;
  v_limit int;
begin
  if not public.is_owner() then raise exception 'Owner required' using errcode='42501'; end if;
  if p_first is null or p_first<1 or p_count is null or p_count not between 1 and 500 then
    raise exception 'Invalid label range' using errcode='22023';
  end if;
  select * into v_product from public.products where id=p_product_id for update;
  if not found then raise exception 'Product not found' using errcode='P0002'; end if;
  select greatest(coalesce(max(sequence_number),0),coalesce(v_product.stock_quantity,0),
      coalesce((v_product.specifications#>>'{_label_tracker,total_capacity}')::int,0),
      coalesce((v_product.specifications#>>'{_label_tracker,last_sequence}')::int,0))
    into v_limit from public.product_qr_labels where product_id=p_product_id;
  if v_last > v_limit then raise exception 'Range exceeds available units' using errcode='22023'; end if;
  insert into public.product_qr_labels(product_id,qr_code,sequence_number)
    select p_product_id, v_product.product_code || '-' || lpad(n::text,greatest(3,length(n::text)),'0'), n
    from generate_series(p_first,v_last::int) seq(n)
    where not exists(select from public.product_qr_labels q
                     where q.product_id=p_product_id and q.sequence_number=n);
  select jsonb_agg(qr_code order by sequence_number) into v_labels from public.product_qr_labels
    where product_id=p_product_id and sequence_number between p_first and v_last;
  if exists (
    select from jsonb_array_elements_text(v_labels) as generated(code)
    where exists (select from public.product_qr_labels where upper(qr_code)=upper(code) and qr_code<>code)
       or exists (select from public.products where upper(product_code)=upper(code))
       or exists (select from public.unit_registrations where upper(btrim(unit_id))=upper(code) and product_id<>p_product_id)
  ) then raise exception 'Serial already in use' using errcode='23505'; end if;
  return v_labels;
end;
$$;
revoke all on function public.ensure_product_label_range(uuid,int,int) from public,anon;
grant execute on function public.ensure_product_label_range(uuid,int,int) to authenticated;

-- Only allow a wholesaler to add a filter reminder for a registration
-- they made. The details shown during consent are assertions, never overrides.
create or replace function public.schedule_registration_filter(
  p_registration_id uuid, p_product_id uuid, p_customer_name text,
  p_phone_e164 text, p_product_name text, p_scheduled_at timestamptz, p_opt_in boolean
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  v_customer text;
  v_phone text;
  v_product text;
  v_id uuid;
begin
  if auth.uid() is null or public.is_approved() is not true
     or public.auth_role() is distinct from 'wholesaler' then
    raise exception 'Approved wholesaler required' using errcode = '42501';
  end if;
  if p_opt_in is not true or p_scheduled_at is null or not isfinite(p_scheduled_at)
     or p_scheduled_at <= clock_timestamp() then
    raise exception 'Check permission and future date' using errcode = '22023';
  end if;

  -- Serialize duplicate requests and contact edits for this registration.
  select regexp_replace(btrim(u.customer_name), ' +', ' ', 'g'),
         public.reminder_mobile(u.customer_phone),
         regexp_replace(btrim(p.name), ' +', ' ', 'g')
    into v_customer, v_phone, v_product
    from public.unit_registrations u join public.products p on p.id = u.product_id
   where u.id = p_registration_id and u.registered_by = auth.uid()
     and u.product_id = p_product_id and p.is_active
   for update of u;
  if not found or v_phone is null or v_phone is distinct from p_phone_e164
     or v_customer is distinct from regexp_replace(btrim(p_customer_name), ' +', ' ', 'g')
     or v_product is distinct from regexp_replace(btrim(p_product_name), ' +', ' ', 'g') then
    raise exception 'Registration or contact changed' using errcode = '23503';
  end if;
  if length(v_customer) not between 1 and 100 or length(v_product) not between 1 and 100
     or v_customer ~ '[[:cntrl:]]' or v_product ~ '[[:cntrl:]]' then
    raise exception 'Check customer and product names' using errcode = '22023';
  end if;
  if exists (select from public.replacement_reminders
              where registration_id = p_registration_id and status in ('pending','sending')
                and lower(part_name) in ('filter', 'ફિલ્ટર')) then
    raise exception 'Filter reminder already active' using errcode = '23505';
  end if;

  insert into public.replacement_reminders
    (registration_id, customer_name, phone_e164, product_name, part_name,
     scheduled_at, opt_in, confirmed_by)
  values (p_registration_id, v_customer, v_phone, v_product, 'Filter',
          p_scheduled_at, true, auth.uid())
  returning id into v_id;
  return v_id;
end;
$$;
revoke all on function public.schedule_registration_filter(uuid,uuid,text,text,text,timestamptz,boolean)
  from public, anon, authenticated;
grant execute on function public.schedule_registration_filter(uuid,uuid,text,text,text,timestamptz,boolean)
  to authenticated;
commit;

-- 0036 | Remove only the legacy automatic stock adjustments.
begin;
set local lock_timeout = '5s';
drop trigger if exists tr_decrement_stock_on_scan on public.scan_events;
drop trigger if exists tr_decrement_stock_on_registration on public.unit_registrations;
commit;
