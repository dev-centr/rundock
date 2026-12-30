/// The `rundock` command line for people and agents. Every command except
/// `version`, `static-serve`, and `engine run` talks to the engine through
/// `rundock:client` and starts the engine detached when it is not running.
module rundock.cli;

import core.thread : Thread;
import core.time : msecs;
import std.algorithm.searching : canFind, startsWith;
import std.array : join;
import std.conv : to;
import std.file : exists, getcwd, thisExePath;
import std.format : format;
import std.json;
import std.path : absolutePath, buildNormalizedPath;
import std.process : environment, thisProcessID;
import std.stdio : writeln, write, stdout, stderr, File;
import std.string : leftJustify;

import rundock.client;
import rundock.colorize;
import rundock.client.transport : addressInUse;
import rundock.engine.identity : probe;
import rundock.engine.manifest : loadManifest, ManifestException;
import rundock.engine.model : getStr, getLong, getBool;

/// Bad command-line usage (exit code 2).
class UsageException : Exception
{
	this(string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
	}
}

/// Parsed arguments: `--name value`, `--name=value`, `-flag`, positionals, and the command after `--`.
struct Args
{
	string[string] opts;
	string[][string] multiOpts;
	bool[string] flags;
	string[] positional;
	string[] command;
	bool hasCommand;

	/// Option value or default.
	string opt(string name, string def = "") const
	{
		if (auto p = name in opts)
			return *p;
		return def;
	}

	/// All values passed to a repeatable option.
	const(string[]) optList(string name) const
	{
		if (auto p = name in multiOpts)
			return *p;
		return null;
	}

	/// True when a boolean flag was given.
	bool flag(string name) const
	{
		return (name in flags) !is null;
	}
}

private immutable string[] boolFlags = [
	"json", "listen", "live-reload", "yes", "ok", "wait", "create-branch", "refresh",
	"help", "raw", "no-color", "transient", "archive-on-exit", "continue-on-error",
	"archived", "all", "stop-cards", "check", "apply"
];

/// Split `args` (after the subcommand) into options, flags, positionals, and the trailing command.
Args parseArgs(string[] args)
{
	Args a;
	for (size_t i = 0; i < args.length; i++)
	{
		auto s = args[i];
		if (s == "--")
		{
			a.command = args[i + 1 .. $].dup;
			a.hasCommand = true;
			break;
		}
		if (s.length > 1 && s[0] == '-' && !(s.length > 1 && s[1] >= '0' && s[1] <= '9'))
		{
			auto name = s[1] == '-' ? s[2 .. $] : s[1 .. $];
			string value;
			bool hasValue;
			import std.string : indexOf;

			auto eq = name.indexOf('=');
			if (eq > 0)
			{
				value = name[eq + 1 .. $];
				name = name[0 .. eq];
				hasValue = true;
			}
			if (boolFlags.canFind(name) && !hasValue)
			{
				a.flags[name] = true;
				continue;
			}
			if (name == "failed")
			{
				// `--failed "reason"` (reason optional)
				a.flags["failed"] = true;
				if (hasValue)
					a.opts["failed"] = value;
				else if (i + 1 < args.length && !args[i + 1].startsWith("-"))
					a.opts["failed"] = args[++i];
				continue;
			}
			if (!hasValue)
			{
				if (i + 1 >= args.length)
					throw new UsageException("option --" ~ name ~ " needs a value");
				value = args[++i];
			}
			a.opts[name] = value;
			a.multiOpts[name] ~= value;
			continue;
		}
		a.positional ~= s;
	}
	return a;
}

/// Terminal that started this CLI, recorded as the card's initiator (SM-6).
string terminalHint()
{
	auto tp = environment.get("TERM_PROGRAM", "");
	string t;
	if (tp.length)
		t = tp;
	else if (environment.get("WT_SESSION", "").length)
		t = "Windows Terminal";
	else if (environment.get("VSCODE_PID", "").length)
		t = "VS Code";
	else
		t = "console";
	return t ~ " (rundock pid " ~ thisProcessID.to!string ~ ")";
}

private RundockClient connect()
{
	return RundockClient.connectOrStart(thisExePath());
}

private void printJson(JSONValue j)
{
	writeln(j.toPrettyString());
}

private string asOf(const Args a)
{
	auto v = a.opt("as");
	if (!v.length)
		v = environment.get("RUNDOCK_AS", "");
	return v;
}

/// One-line summary of a card.
string cardLine(const JSONValue c)
{
	auto subs = getLong(c, "connectedSubscribers").to!string ~ "/" ~ c["subscribers"].array.length.to!string;
	auto url = getStr(c, "url");
	string extra;
	if (getStr(c, "kind") == "cli-run" && getLong(c, "runCount") > 0 && getStr(c, "status") != "running")
		extra = " exit " ~ getLong(c, "exitCode").to!string ~ (getBool(c, "stale") ? " STALE" : "");
	auto push = getStr(c, "pushState");
	if (push != "idle")
		extra ~= " push:" ~ push;
	return format("%s %s %s %s subs %s%s%s", getStr(c, "id").leftJustify(10), getStr(c, "status").leftJustify(10),
		getStr(c, "key").leftJustify(36), url.length ? url : "-", subs,
		getLong(c, "pid") ? " pid " ~ getLong(c, "pid").to!string : "", extra);
}

