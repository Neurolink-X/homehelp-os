// Only a confirmed six-digit postal code can resolve an enabled service zone.
import {readPublic} from './api.js';
import {priceOptions} from './pricing.js';
export const validPin=value=>/^[1-9][0-9]{5}$/.test(String(value||'').trim());
export function pinFromAddress(value){const text=String(value||'').trim();if(text.length>500)return '';const matches=[...new Set(text.match(/(?<![0-9])[1-9][0-9]{5}(?![0-9])/g)||[])];return matches.length===1?matches[0]:'';}
export async function resolveServiceZone(pin){if(!validPin(pin))throw Error('Enter a valid six-digit PIN.');const rows=await readPublic('zones','select=id,city,pincode,enabled&enabled=eq.true&pincode=eq.'+encodeURIComponent(String(pin).trim()));return rows.find(z=>z.enabled===true&&z.pincode===String(pin).trim())||null;}
export async function loadServiceRates(zone){const rows=await readPublic('service_prices','select=zone_id,service_slug,minutes,price_paise,enabled&enabled=eq.true&zone_id=eq.'+encodeURIComponent(zone));return rows.filter(r=>priceOptions([r],zone,r.service_slug).length);}
