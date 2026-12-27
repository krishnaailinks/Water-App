// Disposable local Postgres only. No Supabase credentials or customer data.
import { PGlite } from '@electric-sql/pglite'
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto'
import { readFileSync } from 'node:fs'
import assert from 'node:assert/strict'

const sql = path => readFileSync(new URL('../' + path, import.meta.url), 'utf8')
const db = new PGlite({ extensions: { pgcrypto } })
const run = async (s, ...args) => (await db.query(s, args)).rows
const one = async (...args) => Object.values((await run(...args))[0])[0]
const reject = (code, ...args) => assert.rejects(() => run(...args), e => e.code === code)
const asUser = async id => {
  await db.exec('set role authenticated')
  await one("select set_config('app.test_uid',$1,false)", id)
}
const due = async (id, age = '1 minute') => {
  await db.exec('reset role')
  await run('update replacement_reminders set scheduled_at=now()-$2::interval where id=$1', id, age)
  await db.exec('set role service_role')
}
try {
  await db.exec(`
    create role anon;
    create role authenticated;
    create role service_role;
    create schema auth;
    create table auth.users(id uuid primary key, email text, created_at timestamptz default now(), raw_user_meta_data jsonb);
    create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('app.test_uid',true),'')::uuid;$$;
    grant usage on schema auth to anon, authenticated;
    create schema storage;
    create table storage.buckets(id text primary key,name text,public boolean);
    create table storage.objects(bucket_id text,name text);
    create function storage.foldername(text) returns text[] language sql immutable as $$select string_to_array($1,'/');$$;
    alter default privileges in schema public grant all on tables to authenticated, anon;
    alter default privileges in schema public grant all on functions to authenticated, anon;
  `)
  await db.exec(sql('master_schema.sql'))
  const migration = sql('migrations/0032_replacement_reminders.sql')
  await db.exec(migration)
  await db.exec(migration)
  const filterMigration = sql('migrations/0035_wholesale_prices_and_filter_reminders.sql')
  await db.exec(filterMigration)
  await db.exec(filterMigration)
  const add = "insert into auth.users(id,email,raw_user_meta_data) values(gen_random_uuid(),$1,'{}') returning id"
  const owner = await one(add, 'owner@example.com')
  const retailer = await one(add, 'retailer@example.com')
  await run("update profiles set role='owner', status='approved' where id=$1", owner)
  const reg = await one(`insert into unit_registrations(registered_by,customer_name,customer_phone,customer_city,customer_address,
    purchase_date,installation_date,warranty_start_date,warranty_months,warranty_end_date)
    values($1,'Test Customer','6000000000','Test','Test',current_date,current_date,current_date,12,current_date+365) returning id`, retailer)
  const save = 'select save_replacement_reminder($1,$2,$3,$4,$5,$6,$7,$8)'
  const cancel = 'select cancel_replacement_reminder($1)'
  const withdraw = 'select cancel_phone_reminders($1)'
  const claim = 'select * from claim_replacement_reminder()'
  const finish = 'select finish_replacement_reminder($1,$2,$3,$4)'
  const count = 'select count(*)::integer from replacement_reminders'
  const status = 'select status from replacement_reminders where id=$1'
  const future = new Date(Date.now()+3600000).toISOString()
  const mobile = '+916000000000'
  const args = [null, reg, 'Test Customer', mobile, 'Domestic RO', 'Filter', future, true]
  const part = name => [...args.slice(0,5), name, future, true]

  // A wholesaler can confirm a single linked filter, never read the queue,
  // choose arbitrary message content, edit someone else's job or dispatch it.
  const seller = await one(add, 'seller@example.com')
  const colleague = await one(add, 'colleague@example.com')
  await run("update profiles set role='wholesaler', status='approved' where id in ($1,$2)", seller, colleague)
  const product = await one(`insert into products(product_code,name,category,wholesale_price,retail_price)
    values ('RO-A','Test RO','domestic',100,200) returning id`)
  await run("insert into product_qr_labels(product_id,qr_code,sequence_number) values($1,'RO-A-001',1)",product)
  await asUser(seller)
  const purchase = await one(`insert into unit_registrations(unit_id,product_id,registered_by,customer_name,customer_phone,
    customer_city,customer_address,purchase_date,installation_date,warranty_start_date,warranty_months,warranty_end_date)
    values ('RO-A-001',$1,$2,'Test Customer','60000 00000','','',current_date,current_date,current_date,12,current_date+365)
    returning id`, product,seller)
  const filter = 'select schedule_registration_filter($1,$2,$3,$4,$5,$6,$7)'
  const request = [purchase,product,'Test Customer',mobile,'Test RO',future,true]
  await db.exec('set role anon')
  await reject('42501',filter,...request)
  await asUser(retailer)
  await reject('42501',filter,...request)
  await asUser(colleague)
  await reject('23503',filter,...request)
  await asUser(seller)
  await reject('42501',save,...args.with(1,purchase))
  await reject('42501',claim)
  for (const [index,value] of [[0,reg],[1,reg],[2,'Incorrect'],[3,'+916000000001'],[4,'Changed']]) {
    await reject('23503',filter,...request.with(index,value))
  }
  for (const [index,value] of [[5,'infinity'],[5,'2000-01-01'],[6,false],[6,null]]) {
    await reject('22023',filter,...request.with(index,value))
  }
  const scheduled = await one(filter,...request)
  await reject('23505',filter,...request.with(5,new Date(Date.now()+7200000).toISOString()))
  await reject('42501',cancel,scheduled)
  assert.equal(await one(count),0)
  await asUser(owner)
  assert.deepEqual(await run(`select confirmed_by, registration_id, phone_e164, product_name, part_name, opt_in, status
    from replacement_reminders where id=$1`,scheduled),[{
    confirmed_by:seller,registration_id:purchase,phone_e164:mobile,product_name:'Test RO',
    part_name:'Filter',opt_in:true,status:'pending'
  }])
  await run("update unit_registrations set customer_phone='6000000001' where id=$1",purchase)
  assert.equal(await one(status,scheduled),'cancelled')
  await db.exec('reset role')
  await run("update profiles set status='suspended' where id=$1",seller)
  await asUser(seller)
  await reject('42501',filter,...request)
  await db.exec('reset role')
  await run('delete from unit_registrations where id=$1',purchase)
  console.log('Wholesaler scheduling passed with restricted creation, contact validation and owner-only management.')

  await db.exec('set role anon')
  await reject('42501', count)
  await reject('42501', claim)
  await reject('42501', save, ...args)
  await asUser(owner)
  await reject('42501', 'delete from replacement_reminders')
  await reject('42501', claim)
  await reject('42501', finish, reg, 'sent', 'fake', null)
  for (const [index, value] of [[7,false], [7,null], [6,'2000-01-01'], [6,'infinity'],
    [3,'+910000000000'], [3,''], [4,'  '], [5,'Bad\nline'], [2,'X'.repeat(101)]]) {
    await reject('22023', save, ...args.with(index,value))
  }
  await reject('23503', save, ...args.with(1,owner))
  await reject('23503', save, ...args.with(3,'+916000000001'))
  await reject('23503', save, ...args.with(2,'Wrong name'))
  const linked = await one(save, ...part('Tubing'))
  await reject('P0002', save, ...args.with(0,linked).with(1,null))
  const changePhone = 'update unit_registrations set customer_phone=$2 where id=$1'
  await asUser(retailer)
  await run(changePhone,reg,'+91 (60000) 00000')
  await asUser(owner)
  assert.equal(await one(status,linked),'pending')
  await asUser(retailer)
  await run(changePhone,reg,'6000000001')
  await asUser(owner)
  assert.equal(await one(status,linked),'cancelled')
  await reject('23503', save, ...args)
  await run(changePhone,reg,'06000000000')
  const changedName = await one(save, ...part('Hose'))
  await run("update unit_registrations set customer_name='New customer' where id=$1",reg)
  assert.equal(await one(status,changedName),'cancelled')
  await run("update unit_registrations set customer_name='Test Customer' where id=$1",reg)
  const id = await one(save, ...args)
  await reject('23505', save, ...part('  FiLter  '))
  assert.equal(await one(save, ...part('Carbon    filter').with(0,id)), id)
  assert.equal(await one('select part_name from replacement_reminders where id=$1',id), 'Carbon filter')
  await asUser(retailer)
  assert.equal(await one(count), 0)
  await reject('42501', save, ...args)
  await reject('42501', cancel, id)
  await reject('42501', withdraw, mobile)
  await reject('42501', claim)
  await asUser(owner)
  await run(cancel,id)
  await reject('P0002', save, ...args.with(0,id))
  await reject('P0002', cancel,id)
  const nozzle = await one(save, ...part('Nozzle'))
  const membrane = await one(save, ...part('Membrane'))
  const other = await one(save, ...part('Nozzle').with(1, null).with(3, '+916000000001'))
  assert.equal(await one(withdraw,mobile),2)
  assert.equal(await one(status,nozzle),'cancelled')
  assert.equal(await one(status,membrane),'cancelled')
  assert.equal(await one(status,other),'pending')
  await db.exec('set role service_role')
  assert.deepEqual(await run(claim),[])
  await due(nozzle)
  assert.deepEqual(await run(claim),[])
  await due(other)
  assert.equal((await run(claim))[0].id,other)
  assert.deepEqual(await run(claim),[])
  await asUser(owner)
  await reject('P0002', cancel,other)
  await db.exec('set role service_role')
  await reject('22023', finish,other,'sent',null,null)
  assert.equal(await one(finish,other,'sent','wamid.test',null),true)
  assert.equal(await one(finish,other,'failed',null,'test'),false)
  await asUser(owner)
  assert.equal(await one(status,other),'sent')
  const interrupted = await one(save,...part('Pump').with(1,null))
  await due(interrupted)
  assert.equal((await run(claim))[0].id,interrupted)
  await db.exec("reset role;update replacement_reminders set claimed_at=now()-interval '6 minutes' where status='sending';set role service_role")
  assert.deepEqual(await run(claim),[])
  await asUser(owner)
  assert.equal(await one(status,interrupted),'unknown')
  const expired = await one(save,...part('Tap'))
  await due(expired,'2 days')
  assert.deepEqual(await run(claim),[])
  await asUser(owner)
  assert.equal(await one(status,expired),'failed')
  const deleted = await one(save,...part('Valve'))
  await db.exec('reset role')
  await run('delete from unit_registrations where id=$1',reg)
  assert.deepEqual(await run(status,deleted),[])
  await run("update profiles set status='suspended' where id=$1", owner)
  await asUser(owner)
  await reject('42501', save,...args)
  assert.equal(await one(count),0)
  console.log('Reminder SQL passed: migration replay, permissions, validation, edits, opt-out, duplicate protection, claim, completion, timeout, expiry and registration deletion.')
  // Capture the scheduled SQL locally. Simulate only extension discovery and
  // the three managed services. No pg_net or network connection is required.
  await db.exec(`
    reset role;
    create schema cron;
    create schema vault;
    create schema net;
    create temp table test_extensions(extname text);
    insert into test_extensions values ('pg_cron'), ('pg_net');
    create table vault.decrypted_secrets(name text, decrypted_secret text);
    create table cron.jobs(job_name text primary key, timing text, command text);
    create function cron.schedule(text,text,text) returns void language sql as $$
      insert into cron.jobs values ($1,$2,$3)
        on conflict (job_name) do update set timing=$2, command=$3
    $$;
    create function net.http_post(url text, headers jsonb, body jsonb, timeout_milliseconds int)
      returns jsonb language sql as $$
        select jsonb_build_object('url',url,'headers',headers,'body',body,'timeout',timeout_milliseconds)
    $$;
  `)
  const schedule = sql('schedule_replacement_reminders.sql').replaceAll('from pg_extension ', 'from test_extensions ')
  await assert.rejects(()=>db.exec(schedule), /in Vault first/)
  await db.exec('rollback')
  const fake = 'test-only'.repeat(5)
  await run("insert into vault.decrypted_secrets values ('reminder_project_url','https://test.supabase.co'), ('reminder_cron_secret',$1)",fake)
  await db.exec(schedule)
  await db.exec(schedule)
  assert.deepEqual(await run('select job_name,timing from cron.jobs'),
    [{job_name:'dispatch-replacement-reminders',timing:'* * * * *'}])
  const command = await one('select command from cron.jobs')
  assert(!command.includes(fake))
  assert.deepEqual(await one(command),{
    url:'https://test.supabase.co/functions/v1/send-replacement-reminders',
    headers:{'Content-Type':'application/json','x-reminder-token':fake},
    body:{}, timeout:55000
  })
  const mobileOrigin = 'https://mobile-api.example.com'
  const setUrl = (value) => run("update vault.decrypted_secrets set decrypted_secret=$1 where name='reminder_project_url'",value)
  const refuse = async () => {
    await assert.rejects(()=>db.exec(schedule), /approved HTTPS mobile origin/)
    await db.exec('rollback')
  }
  await setUrl(mobileOrigin)
  await refuse() // A custom domain always needs a separately confirmed origin.
  assert.deepEqual(await run(command),[]) // Changing the URL cannot retarget an installed job.
  await run("insert into vault.decrypted_secrets values ('reminder_mobile_origin',$1)",mobileOrigin)
  for (const value of [mobileOrigin+'.other.com','https://test.supabase.co']) {
    await setUrl(value)
    await refuse()
  }
  for (const value of ['http://mobile-api.example.com','https://127.0.0.1','https://kong.local',
    'https://user@mobile-api.example.com', mobileOrigin+':8000',mobileOrigin+'/other',mobileOrigin+'?q=1',mobileOrigin+'#part']) {
    await run("update vault.decrypted_secrets set decrypted_secret=$1 where name <> 'reminder_cron_secret'",value)
    await refuse()
  }
  await run("update vault.decrypted_secrets set decrypted_secret=$1 where name <> 'reminder_cron_secret'",mobileOrigin)
  await db.exec(schedule)
  const pinned = await one('select command from cron.jobs')
  assert(!pinned.includes(fake))
  assert.equal((await one(pinned)).url,mobileOrigin+'/functions/v1/send-replacement-reminders')
  await run("update vault.decrypted_secrets set decrypted_secret=$1 where name='reminder_cron_secret'",fake+'-rotated')
  assert.equal((await one(pinned)).headers['x-reminder-token'],fake+'-rotated')
  await run("update vault.decrypted_secrets set decrypted_secret='https://other.example.com' where name <> 'reminder_cron_secret'")
  assert.deepEqual(await run(pinned),[])
  console.log('Scheduler SQL passed with simulated Cron, Vault and pg_net. No HTTP sent.')
} finally {
  await db.close()
}
