import {PGlite} from '@electric-sql/pglite'
import {pgcrypto} from '@electric-sql/pglite/contrib/pgcrypto'
import {readFileSync as read,readdirSync as list} from 'node:fs'
import {strict as assert} from 'node:assert'
import {fileURLToPath} from 'node:url'
const path=fileURLToPath(new URL('../', import.meta.url))
// A previous master_schema.sql snapshot optionally exercises the upgrade path.
const previous=process.argv[2]
const sql=(name)=>read(name,'utf-8')
const run=async(c,s,label)=>{
 try { await c.exec(s); console.log('Applied in local fixture:',label) } catch(e) {
    let n=+e.position
    console.log('ERROR',label, e.message, e.where, n, s.slice(n-100,n+120))
    process.exit(2)
 }
}
for (const scenario of (previous ? ['upgraded','fresh'] : ['fresh'])) {
 const c=new PGlite({extensions:{pgcrypto}})
 await c.exec('create role anon;create role authenticated;create role service_role;')
 await run(c,`
    create schema auth;
    create table auth.users(id uuid primary key, email text, created_at timestamptz default now(), raw_user_meta_data jsonb);
    create table auth.identities(user_id uuid references auth.users(id));
    create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.test_uid',true),'')::uuid;$$;
    grant usage on schema auth to anon, authenticated;
    create schema storage;
    create table storage.buckets(id text primary key,name text,public boolean);
    create table storage.objects(bucket_id text,name text);
    create function storage.foldername(text) returns text[] language sql immutable as $$
      select parts[1:cardinality(parts)-1] from (select string_to_array($1,'/') as parts) p;
    $$;
    alter table storage.objects enable row level security;
    grant usage on schema storage to anon,authenticated;
    grant select,insert,update,delete on storage.objects to anon,authenticated;
    alter default privileges in schema public grant all on tables to authenticated, anon;
 `,scenario+' auth and storage stubs')
 if(scenario==='upgraded'){
    await run(c,sql(previous),'old schema')
    // Simulate a legacy permissive policy left in a deployed project.
    await c.exec('create policy legacy_access on public.products for all using (true) with check (true)')
    const files=list(path+'migrations/').filter(n=>/^00(28|29|30|31|32|33|34|35|36|37|38)_.*[.]sql$/.test(n)).sort()
    let before
    for(const n of files) {
      if (n.startsWith('0032_')) before = await seedLegacyData(c)
      if (n.startsWith('0036_')) {
        // Simulate a database already running the previous 0033 SELECT-only guard.
        await c.exec(`drop policy products_owner_guard on public.products;
          create policy products_owner_read_only on public.products as restrictive
          for select to authenticated,anon using (public.is_owner())`)
      }
      if (n.startsWith('0038_')) {
        // The deployed 0029 function could still be the obsolete constant.
        // Simulate drift even though the earlier migrations just ran.
        await c.exec(`
          create or replace function public.is_approved() returns boolean language sql as $$select true$$;
          create or replace function public.is_owner() returns boolean language sql as $$select true$$;
          grant execute on function public.is_owner(), public.is_approved() to public;
          revoke execute on function public.is_owner(), public.is_approved() from anon, authenticated;
          drop trigger freeze_product_code on public.products;
          create or replace function public.freeze_product_code() returns trigger language plpgsql
            as $$begin new.updated_at := now(); return new; end;$$;
          grant execute on function public.freeze_product_code() to public,anon,authenticated;
        `)
        assert.deepEqual((await c.query('select is_approved() as active, is_owner() as admin')).rows,
          [{active:true,admin:true}])
      }
      await run(c,sql(path+'migrations/'+n),n)
      if (n.startsWith('0033_')) {
        // A paused upgrade must not expose private cost columns to the retailer.
        await c.exec(`begin; set local role authenticated;
          select set_config('app.test_uid','${before.user}',true)`)
        assert.equal((await c.query('select is_approved() as ok')).rows[0].ok,true)
        assert.deepEqual((await c.query('select * from dealer_prices_view')).rows,[])
        assert.deepEqual((await c.query('select wholesale_price,retail_price from products')).rows,[])
        await assert.rejects(()=>c.query(`insert into products(product_code,name,category,wholesale_price,retail_price)
          values ('UNAUTHORIZED','Test','domestic',0,0)`),e=>e.code==='42501')
        await c.exec('rollback')
      }
      if (/^003[5-8]_/.test(n)) await run(c,sql(path+'migrations/'+n),n+' reapplication')
    }
    assert.deepEqual(await legacySnapshot(c),before.rows)
    const after=await preflight(c)
    for (const [key,value] of Object.entries(before.counts)) {
      const expected=key==='legacy_stock_triggers'?0:key.startsWith('has_')?1:value
      assert.equal(after[key],expected,key)
    }
    // Keep the historic account out of the dealer-count tests below.
    await c.query("update public.profiles set role='owner' where id=$1",[before.user])
    console.log('Legacy records, images, stock, warranty, account and preflight comparison passed')
 }else{
    await run(c,sql(path+'master_schema.sql'),'new schema')
    await installLegacyTriggers(c)
    await run(c,sql(path+'master_schema.sql'),'new schema repeated')
    await run(c,sql(path+'fix_permissions.sql'),'permissions script')
    assert.equal((await preflight(c)).has_0035_filter,1)
 }
 assert.equal((await preflight(c)).legacy_stock_triggers,0)
 assert.equal((await c.query(`select count(*)::int as n from pg_catalog.pg_trigger
   where tgname='retain_custom_audit' and tgenabled='O'
     and tgrelid in ('public.scan_events'::regclass,'public.unit_registrations'::regclass)`)).rows[0].n,2)
 await restoreMobile(c,scenario)
 await verify(c,scenario)
 await c.close()
}

