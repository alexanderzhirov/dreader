// Trusted JavaScript wrapper: identity only; state and pixels are native D.
module pbengine.canvas.web.facade;

package enum string canvasFacade = q"PBJS
(() => {
'use strict';
const native = globalThis.__pbengineCanvas;
const install = globalThis.__pbengineInstallCanvas;
if(typeof native!=='function'||typeof install!=='function')
    throw new Error('Native canvas requires the D DOM adapter first');
delete globalThis.__pbengineCanvas;
const ids=new WeakMap(), elements=new WeakMap(), contexts=new Map(), token={};
const gradientIds=new WeakMap(),gradients=new Map();
class CanvasGradient {
    constructor(t,gradientId){
        if(t!==token)throw new TypeError('Illegal CanvasGradient constructor');
        gradientIds.set(this,gradientId);
    }
    addColorStop(offset,color){
        const value=gradientIds.get(this);
        if(value===undefined)throw new TypeError('Illegal CanvasGradient receiver');
        native('gradientStop','0',String(value),String(Number(offset)),String(color));
    }
}
function createGradient(ctx,op,args){
    const gradientId=Number(call(ctx,op,...args.map(Number)));
    if(!gradientId)throw new Error('CanvasGradient allocation failed');
    const g=new CanvasGradient(token,gradientId);
    gradients.set(gradientId,g);return g;
}
const id=ctx=>{
    const value=ids.get(ctx);
    if(value===undefined)throw new TypeError('Illegal Canvas2D receiver');
    return value;
};
const call=(ctx,op,...args)=>native(op,String(id(ctx)),...args.map(String));
const toNumbers=values=>values.map(Number);
const numberList=value=>value===''?[]:value.split(',').map(Number);
class TextMetrics {
    constructor(t,values) {
        if(t!==token)throw new TypeError('Illegal TextMetrics constructor');
        const keys=['width','actualBoundingBoxLeft','actualBoundingBoxRight','actualBoundingBoxAscent','actualBoundingBoxDescent','fontBoundingBoxAscent','fontBoundingBoxDescent'];
        for(let i=0;i<keys.length;i++)Object.defineProperty(this,keys[i],{value:values[i],enumerable:true});
    }
}
class CanvasRenderingContext2D {
    constructor(t,nodeId,canvas) {
        if(t!==token)throw new TypeError('Illegal CanvasRenderingContext2D constructor');
        ids.set(this,nodeId);elements.set(this,canvas);
    }
    get canvas(){id(this);return elements.get(this);}
    getContextAttributes(){id(this);return {alpha:false};}
    createLinearGradient(x0,y0,x1,y1){return createGradient(this,'createLinearGradient',[x0,y0,x1,y1]);}
    createRadialGradient(x0,y0,r0,x1,y1,r1){return createGradient(this,'createRadialGradient',[x0,y0,r0,x1,y1,r1]);}
    createConicGradient(angle,x,y){return createGradient(this,'createConicGradient',[angle,x,y]);}
    fill(rule='nonzero'){
        if(typeof rule!=='string')throw new TypeError('External Path2D unsupported');
        call(this,'fill',rule);
    }
    clip(rule='nonzero'){
        if(typeof rule!=='string')throw new TypeError('External Path2D unsupported');
        call(this,'clip',rule);
    }
    arc(x,y,r,start,end,anticlockwise=false) {
        const args=toNumbers([x,y,r,start,end]);
        if(args.some(v=>!Number.isFinite(v)))return;
        call(this,'arc',...args,anticlockwise?1:0);
    }
    ellipse(x,y,rx,ry,rotation,start,end,anticlockwise=false) {
        const args=toNumbers([x,y,rx,ry,rotation,start,end]);
        if(args.some(v=>!Number.isFinite(v)))return;
        call(this,'ellipse',...args,anticlockwise?1:0);
    }
    setTransform(...args) {
        if(args.length===0){call(this,'resetTransform');return;}
        if(args.length===1&&typeof args[0]==='object'&&args[0]!==null){
            const m=args[0];
            args=[m.a??m.m11??1,m.b??m.m12??0,m.c??m.m21??0,m.d??m.m22??1,m.e??m.m41??0,m.f??m.m42??0];
        }
        if(args.length!==6)throw new TypeError('Canvas setTransform arguments');
        args=toNumbers(args);
        if(args.some(v=>!Number.isFinite(v)))return;
        call(this,'setTransform',...args);
    }
    getTransform(){return new DOMMatrix(numberList(call(this,'getTransform')));}
    setLineDash(values){
        const pattern=Array.from(values,Number);
        if(pattern.some(v=>!Number.isFinite(v)||v<0))return;
        call(this,'setLineDash',...pattern);
    }
    getLineDash(){return numberList(call(this,'getLineDash'));}
    measureText(value){return new TextMetrics(token,numberList(call(this,'measureText',String(value))));}
    fillText(value,x,y,maxWidth) {
        const px=Number(x),py=Number(y);
        if(!Number.isFinite(px)||!Number.isFinite(py))return;
        const args=[String(value),px,py];
        if(maxWidth!==undefined){
            const w=Number(maxWidth);
            if(!Number.isFinite(w)||w<=0)return;
            args.push(w);
        }
        call(this,'fillText',...args);
    }
}
for(const [method,n] of Object.entries({
    save:0,restore:0,beginPath:0,closePath:0,stroke:0,resetTransform:0,
    moveTo:2,lineTo:2,quadraticCurveTo:4,bezierCurveTo:6,arcTo:5,rect:4,
    fillRect:4,strokeRect:4,clearRect:4,translate:2,scale:2,rotate:1,transform:6
})) {
    Object.defineProperty(CanvasRenderingContext2D.prototype,method,{value:function(...args){
        if(args.length<n)throw new TypeError('Not enough Canvas2D arguments');
        if(method==='stroke'&&args.length)throw new TypeError('External Path2D unsupported');
        const numbers=toNumbers(args.slice(0,n));
        if(numbers.some(v=>!Number.isFinite(v)))return;
        call(this,method,...numbers);
    }});
}
for(const property of ['fillStyle','strokeStyle','font','lineCap','lineJoin','textAlign','textBaseline',
                       'globalAlpha','lineWidth','miterLimit','lineDashOffset']) {
    const numeric=['globalAlpha','lineWidth','miterLimit','lineDashOffset'].includes(property);
    Object.defineProperty(CanvasRenderingContext2D.prototype,property,{
        get(){
            const value=call(this,'property',property);
            if((property==='fillStyle'||property==='strokeStyle')&&value[0]==='@')
                return gradients.get(Number(value.slice(1)));
            return numeric?Number(value):value;
        },
        set(value){
            if(numeric){
                const n=Number(value);
                // Canvas invalid numeric property assignments are ignored,
                // not errors; real supported finite values reach D state.
                if(!Number.isFinite(n))return;
                if((property==='lineWidth'||property==='miterLimit')&&n<=0)return;
                if(property==='globalAlpha'&&(n<0||n>1))return;
                call(this,'property',property,n);return;
            }
            if((property==='fillStyle'||property==='strokeStyle')&&gradientIds.has(value))
                call(this,'gradientStyle',property,gradientIds.get(value));
            else call(this,'property',property,String(value));
        }
    });
}
for(const method of ['drawImage','createImageData','getImageData','putImageData','createPattern','strokeText','roundRect',
                     'isPointInPath','isPointInStroke']) {
    Object.defineProperty(CanvasRenderingContext2D.prototype,method,{value:function(){
        id(this);throw new Error('Canvas2D unsupported: '+method);
    }});
}
install((nodeId,element,action)=>{
    if(action==='resize'){native('resize',String(nodeId));return;}
    native('get',String(nodeId));
    if(!contexts.has(nodeId))contexts.set(nodeId,new CanvasRenderingContext2D(token,nodeId,element));
    return contexts.get(nodeId);
});
Object.assign(globalThis,{CanvasRenderingContext2D,CanvasGradient,TextMetrics});
})()
PBJS";
