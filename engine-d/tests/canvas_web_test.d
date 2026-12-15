// Native Canvas2D pixels driven through actual JavaScript and D DOM nodes.
module canvas_web_test;

import pbengine.canvas.web;
import pbengine.canvas.web.host : bindCanvas;
import pbengine.dom : Document;
import pbengine.html : HtmlDiagnostic, parseHtml;
import pbengine.webdom.bridge : bindWebDom;
import pbengine.js : JsVm, JsResult;
import pbengine.font : Font;
import pbengine.surface : GraySurface;
import core.stdc.stdio : printf, puts;

private ubyte pixel(ref GraySurface target, uint x, uint y)
{
	return target.pixels[cast(size_t) y * target.width + x];
}

private bool verify(JsVm vm, ref JsResult result, const(char)[] code)
{
	if (vm.eval(code, result) && result.text == "true")
		return true;
	const message = vm.error;
	printf("FAIL Canvas JS result=%.*s error=%.*s\n", cast(int) result.text.length,
			result.text.ptr, cast(int) message.length, message.ptr);
	return false;
}

private int run(int argc, char** argv)
{

	if (argc != 4) {
		puts("usage: canvas_web_test REGULAR.ttf JETBRAINS.ttf OUTPUT.png");
		return 2;
	}
	Font regular, mono;
	if (!regular.open(argv[1], 20) || !mono.open(argv[2], 20))
		return 1;
	Document doc;
	scope (exit)
		doc = null;
	HtmlDiagnostic issue;
	if (!parseHtml("<html><body><canvas id='draw' width='300' height='180'></canvas></body></html>",
			doc, issue))
		return 1;
	CanvasRegistry registry;
	auto vm = new JsVm;
	scope (exit)
		vm.close();
	if (!vm.open() || !bindWebDom(vm, doc) || !bindCanvas(vm, doc, registry, &regular, &mono)) {
		auto e = vm.error;
		printf("FAIL Canvas JS bind: %.*s\n", cast(int) e.length, e.ptr);
		return 1;
	}
	scope (exit)
		vm.close(); // DOM, registry and fonts outlive the VM
	JsResult result;
	if (!verify(vm, result, q"JS
(() => {
    const canvas=document.getElementById('draw');
    const c=canvas.getContext('2d');
    if(!(canvas instanceof HTMLCanvasElement)||!(c instanceof CanvasRenderingContext2D)
       ||c.canvas!==canvas||canvas.getContext('2d')!==c||canvas.getContext('webgl')!==null)return false;
    c.fillRect(0,0,20,20);
    c.globalAlpha=0.5;c.fillRect(30,0,20,20);c.globalAlpha=1;
    c.save();c.translate(70,10);c.scale(2,1);c.fillRect(0,0,10,10);
    const m=c.getTransform();if(m.a!==2||m.e!==70)return false;
    c.restore();
    c.beginPath();c.rect(100,10,40,40);c.clip();
    c.fillStyle='#000000';c.fillRect(110,20,50,50);
    c.font='20px JetBrains Mono, monospace';
    const t=c.measureText('Схема');
    if(!(t instanceof TextMetrics)||t.width<=30||t.actualBoundingBoxAscent<=0)return false;
    c.setLineDash([3,2,1]);if(c.getLineDash().join(',')!=='3,2,1,3,2,1')return false;
    let unsupported=false;
    try {c.drawImage(null,0,0);} catch(e){unsupported=String(e).includes('unsupported');}
    return unsupported&&c.globalAlpha===1&&c.fillStyle==='#000000'&&c.font==='20px monospace';
})()
JS"))
		return 1;
	const id = doc.findById("draw");
	auto surface = registry.surfaceFor(id);
	if (surface is null || registry.count != 1 || pixel(*surface, 10, 10) != 0
			|| pixel(*surface, 35, 10) != 127 || pixel(*surface, 80, 15) != 0
			|| pixel(*surface, 90, 15) != 255 || pixel(*surface, 120, 30) != 0
			|| pixel(*surface, 145, 30) != 255) {
		puts("FAIL Canvas JS native pixels");
		return 1;
	}
	if (!verify(vm, result, q"JS
(() => {
    const canvas=document.getElementById('draw'),c=canvas.getContext('2d');
    canvas.width=300;
    const gradient=c.createLinearGradient(0,0,100,0);
    if(!(gradient instanceof CanvasGradient))return false;
    gradient.addColorStop(0,'#000');gradient.addColorStop(1,'#fff');
    c.fillStyle=gradient;c.save();c.fillStyle='black';
    gradient.addColorStop(0.5,'#888');c.restore();
    if(c.fillStyle!==gradient)return false;
    c.fillRect(0,0,100,20);
    const radial=c.createRadialGradient(160,30,0,160,30,20);
    radial.addColorStop(0,'black');radial.addColorStop(1,'white');c.fillStyle=radial;
    c.fillRect(140,10,40,40);
    c.lineWidth=5;c.lineWidth=NaN;c.lineDashOffset=undefined;c.globalAlpha=2;
    if(c.lineWidth!==5||c.globalAlpha!==1||c.lineDashOffset!==0)return false;
    c.font='italic bold 20.5px JetBrains Mono';const m=c.measureText('Схема');
    return m.width>50&&m.fontBoundingBoxAscent>0&&c.font==='italic 700 20.5px monospace';
})()
JS"))
		return 1;
	surface = registry.surfaceFor(id);
	if (surface is null || pixel(*surface, 24, 5) != 67 || pixel(*surface, 74,
			5) != 194 || pixel(*surface, 160, 30) != 9) {
		puts("FAIL Canvas JS gradient pixels");
		return 1;
	}
	if (!verify(vm, result, q"JS
(() => {
    const canvas=document.getElementById('draw');
    const c=canvas.getContext('2d');
    canvas.width=300; // same-dimension assignment clears pixels and state
    if(canvas.getContext('2d')!==c||c.font!=='10px sans-serif'||c.getLineDash().length!==0)return false;
    c.font='23px JetBrains Mono';
    c.fillText('D Canvas / Кириллица',12,35);
    c.fillStyle='rgba(0,0,0,0.5)';c.fillRect(15,55,100,70);
    c.strokeStyle='black';c.lineWidth=3;c.strokeRect(15,55,100,70);
    c.setLineDash([7,3]);c.beginPath();c.moveTo(115,90);c.lineTo(182,90);c.stroke();
    c.setLineDash([]);
    c.beginPath();c.arc(220,90,40,0,Math.PI*2);c.fillStyle='#aaa';c.fill();c.stroke();
    return true;
})()
JS"))
		return 1;
	surface = registry.surfaceFor(id);
	if (surface is null || pixel(*surface, 1, 1) != 255 || pixel(*surface, 60,
			90) != 127 || pixel(*surface, 220, 90) != 170 || !surface.writePng(argv[3])) {
		puts("FAIL Canvas JS resize/reset/render");
		return 1;
	}
	puts("PASS native JavaScript HTMLCanvasElement/CanvasRenderingContext2D pixels, gradients, clip, transform, font metrics and resize");
	return 0;
}

int main(string[] args)
{
	import std.string : toStringz;

	auto argv = new char*[args.length + 1];
	foreach (i, arg; args)
		argv[i] = cast(char*) arg.toStringz();
	return run(cast(int) args.length, argv.ptr);
}