private void printCards(const JSONValue[] cards)
{
	const(JSONValue)[] active, stopped;
	foreach (c; cards)
		(getStr(c, "section") == "active" ? active : stopped) ~= c;
	if (!cards.length)
	{
		writeln("Nothing is docked. Start something with `rundock ensure`, `rundock serve`, `rundock folder`, `rundock app`, or `rundock run`.");
		return;
	}
	foreach (c; active)
		writeln(cardLine(c));
	if (stopped.length)
	{
		if (active.length)
			writeln();
		writeln("Stopped:");
		foreach (c; stopped)
			writeln(cardLine(c));
	}
}

/// SM-6 style report after starting or reusing a card. Log path last.
private void printStarted(const JSONValue c, string action, string was = "")
{
	auto id = getStr(c, "id");
	writeln(id, " ", action, getLong(c, "pid") ? " (pid " ~ getLong(c, "pid").to!string ~ ")" : "");
	writeln("  card:    ", getStr(c, "key"));
	if (was.length)
		writeln("  was:     ", was);
	if (getStr(c, "url").length)
		writeln("  url:     ", getStr(c, "url"));
	auto wt = c["worktree"];
	if (getStr(wt, "path").length)
		writeln("  tree:    ", getStr(wt, "path"), getStr(wt, "branch").length ? " [" ~ getStr(wt, "branch") ~ "]" : "");
	auto ini = c["initiator"];
	auto by = getStr(ini, "harness").length ? getStr(ini, "harness") ~ ":" ~ getStr(ini, "chatId") : "you";
	writeln("  from:    ", by, getStr(ini, "terminal").length ? " via " ~ getStr(ini, "terminal") : "");
	writeln("  subs:    ", getLong(c, "connectedSubscribers"), " connected of ", c["subscribers"].array.length);
	writeln("  stop:    rundock stop \"", id, "\"");
	writeln("  status:  rundock status");
	writeln("  log:     ", getStr(c, "logPath"));
}

private string[] splitInlineCmd(string line)
{
	import std.string : strip;

	string[] out_;
	string cur;
	char quote = 0;
	bool has;
	foreach (ch; line.strip)
	{
		if (quote != 0)
		{
			if (ch == quote)
				quote = 0;
			else
				cur ~= ch;
		}
		else if (ch == '"' || ch == '\'')
		{
			quote = ch;
			has = true;
		}
		else if (ch == ' ' || ch == '\t')
		{
			if (has || cur.length)
				out_ ~= cur;
			cur = "";
			has = false;
		}
		else
			cur ~= ch;
	}
	if (has || cur.length)
		out_ ~= cur;
	return out_;
}

private JSONValue parseInlineSteps(const string[] specs)
{
	import std.string : indexOf, strip;

	JSONValue[] arr;
	foreach (raw; specs)
	{
		auto s = raw.strip;
		string label;
		string cmdStr = s;
		auto colon = s.indexOf("::");
		if (colon > 0)
		{
			label = s[0 .. cast(size_t) colon].strip;
			cmdStr = s[cast(size_t) colon + 2 .. $].strip;
		}
		else
		{
			auto c1 = s.indexOf('=');
			if (c1 > 0 && !s[0 .. cast(size_t) c1].canFind(' '))
			{
				label = s[0 .. cast(size_t) c1].strip;
				cmdStr = s[cast(size_t) c1 + 1 .. $].strip;
			}
		}
		auto argv = splitInlineCmd(cmdStr);
		if (!argv.length)
			throw new UsageException("empty --step command: " ~ raw);
		JSONValue st = JSONValue.emptyObject;
		if (label.length)
			st["label"] = label;
		st["command"] = JSONValue(argv);
		arr ~= st;
	}
	return JSONValue(arr);
}

