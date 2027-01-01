\set ON_ERROR_STOP on
set role authenticated;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);
select public.cardio_team_control('invite')->>'code' code \gset
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',false);
select public.cardio_team_control('accept',:'code');
do $$
declare doc jsonb; data jsonb; rv bigint; attempt jsonb;
begin
 if public.cardio_team_control('status')->>'role'<>'secretary' then raise exception 'role not assigned'; end if;
 if exists(select 1 from louest_cardio.demo where owner_id='10000000-0000-0000-0000-000000000001') then raise exception 'RLS leak'; end if;
 doc:=public.cardio_secretary_snapshot();data:=doc->'data';rv:=(doc->>'revision')::bigint;
 if data::text like '%secret-%' then raise exception 'medical data leaked'; end if;
 if data->'patients'->>0<>'Patient fictif' then raise exception 'administrative data unavailable'; end if;
 begin
  perform public.cardio_team_control('invite');
  raise exception 'secretary invited another employee';
 exception when insufficient_privilege then null; end;
 begin
  attempt:=jsonb_set(data,'{visits,0,note}','"forged note"');
  perform public.cardio_secretary_snapshot(rv,attempt);
  raise exception 'clinical note write accepted';
 exception when others then if sqlerrm='clinical note write accepted' then raise; end if; end;
 begin
  attempt:=jsonb_set(data,'{visits,0,s}','2');
  perform public.cardio_secretary_snapshot(rv,attempt);
  raise exception 'medical status accepted';
 exception when others then if sqlerrm='medical status accepted' then raise; end if; end;
 attempt:=jsonb_set(data,'{visits,0,paid}','500')||'{}'::jsonb;
 attempt:=jsonb_set(attempt,'{visits,0,priced}','true');
 attempt:=jsonb_set(attempt,'{visits,0,payments}',jsonb_build_array(jsonb_build_object('amount',500,'date',to_char(now() at time zone 'Africa/Algiers','YYYY-MM-DD'),'method','Espèces')));
 doc:=public.cardio_secretary_snapshot(rv,attempt);data:=doc->'data';rv:=(doc->>'revision')::bigint;
 if data->'visits'->0->>'paid'<>'500' then raise exception 'payment not saved'; end if;
 attempt:=jsonb_set(data,'{visits}',(data->'visits')||'[{"p":0,"d":"2027-01-02","t":"09:00","s":0,"k":0,"fee":0,"paid":0,"note":"","draft":""}]'::jsonb);
 doc:=public.cardio_secretary_snapshot(rv,attempt);data:=doc->'data';rv:=(doc->>'revision')::bigint;
 attempt:=jsonb_set(jsonb_set(data,'{visits,1,s}','1'),'{visits,1,arrived}','1798848000000');
 doc:=public.cardio_secretary_snapshot(rv,attempt);data:=doc->'data';rv:=(doc->>'revision')::bigint;
 if data->'visits'->1->>'s'<>'1' then raise exception 'arrival not saved'; end if;
 begin
  attempt:=jsonb_set(data,'{visits,1,s}','2');perform public.cardio_secretary_snapshot(rv,attempt);raise exception 'secretary started consultation';
 exception when insufficient_privilege then null; end;
 begin
  perform public.cardio_secretary_snapshot(rv-1,data);raise exception 'stale accepted';
 exception when serialization_failure then null; end;
end $$;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',false);
do $$begin
 begin perform public.cardio_secretary_snapshot();raise exception 'outsider read cabinet';exception when insufficient_privilege then null;end;
end$$;
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);
do $$declare data jsonb;begin
 select demo.data into data from louest_cardio.demo where owner_id=auth.uid();
 if data->'visits'->0->>'note'<>'secret-note' or data->'visits'->0->>'draft'<>'secret-draft' or data->'visits'->0->'reports'->>'1'<>'secret-report' or data->'profiles'->'0'->>'privateNotes'<>'secret-profile' then raise exception 'medical data modified'; end if;
 if data->'visits'->0->>'paid'<>'500' or data->'visits'->1->>'s'<>'1' then raise exception 'doctor cannot see changes';end if;
 if data->'reminderJobs'->0->>'key' is distinct from 'synthetic-preservation' then raise exception 'Unrelated reminder removed';end if;
end$$;
select public.cardio_team_control('revoke');
select set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',false);
do $$begin
 begin perform public.cardio_secretary_snapshot();raise exception 'revoked account retained access';exception when insufficient_privilege then null;end;
end$$;
reset role;
set role anon;
do $$begin
 begin perform public.cardio_secretary_snapshot();raise exception 'anon could read';exception when insufficient_privilege then null;end;
end$$;
reset role;
select 'PASS: true role isolation, patient administration, payments, revocation, protected medical fields and version conflict' result;
