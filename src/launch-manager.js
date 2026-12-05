import {read,enterprise,operation,saveTariff,workspace,launchDesk} from './api.js';
const esc=v=>String(v??'').replace(/[&<>"']/g,x=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[x]));
export const durations=[30,60,90,120,180];
export function validTariff(minutes,rupees){
 const price=Math.round(Number(rupees)*100);
 return durations.includes(Number(minutes))&&Number.isFinite(Number(rupees))&&price>=1&&price<=1000000&&Math.abs(Number(rupees)*100-price)<1e-6?price:null;
}
export function launchReadiness({zone,services,prices,pay,workers,slots,now=Date.now()}){
 const active=services.filter(s=>s.active);
 const eligible=new Map(workers.filter(w=>w.status==='approved'&&w.kyc_verified&&w.training_verified&&w.training_passed_at).map(w=>[w.user_id,w]));
 const available=new Set(slots.filter(s=>s.zone_id===zone.id&&Date.parse(s.available_until)>now&&Date.parse(s.available_from)<now+7*86400000&&Date.parse(s.available_until)-Math.max(now,Date.parse(s.available_from))>=30*60000).map(s=>s.worker_id));
 const rows=active.map(s=>{
  const rates=prices.filter(p=>p.zone_id===zone.id&&p.service_slug===s.slug&&p.enabled&&p.price_paise>0);
  const compensation=pay.some(p=>p.zone_id===zone.id&&p.service_slug===s.slug&&p.enabled&&p.share_bps>0);
  const verified=[...available].filter(id=>eligible.get(id)?.verified_skills?.includes(s.slug)).length;
  const readyRates=rates.filter(r=>slots.some(slot=>slot.zone_id===zone.id&&eligible.get(slot.worker_id)?.verified_skills?.includes(s.slug)&&Date.parse(slot.available_from)<now+7*86400000&&Date.parse(slot.available_until)-Math.max(now,Date.parse(slot.available_from))>=r.minutes*60000));
  return {slug:s.slug,name:s.name,rates:rates.length,compensation,verified,ready:rates.length>0&&compensation&&readyRates.length===rates.length};
 });
 const published=rows.filter(r=>r.rates>0);
 return {rows,published:published.length,ready:published.length>0&&published.every(r=>r.ready)};
}
export async function runBatch(items,write,onProgress=()=>{}){
 const results=[];
 for(let i=0;i<items.length;i++){
  try{await write(items[i]);results.push({item:items[i],ok:true});}
  catch(error){results.push({item:items[i],ok:false,uncertain:!!error?.uncertain});if(error?.status===401||error?.status===403){for(const item of items.slice(i+1))results.push({item,ok:false,skipped:true});onProgress(results.length,items.length);break;}}
  onProgress(results.length,items.length);
 }
 return results;
}
async function allRows(table,query){
 const rows=[];
 for(let offset=0;offset<50000;offset+=500){
  const page=await read(table,query+'&limit=500&offset='+offset);
  if(!Array.isArray(page))throw Error('Unexpected database response');
  rows.push(...page);if(page.length<500)return rows;
 }
 throw Error('Data limit exceeded; narrow the selection.');
}
const options=(rows)=>rows.map(([v,n])=>'<option value="'+esc(v)+'">'+esc(n)+'</option>').join('');
const checkbox=(z)=>'<label class="check"><input type="checkbox" name="launch-zone" value="'+esc(z.id)+'"> '+esc(z.pincode)+' · '+(z.enabled?'Online':'Disabled')+'</label>';
export async function mountLaunchManager(host){
 let busy=false,zones=[],services=[],city='',report=[],instance=null;
 const connected=()=>host.isConnected&&instance!==null&&host.querySelector('#launch-city')===instance;
 const status=msg=>{const el=host.querySelector('#launch-status');if(el)el.textContent=msg;};
 host.innerHTML='<div class="ops-info"><h3>City Launch Manager</h3><p>Manage service areas, draft/published tariffs, compensation and readiness together. Coverage activation is explicit; no automatic price or location changes.</p></div><p role="status" data-launch-loading>Loading configuration…</p>';
 try{
  [zones,services]=await Promise.all([allRows('zones','select=id,city,pincode,enabled&order=city,pincode'),enterprise('services')]);
 }catch{if(host.isConnected)host.textContent='Could not load city configuration. Refresh and retry.';return;}
 if(!host.isConnected||!host.querySelector('[data-launch-loading]'))return;
 const cities=[...new Set(zones.map(z=>z.city))];
 host.innerHTML='<div class="ops-info"><h3>City Launch Manager</h3><p>Select up to 50 PIN codes per operation. Changes use existing Super Admin permissions; individual failures are reported, not silently retried.</p></div><div class="ops-kpis"><article class="ops-metric"><span>Configured cities</span><strong>'+cities.length+'</strong></article><article class="ops-metric"><span>Configured PIN codes</span><strong>'+zones.length+'</strong></article><article class="ops-metric"><span>Enabled PIN codes</span><strong id="launch-enabled">'+zones.filter(z=>z.enabled).length+'</strong></article></div><label>City<select id="launch-city"><option value="">Select city</option>'+options(cities.map(c=>[c,c]))+'</select></label><label>Find PIN<input id="launch-search" type="search" inputmode="numeric" placeholder="Filter by PIN"></label><div class="actions"><button class="chip" id="launch-select" type="button">Select visible (max 50)</button><button class="chip" id="launch-clear" type="button">Clear selection</button></div><div id="launch-zones" class="task-grid"></div><p id="launch-count" class="fine">0 selected</p><h3>Bulk price or compensation</h3><form id="launch-pricing" class="ops-form"><label>Active service<select name="service">'+options(services.filter(s=>s.active).map(s=>[s.slug,s.name]))+'</select></label><label>Action<select name="kind"><option value="draft">Save draft tariff</option><option value="publish">Publish verified tariff</option><option value="unpublish">Disable existing tariff</option><option value="pay">Set verified compensation</option><option value="pay-disable">Disable existing compensation</option></select></label><label>Duration<select name="minutes">'+options(durations.map(n=>[n,n+' min']))+'</select></label><label>Rate in ₹ / compensation %<input name="amount" type="number" min="0.01" max="10000" step=".01" required></label><div class="actions"><button type="button" id="launch-price-preview" class="chip">Inspect existing rates</button><button class="btn">Review and apply</button></div></form><div id="launch-price-report"></div><h3>Prepare worker base before launch</h3><p>Recruit and approve real professionals first. Choose their registered city and base PIN, even if coverage is disabled. Plan shifts under Workforce lifecycle.</p><form id="launch-base" class="ops-form"><label>Approved professional<select name="worker_id" required><option value="">Select city first</option></select></label><label>Base PIN<select name="zone_id" required><option value="">Select city first</option></select></label><button class="btn">Save prelaunch worker base</button></form><h3>Launch readiness</h3><p class="fine">Checks active services, published duration prices, compensation and approved trained workers with matching skills and upcoming slots. Server-side launch gate verifies worker base, shifts, pricing and compensation. Readiness does not guarantee immediate availability.</p><div class="actions"><button class="chip" id="launch-check" type="button">Check readiness</button><button class="btn" id="launch-open" type="button">Enable ready PINs</button><button class="chip" id="launch-close" type="button">Disable selected PINs</button></div><p id="launch-status" role="status" aria-live="polite"></p><div id="launch-report"></div>';
 const q=s=>host.querySelector(s);
 instance=q('#launch-city');
 const picked=new Set();
 const selection=()=>zones.filter(z=>picked.has(z.id));
 const count=()=>q('#launch-count').textContent=picked.size+' selected (maximum 50)';
 const visible=()=>zones.filter(z=>z.city===city&&z.pincode.includes(q('#launch-search').value.trim()));
 function draw(){q('#launch-zones').innerHTML=visible().map(checkbox).join('')||'<p class="fine">Choose a city to view its configured PIN codes.</p>';q('#launch-zones').querySelectorAll('input').forEach(x=>x.checked=picked.has(x.value));count();}
 async function loadBase(){const chosen=city,form=q('#launch-base');form.elements.zone_id.innerHTML=options(zones.filter(z=>z.city===chosen).map(z=>[z.id,z.pincode+(z.enabled?' · Online':' · Prelaunch')]));form.elements.worker_id.innerHTML='<option value="">Loading professionals…</option>';try{const workers=chosen?await allRows('worker_applications','select=user_id,full_name,city&status=eq.approved&city=eq.'+encodeURIComponent(chosen)+'&order=full_name,user_id'):[];if(!connected()||city!==chosen)return;form.elements.worker_id.innerHTML='<option value="">'+(workers.length?'Choose professional':'No approved professionals yet')+'</option>'+options(workers.map(w=>[w.user_id,w.full_name]));}catch{form.elements.worker_id.innerHTML='<option value="">Could not load professionals</option>';}}
 q('#launch-city').onchange=()=>{city=q('#launch-city').value;picked.clear();draw();void loadBase();};
 q('#launch-base').onsubmit=async ev=>{ev.preventDefault();const b=ev.target.querySelector('button');b.disabled=true;try{await launchDesk('prelaunch_base',Object.fromEntries(new FormData(ev.target)));status('Worker base saved. Plan a matching shift before enabling coverage.');}catch(err){status(err.message);}finally{b.disabled=false;}};
 q('#launch-search').oninput=draw;
 q('#launch-select').onclick=()=>{for(const z of visible()){if(picked.size===50)break;picked.add(z.id);}draw();};
 q('#launch-clear').onclick=()=>{picked.clear();draw();};
 q('#launch-zones').onchange=ev=>{const x=ev.target;if(x.name!=='launch-zone')return;if(x.checked&&picked.size>=50){x.checked=false;status('Select no more than 50 PIN codes.');return;}if(x.checked)picked.add(x.value);else picked.delete(x.value);count();};
 async function inspect(selected){
  const ids=selected.map(z=>z.id).join(',');
  const [prices,pay,workers,slots]=await Promise.all([
   allRows('service_prices','select=zone_id,service_slug,minutes,price_paise,enabled&zone_id=in.('+ids+')&order=zone_id,service_slug,minutes'),
   allRows('professional_pay_rules','select=zone_id,service_slug,share_bps,enabled&zone_id=in.('+ids+')&order=zone_id,service_slug'),
   allRows('worker_applications','select=user_id,status,kyc_verified,training_verified,training_passed_at,verified_skills&status=eq.approved&order=user_id'),
   allRows('professional_slots','select=id,zone_id,worker_id,available_from,available_until&zone_id=in.('+ids+')&available_until=gt.'+encodeURIComponent(new Date().toISOString())+'&order=id')
  ]);
  services=await enterprise('services');
  return selected.map(zone=>({zone,...launchReadiness({zone,services,prices,pay,workers,slots})}));
 }
 function showReport(rows){
  q('#launch-report').innerHTML=rows.map(r=>'<details class="record"><summary><strong>'+esc(r.zone.city)+' · '+esc(r.zone.pincode)+'</strong> — '+(r.ready?'Readiness checks passed':'Not ready')+' · '+r.published+' priced services</summary><div class="ops-table"><table><thead><tr><th>Service</th><th>Published rates</th><th>Pay rule</th><th>Workers with slots</th><th>Ready</th></tr></thead><tbody>'+r.rows.map(s=>'<tr><td>'+esc(s.name)+'</td><td>'+s.rates+'</td><td>'+(s.compensation?'Yes':'No')+'</td><td>'+s.verified+'</td><td>'+(s.ready?'Yes':'No')+'</td></tr>').join('')+'</tbody></table></div></details>').join('');
 }
 async function exclusive(fn){
  if(busy||!connected())return;const selected=selection();if(!selected.length){status('Select at least one PIN code.');return;}
  busy=true;const controls=[...host.querySelectorAll('button,input,select')];controls.forEach(x=>x.disabled=true);
  try{await fn(selected);}catch{if(connected())status('Unable to complete this operation. Refresh the configuration before trying again.');}
  finally{busy=false;controls.forEach(x=>x.disabled=false);if(connected())syncPricingFields();}
 }
 function progress(n,total){if(connected())status('Processed '+n+' of '+total+' PIN codes…');}
 function outcome(rows){if(!connected())return;const failed=rows.filter(r=>!r.ok);status((rows.length-failed.length)+' confirmed; '+failed.length+' not confirmed. '+(failed.length?'Review PINs: '+failed.map(r=>r.item.pincode+(r.uncertain?' (unknown result)':r.skipped?' (not attempted)':'')).join(', ')+'. Refresh before retrying.':'Changes saved.')); }
 async function existingRates(selected,slug){
  const ids=selected.map(z=>z.id).join(',');
  return Promise.all([
   allRows('service_prices','select=zone_id,service_slug,minutes,price_paise,enabled&zone_id=in.('+ids+')&service_slug=eq.'+encodeURIComponent(slug)+'&order=zone_id,minutes'),
   allRows('professional_pay_rules','select=zone_id,service_slug,share_bps,enabled&zone_id=in.('+ids+')&service_slug=eq.'+encodeURIComponent(slug)+'&order=zone_id')
  ]);
 }
 function showRates(selected,prices,pay){
  const money=n=>'₹'+(Number(n)/100).toFixed(2);
  q('#launch-price-report').innerHTML='<div class="ops-table"><table><thead><tr><th>PIN</th><th>Current tariffs</th><th>Worker share</th></tr></thead><tbody>'+selected.map(z=>'<tr><td>'+esc(z.pincode)+'</td><td>'+ (prices.filter(p=>p.zone_id===z.id).map(p=>esc(p.minutes)+' min: '+money(p.price_paise)+' ('+(p.enabled?'Published':'Draft / disabled')+')').join('<br>')||'Not configured')+'</td><td>'+(pay.filter(p=>p.zone_id===z.id).map(p=>esc(p.share_bps/100)+'% ('+(p.enabled?'Enabled':'Disabled')+')').join('<br>')||'Not configured')+'</td></tr>').join('')+'</tbody></table></div>';
 }
 const pricing=q('#launch-pricing');
 function syncPricingFields(){const kind=pricing.elements.kind.value;const disable=['unpublish','pay-disable'].includes(kind);pricing.elements.amount.required=!disable;pricing.elements.amount.disabled=disable;pricing.elements.minutes.disabled=kind==='pay'||kind==='pay-disable';pricing.elements.amount.max=kind==='pay'?'100':'10000';}
 pricing.elements.kind.onchange=syncPricingFields;syncPricingFields();
 q('#launch-price-preview').onclick=()=>void exclusive(async selected=>{const slug=pricing.elements.service.value;if(!slug){status('Select an active service.');return;}const [prices,pay]=await existingRates(selected,slug);if(connected()){showRates(selected,prices,pay);status('Current configuration loaded. No changes made.');}});
 q('#launch-pricing').onsubmit=ev=>{ev.preventDefault();const f=new FormData(ev.target),kind=f.get('kind'),slug=f.get('service'),minutes=Number(f.get('minutes')),amount=Number(f.get('amount')),price=validTariff(minutes,amount),disable=['unpublish','pay-disable'].includes(kind);
  if(!services.some(s=>s.slug===slug&&s.active)||(!disable&&(kind==='pay'?!(amount>0&&amount<=100):price===null))||(kind==='unpublish'&&!durations.includes(minutes))){status('Enter a valid service, duration and amount. Compensation must be 0.01–100%.');return;}
  void exclusive(async selected=>{if(!confirm('Apply '+kind+' for '+slug+' to '+selected.length+' PIN codes? Existing settings for this service may change. Publishing a fixed service replaces its previous published duration.'))return;
   const [existing,pay]=await existingRates(selected,slug);
   if(kind==='draft'&&existing.some(p=>p.minutes===minutes&&p.enabled)){status('Draft operation blocked: at least one selected tariff is already published. Use explicit publish or edit the individual rate instead.');return;}
   if(disable&&selected.some(z=>kind==='unpublish'?!existing.some(p=>p.zone_id===z.id&&p.minutes===minutes):!pay.some(p=>p.zone_id===z.id))){status('No changes made: at least one selected PIN lacks the chosen tariff or compensation rule.');showRates(selected,existing,pay);return;}
   const rows=await runBatch(selected,z=>{
    if(kind==='pay'||kind==='pay-disable')return workspace('set_pay_rule',{zone_id:z.id,service_slug:slug,share_bps:kind==='pay'?Math.round(amount*100):pay.find(p=>p.zone_id===z.id).share_bps,enabled:kind==='pay'});
    return saveTariff({zone_id:z.id,service_slug:slug,minutes,price_paise:kind==='unpublish'?existing.find(p=>p.zone_id===z.id&&p.minutes===minutes).price_paise:price,enabled:kind==='publish'});
   },progress);
   if(connected()){try{const [updatedPrices,updatedPay]=await existingRates(selected,slug);showRates(selected,updatedPrices,updatedPay);}catch{/* Outcome remains visible if refresh fails. */}}
   outcome(rows);
  });
 };
 q('#launch-check').onclick=()=>void exclusive(async selected=>{report=await inspect(selected);if(!connected())return;showReport(report);status(report.filter(r=>r.ready).length+' of '+report.length+' PIN codes passed planning checks.');});
 async function coverage(selected,enabled){
  if(enabled){report=await inspect(selected);if(!connected())return;showReport(report);if(report.some(r=>!r.ready)){status('Activation blocked: every selected PIN must pass readiness checks. Review the missing items.');return;}}
  if(!confirm((enabled?'Enable':'Disable')+' online coverage for '+selected.length+' selected PIN codes?'))return;
  const rows=await runBatch(selected,z=>operation('set_zone',null,null,{city:z.city,pincode:z.pincode,enabled}),progress);
  for(const r of rows)if(r.ok)r.item.enabled=enabled;
  if(connected()){draw();q('#launch-enabled').textContent=zones.filter(z=>z.enabled).length;outcome(rows);}
 }
 q('#launch-open').onclick=()=>void exclusive(s=>coverage(s,true));
 q('#launch-close').onclick=()=>void exclusive(s=>coverage(s,false));
 draw();
}