private JSONValue specParams(const Args a, string kind)
{
	JSONValue p = JSONValue.emptyObject;
	foreach (k; ["project", "variant", "name", "branch", "worktree", "port", "icon", "purpose", "group-id"])
		if (a.opt(k).length)
			p[k == "group-id" ? "groupId" : k] = a.opt(k);
	if (a.opt("worktree").length)
		p["worktree"] = buildNormalizedPath(absolutePath(a.opt("worktree")));
	if (kind.length)
		p["kind"] = kind;
	else if (a.opt("kind").length)
		p["kind"] = a.opt("kind");
	if (a.hasCommand)
		p["command"] = JSONValue(a.command);
	if (a.opt("steps-json").length)
	{
		try
			p["steps"] = parseJSON(a.opt("steps-json"));
		catch (Exception e)
			throw new UsageException("invalid --steps-json: " ~ e.msg);
	}
	else if (a.opt("steps-file").length)
	{
		import std.file : readText;

		auto path = a.opt("steps-file");
		if (!exists(path))
			throw new UsageException("steps file not found: " ~ path);
		try
			p["steps"] = parseJSON(readText(path));
		catch (Exception e)
			throw new UsageException("invalid JSON in " ~ path ~ ": " ~ e.msg);
	}
	else if (a.optList("step").length)
	{
		p["steps"] = parseInlineSteps(a.optList("step"));
	}
	if (a.flag("continue-on-error"))
		p["continueOnError"] = true;
	if (a.flag("transient"))
		p["transient"] = true;
	if (a.flag("archive-on-exit"))
	{
		p["archiveOnExit"] = true;
		p["transient"] = true;
	}
	p["cwd"] = getcwd();
	p["terminal"] = terminalHint();
	auto as = asOf(a);
	if (as.length)
		p["as"] = as;
	if (a.flag("create-branch"))
		p["createBranch"] = true;
	if (a.flag("live-reload"))
		p["liveReload"] = true;
	if (a.opt("env").length)
	{
		import std.array : split;
		import std.string : indexOf;

		JSONValue e = JSONValue.emptyObject;
		foreach (kv; a.opt("env").split(";"))
		{
			auto i = kv.indexOf('=');
			if (i > 0)
				e[kv[0 .. i]] = kv[i + 1 .. $];
		}
		p["env"] = e;
	}
	return p;
}

private __gshared bool interrupted;

private void installInterrupt()
{
	version (Windows)
	{
		import core.sys.windows.windef : BOOL, DWORD, TRUE;
		import core.sys.windows.wincon : SetConsoleCtrlHandler;

		extern (Windows) static BOOL handler(DWORD) nothrow
		{
			interrupted = true;
			return TRUE;
		}

		SetConsoleCtrlHandler(&handler, TRUE);
	}
	else version (Posix)
	{
		import core.sys.posix.signal : signal, SIGINT;

		extern (C) static void handler(int) nothrow @nogc
		{
			interrupted = true;
		}

		signal(SIGINT, &handler);
	}
}

/// How to print card output: `--raw`, `--no-color` / `NO_COLOR`, or muted color on a terminal.
/// `--theme light` tunes the colors for a light terminal (default dark).
private OutputStream outputStream(const Args a)
{
	auto tty = stdoutIsTerminal();
	auto mode = pickOutputMode(a.flag("raw"), a.flag("no-color"), environment.get("NO_COLOR"), tty);
	auto depth = mode == OutputMode.color ? detectColorDepthFromEnv() : ColorDepth.none;
	if (mode == OutputMode.color && depth == ColorDepth.none)
		mode = OutputMode.plain;
	auto theme = a.opt("theme", environment.get("RUNDOCK_THEME", "dark"));
	if (theme != "dark" && theme != "light")
		throw new UsageException("--theme takes dark or light");
	return OutputStream(mode, depth, theme == "light");
}

/// Stream `logPath` from byte `from` until `done()` returns true (or Ctrl-C).
private void follow(string logPath, long from, bool delegate() done, bool stopOnInterrupt,
	void delegate() onInterrupt, OutputStream os)
{
	scope (exit)
	{
		write(os.finish());
		stdout.flush();
	}
	ulong pos = from < 0 ? 0 : cast(ulong) from;
	bool finishing;
	while (true)
	{
		if (exists(logPath))
		{
			auto f = File(logPath, "rb");
			auto size = f.size;
			if (size > pos)
			{
				f.seek(pos);
				auto buf = new ubyte[cast(size_t)(size - pos)];
				auto got = f.rawRead(buf);
				write(os.feed(cast(const(char)[]) got));
				stdout.flush();
				pos += got.length;
			}
			else
			{
				write(os.idle());
				stdout.flush();
			}
		}
		if (finishing)
			break;
		if (interrupted && stopOnInterrupt)
		{
			onInterrupt();
			finishing = true;
			continue;
		}
		if (done())
		{
			finishing = true;
			Thread.sleep(150.msecs);
			continue;
		}
		Thread.sleep(250.msecs);
	}
}

/// Wait for a card to leave `running`/`starting`, streaming its log. Returns the card JSON.
private JSONValue waitForRun(RundockClient rd, JSONValue card, const Args a)
{
	auto id = getStr(card, "id");
	JSONValue last = card;
	follow(getStr(card, "logPath"), getLong(card, "logOffset"), () {
		JSONValue p = JSONValue.emptyObject;
		p["card"] = id;
		last = rd.call("card.get", p);
		auto st = getStr(last, "status");
		return st != "running" && st != "starting";
	}, false, null, outputStream(a));
	return last;
}