async function restoreMobile(c,scenario) {
  const script=sql(path+'restore_mobile_policies.sql')
  const policies=async()=>(await c.query(`select * from pg_policies
    where schemaname='storage' and tablename='objects' order by policyname`)).rows
  const original=await policies()
  assert.equal(original.length,11)
  const before=await legacySnapshot(c)
  const buckets=(await c.query('select * from storage.buckets order by id')).rows
  // Model the omitted managed schemas. The upgrade branch already ran 0028.
  if (scenario==='fresh') await c.exec('drop trigger on_auth_user_created on auth.users')
  for (const {policyname} of original) await c.exec(`drop policy "${policyname}" on storage.objects`)
  if (scenario==='fresh') {
    await c.exec('alter table storage.objects disable row level security')
    await assert.rejects(()=>c.exec(script),/Storage RLS is disabled/)
    await c.exec('rollback; alter table storage.objects enable row level security')
    await c.exec("update storage.buckets set public=true where id='complaint-attachments'")
    await assert.rejects(()=>c.exec(script),/Unexpected mobile bucket visibility/)
    await c.exec("rollback; update storage.buckets set public=false where id='complaint-attachments'")
    await c.exec('create trigger on_auth_user_created before insert on auth.users for each row execute function public.handle_new_user()')
    await assert.rejects(()=>c.exec(script),/Unexpected profile trigger/)
    await c.exec('rollback; drop trigger on_auth_user_created on auth.users')
  }
  await run(c,script,'isolated mobile restore')
  assert.deepEqual(await policies(),original)
  const identities=async()=>(await c.query(`select oid from pg_policy where polrelid='storage.objects'::regclass
    union all select oid from pg_trigger where tgrelid='auth.users'::regclass order by oid`)).rows
  const first=await identities()
  await run(c,script,'mobile restore retry')
  assert.deepEqual(await identities(),first)
  await c.exec('create policy fail_open on storage.objects using (true)')
  await assert.rejects(()=>c.exec(script),/Conflicting storage policies/)
  await c.exec('rollback; drop policy fail_open on storage.objects')
  await c.exec('alter policy product_images_read on storage.objects using (true)')
  await assert.rejects(()=>c.exec(script),/Conflicting storage policies/)
  await c.exec('rollback; drop policy product_images_read on storage.objects')
  await run(c,script,'restore missing policy only')
  assert.deepEqual(await policies(),original)
  assert.deepEqual(await legacySnapshot(c),before)
  assert.deepEqual((await c.query('select * from storage.buckets order by id')).rows,buckets)
}

async function installLegacyTriggers(c) {
  await c.exec(`
    create function public.legacy_stock() returns trigger language plpgsql security definer as $$
    begin
      update public.products set stock_quantity=greatest(stock_quantity-1,0) where id=new.product_id;
      return new;
    end $$;
    create trigger tr_decrement_stock_on_scan after insert on public.scan_events
      for each row execute function public.legacy_stock();
    create trigger tr_decrement_stock_on_registration after insert on public.unit_registrations
      for each row execute function public.legacy_stock();
    create function public.legacy_audit() returns trigger language plpgsql as $$begin return new; end $$;
    create trigger retain_custom_audit after insert on public.scan_events for each row execute function public.legacy_audit();
    create trigger retain_custom_audit after insert on public.unit_registrations for each row execute function public.legacy_audit();
  `)
  assert.equal((await preflight(c)).legacy_stock_triggers,2)
}

async function preflight(c) {
  const result=await c.exec(sql(path+'migration_preflight.sql'))
  const metrics=result.find(r=>r.rows.some(row=>'metric' in row))
  return Object.fromEntries(metrics.rows.map(r=>[r.metric,Number(r.total)]))
}

