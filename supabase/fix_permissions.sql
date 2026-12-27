-- =============================================================================
-- MARUTI WATER SOLUTION — PERMISSIONS & GRANTS RESTORATION
-- =============================================================================
-- Run this script in Supabase SQL Editor if you only want to restore
-- permissions without re-running the entire master_schema.sql file.

-- 1. Grant table and view access (RLS policies govern actual row filtering)
-- Run migration 0033 first. Only the owner can read the raw price columns.
revoke insert, update, delete on public.product_images from public, anon;
grant select, insert, update, delete on public.product_images to authenticated;
grant select, insert, update, delete on public.product_qr_labels  to authenticated;
grant select                         on public.catalog_view       to authenticated, anon;
grant select                         on public.catalog_images_view to authenticated, anon;
-- Role changes and approvals go through the owner-only RPCs.
revoke insert, update, delete, truncate on public.profiles from public, anon, authenticated;
grant select on public.profiles to authenticated;
grant update (full_name, firm_name, phone, city, state, gst_number, address)
  on public.profiles to authenticated;

-- 2. Grant execution on auth and dashboard helper functions
grant execute on function public.is_owner()    to anon, authenticated;
grant execute on function public.is_approved() to anon, authenticated;
grant execute on function public.auth_role()   to anon, authenticated;
grant execute on function public.auth_status() to anon, authenticated;
grant execute on function public.top_scanned_products(int, int) to authenticated;
grant execute on function public.recent_dealer_activity(int)    to authenticated;
grant execute on function public.dealer_counts()                to authenticated;
grant execute on function public.dealer_activity(uuid)          to authenticated;

drop policy if exists products_select on public.products;
create policy products_select on public.products for select to authenticated using (public.is_owner());
-- Enforce the same owner checks as the stock upgrade.
drop policy if exists products_owner_read_only on public.products;
alter table public.products enable row level security;
drop policy if exists products_owner_guard on public.products;
create policy products_owner_guard on public.products as restrictive for all
  to anon, authenticated using (public.is_owner()) with check (public.is_owner());
revoke all on public.products from public, anon, authenticated;
grant select, insert, update, delete on public.products to authenticated;
revoke all on public.catalog_view, public.catalog_images_view, public.dealer_prices_view
  from public, anon, authenticated;
grant select on public.catalog_view, public.catalog_images_view to anon, authenticated;
grant select on public.dealer_prices_view to authenticated;
revoke execute on function public.recent_dealer_activity(int),public.dealer_counts(),
  public.dealer_activity(uuid),public.top_scanned_products(int,int) from public, anon;
