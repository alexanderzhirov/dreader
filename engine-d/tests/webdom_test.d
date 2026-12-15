module webdom_test;
import pbengine.dom;
import pbengine.html : parseHtml, HtmlDiagnostic;
import pbengine.js : JsVm, JsResult, JsLimits;
import pbengine.webdom;
import pbengine.webdom.bridge : bindWebDom;
import core.stdc.stdio : printf;
import core.memory : GC;

private bool evaluate(JsVm vm,const(char)[] code,const(char)[] expected) nothrow @nogc {
    JsResult result;
    if (!vm.eval(code,result)) {
        printf("JS FAIL: %.*s\n", cast(int)vm.error.length,vm.error.ptr);
        return false;
    }
    if (!byteEqual(result.text,expected)) {
        printf("JS MISMATCH: %.*s expected %.*s\n",cast(int)result.text.length,result.text.ptr,
            cast(int)expected.length,expected.ptr);
        return false;
    }
    return true;
}

// Actual measurable test rect: width/height come from the element's DOM
// attributes rather than dummy geometry. The full renderer supplies bbox.
/// Boxes from the element's own width/height attributes.
private final class AttributeGeometry : GeometrySource {
    bool measure(const Document doc,NodeId id,GeometryKind kind,out GeometryRect r) nothrow {
        return attributeBox(doc,id,r);
    }
}
private bool attributeBox(const Document doc,NodeId id,out GeometryRect r) nothrow @nogc {
    if (!byteEqual(doc.name(id),"rect")) return false;
    uint width,height;
    foreach(c;doc.attribute(id,"width")) {if(c<'0'||c>'9')return false;width=width*10+c-'0';}
    foreach(c;doc.attribute(id,"height")) {if(c<'0'||c>'9')return false;height=height*10+c-'0';}
    r.width=width;r.height=height;
    return true;
}

