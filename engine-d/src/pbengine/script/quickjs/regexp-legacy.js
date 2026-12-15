/* Legacy RegExp match statics still used by upstream RoughJS path parsing.
 * Maintain actual state from genuine QuickJS RegExp executions.
 *
 * Also an exactly equivalent fast path for start-anchored patterns: QuickJS
 * tries every start position even when a non-multiline `^` makes any match
 * after position 0 impossible. Mermaid's jison lexers test such rules
 * against the whole remaining input for every token. A pattern that begins
 * with `^` and has no top-level alternation (no `m`, `g`, `y` or `v` flag)
 * runs as a cached sticky copy at lastIndex 0, which yields the identical
 * result. This wrapper itself uses no RegExp: it is the RegExp exec path. */
(() => {
  if(Object.getOwnPropertyDescriptor(RegExp,'$1'))return;
  const original=RegExp.prototype.exec;
  const sourceOf=Object.getOwnPropertyDescriptor(RegExp.prototype,'source').get;
  const flagsOf=Object.getOwnPropertyDescriptor(RegExp.prototype,'flags').get;
  const startAnchored=source=>{
    if(source.charCodeAt(0)!==94)return false;  // ^
    let depth=0,inClass=false;
    for(let i=1;i<source.length;i++){
      const c=source.charCodeAt(i);
      if(c===92){i++;continue;}                  // \ escapes one unit
      if(inClass){if(c===93)inClass=false;continue;}
      if(c===91)inClass=true;                    // [
      else if(c===40)depth++;                    // (
      else if(c===41)depth--;                    // )
      else if(c===124&&depth===0)return false;   // top-level |
    }
    return true;
  };
  const eligible=flags=>!(flags.includes('g')||flags.includes('m')||
    flags.includes('y')||flags.includes('v'));
  const sticky=new WeakMap();
  const fastCopy=re=>{
    let source,flags;
    try{source=Reflect.apply(sourceOf,re,[]);flags=Reflect.apply(flagsOf,re,[]);}
    catch(error){return null;}                   // not a RegExp: general path
    const known=sticky.get(re);
    if(known!==undefined&&known.source===source&&known.flags===flags)return known.copy;
    const copy=eligible(flags)&&startAnchored(source)?new RegExp(source,flags+'y'):null;
    sticky.set(re,{source,flags,copy});
    return copy;
  };
  let input='',subject='',lastMatch='',lastParen='',matchIndex=0;
  const captures=Array(9).fill('');
  Object.defineProperty(RegExp.prototype,'exec',{
    configurable:true,writable:true,
    value:function exec(value){
      const source=String(value);
      const copy=this!==null&&typeof this==='object'?fastCopy(this):null;
      let result;
      if(copy!==null){copy.lastIndex=0;result=Reflect.apply(original,copy,[source]);}
      else result=Reflect.apply(original,this,[source]);
      if(result!==null){
        // Left and right context are sliced from the subject only when read.
        input=subject=source;lastMatch=String(result[0]);lastParen='';matchIndex=result.index;
        for(let i=1;i<=9;i++)captures[i-1]=result[i]===undefined?'':String(result[i]);
        for(let i=result.length-1;i>=1;i--)if(result[i]!==undefined){lastParen=String(result[i]);break;}
      }
      return result;
    }
  });
  const prop=(name,get,set)=>Object.defineProperty(RegExp,name,{get,set,configurable:true});
  for(let i=1;i<=9;i++)prop('$'+i,()=>captures[i-1]);
  for(const name of ['input','$_'])prop(name,()=>input,v=>{input=String(v)});
  for(const name of ['lastMatch','$&'])prop(name,()=>lastMatch);
  for(const name of ['lastParen','$+'])prop(name,()=>lastParen);
  for(const name of ['leftContext','$`'])prop(name,()=>subject.slice(0,matchIndex));
  for(const name of ['rightContext',"$'"])prop(name,()=>subject.slice(matchIndex+lastMatch.length));
})();
