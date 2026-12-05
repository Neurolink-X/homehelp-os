import {readdir,stat,readFile} from 'node:fs/promises';
import {join} from 'node:path';
import {catalog} from '../src/catalog.js';
const walk=async(dir)=>{const all=[];for(const d of await readdir(dir,{withFileTypes:true})){const p=join(dir,d.name);if(d.isDirectory())all.push(...await walk(p));else all.push(p);}return all;};
const files=await walk('dist');let bytes=0;for(const path of files){bytes+=(await stat(path)).size;if(/(?:^|\/)(?:supabase|test|scripts|\.github)(?:\/|$)|\.sql$|\.env/i.test(path))throw Error('Private source exposed: '+path);}
for(const service of catalog){const path='dist/assets/services/'+service.slug+'.webp';const image=await readFile(path);if(image.length<1000||image.subarray(0,4).toString()!=='RIFF'||image.subarray(8,12).toString()!=='WEBP')throw Error('Invalid service image: '+path);await stat('dist/services/'+service.slug+'/index.html');}
if(bytes>1500000)throw Error('Public source exceeds 1.5 MB release budget: '+bytes);
console.log('Verified '+catalog.length+' service routes and local WebP assets; '+files.length+' public files, '+bytes+' bytes.');

const htmlFiles=files.filter(p=>p.endsWith('/index.html'));
const releases=new Set();
for(const path of htmlFiles){const html=await readFile(path,'utf8');const m=html.match(/name="homehelp-release" content="([a-f0-9]{24})"/);if(!m)throw Error('No release marker: '+path);const dir='release/'+m[1];releases.add(dir);if(!html.includes('href="/'+dir+'/style.css"')||!html.includes('src="/'+dir+'/app.js"')||html.includes('href="/assets/style.css"')||html.includes('src="/src/app.js"'))throw Error('Mixed UI asset versions: '+path);}
if(releases.size!==1)throw Error('Inconsistent HTML release versions');
const release=[...releases][0],css=await readFile('dist/'+release+'/style.css','utf8');
if(!css.includes('--homehelp-ui-contract:3')||!css.includes('.booking-guide{'))throw Error('Missing visual styling contract');
const sw=await readFile('dist/sw.js','utf8');if(!sw.includes(release.split('/')[1])||sw.includes('__HOMEHELP_'))throw Error('Service worker release mismatch');
for(const module of (await readdir('src')).filter(p=>p.endsWith('.js'))){const source=await readFile('src/'+module);const compiled=await readFile('dist/'+release+'/'+module);if(!source.equals(compiled))throw Error('Module version mismatch: '+module);}
console.log('All '+htmlFiles.length+' HTML routes and module graph use '+release);

const portrait=await readFile('dist/assets/professional-1fd821e8.avif');
if(portrait.length!==13537||portrait.subarray(4,12).toString()!=='ftypavif')throw Error('Approved hero portrait missing or invalid');
console.log('Approved original AVIF hero: '+portrait.length+' bytes.');

const {indexable,origin}=await import('./seo.mjs');
const sitemapXml=await readFile('dist/sitemap.xml','utf8'),robotsTxt=await readFile('dist/robots.txt','utf8');
const listed=[...sitemapXml.matchAll(/<loc>(.*?)<\/loc>/g)].map(x=>x[1]);
if(JSON.stringify(listed)!==JSON.stringify(indexable.map(r=>origin+r)))throw Error('Sitemap mismatch');
if(!robotsTxt.includes('Sitemap: '+origin+'/sitemap.xml'))throw Error('Missing sitemap discovery');
const titles=new Set(),descriptions=new Set();
for(const path of htmlFiles){const route=path==='dist/index.html'?'/':'/'+path.slice(5).replace(/index\.html$/,'');const html=await readFile(path,'utf8'),pub=indexable.includes(route);if(!html.includes('<link rel="canonical" href="'+origin+route+'">'))throw Error('Canonical mismatch '+path);
if(!html.includes('name="robots" content="'+(pub?'index, follow':'noindex, follow')))throw Error('Robots mismatch '+path);
if(pub){const title=html.match(/<title>(.*?)<\/title>/)?.[1],desc=html.match(/name="description" content="([^"]+)"/)?.[1];if(!title||!desc||titles.has(title)||descriptions.has(desc)||!html.includes('<h1>')||!html.includes('application/ld+json')||html.includes('Loading HomeHelp'))throw Error('Missing/duplicate public SEO content '+path);titles.add(title);descriptions.add(desc);JSON.parse(html.match(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/)[1]);}}
console.log('Verified '+indexable.length+' indexable canonical routes, unique metadata, static content, JSON-LD, sitemap and private noindex.');

const manifest=JSON.parse(await readFile('dist/manifest.webmanifest','utf8'));
if(manifest.name!=='HomeHelp'||manifest.short_name!=='HomeHelp'||manifest.id!=='/')throw Error('App identity mismatch');
for(const icon of manifest.icons){const png=await readFile('dist'+icon.src);const size=Number(icon.sizes.split('x')[0]);if(png.subarray(0,8).toString('hex')!=='89504e470d0a1a0a'||png.readUInt32BE(16)!==size||png.readUInt32BE(20)!==size)throw Error('Invalid app icon '+icon.src);}
for(const path of htmlFiles){const html=await readFile(path,'utf8');if(!html.includes('rel="apple-touch-icon" href="/assets/homehelp-icon-v2-192.png"'))throw Error('Missing launcher branding '+path);if(html.includes('class="seo-content"')&&html.includes('data-skeleton='))throw Error('Public SEO route has startup placeholder '+path);}
console.log('Verified launcher identity and branded icons across generated routes.');

// Check every internal link in generated static HTML against the release route set.
for(const path of htmlFiles){
 const html=await readFile(path,'utf8');
 for(const match of html.matchAll(/href="(\/[^"#?]*)(?:[?#][^"]*)?"/g)){
  const href=match[1];if(href.startsWith('//'))continue;
  const target='dist'+(href.endsWith('/')?href+'index.html':href);
  await stat(target).catch(()=>{throw Error('Broken internal link: '+path+' -> '+href);});
 }
}
console.log('Verified all generated HTML internal links.');

const partnerManifest=JSON.parse(await readFile('dist/worker/manifest.webmanifest','utf8'));
if(partnerManifest.id!=='/worker/'||partnerManifest.scope!=='/worker/'||partnerManifest.start_url!=='/worker/'||partnerManifest.name!=='HomeHelp Partner')throw Error('Partner app identity mismatch');

const legacyModules=await readdir('dist/src');if(legacyModules.length!==1||legacyModules[0]!=='app.js')throw Error('Duplicate legacy modules published');
if((await stat('dist/src/app.js')).size>256||(await stat('dist/assets/style.css')).size>256)throw Error('Legacy asset shims exceed budget');
