// Build injects the immutable release identifier and exact precache manifest.
const RELEASE='__HOMEHELP_RELEASE__';
const CACHE='homehelp-release-'+RELEASE;
const ASSETS=JSON.parse('__HOMEHELP_PRECACHE__');
const MODULES=new Set(JSON.parse('__HOMEHELP_MODULES__'));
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
 if((MODULES.has(u.pathname)||u.pathname==='/release/'+RELEASE+'/style.css')&&!u.search){
  event.respondWith((async()=>{const cache=await caches.open(CACHE);const cached=await cache.match(req);if(cached)return cached;const response=await fetch(req);if(response.ok)await cache.put(req,response.clone());return response;})());
 }
 // Do not intercept stable legacy scripts/styles, API calls or other release versions.
});

self.addEventListener('push',event=>{let payload={};try{payload=event.data?.json()||{};}catch{}const body=payload.kind==='offer'?'New visit offer. Open Partner to check whether it is still available.':'You have a new HomeHelp Partner update.';event.waitUntil(self.registration.showNotification('HomeHelp Partner',{body,icon:'/assets/homehelp-icon-v2-192.png',tag:typeof payload.tag==='string'&&/^hh-[0-9]+$/.test(payload.tag)?payload.tag:'hh-update',data:{url:'/worker/'}}));});
self.addEventListener('notificationclick',event=>{event.notification.close();event.waitUntil((async()=>{const windows=await self.clients.matchAll({type:'window',includeUncontrolled:true});const partner=windows.find(c=>new URL(c.url).pathname.startsWith('/worker/'));if(partner){await partner.focus();return;}await self.clients.openWindow('/worker/');})());});
