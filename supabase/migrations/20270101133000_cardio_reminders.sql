create extension if not exists pg_cron;
create extension if not exists pg_net;
create table louest_cardio.delivery(
 owner_id uuid references auth.users on delete cascade, job_key text, channel text, kind text, visit_code text,
 state text, sid text, created_at timestamptz default now(), updated_at timestamptz default now(),
 primary key(owner_id,job_key,channel));
create table louest_cardio.dispatch_config(
 singleton boolean primary key check(singleton),worker_token text not null,live_owner uuid references auth.users on delete set null);
insert into louest_cardio.dispatch_config values(true,gen_random_uuid()::text||gen_random_uuid()::text,null);
alter table louest_cardio.delivery enable row level security;
alter table louest_cardio.dispatch_config enable row level security;
revoke all on louest_cardio.delivery,louest_cardio.dispatch_config from public,anon,authenticated;
create function public.cardio_reminder_log() returns jsonb language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(q),'[]') from (select job_key,channel,kind,visit_code,state,updated_at
 from louest_cardio.delivery where owner_id=auth.uid() order by updated_at desc limit 200) q
$$;
revoke all on function public.cardio_reminder_log() from public,anon;
grant execute on function public.cardio_reminder_log() to authenticated;
create view louest_cardio.due as
select d.owner_id,j->>'key' job_key,j->>'kind' kind,c->>'channel' channel,v->>'d' dt,v->>'t' tm,
 'P'||lpad(((v->>'p')::bigint+1)::text,5,'0') visit_code,c,p
from louest_cardio.demo d
cross join lateral jsonb_array_elements(case when jsonb_typeof(data->'reminderJobs')='array' then data->'reminderJobs' else '[]' end) j
cross join lateral (select data->'reminders' c,data->'visits'->(case when j->>'i' ~ '^[0-9]{1,7}$' then (j->>'i')::int end) v) a
cross join lateral (select data->'profiles'->(v->>'p') p) b
where c->'enabled'='true' and c->>'channel' in ('wa','sms') and p->(c->>'channel')='true'
and coalesce(v->>'deleted','false')='false' and coalesce(v->>'walkIn','false')='false'
and (case when j->>'kind'='cancel' then v->>'s'='4' else v->>'s'='0' end)
and j->>'kind' in ('first','second','booking','move','cancel')
and v->>'p' ~ '^[0-9]{1,7}$' and j->>'key'=concat_ws('_',j->>'i',coalesce(v->>'rid','0'),v->>'d',v->>'t',j->>'kind')
and (case when j->>'at' ~ '^[0-9]{12,14}$' then (j->>'at')::bigint end)<=extract(epoch from now())*1000
and (case when j->>'until' ~ '^[0-9]{12,14}$' then (j->>'until')::bigint end)>extract(epoch from now())*1000;
revoke all on louest_cardio.due from public,anon,authenticated;
create function louest_cardio.tick() returns void language plpgsql security definer set search_path='' as $$
declare cfg louest_cardio.dispatch_config;
begin
 select * into cfg from louest_cardio.dispatch_config;
 insert into louest_cardio.delivery(owner_id,job_key,channel,kind,visit_code,state)
 select owner_id,job_key,channel,kind,visit_code,case when owner_id=cfg.live_owner then 'queued' else 'simulated' end from louest_cardio.due on conflict do nothing;
 update louest_cardio.delivery set state='unknown',updated_at=now() where state='processing' and updated_at<now()-interval '5 minutes';
 update louest_cardio.delivery l set state='expired',updated_at=now() where state='queued' and not exists(select 1 from louest_cardio.due q where q.owner_id=l.owner_id and q.job_key=l.job_key and (q.channel=l.channel or (l.channel='sms' and q.channel='wa' and q.c->'backup'='true' and q.p->'sms'='true')));
 if cfg.live_owner is not null and exists(select 1 from louest_cardio.delivery where owner_id=cfg.live_owner and (state='queued' or (state in ('pending','sent') and created_at>now()-interval '24 hours'))) then
 perform net.http_post(url:='https://jfyisxycvmzofbqxjjrg.supabase.co/functions/v1/cardio-dispatch',body:='{}'::jsonb,headers:=jsonb_build_object('Content-Type','application/json','x-cardio-worker',cfg.worker_token),timeout_milliseconds:=25000);
 end if;
end $$;
revoke all on function louest_cardio.tick() from public,anon,authenticated;
create function public.cardio_worker(secret text, result jsonb default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare who uuid; item record; batch jsonb='[]';
begin
 select live_owner into who from louest_cardio.dispatch_config where worker_token=secret;
 if who is null then raise exception 'disabled';end if;
 if result is not null then
 update louest_cardio.delivery set state=result->>'state',sid=coalesce(result->>'sid',sid),updated_at=now()
 where owner_id=who and job_key=result->>'key' and channel=result->>'channel' and state in ('processing','pending','sent');
 if found and result->>'state'='failed' and result->>'channel'='wa' then
 insert into louest_cardio.delivery(owner_id,job_key,channel,kind,visit_code,state)
 select owner_id,job_key,'sms',kind,visit_code,'queued' from louest_cardio.due
 where owner_id=who and job_key=result->>'key' and channel='wa' and c->'backup'='true' and p->'sms'='true' on conflict do nothing;
 end if;
 return '[]';
 end if;
 for item in select l.*,q.dt,q.tm,q.p,q.c from louest_cardio.delivery l left join louest_cardio.due q on q.owner_id=l.owner_id and q.job_key=l.job_key and (q.channel=l.channel or (l.channel='sms' and q.channel='wa' and q.c->'backup'='true' and q.p->'sms'='true'))
 where l.owner_id=who and ((l.state='queued' and q.job_key is not null) or (l.state in ('pending','sent') and created_at>now()-interval '24 hours'))
 order by (state='queued') desc,updated_at limit 6 for update of l skip locked loop
 update louest_cardio.delivery set state=case when item.state='queued' then 'processing' else state end,updated_at=now() where owner_id=who and job_key=item.job_key and channel=item.channel;
 batch=batch||jsonb_build_array(jsonb_build_object('key',item.job_key,'channel',item.channel,'kind',item.kind,'sid',item.sid,'d',item.dt,'t',item.tm,'phone',item.p->>'phone','config',item.c,'backup',item.channel='wa' and item.c->'backup'='true' and item.p->'sms'='true'));
 end loop;
 return batch;
end $$;
revoke all on function public.cardio_worker(text,jsonb) from public,anon,authenticated;
grant execute on function public.cardio_worker(text,jsonb) to service_role;
select cron.schedule('louest-cardio-reminders','* * * * *','select louest_cardio.tick()');
