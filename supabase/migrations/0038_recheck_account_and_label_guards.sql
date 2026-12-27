-- Some earlier installations returned true for every approval check or
-- lacked the product-code trigger. Repair both without rewriting any rows.
begin;
set local lock_timeout = '5s';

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

revoke all on function public.is_owner(), public.is_approved() from public;
grant execute on function public.is_owner(), public.is_approved() to anon, authenticated;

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

drop trigger if exists freeze_product_code on public.products;
create trigger freeze_product_code
  before update on public.products
  for each row execute function public.freeze_product_code();

commit;
