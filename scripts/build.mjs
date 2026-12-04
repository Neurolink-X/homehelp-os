import {mkdir,copyFile,readdir,rm,stat} from 'node:fs/promises';
import {join,extname} from 'node:path';
const dirs=['account','admin','assets','book','cancellation','cart','cities','faq','how-it-works','locality','privacy','professionals','services','src','super-admin','support','terms','worker'];
const root=['index.html','manifest.webmanifest','sw.js'];
const allowed=new Set(['.html','.css','.js','.svg','.webp','.png','.jpg','.jpeg','.webmanifest','.ico']);
const output='dist';
await rm(output,{recursive:true,force:true});
await mkdir(output,{recursive:true});
let count=0,bytes=0;
async function copy(path){
 const info=await stat(path);
 if(info.isDirectory()){await mkdir(join(output,path),{recursive:true});for(const name of await readdir(path,{withFileTypes:true})){if(name.isSymbolicLink()||name.name.startsWith('.'))throw Error('Unexpected entry in public tree: '+name.name);await copy(join(path,name.name));}return;}
 if(!info.isFile()||!allowed.has(extname(path)))throw Error('Unexpected public file: '+path);
 await copyFile(path,join(output,path));count++;bytes+=info.size;
}
for(const path of [...root,...dirs])await copy(path);
console.log('Public build: '+count+' files, '+bytes+' bytes. Internal migrations and tests excluded.');
