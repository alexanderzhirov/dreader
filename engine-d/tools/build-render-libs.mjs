// Genuine pinned viewer libraries, bundled as local ES modules only.
import {createRequire} from 'node:module';
import {readFile,writeFile,mkdir,readdir,rename} from 'node:fs/promises';
import {dirname,join,relative,resolve} from 'node:path';
import {fileURLToPath} from 'node:url';
import {createHash} from 'node:crypto';

const engine=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const npmRoot=resolve(process.env.PB740_VIEWER_NPM_ROOT ||
  join(process.env.PB740_CACHE_ROOT || join(process.env.XDG_CACHE_HOME || join(process.env.HOME,'.cache'),'dreader'),'web-assets'));
const require=createRequire(join(npmRoot,'package.json'));
const {build,version:bundlerVersion}=require('esbuild');
const pinned={
  'chart.js':'4.6.2',
  'highlight.js':'11.12.0',
  'katex':'0.19.1'
};
for(const [name,want] of Object.entries(pinned)){
  const actual=JSON.parse(await readFile(join(npmRoot,'node_modules',name,'package.json'),'utf8')).version;
  if(actual!==want)throw Error(`Expected ${name} ${want}, found ${actual}`);
}
const entries={
  chart:"import Chart from 'chart.js/auto'; export default Chart; export {BasicPlatform} from 'chart.js';",
  highlight:"import hljs from 'highlight.js'; export default hljs;",
  katex:"import katex from 'katex'; export default katex;"
};
const entryPlugin={
  name:'local-viewer-entry',
  setup(plugin){
    plugin.onResolve({filter:/^pb740:/},args=>({path:args.path.slice(6),namespace:'pb740-entry'}));
    plugin.onLoad({filter:/.*/,namespace:'pb740-entry'},args=>({contents:entries[args.path],loader:'js',resolveDir:npmRoot}));
  }
};
const outdir=join(engine,'resources','render-libs'),virtualOut=join(outdir,'modules');
await mkdir(outdir,{recursive:true});
const result=await build({
  entryPoints:Object.fromEntries(Object.keys(entries).map(k=>[k,'pb740:'+k])),
  plugins:[entryPlugin],bundle:true,minify:true,splitting:true,format:'esm',target:['es2022'],
  platform:'browser',outdir:virtualOut,entryNames:'[name]',chunkNames:'chunks/[name]-[hash]',
  legalComments:'eof',metafile:true,write:false
});
for(const [name,output] of Object.entries(result.metafile.outputs))
  for(const imports of output.imports)
    if(imports.external)throw Error(`Unresolved external module in ${name}: ${imports.path}`);
const files=result.outputFiles.map(f=>{
  const name=relative(virtualOut,f.path).replaceAll('\\','/');
  if(!/^[a-zA-Z0-9_.@/-]+\.js$/.test(name)||name.split('/').some(x=>!x||x==='.'||x==='..'))throw Error(`Invalid module name ${name}`);
  return {name,data:Buffer.from(f.contents)};
}).sort((a,b)=>a.name.localeCompare(b.name,'en'));
for(const name of Object.keys(entries))if(!files.some(f=>f.name===name+'.js'))throw Error(`Missing entry ${name}`);
if(files.length>256)throw Error('Default JS module registry count exceeded');
const u32=n=>{const b=Buffer.alloc(4);b.writeUInt32LE(n);return b};
const sha=data=>createHash('sha256').update(data).digest('hex');
const chunks=[Buffer.from('PBMOD01\n'),u32(files.length)];
for(const {name,data} of files){
  const filename=Buffer.from(name,'ascii');
  if(filename.length>1024||!data.length||data.length>4*1024*1024)throw Error(`Module limit: ${name}`);
  chunks.push(u32(filename.length),u32(data.length),filename,data);
}
const pack=Buffer.concat(chunks);
if(pack.length>16*1024*1024)throw Error('Default JS module registry byte limit exceeded');
const tmp=join(outdir,`libraries.pbm.tmp-${process.pid}`);
await writeFile(tmp,pack,{flag:'wx'});
await rename(tmp,join(outdir,'libraries.pbm'));

// Licenses are consolidated in the development/distribution root only.
const packages=new Set(Object.keys(pinned));
for(const input of Object.keys(result.metafile.inputs)){
  const names=[...input.replaceAll('\\','/').matchAll(/(?:^|\/)node_modules\/((?:@[^/]+\/)?[^/]+)/g)];
  if(names.length)packages.add(names.at(-1)[1]);
}
const deps=[],notices=[];
for(const name of [...packages].sort()){
  const dir=join(npmRoot,'node_modules',name);
  let info;try{info=JSON.parse(await readFile(join(dir,'package.json'),'utf8'));}catch{continue}
  deps.push({name,version:info.version,license:info.license??null});
  const licenses=(await readdir(dir)).filter(n=>/^(licen[cs]e|copying|notice)(\..*)?$/i.test(n)).sort();
  for(const license of licenses)notices.push(`\n==== ${name}@${info.version}: ${license} ====\n`+await readFile(join(dir,license),'utf8'));
}
await writeFile(join(outdir,'THIRD-PARTY-NOTICES.txt'),notices.join('\n'));
await writeFile(join(outdir,'manifest.json'),JSON.stringify({
  versions:pinned,bundler:`esbuild ${bundlerVersion}`,format:'PBMOD01',entries:Object.keys(entries).map(x=>x+'.js'),
  moduleCount:files.length,bytes:pack.length,sha256:sha(pack),dependencies:deps,
  modules:files.map(({name,data})=>({name,bytes:data.length,sha256:sha(data)}))
},null,2)+'\n');
console.log(`Viewer libraries: ${files.length} modules, ${pack.length} bytes, sha256=${sha(pack)}`);