async function legacySnapshot(c) {
  const tables=['auth.users','auth.identities','profiles','product_qr_labels','unit_registrations',
    'product_images','storage.objects','warranty_claims','products','scan_events']
  const rows={}
  for (const table of tables) {
    const entry=table==='products'?"to_jsonb(t) - 'customer_price'":'to_jsonb(t)'
    rows[table]=(await c.query(`select ${entry} as record from ${table} t order by 1`)).rows
  }
  return rows
}

async function seedLegacyData(c) {
  const user=(await c.query(`insert into auth.users(id,email,raw_user_meta_data)
    values(gen_random_uuid(),'legacy@example.com','{}') returning id`)).rows[0].id
  await c.query('insert into auth.identities(user_id) values($1)',[user])
  const product=(await c.query(`insert into products(product_code,name,category,stock_quantity,wholesale_price,retail_price)
    values('OLD','Original RO','domestic',17,7000,8000) returning id`)).rows[0].id
  await c.query("insert into product_qr_labels(product_id,qr_code,sequence_number) values($1,'OLD-510',510)",[product])
  await c.query("insert into product_images(product_id,storage_path) values($1,'original.png')",[product])
  await c.exec("insert into storage.objects values('product-images','original.png')")
  await c.query(`insert into unit_registrations(unit_id,product_id,registered_by,customer_name,customer_phone,
    customer_city,customer_address,purchase_date,installation_date,warranty_start_date,warranty_months,warranty_end_date)
    select serial,$1,$2,'Legacy customer','0000000000','','',current_date,current_date,current_date,12,current_date+365
    from (values ('OLD-510'), (null)) t(serial)`,[product,user])
  await c.query(`insert into warranty_claims(user_id,unit_id,product_id,claim_type,description,contact_phone)
    values ($1,'OLD-510',$2,'other','Legacy claim','0000000000')`,[user,product])
  await c.query("insert into scan_events(product_id,scanned_by,source,scanned_at) values($1,$2,'manual',now()-interval '365 days')",[product,user])
  await c.exec("insert into storage.objects values('product-images','unlinked.png')")
  await c.query("update unit_registrations set product_id=null where unit_id='OLD-510'")
  await c.query("update warranty_claims set product_id=null where unit_id='OLD-510'")
  await installLegacyTriggers(c)
  const counts=await preflight(c)
  assert.equal(counts.registrations_without_product,1)
  assert.equal(counts.claims_without_product,1)
  assert.equal(counts.product_files_without_catalogue_link,1)
  assert.equal(counts.stock_units,17)
  assert.equal(counts.missing_serials,1)
  assert.equal(counts.missing_storage_metadata,0)
  return {user, counts, rows:await legacySnapshot(c)}
}

