-- Apply before updating the Android client.
begin;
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

-- Keep this definition aligned with 0035: even between commits (or after a
-- failed upgrade) retailers must never be able to read private rates.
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

drop policy if exists products_select on public.products;
create policy products_select on public.products for select to authenticated using (public.is_owner());
-- Enforce owner access even if legacy permissive policies remain in place.
alter table public.products enable row level security;
drop policy if exists products_owner_read_only on public.products;
drop policy if exists products_owner_guard on public.products;
create policy products_owner_guard on public.products as restrictive for all
  to anon, authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.products from public, anon, authenticated;
grant select, insert, update, delete on public.products to authenticated;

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

revoke all on function public.recent_dealer_activity(int),public.dealer_counts() from public,anon;
grant execute on function public.recent_dealer_activity(int),public.dealer_counts() to authenticated;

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

notify pgrst, 'reload schema';
commit;
