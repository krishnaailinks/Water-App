-- Read-only resolution of historical warranty details. Never infer a product
-- from a serial prefix or change the claim or its registration.
begin;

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

revoke all on function public.get_warranty_claim_details(uuid) from public, anon;
grant execute on function public.get_warranty_claim_details(uuid) to authenticated;

commit;