async function verify(c,scenario){
 const get=async(s,...vals)=>(await c.query(s,vals)).rows
 const first=async(s,...vals)=>Object.values((await get(s,...vals))[0])[0]
 const ids=await get(`insert into auth.users(id,email,raw_user_meta_data)
   select gen_random_uuid(),r||'@example.com',jsonb_build_object('role',r,'full_name',r,'gst_number','Tax', 'address','A', 'status','approved') from unnest(array['owner','retailer','other','wholesaler']) t(r)
   returning id,raw_user_meta_data->>'role' as r`)
 const {owner,retailer,other,wholesaler}=Object.fromEntries(ids.map(({id,r})=>[r,id]))
 const asUser=async(id)=>{
   await c.exec(id?'set role authenticated':'set role anon')
   await first("select set_config('app.test_uid',$1,false)",id??'')
 }
 const denied=async(s,...args)=>{await assert.rejects(()=>get(s,...args),e=>e.code==='42501')}
 assert.deepEqual(await get('select role,status,gst_number,address from profiles where id=$1',owner),[{role:'retailer',status:'approved',gst_number:'Tax',address:'A'}])
 assert.equal(await first('select status from profiles where id=$1',wholesaler),'pending')
 await get("update profiles set role='owner', status='approved', approved_at=now() where id=$1",owner)
 await verifyAccountGuards({c,get,first,denied,asUser,owner,wholesaler})
 await verifyStorage({get,first,denied,asUser,owner,retailer,other,wholesaler})
 await c.exec("reset role; reset app.test_uid")
 const product=await first("insert into products(product_code,name,category,wholesale_price,retail_price) values('TEST','Test','domestic',1,2) returning id")
 await get("insert into product_qr_labels(product_id,qr_code,sequence_number) values($1,'TEST-998',998)",product)
 const query='select lookup_product_by_barcode($1)'
 const allocate='select allocate_product_qr_labels($1,$2)'
 const fetch='select fetch_product_qr_labels($1)'
 const detail='select get_warranty_claim_details($1)'
 const registration=`insert into unit_registrations(unit_id,product_id,registered_by,customer_name,customer_phone,customer_city,customer_address,purchase_date,installation_date,warranty_start_date,warranty_months,warranty_end_date)
     values($1,$2,$3,$4,'1','test','test',CURRENT_DATE,CURRENT_DATE,CURRENT_DATE,12,CURRENT_DATE+365) returning id`
 const claim=`insert into warranty_claims(user_id,unit_id,product_id,claim_type,description,contact_phone)
     values($1,$2,$3,'other','Description','1') returning id`
 await asUser(wholesaler)
 await denied("update profiles set status='approved' where id=$1",wholesaler)
 assert.equal(await first(query,'TEST-998'),null)
 assert.deepEqual(await get('select * from catalog_view'),[])
 assert.deepEqual(await get('select * from dealer_prices_view'),[])
 assert.deepEqual(await get('select * from products'),[])
 await asUser(retailer)
 await denied("update profiles set role='owner' where id=$1",retailer)
 assert.deepEqual(await get("update profiles set phone='5',gst_number='GST',address='A' where id=$1 returning phone",retailer),[{phone:'5'}])
 assert.equal((await get("update profiles set phone='6' where id=$1 returning phone",other)).length,0)
 await denied(allocate,product,2)
 await denied(fetch,product)
 await denied(registration,'TEST-998',product,other,'Unrelated')
 await asUser(owner)
 await c.exec('begin')
 assert.deepEqual(await first(allocate,product,2),['TEST-999','TEST-1000'])
 assert.equal(await first("select exists(select 1 from pg_locks where relation='public.products'::regclass and mode='RowShareLock' and granted)"),true)
 await c.exec('commit')
 assert.deepEqual(await first(allocate,product,1),['TEST-1001'])
 assert.deepEqual(await first(allocate,product,0),[])
 assert.deepEqual(await first(fetch,product),['TEST-998','TEST-999','TEST-1000','TEST-1001'])
 const another=await first("insert into products(product_code,name,category,wholesale_price,retail_price) values('TWO','Second','domestic',1,2) returning id")
 await get("insert into product_qr_labels(product_id,qr_code,sequence_number) values($1,'TEST-1003',1)",another)
 await assert.rejects(()=>get(allocate,product,2),e=>e.code==='23505')
 assert.deepEqual(await first(fetch,product),['TEST-998','TEST-999','TEST-1000','TEST-1001'])
 assert.equal(await first("select (approve_dealer($1,'wholesaler')).status",wholesaler),'approved')
 await verifyCatalogue({c,get,first,denied,asUser,owner,retailer,wholesaler,other,product})
 await asUser(retailer)
 await first(registration,'TEST-999',product,retailer,'Wrong serial')
 const reg=await first(registration,'TEST-1000',product,retailer,'Correct')
 const ticket=await first(claim,retailer,'TEST-1000',product)
 assert.equal((await first(query,' test-1000 ')).registration.id,reg)
 assert.equal((await first(detail,ticket)).registration.id,reg)
 assert.equal((await first(detail,ticket)).serial_number,'TEST-1000')
 await asUser(other)
 assert.equal((await get("select * from unit_registrations")).length,0)
 assert.equal(await first(detail,ticket),null)
 const unrelated=await first(claim,other,'TEST-1000',product)
 assert.equal((await first(detail,unrelated)).registration,null)
 for(const id of [other,wholesaler,null]){
    await asUser(id)
    const r=await first(query,'TEST-1000')
    assert.equal(r.status,'registered')
    assert.equal(r.registration,null)
    assert.equal((await first(query,'TEST-1001')).status,'available')
 }
 await denied(detail,ticket)
 await asUser(owner)
 assert.equal((await first(query,'TEST-1000')).registration.id,reg)
 assert.equal((await first(detail,unrelated)).registration.id,reg)
 // A printed batch can use another product's prefix. Resolve only
 // unambiguous exact matches and never write inferred IDs into old claims.
 await c.exec('begin')
 await get(`update products set specifications='{"_label_tracker":{"prefix":"BATCH"}}',
   model_number='Shared model' where id=$1`,product)
 await get("update products set model_number='Shared model' where id=$1",another)
 await asUser(retailer)
 for (const [serial,expected] of [
   [' test-1003 ',another], ['TEST-404',null], ['BATCH99',null],
   ['shared model',null], ['two',another], [product.toUpperCase(),product], [' ',null],
 ]) {
   const id=await first(claim,retailer,serial,null)
   const result=await first(detail,id)
   assert.equal(result.product_id,expected,serial)
   assert.equal(result.serial_number,serial)
   assert.equal(await first('select product_id from warranty_claims where id=$1',id),null)
 }
 const saved=await first(claim,retailer,'TEST-1000',another)
 assert.equal((await first(detail,saved)).product_id,another)
 assert.equal((await first(detail,saved)).registration,null)
 const unlinked=await first(claim,retailer,'TEST-1000',null)
 assert.equal((await first(detail,unlinked)).registration.id,reg)
 await asUser(other)
 assert.equal(await first(detail,unlinked),null)
 await c.exec('rollback')
 await verifyStock({get,first,denied,asUser,owner,retailer,registration})
 await asUser(owner)
 await get('select suspend_dealer($1)',retailer)
 await asUser(retailer)
 assert.equal(await first(detail,ticket),null)
 assert.equal(await first(query,'TEST-1000'),null)
 assert.deepEqual(await get('select * from catalog_view'),[])
 assert.deepEqual(await get('select * from dealer_prices_view'),[])
 assert.deepEqual(await get('select * from products'),[])
 assert.equal((await get("select * from unit_registrations")).length,0)
 await asUser(owner)
 await get('update products set is_active=false where id=$1',product)
 assert.equal((await first(query,'TEST-1000')).registration.id,reg)
 await asUser(null)
 assert.equal(await first(query,'TEST-1000'),null)
 assert.equal(await first(query,'TEST'),null)
 console.log(scenario,'all assertions passed')
}

