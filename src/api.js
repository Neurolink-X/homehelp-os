const BASE = 'https://sapwfzxaflwpxliwixxn.supabase.co';
const KEY = 'sb_publishable_H0OZboIGN-oZ8c01y3FOcw_bziBVzX7';
let session = null;
try { session = JSON.parse(sessionStorage.getItem('homehelp-session') || 'null'); } catch {}
export const getSession = () => session;
function save(value){session=value; if(value) sessionStorage.setItem('homehelp-session',JSON.stringify(value));else sessionStorage.removeItem('homehelp-session');}
async function request(path,opts={},token){
 let response;try{response=await fetch(BASE+path,{...opts,headers:{apikey:KEY,...(token&&token!==KEY?{Authorization:'Bearer '+token}:{}),'Content-Type':'application/json',...(opts.headers||{})},signal:AbortSignal.timeout(12000)});}catch(err){if(!path.includes('homehelp_enterprise')&&!path.includes('/auth/'))reportError('network',0);throw err;}
 const raw=await response.text();let data=null;try{data=raw?JSON.parse(raw):null}catch{}
 if(!response.ok){if(!path.includes('/auth/')&&!path.includes('homehelp_enterprise'))reportError('api',response.status);throw new Error(data?.msg||data?.message||data?.error_description||'Request failed. Please retry.');}
 return data;
}
export async function auth(email,password,signup=false){
 const data=await request('/auth/v1/'+(signup?'signup':'token?grant_type=password'),{method:'POST',body:JSON.stringify({email,password})});
 if(data.access_token)save(data);return data;
}
export async function signout(){try{if(session)await request('/auth/v1/logout',{method:'POST'},session.access_token)}finally{save(null)}}
let refreshing;
async function token(){if(!session)return KEY;if(session.expires_at*1000<Date.now()+30000){try{if(!refreshing)refreshing=request('/auth/v1/token?grant_type=refresh_token',{method:'POST',body:JSON.stringify({refresh_token:session.refresh_token})}).then(save).finally(()=>{refreshing=null});await refreshing}catch(e){save(null);throw new Error('Session expired. Please sign in again.')}}return session.access_token;}
const inflightReads=new Map();
export async function read(table,query='select=*'){const access=await token(),path='/rest/v1/'+table+'?'+query,key=access+'|'+path;if(inflightReads.has(key))return inflightReads.get(key);const pending=request(path,{},access).finally(()=>inflightReads.delete(key));inflightReads.set(key,pending);return pending;}
export async function insert(table,body){if(!session)throw new Error('Please sign in first.');return request('/rest/v1/'+table,{method:'POST',headers:{Prefer:'return=representation'},body:JSON.stringify(body)},await token())}

export async function operation(action,target=null,value=null,payload={}){if(!session)throw new Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_operation',{method:'POST',body:JSON.stringify({action,target,value,payload})},await token());}

export async function saveTariff(body){if(!session)throw new Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_set_tariff',{method:'POST',body:JSON.stringify({p_zone:body.zone_id,p_service:body.service_slug,p_minutes:body.minutes,p_price:body.price_paise,p_enabled:body.enabled})},await token());}

export async function workspace(action,payload={}){if(!session)throw new Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_workspace',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function enterprise(action,payload={}){if(!session)throw Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_enterprise',{method:'POST',body:JSON.stringify({action,payload})},await token());}
let lastReport=0;
export function reportError(kind,status=0){if(!session||Date.now()-lastReport<15000)return;lastReport=Date.now();const part=location.pathname.split('/')[1]||'home';const route=['home','services','book','cart','account','worker','admin','super-admin'].includes(part)?part:'other';enterprise('report_error',{kind,status,route}).catch(()=>{});}
if(typeof window!=='undefined'){window.addEventListener('error',()=>reportError('runtime'));window.addEventListener('unhandledrejection',()=>reportError('runtime'));}

export async function uploadServicePhoto(file){if(!session)throw Error('Sign in required.');if(!file||!['image/jpeg','image/png','image/webp'].includes(file.type)||file.size>8000000)throw Error('Choose a JPG, PNG or WebP under 8 MB.');const bitmap=await createImageBitmap(file);let blob;try{if(Math.min(bitmap.width,bitmap.height)<360)throw Error('Choose a sharp photo at least 360 pixels on each side.');const scale=Math.min(1,1000/Math.max(bitmap.width,bitmap.height)),canvas=document.createElement('canvas');canvas.width=Math.round(bitmap.width*scale);canvas.height=Math.round(bitmap.height*scale);canvas.getContext('2d').drawImage(bitmap,0,0,canvas.width,canvas.height);for(const quality of [.86,.76,.66,.56]){blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/webp',quality));if(blob?.size<=262144&&blob.type==='image/webp')break;}if(!blob||blob.size>262144||blob.type!=='image/webp')throw Error('Unable to compress photo within 256 KB.');}finally{bitmap.close();}const path=crypto.randomUUID()+'.webp';await request('/storage/v1/object/service-images/'+path,{method:'POST',headers:{'Content-Type':'image/webp','x-upsert':'false'},body:blob},await token());return path;}
export function serviceImageUrl(path){return typeof path==='string'&&/^[0-9a-f-]{36}[.]webp$/.test(path)?BASE+'/storage/v1/object/public/service-images/'+path:null;}

export async function reviewPublication(action,target=null){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_review_publication',{method:'POST',body:JSON.stringify({action,target})},await token());}

export async function localityDispatch(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_locality_dispatch',{method:'POST',body:JSON.stringify({action,payload})},await token());}
