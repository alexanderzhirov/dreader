// JavaScript-facing wrapper fragment for nodes; native node data stays in D.
module pbengine.webdom.facade_nodes;

package enum string jsNodes = q"PBJS
class Node extends EventTarget {
    constructor(t,i) {
        super();
        if(t!==token) throw new TypeError('Illegal DOM constructor');
        ids.set(this,i);
    }
    get nodeType() { return Number(call('kind',id(this))); }
    get nodeName() {
        const kind=this.nodeType;
        if (kind===1) return this.tagName;
        if (kind===3) return '#text';
        if (kind===8) return '#comment';
        if (kind===9) return '#document';
        if (kind===11) return '#document-fragment';
        return call('data',id(this));
    }
    get parentNode() { return propNode(this,'parent'); }
    get parentElement() { const p=this.parentNode; return p?.nodeType===1?p:null; }
    get firstChild() { return propNode(this,'first'); }
    get lastChild() { return propNode(this,'last'); }
    get nextSibling() { return propNode(this,'next'); }
    get previousSibling() { return propNode(this,'prev'); }
    get childNodes() { return nodes(call('children',id(this))); }
    get ownerDocument() { return this.nodeType===9 ? null : propNode(this,'doc'); }
    get textContent() {
        return this.nodeType===9 || this.nodeType===10 ? null : call('text',id(this));
    }
    set textContent(value) {
        if(this.nodeType!==9 && this.nodeType!==10) call('setText',id(this),value==null?'':String(value));
    }
    get nodeValue() {
        return this.nodeType===3||this.nodeType===8 ? call('data',id(this)) : null;
    }
    set nodeValue(value) {
        if(this.nodeType===3||this.nodeType===8) call('setText',id(this),value==null?'':String(value));
    }
    appendChild(child) { call('insert',id(this),id(child),0); return child; }
    insertBefore(child,before) { call('insert',id(this),id(child),before==null?0:id(before)); return child; }
    removeChild(child) { call('removeChild',id(this),id(child)); return child; }
    replaceChild(child,old) {
        if(child===old) return old;
        this.insertBefore(child,old); this.removeChild(old); return old;
    }
    cloneNode(deep=false) { return wrap(Number(call('clone',id(this),deep?1:0))); }
    hasChildNodes() { return this.firstChild!==null; }
    isSameNode(other) { return this===other; }
    isEqualNode(other) { return other instanceof Node && new XMLSerializer().serializeToString(this)===new XMLSerializer().serializeToString(other); }
    contains(other) {
        if(other==null) return false;
        for(let p=other;p;p=p.parentNode) if(p===this) return true;
        return false;
    }
    getRootNode() { let p=this; while(p.parentNode)p=p.parentNode; return p; }
    get isConnected() {return this.getRootNode()===document;}
    compareDocumentPosition(other) {
        id(other);
        if(this===other)return 0;
        if(this.contains(other))return 4|16;
        if(other.contains(this))return 2|8;
        const root=this.getRootNode();
        if(root!==other.getRootNode())return 1|32|(id(this)<id(other)?4:2);
        const order=nodes(call('nodes',id(root)));
        return order.indexOf(this)<order.indexOf(other)?4:2;
    }
    normalize() {
        for(let child=this.firstChild;child;) {
            if(child.nodeType===3) {
                while(child.nextSibling?.nodeType===3) {
                    const next=child.nextSibling;
                    child.nodeValue+=next.nodeValue; this.removeChild(next);
                }
                if(!child.nodeValue){const next=child.nextSibling;this.removeChild(child);child=next;continue;}
            } else child.normalize();
            child=child.nextSibling;
        }
    }
}
for(const [name,val] of Object.entries({
    ELEMENT_NODE:1,ATTRIBUTE_NODE:2,TEXT_NODE:3,CDATA_SECTION_NODE:4,
    ENTITY_REFERENCE_NODE:5,ENTITY_NODE:6,PROCESSING_INSTRUCTION_NODE:7,
    COMMENT_NODE:8,DOCUMENT_NODE:9,DOCUMENT_TYPE_NODE:10,DOCUMENT_FRAGMENT_NODE:11,
    DOCUMENT_POSITION_DISCONNECTED:1,DOCUMENT_POSITION_PRECEDING:2,DOCUMENT_POSITION_FOLLOWING:4,
    DOCUMENT_POSITION_CONTAINS:8,DOCUMENT_POSITION_CONTAINED_BY:16,DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC:32
})) {
    Object.defineProperty(Node,name,{value:val});
    Object.defineProperty(Node.prototype,name,{value:val});
}
function convert(value,doc) { return value instanceof Node ? value : doc.createTextNode(String(value)); }
class CharacterData extends Node {
    get data(){return call('data',id(this));}
    set data(v){this.nodeValue=String(v);}
    get length(){return this.data.length;}
    appendData(v){this.data+=String(v);}
    substringData(offset,count){return this.data.substring(offset,offset+count);}
    remove(){call('remove',id(this));}
}
class Text extends CharacterData {}
class Comment extends CharacterData {}
class DocumentType extends Node {
    get name(){return call('data',id(this));}
}
PBJS";
