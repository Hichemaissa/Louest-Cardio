create or replace function louest_cardio.tick() returns void language plpgsql security definer set search_path='' as $$
declare cfg louest_cardio.dispatch_config;
begin
 select * into cfg from louest_cardio.dispatch_config;
 insert into louest_cardio.delivery(owner_id,job_key,channel,kind,visit_code,state)
 select owner_id,job_key,channel,kind,visit_code,case when owner_id=cfg.live_owner then 'queued' else 'simulated' end from louest_cardio.due on conflict do nothing;
 update louest_cardio.delivery set state='unknown',updated_at=now() where state='processing' and updated_at<now()-interval '5 minutes';
 update louest_cardio.delivery l set state='expired',updated_at=now() where state='queued' and not exists(select 1 from louest_cardio.due q where q.owner_id=l.owner_id and q.job_key=l.job_key and (q.channel=l.channel or (l.channel='sms' and q.channel='wa' and q.c->'backup'='true' and q.p->'sms'='true')));
 if cfg.live_owner is not null and exists(select 1 from louest_cardio.delivery where owner_id=cfg.live_owner and (state='queued' or (channel='sms' and state in ('pending','sent') and created_at>now()-interval '24 hours'))) then
 perform net.http_post(url:='https://jfyisxycvmzofbqxjjrg.supabase.co/functions/v1/cardio-dispatch',body:='{}'::jsonb,headers:=jsonb_build_object('Content-Type','application/json','x-cardio-worker',cfg.worker_token),timeout_milliseconds:=25000);
 end if;
end $$;
revoke all on function louest_cardio.tick() from public,anon,authenticated;
create or replace function public.cardio_worker(secret text, result jsonb default null) returns jsonb language plpgsql security definer set search_path='' as $$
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
 where l.owner_id=who and ((l.state='queued' and q.job_key is not null) or (l.channel='sms' and l.state in ('pending','sent') and created_at>now()-interval '24 hours'))
 order by (state='queued') desc,updated_at limit 6 for update of l skip locked loop
 update louest_cardio.delivery set state=case when item.state='queued' then 'processing' else state end,updated_at=now() where owner_id=who and job_key=item.job_key and channel=item.channel;
 batch=batch||jsonb_build_array(jsonb_build_object('key',item.job_key,'channel',item.channel,'kind',item.kind,'sid',item.sid,'d',item.dt,'t',item.tm,'phone',item.p->>'phone','config',item.c,'backup',item.channel='wa' and item.c->'backup'='true' and item.p->'sms'='true'));
 end loop;
 return batch;
end $$;
revoke all on function public.cardio_worker(text,jsonb) from public,anon,authenticated;
grant execute on function public.cardio_worker(text,jsonb) to service_role;

create unique index cardio_wa_sid on louest_cardio.delivery(sid) where channel='wa' and sid is not null;
create function public.cardio_meta_status(message_id text, delivery_state text) returns boolean
language plpgsql security definer set search_path='' as $$
declare rec louest_cardio.delivery;
begin
 if delivery_state not in ('sent','delivered','failed') or delivery_state is null or message_id not like 'wamid.%' then return false;end if;
 select * into rec from louest_cardio.delivery where channel='wa' and sid=message_id for update;
 if not found then return false;end if;
 if rec.state not in ('pending','sent') or rec.state=delivery_state then return true;end if;
 update louest_cardio.delivery set state=delivery_state,updated_at=now() where channel='wa' and sid=message_id;
 if delivery_state='failed' then
 insert into louest_cardio.delivery(owner_id,job_key,channel,kind,visit_code,state)
 select owner_id,job_key,'sms',kind,visit_code,'queued' from louest_cardio.due
 where owner_id=rec.owner_id and job_key=rec.job_key and channel='wa' and c->'backup'='true' and p->'sms'='true'
 and owner_id=(select live_owner from louest_cardio.dispatch_config)
 on conflict do nothing;
 end if;
 return true;
end $$;
revoke all on function public.cardio_meta_status(text,text) from public,anon,authenticated;
grant execute on function public.cardio_meta_status(text,text) to service_role;