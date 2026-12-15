// JavaScript-facing wrapper fragment for style; native node data stays in D.
module pbengine.webdom.facade_style;

package enum string jsStyle = q"PBJS
class Attr {
    constructor(element,name,ns) {
        this.ownerElement=element;this.name=name;this.namespaceURI=ns||null;
    }
    get nodeName(){return this.name;}
    get nodeType(){return 2;}
    get localName(){return this.name.split(':').pop();}
    get prefix(){const i=this.name.indexOf(':');return i<0?null:this.name.slice(0,i);}
    get value(){return this.ownerElement.getAttribute(this.name);}
    set value(v){this.ownerElement.setAttribute(this.name,v);}
    get nodeValue(){return this.value;}
    set nodeValue(v){this.value=v;}
    get textContent(){return this.value;}
}
function attrList(el) {
    const result=[];
    const raw=call('attrs',id(el));
    if(raw) {
        const parts=raw.split('\0');
        for(let i=0;i+1<parts.length;i+=2) result.push(new Attr(el,parts[i],parts[i+1]));
    }
    Object.defineProperties(result,{
        item:{value:i=>result[i]??null},
        getNamedItem:{value:name=>result.find(x=>x.name===name)??null},
        getNamedItemNS:{value:(ns,local)=>result.find(x=>x.namespaceURI===ns&&x.localName===local)??null}
    });
    return result;
}
class DOMTokenList {
    constructor(el){this.element=el;}
    get value(){return this.element.getAttribute('class')||'';}
    set value(v){this.element.setAttribute('class',String(v));}
    list(){return [...new Set(this.value.split(/[\t\n\f\r ]+/).filter(Boolean))];}
    get length(){return this.list().length;}
    item(i){return this.list()[i]??null;}
    [Symbol.iterator](){return this.list()[Symbol.iterator]();}
    toString(){return this.value;}
    forEach(fn,arg){this.list().forEach((v,i)=>fn.call(arg,v,i,this));}
    contains(token){return this.list().includes(String(token));}
    check(tokens){return tokens.map(v=>{v=String(v);if(!v||/[\t\n\f\r ]/.test(v))throw new TypeError('Invalid DOM token');return v;});}
    add(...values){this.value=[...new Set([...this.list(),...this.check(values)])].join(' ');}
    remove(...values){const t=this.check(values);this.value=this.list().filter(v=>!t.includes(v)).join(' ');}
    toggle(value,force){const [v]=this.check([value]);const has=this.contains(v);const add=force===undefined?!has:!!force;if(add&&!has)this.add(v);if(!add&&has)this.remove(v);return add;}
    replace(oldToken,newToken){const [a,b]=this.check([oldToken,newToken]);let list=this.list();const i=list.indexOf(a);if(i<0)return false;list[i]=b;this.value=[...new Set(list)].join(' ');return true;}
}
const cssName = name => name.startsWith('--')?name:name.replace(/[A-Z]/g,c=>'-'+c.toLowerCase());
class CSSStyleDeclaration {
    constructor(el,computed=false){this.element=el;this.computed=computed;}
    get cssText(){if(this.computed)return '';return this.element.getAttribute('style')||'';}
    set cssText(value){if(this.computed)throw new TypeError('Computed style is read-only');this.element.setAttribute('style',String(value));}
    getPropertyValue(key){return call(this.computed?'computed':'styleGet',id(this.element),String(key));}
    getPropertyPriority(key){return this.computed?'':call('stylePriority',id(this.element),String(key));}
    setProperty(key,value,priority='') {if(this.computed)throw new TypeError('Computed style is read-only');call('styleSet',id(this.element),String(key),value==null?'':String(value),priority==null?'':String(priority));}
    removeProperty(key){const previous=this.getPropertyValue(key);this.setProperty(key,'');return previous;}
    get length(){if(this.computed)throw new TypeError('Computed style enumeration unsupported');return this.names().length;}
    names(){const s=call('styleNames',id(this.element));return s?s.slice(0,-1).split('\0'):[];}
    item(i){return this.names()[i]||'';}
}
function styleWrapper(el,computed) {
    return new Proxy(new CSSStyleDeclaration(el,computed),{
        get(t,k,r){if(typeof k==='symbol'||k in t)return Reflect.get(t,k,r);if(/^\d+$/.test(k))return t.item(+k);return t.getPropertyValue(cssName(k));},
        set(t,k,v,r){if(k in t)return Reflect.set(t,k,v,r);t.setProperty(cssName(k),v);return true;}
    });
}
PBJS";
