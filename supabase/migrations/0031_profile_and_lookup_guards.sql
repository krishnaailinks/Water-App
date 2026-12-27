-- Apply after 0030. Existing users and labels are unchanged.
-- Review existing owners before deployment. Public signup, including
-- scripts/create_account.py --role owner/admin, no longer provisions owners.
-- Use a verified UUID and trusted SQL for promotion (see master_schema.sql).
-- Historical duplicate registrations need business review before enforcing
-- uniqueness. Lookups prefer the most recent matching unit registration.
begin;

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

-- Role changes and approvals go through the owner-only RPCs.
revoke insert, update, delete, truncate on public.profiles from public, anon, authenticated;
grant select on public.profiles to authenticated;
grant update (full_name, firm_name, phone, city, state, gst_number, address)
  on public.profiles to authenticated;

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

create or replace function public.get_warranty_claim_details(p_claim_id uuid)
returns jsonb
language plpgsql stable security definer
set search_path = public, pg_temp
as $$
declare
  v_claim record;
  v_prod  record;
  v_user  record;
  v_reg   record;
  v_res   jsonb;
begin
  select c.* into v_claim from public.warranty_claims c
  where c.id = p_claim_id
    and (public.is_owner() or (public.is_approved() and c.user_id = auth.uid()));
  if not found then return null; end if;

  select p.id, p.name, p.model_number, p.product_code, p.category, p.description
  into v_prod from public.products p
  where p.id = v_claim.product_id
     or upper(p.product_code) = upper(v_claim.unit_id)
     or upper(p.model_number) = upper(v_claim.unit_id)
     or p.id::text = v_claim.unit_id
     or (length(p.product_code) >= 3 and upper(v_claim.unit_id) like (upper(p.product_code) || '-%'))
     or (p.specifications->'_label_tracker'->>'prefix' is not null
         and upper(v_claim.unit_id) like (upper(p.specifications->'_label_tracker'->>'prefix') || '%'))
  order by (p.id = v_claim.product_id) desc nulls last, length(p.product_code) desc, p.id
  limit 1;

  select pr.full_name, pr.phone, pr.firm_name, pr.role
  into v_user from public.profiles pr where pr.id = v_claim.user_id;

  select r.* into v_reg from public.unit_registrations r
  where upper(trim(r.unit_id)) = upper(trim(v_claim.unit_id))
    and (r.product_id is null or v_claim.product_id is null or r.product_id = v_claim.product_id)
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

revoke all on function public.handle_new_user() from public, anon, authenticated;
revoke all on function public.allocate_product_qr_labels(uuid, int),
  public.fetch_product_qr_labels(uuid), public.get_warranty_claim_details(uuid)
  from public, anon;
grant execute on function public.allocate_product_qr_labels(uuid, int),
  public.fetch_product_qr_labels(uuid), public.get_warranty_claim_details(uuid)
  to authenticated;
grant execute on function public.lookup_product_by_barcode(text) to authenticated, anon;

commit;
