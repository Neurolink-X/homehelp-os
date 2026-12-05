import test from 'node:test';
import assert from 'node:assert/strict';
import {safeApiMessage,retryableRead,read,auth,ApiFailure} from '../src/api.js';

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
