const env=name=>Deno.env.get(name)||'';
const json={'Content-Type':'application/json'};
const date=d=>d.split('-').reverse().join('/');
function dzMobile(value){
 const raw=String(value||'').replace(/[\s().-]/g,'').replace(/^(?:\+213|00213|0)/,'');
 return /^[567]\d{8}$/.test(raw)?'+213'+raw:'';
}
function messageText(c,kind,d,t){
 const ar=c.language==='ar',body=kind==='booking'?(ar?'تأكيد موعدكم يوم {date} على الساعة {heure}.':'Rendez-vous confirmé le {date} à {heure}.'):kind==='cancel'?(ar?'تم إلغاء موعدكم يوم {date} على الساعة {heure}.':'Votre rendez-vous du {date} à {heure} est annulé.'):kind==='move'?(ar?'تم تغيير موعدكم إلى يوم {date} على الساعة {heure}.':'Nouveau rendez-vous le {date} à {heure}.'):c[c.language];
 return body.replaceAll('{date}',date(d)).replaceAll('{heure}',t);
}
async function dispatch(job){
 const account=env('CARDIO_TWILIO_SID'),key=env('CARDIO_TWILIO_TOKEN');
 const opts={headers:{Authorization:'Basic '+btoa(account+':'+key)},signal:AbortSignal.timeout(5500)};
 let url='https://api.twilio.com/2010-04-01/Accounts/'+account+'/Messages';
 if(!/^AC[a-f0-9]{32}$/i.test(account)||!key)return {state:'blocked'};
 if(job.sid){
 if(!/^(SM|MM)[a-f0-9]{32}$/i.test(job.sid))return {state:'unknown'};
 url+='/'+job.sid;
 }else{
 const to=dzMobile(job.phone),wa=job.channel==='wa';
 const sender=env(wa?'CARDIO_WHATSAPP_FROM':'CARDIO_SMS_FROM');
 if(!to||!sender||!job.d||!job.t||!job.config||Date.parse(job.d+'T'+job.t+':00+01:00')<=Date.now())return {state:'blocked'};
 const fields=new URLSearchParams({To:(wa?'whatsapp:':'')+to,From:sender});
 if(wa){
 const kind=['first','second'].includes(job.kind)?'reminder':job.kind;
 const template=env('CARDIO_'+kind.toUpperCase()+'_'+job.config.language.toUpperCase());
 if(!/^HX[a-f0-9]{32}$/i.test(template))return {state:'blocked'};
 fields.set('ContentSid',template);fields.set('ContentVariables',JSON.stringify({'1':date(job.d),'2':job.t}));
 }else{
 const body=messageText(job.config,job.kind,job.d,job.t);
 if(!body||body.length>320)return {state:'blocked'};
 fields.set('Body',body);
 }
 opts.method='POST';opts.body=fields;
 }
 const res=await fetch(url+'.json',opts);
 if(!res.ok){
 if(job.sid||res.status>=500||res.status===408||res.status===429)throw Error('unconfirmed');
 return {state:res.status===400?'failed':'blocked'};
 }
 const msg=await res.json();
 if(!msg.sid)return {state:'unknown'};
 const state=({read:'delivered',delivered:'delivered',failed:'failed',undelivered:'failed',canceled:'failed',sent:'sent'})[msg.status]||'pending';
 return {state,sid:msg.sid};
}
Deno.serve(async req=>{
 const secret=req.headers.get('x-cardio-worker');
 if(req.method!=='POST'||!secret||secret.length!==72)return new Response(null,{status:403});
 const service=env('SUPABASE_SERVICE_ROLE_KEY');
 async function rpc(result){
 const r=await fetch(env('SUPABASE_URL')+'/rest/v1/rpc/cardio_worker',{method:'POST',headers:{...json,apikey:service,Authorization:'Bearer '+service},body:JSON.stringify({secret,result})});
 if(!r.ok)throw Error('denied');
 return r.json();
 }
 try{
 const jobs=await rpc(null);
 await Promise.all(jobs.map(async job=>{
 let status;
 try{status=await dispatch(job)}catch{if(job.sid)return;status={state:'unknown'}}
 await rpc({key:job.key,channel:job.channel,...status});
 }));
 return new Response(null,{status:204});
 }catch{return new Response(null,{status:403})}
});
