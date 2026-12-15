// Build the genuine upstream Mermaid package as split local ES modules.
// No browser patches. Development-time bundling only.
import { createRequire } from 'node:module';
import { readFile, writeFile, mkdir, readdir, rename } from 'node:fs/promises';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createHash } from 'node:crypto';

const engine = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const npmRoot = resolve(process.env.PB740_MERMAID_NPM_ROOT ||
  join(process.env.PB740_CACHE_ROOT || join(process.env.XDG_CACHE_HOME || join(process.env.HOME, '.cache'), 'dreader'), 'web-assets'));
const require = createRequire(join(npmRoot, 'package.json'));
const { build, version: bundlerVersion } = require('esbuild');
const pinnedVersion = '12.3.0';
const upstream = JSON.parse(await readFile(join(npmRoot,'node_modules/mermaid/package.json'),'utf8'));
if (upstream.version !== pinnedVersion) throw Error(`Expected Mermaid ${pinnedVersion}; found ${upstream.version}`);

const outdir = join(engine,'resources','mermaid');
const virtualOut = join(outdir,'modules');
await mkdir(outdir,{recursive:true});
const result = await build({
  stdin:{contents:"import mermaid from 'mermaid'; export default mermaid;",resolveDir:npmRoot,sourcefile:'mermaid-entry.mjs'},
  bundle:true, minify:true, splitting:true, format:'esm', target:['es2022'],
  platform:'browser', external:['node:*','@napi-rs/canvas'],
  outdir:virtualOut, entryNames:'mermaid', chunkNames:'chunks/[name]-[hash]',
  legalComments:'eof', metafile:true, write:false
});
const files = result.outputFiles.map(file=>{
  const name=relative(virtualOut,file.path).replaceAll('\\','/');
  if (!/^[a-zA-Z0-9_.@/-]+\.js$/.test(name) || name.split('/').some(x=>!x||x==='.'||x==='..')) throw Error(`Invalid module name: ${name}`);
  return {name,data:Buffer.from(file.contents)};
}).sort((a,b)=>a.name<b.name?-1:a.name>b.name?1:0);
if (!files.some(f=>f.name==='mermaid.js') || files.length>4096) throw Error('Missing entry or too many modules');
const u32=x=>{const b=Buffer.alloc(4);b.writeUInt32LE(x);return b;};
const sha=data=>createHash('sha256').update(data).digest('hex');
const chunks=[Buffer.from('PBMOD01\n'),u32(files.length)];
for(const {name,data} of files) {
  const filename=Buffer.from(name,'ascii');
  if (filename.length>1024||!data.length||data.length>16*1024*1024) throw Error(`Module exceeds limits: ${name}`);
  chunks.push(u32(filename.length),u32(data.length),filename,data);
}
const pack=Buffer.concat(chunks);
if(pack.length>32*1024*1024) throw Error('Module pack exceeds reader limit');
const packedTemp=join(outdir,`mermaid.pbm.tmp-${process.pid}`);
await writeFile(packedTemp,pack,{flag:'wx'});
await rename(packedTemp,join(outdir,'mermaid.pbm'));
// Keep notices for every bundled package in the distribution root. The
// reader receives only the packed runtime, not separate license documents.
const packages=new Set(['mermaid']);
for(const input of Object.keys(result.metafile.inputs)) {
  const normalized=input.replaceAll('\\','/');
  const names=[...normalized.matchAll(/(?:^|\/)node_modules\/((?:@[^/]+\/)?[^/]+)/g)];
  if(names.length)packages.add(names.at(-1)[1]);
}
const dependencies=[],notices=[];
for(const name of [...packages].sort()){
  const directory=join(npmRoot,'node_modules',name);
  let info;
  try{info=JSON.parse(await readFile(join(directory,'package.json'),'utf8'));}catch{continue;}
  dependencies.push({name,version:info.version,license:info.license??null});
  const names=(await readdir(directory)).filter(n=>/^(licen[cs]e|copying|notice)(\..*)?$/i.test(n)).sort();
  for(const license of names){
    try{notices.push(`\n==== ${name}@${info.version}: ${license} ====\n`+await readFile(join(directory,license),'utf8'));}catch{}
  }
}
await writeFile(join(outdir,'THIRD-PARTY-NOTICES.txt'),notices.join('\n'));
await writeFile(join(outdir,'manifest.json'),JSON.stringify({
  upstream:'mermaid',version:pinnedVersion,bundler:`esbuild ${bundlerVersion}`,format:'PBMOD01',entry:'mermaid.js',
  moduleCount:files.length,bytes:pack.length,sha256:sha(pack),dependencies,
  modules:files.map(({name,data})=>({name,bytes:data.length,sha256:sha(data)}))
},null,2)+'\n');
await writeFile(join(outdir,'LICENSE-MERMAID.txt'),await readFile(join(npmRoot,'node_modules/mermaid/LICENSE')));
console.log(`Mermaid ${pinnedVersion}: ${files.length} genuine split ES modules, ${pack.length} bytes in mermaid.pbm, sha256=${sha(pack)}`);
