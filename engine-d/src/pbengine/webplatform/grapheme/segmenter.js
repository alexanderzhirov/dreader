/* Unicode-neutral extended grapheme subset of ECMA-402. Native D computes
 * every boundary. This adapter preserves the exact JS input (UTF-16 slices),
 * iteration and containment; no locale tailoring or other granularities. */
(() => {
    const native = globalThis.__pbGraphemeBoundaries;
    delete globalThis.__pbGraphemeBoundaries;
    const state = new WeakMap();
    const segmenters = new WeakSet();
    function data(input, boundaries, i) {
        return {segment: input.slice(i ? boundaries[i-1] : 0, boundaries[i]),
                index: i ? boundaries[i-1] : 0, input};
    }
    class Segments {
        constructor(input, boundaries) { state.set(this, {input,boundaries}); }
        containing(index=0) {
            const value=state.get(this);
            if(!value)throw TypeError('Invalid Segments receiver');
            // ToIntegerOrInfinity (not Number(), which accepts BigInt).
            let n=+index;
            if(Number.isNaN(n))n=0;
            n=Math.trunc(n);
            if(n<0||n>=value.input.length)return undefined;
            const b=value.boundaries;
            let lo=0,hi=b.length;
            while(lo<hi){const m=lo+(hi-lo>>1);if(n<b[m])hi=m;else lo=m+1;}
            return data(value.input,b,lo);
        }
        *[Symbol.iterator]() {
            const value=state.get(this);
            if(!value)throw TypeError('Invalid Segments receiver');
            for(let i=0;i<value.boundaries.length;++i)
                yield data(value.input,value.boundaries,i);
        }
    }
    // Locale identifiers are accepted as requests but no tailored locale
    // database is supplied. The resolved locale is explicitly neutral (und).
    function localeRequest(locales) {
        if(locales===undefined)return;
        if(locales===null)throw TypeError('Invalid locale request');
        if(typeof locales==='string')return;
        if(typeof locales!=='object')throw TypeError('Expected locale string or list');
    }
    function optionValues(options) {
        if(options===undefined)return;
        if(options===null)throw TypeError('Segmenter options cannot be null');
        const match=options.localeMatcher;
        if(match!==undefined&&String(match)!=='lookup'&&String(match)!=='best fit')
            throw RangeError('Invalid localeMatcher');
        const granularity=options.granularity;
        if(granularity!==undefined&&String(granularity)!=='grapheme')
            throw RangeError('Only Unicode extended grapheme segmentation is supported');
    }
    class Segmenter {
        constructor(locales,options) {
            localeRequest(locales);optionValues(options);segmenters.add(this);
        }
        segment(input) {
            if(!segmenters.has(this))throw TypeError('Invalid Segmenter receiver');
            if(typeof input==='symbol')throw TypeError('Cannot convert Symbol to string');
            input=String(input);
            const raw=native(input);
            const boundaries=raw.length?raw.split(',').map(Number):[];
            return new Segments(input,boundaries);
        }
        resolvedOptions() {
            if(!segmenters.has(this))throw TypeError('Invalid Segmenter receiver');
            return {locale:'und',granularity:'grapheme'};
        }
        static supportedLocalesOf(locales,options) {
            localeRequest(locales);optionValues(options);
            return []; // No tailored locale data is installed.
        }
    }
    Object.defineProperty(Segmenter.prototype,Symbol.toStringTag,{value:'Intl.Segmenter',configurable:true});
    const intl=typeof globalThis.Intl==='object'&&globalThis.Intl!==null?globalThis.Intl:{};
    Object.defineProperty(intl,'Segmenter',{value:Segmenter,writable:true,configurable:true});
    if(globalThis.Intl!==intl)Object.defineProperty(globalThis,'Intl',{value:intl,writable:true,configurable:true});
})();