int main() {
    Document doc;
    scope(exit) doc=null;
    HtmlDiagnostic issue;
    if (!parseHtml("<html><head><style>.diagram{color:red}.diagram > g{fill:black}</style></head><body><main id='paper'></main></body></html>",doc,issue)) return 1;
    auto vm = new JsVm;scope(exit) vm.close();
    if (!vm.open() || !bindWebDom(vm,doc,GeometryProvider.of(new AttributeGeometry))) {
        printf("bind failed: %.*s\n",cast(int)vm.error.length,vm.error.ptr);return 1;
    }
    if (!evaluate(vm,q"JS
const root=document.querySelector('#paper');
const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');
svg.id='generated';
svg.classList.add('diagram','second');
svg.classList.toggle('second',false);
svg.setAttribute('viewBox','0 0 120 80');
root.appendChild(svg);
const g=document.createElementNS(svg.namespaceURI,'g');
svg.appendChild(g);
const r=document.createElementNS(svg.namespaceURI,'rect');
r.setAttribute('width','30');
r.setAttribute('height','40');
g.appendChild(r);
const text=document.createElementNS(svg.namespaceURI,'text');
text.textContent='Схема & <D>';
g.insertBefore(text,r);
JSON.stringify([root===document.getElementById('paper'),svg instanceof SVGSVGElement,
    r instanceof SVGElement,svg.getAttribute('viewBox'),svg.getAttribute('viewbox'),
    g.firstChild===text,g.lastChild===r,svg.classList.contains('diagram'),
    document.querySelector('[id="generated"] g > rect')===r,
    r.getBBox().width,r.getBBox().height])
JS",`[true,true,true,"0 0 120 80",null,true,true,true,true,30,40]`)) return 2;
    const svg=doc.findById("generated");
    if (!svg || doc.node(svg).namespaceId!=DomNamespace.svg ||
        doc.attribute(svg,"viewBox")!="0 0 120 80" || doc.findById("paper")==invalidNode ||
        doc.node(svg).parent!=doc.findById("paper")) return 3;
    if(!evaluate(vm,q"JS
r.style.strokeWidth='2px';
r.style.setProperty('fill','black');
r.style.setProperty('opacity','0.5','important');
r.style.removeProperty('fill');
JSON.stringify([r.style.strokeWidth,r.style.getPropertyPriority('opacity'),
    r.style.getPropertyValue('fill'),getComputedStyle(g).getPropertyValue('fill'),
    getComputedStyle(r).getPropertyValue('color')])
JS",`["2px","important","","black","red"]`)) return 4;
    const id=doc.node(doc.node(svg).firstChild).lastChild;
    if (!doc.attribute(id,"style").length) return 5;
    if(!evaluate(vm,q"JS
const cloned=g.cloneNode(true);
svg.appendChild(cloned);
g.removeChild(r);cloned.insertBefore(r,cloned.firstChild);
const removed=cloned.lastChild;
removed.remove();
JSON.stringify([cloned.firstChild===r,r.parentNode===cloned,
    g.children.length,svg.querySelectorAll('g').length,removed.parentNode===null,
    new XMLSerializer().serializeToString(svg).includes('xmlns="http://www.w3.org/2000/svg"'),
    new XMLSerializer().serializeToString(svg).includes('Схема &amp; &lt;D&gt;')])
JS","[true,true,1,2,true,true,true]")) return 6;
    if(!evaluate(vm,"root.innerHTML='<p id=\"inner\">локальный <b>текст</b></p>'; document.getElementById('inner').textContent","локальный текст")) return 7;
    if(doc.findById("generated")!=0 || doc.findById("inner")==0) return 8;
    if(!evaluate(vm,"try {document.getElementById('inner').getBoundingClientRect();false}catch(e){String(e).includes('D DOM operation')}", "true"))return 9;
    if(!evaluate(vm,"try {document.querySelector(':hover');false}catch(e){true}","true"))return 10;
    if(!evaluate(vm,q"JS
const detached=document.implementation.createHTMLDocument('inert');
const frag=detached.createDocumentFragment();
const inserted=detached.createElement('b');
inserted.textContent='новый';
frag.appendChild(inserted);
detached.body.appendChild(frag);
const imported=document.importNode(inserted,true);
root.appendChild(imported);
const tmpl=document.createElement('template');
tmpl.innerHTML='<i>local</i>';
root.appendChild(tmpl);
const parsed=new DOMParser().parseFromString('<i id="parsed">test</i>','text/html');
JSON.stringify([frag.childNodes.length,inserted.ownerDocument===detached,
    imported.ownerDocument===document,detached.body.textContent,
    tmpl.content.firstChild.textContent,tmpl.content.ownerDocument!==document,
    root.querySelector('template').innerHTML,parsed.body.id,parsed.getElementById('parsed').textContent,
    parsed.getElementById('parsed').ownerDocument===parsed])
JS",`[0,true,true,"новый","local",true,"<i>local</i>","","test",true]`)) return 11;
    if(!evaluate(vm,q"JS
const events=[];
window.addEventListener('demo',()=>events.push('capture'),true);
root.addEventListener('demo',e=>{events.push('target');e.preventDefault();},{once:true});
document.addEventListener('demo',()=>events.push('bubble'));
const sent=root.dispatchEvent(new Event('demo',{bubbles:true,cancelable:true}));
root.dispatchEvent(new Event('demo',{bubbles:true,cancelable:true}));
JSON.stringify([sent,events])
JS",`[false,["capture","target","bubble","capture","bubble"]]`)) return 12;
    if(!evaluate(vm,q"JS
root.innerHTML='<svg id="parsed-svg" viewbox="0 0 100 100"><defs><lineargradient id="lg"/></defs><foreignobject><div id="fo">X</div></foreignobject><use xlink:href="#lg"/></svg>';
const parsedSvg=document.getElementById('parsed-svg');
JSON.stringify([parsedSvg.namespaceURI,parsedSvg.getAttribute('viewBox'),parsedSvg.querySelector('linearGradient').localName,root.querySelector('#fo').namespaceURI,
    parsedSvg.querySelector('use').getAttributeNS('http://www.w3.org/1999/xlink','href')])
JS",`["http://www.w3.org/2000/svg","0 0 100 100","linearGradient","http://www.w3.org/1999/xhtml","#lg"]`)) return 13;
    // QuickJS retains only an opaque pointer. The managed bridge must root
    // the document independently of the caller's reference.
    doc = null;
    GC.collect();
    if(!evaluate(vm, "document.getElementById('parsed-svg').getAttribute('viewBox')", "0 0 100 100")) return 14;
    vm.close();
    GC.collect();
    printf("WEB_DOM_TEST PASS\n");
    return 0;
}