/// Entry point after help interception. Returns the process exit code.
int run(string[] argv)
{
	if (argv.length < 2)
		throw new UsageException("missing command. Run `rundock help` for usage.");
	auto cmd = argv[1];
	auto rest = argv.length > 2 ? argv[2 .. $] : [];
	switch (cmd)
	{
	case "version":
	case "--version":
	case "-v":
		writeln("rundock ", rundockVersion, " (api v", apiVersion, ")");
		return 0;
	case "mcp":
		import rundock.mcp : serveMcp;

		return serveMcp();
	case "static-serve":
		return cmdStaticServe(parseArgs(rest));
	case "engine":
		return cmdEngine(parseArgs(rest));
	case "serve":
		return cmdServe(parseArgs(rest));
	case "folder":
		return cmdStart(parseArgs(rest), "folder-server");
	case "app":
		return cmdStart(parseArgs(rest), "gui");
	case "run":
		return cmdStart(parseArgs(rest), "cli-run");
	case "ensure":
		return cmdEnsure(parseArgs(rest));
	case "rerun":
		return cmdRerun(parseArgs(rest));
	case "restart":
		return cmdRestart(parseArgs(rest));
	case "subscribe":
	case "unsubscribe":
		return cmdSub(cmd, parseArgs(rest));
	case "heartbeat":
		return cmdHeartbeat(parseArgs(rest));
	case "poll":
		return cmdPoll(parseArgs(rest));
	case "push":
		return cmdPush(parseArgs(rest));
	case "stop":
	case "wake":
	case "freeze":
	case "archive":
	case "unarchive":
		return cmdCardAction(cmd, parseArgs(rest));
	case "destroy":
		return cmdDestroy(parseArgs(rest));
	case "status":
	case "state":
		return cmdStatus(parseArgs(rest), "");
	case "cards":
		return cmdCards(parseArgs(rest));
	case "show":
		return cmdShow(parseArgs(rest));
	case "output":
		return cmdOutput(parseArgs(rest));
	case "events":
		return cmdEvents(parseArgs(rest));
	case "indicators":
		auto rd = connect();
		printJson(rd.call("indicators.get"));
		return 0;
	case "settings":
		return cmdSettings(parseArgs(rest));
	case "update":
		return cmdUpdate(parseArgs(rest));
	default:
		throw new UsageException("unknown command '" ~ cmd ~ "'. Run `rundock help` for usage.");
	}
}

private int cmdStaticServe(Args a)
{
	import rundock.engine.statics : runStaticServe;

	if (a.positional.length != 1)
		throw new UsageException("static-serve needs one folder");
	auto port = a.opt("port", environment.get("PORT", ""));
	if (!port.length)
		throw new UsageException("static-serve needs --port");
	return runStaticServe(buildNormalizedPath(absolutePath(a.positional[0])), port.to!ushort, a.flag("live-reload"));
}

private int cmdEngine(Args a)
{
	auto sub = a.positional.length ? a.positional[0] : "status";
	switch (sub)
	{
	case "run":
		import rundock.engine.daemon : runEngine;

		return runEngine();
	case "status":
		auto rd = new RundockClient();
		if (!rd.tryConnect())
		{
			if (addressInUse(rd.address))
			{
				if (a.flag("json"))
					writeln(`{"running":true,"responding":false}`);
				else
					writeln("A Rundock engine owns ", rd.address, " but is not answering (it may be stuck). End the engine process, then run any rundock command to start a fresh one; running cards re-attach.");
				return 1;
			}
			if (a.flag("json"))
				writeln(`{"running":false}`);
			else
				writeln("The Rundock engine is not running. Any rundock command starts it.");
			return 0;
		}
		auto info = rd.call("engine.info");
		if (a.flag("json"))
			printJson(info);
		else
			writeln("Rundock engine ", getStr(info, "version"), " pid ", getLong(info, "pid"), "\n  pipe: ",
				getStr(info, "pipe"), "\n  http: ", getLong(info, "httpPort") ? "http://127.0.0.1:"
				~ getLong(info, "httpPort").to!string ~ "/v1/state" : "off", "\n  live cards: ",
				getLong(info, "liveCards"), "\n  state: ", getStr(info, "stateDir"));
		return 0;
	case "stop":
		auto rd = new RundockClient();
		if (!rd.tryConnect())
		{
			writeln("The Rundock engine is not running.");
			return 0;
		}
		JSONValue ep = JSONValue.emptyObject;
		if (a.flag("stop-cards"))
			ep["stopCards"] = true;
		rd.call("engine.stop", ep);
		if (a.flag("stop-cards"))
			writeln("Stopping the Rundock engine and all running cards; cards and subscriber lists are kept.");
		else
			writeln("Stopping the Rundock engine. Running cards stay alive and will re-attach when the engine restarts.");
		return 0;
	default:
		throw new UsageException("engine takes run, status, or stop");
	}
}

