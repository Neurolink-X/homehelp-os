const BASE = 'https://sapwfzxaflwpxliwixxn.supabase.co';
const KEY = 'sb_publishable_H0OZboIGN-oZ8c01y3FOcw_bziBVzX7';
let session = null;
try { session = JSON.parse(sessionStorage.getItem('homehelp-session') || 'null'); } catch {}
export const getSession = () => session;
let sessionEpoch=0;
function save(value){
 if(session?.user?.id!==value?.user?.id||!value){diagnosticQueue.length=0;reportOwner=null;lastReport=0;}
 session=value;
 try{if(value)sessionStorage.setItem('homehelp-session',JSON.stringify(value));else sessionStorage.removeItem('homehelp-session');}catch{}
}
function replaceSession(value){if(session?.user?.id!==value?.user?.id){try{const selected=JSON.parse(sessionStorage.getItem('homehelp-selected-address')||'null');if(selected&&selected.owner!==value?.user?.id){for(const k of ['homehelp-selected-address','homehelp-zone','homehelp-pin','homehelp-estimate-pin','homehelp-estimate-city','homehelp-city-origin'])sessionStorage.removeItem(k);}}catch{}}sessionEpoch++;save(value);}

// Never expose database errors, schema names, tokens, or network exception strings to UI.
const safeMessages=new Map([
 ['Invalid login credentials','Email or password is incorrect.'],
 ['Choose a work area in your registered city','Choose a PIN in your registered city.'],
 ['Professional is outside the permitted service area','This professional is outside the permitted service area.'],
 ['Review the uploaded identity document first','Review and approve the submitted identity document before approving KYC.'],
 ['Enter a valid UPI transaction reference','Enter the transaction reference from your UPI app.'],
 ['Payment already submitted or verified','Payment is already awaiting verification or verified.'],
 ['Email not confirmed','Please verify your email before signing in.'],
 ['User already registered','This email is already registered. Please sign in.'],
 ['Price changed; review your updated quote','The price has changed. Please review the updated total.'],
 ['Area not serviceable','This area is not available for booking yet.'],
 ['Service unavailable','This service is not available for booking yet.'],
 ['Price not configured for this locality and duration','Please select another available service or duration.'],
 ['Choose a future booking time','Please choose a future booking time.'],
 ['Booking can no longer be changed','This visit can no longer be changed.'],
 ['Assigned professional required','This visit is no longer assigned to you. Refresh your visits.'],
 ['Invalid status transition','This visit has changed. Refresh before continuing.'],
 ['Accept the visit before marking it en route','Accept this visit before starting travel.'],
 ['Authentication required','Please sign in to continue.'],
 ['Record actual worker consent and reason','Confirm the worker has agreed to the visit and enter a reason.'],
 ['Worker no longer eligible; refresh candidates','This professional is no longer eligible. Refresh the candidate list.'],
 ['Compensation changed; refresh offers','Earnings have changed. Refresh the offer before confirming.'],
 ['Compensation not configured','Set professional compensation for this service and locality first.'],
 ['Only an unassigned request can be reviewed','This request is already assigned or closed. Refresh the order.'],
 ['Hub capacity reached','This hub has reached its worker capacity.'],
 ['Capacity below existing membership','Capacity cannot be less than the number of assigned professionals.'],
 ['Enter valid contact details','Check your name, mobile number and address.'],
 ['Invalid visit transition','This visit has changed. Refresh before continuing.'],
 ['Not authorized','You do not have permission for this action.'],
 ['Admin permission required','You do not have permission for this action.'],
 ['Super admin permission required','You do not have permission for this action.'],
 ['Slot has an assigned visit','This shift has a visit assigned.'],
 ['Invalid availability slot','Please check your availability dates and times.'],
 ['Professional approval required','Professional approval is required.'],
 ['Select verified service skills','Please select verified service skills.'],
 ['Identity, training and verified skills are required','Complete identity, training and skill verification first.'],
 ['Choose two different localities','Choose two different localities.'],
 ['Choose enabled localities in the same city','Choose available localities in the same city.'],
 ['Choose an approved worker and enabled locality','Choose an approved professional and available locality.']
]);
export function safeApiMessage(status,raw=''){
 if(safeMessages.has(raw))return safeMessages.get(raw);
 if(status===401)return 'Please sign in again.';
 if(status===403)return 'You do not have permission for this action.';
 if(status===429)return 'Please try again in a moment.';
 if(status===409)return 'This request may already exist. Please refresh and check.';
 if(status===0)return 'Connection interrupted. Please try again.';
 return 'Could not complete this action. Please try again.';
}
export class ApiFailure extends Error{
 constructor(status,raw='',uncertain=false){super(safeApiMessage(status,raw));this.name='ApiFailure';this.status=status;this.uncertain=uncertain;}
}
export function retryableRead(status){return [0,408,429,500,502,503,504].includes(status);}
async function request(path,opts={},token){
 const isRead=!opts.method||opts.method==='GET';
 const reportable=!path.includes('homehelp_enterprise')&&!path.includes('/auth/');
 for(let attempt=0;attempt<2;attempt++){
  let response,raw;
  try{
   response=await fetch(BASE+path,{...opts,headers:{apikey:KEY,...(token&&token!==KEY?{Authorization:'Bearer '+token}:{}),...(opts.body!==undefined?{'Content-Type':'application/json'}:{}),...(opts.headers||{})},signal:AbortSignal.timeout(isRead?6000:12000)});
   raw=await response.text();
  }catch{
   if(isRead&&attempt===0&&(typeof navigator==='undefined'||navigator.onLine!==false)){await new Promise(resolve=>setTimeout(resolve,300));continue;}
   if(reportable)reportError('network',0);
   throw new ApiFailure(0,'',!isRead);
  }
  let data=null;try{data=raw?JSON.parse(raw):null}catch{}
  if(response.ok&&(!raw||data!==null))return data;
  const status=response.ok?502:response.status;
  if(isRead&&attempt===0&&retryableRead(status)&&status!==429){await new Promise(resolve=>setTimeout(resolve,300));continue;}
  if(reportable)reportError('api',status);
  throw new ApiFailure(status,data?.msg||data?.message||data?.error_description||'',!isRead&&retryableRead(status));
 }
}
// Production redirect is fixed; never accept a user-supplied destination.
export const AUTH_SITE='https://homehelp-os.vercel.app/account/';
export const validNewPassword=value=>typeof value==='string'&&value.length>=8&&new TextEncoder().encode(value).length<=72;
const emailAddress=value=>String(value||'').trim().toLowerCase();
export async function auth(email,password,signup=false){
 email=emailAddress(email);
 if(signup&&!validNewPassword(password))throw Error('Choose a password of at least 8 characters (maximum 72 bytes).');
 const path=signup?'signup?redirect_to='+encodeURIComponent(AUTH_SITE+'?auth=verify'):'token?grant_type=password';
 let data;
 try{data=await request('/auth/v1/'+path,{method:'POST',body:JSON.stringify({email,password})});}
 catch(e){if(signup&&e instanceof ApiFailure&&e.message==='This email is already registered. Please sign in.')return {};throw e;}
 if(data?.access_token)replaceSession(data);return data||{};
}
export async function sendAuthEmail(email,kind){
 if(!['verify','reset'].includes(kind))throw Error('Invalid request.');
 const body=kind==='verify'?{type:'signup',email:emailAddress(email)}:{email:emailAddress(email)};
 try{await request('/auth/v1/'+(kind==='verify'?'resend':'recover')+'?redirect_to='+encodeURIComponent(AUTH_SITE+'?auth='+kind),{method:'POST',body:JSON.stringify(body)});}
 catch(e){if(!(e instanceof ApiFailure)||![400,404,422].includes(e.status))throw e;}
}
export async function verifyAuthEmail(kind,credentials){
 if(!['verify','reset','invite'].includes(kind))throw Error('Invalid verification request.');
 const type=kind==='reset'?'recovery':kind==='invite'?'invite':'email';
 const body=credentials.token_hash?{type,token_hash:credentials.token_hash}:{type,email:emailAddress(credentials.email),token:credentials.token};
 const result=await request('/auth/v1/verify',{method:'POST',body:JSON.stringify(body)});
 if(!result?.access_token)throw Error('Verification could not be completed. Request a new email.');
 return result; // Temporary verification session, not installed into browser storage.
}
export async function finishVerification(sessionData){
 await request('/auth/v1/logout?scope=local',{method:'POST'},sessionData.access_token).catch(()=>{});
}
export async function setRecoveredPassword(verified,password){
 if(!validNewPassword(password))throw Error('Choose a password of at least 8 characters (maximum 72 bytes).');
 await request('/auth/v1/user',{method:'PUT',body:JSON.stringify({password})},verified.access_token);
 try{await request('/auth/v1/logout?scope=global',{method:'POST'},verified.access_token);}catch{replaceSession(null);return {revoked:false};}
 replaceSession(null);return {revoked:true};
}
export async function refreshAccount(){
 if(!session)return null;
 const access=await token(),current=session;
 let user;try{user=await request('/auth/v1/user',{},access);}catch(e){if(e instanceof ApiFailure&&[401,403].includes(e.status)&&session===current)replaceSession(null);throw e;}
 if(session!==current||!user?.id||user.id!==current.user?.id)throw Error('Could not verify your account. Please sign in again.');
 save({...current,user});return user;
}
export async function signout(){const old=session;if(old&&'serviceWorker' in navigator){try{const reg=await navigator.serviceWorker.getRegistration();const sub=await reg?.pushManager?.getSubscription();if(sub){await pushRegistration('disable',{endpoint:sub.endpoint}).catch(()=>{});await sub.unsubscribe().catch(()=>{});}}catch{}}replaceSession(null);if(old)await request('/auth/v1/logout?scope=local',{method:'POST'},old.access_token).catch(()=>{});}
let refreshing;
async function token(){
 if(!session)return KEY;
 const epoch=sessionEpoch,original=session;
 if(Number(session.expires_at)*1000<Date.now()+30000){
  try{
   if(!refreshing||refreshing.epoch!==epoch){
    const task={epoch,promise:null};
    task.promise=request('/auth/v1/token?grant_type=refresh_token',{method:'POST',body:JSON.stringify({refresh_token:original.refresh_token})})
     .then(data=>{if(sessionEpoch!==epoch||!session)throw Error('Account changed. Please sign in again.');if(!data?.access_token||data.user?.id!==original.user?.id)throw new ApiFailure(401);save(data);})
     .finally(()=>{if(refreshing===task)refreshing=null;});
    refreshing=task;
   }
   await refreshing.promise;
  }catch(e){
   if(sessionEpoch===epoch&&e instanceof ApiFailure&&[400,401,403].includes(e.status)){replaceSession(null);throw Error('Session expired. Please sign in again.');}
   throw e;
  }
 }
 if(sessionEpoch!==epoch||!session)throw Error('Account changed. Please sign in again.');
 return session.access_token;
}
const inflightReads=new Map();
function dedupRead(table,query,access){
 const path='/rest/v1/'+table+'?'+query,key=access+'|'+path;
 if(inflightReads.has(key))return inflightReads.get(key);
 const pending=request(path,{},access).finally(()=>inflightReads.delete(key));
 inflightReads.set(key,pending);return pending;
}
export async function read(table,query='select=*'){return dedupRead(table,query,await token());}
// Public browsing never waits for private account refresh. Database RLS still governs all rows.
const publicTables=new Set(['services','zones','service_prices','peak_prices','public_testimonials','public_service_ratings']);
export function readPublic(table,query='select=*'){
 if(!publicTables.has(table))return Promise.reject(Error('Public read not permitted.'));
 return dedupRead(table,query,KEY);
}
export async function insert(table,body){if(!session)throw new Error('Please sign in first.');return request('/rest/v1/'+table,{method:'POST',headers:{Prefer:'return=representation'},body:JSON.stringify(body)},await token())}

