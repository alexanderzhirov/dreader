// JavaScript-facing wrapper fragment for events; native node data stays in D.
module pbengine.webdom.facade_events;

package enum string jsEvents = q"PBJS
const listeners=new WeakMap();
class Event {
    constructor(type,options={}) {
        this.type=String(type);this.bubbles=!!options.bubbles;this.cancelable=!!options.cancelable;
        this.composed=!!options.composed;this.target=null;this.currentTarget=null;this.eventPhase=0;
        this.defaultPrevented=false;this._stop=false;this._immediate=false;this._dispatching=false;
        this._passive=false;
    }
    preventDefault(){if(this.cancelable&&!this._passive)this.defaultPrevented=true;}
    stopPropagation(){this._stop=true;}
    stopImmediatePropagation(){this._immediate=true;this._stop=true;}
    get cancelBubble(){return this._stop;}
    set cancelBubble(value){if(value)this.stopPropagation();}
    get returnValue(){return !this.defaultPrevented;}
    set returnValue(value){if(!value)this.preventDefault();}
}
Object.assign(Event,{NONE:0,CAPTURING_PHASE:1,AT_TARGET:2,BUBBLING_PHASE:3});
class CustomEvent extends Event {
    constructor(type,options={}){super(type,options);this.detail=options.detail??null;}
}
function optionsFor(o){return typeof o==='boolean'?{capture:o}:{capture:!!o?.capture,once:!!o?.once,passive:!!o?.passive};}
function addListener(target,type,callback,options){
    if(callback==null)return;
    if(typeof callback!=='function'&&typeof callback.handleEvent!=='function')return;
    const opt=optionsFor(options);type=String(type);
    let table=listeners.get(target);if(!table){table=[];listeners.set(target,table);}
    if(table.some(l=>l.type===type&&l.callback===callback&&l.capture===opt.capture))return;
    if(table.length>=4096)throw new RangeError('DOM listener limit');
    table.push({type,callback,...opt});
}
function removeListener(target,type,callback,options){
    const table=listeners.get(target);if(!table)return;
    const i=table.findIndex(l=>l.type===String(type)&&l.callback===callback&&l.capture===optionsFor(options).capture);
    if(i>=0)table.splice(i,1);
}
function dispatchOn(target,event){
    if(!(event instanceof Event)||!event.type||event._dispatching)throw new TypeError('Invalid DOM event dispatch');
    const path=[];
    if(target instanceof Node) {
        for(let n=target.parentNode;n;n=n.parentNode)path.push(n);
        if(path.at(-1)===document)path.push(globalThis);
    }
    const invoke=(node,capture,phase)=>{
        event.currentTarget=node;event.eventPhase=phase;
        const live=listeners.get(node);if(!live)return;
        for(const l of [...live]){
            if(event._immediate)break;
            if(!live.includes(l)||l.type!==event.type||l.capture!==capture)continue;
            if(l.once)removeListener(node,l.type,l.callback,l.capture);
            event._passive=l.passive;
            if(typeof l.callback==='function')l.callback.call(node,event);
            else l.callback.handleEvent(event);
        }
        event._passive=false;
    };
    event.target=target;event._dispatching=true;event._stop=false;event._immediate=false;
    try {
        for(let i=path.length-1;i>=0&&!event._stop;i--)invoke(path[i],true,1);
        if(!event._stop){invoke(target,true,2);if(!event._immediate)invoke(target,false,2);}
        if(event.bubbles&&!event._stop)for(const n of path){invoke(n,false,3);if(event._stop)break;}
        return !event.defaultPrevented;
    } finally {event.currentTarget=null;event.eventPhase=0;event._dispatching=false;event._passive=false;}
}
class EventTarget {
    addEventListener(type,callback,options){addListener(this,type,callback,options);}
    removeEventListener(type,callback,options){removeListener(this,type,callback,options);}
    dispatchEvent(event){return dispatchOn(this,event);}
}
PBJS";