private int cmdServe(Args a)
{
	if (a.positional.length && a.positional[0] == "status")
		return cmdStatus(a, "server");
	if (a.positional.length && a.positional[0] == "stop")
	{
		auto rd = connect();
		string target;
		if (a.positional.length >= 2)
		{
			target = a.positional[1 .. $].join(" ");
			if (!target.startsWith("server"))
				target = "server " ~ target;
		}
		else
		{
			auto st = rd.state();
			string[] live;
			foreach (c; st["cards"].array)
				if (getStr(c, "idSpace") == "server" && ["running", "starting", "frozen"].canFind(getStr(c, "status")))
					live ~= getStr(c, "id");
			if (live.length == 0)
			{
				writeln("No server is running.");
				return 0;
			}
			if (live.length > 1)
				throw new UsageException("more than one server is running (" ~ live.join(", ")
					~ "); name one: rundock serve stop 1");
			target = live[0];
		}
		JSONValue p = JSONValue.emptyObject;
		p["card"] = target;
		auto c = rd.call("cards.stop", p);
		writeln(getStr(c, "id"), " stopped. The card, its subscribers, and its log are kept: ", getStr(c, "logPath"));
		return 0;
	}
	return cmdStart(a, "server");
}

private int cmdStart(Args a, string kind)
{
	if (kind == "server")
		requireRunnable(a, "serve");
	auto p = specParams(a, kind);
	if (kind == "folder-server")
	{
		if (a.positional.length != 1)
			throw new UsageException("folder needs one folder: rundock folder build/site --live-reload");
		p["serveDir"] = buildNormalizedPath(absolutePath(a.positional[0]));
	}
	else if (!a.hasCommand && kind != "server" && !("steps" in p.object))
		throw new UsageException(kind == "gui" ? "app needs a command after --: rundock app -- code ."
			: "run needs a command after -- or --step / --steps-json: rundock run --name test -- dub test");
	auto rd = connect();
	auto r = rd.call("cards.start", p);
	auto c = r["card"];
	if (a.flag("json") && !a.flag("wait") && !a.flag("listen"))
	{
		printJson(r);
		return 0;
	}
	if (!a.flag("json"))
		printStarted(c, getStr(r, "action"));
	if (kind == "cli-run" && a.flag("wait"))
	{
		auto done = waitForRun(rd, c, a);
		if (a.flag("json"))
			printJson(done);
		else
			writeln("== ", getStr(done, "id"), " ", getStr(done, "status"), " (exit ", getLong(done, "exitCode"), ")");
		return cast(int) getLong(done, "exitCode");
	}
	if (a.flag("listen"))
	{
		// SM-7: attached mode. Ctrl-C stops the instance; the card is kept.
		installInterrupt();
		auto id = getStr(c, "id");
		follow(getStr(c, "logPath"), getLong(c, "logOffset"), () {
			JSONValue q = JSONValue.emptyObject;
			q["card"] = id;
			auto now = rd.call("card.get", q);
			auto st = getStr(now, "status");
			return !(st == "running" || st == "starting" || st == "frozen");
		}, true, () {
			JSONValue q = JSONValue.emptyObject;
			q["card"] = id;
			rd.call("cards.stop", q);
			writeln("\n", id, " stopped (Ctrl-C).");
		}, outputStream(a));
	}
	return 0;
}

/// `ensure` and `serve` need something to run: a command after `--`, steps, or a card declared in
/// `.devcentr.sdl`. Without one, fail now with usage rather than ask the engine.
private void requireRunnable(const Args a, string cmd)
{
	if (a.command.length || a.opt("steps-json").length || a.opt("steps-file").length || a.optList("step").length)
		return;
	if (a.opt("kind") == "folder-server" || a.opt("branch").length || a.opt("worktree").length)
		return; // the engine resolves these against another checkout
	string[] dirs = [getcwd()];
	try
	{
		auto wt = probe(getcwd());
		if (wt.path.length && wt.path != dirs[0])
			dirs ~= wt.path;
	}
	catch (Exception)
	{
	}
	foreach (d; dirs)
	{
		try
		{
			auto m = loadManifest(d);
			foreach (mc; m.cards)
				if (mc.command.length || mc.steps.length || mc.serveDir.length)
					return;
		}
		catch (ManifestException)
			return; // let the engine report the broken manifest
		catch (Exception)
		{
		}
	}
	throw new UsageException(usageFor(cmd));
}

/// The usage block printed (to stderr, exit 2) when `ensure` or `serve` has nothing to run.
string usageFor(string cmd)
{
	string head = cmd ~ " needs a command to run, and none was given after `--` or declared in .devcentr.sdl.";
	if (cmd == "serve")
		return head ~ "\n\nusage: rundock serve [--project P] [--variant V] [--name N] [--port auto|N] [-listen] -- <command>"
			~ "\n       rundock serve status | stop [N]"
			~ "\nexample: rundock serve --name web -- pnpm dev --port {port}"
			~ "\nRun `rundock help serve` for details.";
	return head ~ "\n\nusage: rundock ensure [--project P] [--variant V] [--name N] [--branch B | --worktree PATH] [--port auto|N] --as harness:chatId [-json] -- <command>"
		~ "\n       rundock ensure ... (--step \"Label::cmd ...\" ... | --steps-json JSON | --steps-file PATH)"
		~ "\nexample: rundock ensure --project FTN --branch fix-nav --as harness:chat-42 -- pnpm dev --port {port}"
		~ "\nRun `rundock help ensure` for details.";
}

