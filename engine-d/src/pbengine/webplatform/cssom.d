/// Shared local CSSOM facade, backed by the D CSS parser.
module pbengine.webplatform.cssom;

enum string cssOmGlue = q"JS
(() => {
 const native=globalThis.__pbCssOM;
 delete globalThis.__pbCssOM;
 const rules=new WeakMap();
 const parse=(text,one)=>{
   const output=native(one?'1':'0',String(text));
   return output.length?output.slice(0,-1).split('\0').map(cssText=>Object.freeze({cssText})):[];
 };
 class CSSStyleSheet {
   constructor(){rules.set(this,[])}
   get cssRules(){return Object.freeze(rules.get(this).slice())}
   insertRule(rule,index=0){
     const list=rules.get(this), i=Number(index)>>>0;
     if(i>list.length)throw RangeError('CSS rule index outside list');
     const parsed=parse(rule,true);
     if(parsed.length!==1)throw SyntaxError('Expected one CSS rule');
     list.splice(i,0,parsed[0]);return i;
   }
   deleteRule(index){
     const list=rules.get(this),i=Number(index)>>>0;
     if(i>=list.length)throw RangeError('CSS rule index outside list');
     list.splice(i,1);
   }
   replaceSync(source){rules.set(this,parse(source,false))}
 }
 Object.defineProperty(globalThis,'CSSStyleSheet',{value:CSSStyleSheet,writable:true,configurable:true});
})()
JS";
