// JavaScript-facing wrapper fragment for elements; native node data stays in D.
module pbengine.webdom.facade_elements;

package enum string jsElements = q"PBJS
const styles=new WeakMap(), classes=new WeakMap();
class Element extends Node {
    get namespaceURI(){return call('ns',id(this))||null;}
    get localName(){return call('name',id(this)).split(':').pop();}
    get tagName(){const n=call('name',id(this));return this.namespaceURI===htmlNS?n.toUpperCase():n;}
    get prefix(){const n=call('name',id(this)),i=n.indexOf(':');return i<0?null:n.slice(0,i);}
    get children(){return nodeList(this.childNodes.filter(n=>n.nodeType===1));}
    get childElementCount(){return this.children.length;}
    get firstElementChild(){return this.children[0]??null;}
    get lastElementChild(){return this.children.at(-1)??null;}
    get nextElementSibling(){for(let n=this.nextSibling;n;n=n.nextSibling)if(n.nodeType===1)return n;return null;}
    get previousElementSibling(){for(let n=this.previousSibling;n;n=n.previousSibling)if(n.nodeType===1)return n;return null;}
    get id(){return this.getAttribute('id')||'';}
    set id(v){this.setAttribute('id',v);}
    get className(){return this.getAttribute('class')||'';}
    set className(v){this.setAttribute('class',v);}
    get classList(){if(!classes.has(this))classes.set(this,new DOMTokenList(this));return classes.get(this);}
    get style(){if(!styles.has(this))styles.set(this,styleWrapper(this,false));return styles.get(this);}
    get attributes(){return attrList(this);}
    getAttributeNames(){return this.attributes.map(a=>a.name);}
    getAttribute(name){return attrValue(call('attr',id(this),String(name)));}
    getAttributeNS(ns,name){return attrValue(call('attrNS',id(this),ns==null?'':String(ns),String(name)));}
    hasAttribute(name){return this.getAttribute(name)!==null;}
    hasAttributeNS(ns,name){return this.getAttributeNS(ns,name)!==null;}
    hasAttributes(){return this.attributes.length!==0;}
    setAttribute(name,value){call('setAttr',id(this),String(name),String(value));}
    setAttributeNS(ns,name,value){call('setAttrNS',id(this),ns==null?'':String(ns),String(name),String(value));}
    removeAttribute(name){call('removeAttr',id(this),String(name));}
    removeAttributeNS(ns,name){call('removeAttrNS',id(this),ns==null?'':String(ns),String(name));}
    getAttributeNode(name){return this.attributes.getNamedItem(name);}
    removeAttributeNode(a){if(a.ownerElement!==this||!this.hasAttribute(a.name))throw new TypeError('Unknown attribute');this.removeAttribute(a.name);return a;}
    toggleAttribute(name,force){const add=force===undefined?!this.hasAttribute(name):!!force;if(add&&!this.hasAttribute(name))this.setAttribute(name,'');if(!add)this.removeAttribute(name);return add;}
    querySelector(s){return wrap(Number(call('query',id(this),String(s))));}
    querySelectorAll(s){return nodes(call('queryAll',id(this),String(s)));}
    matches(s){return !!call('matches',id(this),String(s));}
    closest(s){for(let n=this;n;n=n.parentElement)if(n.matches(s))return n;return null;}
    getElementsByTagName(s){return byTag(this,s);}
    getElementsByTagNameNS(ns,s){return byTagNS(this,ns,s);}
    getElementsByClassName(s){return byClass(this,s);}
    get innerHTML(){return call('inner',id(this));}
    set innerHTML(v){call('setInner',id(this),String(v));}
    get outerHTML(){return call('outer',id(this));}
    get innerText(){return this.textContent;}
    set innerText(v){this.textContent=v;}
    append(...values){for(const v of values)this.appendChild(convert(v,this.ownerDocument));}
    prepend(...values){const first=this.firstChild;for(const v of values)this.insertBefore(convert(v,this.ownerDocument),first);}
    replaceChildren(...values){for(const c of this.childNodes)this.removeChild(c);this.append(...values);}
    before(...values){const p=this.parentNode;if(p)for(const v of values)p.insertBefore(convert(v,this.ownerDocument),this);}
    after(...values){const p=this.parentNode,next=this.nextSibling;if(p)for(const v of values)p.insertBefore(convert(v,this.ownerDocument),next);}
    remove(){call('remove',id(this));}
    getBoundingClientRect(){return new DOMRect(...call('rect',id(this)).split(',').map(Number));}
    getClientRects(){return nodeList([this.getBoundingClientRect()]);}
    get clientWidth(){return Math.round(this.getBoundingClientRect().width);}
    get clientHeight(){return Math.round(this.getBoundingClientRect().height);}
}
class HTMLElement extends Element {
    get offsetWidth(){return Math.round(this.getBoundingClientRect().width);}
    get offsetHeight(){return Math.round(this.getBoundingClientRect().height);}
}
let canvasFactory=null;
globalThis.__pbengineInstallCanvas=f=>{
    if(typeof f!=='function')throw new TypeError('Expected local canvas factory');
    canvasFactory=f;
    delete globalThis.__pbengineInstallCanvas;
};
class HTMLCanvasElement extends HTMLElement {
    canvasDimension(name,fallback){
        const raw=this.getAttribute(name);
        if(raw===null||!/^\s*\d+\s*$/.test(raw))return fallback;
        const n=Number(raw);
        return n<=0xffffffff?n:fallback;
    }
    get width(){return this.canvasDimension('width',300);}
    set width(v){this.setAttribute('width',Number(v)>>>0);}
    get height(){return this.canvasDimension('height',150);}
    set height(v){this.setAttribute('height',Number(v)>>>0);}
    setAttribute(name,value){
        super.setAttribute(name,value);
        if(canvasFactory&&(String(name).toLowerCase()==='width'||String(name).toLowerCase()==='height'))
            canvasFactory(id(this),this,'resize');
    }
    removeAttribute(name){
        const existed=this.hasAttribute(name);
        super.removeAttribute(name);
        if(existed&&canvasFactory&&(String(name).toLowerCase()==='width'||String(name).toLowerCase()==='height'))
            canvasFactory(id(this),this,'resize');
    }
    getContext(type){
        if(type!=='2d')return null;
        if(canvasFactory===null)throw new TypeError('Canvas2D renderer is not attached');
        return canvasFactory(id(this),this,'get');
    }
}
PBJS";