private int cmdEnsure(Args a)
{
	requireRunnable(a, "ensure");
	auto p = specParams(a, "");
	auto rd = connect();
	auto r = rd.call("cards.ensure", p);
	if (a.flag("json"))
		printJson(r);
	else
		printStarted(r["card"], getStr(r, "action"));
	return 0;
}

private string needCard(const Args a, string usage)
{
	if (!a.positional.length)
		throw new UsageException(usage);
	return a.positional.join(" ");
}

private int cmdRerun(Args a)
{
	auto card = needCard(a, "rerun needs a card: rundock rerun \"run 1\"");
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	p["card"] = card;
	if (asOf(a).length)
		p["as"] = asOf(a);
	auto c = rd.call("cards.rerun", p);
	if (a.flag("wait"))
	{
		auto done = waitForRun(rd, c, a);
		if (a.flag("json"))
			printJson(done);
		else
			writeln("== ", getStr(done, "id"), " ", getStr(done, "status"), " (exit ", getLong(done, "exitCode"), ")");
		return cast(int) getLong(done, "exitCode");
	}
	if (a.flag("json"))
		printJson(c);
	else
		printStarted(c, "re-run");
	return 0;
}

private int cmdRestart(Args a)
{
	auto card = needCard(a, "restart needs a card id or name: rundock restart \"server 1\"  (or: rundock restart web)");
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	p["card"] = card;
	if (asOf(a).length)
		p["as"] = asOf(a);
	auto r = rd.call("cards.restart", p);
	if (a.flag("json"))
	{
		printJson(r);
		return 0;
	}
	auto prev = getLong(r, "previousPid");
	string was;
	if (getBool(r, "wasRunning") && prev)
		was = "stopped pid " ~ prev.to!string ~ " and its process tree";
	else
		was = "was not running";
	printStarted(r["card"], "restarted", was);
	return 0;
}

private int cmdCards(Args a)
{
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	if (a.flag("refresh"))
		p["refresh"] = true;
	bool wantArchived = a.flag("archived") || a.flag("all");
	if (wantArchived)
		p["includeArchived"] = true;
	auto st = rd.call("state.get", p);
	JSONValue[] cards;
	foreach (c; st["cards"].array)
	{
		if (a.flag("archived") && !a.flag("all") && !getBool(c, "archived"))
			continue;
		if (a.opt("project").length && getStr(c, "project") != a.opt("project"))
			continue;
		cards ~= c;
	}
	if (a.flag("json"))
	{
		JSONValue o = JSONValue.emptyObject;
		o["seq"] = st["seq"];
		o["cards"] = JSONValue(cards);
		printJson(o);
		return 0;
	}
	write(cardsTable(cards));
	return 0;
}

/// The `rundock cards` listing: id, name, status, pid, and url, or a hint when nothing is docked.
string cardsTable(const JSONValue[] cards)
{
	if (!cards.length)
		return "No cards. Start one with `rundock ensure`, `rundock serve`, `rundock folder`, `rundock app`, or `rundock run`.\n";
	string[][] rows = [["ID", "NAME", "STATUS", "PID", "URL"]];
	foreach (c; cards)
	{
		auto pid = getLong(c, "pid");
		auto name = getStr(c, "name");
		rows ~= [getStr(c, "id"), name.length ? name : "-", getStr(c, "status"), pid ? pid.to!string : "-",
			getStr(c, "url").length ? getStr(c, "url") : "-"];
	}
	size_t[5] w;
	foreach (r; rows)
		foreach (i, cell; r)
			if (cell.length > w[i])
				w[i] = cell.length;
	string o;
	foreach (r; rows)
	{
		string line;
		foreach (i, cell; r)
			line ~= i + 1 < r.length ? cell.leftJustify(w[i] + 2) : cell;
		o ~= line ~ "\n";
	}
	return o;
}

private int cmdSub(string cmd, Args a)
{
	auto card = needCard(a, cmd ~ " needs a card and --as harness:chatId");
	auto as = asOf(a);
	if (!as.length)
		throw new UsageException(cmd ~ " needs --as harness:chatId");
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	p["card"] = card;
	p["as"] = as;
	if (a.opt("purpose").length)
		p["purpose"] = a.opt("purpose");
	auto c = rd.call("sub." ~ cmd, p);
	if (a.flag("json"))
		printJson(c);
	else
		writeln(getStr(c, "id"), ": ", as, cmd == "subscribe" ? " connected" : " disconnected (kept on the card)",
			"; section ", getStr(c, "section"), ", status ", getStr(c, "status"));
	return 0;
}

