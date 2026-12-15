// JavaScript-facing wrapper fragment for prelude; native node data stays in D.
module pbengine.webdom.facade_prelude;

package enum string jsPrelude = q"PBJS
(() => {
'use strict';
const native = globalThis.__pbengineDOM;
delete globalThis.__pbengineDOM;
const call = (op,...args) => native(op,...args.map(String));
const htmlNS='http://www.w3.org/1999/xhtml', svgNS='http://www.w3.org/2000/svg';
const token={}, ids=new WeakMap(), wrappers=new Map();
const id = node => {
    let i=ids.get(node);
    if (i===undefined) throw new TypeError('Expected a D DOM node');
    return i;
};
const nodeList = list => {
    Object.defineProperty(list,'item',{value:i=>list[i]??null});
    return list;
};
const nodes = text => nodeList(text ? text.split(',').map(x=>wrap(Number(x))) : []);
const attrValue = text => text[0]==='+' ? text.slice(1) : null;
function wrap(i) {
    if (!i) return null;
    if (wrappers.has(i)) return wrappers.get(i);
    const kind=Number(call('kind',i));
    let ctor=Node;
    if (kind===1) {
        const ns=call('ns',i), tag=call('name',i);
        ctor=ns===svgNS ? (tag==='svg'?SVGSVGElement:SVGGraphicsElement) :
            ns===htmlNS ? (tag==='canvas' ? HTMLCanvasElement : tag==='template' ? HTMLTemplateElement : HTMLElement) : Element;
    } else if(kind===3) ctor=Text;
    else if(kind===8) ctor=Comment;
    else if(kind===9) ctor=Document;
    else if(kind===10) ctor=DocumentType;
    else if(kind===11) ctor=DocumentFragment;
    const obj=new ctor(token,i);
    wrappers.set(i,obj);
    return obj;
}
function propNode(node,op) { return wrap(Number(call(op,id(node)))); }

PBJS";
