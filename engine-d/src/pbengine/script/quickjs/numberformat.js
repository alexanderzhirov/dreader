// Independent local NumberFormat subset for the offline reader.
// Decimal/percent notation and en-US / ru-RU locale data; no external I/O.
(() => {
'use strict';
const intl=globalThis.Intl||(globalThis.Intl={});
if(typeof intl.NumberFormat==='function')return;

const localeData=Object.freeze({
    'en-US':{decimal:'.',group:',',nan:'NaN',percent:'%'},
    'ru-RU':{decimal:',',group:'\u00a0',nan:'не\u00a0число',percent:'\u00a0%'}
});
function supported(locale) {
    const name=String(locale).toLowerCase();
    if(name==='en'||name==='en-us')return 'en-US';
    if(name==='ru'||name==='ru-ru')return 'ru-RU';
    return null;
}
function localeOf(locales) {
    if(locales===undefined)return 'en-US';
    const list=typeof locales==='string'?[locales]:Array.from(locales);
    for(const locale of list){const canonical=supported(locale);if(canonical)return canonical;}
    if(!list.length)return 'en-US';
    throw new RangeError('Local NumberFormat locale is unsupported');
}
function integerOption(options,key,fallback,minimum,maximum) {
    if(options[key]===undefined)return fallback;
    const n=Number(options[key]);
    if(!Number.isFinite(n)||n<minimum||n>maximum)throw new RangeError('Invalid '+key);
    return Math.floor(n);
}
function choice(options,key,fallback,allowed) {
    const value=options[key]===undefined?fallback:String(options[key]);
    if(!allowed.includes(value))throw new RangeError('Unsupported NumberFormat '+key+': '+value);
    return value;
}

// Number.toString provides the shortest round-trip decimal representation.
// Round that decimal digit sequence, not a binary scaled double: e.g.
// 1.005 at two fraction digits is 1.01 (halfExpand).
function decimalRep(value) {
    if(value===0)return {digits:'0',point:1};
    const [mantissa,power='0']=String(value).toLowerCase().split('e');
    const [integer,fraction='']=mantissa.split('.');
    let digits=integer+fraction;
    let point=integer.length+Number(power);
    let first=0;
    while(first<digits.length&&digits[first]==='0')++first;
    return {digits:digits.slice(first),point:point-first};
}
function roundFraction({digits,point},maximum) {
    if(digits==='0')return {digits:'0',point:1};
    const cutoff=point+maximum;
    if(cutoff<0)return {digits:'0',point:1};
    if(cutoff===0)
        return digits[0]>='5'?{digits:'1',point:1-maximum}:{digits:'0',point:1};
    if(cutoff>=digits.length)return {digits,point};
    const up=digits[cutoff]>='5';
    digits=digits.slice(0,cutoff);
    if(up) {
        let at=digits.length-1;
        while(at>=0&&digits[at]==='9')--at;
        if(at<0) {
            digits='1'+'0'.repeat(digits.length);
            ++point;
        } else {
            digits=digits.slice(0,at)+String(Number(digits[at])+1)+'0'.repeat(digits.length-at-1);
        }
    }
    return {digits,point};
}
function splitRounded(rep,minimum,maximum,minInteger) {
    const {digits,point}=rep;
    let whole=point<=0?'0':digits.slice(0,point)+'0'.repeat(Math.max(0,point-digits.length));
    let fraction=point<=0?'0'.repeat(-point)+digits:digits.slice(point);
    fraction=fraction.slice(0,maximum);
    while(fraction.length>minimum&&fraction.endsWith('0'))fraction=fraction.slice(0,-1);
    whole=whole.padStart(minInteger,'0');
    fraction=fraction.padEnd(minimum,'0');
    return {whole,fraction,zero:!/[1-9]/.test(whole+fraction)};
}
function grouped(whole,separator,grouping) {
    if(grouping===false||(grouping==='min2'&&whole.length<5)||whole.length<4)return whole;
    const first=whole.length%3||3;
    let output=whole.slice(0,first);
    for(let i=first;i<whole.length;i+=3)output+=separator+whole.slice(i,i+3);
    return output;
}
function normalizeOptions(locales,options) {
    const locale=localeOf(locales);
    if(options===undefined)options={};
    if(options===null)throw new TypeError('NumberFormat options cannot be null');
    options=Object(options);
    const style=choice(options,'style','decimal',['decimal','percent']);
    const notation=choice(options,'notation','standard',['standard','scientific','engineering']);
    const minInteger=integerOption(options,'minimumIntegerDigits',1,1,21);
    const defaultMax=style==='percent'?0:3;
    const minFraction=integerOption(options,'minimumFractionDigits',0,0,100);
    const maxFraction=integerOption(options,'maximumFractionDigits',Math.max(minFraction,defaultMax),0,100);
    if(minFraction>maxFraction)throw new RangeError('minimumFractionDigits exceeds maximumFractionDigits');
    for(const key of ['minimumSignificantDigits','maximumSignificantDigits','roundingIncrement','roundingPriority','trailingZeroDisplay','compactDisplay','currency','unit'])
        if(options[key]!==undefined)throw new RangeError('Unsupported local NumberFormat option: '+key);
    choice(options,'roundingMode','halfExpand',['halfExpand']);
    choice(options,'numberingSystem','latn',['latn']);
    const signDisplay=choice(options,'signDisplay','auto',['auto','always','exceptZero','negative','never']);
    let grouping=options.useGrouping;
    if(grouping===undefined)grouping=notation==='standard'?'auto':false;
    if(grouping!==false&&grouping!==true&&!['auto','always','min2'].includes(grouping))
        throw new RangeError('Unsupported local NumberFormat useGrouping');
    return {locale,style,notation,minInteger,minFraction,maxFraction,signDisplay,grouping};
}
function formatValue(value,config) {
    // NumberFormat accepts BigInt in full ECMA-402; this bounded local
    // chart subset handles actual finite doubles only (as Chart.js ticks).
    if(typeof value==='bigint')throw new TypeError('Local NumberFormat BigInt unsupported');
    const n=Number(value),negative=n<0||Object.is(n,-0);
    const data=localeData[config.locale];
    let magnitude,zero=false;
    if(Number.isNaN(n))magnitude=data.nan;
    else if(!Number.isFinite(n))magnitude='∞';
    else {
        let rep=decimalRep(Math.abs(n));
        if(config.style==='percent'&&rep.digits!=='0')rep.point+=2;
        let exponent=0;
        const scientific=config.notation!=='standard';
        if(scientific&&rep.digits!=='0') {
            exponent=rep.point-1;
            if(config.notation==='engineering')exponent=Math.floor(exponent/3)*3;
            rep.point-=exponent;
        }
        rep=roundFraction(rep,config.maxFraction);
        const step=config.notation==='engineering'?3:1;
        if(scientific&&rep.point>step) {
            exponent+=step;
            rep.point-=step;
        }
        const parts=splitRounded(rep,config.minFraction,config.maxFraction,config.minInteger);
        zero=parts.zero;
        magnitude=grouped(parts.whole,data.group,config.grouping);
        if(parts.fraction)magnitude+=data.decimal+parts.fraction;
        if(scientific)magnitude+='E'+String(zero?0:exponent);
    }
    let sign='';
    if(config.signDisplay!=='never') {
        if(negative&&(config.signDisplay!=='negative'||!zero)&&
           (config.signDisplay!=='exceptZero'||!zero))sign='-';
        else if(!negative&&(config.signDisplay==='always'||
                config.signDisplay==='exceptZero'&&!zero&&!Number.isNaN(n)))sign='+';
    }
    return sign+magnitude+(config.style==='percent'?data.percent:'');
}
class LocalNumberFormat {
    constructor(locales,options) {
        const config=normalizeOptions(locales,options);
        Object.defineProperty(this,'_config',{value:Object.freeze(config)});
        Object.defineProperty(this,'format',{value:value=>formatValue(value,config)});
    }
    resolvedOptions() {
        const c=this._config;
        return {locale:c.locale,numberingSystem:'latn',style:c.style,
            minimumIntegerDigits:c.minInteger,minimumFractionDigits:c.minFraction,
            maximumFractionDigits:c.maxFraction,useGrouping:c.grouping,
            notation:c.notation,signDisplay:c.signDisplay,roundingMode:'halfExpand'};
    }
}
function NumberFormat(locales,options){return new LocalNumberFormat(locales,options);}
NumberFormat.prototype=LocalNumberFormat.prototype;
Object.defineProperty(NumberFormat.prototype,'constructor',{value:NumberFormat,writable:true,configurable:true});
NumberFormat.supportedLocalesOf=locales=>{
    const values=typeof locales==='string'?[locales]:Array.from(locales||[]);
    return [...new Set(values.map(supported).filter(v=>v!==null))];
};
Object.defineProperty(intl,'NumberFormat',{value:NumberFormat,configurable:true,writable:true});
})();