private int cmdHeartbeat(Args a)
{
	auto as = asOf(a);
	if (!as.length)
		throw new UsageException("heartbeat needs --as harness:chatId");
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	p["as"] = as;
	auto r = rd.call("sub.heartbeat", p);
	if (a.flag("json"))
		printJson(r);
	else
		writeln(as, ": ", getLong(r, "subscriptions"), " subscription(s) marked connected");
	return 0;
}

private int cmdPoll(Args a)
{
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	auto mine = a.opt("mine", asOf(a));
	if (mine.length)
		p["as"] = mine;
	if (a.opt("project").length)
		p["project"] = a.opt("project");
	if (a.flag("refresh"))
		p["refresh"] = true;
	auto r = rd.call("poll", p);
	if (a.flag("json"))
	{
		printJson(r);
		return 0;
	}
	printCards(r["cards"].array);
	foreach (o; r["pushOffers"].array)
		writeln("\nPush lock offered to you on ", getStr(o, "id"), " (", getStr(o, "card"), ") until ",
			getStr(o, "expiresAt"), "\n  claim: ", getStr(o, "claim"));
	return 0;
}

private int cmdPush(Args a)
{
	if (!a.positional.length)
		throw new UsageException("push needs request, claim, release, or result");
	auto sub = a.positional[0];
	auto rest = a.positional[1 .. $];
	if (!rest.length)
		throw new UsageException("push " ~ sub ~ " needs a card");
	string method;
	switch (sub)
	{
	case "request":
		method = "push.request";
		break;
	case "claim":
		method = "push.claim";
		break;
	case "release":
	case "decline":
		method = "push.release";
		break;
	case "result":
		method = "push.result";
		break;
	default:
		throw new UsageException("push takes request, claim, release, or result");
	}
	auto as = asOf(a);
	if (sub != "request" && !as.length)
		throw new UsageException("push " ~ sub ~ " needs --as harness:chatId");
	JSONValue p = JSONValue.emptyObject;
	p["card"] = rest.join(" ");
	if (as.length)
		p["as"] = as;
	if (sub == "result")
	{
		if (a.flag("ok") == a.flag("failed"))
			throw new UsageException("push result needs exactly one of --ok or --failed \"reason\"");
		p["ok"] = a.flag("ok");
		p["reason"] = a.opt("failed", a.opt("reason"));
	}
	auto rd = connect();
	auto r = rd.call(method, p);
	if (a.flag("json"))
		printJson(r);
	else
	{
		auto st = getStr(r, "state");
		string line = "push " ~ st;
		if (st == "push-waiting")
			line ~= ": offered to " ~ getStr(r, "offeredTo");
		if (st == "claimed")
			line ~= ": held by " ~ getStr(r, "holder");
		if (getStr(r, "reason").length)
			line ~= " (" ~ getStr(r, "reason") ~ ")";
		writeln(line);
	}
	return 0;
}

private int cmdCardAction(string cmd, Args a)
{
	auto card = needCard(a, cmd ~ " needs a card, for example: rundock " ~ cmd ~ " \"server 1\"");
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	p["card"] = card;
	if (asOf(a).length)
		p["as"] = asOf(a);
	auto c = rd.call("cards." ~ cmd, p);
	if (a.flag("json"))
		printJson(c);
	else
		writeln(cardLine(c));
	return 0;
}

private int cmdDestroy(Args a)
{
	auto card = needCard(a, "destroy needs a card");
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	p["card"] = card;
	p["confirm"] = a.flag("yes");
	auto r = rd.call("cards.destroy", p);
	if (a.flag("json"))
		printJson(r);
	else
		writeln("destroyed ", getStr(r, "destroyed"));
	return 0;
}

private int cmdStatus(Args a, string onlySpace)
{
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	if (a.flag("refresh"))
		p["refresh"] = true;
	bool wantArchived = a.flag("archived") || a.flag("all");
	if (wantArchived)
		p["includeArchived"] = true;
	auto st = rd.call("state.get", p);
	JSONValue[] cards;
	foreach (c; st["cards"].array)
	{
		if (a.flag("archived") && !a.flag("all") && !getBool(c, "archived"))
			continue;
		if (onlySpace.length && getStr(c, "idSpace") != onlySpace)
			continue;
		if (a.opt("project").length && getStr(c, "project") != a.opt("project"))
			continue;
		cards ~= c;
	}
	if (a.flag("json"))
	{
		JSONValue o = JSONValue.emptyObject;
		o["seq"] = st["seq"];
		o["cards"] = JSONValue(cards);
		if (auto ac = "archivedCount" in st.object)
			o["archivedCount"] = *ac;
		printJson(o);
		return 0;
	}
	printCards(cards);
	auto archivedCount = getLong(st, "archivedCount");
	if (!wantArchived && archivedCount > 0)
		writeln("\n(", archivedCount, " archived run(s) hidden; run `rundock status --archived` to view)");
	return 0;
}

