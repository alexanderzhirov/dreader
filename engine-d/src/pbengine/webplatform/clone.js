/* Local structured data clone for the ECMAScript realm. This supports the
 * data types used by Mermaid graph/config objects; transfers and host
 * objects are explicitly rejected instead of losing data silently. */
(() => {
  const cloneError=message=>{const error=new Error(message);error.name='DataCloneError';return error;};
  const own=Object.prototype.hasOwnProperty;
  const tag=Object.prototype.toString;
  function structuredClone(value,options={}) {
    const transfer=options?.transfer;
    if(transfer!==undefined && Array.from(transfer).length)
      throw cloneError('Transferable ownership is not supported by the local runtime');
    const seen=new Map();
    let count=0;
    function copy(v,depth) {
      if(depth>256||++count>1000000)throw cloneError('Structured clone traversal limit');
      if(v===null||v===undefined||['string','number','boolean','bigint'].includes(typeof v))return v;
      if(typeof v!=='object')throw cloneError('Value is not structured-cloneable');
      if(seen.has(v))return seen.get(v);
      if(typeof Node!=='undefined'&&v instanceof Node)throw cloneError('DOM nodes cannot be structured-cloned');
      if(v instanceof Promise||v instanceof WeakMap||v instanceof WeakSet)
        throw cloneError('Value is not structured-cloneable');
      if(v instanceof Date){const out=new Date(v.getTime());seen.set(v,out);return out;}
      if(v instanceof RegExp){const out=new RegExp(v.source,v.flags);seen.set(v,out);return out;}
      if(v instanceof ArrayBuffer){const out=v.slice(0);seen.set(v,out);return out;}
      if(ArrayBuffer.isView(v)){
        const buffer=copy(v.buffer,depth+1);
        let out;
        if(v instanceof DataView)out=new DataView(buffer,v.byteOffset,v.byteLength);
        else {
          const name=tag.call(v).slice(8,-1);
          const allowed=['Int8Array','Uint8Array','Uint8ClampedArray','Int16Array','Uint16Array','Int32Array','Uint32Array','Float16Array','Float32Array','Float64Array','BigInt64Array','BigUint64Array'];
          if(!allowed.includes(name)||typeof globalThis[name]!=='function')throw cloneError('Unsupported typed array');
          out=new globalThis[name](buffer,v.byteOffset,v.length);
        }
        seen.set(v,out);return out;
      }
      if(v instanceof Map){const out=new Map();seen.set(v,out);for(const [k,x] of v)out.set(copy(k,depth+1),copy(x,depth+1));return out;}
      if(v instanceof Set){const out=new Set();seen.set(v,out);for(const x of v)out.add(copy(x,depth+1));return out;}
      if(v instanceof Error){
        const errorTypes=[Error,TypeError,RangeError,ReferenceError,SyntaxError,URIError,EvalError];
        const ctor=errorTypes.find(c=>c.name===v.name)??Error;
        const out=new ctor(String(v.message));seen.set(v,out);
        if(own.call(v,'cause'))Object.defineProperty(out,'cause',{value:copy(v.cause,depth+1),writable:true,configurable:true});
        if(typeof v.stack==='string')out.stack=v.stack;
        return out;
      }
      const type=tag.call(v);
      if(type==='[object Boolean]'||type==='[object Number]'||type==='[object String]'||type==='[object BigInt]'){
        const out=Object(v.valueOf());seen.set(v,out);return out;
      }
      if(type!=='[object Object]'&&!Array.isArray(v))throw cloneError('Unsupported structured clone object type');
      const out=Array.isArray(v)?new Array(v.length):{};
      seen.set(v,out);
      for(const key of Object.keys(v))Object.defineProperty(out,key,{value:copy(v[key],depth+1),writable:true,enumerable:true,configurable:true});
      return out;
    }
    return copy(value,0);
  }
  Object.defineProperty(globalThis,'structuredClone',{value:structuredClone,configurable:true,writable:true});
})();
