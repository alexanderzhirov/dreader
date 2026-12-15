/* Legacy RegExp match statics still used by upstream RoughJS path parsing.
 * Maintain actual state from genuine QuickJS RegExp executions. */
(() => {
  if(Object.getOwnPropertyDescriptor(RegExp,'$1'))return;
  const original=RegExp.prototype.exec;
  let input='',lastMatch='',lastParen='',left='',right='',captures=Array(9).fill('');
  Object.defineProperty(RegExp.prototype,'exec',{
    configurable:true,writable:true,
    value:function(value){
      const source=String(value);
      const result=Reflect.apply(original,this,[source]);
      if(result!==null){
        input=source;lastMatch=String(result[0]);lastParen='';
        left=source.slice(0,result.index);
        right=source.slice(result.index+lastMatch.length);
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
  for(const name of ['leftContext','$`'])prop(name,()=>left);
  for(const name of ['rightContext',"$'"])prop(name,()=>right);
})();
