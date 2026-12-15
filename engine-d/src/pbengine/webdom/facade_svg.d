// JavaScript-facing wrapper fragment for svg; native node data stays in D.
module pbengine.webdom.facade_svg;

package enum string jsSvg = q"PBJS
class SVGAnimatedString {
    constructor(el){this.element=el;}
    get baseVal(){return this.element.getAttribute('class')||'';}
    set baseVal(v){this.element.setAttribute('class',v);}
    get animVal(){return this.baseVal;}
}
class SVGElement extends Element {
    get ownerSVGElement(){for(let n=this.parentElement;n;n=n.parentElement)if(n instanceof SVGSVGElement)return n;return null;}
    get className(){return new SVGAnimatedString(this);}
    set className(v){this.setAttribute('class',v);}
}
class SVGGraphicsElement extends SVGElement {
    getBBox(){return new DOMRect(...call('bbox',id(this)).split(',').map(Number));}
    getComputedTextLength(){return Number(call('textLength',id(this)));}
    getCTM(){return new DOMMatrix(call('ctm',id(this)).split(',').map(Number));}
    getScreenCTM(){return new DOMMatrix(call('screenCtm',id(this)).split(',').map(Number));}
}
class SVGSVGElement extends SVGGraphicsElement {
    createSVGPoint(){return new DOMPoint();}
    createSVGMatrix(){return new DOMMatrix();}
}
PBJS";
