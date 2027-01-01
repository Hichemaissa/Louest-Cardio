-- Louest Cardio: separate the doctor's demo from a linked secretary.
-- No production dispatch, no patient data migration, no modification of existing RLS.
create table if not exists louest_cardio.team_member (
  owner_id uuid primary key references auth.users(id) on delete cascade,
  member_id uuid unique not null references auth.users(id) on delete cascade,
  check (owner_id <> member_id)
);
create table if not exists louest_cardio.team_invite (
  owner_id uuid primary key references auth.users(id) on delete cascade,
  digest text unique not null, expires_at timestamptz not null
);
alter table louest_cardio.team_member enable row level security;
alter table louest_cardio.team_invite enable row level security;
revoke all on louest_cardio.team_member, louest_cardio.team_invite from public, anon, authenticated;

create or replace function louest_cardio.team_control(action text, invitation text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); clinic uuid; invite_code text; member boolean;
begin
 if uid is null then raise exception 'Login required' using errcode='42501'; end if;
 -- Serialize membership changes, which are infrequent.
 perform pg_advisory_xact_lock(15478123, 301);
 select owner_id into clinic from louest_cardio.team_member where member_id=uid;
 if action='status' then
   if clinic is not null then return jsonb_build_object('role','secretary'); end if;
   return jsonb_build_object('role','owner','hasSecretary',exists(select 1 from louest_cardio.team_member where owner_id=uid));
 elsif action='leave' then
   delete from louest_cardio.team_member where member_id=uid;
   return jsonb_build_object('role','owner','hasSecretary',false);
 elsif action='accept' then
   if clinic is not null or exists(select 1 from louest_cardio.team_member where owner_id=uid) then
      raise exception 'Leave the existing team first' using errcode='42501';
   end if;
   select owner_id into clinic from louest_cardio.team_invite where digest=md5(upper(trim(invitation))) and expires_at>now();
   if clinic is null or clinic=uid or exists(select 1 from louest_cardio.team_member where member_id=clinic or owner_id=clinic) then
      raise exception 'Invalid or expired invitation' using errcode='42501';
   end if;
   insert into louest_cardio.team_member values(clinic,uid);
   delete from louest_cardio.team_invite where owner_id=clinic;
   delete from louest_cardio.team_invite where owner_id=uid;
   return jsonb_build_object('role','secretary');
 elsif clinic is not null then raise exception 'Doctor only' using errcode='42501';
 elsif action='invite' then
   if exists(select 1 from louest_cardio.team_member where owner_id=uid) then raise exception 'Secretary already connected' using errcode='42501'; end if;
   insert into louest_cardio.demo(owner_id,revision,data) values(uid,1,'{"patients":[],"visits":[],"profiles":{}}') on conflict (owner_id) do nothing;
   invite_code:=upper(replace(gen_random_uuid()::text,'-',''));
   insert into louest_cardio.team_invite values(uid,md5(invite_code),now()+interval '24 hours')
     on conflict(owner_id) do update set digest=excluded.digest,expires_at=excluded.expires_at;
   return jsonb_build_object('role','owner','code',invite_code,'hasSecretary',false);
 elsif action='revoke' then
   delete from louest_cardio.team_member where owner_id=uid;
   delete from louest_cardio.team_invite where owner_id=uid;
   return jsonb_build_object('role','owner','hasSecretary',false);
 else raise exception 'Unsupported action'; end if;
end $$;
revoke all on function louest_cardio.team_control(text,text) from public,anon,authenticated;
grant execute on function louest_cardio.team_control(text,text) to authenticated;
create or replace function public.cardio_team_control(action text, invitation text default null)
returns jsonb language sql security invoker set search_path='' as $$select louest_cardio.team_control(action,invitation)$$;
revoke all on function public.cardio_team_control(text,text) from public,anon,authenticated;
grant execute on function public.cardio_team_control(text,text) to authenticated;

create or replace function louest_cardio.pick_keys(obj jsonb, keys text[])
returns jsonb language sql immutable set search_path='' as $$
 select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) from jsonb_each(coalesce(obj,'{}'::jsonb)) where key=any(keys)
$$;
revoke all on function louest_cardio.pick_keys(jsonb,text[]) from public,anon,authenticated;
create or replace function louest_cardio.secretary_view(full_data jsonb)
returns jsonb language plpgsql immutable set search_path='' as $$
declare v jsonb; prof jsonb; vv jsonb:='[]'; pp jsonb:='{}'; k text;
begin
 for v in select value from jsonb_array_elements(coalesce(full_data->'visits','[]')) loop
   vv:=vv||jsonb_build_array(louest_cardio.pick_keys(v,array['p','d','t','k','s','exams','fee','paid','priced','payments','walkIn','arrived','deleted'])||'{"note":"","draft":""}'::jsonb);
 end loop;
 for k,prof in select key,value from jsonb_each(coalesce(full_data->'profiles','{}')) loop
   pp:=pp||jsonb_build_object(k,louest_cardio.pick_keys(prof,array['birth','phone','town','cover','wilaya','wa','sms','consentAt']));
 end loop;
 return louest_cardio.pick_keys(full_data,array['patients','archivedPatients','rates','included'])||jsonb_build_object('visits',vv,'profiles',pp);