async function verifyAccountGuards({c,get,first,denied,asUser,owner,wholesaler}) {
  // Raw helper calls must check server-side status even if a client had a
  // previously valid session. Changes here are confined to this transaction.
  await c.exec('begin')
  await get(`insert into products(product_code,name,category,wholesale_price,retail_price)
    values ('GUARD','Guard','domestic',15,20)`)
  const helpers='select is_approved() as active, is_owner() as admin'
  const blocked=[{active:false,admin:false}]
  const prices="select price::int from dealer_prices_view where product_code='GUARD'"
  for (const role of ['anon','authenticated']) {
    assert.equal(await first("select has_function_privilege($1,'public.freeze_product_code()','execute')",role),false)
    for (const name of ['public.is_approved()', 'public.is_owner()']) {
      assert.equal(await first("select has_function_privilege($1,$2,'execute')",role,name),true)
    }
  }
  assert.equal(await first(`select exists(select from pg_proc p, lateral aclexplode(p.proacl) a
    where p.oid in ('public.is_approved()'::regprocedure, 'public.is_owner()'::regprocedure)
      and a.grantee=0 and a.privilege_type='EXECUTE')`),false)
  await asUser(null)
  assert.deepEqual(await get(helpers),blocked)
  await asUser(owner)
  assert.deepEqual(await get(helpers),[{active:true,admin:true}])
  await get("select approve_dealer($1,'wholesaler')",wholesaler)
  await asUser(wholesaler)
  assert.deepEqual(await get(helpers),[{active:true,admin:false}])
  assert.deepEqual(await get(prices),[{price:15}])
  for (const status of ['suspended','rejected','pending']) {
    await c.exec('reset role')
    await get("update profiles set status=$1 where id in ($2,$3)",status,owner,wholesaler)
    for (const id of [wholesaler,owner]) {
      await asUser(id)
      assert.deepEqual(await get(helpers),blocked)
      assert.deepEqual(await get(prices),[])
      assert.deepEqual(await get('select * from catalog_view'),[])
      assert.deepEqual(await get('select * from products'),[])
      for (const query of ['select dealer_counts()', "select resolve_unit_labels('GUARD')"]) {
        await c.exec('savepoint restricted')
        await denied(query)
        await c.exec('rollback to restricted; release restricted')
      }
    }
  }
  await c.exec('rollback')
  console.log('Approval checks, suspended and rejected account isolation and helper grants passed')
}

async function verifyStorage({get,first,denied,asUser,owner,retailer,other,wholesaler}) {
  const upload='insert into storage.objects(bucket_id,name) values ($1,$2)'
  const visible=async(name)=>first('select exists(select 1 from storage.objects where name=$1)',name)
  const remove='delete from storage.objects where name=$1 returning name'
  const update='update storage.objects set name=$1 where name=$1 returning name'
  const photo='products/fixture/front.jpg', banner='banners/fixture.jpg'
  await asUser(owner)
  await get(upload,'product-images',photo)
  await get(upload,'dashboard-banners',banner)
  await denied(upload,'unrelated','other.jpg')
  await asUser(retailer)
  const id=await first(`insert into public.complaints(user_id,subject,category,description,contact_phone)
    values ($1,'Service','other','Fixture','1') returning id`,retailer)
  const file=id+'/photo-0.jpg'
  await get(upload,'complaint-attachments',file)
  await denied(upload,'complaint-attachments',id)
  assert.equal(await visible(file),true)
  assert.deepEqual(await get(update,file),[])
  for (const user of [other,wholesaler,null]) {
    await asUser(user)
    assert.equal(await visible(photo),user!==wholesaler)
    assert.equal(await visible(banner),true)
    assert.equal(await visible(file),false)
    await denied(upload,'complaint-attachments',id+'/photo-1.jpg')
    await denied(upload,'product-images','products/fixture/extra.jpg')
    await denied(upload,'dashboard-banners','banners/extra.jpg')
    for (const name of [photo,banner,file]) {
      assert.deepEqual(await get(update,name),[])
      assert.deepEqual(await get(remove,name),[])
    }
  }
  await asUser(owner)
  assert.equal(await visible(file),true)
  for (const name of [photo,banner]) {
    assert.equal(await first(update,name),name)
    assert.equal(await first(remove,name),name)
  }
  await asUser(retailer)
  assert.equal(await first(remove,file),file)
}

