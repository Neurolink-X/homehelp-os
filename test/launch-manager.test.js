import test from 'node:test';
import assert from 'node:assert/strict';
import {launchReadiness,validTariff,runBatch} from '../src/launch-manager.js';
const now=Date.parse('2026-12-05T10:00:00Z');
const zone={id:'z1',enabled:false};
const fixture=()=>({zone,now,services:[{slug:'custom-test',name:'Custom service',active:true},{slug:'inactive',active:false}],prices:[{zone_id:'z1',service_slug:'custom-test',minutes:60,price_paise:15900,enabled:true}],pay:[{zone_id:'z1',service_slug:'custom-test',share_bps:7000,enabled:true}],workers:[{user_id:'w1',status:'approved',kyc_verified:true,training_verified:true,training_passed_at:'2026-12-01',verified_skills:['custom-test']}],slots:[{zone_id:'z1',worker_id:'w1',available_from:new Date(now).toISOString(),available_until:new Date(now+120*60000).toISOString()}]});
test('readiness requires published active service tariff, compensation and matching trained worker',()=>{
 const f=fixture();assert.equal(launchReadiness(f).ready,true);
 assert.equal(launchReadiness({...f,pay:[]}).ready,false);
 assert.equal(launchReadiness({...f,prices:f.prices.map(p=>({...p,enabled:false}))}).ready,false);
 assert.equal(launchReadiness({...f,workers:f.workers.map(w=>({...w,verified_skills:['hourly-help']}))}).ready,false);
 assert.equal(launchReadiness({...f,slots:f.slots.map(s=>({...s,zone_id:'other'}))}).ready,false);
 assert.equal(launchReadiness({...f,slots:f.slots.map(s=>({...s,available_until:new Date(now+30*60000).toISOString()}))}).ready,false);
 assert.equal(launchReadiness({...f,workers:f.workers.map(w=>({...w,training_passed_at:null}))}).ready,false);
});
test('all published durations and services must pass; unpriced services cannot enable a zone alone',()=>{
 const f=fixture();f.prices.push({...f.prices[0],minutes:180});
 assert.equal(launchReadiness(f).ready,false);
 assert.equal(launchReadiness({...f,prices:[]}).published,0);
 assert.equal(launchReadiness({...f,prices:[]}).ready,false);
});
test('tariffs enforce exact paise, allowed duration and maximum price',()=>{
 assert.equal(validTariff(60,'159.95'),15995);
 for(const [m,v] of [[15,100],[60,0],[60,10001],[60,Infinity],[60,1.001],[60,'bad']])assert.equal(validTariff(m,v),null);
});
test('batch reports each outcome without replaying uncertain writes',async()=>{
 const seen=[];
 const result=await runBatch([1,2,3],async n=>{seen.push(n);if(n===2)throw Object.assign(Error(),{uncertain:true});});
 assert.deepEqual(seen,[1,2,3]);assert.equal(result[0].ok,true);assert.equal(result[1].uncertain,true);assert.equal(result[2].ok,true);
});
test('batch stops on permission loss and marks untouched records',async()=>{
 const seen=[];
 const r=await runBatch([1,2,3],async n=>{seen.push(n);throw Object.assign(Error(),{status:403});});
 assert.deepEqual(seen,[1]);assert.equal(r[1].skipped,true);assert.equal(r[2].skipped,true);
});
