import {catalog} from './catalog.js';
const valid=new Set(catalog.map(x=>x.slug));
export function normalize(input){return {tasks:[...new Set((Array.isArray(input?.tasks)?input.tasks:[]).filter(x=>valid.has(x)&&x!=='hourly-help'))],minutes:[30,60,90,120,180].includes(Number(input?.minutes))?Number(input.minutes):60,service:valid.has(input?.service)?input.service:'hourly-help'};}
export function getCart(){try{return normalize(JSON.parse(sessionStorage.getItem('homehelp-cart')||'{}'))}catch{return normalize({})}}
export function saveCart(cart){const next=normalize(cart);try{sessionStorage.setItem('homehelp-cart',JSON.stringify(next))}catch{}return next;}
export function addTask(slug,minutes=60){const c=getCart();if(slug==='hourly-help')return saveCart({...c,service:'hourly-help',minutes});return saveCart({service:c.tasks.length&& !c.tasks.includes(slug)?'hourly-help':slug,minutes,tasks:[...c.tasks,slug]});}
export function clearCart(){try{sessionStorage.removeItem('homehelp-cart')}catch{}}
export function quote(rate,minutes){return Number.isInteger(rate)&&rate>0&&[30,60,90,120,180].includes(minutes)?Math.ceil(rate*minutes/60):null;}
export function nextStatus(status){return ({assigned:'en_route',en_route:'in_progress',in_progress:'completed'})[status]||null;}
