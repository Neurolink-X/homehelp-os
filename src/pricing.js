export const durations=[30,60,90,120,180];
export const standalone=new Set(['wardrobe','cabinet','plant-care','car-surface']);
export const isHourly=slug=>slug==='hourly-help';
export function priceOptions(rows,zone,slug){return rows.filter(r=>r.zone_id===zone&&r.service_slug===slug&&r.enabled&&durations.includes(r.minutes)&&Number.isInteger(r.price_paise)&&r.price_paise>0).sort((a,b)=>a.minutes-b.minutes);}
export function selectedPrice(rows,zone,slug,minutes){return priceOptions(rows,zone,slug).find(r=>r.minutes===Number(minutes))?.price_paise??null;}
export const hourlyEligible=slug=>slug!=='hourly-help'&&!standalone.has(slug);
export function draftPrice(slug,minutes){if(!isHourly(slug))return null;return ({30:7900,60:14900,90:21900,120:28900,180:42900})[minutes]??null;}
