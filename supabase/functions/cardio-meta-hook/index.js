const env=name=>Deno.env.get(name)||'';
const respond=(code,body=null)=>new Response(body,{status:code});
async function handle(req){
 const verify=env('CARDIO_META_VERIFY_TOKEN'),app=env('CARDIO_META_APP_SECRET'),phone=env('CARDIO_META_PHONE_ID');
 if(!verify||!app||!phone)return respond(503);
 if(req.method==='GET'){
 const q=new URL(req.url).searchParams;
 return q.get('hub.mode')==='subscribe'&&q.get('hub.verify_token')===verify&&q.get('hub.challenge')?respond(200,q.get('hub.challenge')):respond(403);
 }
 if(req.method!=='POST')return respond(405);
 const sig=req.headers.get('x-hub-signature-256')||'';
 if(!/^sha256=[a-f0-9]{64}$/i.test(sig))return respond(403);
 const bytes=await req.arrayBuffer();
 const key=await crypto.subtle.importKey('raw',new TextEncoder().encode(app),{name:'HMAC',hash:'SHA-256'},false,['verify']);
 if(!await crypto.subtle.verify('HMAC',key,Uint8Array.from(sig.slice(7).match(/../g),s=>parseInt(s,16)),bytes))return respond(403);
 const data=JSON.parse(new TextDecoder().decode(bytes));
 if(data.object!=='whatsapp_business_account')return respond(400);
 const service=env('SUPABASE_SERVICE_ROLE_KEY');
 for(const entry of data.entry||[])for(const change of entry.changes||[]){
 const v=change.value;
 if(change.field!=='messages'||v?.metadata?.phone_number_id!==phone)continue;
 for(const s of v.statuses||[]){
 if(!s.id?.startsWith('wamid.')||!['read','sent','delivered','failed'].includes(s.status))continue;
 const result=await fetch(env('SUPABASE_URL')+'/rest/v1/rpc/cardio_meta_status',{method:'POST',
 headers:{'Content-Type':'application/json',apikey:service,Authorization:'Bearer '+service},
 body:JSON.stringify({message_id:s.id,delivery_state:s.status==='read'?'delivered':s.status})});
 if(!result.ok)return respond(503);
 if(!(await result.json())&&Number(s.timestamp)*1000>Date.now()-60000)return respond(503);
 }
 }
 return respond(200,'ok');
}
Deno.serve(req=>handle(req).catch(()=>respond(500)));
