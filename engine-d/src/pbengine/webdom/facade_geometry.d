// JavaScript-facing wrapper fragment for geometry; native node data stays in D.
module pbengine.webdom.facade_geometry;

package enum string jsGeometry = q"PBJS
class DOMRect {
    constructor(x=0,y=0,width=0,height=0){Object.assign(this,{x,y,width,height});}
    get left(){return Math.min(this.x,this.x+this.width);}
    get right(){return Math.max(this.x,this.x+this.width);}
    get top(){return Math.min(this.y,this.y+this.height);}
    get bottom(){return Math.max(this.y,this.y+this.height);}
    toJSON(){return {x:this.x,y:this.y,width:this.width,height:this.height,top:this.top,right:this.right,bottom:this.bottom,left:this.left};}
}
class DOMMatrix {
    constructor(values=[1,0,0,1,0,0]){[this.a,this.b,this.c,this.d,this.e,this.f]=values.map(Number);}
    multiply(b){const a=this;return new DOMMatrix([a.a*b.a+a.c*b.b,a.b*b.a+a.d*b.b,a.a*b.c+a.c*b.d,a.b*b.c+a.d*b.d,a.a*b.e+a.c*b.f+a.e,a.b*b.e+a.d*b.f+a.f]);}
    inverse(){const det=this.a*this.d-this.b*this.c;if(!det)return new DOMMatrix([NaN,NaN,NaN,NaN,NaN,NaN]);return new DOMMatrix([this.d/det,-this.b/det,-this.c/det,this.a/det,(this.c*this.f-this.d*this.e)/det,(this.b*this.e-this.a*this.f)/det]);}
    translate(x,y){return this.multiply(new DOMMatrix([1,0,0,1,x,y||0]));}
    scale(x,y=x){return this.multiply(new DOMMatrix([x,0,0,y,0,0]));}
    rotate(degrees){const r=degrees*Math.PI/180,c=Math.cos(r),s=Math.sin(r);return this.multiply(new DOMMatrix([c,s,-s,c,0,0]));}
    transformPoint(p){return new DOMPoint(this.a*p.x+this.c*p.y+this.e,this.b*p.x+this.d*p.y+this.f);}
}
class DOMPoint {
    constructor(x=0,y=0){this.x=x;this.y=y;}
    matrixTransform(m){return m.transformPoint(this);}
}
PBJS";
