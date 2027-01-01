const assert=require('node:assert/strict');
const fs=require('node:fs'),http=require('node:http'),path=require('node:path');
const {chromium}=require('playwright');
const html=fs.readFileSync(path.join(__dirname,'..','index.html'),'utf8');
const server=http.createServer((req,res)=>{res.writeHead(200,{'content-type':'text/html; charset=utf-8'});res.end(html)});
let browser;
(async()=>{
 await new Promise(r=>server.listen(0,'127.0.0.1',r));
 const url='http://127.0.0.1:'+server.address().port;
 browser=await chromium.launch({headless:true,args:['--no-sandbox']});
 try{
 const ctx=await browser.newContext({viewport:{width:390,height:844}});
 let external=0;await ctx.route('https://**/*',r=>{external++;return r.abort()});
 const p=await ctx.newPage(),errors=[];p.on('pageerror',e=>errors.push(e.message));p.on('dialog',d=>d.accept());
 await p.goto(url);await p.getByRole('heading',{name:'Tableau de bord',exact:true}).waitFor();assert.equal(await p.evaluate(()=>db.patients.length),0);assert.equal(await p.evaluate(()=>db.visits.length),0);
 await p.getByRole('button',{name:/Nouveau patient.*Créer un dossier/}).click();
 const patient=p.locator('form[data-op="patient"]');
 await patient.locator('[name=alias]').fill('Patient QA fictif');
 await patient.locator('[name=phone]').fill('0500000000');
 assert.equal(await patient.locator('[name=wilaya] option').count(),70);await patient.locator('[name=wilaya]').selectOption('31');await patient.locator('[name=town]').fill('Oran');assert.equal(await patient.locator('[name=sms]').count(),0);
 await patient.locator('[name=wa]').check();
 await patient.getByRole('button',{name:'Enregistrer le patient'}).click();
 await p.getByText('Dossier patient enregistré.',{exact:true}).waitFor();assert.equal(await p.evaluate(()=>db.patients.length),1);assert.equal(await p.evaluate(()=>db.profiles[0].wilaya),'31');assert.equal(await p.evaluate(()=>db.profiles[0].town),'Oran');
 await p.locator('nav').getByRole('button',{name:'Rappels automatiques'}).click();
 await p.getByRole('button',{name:'Simuler un rappel WhatsApp (5 min avant)'}).click();
 await p.getByText('Simulation · aucun message envoyé',{exact:false}).waitFor();
 assert.equal(await p.evaluate(()=>db.visits.length),0);assert.equal(external,0);
 const f=p.locator('form[data-op=reminders]');assert.equal(await f.locator('[name=backup]').count(),0);assert.equal(await f.locator('[name=channel]').count(),0);assert.equal(await f.getByText('WhatsApp · Meta Cloud API',{exact:true}).count(),1);
 await f.locator('[name=enabled]').check();await f.getByRole('button',{name:'Test : 5 min'}).click();
 assert.equal(await f.locator('[name=first]').inputValue(),'5');assert.equal(await f.locator('[name=second]').inputValue(),'0');
 await f.getByRole('button',{name:'Enregistrer les rappels'}).click();await p.getByText('Préférences enregistrées · planification active').waitFor();assert.equal(await p.evaluate(()=>db.reminders.channel),'wa');assert.equal(await p.evaluate(()=>db.reminders.backup),false);assert.equal(await p.evaluate(()=>cfg({reminders:{channel:'sms',backup:true}}).channel),'wa');
 await p.getByRole('button',{name:'+ Créer un rendez-vous',exact:true}).click();
 let book=p.locator('form[data-op=book]');
 await book.locator('[name=p]').selectOption('0');await book.getByRole('button',{name:'Créneau dans 10 min'}).click();
 const d=await book.locator('[name=d]').inputValue(),t=await book.locator('[name=t]').inputValue();
 assert(d&&t);await book.getByRole('button',{name:'Réserver le rendez-vous'}).click();
 await p.getByText(/Rendez-vous enregistré ·/).waitFor();
 assert.equal(await p.evaluate(()=>db.visits.length),1);assert.equal(await p.evaluate(()=>db.visits[0].s),0);
 await p.locator('nav').getByRole('button',{name:'Rappels automatiques'}).click();
 const jobs=await p.evaluate(()=>reminderPlan(db).jobs);assert(jobs.some(x=>x.kind==='first'));assert(jobs.some(x=>x.kind==='booking'));
 const noConsent=await p.evaluate(()=>{const x=structuredClone(db);x.profiles[0].wa=false;return reminderPlan(x)});
 assert(noConsent.blocked.some(x=>x.reason==='Accord manquant'));
 await p.locator('#testVisit').selectOption('0');await p.getByRole('button',{name:'Simuler sans envoyer',exact:true}).click();
 await p.getByText(/Simulation sans envoi · P00001/).waitFor();
 assert.equal(external,0);
 await p.reload();await p.getByRole('heading',{name:'Rappels automatiques',exact:true}).waitFor();assert.equal(await p.evaluate(()=>db.visits.length),1);
 await p.locator('nav').getByRole('button',{name:'Rendez-vous',exact:true}).click();
 await p.locator('details.new > summary').click();book=p.locator('form[data-op=book]');
 await book.locator('[name=p]').selectOption('0');await book.locator('[name=d]').fill(d);await book.locator('[name=t]').fill(t);
 await book.getByRole('button',{name:'Réserver le rendez-vous'}).click();
 await p.getByText('Créneau déjà réservé. Choisissez une autre heure.',{exact:true}).waitFor();
 assert.equal(await p.evaluate(()=>db.visits.length),1);
 await p.locator('#visit0').getByRole('button',{name:'Arrivée',exact:true}).click();
 await p.locator('#visit0').getByRole('button',{name:'Commencer',exact:true}).click();
 await p.locator('#visit0').getByRole('button',{name:'Terminer',exact:true}).click();
 assert.equal(await p.evaluate(()=>db.visits[0].s),3);
 await p.locator('#visit0').getByRole('button',{name:'Caisse',exact:true}).click();
 const bill=p.locator('#visit0 form[data-op=bill]');await bill.locator('[name=fee]').fill('2000');await bill.locator('[name=amount]').fill('500');await bill.getByRole('button',{name:'Valider'}).click();
 await p.getByText(/Montant enregistré/).waitFor();assert.equal(await p.evaluate(()=>db.visits[0].paid),500);
 assert.equal(errors.length,0,errors.join('; '));
 for(const w of [320,390,768,1280]){
 await p.setViewportSize({width:w,height:850});await p.locator('nav').getByRole('button',{name:'Rappels automatiques'}).click();
 assert(await p.evaluate(()=>document.documentElement.scrollWidth<=innerWidth+2),'Horizontal overflow '+w);
 }
 console.log('PASS local guided patient, date/time booking, reminders, consent, duplicate, persistence, workflow, payments and responsive layouts; no external network.');
 // Existing local users with original fixtures are cleaned automatically; their own dossier and payment remain.
 await p.evaluate(()=>{
 const prior=structuredClone(db),d=today(),legacy={...prior,patients:['Démo A','Démo B','Démo C',...prior.patients],profiles:{3:prior.profiles[0]},visits:[visit(0,d,'09:00',0,3),visit(1,d,'10:30',1,1),visit(2,d,'11:00'),...prior.visits.map(v=>({...v,p:v.p+3}))]};delete legacy.archivedPatients;localStorage.setItem(localKey,JSON.stringify(legacy));
 });
 await p.reload();await p.locator('nav').getByRole('button',{name:'Patients',exact:true}).click();assert.equal(await p.locator('.patient').count(),1);assert.deepEqual(await p.evaluate(()=>db.archivedPatients),[0,1,2]);
 assert.equal(await p.evaluate(()=>db.visits[3].paid),500);
 await p.locator('nav').getByRole('button',{name:'Rendez-vous',exact:true}).click();
 const choices=await p.locator('form[data-op=book] [name=p] option').allTextContents();assert.equal(choices.length,1);assert(choices[0].includes('Patient QA fictif'));
 await p.reload();await p.locator('nav').getByRole('button',{name:'Patients',exact:true}).click();assert.equal(await p.locator('.patient').count(),1);
 assert.equal(await p.evaluate(()=>wilayas.length),69);assert.equal(await p.evaluate(()=>db.profiles[3].wilaya),'31');
 console.log('PASS 69 wilayas, WhatsApp-only UI, empty first launch and automatic removal of legacy synthetic dossiers; preserve existing patient and payments');
 await ctx.close();
 const cloud=await browser.newContext({viewport:{width:390,height:844}});
 await cloud.addInitScript(()=>sessionStorage.setItem('louest-cardio.demo.v1.access','mock-owner'));
 let sends=0,testState='ready';
 await cloud.route('https://jfyisxycvmzofbqxjjrg.supabase.co/**',async route=>{
  const path=new URL(route.request().url()).pathname;const b=route.request().postDataJSON();
  let result;
  if(path.endsWith('/cardio_demo'))result={data:null,revision:0};
  else if(path.endsWith('/cardio_reminder_log'))result=[];
  else if(path.endsWith('/cardio-meta-test')){if(b.action==='send'){sends++;testState='pending'}result={state:testState,suffix:'0000'};}
  else return route.abort();
  await route.fulfill({status:200,headers:{'content-type':'application/json','access-control-allow-origin':'*','access-control-allow-headers':'*'},body:JSON.stringify(result)});
 });
 const cp=await cloud.newPage();cp.on('dialog',d=>d.accept());await cp.goto(url);
 await cp.locator('nav').getByRole('button',{name:'Rappels automatiques'}).click();
 await cp.getByRole('button',{name:'Envoyer le message test'}).click();
 await cp.getByText(/Accepté par Meta · livraison non confirmée/).waitFor();
 assert.equal(sends,1);assert(await cp.locator('#metaSend').isDisabled());
 testState='delivered';await cp.getByRole('button',{name:'Vérifier la livraison'}).click();
 await cp.getByText(/Livré sur WhatsApp/).waitFor();assert.equal(sends,1);await cloud.close();
 console.log('PASS owner test UI with mocked Meta: one message, accepted versus delivered.');
 }finally{await browser.close()}
})().catch(e=>{console.error(e);process.exitCode=1}).finally(()=>server.close());