private int cmdShow(Args a)
{
	auto card = needCard(a, "show needs a card");
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	p["card"] = card;
	printJson(rd.call("card.get", p));
	return 0;
}

private int cmdOutput(Args a)
{
	auto card = needCard(a, "output needs a card");
	auto rd = connect();
	JSONValue p = JSONValue.emptyObject;
	p["card"] = card;
	p["tail"] = a.opt("tail", "50").to!long;
	auto r = rd.call("card.output", p);
	if (a.flag("json"))
		printJson(r);
	else
	{
		auto os = outputStream(a);
		// `text` is the log as stored; colorizing it here also works with an older engine.
		auto text = getStr(r, "text");
		if (text.length)
			write(os.feed(text ~ "\n"), os.finish());
		writeln("== log: ", getStr(r, "logPath"));
	}
	return 0;
}

private int cmdEvents(Args a)
{
	auto rd = connect();
	auto r = rd.eventsSince(a.opt("since", "0").to!long, a.opt("wait", "0").to!long);
	if (a.flag("json"))
	{
		printJson(r);
		return 0;
	}
	foreach (e; r["events"].array)
		writeln(getLong(e, "seq"), " ", getStr(e, "ts"), " ", getStr(e, "type"), " ", getStr(e, "cardId"), " ", e["data"].toString());
	return 0;
}

private bool parseStrictBool(string flag, string raw)
{
	import std.string : strip, toLower;

	auto v = raw.strip.toLower;
	if (v == "true" || v == "1" || v == "yes")
		return true;
	if (v == "false" || v == "0" || v == "no")
		return false;
	throw new UsageException("--" ~ flag ~ " expects true or false, got '" ~ raw ~ "'");
}

private int cmdSettings(Args a)
{
	auto rd = connect();
	bool hasStopped = ("retain-stopped" in a.opts) !is null;
	bool hasArchived = ("retain-archived" in a.opts) !is null;
	bool hasAutoCheck = ("auto-check-updates" in a.opts) !is null;
	JSONValue r;
	if (hasStopped || hasArchived || hasAutoCheck)
	{
		JSONValue p = JSONValue.emptyObject;
		if (hasStopped)
			p["retainStopped"] = parseStrictBool("retain-stopped", a.opt("retain-stopped"));
		if (hasArchived)
			p["retainArchived"] = parseStrictBool("retain-archived", a.opt("retain-archived"));
		if (hasAutoCheck)
			p["autoCheckUpdates"] = parseStrictBool("auto-check-updates", a.opt("auto-check-updates"));
		r = rd.call("settings.update", p);
	}
	else
	{
		r = rd.call("settings.get");
	}
	if (a.flag("json"))
	{
		printJson(r);
		return 0;
	}
	writeln("retention: ", getStr(r, "mode"),
		" (retainStopped=", getBool(r, "retainStopped"),
		", retainArchived=", getBool(r, "retainArchived"),
		", autoCheckUpdates=", getBool(r, "autoCheckUpdates"), ")");
	auto ps = getLong(r, "prunedStopped");
	auto pa = getLong(r, "prunedArchived");
	if (ps > 0 || pa > 0)
		writeln("pruned: ", ps, " stopped, ", pa, " archived");
	auto path = getStr(r, "settingsPath");
	if (path.length)
		writeln("settings: ", path);
	return 0;
}

private int cmdUpdate(Args a)
{
	auto rd = connect();
	JSONValue r;
	if (a.flag("apply"))
	{
		r = rd.call("updates.apply", JSONValue.emptyObject);
	}
	else
	{
		r = rd.call("updates.check", JSONValue.emptyObject);
	}
	if (a.flag("json"))
	{
		printJson(r);
		return 0;
	}
	writeln(getStr(r, "message"));
	if (getBool(r, "updateAvailable") && getStr(r, "notesUrl").length)
		writeln("notes: ", getStr(r, "notesUrl"));
	if (getBool(r, "applying"))
		writeln("installer: ", getStr(r, "installer"));
	return 0;
}

unittest
{
	auto a = parseArgs(["--project", "FTN", "-json", "--branch=fix-nav", "pos", "--", "pnpm", "dev", "--port", "{port}"]);
	assert(a.opt("project") == "FTN" && a.flag("json") && a.opt("branch") == "fix-nav");
	assert(a.positional == ["pos"] && a.command == ["pnpm", "dev", "--port", "{port}"] && a.hasCommand);
	auto b = parseArgs(["result", "server 1", "--failed", "conflicts in nav.tsx"]);
	assert(b.flag("failed") && b.opt("failed") == "conflicts in nav.tsx");
	auto c = parseArgs(["result", "x", "--ok"]);
	assert(c.flag("ok") && !c.flag("failed"));
	assert(parseStrictBool("retain-stopped", "true") == true);
	assert(parseStrictBool("retain-stopped", "false") == false);
	assert(parseStrictBool("retain-stopped", "1") == true);
	assert(parseStrictBool("retain-stopped", "0") == false);
}