async function verifyCatalogue({c, get, first, denied, asUser, owner, retailer, wholesaler, other, product}) {
  const insert = `insert into products(name,model_number,category,mrp,customer_price,wholesale_price,retail_price)
    values ('Premium RO','Model A','domestic',11999,10500,7000,8500) returning id,product_code`
  const standard = `select price::int,customer_price::int,wholesale_price,retail_price,primary_image_path
    from catalog_view where id=$1`
  const privatePrices = 'select * from dealer_prices_view where product_code=$1'
  const gallery = 'select storage_path,is_primary,sort_order from catalog_images_view where product_id=$1 order by sort_order'
  const updateGallery = 'select set_product_images(p_product_id => $1, p_images => $2::jsonb)'
  const dashboard = 'select * from dealer_counts()'
  const recent = 'select * from recent_dealer_activity(p_limit => 10)'
  const scans = 'select * from top_scanned_products(p_days => 30,p_limit => 5)'
  const activity = 'select dealer_activity(p_user => $1)'
  const withStatus = async (id, active, price) => {
    await asUser(id)
    const visible = active ? [{ price:10500, customer_price:10500, wholesale_price:null, retail_price:null, primary_image_path:front }] : []
    assert.deepEqual(await get(standard, ro), visible)
    assert.deepEqual(await get(gallery, ro), active ? images : [])
    // Legacy records without a customer price use positive MRP or no price.
    if (active) {
      assert.equal(await first('select price::int from catalog_view where id=$1',product),10900)
      assert.equal(await first("select price from catalog_view where product_code='TWO'"),null)
    }
    if (!id) {
      await denied(privatePrices,code)
      await denied('select * from products')
    } else {
      const privateRows = await get(privatePrices,code)
      assert.deepEqual(privateRows,price == null ? [] : [
        {product_code:code,name:'Premium RO',model_number:'Model A',price:String(price)+'.00',primary_image_path:front}
      ])
      if (id !== owner) {
        assert.deepEqual(await get('select id,wholesale_price,retail_price from products'),[])
        assert.deepEqual(await get('update products set customer_price=1 where id=$1 returning id',ro),[])
        assert.deepEqual(await get('delete from products where id=$1 returning id',ro),[])
      }
    }
    // Views must never provide a write path, even for an approved owner.
    for (const view of ['catalog_view','catalog_images_view','dealer_prices_view']) {
      assert.equal(await first("select has_table_privilege(current_user,$1,'INSERT,UPDATE,DELETE,TRUNCATE')",view),false)
    }
    await denied("update catalog_view set name='Modified' where id=$1",ro)
    await denied("update dealer_prices_view set name='Modified' where product_code=$1",code)
    if (id !== owner) {
      await denied(insert)
      await denied(updateGallery,ro,'[]')
      await denied(dashboard)
      await denied(recent)
      await denied(scans)
      await denied(activity,retailer)
      await denied('select dealer_email($1)',retailer)
    }
  }

  await asUser(owner)
  const [{id:ro,product_code:code}] = await get(insert)
  assert.match(code,/^MWS-DOM-\d{6}-[0-9A-Z]$/)
  assert.equal(await first('select product_code_check_char($1)',code.split('-')[2]),code.at(-1))
  assert.deepEqual(await get('select customer_price::int,retail_price::int,wholesale_price::int from products where id=$1',ro),
    [{customer_price:10500,retail_price:8500,wholesale_price:7000}])
  await get('update products set mrp=10900 where id=$1',product)
  await assert.rejects(()=>get('update products set customer_price=0 where id=$1',ro),e=>e.code==='23514')
  await assert.rejects(()=>get('update products set customer_price=12000 where id=$1',ro),e=>e.code==='23514')
  await assert.rejects(()=>get('update products set mrp=1050 where id=$1',ro),e=>e.code==='23514')
  const front = 'products/'+ro+'/front.jpg'
  const back = 'products/'+ro+'/back-2.jpg'
  const photos = [{storage_path:back,is_primary:false},{storage_path:front,is_primary:true}]
  const images = photos.map((item,sort_order)=>({...item,sort_order}))
  await get("insert into storage.objects(bucket_id,name) values ('product-images',$1),('product-images',$2)",front,back)
  await get(updateGallery,ro,JSON.stringify(photos))
  assert.deepEqual(await get(gallery,ro),images)
  const before = await get('select * from product_images where product_id=$1 order by sort_order',ro)
  for (const invalid of [
    [photos[0]], [photos[1],photos[1]], [photos[1],{...photos[0],storage_path:front}],
    [{...photos[1],storage_path:'products/'+ro+'/missing.jpg'}],
    Array(7).fill(photos[0]), {}
  ]) {
    await assert.rejects(()=>get(updateGallery,ro,JSON.stringify(invalid)),e=>e.code==='22023')
  }
  await assert.rejects(()=>get(updateGallery,product,JSON.stringify(photos)),e=>e.code==='22023')
  await assert.rejects(()=>get(updateGallery,owner,'[]'),e=>e.code==='P0002')
  // The second item passes path validation and fails during the insert after
  // deleting the previous gallery. Even the prior row IDs must survive.
  await assert.rejects(()=>get(updateGallery,ro,JSON.stringify([photos[1],{storage_path:back}])),e=>e.code==='23502')
  assert.deepEqual(await get('select * from product_images where product_id=$1 order by sort_order',ro),before)
  await withStatus(owner,true,null)
  await withStatus(null,true,null)
  await withStatus(retailer,true,null)
  await withStatus(wholesaler,true,7000)
  await asUser(retailer)
  await get(`insert into scan_events(product_id,scanned_by,scanned_role,source,scanned_at)
    values($1,$2,'retailer','camera',now()),($1,$2,'retailer','manual',now()-interval '60 days')`,ro,retailer)
  await asUser(owner)
  assert.deepEqual(await get(dashboard),[{wholesaler_count:1,retailer_count:2,pending_count:0,suspended_count:0}])
  const events = await get(recent)
  assert.deepEqual(new Set(events.map(row=>row.user_id)),new Set([retailer,wholesaler,other]))
  assert.equal(events.length,3)
  assert.equal(events.find(row=>row.user_id===retailer).activity_type,'scan')
  assert.equal(events.find(row=>row.user_id===wholesaler).activity_type,'signup')
  assert.equal((await first(activity,retailer)).total_scans,2)
  assert.equal((await first(activity,wholesaler)).total_scans,0)
  assert.equal(await first('select dealer_email($1)',retailer),'retailer@example.com')
  assert.deepEqual(await get(scans),[{product_id:ro,product_name:'Premium RO',product_code:code,category:'domestic',scan_count:1}])
  await get('select suspend_dealer($1)',wholesaler)
  await withStatus(wholesaler,false,null)
  await asUser(owner)
  assert.deepEqual(await get(dashboard),[{wholesaler_count:0,retailer_count:2,pending_count:0,suspended_count:1}])
  await get('select reactivate_dealer($1)',wholesaler)
  await withStatus(wholesaler,true,7000)
  await asUser(owner)
  await get('update products set customer_price=9900,wholesale_price=6050,retail_price=7450 where id=$1',ro)
  for (const id of [wholesaler,retailer]) {
    await asUser(id)
    assert.equal(await first(standard,ro),9900)
    assert.deepEqual(await get('select price::int from dealer_prices_view where product_code=$1',code),
      id === wholesaler ? [{price:6050}] : [])
  }
  await asUser(owner)
  await get('update products set is_active=false where id=$1',ro)
  for (const id of [null,owner,retailer,wholesaler]) {
    await asUser(id)
    assert.deepEqual(await get(standard,ro),[])
    assert.deepEqual(await get(gallery,ro),[])
    if (id) assert.deepEqual(await get(privatePrices,code),[])
  }
  await asUser(owner)
  await get(updateGallery,ro,'[]')
  assert.deepEqual(await get('select * from product_images where product_id=$1',ro),[])
  console.log('Catalogue, trade price isolation, dashboard and gallery checks passed')
}

