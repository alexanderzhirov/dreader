// Separate actual Chart.js startup stages from painting and publication.
module pbengine.chart.timing;

import core.time : MonoTime;

struct ChartTimings {
	double documentMs, vmMs;
	double platformMs, timersMs, graphemeMs, numberFormatMs;
	double domMs, canvasMs, packMs, importMs, renderMs;
}

double elapsedMs(MonoTime began) nothrow @nogc
{
	return (MonoTime.currTime - began).total!"usecs" / 1_000.0;
}
