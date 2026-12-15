/// Independent GC and concurrency regression for the native Markdown model.
/// No renderer, QuickJS, physical device or network is involved.
module markdown_gc_test;

import reader.markdown;
import core.memory : GC;
import core.thread : Thread;
import core.sync.barrier : Barrier;
import std.parallelism : TaskPool;
import std.range : iota;
import std.conv : to;
import std.stdio : writefln;
import std.algorithm.searching : canFind;
import std.string : fromStringz;

int main()
{
	Document oldModel;
	assert(parseMarkdown("# Секция\n\n[example][target]\n\n[target]: local.md\n", oldModel));
	auto retained = oldModel;
	assert(parseMarkdown("# Другая секция\n\nreplacement", oldModel));
	assert(oldModel !is retained && oldModel.headings[0].idText == "другая-секция");
	assert(!parseMarkdown(cast(const(char)[])[0xff], oldModel));
	assert(oldModel.headings[0].idText == "другая-секция");
	destroyDocument(oldModel);
	GC.collect();
	assert(oldModel is null && retained.headingCount == 1);
	assert(retained.headings[0].idText == "секция");
	assert(retained.sections[0].htmlText.canFind("local.md"));
	assert(retained.sections[0].html.fromStringz == retained.sections[0].htmlText);

	// Deterministically show that the parser's latest diagnostic is TLS,
	// not mutable process-wide state shared between independent readers.
	auto rendezvous = new Barrier(2);
	bool[2] diagnosed;
	auto invalid = new Thread({
		Document doc;
		assert(!parseMarkdown(cast(const(char)[])[0xff], doc));
		rendezvous.wait();
		diagnosed[0] = markdownError().fromStringz == "Markdown is not valid UTF-8";
		rendezvous.wait();
	});
	auto valid = new Thread({
		Document doc;
		assert(parseMarkdown("# valid\n", doc));
		rendezvous.wait();
		diagnosed[1] = markdownError().fromStringz.length == 0;
		rendezvous.wait();
	});
	invalid.start();
	valid.start();
	invalid.join();
	valid.join();
	assert(diagnosed[0] && diagnosed[1]);

	// Real Phobos workers parse distinct documents simultaneously; returned
	// class objects stay live in the main thread even after the pool exits.
	enum count = 16;
	auto outputs = new Document[count];
	auto threads = new Thread[count];
	auto pool = new TaskPool(3);
	scope (exit)
		pool.finish(true);
	foreach (i; pool.parallel(iota(count), 1)) {
		auto heading = "worker-" ~ i.to!string;
		Document model;
		foreach (repeat; 0 .. 12) {
			assert(parseMarkdown(
					"# " ~ heading ~ "\n\nParagraph **bold**\n\n[link][ref]\n\n[ref]: local.md\n\n# " ~ heading ~ "\n",
					model));
			assert(model.headingCount == 2);
			assert(model.headings[1].idText == heading ~ "-1");
			if (repeat == 6)
				GC.collect();
		}
		outputs[i] = model;
		threads[i] = Thread.getThis;
	}
	pool.finish(true);
	GC.collect();
	bool[Thread] participants;
	foreach (i, model; outputs) {
		assert(model !is null && model.headings[0].idText == "worker-" ~ i.to!string);
		assert(model.sections[0].htmlText.canFind("local.md"));
		participants[threads[i]] = true;
	}
	assert(participants.length >= 2, "parallel parsing did not use a worker");
	writefln("MARKDOWN_GC PASS preserved_snapshot=true tls=true documents=%s threads=%s",
			count, participants.length);
	return 0;
}
