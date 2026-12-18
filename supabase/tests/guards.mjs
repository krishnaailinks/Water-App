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
 await c.exec('create role anon;create role authenticated;')
 await run(c,`
    create schema auth;
    create table auth.users(id uuid primary key, email text, created_at timestamptz default now(), raw_user_meta_data jsonb);
    create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.test_uid',true),'')::uuid;$$;
    grant usage on schema auth to anon, authenticated;
    create schema storage;
    create table storage.buckets(id text primary key,name text,public boolean);
    create table storage.objects(bucket_id text,name text);
    create function storage.foldername(text) returns text[] language sql immutable as $$select string_to_array($1,'/');$$;
    alter default privileges in schema public grant all on tables to authenticated, anon;
 `,scenario+' auth and storage stubs')
 if(scenario==='upgraded'){
    await run(c,sql(previous),'old schema')
    const files=list(path+'migrations/').filter(n=>/^00(28|29|30|31)_.*[.]sql$/.test(n)).sort()
    for(const n of files) await run(c,sql(path+'migrations/'+n),n)
    await run(c,sql(path+'migrations/'+files.at(-1)),'0031 reapplication')
 }else{
    await run(c,sql(path+'master_schema.sql'),'new schema')
    await run(c,sql(path+'master_schema.sql'),'new schema repeated')
    await run(c,sql(path+'fix_permissions.sql'),'permissions script')
 }
 await verify(c,scenario)
 await c.close()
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
 await get('select suspend_dealer($1)',retailer)
 await asUser(retailer)
 assert.equal(await first(detail,ticket),null)
 assert.equal(await first(query,'TEST-1000'),null)
 assert.equal((await get("select * from unit_registrations")).length,0)
 await asUser(owner)
 await get('update products set is_active=false where id=$1',product)
 assert.equal((await first(query,'TEST-1000')).registration.id,reg)
 await asUser(null)
 assert.equal(await first(query,'TEST-1000'),null)
 assert.equal(await first(query,'TEST'),null)
 console.log(scenario,'all assertions passed')
}
