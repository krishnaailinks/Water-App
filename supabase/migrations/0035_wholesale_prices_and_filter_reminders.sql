-- Apply after 0034. Does not install a scheduler or enable delivery.
begin;

create or replace view public.dealer_prices_view with (security_barrier=true) as
select p.product_code, p.name, p.model_number,
       case public.auth_role() when 'wholesaler' then p.wholesale_price end as price,
       (select pi.storage_path from public.product_images pi where pi.product_id = p.id
        order by pi.is_primary desc, pi.sort_order, pi.id limit 1) as primary_image_path
from public.products p
where p.is_active and auth.uid() is not null and public.is_approved()
  and public.auth_role() = 'wholesaler';
revoke all on public.dealer_prices_view from public, anon, authenticated;
grant select on public.dealer_prices_view to authenticated;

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
