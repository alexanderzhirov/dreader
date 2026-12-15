// Genuine upstream Chart.js entry. BasicPlatform is a supported Chart.js
// class for headless canvases, not an emulation of browser observers.
module pbengine.chart.adapter;

package enum string libraryEntry = "pb740-chart-session.js";
package enum string invocation = "__pbChartRenderer(__pbChartConfig)";
package enum string bootstrap = q"JS
import Chart,{BasicPlatform} from './chart.js';
if(typeof Chart!=='function'||typeof BasicPlatform!=='function')
    throw new TypeError('Chart.js bundle must export Chart and BasicPlatform');
const canvas=document.getElementById('pb740-chart');
if(!(canvas instanceof HTMLCanvasElement))throw new Error('D native canvas missing');
Chart.defaults.font.family='Open Sans';
// Match e-ink reading scale rather than desktop CSS pixels on
// the full 1404px display. Per-chart options may still override it.
Chart.defaults.font.size=Math.max(16,Math.min(30,Math.round(canvas.width/48)));
Chart.defaults.color='#222222';
let active=null;
export function render(input) {
    const config=JSON.parse(input);
    if(config===null||typeof config!=='object'||Array.isArray(config)||
       typeof config.type!=='string'||!config.type)
        throw new TypeError('Expected a Chart.js JSON configuration object and chart type');
    if(config.options==null)config.options={};
    if(typeof config.options!=='object'||Array.isArray(config.options))
        throw new TypeError('Chart.js options must be an object');
    // Reading uses a static image at its actual logical pixel size.
    config.platform=BasicPlatform;
    config.options.responsive=false;
    config.options.animation=false;
    config.options.devicePixelRatio=1;
    config.options.maintainAspectRatio=false;
    config.options.events=[];
    if(active){active.destroy();active=null;}
    active=new Chart(canvas.getContext('2d'),config);
    if(active.width!==canvas.width||active.height!==canvas.height)
        throw new Error('Chart.js changed the requested native canvas size');
    return 'rendered';
}
export const version=String(Chart.version);
JS";