export async function operation(action,target=null,value=null,payload={}){if(!session)throw new Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_operation',{method:'POST',body:JSON.stringify({action,target,value,payload})},await token());}

export async function saveTariff(body){if(!session)throw new Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_set_tariff',{method:'POST',body:JSON.stringify({p_zone:body.zone_id,p_service:body.service_slug,p_minutes:body.minutes,p_price:body.price_paise,p_enabled:body.enabled})},await token());}

export async function workspace(action,payload={}){if(!session)throw new Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_workspace',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function enterprise(action,payload={}){if(!session)throw Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_enterprise',{method:'POST',body:JSON.stringify({action,payload})},await token());}
// Small in-memory, account-scoped diagnostic buffer: no request body, URL, IDs or raw error.
let lastReport=0,reporting=false,reportOwner=null;
const diagnosticQueue=[];
async function flushDiagnostics(){
 const owner=session?.user?.id;
 if(!owner||owner!==reportOwner){diagnosticQueue.length=0;reportOwner=owner;return;}
 if(reporting||!diagnosticQueue.length||(typeof navigator!=='undefined'&&navigator.onLine===false))return;
 reporting=true;try{
  while(diagnosticQueue.length&&session?.user?.id===owner){
   const item=diagnosticQueue[0];
   await enterprise('report_error',item);
   if(diagnosticQueue[0]===item)diagnosticQueue.shift();
  }
 }catch{}finally{reporting=false;}
}
export function reportError(kind,status=0){
 const owner=session?.user?.id;if(!owner||typeof location==='undefined')return;
 if(reportOwner!==owner){diagnosticQueue.length=0;reportOwner=owner;lastReport=0;}
 if(Date.now()-lastReport<15000)return;lastReport=Date.now();
 const part=location.pathname.split('/')[1]||'home',route=['home','services','book','cart','account','worker','admin','super-admin'].includes(part)?part:'other';
 if(diagnosticQueue.length>=10)diagnosticQueue.shift();
 diagnosticQueue.push({kind:['network','api','runtime'].includes(kind)?kind:'runtime',status:Number.isInteger(status)&&status>=0&&status<=599?status:0,route});
 void flushDiagnostics();
}
if(typeof window!=='undefined'){
 window.addEventListener('error',()=>reportError('runtime'));
 window.addEventListener('unhandledrejection',()=>reportError('runtime'));
 window.addEventListener('online',()=>void flushDiagnostics());
 window.addEventListener('focus',()=>void flushDiagnostics());
}
export async function uploadServicePhoto(file){if(!session)throw Error('Sign in required.');if(!file||!['image/jpeg','image/png','image/webp'].includes(file.type)||file.size>8000000)throw Error('Choose a JPG, PNG or WebP under 8 MB.');const bitmap=await createImageBitmap(file);let blob;try{if(Math.min(bitmap.width,bitmap.height)<360)throw Error('Choose a sharp photo at least 360 pixels on each side.');const scale=Math.min(1,1000/Math.max(bitmap.width,bitmap.height)),canvas=document.createElement('canvas');canvas.width=Math.round(bitmap.width*scale);canvas.height=Math.round(bitmap.height*scale);canvas.getContext('2d').drawImage(bitmap,0,0,canvas.width,canvas.height);for(const quality of [.86,.76,.66,.56]){blob=await new Promise(resolve=>canvas.toBlob(resolve,'image/webp',quality));if(blob?.size<=262144&&blob.type==='image/webp')break;}if(!blob||blob.size>262144||blob.type!=='image/webp')throw Error('Unable to compress photo within 256 KB.');}finally{bitmap.close();}const path=crypto.randomUUID()+'.webp';await request('/storage/v1/object/service-images/'+path,{method:'POST',headers:{'Content-Type':'image/webp','x-upsert':'false'},body:blob},await token());return path;}
export function serviceImageUrl(path){return typeof path==='string'&&/^[0-9a-f-]{36}[.]webp$/.test(path)?BASE+'/storage/v1/object/public/service-images/'+path:null;}

export async function reviewPublication(action,target=null){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_review_publication',{method:'POST',body:JSON.stringify({action,target})},await token());}

export async function localityDispatch(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_locality_dispatch',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function workerOffer(action,target=null){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_worker_offer',{method:'POST',body:JSON.stringify({action,target})},await token());}

export async function recruitment(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_recruitment',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function workforce(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_workforce',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function bookingSync(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_booking_sync',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function operationsPlus(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_operations_plus',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function partnerControl(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_partner_control',{method:'POST',body:JSON.stringify({action,payload})},await token());}
export async function uploadKyc(file){if(!session)throw Error('Sign in required.');if(!file||!['image/jpeg','image/png'].includes(file.type)||file.size>5242880)throw Error('Choose a JPG or PNG up to 5 MB.');const path=session.user.id+'/'+crypto.randomUUID()+(file.type==='image/png'?'.png':'.jpg');await request('/storage/v1/object/homehelp-kyc/'+path,{method:'POST',headers:{'Content-Type':file.type,'x-upsert':'false'},body:file},await token());return path;}
export async function openKyc(path){if(!/^[0-9a-f-]{36}\/[0-9a-f-]{36}\.(jpg|png)$/.test(path))throw Error('Invalid document reference');const res=await fetch(BASE+'/storage/v1/object/authenticated/homehelp-kyc/'+path,{headers:{apikey:KEY,Authorization:'Bearer '+await token()},cache:'no-store',signal:AbortSignal.timeout(15000)});if(!res.ok)throw Error('Document unavailable.');const blob=await res.blob();if(!['image/jpeg','image/png'].includes(blob.type))throw Error('Unsupported document type');return URL.createObjectURL(blob);}

export async function pushRegistration(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_push_registration',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function customerPayment(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_customer_payment',{method:'POST',body:JSON.stringify({action,payload})},await token());}

export async function launchDesk(action,payload={}){if(!session)throw Error('Sign in required.');return request('/rest/v1/rpc/homehelp_launch_desk',{method:'POST',body:JSON.stringify({action,payload})},await token());}

const GOOGLE_RETURN=AUTH_SITE+'?auth=google';
const GOOGLE_STATE='homehelp-google-pkce';
export function safeGoogleReturn(value){
 try{const u=new URL(value,AUTH_SITE);if(u.origin!==new URL(AUTH_SITE).origin||u.hash||!['/account/','/worker/','/professionals/','/book/','/cart/','/support/','/locality/'].includes(u.pathname))return '/account/';
 const clean=new URLSearchParams();if(u.pathname==='/account/'&&['addresses','profile','preferences'].includes(u.searchParams.get('view')))clean.set('view',u.searchParams.get('view'));for(const k of ['service','mode','minutes','pin','city','callback','topic','assist']){const v=u.searchParams.get(k);if(v&&v.length<=100)clean.set(k,v);}
 return u.pathname+(clean.size?'?'+clean:'');}catch{return '/account/';}
}
export async function googleEnabled(){try{return (await request('/auth/v1/settings'))?.external?.google===true;}catch{return false;}}
const b64url=bytes=>btoa(String.fromCharCode(...bytes)).replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,'');
export async function beginGoogle(returnTo){
 if(location.origin!==new URL(AUTH_SITE).origin||!await googleEnabled())throw Error('Google sign-in is unavailable. Use email and password.');
 const verifier=b64url(crypto.getRandomValues(new Uint8Array(32)));
 const challenge=b64url(new Uint8Array(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(verifier))));
 sessionStorage.setItem(GOOGLE_STATE,JSON.stringify({verifier,returnTo:safeGoogleReturn(returnTo),created:Date.now()}));
 const p=new URLSearchParams({provider:'google',redirect_to:GOOGLE_RETURN,code_challenge:challenge,code_challenge_method:'s256'});
 location.assign(BASE+'/auth/v1/authorize?'+p);
}
export async function finishGoogle(code){
 let state;try{state=JSON.parse(sessionStorage.getItem(GOOGLE_STATE)||'null');}finally{sessionStorage.removeItem(GOOGLE_STATE);}
 if(typeof code!=='string'||!code||code.length>2048||!state||!/^[-_A-Za-z0-9]{43}$/.test(state.verifier)||!Number.isFinite(state.created)||Date.now()-state.created>600000||state.created>Date.now())throw Error('Google sign-in expired. Start again.');
 const epoch=sessionEpoch;
 const data=await request('/auth/v1/token?grant_type=pkce',{method:'POST',body:JSON.stringify({auth_code:code,code_verifier:state.verifier})});
 if(!data?.access_token||!data.refresh_token)throw Error('Google sign-in could not be completed.');
 const user=await request('/auth/v1/user',{},data.access_token);
 if(!user?.id||!user.email_confirmed_at||user.is_anonymous||user.id!==data.user?.id||epoch!==sessionEpoch)throw Error('Google account could not be verified.');
 replaceSession({...data,user,expires_at:data.expires_at??Math.floor(Date.now()/1000)+Number(data.expires_in||3600)});
 return safeGoogleReturn(state.returnTo);
}

export async function saveCustomerAddress(v){if(!session)throw Error('Please sign in first.');return request('/rest/v1/rpc/homehelp_save_address',{method:'POST',body:JSON.stringify({p_id:v.id,p_label:v.label,p_address:v.address,p_city:v.city,p_pin:v.pincode,p_default:!!v.makeDefault})},await token());}
