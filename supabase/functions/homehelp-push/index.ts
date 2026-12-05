// The scheduler secret is verified server-side before any key or queue data is returned.
import webpush from "npm:web-push@3.6.7";
const base=Deno.env.get("SUPABASE_URL")!;
const key=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const allowed=new Set(["fcm.googleapis.com","updates.push.services.mozilla.com","web.push.apple.com"]);
const response=(data:unknown,status=200)=>new Response(JSON.stringify(data),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});
Deno.serve(async(req:Request)=>{
 if(req.method!=="POST")return response({error:"Method not allowed"},405);
 const secret=req.headers.get("X-HomeHelp-Scheduler")||"";
 if(!/^[a-f0-9]{64}$/.test(secret))return response({error:"Unauthorized"},401);
 async function rpc(action:string,payload:Record<string,unknown>={}){
  const r=await fetch(base+"/rest/v1/rpc/homehelp_push_service",{method:"POST",headers:{"apikey":key,"Authorization":"Bearer "+key,"Content-Type":"application/json"},body:JSON.stringify({action,payload:{...payload,secret}}),signal:AbortSignal.timeout(10000)});
  if(!r.ok)throw Error("Push service rejected request");
  return await r.json();
 }
 let config;
 try{config=await rpc("config");}catch{return response({error:"Unauthorized or unavailable"},403);}
 try{
  if(!config.public_key){const keys=webpush.generateVAPIDKeys();await rpc("initialize",{public_key:keys.publicKey,private_key:keys.privateKey});config=await rpc("config");}
  if(!config.public_key||!config.private_key)throw Error("Keys not ready");
  const rows=await rpc("claim");if(!Array.isArray(rows))throw Error("Invalid queue");
  let sent=0;
  // No order address, phone, name, earnings or financial amount is sent to a lock screen.
  for(const job of rows){
   let outcome="retry";
   try{
    const endpoint=new URL(job.endpoint);
    if(endpoint.protocol!=="https:"||endpoint.port||endpoint.username||endpoint.password||!allowed.has(endpoint.hostname))outcome="failed";
    else{
     await webpush.sendNotification({endpoint:job.endpoint,keys:{p256dh:job.p256dh,auth:job.auth}},JSON.stringify({kind:job.kind,tag:"hh-"+job.event_id}),{vapidDetails:{subject:"mailto:neurolinkx1@gmail.com",publicKey:config.public_key,privateKey:config.private_key},TTL:job.kind==="offer"?30:3600,urgency:job.kind==="offer"?"high":"normal",timeout:3500});
     outcome="sent";sent++;
    }
   }catch(e){const code=(e as {statusCode?:number}).statusCode;outcome=code===404||code===410?"gone":code===400||code===401||code===403?"failed":"retry";}
   try{await rpc("finish",{event_id:job.event_id,subscription_id:job.subscription_id,attempt:job.attempt,outcome});}catch{/* lease expires and bounded retry recovers */}
  }
  return response({ok:true,processed:rows.length,sent});
 }catch{return response({error:"Push processing unavailable"},503);}
});
