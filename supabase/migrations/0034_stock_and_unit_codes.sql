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
commit;
