// Build injects the immutable release identifier and exact precache manifest.
const RELEASE='__HOMEHELP_RELEASE__';
const CACHE='homehelp-release-'+RELEASE;
const ASSETS=JSON.parse('__HOMEHELP_PRECACHE__');
self.addEventListener('install',event=>event.waitUntil((async()=>{
 const cache=await caches.open(CACHE);
 await cache.addAll(ASSETS.map(path=>new Request(path,{cache:'reload'})));
 await self.skipWaiting();
})()));
self.addEventListener('activate',event=>event.waitUntil((async()=>{
 for(const key of await caches.keys())if(key.startsWith('homehelp-static-'))await caches.delete(key);
 const old=(await caches.keys()).filter(k=>k.startsWith('homehelp-release-')&&k!==CACHE);
 for(const key of old.slice(0,Math.max(0,old.length-1)))await caches.delete(key);
 await self.clients.claim();
})()));
self.addEventListener('fetch',event=>{
 const req=event.request,u=new URL(req.url);
 if(req.method!=='GET'||u.origin!==self.location.origin)return;
 if(req.mode==='navigate'){
  event.respondWith(fetch(req,{cache:'no-cache'}).catch(async()=>await (await caches.open(CACHE)).match('/offline.html')||Response.error()));
  return;
 }
 if(u.pathname.startsWith('/release/'+RELEASE+'/')&&/\.(js|css)$/.test(u.pathname)&&!u.search){
  event.respondWith((async()=>{const cache=await caches.open(CACHE);const cached=await cache.match(req);if(cached)return cached;const response=await fetch(req);if(response.ok)await cache.put(req,response.clone());return response;})());
 }
 // Do not intercept stable legacy scripts/styles, API calls or other release versions.
});
