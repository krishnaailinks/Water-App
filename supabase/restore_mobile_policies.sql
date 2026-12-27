-- Isolated Supabase restore only. Run as the database administrator
-- after importing the data and applying 0031 through 0036. Managed schemas
-- were omitted from the schema dump. Never replay master_schema.sql over it.
begin;
set local lock_timeout = '5s';
set local search_path = pg_catalog;

do $restore$
begin
  if not (select relrowsecurity from pg_class where oid = 'storage.objects'::regclass) then
    raise exception 'Storage RLS is disabled. Check the isolated Supabase installation.';
  end if;
  if exists (
    select 1 from storage.buckets
    where id in ('product-images', 'dashboard-banners', 'complaint-attachments')
      and public is distinct from (id = 'dashboard-banners')
  ) then
    raise exception 'Unexpected mobile bucket visibility. Review the restored bucket settings.';
  end if;

  -- Migration 0028 may already have attached the trigger. Never replace or
  -- duplicate it, and never replay signups for previously imported accounts.
  if exists (
    select 1 from pg_trigger
    where tgrelid = 'auth.users'::regclass
      and (tgname = 'on_auth_user_created' or tgfoid = 'public.handle_new_user()'::regprocedure)
      and not (tgname = 'on_auth_user_created' and tgfoid = 'public.handle_new_user()'::regprocedure
               and tgtype = 5 and tgenabled = 'O' and tgqual is null and tgnargs = 0)
  ) then
    raise exception 'Unexpected profile trigger on auth.users. Review signup configuration.';
  end if;
  if not exists (
    select 1 from pg_trigger
    where tgrelid = 'auth.users'::regclass and tgname = 'on_auth_user_created'
  ) then
    create trigger on_auth_user_created
      after insert on auth.users
      for each row execute function public.handle_new_user();
  end if;
end;
$restore$;

-- Define §12 of master_schema.sql on an empty, session-local table. Using
-- the same table name lets PostgreSQL normalize correlated policy expressions
-- identically, so an existing policy must match on more than its name.
create temporary table objects (like storage.objects) on commit drop;

create policy product_images_read on pg_temp.objects
  for select to public
  using (bucket_id = 'product-images'
        and (auth.uid() is null or public.is_approved()));

create policy product_images_insert on pg_temp.objects
  for insert to authenticated
  with check (bucket_id = 'product-images' and public.is_owner());

create policy product_images_update on pg_temp.objects
  for update to authenticated
  using   (bucket_id = 'product-images' and public.is_owner())
  with check (bucket_id = 'product-images' and public.is_owner());

create policy product_images_delete on pg_temp.objects
  for delete to authenticated
  using (bucket_id = 'product-images' and public.is_owner());

create policy dashboard_banners_storage_read on pg_temp.objects
  for select to public
  using (bucket_id = 'dashboard-banners');

create policy dashboard_banners_storage_insert on pg_temp.objects
  for insert to authenticated
  with check (bucket_id = 'dashboard-banners' and public.is_owner());

create policy dashboard_banners_storage_update on pg_temp.objects
  for update to authenticated
  using   (bucket_id = 'dashboard-banners' and public.is_owner())
  with check (bucket_id = 'dashboard-banners' and public.is_owner());

create policy dashboard_banners_storage_delete on pg_temp.objects
  for delete to authenticated
  using (bucket_id = 'dashboard-banners' and public.is_owner());

create policy complaint_attachments_storage_read on pg_temp.objects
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

create policy complaint_attachments_storage_insert on pg_temp.objects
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

create policy complaint_attachments_storage_delete on pg_temp.objects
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

-- Permissive policies combine with OR. Refuse any extra or changed rules,
-- even on retry. Only install missing policies from the trusted template.
lock table storage.objects in share row exclusive mode;
do $policies$
declare
  template_schema name := (select nspname from pg_namespace where oid = pg_my_temp_schema());
  p record;
begin
  if exists (
    select policyname, permissive, roles, cmd, qual, with_check from pg_policies
      where schemaname = 'storage' and tablename = 'objects'
    except
    select policyname, permissive, roles, cmd, qual, with_check from pg_policies
      where schemaname = template_schema and tablename = 'objects'
  ) then
    raise exception 'Conflicting storage policies. Review the isolated destination.';
  end if;
  for p in
    select * from pg_policies expected
    where schemaname = template_schema and tablename = 'objects'
      and not exists (
        select 1 from pg_policies present
        where present.schemaname = 'storage' and present.tablename = 'objects'
          and present.policyname = expected.policyname
      )
  loop
    execute format('create policy %I on storage.objects as %s for %s to %s%s%s',
      p.policyname, p.permissive, p.cmd, array_to_string(p.roles, ', '),
      coalesce(' using (' || p.qual || ')', ''),
      coalesce(' with check (' || p.with_check || ')', ''));
  end loop;
end;
$policies$;
commit;
