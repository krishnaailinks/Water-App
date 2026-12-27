-- Run with a database administrator on the existing Maruti database with the
-- legacy tables and on the restored destination. Only aggregate counts are returned.
-- Compare both at the same write cutoff. Reconcile mismatches and verify the
-- actual storage files separately before switching traffic. The feature flags
-- below check for objects, not proof that a migration completed successfully.
begin transaction isolation level repeatable read read only;
set local statement_timeout = '60s';
set local lock_timeout = '3s';
-- Fail if row policies would silently hide records from the comparison.
set local row_security = off;

with files as (
  select 'product-images' as bucket, storage_path from public.product_images
  union all select 'complaint-attachments', storage_path from public.complaint_attachments
  union all select 'dashboard-banners', storage_path from public.dashboard_banners
), serials as (
  select upper(trim(unit_id)) as serial, count(*) as registrations
  from public.unit_registrations where nullif(trim(unit_id),'') is not null
  group by upper(trim(unit_id))
)
select 'accounts' as metric, count(*) as total from auth.users
union all select 'auth_identities', count(*) from auth.identities
union all select 'profiles', count(*) from public.profiles
union all select 'approved_owners', count(*) from public.profiles where role='owner' and status='approved'
union all select 'accounts_without_profiles', count(*) from auth.users u
  where not exists (select from public.profiles p where p.id = u.id)
union all select 'products', count(*) from public.products
union all select 'stock_units', coalesce(sum(stock_quantity),0) from public.products
union all select 'stock_unknown', count(*) from public.products where stock_quantity is null
union all select 'qr_labels', count(*) from public.product_qr_labels
union all select 'label_sequences', count(*) from public.product_label_sequences
union all select 'scan_events', count(*) from public.scan_events
union all select 'registrations', count(*) from public.unit_registrations
union all select 'missing_serials', count(*) from public.unit_registrations where nullif(trim(unit_id),'') is null
union all select 'registrations_without_product', count(*) from public.unit_registrations where product_id is null
union all select 'repeated_serials', count(*) from serials where registrations > 1
union all select 'warranty_claims', count(*) from public.warranty_claims
union all select 'claims_without_product', count(*) from public.warranty_claims where product_id is null
union all select 'product_files_without_catalogue_link', count(*) from storage.objects o
  where o.bucket_id='product-images' and not exists
    (select from public.product_images i where i.storage_path=o.name)
union all select 'unit_services', count(*) from public.unit_services
union all select 'complaints', count(*) from public.complaints
union all select 'complaint_messages', count(*) from public.complaint_messages
union all select 'complaint_attachments', count(*) from public.complaint_attachments
union all select 'banners', count(*) from public.dashboard_banners
union all select 'product_images', count(*) from public.product_images
union all select 'business_settings', count(*) from public.business_settings
union all select 'audit_log', count(*) from public.audit_log
union all select 'storage_product_images', count(*) from storage.objects where bucket_id='product-images'
union all select 'storage_complaints', count(*) from storage.objects where bucket_id='complaint-attachments'
union all select 'storage_banners', count(*) from storage.objects where bucket_id='dashboard-banners'
union all select 'missing_storage_metadata', count(*) from files f
  where not exists (select from storage.objects o where o.bucket_id=f.bucket and o.name=f.storage_path)
union all select 'has_0032_reminders', (to_regclass('public.replacement_reminders') is not null)::int
union all select 'has_0033_price', count(*) from information_schema.columns
  where table_schema='public' and table_name='products' and column_name='customer_price'
union all select 'has_0034_stock', (to_regprocedure('public.add_product_stock(uuid,text,integer,uuid)') is not null)::int
union all select 'has_0035_filter', (to_regprocedure(
  'public.schedule_registration_filter(uuid,uuid,text,text,text,timestamptz,boolean)') is not null)::int
-- Expected to reach zero only after removing the obsolete triggers in 0036.
union all select 'legacy_stock_triggers', count(*) from pg_catalog.pg_trigger
  where not tgisinternal and (
    (tgrelid='public.scan_events'::regclass and tgname='tr_decrement_stock_on_scan') or
    (tgrelid='public.unit_registrations'::regclass and tgname='tr_decrement_stock_on_registration'))
order by metric;
commit;