async function verifyStock({get,first,denied,asUser,owner,retailer,registration}) {
  const resolve = 'select resolve_unit_labels($1)'
  const ensure = 'select ensure_product_label_range($1,$2,$3)'
  const sale = 'select add_product_stock($1,$2,$3,$4)'
  const scan = 'select record_product_scan_dispatch($1,$2)'
  const request = () => first('select gen_random_uuid()')
  const quantity = 'select stock_quantity from products where id=$1'
  const product = "insert into products(product_code,name,category,stock_quantity,in_stock,wholesale_price,retail_price) values($1,$2,'domestic',0,false,120,150) returning id"
  await asUser(owner)
  // A purchase still locks an unlabelled product. A label alone locks
  // a different product before the first purchase is registered.
  const plain=await first(product,'PLAIN','Unlabelled')
  assert.equal(await first("update products set product_code='CUSTOM' where id=$1 returning product_code",plain),'CUSTOM')
  await first(registration,'CUSTOM',plain,owner,'Purchase')
  await assert.rejects(()=>first("update products set product_code='LATER' where id=$1",plain),e=>e.code==='23514')
  const a = await first(product,'RO-A','Filter A')
  const b = await first(product,'RO-B','Filter B')
  const id = await request()
  await asUser(null)
  await denied(resolve,'001')
  await denied(sale,a,'RO-A',2,id)
  await asUser(retailer)
  await denied(sale,a,'RO-A',2,id)
  await denied('select * from product_stock_receipts')
  assert.deepEqual(await get("update products set stock_quantity=50 where id=$1 returning id",a),[])
  await asUser(owner)
  const receipt = await first(sale,a,'RO-A',2,id)
  assert.deepEqual(receipt,{stock_quantity:2,first_code:'RO-A-001',last_code:'RO-A-002',labels:['RO-A-001','RO-A-002']})
  await assert.rejects(()=>first("update products set product_code='NEW' where id=$1",a),e=>e.code==='23514')
  assert.deepEqual(await first(sale,a,'RO-A',2,id),receipt)
  await assert.rejects(()=>first(sale,a,'RO-A',3,id),e=>e.code==='22023')
  assert.equal(await first(quantity,a),2)
  await asUser(retailer)
  assert.deepEqual(await first(resolve,' 001 '),[{product_name:'Filter A',product_code:'RO-A',serial_number:'RO-A-001',registered:false}])
  await assert.rejects(()=>first(registration,'RO-A',a,retailer,'Bad'),e=>e.code==='22023')
  await assert.rejects(()=>first(registration,'RO-A-001',b,retailer,'Wrong product'),e=>e.code==='22023')
  const registered=await first(registration,' ro-a-001 ',a,retailer,'First sale')
  await assert.rejects(()=>first(registration,'RO-A-001',a,retailer,'Duplicate'),e=>e.code==='23505')
  assert.equal(await first("select unit_id from unit_registrations where id=$1",registered),'RO-A-001')
  for(const source of ['manual','camera','camera']){
    const result=await first(scan,'RO-A-001',source)
    assert.equal(result.new_stock,2)
    assert.equal(result.previous_stock,2)
  }
  await get("insert into scan_events(product_id,scanned_by,scanned_role,source) values($1,$2,'retailer','camera')",a,retailer)
  await asUser(owner)
  assert.equal(await first(quantity,a),2)
  await get("update products set stock_quantity=0,in_stock=false where id=$1",a)
  assert.equal((await first(scan,'RO-A-001','manual')).new_stock,0)
  await assert.rejects(()=>first("update products set product_code='NEW' where id=$1",a),e=>e.code==='23514')
  await assert.rejects(()=>first("update unit_registrations set unit_id='RO-B' where id=$1",registered),e=>e.code==='23514')
  const replenishment=await first(sale,a,'LOT.7',2,await request())
  assert.deepEqual(replenishment.labels,['LOT.7-003','LOT.7-004'])
  assert.equal(replenishment.stock_quantity,2)
  assert.equal((await first('select lookup_product_by_barcode($1)','RO-A-001')).registration.id,registered)
  assert.equal((await first('select lookup_product_by_barcode($1)','LOT.7-003')).product_id,a)
  assert.equal(await first('select product_code from products where id=$1',a),'RO-A')
  await first(sale,b,'RO-B',1,await request())
  for(const [batch,count,code] of [['LOT.7',2,'23505'],['RO-A',1,'23505'],['invalid batch',1,'22023'],['TEST',0,'22023'],['TEST',1001,'22023']]){
    const key=await request()
    await assert.rejects(()=>first(sale,b,batch,count,key),e=>e.code===code)
  }
  assert.equal(await first(quantity,b),1)
  const mix=['RO-A-001','RO-A-002','LOT.7-003','LOT.7-004']
  assert.deepEqual(await first(ensure,a,1,4),mix)
  assert.deepEqual(await first(ensure,a,1,4),mix)
  await assert.rejects(()=>first(ensure,a,1,5),e=>e.code==='22023')
  const c=await first(product,'RO-C','Filter C')
  await get('update products set stock_quantity=3 where id=$1',c)
  assert.deepEqual(await first(ensure,c,2,2),['RO-C-002','RO-C-003'])
  assert.deepEqual(await first(ensure,c,1,3),['RO-C-001','RO-C-002','RO-C-003'])
  assert.equal((await first('select lookup_product_by_barcode($1)','RO-C-002')).product_id,c)
  assert.equal(await first(quantity,c),3)
  await asUser(retailer)
  await denied(ensure,a,1,4)
  const choices=await first(resolve,'001')
  assert.deepEqual(choices.map(x=>[x.serial_number,x.registered]),[['RO-A-001',true],['RO-B-001',false],['RO-C-001',false]])
  assert.equal((await first(resolve,'RO-A')).length,4)
  assert.equal((await first(resolve,'lot.7')).length,2)
  assert.equal((await first(resolve,'RO-B-001')).length,1)
  assert.deepEqual(await first(resolve,'unknown'),[])
  console.log('Admin-only stock, retry, batch labels, ambiguity, registration and repeated scans passed')
}
