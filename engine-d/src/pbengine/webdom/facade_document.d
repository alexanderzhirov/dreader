// JavaScript-facing wrapper fragment for document; native node data stays in D.
module pbengine.webdom.facade_document;

package enum string jsDocument = q"PBJS
const descendants = node => nodes(call('nodes',id(node))).filter(n=>n.nodeType===1);
const byTag=(root,tag)=>nodeList(descendants(root).filter(el=>tag==='*'||(el.namespaceURI===htmlNS?el.localName===String(tag).toLowerCase():el.localName===String(tag))));
const byTagNS=(root,ns,tag)=>nodeList(descendants(root).filter(el=>(ns==='*'||el.namespaceURI===ns)&&(tag==='*'||tag===el.localName)));
const byClass=(root,s)=>nodeList(descendants(root).filter(el=>String(s).split(/\s+/).filter(Boolean).every(c=>el.classList.contains(c))));
class Document extends Node {
    get documentElement(){return this.childNodes.find(n=>n.nodeType===1)??null;}
    get defaultView(){return globalThis;}
    get head(){return this.getElementsByTagName('head')[0]??null;}
    get body(){return this.getElementsByTagName('body')[0]??null;}
    get contentType(){return call('data',id(this))||'text/html';}
    get readyState(){return 'complete';}
    createElement(name){return wrap(Number(call('createElement',id(this),htmlNS,String(name))));}
    createElementNS(ns,name){return wrap(Number(call('createElement',id(this),ns==null?'':String(ns),String(name))));}
    createTextNode(value){return wrap(Number(call('createText',id(this),String(value))));}
    createComment(value){return wrap(Number(call('createComment',id(this),String(value))));}
    createDocumentFragment(){return wrap(Number(call('createFragment',id(this),'')));}
    importNode(node,deep=false){return wrap(Number(call('import',id(node),id(this),deep?1:0)));}
    adoptNode(node){call('adopt',id(node),id(this));return node;}
    get implementation(){return implementation;}
    getElementById(name){return wrap(Number(call('idQuery',id(this),String(name))));}
    querySelector(s){return wrap(Number(call('query',id(this),String(s))));}
    querySelectorAll(s){return nodes(call('queryAll',id(this),String(s)));}
    getElementsByTagName(s){return byTag(this,s);}
    getElementsByTagNameNS(ns,s){return byTagNS(this,ns,s);}
    getElementsByClassName(s){return byClass(this,s);}
    createNodeIterator(root,whatToShow=0xffffffff,filter=null) {return new NodeIterator(root,whatToShow,filter);}
}
class HTMLTemplateElement extends HTMLElement {
    get content(){return wrap(Number(call('templateContent',id(this))));}
    get innerHTML(){return call('inner',id(this.content));}
    set innerHTML(v){call('setInner',id(this.content),String(v));}
}
class DOMImplementation {
    createHTMLDocument(title=''){return wrap(Number(call('createHtmlDoc',String(title))));}
    createDocument(ns,name,doctype=null){
        if(doctype!==null)throw new TypeError('DocumentType transfer is not supported');
        return wrap(Number(call('createXmlDoc',ns==null?'':String(ns),String(name||''))));
    }
}
const implementation=new DOMImplementation();
class DOMParser {
    parseFromString(source,type){
        if(type!=='text/html')throw new TypeError('Only local HTML fragment parsing is supported by DOMParser');
        return wrap(Number(call('parseHtmlDoc',String(source))));
    }
}
class DocumentFragment extends Node {
    get children(){return nodeList(this.childNodes.filter(n=>n.nodeType===1));}
    get firstElementChild(){return this.children[0]??null;}
    append(...items){for(const item of items)this.appendChild(convert(item,this.ownerDocument));}
    prepend(...items){const first=this.firstChild;for(const item of items)this.insertBefore(convert(item,this.ownerDocument),first);}
    replaceChildren(...items){for(const c of this.childNodes)this.removeChild(c);this.append(...items);}
    querySelector(s){return wrap(Number(call('query',id(this),String(s))));}
    querySelectorAll(s){return nodes(call('queryAll',id(this),String(s)));}
}
const NodeFilter = Object.freeze({FILTER_ACCEPT:1,FILTER_REJECT:2,FILTER_SKIP:3,
    SHOW_ALL:0xffffffff,SHOW_ELEMENT:1,SHOW_ATTRIBUTE:2,SHOW_TEXT:4,SHOW_COMMENT:128,
    SHOW_DOCUMENT:256,SHOW_DOCUMENT_TYPE:512,SHOW_DOCUMENT_FRAGMENT:1024});
class NodeIterator {
    constructor(root,whatToShow,filter){this.root=root;this.whatToShow=whatToShow;this.filter=filter;this.referenceNode=root;this.started=false;}
    nextNode(){
        const root=this.root;
        let node=this.referenceNode;
        const advance=n=>{
            if(n.firstChild)return n.firstChild;
            while(n&&n!==root){if(n.nextSibling)return n.nextSibling;n=n.parentNode;}
            return null;
        };
        if(this.started)node=advance(node);
        this.started=true;
        while(node){
            this.referenceNode=node;
            if((this.whatToShow & (1<<(node.nodeType-1)))!==0 &&
                (this.filter===null||(typeof this.filter==='function'?this.filter(node):this.filter.acceptNode(node))===1))return node;
            node=advance(node);
        }
        return null;
    }
}
class XMLSerializer {
    serializeToString(node){return call('xml',id(node));}
}
const document=wrap(Number(call('root')));
const getComputedStyle=(el,pseudo=null)=>{id(el);if(pseudo)throw new TypeError('Pseudo-element styles unsupported');return styleWrapper(el,true);};
Object.assign(globalThis,{window:globalThis,self:globalThis,document,
    EventTarget,Event,CustomEvent,
    addEventListener:(type,callback,options)=>addListener(globalThis,type,callback,options),
    removeEventListener:(type,callback,options)=>removeListener(globalThis,type,callback,options),
    dispatchEvent:event=>dispatchOn(globalThis,event),Node,Element,HTMLElement,HTMLCanvasElement,HTMLTemplateElement,SVGElement,SVGGraphicsElement,SVGSVGElement,
    CharacterData,Text,Comment,Attr,Document,DocumentFragment,DocumentType,DOMTokenList,CSSStyleDeclaration,
    DOMRect,DOMMatrix,DOMPoint,DOMImplementation,DOMParser,NodeFilter,NodeIterator,XMLSerializer,getComputedStyle});
})()
PBJS";
