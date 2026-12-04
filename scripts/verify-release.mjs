import {readdir,stat,readFile} from 'node:fs/promises';
import {join} from 'node:path';
import {catalog} from '../src/catalog.js';
const walk=async(dir)=>{const all=[];for(const d of await readdir(dir,{withFileTypes:true})){const p=join(dir,d.name);if(d.isDirectory())all.push(...await walk(p));else all.push(p);}return all;};
const files=await walk('dist');let bytes=0;for(const path of files){bytes+=(await stat(path)).size;if(/(?:^|\/)(?:supabase|test|scripts|\.github)(?:\/|$)|\.sql$|\.env/i.test(path))throw Error('Private source exposed: '+path);}
for(const service of catalog){const path='dist/assets/services/'+service.slug+'.webp';const image=await readFile(path);if(image.length<1000||image.subarray(0,4).toString()!=='RIFF'||image.subarray(8,12).toString()!=='WEBP')throw Error('Invalid service image: '+path);await stat('dist/services/'+service.slug+'/index.html');}
if(bytes>1500000)throw Error('Public source exceeds 1.5 MB release budget: '+bytes);
console.log('Verified '+catalog.length+' service routes and local WebP assets; '+files.length+' public files, '+bytes+' bytes.');
