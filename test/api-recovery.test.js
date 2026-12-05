import test from 'node:test';
import assert from 'node:assert/strict';
import {safeApiMessage,retryableRead,read,readPublic,auth,signout,getSession,ApiFailure} from '../src/api.js';

test('error presentation is allowlisted and never leaks infrastructure details',()=>{
 const secret='relation private.secret does not exist; token=abc123';
 assert.equal(safeApiMessage(500,secret),'Could not complete this action. Please try again.');
 assert.equal(safeApiMessage(400,'Price changed; review your updated quote'),'The price has changed. Please review the updated total.');
 assert.equal(safeApiMessage(403,secret),'You do not have permission for this action.');
 assert.equal(retryableRead(503),true);
 assert.equal(retryableRead(403),false);
});
test('read retries a transient outage only once',async t=>{
 let calls=0;
 t.mock.method(globalThis,'fetch',async()=>++calls===1?new Response('{}',{status:503}):new Response('[{"ok":true}]',{status:200}));
 assert.deepEqual(await read('services','select=slug'),[{ok:true}]);
 assert.equal(calls,2);
});
test('permission errors do not retry or expose backend text',async t=>{
 let calls=0;
 t.mock.method(globalThis,'fetch',async()=>{calls++;return new Response('{"message":"private relation inaccessible"}',{status:403});});
 await assert.rejects(read('zones'),{message:'You do not have permission for this action.'});
 assert.equal(calls,1);
});
test('write timeout or 503 is uncertain and never blindly retried',async t=>{
 let calls=0;
 t.mock.method(globalThis,'fetch',async()=>{calls++;return new Response('{}',{status:503});});
 await assert.rejects(auth('fixture@example.invalid','fixture-password'),e=>e instanceof ApiFailure&&e.uncertain&&e.status===503);
 assert.equal(calls,1);
});

test('late refresh cannot resurrect a signed-out account',async t=>{
 const data={access_token:'old-fixture',refresh_token:'old-refresh',expires_at:1,user:{id:'old-user'}};
 const storage=new Map();
 t.mock.method(globalThis,'fetch',async url=>{
  if(url.includes('grant_type=password'))return Response.json(data);
  if(url.includes('grant_type=refresh_token'))return new Promise(resolve=>{release=()=>resolve(Response.json({...data,access_token:'late-token',expires_at:4102444800}));started();});
  if(url.includes('/logout'))return new Response(null,{status:204});
  throw Error('Unexpected request');
 });
 const original=globalThis.sessionStorage;
 globalThis.sessionStorage={setItem:(k,v)=>storage.set(k,v),removeItem:k=>storage.delete(k),getItem:k=>storage.get(k)||null};
 let release,started;const ready=new Promise(resolve=>{started=resolve;});
 try{
  await auth('fixture@example.invalid','fixture-password');
  const pending=assert.rejects(read('bookings'),/Account changed/);
  await ready;
  await signout();
  release();await pending;
  assert.equal(getSession(),null);
  assert.equal(storage.has('homehelp-session'),false);
 }finally{if(original===undefined)delete globalThis.sessionStorage;else globalThis.sessionStorage=original;}
});

test('public reads are deduplicated and never use private account tokens',async t=>{
 let calls=0;
 t.mock.method(globalThis,'fetch',async (url,options)=>{
  calls++;assert.match(url,/\/rest\/v1\/services\?/);assert.equal(options.headers.Authorization,undefined);
  await new Promise(resolve=>setTimeout(resolve,20));
  return Response.json([{slug:'hourly-help'}]);
 });
 const [a,b]=await Promise.all([readPublic('services','select=slug'),readPublic('services','select=slug')]);
 assert.deepEqual(a,b);assert.equal(calls,1);
 await assert.rejects(readPublic('bookings'),/Public read not permitted/);
 assert.equal(calls,1);
});
