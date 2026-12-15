/* Local, synchronous WHATWG UTF-8 and base64 utilities. No I/O privileges. */
(() => {
  const replacement = 0xfffd;
  function scalar(s, i) {
    let c=s.charCodeAt(i), n=1;
    if(c>=0xd800&&c<=0xdbff&&i+1<s.length) {
      const lo=s.charCodeAt(i+1);
      if(lo>=0xdc00&&lo<=0xdfff){c=0x10000+((c-0xd800)<<10)+(lo-0xdc00); n=2;}
      else c=replacement;
    } else if(c>=0xd800&&c<=0xdfff)c=replacement;
    return [c,n];
  }
  function scalarBytes(c) {
    if(c<0x80)return [c];
    if(c<0x800)return [0xc0|(c>>6),0x80|(c&63)];
    if(c<0x10000)return [0xe0|(c>>12),0x80|((c>>6)&63),0x80|(c&63)];
    return [0xf0|(c>>18),0x80|((c>>12)&63),0x80|((c>>6)&63),0x80|(c&63)];
  }
  class TextEncoder {
    get encoding(){return 'utf-8'}
    encode(value='') {
      const s=String(value);
      const dest=new Uint8Array(s.length*3);
      const {written}=this.encodeInto(s,dest);
      return dest.slice(0,written);
    }
    encodeInto(value,dest) {
      if(!(dest instanceof Uint8Array))throw TypeError('Expected Uint8Array');
      const s=String(value); let read=0,written=0;
      while(read<s.length) {
        const [c,n]=scalar(s,read), b=scalarBytes(c);
        if(written+b.length>dest.length)break;
        dest.set(b,written); written+=b.length; read+=n;
      }
      return {read,written};
    }
  }
  class TextDecoder {
    constructor(label='utf-8',options={}) {
      const name=String(label).trim().toLowerCase();
      if(!['utf-8','utf8','unicode-1-1-utf-8','unicode11utf8','unicode20utf8','x-unicode20utf8'].includes(name))
        throw RangeError('Only UTF-8 decoding is supported');
      this.fatal=!!options.fatal; this.ignoreBOM=!!options.ignoreBOM;
      this._pending=new Uint8Array(); this._bom=false;
    }
    get encoding(){return 'utf-8'}
    decode(input,options={}) {
      let bytes;
      if(input===undefined)bytes=new Uint8Array();
      else if(ArrayBuffer.isView(input))bytes=new Uint8Array(input.buffer,input.byteOffset,input.byteLength);
      else if(input instanceof ArrayBuffer)bytes=new Uint8Array(input);
      else throw TypeError('Expected BufferSource');
      if(this._pending.length) {
        const both=new Uint8Array(this._pending.length+bytes.length);
        both.set(this._pending);both.set(bytes,this._pending.length);bytes=both;
      }
      this._pending=new Uint8Array(); let out='';
      const error=()=>{if(this.fatal)throw TypeError('Invalid UTF-8');emit(replacement)};
      const emit=c=>{
        if(!this._bom){this._bom=true;if(!this.ignoreBOM&&c===0xfeff)return}
        out+=String.fromCodePoint(c);
      };
      for(let i=0;i<bytes.length;){
        const a=bytes[i];
        if(a<0x80){emit(a);++i;continue;}
        const n=a>=0xc2&&a<=0xdf?2:a>=0xe0&&a<=0xef?3:a>=0xf0&&a<=0xf4?4:0;
        if(!n){error();++i;continue;}
        let c=a&((1<<(7-n))-1),j=1;
        while(j<n&&i+j<bytes.length) {
          const b=bytes[i+j];
          if((b&0xc0)!==0x80 || (j===1 && ((a===0xe0&&b<0xa0)||(a===0xed&&b>=0xa0)||(a===0xf0&&b<0x90)||(a===0xf4&&b>=0x90))))break;
          c=(c<<6)|(b&63);++j;
        }
        if(j===n){emit(c);i+=n;continue;}
        if(i+j===bytes.length && options.stream){this._pending=bytes.slice(i);break;}
        error();i+=j;
      }
      if(!options.stream){this._pending=new Uint8Array();this._bom=false;}
      return out;
    }
  }
  const alphabet='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  function btoa(value) {
    const s=String(value); let out='';
    for(let i=0;i<s.length;i+=3) {
      const a=s.charCodeAt(i),b=i+1<s.length?s.charCodeAt(i+1):0,c=i+2<s.length?s.charCodeAt(i+2):0;
      if(a>255||b>255||c>255)throw TypeError('Base64 source must be Latin-1');
      out+=alphabet[a>>2]+alphabet[((a&3)<<4)|(b>>4)]+(i+1<s.length?alphabet[((b&15)<<2)|(c>>6)]:'=')+(i+2<s.length?alphabet[c&63]:'=');
    }
    return out;
  }
  function atob(value) {
    let s=String(value).replace(/[\t\n\f\r ]/g,'');
    if(s.length%4===0)s=s.replace(/={1,2}$/,'');
    if(s.length%4===1||/[^A-Za-z0-9+/]/.test(s))throw TypeError('Invalid base64');
    let out='',bits=0,acc=0;
    for(const c of s){acc=(acc<<6)|alphabet.indexOf(c);bits+=6;if(bits>=8){bits-=8;out+=String.fromCharCode((acc>>bits)&255);}}
    return out;
  }
  function escapeCss(value) {
    const s=String(value);let out='';
    for(let i=0;i<s.length;i++){
      const c=s.charCodeAt(i),ch=s[i];
      if(c===0){out+='\ufffd';continue;}
      if((c>=1&&c<=31)||c===127||(i===0&&c>=48&&c<=57)||(i===1&&s[0]==='-'&&c>=48&&c<=57)){
        out+='\\'+c.toString(16)+' ';continue;
      }
      if(i===0&&s.length===1&&ch==='-'){out+='\\-';continue;}
      if(c>=128||ch==='-'||ch==='_'||(c>=48&&c<=57)||(c>=65&&c<=90)||(c>=97&&c<=122)){out+=ch;continue;}
      out+='\\'+ch;
    }
    return out;
  }
  Object.defineProperties(globalThis,{
    TextEncoder:{value:TextEncoder,writable:true,configurable:true},
    TextDecoder:{value:TextDecoder,writable:true,configurable:true},
    btoa:{value:btoa,writable:true,configurable:true},
    atob:{value:atob,writable:true,configurable:true},
    CSS:{value:Object.freeze({escape:escapeCss}),configurable:true}
  });
})();
