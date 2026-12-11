/// CLI behavior that needs no engine: usage errors for `ensure`/`serve`, the `cards` table,
/// and the client's refusal to wait forever on an engine that does not answer.
module cli_test;

import core.time : msecs, MonoTime;
import std.file : chdir, getcwd, tempDir, mkdirRecurse, rmdirRecurse, exists;
import std.json;
import std.path : buildPath;
import std.string : indexOf;

import rundock.cli : run, UsageException, cardsTable, usageFor;
import rundock.client.transport;

unittest
{
	// ensure and serve with nothing to run print usage at once instead of contacting the engine.
	auto dir = buildPath(tempDir, "rundock-test-cli-usage");
	if (exists(dir))
		rmdirRecurse(dir);
	mkdirRecurse(dir);
	auto prev = getcwd();
	scope (exit)
	{
		chdir(prev);
		rmdirRecurse(dir);
	}
	chdir(dir);
	foreach (args; [["rundock", "ensure"], ["rundock", "serve"], ["rundock", "ensure", "--project", "FTN", "--as", "h:c"],
		["rundock", "serve", "--name", "web"], ["rundock", "ensure", "--"]])
	{
		auto t0 = MonoTime.currTime;
		string msg;
		try
			run(args);
		catch (UsageException e)
			msg = e.msg;
		assert(msg.length, "usage error expected for " ~ args[1]);
		assert(msg.indexOf("usage: rundock " ~ args[1]) >= 0 && msg.indexOf("Run `rundock help " ~ args[1] ~ "`") >= 0);
		assert(MonoTime.currTime - t0 < 2000.msecs, "must not wait on the engine");
	}
	assert(usageFor("serve") != usageFor("ensure"));
}

unittest
{
	// `rundock cards`: one line per card with id, name, status, pid, and url; a hint when empty.
	assert(cardsTable([]).indexOf("No cards.") == 0);
	auto a = parseJSON(`{"id":"server 1","name":"web","status":"running","pid":4242,"url":"http://localhost:3000/"}`);
	auto b = parseJSON(`{"id":"run 12","name":"smoke","status":"stopped","pid":0,"url":""}`);
	auto t = cardsTable([a, b]);
	import std.string : splitLines;

	auto lines = t.splitLines;
	assert(lines.length == 3);
	assert(lines[0].indexOf("ID") == 0 && lines[0].indexOf("NAME") > 0 && lines[0].indexOf("URL") > 0);
	assert(lines[1].indexOf("server 1") == 0 && lines[1].indexOf("web") > 0 && lines[1].indexOf("running") > 0
		&& lines[1].indexOf("4242") > 0 && lines[1].indexOf("http://localhost:3000/") > 0);
	assert(lines[2].indexOf("run 12") == 0 && lines[2].indexOf("stopped") > 0);
	// Columns line up.
	assert(lines[0].indexOf("NAME") == lines[1].indexOf("web") && lines[0].indexOf("STATUS") == lines[1].indexOf("running"));
}

version (Windows)
{
	unittest
	{
		// A pipe whose server accepts but never answers: the read gives up instead of hanging,
		// and addressInUse sees that something owns the pipe.
		import core.sys.windows.windows;
		import std.utf : toUTF16z;

		auto name = `\\.\pipe\rundock-test-silent-` ~ MonoTime.currTime.ticks.stringof;
		import std.conv : to;

		name = `\\.\pipe\rundock-test-silent-` ~ MonoTime.currTime.ticks.to!string;
		assert(!addressInUse(name));
		auto h = CreateNamedPipeW(name.toUTF16z, 3 /*duplex*/, 0, 4, 4096, 4096, 0, null);
		assert(h != INVALID_HANDLE_VALUE);
		scope (exit)
			CloseHandle(h);
		assert(addressInUse(name));
		auto conn = openConnection(name, 500);
		scope (exit)
			conn.close();
		conn.setReadTimeout(300);
		auto t0 = MonoTime.currTime;
		bool timedOut;
		ubyte[16] buf;
		try
			conn.readSome(buf[]);
		catch (EngineUnavailable e)
			timedOut = e.msg.indexOf("did not answer") >= 0;
		assert(timedOut, "a silent engine must time out");
		assert(MonoTime.currTime - t0 < 3000.msecs);
	}
}
else
{
	unittest
	{
		assert(!addressInUse(buildPath(tempDir, "rundock-test-no-such.sock")));
	}
}