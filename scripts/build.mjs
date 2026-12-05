import {mkdir,copyFile,readdir,rm,stat,readFile,writeFile} from 'node:fs/promises';
import {join,extname} from 'node:path';
import {createHash} from 'node:crypto';
import {seoHTML,sitemap,robots} from './seo.mjs';
import {appIcons} from './app-icons.mjs';
import {skeleton} from '../src/loading.js';
const dirs=['account','admin','assets','book','cancellation','cart','cities','expenses','faq','how-it-works','locality','privacy','professionals','services','super-admin','support','terms','worker'];
const root=['index.html','manifest.webmanifest','sw.js'];
const allowed=new Set(['.html','.css','.js','.svg','.webp','.avif','.png','.jpg','.jpeg','.webmanifest','.ico']);
const output='dist';
const modules=(await readdir('src')).filter(n=>n.endsWith('.js')).sort();
const uiFiles=['assets/style.css',...modules.map(n=>'src/'+n)];
const hash=createHash('sha256');
for(const path of [...uiFiles,'sw.js','scripts/build.mjs','scripts/seo.mjs','scripts/app-icons.mjs','manifest.webmanifest','worker/manifest.webmanifest']){hash.update(path+'\0');hash.update(await readFile(path));hash.update('\0');}
const release=hash.digest('hex').slice(0,24),releaseDir='release/'+release;
 // Preload only the static dependency graph; private dashboards remain lazy.
 const staticGraph=new Set();
 async function collectStatic(name){
  if(staticGraph.has(name))return;staticGraph.add(name);
  const source=await readFile('src/'+name,'utf8');
  for(const match of source.matchAll(/^import\s+[^\n]*?from\s+['"]\.\/([^'"]+\.js)['"]/gm)){
   if(modules.includes(match[1]))await collectStatic(match[1]);
  }
 }
 await collectStatic('app.js');
 const moduleHints=[...staticGraph].map(name=>'<link rel="modulepreload" href="/'+releaseDir+'/'+name+'">').join('');


await rm(output,{recursive:true,force:true});
await mkdir(output,{recursive:true});
let count=0,bytes=0;
async function copy(path){
 // Only the versioned stylesheet and module graph are published; legacy URLs are redirected.
 if(path==='assets/style.css')return;
 const info=await stat(path);
 if(info.isDirectory()){await mkdir(join(output,path),{recursive:true});for(const name of await readdir(path,{withFileTypes:true})){if(name.isSymbolicLink()||name.name.startsWith('.'))throw Error('Unexpected entry in public tree: '+name.name);await copy(join(path,name.name));}return;}
 if(!info.isFile()||!allowed.has(extname(path)))throw Error('Unexpected public file: '+path);
 if(extname(path)==='.html'){
  let html=seoHTML(await readFile(path,'utf8'),path);html=html.replace(/<meta name="theme-color"[^>]*>/,'<meta name="theme-color" content="#164e3b">').replace('</head>','<meta name="application-name" content="HomeHelp"><meta name="apple-mobile-web-app-title" content="HomeHelp"><link rel="apple-touch-icon" href="/assets/homehelp-icon-v2-192.png"></head>');
  if(!html.includes('class="seo-content"')){const segment=path.split('/')[0];const kind=['admin','super-admin','worker'].includes(segment)?'dashboard':segment==='book'?'form':'list';html=html.replace(/<p class="loading">[\s\S]*?<\/p>/,skeleton(kind,'Opening HomeHelp…')+'<p class="startup-retry"><a href="">Reload page</a> · <a href="/support/">Get help</a></p>').replace('<header id="header"></header>','<header id="header"><div class="wrap nav"><a class="brand brand-lockup" href="/"><img src="/assets/logo.svg" width="34" height="34" alt=""><span class="brand-word">HomeHelp</span></a></div></header>');}
  if(!html.includes('href="/assets/style.css"')||!html.includes('src="/src/app.js"'))throw Error('Missing shared UI entry: '+path);
  const result=html.replace('href="/assets/style.css"','href="/'+releaseDir+'/style.css"').replace('src="/src/app.js"','src="/'+releaseDir+'/app.js"').replace('</head>','<meta name="homehelp-release" content="'+release+'">'+(path==='expenses/index.html'?'':'<link rel="preconnect" href="https://sapwfzxaflwpxliwixxn.supabase.co" crossorigin>')+moduleHints+'</head>');
  const branded=path==='worker/index.html'?result.replace('name="application-name" content="HomeHelp"','name="application-name" content="HomeHelp Partner"').replace('name="apple-mobile-web-app-title" content="HomeHelp"','name="apple-mobile-web-app-title" content="HomeHelp Partner"'):result;
  const htmlOutput=path==='index.html'?branded.replace('</head>','<link rel="preload" as="image" type="image/avif" href="/assets/professional-1fd821e8.avif" fetchpriority="high"></head>'):branded;
  await writeFile(join(output,path),htmlOutput);bytes+=Buffer.byteLength(htmlOutput);
 }else if(path==='sw.js'){
  const src=await readFile(path,'utf8');
  const result=src.replace('__HOMEHELP_RELEASE__',release).replace('__HOMEHELP_PRECACHE__',JSON.stringify(['/'+releaseDir+'/style.css','/offline.html'])).replace('__HOMEHELP_MODULES__',JSON.stringify(modules.map(name=>'/'+releaseDir+'/'+name)));
  await writeFile(join(output,path),result);bytes+=Buffer.byteLength(result);
 }else{await copyFile(path,join(output,path));bytes+=info.size;}count++;
}
for(const path of [...root,...dirs])await copy(path);
for(const [size,encoded] of Object.entries(appIcons)){const image=Buffer.from(encoded,'base64');if(image.readUInt32BE(16)!==Number(size)||image.readUInt32BE(20)!==Number(size))throw Error('Invalid branded icon: '+size);await writeFile(join(output,'assets','homehelp-icon-v2-'+size+'.png'),image);count++;bytes+=image.length;}
await mkdir(join(output,releaseDir),{recursive:true});
for(const path of uiFiles){await copyFile(path,join(output,releaseDir,path.split('/').pop()));bytes+=(await stat(path)).size;count++;}
const offline='<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>HomeHelp offline</title><meta name="robots" content="noindex, nofollow"><link rel="stylesheet" href="/'+releaseDir+'/style.css"></head><body><main class="wrap"><section class="intro"><h1>You are offline</h1><p>Reconnect to check availability, prices and bookings.</p><a class="btn" href="/">Try again</a></section></main></body></html>';
await writeFile(join(output,'offline.html'),offline);bytes+=Buffer.byteLength(offline);count++;
// Small legacy entry shims preserve old URLs without publishing duplicate source trees.
await mkdir(join(output,'src'),{recursive:true});
const shim='import "../'+releaseDir+'/app.js";\n';
const cssShim='@import url("/'+releaseDir+'/style.css");\n';
await writeFile(join(output,'src/app.js'),shim);await writeFile(join(output,'assets/style.css'),cssShim);count+=2;bytes+=Buffer.byteLength(shim)+Buffer.byteLength(cssShim);
for(const [path,content] of [['sitemap.xml',sitemap()],['robots.txt',robots()]]){await writeFile(join(output,path),content);bytes+=Buffer.byteLength(content);count++;}
console.log('Public build: '+count+' files, '+bytes+' bytes. Internal migrations and tests excluded.');
