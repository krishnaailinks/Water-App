-- Keep inventory changes explicit. Earlier deployments attached these extra
-- triggers outside the versioned schema. Never recalculate historical stock.
begin;
set local lock_timeout = '5s';
drop trigger if exists tr_decrement_stock_on_scan on public.scan_events;
drop trigger if exists tr_decrement_stock_on_registration on public.unit_registrations;

-- Enforce owner access even if legacy permissive policies remain in place.
alter table public.products enable row level security;
drop policy if exists products_owner_read_only on public.products;
drop policy if exists products_owner_guard on public.products;
create policy products_owner_guard on public.products as restrictive for all
  to anon, authenticated using (public.is_owner()) with check (public.is_owner());
commit;