end $$;
revoke all on function louest_cardio.secretary_view(jsonb) from public,anon,authenticated;

-- Only the projected snapshot is ever returned to the secretary.
create or replace function louest_cardio.secretary_snapshot(expected bigint default null, snapshot jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); clinic uuid; item louest_cardio.demo; oldv jsonb; newv jsonb; ov jsonb; nv jsonb; merged jsonb; vis jsonb; people jsonb; profs jsonb; p jsonb; oldp jsonb; idx text; i int; n int; old_count int; old_pc int; st int; ns int; fee bigint; paid bigint; opaid bigint; old_pay jsonb; new_pay jsonb; payment jsonb; j int; changed boolean; protected_visit boolean; today_d text:=to_char(now() at time zone 'Africa/Algiers','YYYY-MM-DD');
begin
 if uid is null then raise exception 'Login required' using errcode='42501'; end if;
 -- Same lock as team revocation; no writes can race after access is revoked.
 perform pg_advisory_xact_lock(15478123,301);
 select owner_id into clinic from louest_cardio.team_member where member_id=uid;
 if clinic is null then raise exception 'Secretary access required' using errcode='42501'; end if;
 select * into item from louest_cardio.demo where owner_id=clinic for update;
 if not found then raise exception 'Cabinet unavailable'; end if;
 oldv:=louest_cardio.secretary_view(item.data);
 if expected is null then return jsonb_build_object('revision',item.revision,'data',oldv); end if;
 if expected<>item.revision then raise exception 'Version conflict' using errcode='40001'; end if;
 if jsonb_typeof(snapshot)<>'object' or octet_length(snapshot::text)>1400000
    or jsonb_typeof(snapshot->'patients') is distinct from 'array'
    or jsonb_typeof(snapshot->'visits') is distinct from 'array'
    or jsonb_typeof(snapshot->'profiles') is distinct from 'object'
    or (snapshot-ARRAY['patients','visits','profiles']) is distinct from (oldv-ARRAY['patients','visits','profiles']) then
   raise exception 'Invalid administrative snapshot' using errcode='42501'; end if;
 people:=snapshot->'patients'; profs:=coalesce(item.data->'profiles','{}');
 old_pc:=jsonb_array_length(oldv->'patients');
 if jsonb_array_length(people)<old_pc or jsonb_array_length(people)>10000 then raise exception 'Patient removal is restricted'; end if;
 for i in 0..jsonb_array_length(people)-1 loop
   if jsonb_typeof(people->i)<>'string' or length(trim(people->>i)) not between 1 and 48 then raise exception 'Invalid name'; end if;
   if coalesce(oldv->'archivedPatients','[]') @> jsonb_build_array(i) and people->i is distinct from oldv->'patients'->i then raise exception 'Archived patient'; end if;
 end loop;
 for idx,p in select key,value from jsonb_each(snapshot->'profiles') loop
   if idx !~ '^(0|[1-9][0-9]{0,4})$' or idx::int>=jsonb_array_length(people) or jsonb_typeof(p)<>'object' then raise exception 'Invalid profile'; end if;
   oldp:=oldv->'profiles'->idx;
   if p is not distinct from oldp then continue; end if;
   if coalesce(oldv->'archivedPatients','[]') @> jsonb_build_array(idx::int) then raise exception 'Archived patient'; end if;
   if p is distinct from louest_cardio.pick_keys(p,array['birth','phone','town','cover','wilaya','wa','sms','consentAt']) or
      jsonb_typeof(p->'birth') is distinct from 'string' or jsonb_typeof(p->'phone') is distinct from 'string' or
      jsonb_typeof(p->'town') is distinct from 'string' or jsonb_typeof(p->'cover') is distinct from 'string' or
      length(p->>'phone')>22 or length(p->>'town')>60 or length(p->>'birth')>10 or length(p->>'cover')>25 or length(coalesce(p->>'wilaya',''))>2 or
      (p->'wa') not in ('true'::jsonb,'false'::jsonb) or coalesce(p->'sms','false')<>'false'::jsonb then raise exception 'Invalid administrative profile'; end if;
   profs:=jsonb_set(profs,array[idx],coalesce(profs->idx,'{}')||p,true);
 end loop;
 -- A partial snapshot cannot erase another person's profile.
 if exists(select 1 from jsonb_object_keys(oldv->'profiles') k where not (snapshot->'profiles' ? k)) then raise exception 'Profile removal restricted'; end if;
 vis:='[]'; old_count:=jsonb_array_length(oldv->'visits'); n:=jsonb_array_length(snapshot->'visits');
 if n<old_count or n>25000 then raise exception 'Visit removal restricted'; end if;
 for i in 0..n-1 loop
   ov:=oldv->'visits'->i; nv:=snapshot->'visits'->i; newv:=nv;
   if nv is not distinct from ov then vis:=vis||jsonb_build_array(item.data->'visits'->i); continue; end if;
   if nv is distinct from louest_cardio.pick_keys(nv,array['p','d','t','k','s','exams','fee','paid','priced','payments','walkIn','arrived','deleted','note','draft'])
      or nv->>'note' is distinct from '' or nv->>'draft' is distinct from '' or
      jsonb_typeof(nv->'p') is distinct from 'number' or jsonb_typeof(nv->'s') is distinct from 'number' or jsonb_typeof(nv->'k') is distinct from 'number' or
      jsonb_typeof(nv->'fee') is distinct from 'number' or jsonb_typeof(nv->'paid') is distinct from 'number' or
      not coalesce(nv->>'d' ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$',false) or not coalesce(nv->>'t' ~ '^([01][0-9]|2[0-3]):[0-5][0-9]$',false) then raise exception 'Invalid visit'; end if;
   if (nv->>'d')::date::text <> nv->>'d' or (nv->>'p') !~ '^[0-9]+$' or (nv->>'k') !~ '^[0-4]$' or (nv->>'s') !~ '^[0-4]$'
      or (nv->>'fee') !~ '^[0-9]+$' or (nv->>'paid') !~ '^[0-9]+$' then raise exception 'Invalid visit values'; end if;
   if (nv->>'p')::int>=jsonb_array_length(people) or coalesce(oldv->'archivedPatients','[]') @> jsonb_build_array((nv->>'p')::int) then raise exception 'Invalid patient'; end if;
   if nv ? 'exams' and (jsonb_typeof(nv->'exams')<>'array' or exists(select 1 from jsonb_array_elements(nv->'exams') x where x not in ('1','2','3'))) then raise exception 'Invalid acts'; end if;
   ns:=(nv->>'s')::int; fee:=(nv->>'fee')::bigint; paid:=(nv->>'paid')::bigint;
   if fee<0 or paid<0 or fee>99999999 or paid>fee then raise exception 'Invalid amounts'; end if;
   if ov is null then
      if ns not in (0,1) or paid<>0 or nv ? 'payments' or coalesce(nv->'deleted','false')='true' or (ns=1 and coalesce(nv->'walkIn','false')<>'true') or (ns=0 and coalesce(nv->'walkIn','false')='true') then raise exception 'New visit restricted'; end if;
      newv:=nv;
   else
      st:=(ov->>'s')::int; opaid:=(ov->>'paid')::bigint;
      protected_visit:=coalesce(item.data->'visits'->i->>'note','')<>'' or coalesce(item.data->'visits'->i->>'draft','')<>'' or exists(select 1 from jsonb_each_text(coalesce(item.data->'visits'->i->'reports','{}')) where value<>'');
      if ov->'p' is distinct from nv->'p' or coalesce(ov->'deleted','false') is distinct from coalesce(nv->'deleted','false') or coalesce(ov->'walkIn','false') is distinct from coalesce(nv->'walkIn','false') then raise exception 'Visit identity protected'; end if;
      if st=0 and ns=0 and not protected_visit and opaid=0 then
        if (nv-ARRAY['d','t','k','exams','fee','priced']) is distinct from (ov-ARRAY['d','t','k','exams','fee','priced']) then raise exception 'Planning fields only'; end if;
      elsif st=0 and ns=1 then
        if (nv-ARRAY['s','arrived']) is distinct from (ov-ARRAY['s','arrived']) then raise exception 'Arrival only'; end if;
      elsif st in (0,1) and ns=4 and opaid=0 and not protected_visit then
        if nv-'s' is distinct from ov-'s' then raise exception 'Cancellation only'; end if;
      elsif st=3 and ns=3 then
        if (nv-ARRAY['fee','paid','payments','priced']) is distinct from (ov-ARRAY['fee','paid','payments','priced']) or paid<opaid or nv->'priced' is distinct from 'true'::jsonb then raise exception 'Billing only'; end if;
        old_pay:=coalesce(ov->'payments','[]');new_pay:=coalesce(nv->'payments','[]');
        if jsonb_typeof(new_pay)<>'array' then raise exception 'Invalid payment ledger'; end if;
        if paid=opaid then if old_pay is distinct from new_pay then raise exception 'Ledger protected'; end if;
        else
         if jsonb_array_length(new_pay)<>jsonb_array_length(old_pay)+1 then raise exception 'One payment at a time'; end if;
         for j in 0..jsonb_array_length(old_pay)-1 loop if old_pay->j is distinct from new_pay->j then raise exception 'Ledger protected'; end if; end loop;
         payment:=new_pay->(jsonb_array_length(new_pay)-1);
         if payment is distinct from louest_cardio.pick_keys(payment,array['amount','date','method']) or payment->'amount' is distinct from to_jsonb(paid-opaid) or payment->>'date' is distinct from today_d or not coalesce(payment->>'method' in ('Espèces','Carte CIB / Edahabia','Virement','Chèque'),false) then raise exception 'Invalid payment'; end if;
        end if;
      else raise exception 'Doctor-only visit operation' using errcode='42501';
      end if;
      newv:=item.data->'visits'->i || (nv-ARRAY['note','draft']);
      -- Obsolete booking events must not be reused after a secretary reschedules or cancels.
      if st<>ns or ov->'d' is distinct from nv->'d' or ov->'t' is distinct from nv->'t' then newv:=newv-'event'; end if;
   end if;
   vis:=vis||jsonb_build_array(newv);
 end loop;
 -- Prevent duplicate scheduled slots/active visits, including concurrent staff sessions.
 if exists(select 1 from jsonb_array_elements(vis) v where not coalesce((v->>'deleted')::boolean,false) and not coalesce((v->>'walkIn')::boolean,false) and v->>'s'<>'4' group by v->>'d',v->>'t' having count(*)>1) then raise exception 'Créneau déjà réservé'; end if;
 if exists(select 1 from jsonb_array_elements(vis) v where not coalesce((v->>'deleted')::boolean,false) and v->>'s' in ('1','2') group by v->>'p',v->>'d' having count(*)>1) then raise exception 'Patient déjà présent'; end if;
 merged:=item.data||jsonb_build_object('patients',people,'profiles',profs,'visits',vis);
 -- Team mode is a synthetic demo only; never accept delivery jobs from staff.
 -- Preserve unrelated existing jobs. Remove only jobs whose date, status, consent,
 -- or recipient changed, so a payment cannot discard other scheduled reminders.
 if merged ? 'reminderJobs' and jsonb_typeof(merged->'reminderJobs')='array' then
   merged:=jsonb_set(merged,'{reminderJobs}',(
    select coalesce(jsonb_agg(j.job),'[]'::jsonb)
    from jsonb_array_elements(merged->'reminderJobs') j(job)
    cross join lateral (select case when j.job->>'i' ~ '^[0-9]{1,6}
 update louest_cardio.demo set data=merged,revision=revision+1 where owner_id=clinic returning * into item;
 return jsonb_build_object('revision',item.revision,'data',louest_cardio.secretary_view(item.data));
end $$;
revoke all on function louest_cardio.secretary_snapshot(bigint,jsonb) from public,anon,authenticated;
grant execute on function louest_cardio.secretary_snapshot(bigint,jsonb) to authenticated;
create or replace function public.cardio_secretary_snapshot(expected bigint default null,snapshot jsonb default null)
returns jsonb language sql security invoker set search_path='' as $$select louest_cardio.secretary_snapshot(expected,snapshot)$$;
revoke all on function public.cardio_secretary_snapshot(bigint,jsonb) from public,anon,authenticated;
grant execute on function public.cardio_secretary_snapshot(bigint,jsonb) to authenticated;
 then (j.job->>'i')::int end idx) pos
    cross join lateral (select item.data->'visits'->pos.idx prev, vis->pos.idx curr) v
    where pos.idx is not null and v.prev is not null and v.curr is not null
      and louest_cardio.pick_keys(v.prev,array['p','d','t','s','deleted','walkIn']) = louest_cardio.pick_keys(v.curr,array['p','d','t','s','deleted','walkIn'])
      and louest_cardio.pick_keys(item.data->'profiles'->(v.prev->>'p'),array['phone','wa','sms']) = louest_cardio.pick_keys(profs->(v.curr->>'p'),array['phone','wa','sms'])
   ));
 end if;
 update louest_cardio.demo set data=merged,revision=revision+1 where owner_id=clinic returning * into item;
 return jsonb_build_object('revision',item.revision,'data',louest_cardio.secretary_view(item.data));
end $$;
revoke all on function louest_cardio.secretary_snapshot(bigint,jsonb) from public,anon,authenticated;
grant execute on function louest_cardio.secretary_snapshot(bigint,jsonb) to authenticated;
create or replace function public.cardio_secretary_snapshot(expected bigint default null,snapshot jsonb default null)
returns jsonb language sql security invoker set search_path='' as $$select louest_cardio.secretary_snapshot(expected,snapshot)$$;
revoke all on function public.cardio_secretary_snapshot(bigint,jsonb) from public,anon,authenticated;
grant execute on function public.cardio_secretary_snapshot(bigint,jsonb) to authenticated;
