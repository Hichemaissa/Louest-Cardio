-- Disposable CI database, not production.
create role anon;
create role authenticated;
create schema auth;
create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
grant usage on schema auth to authenticated,anon;
create schema louest_cardio;
grant usage on schema louest_cardio to authenticated;
create table louest_cardio.demo(owner_id uuid primary key references auth.users(id) on delete cascade,revision bigint not null,data jsonb not null);
alter table louest_cardio.demo enable row level security;
create policy owner_only on louest_cardio.demo for all to authenticated using(owner_id=auth.uid()) with check(owner_id=auth.uid());
grant select,insert,update on louest_cardio.demo to authenticated;
insert into auth.users values('10000000-0000-0000-0000-000000000001'),('10000000-0000-0000-0000-000000000002'),('10000000-0000-0000-0000-000000000003');
insert into louest_cardio.demo values('10000000-0000-0000-0000-000000000001',1,'{"patients":["Patient fictif"],"profiles":{"0":{"birth":"","phone":"","town":"Oran","cover":"CNAS","privateNotes":"secret-profile"}},"visits":[{"p":0,"d":"2027-01-01","t":"10:00","s":3,"k":0,"fee":1000,"paid":0,"note":"secret-note","draft":"secret-draft","reports":{"1":"secret-report"}}],"reminderJobs":[{"i":0,"key":"synthetic-preservation"}]}');
