/// The card registry: cards, subscribers, push hand-off, process lifecycle,
/// the durable session file (`registry.json`), and the append-only event log
/// (`events.jsonl`). Every client operation lands here under one lock.
module rundock.engine.registry;

import core.sync.condition : Condition;
import core.sync.mutex : Mutex;
import core.thread : Thread;
import core.time : msecs, seconds, MonoTime, Duration;
import std.algorithm.sorting : sort;
import std.array : array;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, rename, write, append;
import std.json;
import std.path : buildPath;
import std.socket : Address;
import std.string : indexOf, replace, splitLines, strip;

import rundock.client.protocol;
import rundock.colorize : colorizedOutput;
import rundock.engine.context : discoverCardContext;
import rundock.engine.discovery;
import rundock.engine.extlog : ExternalStdoutInfo, peekConsoleViaHelper, probeExternalStdout;
import rundock.engine.identity : normPath, probe, samePath;
import rundock.engine.manifest : loadManifest, Manifest, ManifestCard;
import rundock.engine.model;
import rundock.engine.proc;
import rundock.engine.settings;
import rundock.engine.updater;

/// JSON-RPC error codes used by the engine.
enum ErrCode : long
{
	parse = -32700,
	invalidRequest = -32600,
	methodNotFound = -32601,
	invalidParams = -32602,
	domain = -32000,
	notFound = -32004,
	conflict = -32009,
}

/// A domain error surfaced to clients as a JSON-RPC error.
class RpcError : Exception
{
	long code;

	this(long code, string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
		this.code = code;
	}
}

/// Resolved request to create or reuse a card.
struct Spec
{
	string project;
	string variant;
	string name;
	string kind = Kind.server;
	string groupId;
	string icon;
	string cwd;
	string serveDir;
	string readinessHttp;
	string[] command;
	string[string] env;
	string portSpec; /// "auto", a number, or "" (auto for servers)
	bool liveReload;
	BatteryStep[] steps;
	bool continueOnError;
	bool transient;
	bool archiveOnExit;
	Worktree worktree;
	string[string] provenance;
}

/// Who is asking. `harness:chatId` identifies a subscriber.
struct Actor
{
	string harness;
	string chatId;
	string purpose;
	string terminal;
	string via = "rpc";

	/// True when a subscriber identity was supplied.
	bool any() const
	{
		return harness.length && chatId.length;
	}

	/// `harness:chatId`
	string who() const
	{
		return harness ~ ":" ~ chatId;
	}

	/// Parse `harness:chatId` (the chat id may itself contain colons).
	static Actor parse(string s)
	{
		import std.string : indexOf;

		Actor a;
		auto i = s.indexOf(':');
		if (i <= 0 || i == cast(ptrdiff_t) s.length - 1)
		{
			if (s.length)
				throw new RpcError(ErrCode.invalidParams, "--as must be harness:chatId, got '" ~ s ~ "'");
			return a;
		}
		a.harness = s[0 .. i];
		a.chatId = s[i + 1 .. $];
		return a;
	}
}

/// Timing knobs (tests shorten them).
struct Timing
{
	long disconnectMs = 15 * 60 * 1000;
	long offerMs = 5 * 60 * 1000;
	long readinessTimeoutMs = 180 * 1000;
}

/// The registry.
final class Registry
{
	private Mutex mtx;
	private Condition cond;
	private Mutex contextMtx;
	private Condition contextCond;
	private struct CachedContext
	{
		JSONValue value;
		long cachedAtMs;
	}
	private CachedContext[string] contextCache;
	private bool[string] contextInflight;
	private string[string] consolePeekCache;
	private long[string] consolePeekAtMs;
	private string dir_;
	private Launcher launcher;
	private string selfExe;
	private Card[] cards;
	private long[string] nextIds;
	private long seq;
	private JSONValue[] ring;
	private long ringFirst = 1;
	private ProcHandle[string] procs;
	private PendingDiscovery[] pendingDiscoveries;
	private bool[string] dismissedDiscoveryIds;
	private bool initialDiscoveryDone;
	private long lastDiscoveryAt;
	private bool discoveryPollRequested;
	private struct EvictedEntry
	{
		Card card;
		long evictedAt;
	}

	private RetentionSettings retention;
	private EngineUpdater updater;
	private EvictedEntry[] recentEvicted;
	private enum long recentEvictedTtlMs = 60_000;
	private enum size_t recentEvictedMax = 64;
	private bool dirty;
	Timing timing;

	/// Open (or create) the session in `dir`.
	this(string dir, Launcher launcher, string selfExe = "")
	{
		mtx = new Mutex;
		cond = new Condition(mtx);
		contextMtx = new Mutex;
		contextCond = new Condition(contextMtx);
		dir_ = dir;
		this.launcher = launcher;
		this.selfExe = selfExe;
		updater = new EngineUpdater(dir_, selfExe);
		mkdirRecurse(buildPath(dir, "logs"));
		load();
	}

	/// Session directory.
	string dir() const
	{
		return dir_;
	}

	// ------------------------------------------------------------ persistence

	private string registryPath() const
	{
		return buildPath(dir_, "registry.json");
	}

	private string eventsPath() const
	{
		return buildPath(dir_, "events.jsonl");
	}

	private void load()
	{
		synchronized (mtx)
		{
			retention = loadRetentionSettings(dir_);
			long recovered;
			long reattached;
			if (exists(registryPath()))
			{
				auto j = parseJSON(readText(registryPath()));
				seq = getLong(j, "seq");
				if (auto n = "nextIds" in j.object)
					foreach (k, v; n.object)
						nextIds[k] = v.integer;
				auto discCfg = loadDiscoveryConfig(dir_);
				if (auto cs = "cards" in j.object)
					foreach (e; cs.array)
					{
						auto c = cardFromJson(e);
						if (c.observed)
						{
							auto v = (c.kind == Kind.server || c.port > 0)
								? evaluateDiscoveryPath(discCfg, c.exePath, c.cwd, c.port)
								: evaluateBinaryDiscoveryPath(discCfg, c.exePath, c.cwd);
							if (v == PathVerdict.excluded)
							{
								JSONValue d = JSONValue.emptyObject;
								d["reason"] = "excluded by discovery rules";
								emitLocked("card.destroyed", c, d);
								continue;
							}
						}
						if (c.live)
						{
							ProcHandle attached;
							if (c.pid > 0 && launcher !is null)
								attached = launcher.reattach(c.pid, c.processCreateTime, c.jobName);
							if (attached !is null)
							{
								procs[c.key] = attached;
								if (attached.createTime)
									c.processCreateTime = attached.createTime;
								if (attached.jobName.length)
									c.jobName = attached.jobName;
								reattached++;
							}
							else
							{
								c.status = "stopped";
								c.pid = 0;
								c.processCreateTime = 0;
								c.jobName = "";
								c.endedAt = nowMs();
								c.lastReason = "process ended while the engine was down";
								foreach (ref st; c.steps)
								{
									if (st.status == "running")
									{
										st.status = "stopped";
										st.pid = 0;
										st.endedAt = c.endedAt;
									}
								}
								c.currentStep = -1;
								recovered++;
							}
						}
						if (c.push.state == "push-waiting" || c.push.state == "claimed")
							c.push.offeredAt = nowMs(); // fresh offer window after restart
						if (c.archived)
						{
							if (!retention.retainArchived)
							{
								JSONValue d = JSONValue.emptyObject;
								d["reason"] = "archive history disabled";
								emitLocked("card.destroyed", c, d);
								continue;
							}
						}
						else if (!c.live)
						{
							if (!retention.retainStopped)
							{
								JSONValue d = JSONValue.emptyObject;
								d["reason"] = "stopped history disabled";
								emitLocked("card.destroyed", c, d);
								continue;
							}
						}
						if (c.observed)
						{
							backfillObservedManifestLocked(c);
							if (manifestDefinesObserved(c))
							{
								c.transient = false;
								c.provenance["profile"] = "devcentr.sdl";
							}
							else
							{
								c.transient = true;
								c.provenance["profile"] = "none";
								if (!c.live)
								{
									JSONValue d = JSONValue.emptyObject;
									d["reason"] = "detected server stopped with no profile in .devcentr.sdl";
									emitLocked("card.destroyed", c, d);
									continue;
								}
							}
						}
						cards ~= c;
					}
			}
			if (exists(eventsPath()))
			{
				auto lines = readText(eventsPath()).splitLines;
				auto from = lines.length > 10_000 ? lines.length - 10_000 : 0;
				foreach (l; lines[from .. $])
				{
					if (!l.strip.length)
						continue;
					try
					{
						auto e = parseJSON(l);
						ring ~= e;
						auto s = getLong(e, "seq");
						if (s > seq)
							seq = s;
					}
					catch (Exception)
					{
					}
				}
				if (ring.length)
					ringFirst = getLong(ring[0], "seq");
			}
			JSONValue d = JSONValue.emptyObject;
			d["recoveredStopped"] = recovered;
			d["reattached"] = reattached;
			d["cards"] = cards.length;
			emitLocked("engine.started", null, d);
			saveLocked();
		}
	}

	private void saveLocked()
	{
		JSONValue j = JSONValue.emptyObject;
		j["schema"] = cardSchema;
		j["seq"] = seq;
		JSONValue ids = JSONValue.emptyObject;
		foreach (k, v; nextIds)
			ids[k] = v;
		j["nextIds"] = ids;
		JSONValue[] cs;
		foreach (c; cards)
			cs ~= toJson(c);
		j["cards"] = JSONValue(cs);
		auto tmp = registryPath() ~ ".tmp";
		write(tmp, j.toPrettyString() ~ "\n");
		rename(tmp, registryPath());
		dirty = false;
	}

	private void emitLocked(string type, Card c, JSONValue data = JSONValue.emptyObject)
	{
		seq++;
		JSONValue e = JSONValue.emptyObject;
		e["v"] = apiVersion;
		e["seq"] = seq;
		e["ts"] = iso(nowMs());
		e["type"] = type;
		e["card"] = c is null ? "" : c.key;
		e["cardId"] = c is null ? "" : c.shortId;
		e["data"] = data;
		append(eventsPath(), e.toString() ~ "\n");
		ring ~= e;
		if (ring.length > 10_000)
		{
			ring = ring[$ - 10_000 .. $].dup;
		}
		ringFirst = getLong(ring[0], "seq");
		dirty = true;
		cond.notifyAll();
	}

	// ------------------------------------------------------------ lookup

	private Card byKey(string key)
	{
		foreach (c; cards)
			if (c.key == key)
				return c;
		return null;
	}

	/// Resolve a card reference: full key, `server 3` / `server-3` / `server:3`, or a bare number.
	private Card resolveLocked(string ref_)
	{
		import std.string : indexOf;
		import std.ascii : isDigit;

		auto r = ref_.strip;
		if (!r.length)
			throw new RpcError(ErrCode.invalidParams, "missing card reference");
		if (auto c = byKey(r))
			return c;
		string space;
		string num = r;
		foreach (sep; [" ", "-", ":", "#"])
		{
			auto i = r.indexOf(sep);
			if (i > 0)
			{
				space = r[0 .. i];
				num = r[i + 1 .. $].strip;
				break;
			}
		}
		bool numeric = num.length > 0;
		foreach (ch; num)
			if (!isDigit(ch))
				numeric = false;
		if (numeric)
		{
			auto n = num.to!long;
			Card hit;
			foreach (c; cards)
				if (c.id == n && (!space.length || c.idSpace == space))
				{
					if (hit !is null)
						throw new RpcError(ErrCode.invalidParams, "'" ~ r ~ "' is ambiguous; use "
							~ hit.shortId ~ " or " ~ c.shortId);
					hit = c;
				}
			if (hit !is null)
				return hit;
		}
		// A card name (`web`), when exactly one card has it.
		{
			import std.uni : sicmp;
			import std.array : join;

			Card[] named;
			foreach (c; cards)
				if (c.name.length && sicmp(c.name, r) == 0)
					named ~= c;
			if (named.length == 1)
				return named[0];
			if (named.length > 1)
			{
				string[] ids;
				foreach (c; named)
					ids ~= c.shortId;
				throw new RpcError(ErrCode.invalidParams, "name '" ~ r ~ "' matches more than one card ("
					~ ids.join(", ") ~ "); use an id such as '" ~ named[0].shortId ~ "'");
			}
		}
		throw new RpcError(ErrCode.notFound, "no card '" ~ r ~ "'. Run `rundock cards` to list cards.");
	}

	private Subscriber* touch(Card c, const Actor a, bool add)
	{
		if (!a.any)
			return null;
		auto now = nowMs();
		auto i = c.findSubscriber(a.who);
		if (i < 0)
		{
			if (!add)
				return null;
			auto before = c.section;
			Subscriber s;
			s.harness = a.harness;
			s.chatId = a.chatId;
			s.purpose = a.purpose;
			s.status = "connected";
			s.since = now;
			s.lastActiveAt = now;
			c.subscribers ~= s;
			JSONValue d = JSONValue.emptyObject;
			d["who"] = a.who;
			d["purpose"] = a.purpose;
			emitLocked("subscriber.added", c, d);
			sectionEvent(c, before);
			return &c.subscribers[$ - 1];
		}
		auto s = &c.subscribers[i];
		s.lastActiveAt = now;
		if (a.purpose.length)
			s.purpose = a.purpose;
		if (s.status != "connected")
		{
			auto before = c.section;
			s.status = "connected";
			JSONValue d = JSONValue.emptyObject;
			d["who"] = a.who;
			d["status"] = "connected";
			emitLocked("subscriber.status", c, d);
			sectionEvent(c, before);
		}
		dirty = true;
		return s;
	}

	private void sectionEvent(Card c, string before)
	{
		if (c.section != before)
		{
			JSONValue d = JSONValue.emptyObject;
			d["from"] = before;
			d["to"] = c.section;
			emitLocked("section.changed", c, d);
		}
	}

	private void setStatus(Card c, string to, string reason = "")
	{
		if (c.status == to)
			return;
		auto beforeSection = c.section;
		JSONValue d = JSONValue.emptyObject;
		d["from"] = c.status;
		d["to"] = to;
		if (reason.length)
			d["reason"] = reason;
		c.status = to;
		if (reason.length)
			c.lastReason = reason;
		emitLocked("card.state", c, d);
		sectionEvent(c, beforeSection);
	}

	// ------------------------------------------------------------ process control

	private ushort portInUseBy(ushort port, Card except)
	{
		foreach (c; cards)
			if (c !is except && c.live && c.port == port)
				return cast(ushort) c.id;
		return 0;
	}

	private ushort pickPort(Card c)
	{
		if (c.port && c.portAuto && portInUseBy(c.port, c) == 0 && portFree(c.port))
			return c.port; // keep a woken card's URL stable
		foreach (attempt; 0 .. 20)
		{
			auto p = freePort();
			if (portInUseBy(p, c) == 0)
				return p;
		}
		throw new RpcError(ErrCode.domain, "could not find a free port");
	}

	private void spawnLocked(Card c)
	{
		if (c.archived)
		{
			c.archived = false;
			c.archivedAt = 0;
			emitLocked("card.unarchived", c);
		}
		if (c.kind == Kind.cliRun && c.steps.length > 0)
		{
			spawnBatteryLocked(c);
			return;
		}
		bool wantsPort = c.kind == Kind.server || c.kind == Kind.folderServer;
		if (wantsPort && (c.portAuto || c.port == 0))
		{
			c.portAuto = true;
			c.port = pickPort(c);
		}
		else if (wantsPort && c.port)
		{
			if (auto other = portInUseBy(c.port, c))
				throw new RpcError(ErrCode.conflict, "port " ~ c.port.to!string ~ " is already used by server "
					~ other.to!string ~ "; stop it or pick another port");
		}
		string[] argv;
		if (c.kind == Kind.folderServer)
		{
			if (!selfExe.length)
				throw new RpcError(ErrCode.domain, "folder servers need the engine's own executable path");
			argv = [selfExe, "static-serve", c.serveDir, "--port", c.port.to!string];
			if (c.liveReload)
				argv ~= "--live-reload";
		}
		else
		{
			foreach (a; c.command)
				argv ~= c.port ? a.replace("{port}", c.port.to!string) : a;
		}
		if (argv.length == 0)
			throw new RpcError(ErrCode.invalidParams, "card " ~ c.shortId ~ " has no command");

		string[string] env;
		foreach (k, v; c.env)
			env[k] = v;
		env["RUNDOCK_PROJECT"] = c.project;
		env["RUNDOCK_VARIANT"] = c.variant;
		env["RUNDOCK_CARD"] = c.key;
		env["RUNDOCK_CARD_ID"] = c.shortId;
		if (c.port)
			env["PORT"] = c.port.to!string;

		c.logPath = buildPath(dir_, "logs", c.idSpace ~ "-" ~ c.id.to!string ~ ".log");
		{
			import std.file : getSize;

			c.logOffset = exists(c.logPath) ? cast(long) getSize(c.logPath) : 0;
		}
		import std.array : join;

		append(c.logPath, "\n== rundock " ~ iso(nowMs()) ~ " start: " ~ argv.join(" ") ~ "\n== cwd: " ~ c.cwd ~ "\n");

		if (c.worktree.path.length)
		{
			auto w = probe(c.worktree.path);
			if (w.path.length)
				c.worktree = w;
		}
		LaunchSpec ls;
		ls.argv = argv;
		ls.cwd = c.cwd;
		ls.env = env;
		ls.logPath = c.logPath;
		ls.gui = c.kind == Kind.gui;
		ls.jobName = "Local\\Rundock-" ~ c.idSpace ~ "-" ~ c.id.to!string ~ "-" ~ nowMs().to!string;
		ProcHandle h;
		try
			h = launcher.launch(ls);
		catch (LaunchException e)
		{
			c.startedAt = nowMs();
			c.endedAt = c.startedAt;
			c.exitCode = -1;
			setStatus(c, c.kind == Kind.cliRun ? "failed" : "exited", e.msg);
			append(c.logPath, "== rundock: " ~ e.msg ~ "\n");
			if (!retention.retainStopped)
			{
				evictTransientCardLocked(c, "failed to start: " ~ e.msg);
				saveLocked();
			}
			throw new RpcError(ErrCode.domain, e.msg);
		}
		procs[c.key] = h;
		c.pid = h.pid;
		c.processCreateTime = h.createTime;
		c.jobName = h.jobName;
		c.observed = false;
		c.startedAt = nowMs();
		c.endedAt = 0;
		c.exitCode = 0;
		c.url = c.port ? "http://localhost:" ~ c.port.to!string ~ "/" : "";
		if (c.kind == Kind.cliRun)
		{
			c.runHead = c.worktree.head;
			c.runDirtyHash = c.worktree.dirtyHash;
			c.stale = false;
			c.runCount++;
		}
		JSONValue d = JSONValue.emptyObject;
		d["pid"] = c.pid;
		d["argv"] = JSONValue(argv);
		d["port"] = c.port;
		emitLocked(c.kind == Kind.cliRun ? "run.started" : "instance.started", c, d);
		setStatus(c, (c.port && c.kind != Kind.cliRun) ? "starting" : "running");
	}

	private void spawnBatteryLocked(Card c)
	{
		import std.file : getSize;

		c.logPath = buildPath(dir_, "logs", c.idSpace ~ "-" ~ c.id.to!string ~ ".log");
		c.logOffset = exists(c.logPath) ? cast(long) getSize(c.logPath) : 0;
		c.startedAt = nowMs();
		c.endedAt = 0;
		c.exitCode = 0;
		c.pid = 0;
		c.url = "";
		c.currentStep = -1;
		foreach (ref st; c.steps)
		{
			st.status = "pending";
			st.exitCode = 0;
			st.startedAt = 0;
			st.endedAt = 0;
			st.logOffset = 0;
			st.logEndOffset = 0;
			st.pid = 0;
		}
		if (c.worktree.path.length)
		{
			auto w = probe(c.worktree.path);
			if (w.path.length)
				c.worktree = w;
		}
		c.runHead = c.worktree.head;
		c.runDirtyHash = c.worktree.dirtyHash;
		c.stale = false;
		c.runCount++;

		append(c.logPath, "\n== rundock " ~ iso(c.startedAt) ~ " battery start (" ~ c.steps.length.to!string ~ " steps)\n");

		JSONValue d = JSONValue.emptyObject;
		d["steps"] = cast(long) c.steps.length;
		d["battery"] = true;
		emitLocked("run.started", c, d);
		setStatus(c, "running");
		launchStepLocked(c, 0);
	}

	private void launchStepLocked(Card c, size_t idx)
	{
		import std.array : join;
		import std.file : getSize;
		import std.path : buildNormalizedPath, isAbsolute;

		while (idx < c.steps.length)
		{
			auto st = &c.steps[idx];
			c.currentStep = cast(int) idx;
			st.status = "running";
			st.startedAt = nowMs();
			st.endedAt = 0;
			st.exitCode = 0;
			st.logOffset = exists(c.logPath) ? cast(long) getSize(c.logPath) : 0;
			st.logEndOffset = 0;

			string stepCwd = c.cwd;
			if (st.cwd.length)
				stepCwd = isAbsolute(st.cwd) ? st.cwd : buildNormalizedPath(c.cwd, st.cwd);

			string[string] env;
			foreach (k, v; c.env)
				env[k] = v;
			foreach (k, v; st.env)
				env[k] = v;
			env["RUNDOCK_PROJECT"] = c.project;
			env["RUNDOCK_VARIANT"] = c.variant;
			env["RUNDOCK_CARD"] = c.key;
			env["RUNDOCK_CARD_ID"] = c.shortId;
			env["RUNDOCK_STEP_INDEX"] = idx.to!string;
			env["RUNDOCK_STEP_LABEL"] = st.label;

			append(c.logPath, "\n== step " ~ (idx + 1).to!string ~ "/" ~ c.steps.length.to!string ~ ": "
				~ st.label ~ " -- " ~ st.command.join(" ") ~ "\n");
			if (stepCwd != c.cwd)
				append(c.logPath, "== cwd: " ~ stepCwd ~ "\n");

			LaunchSpec ls;
			ls.argv = st.command.dup;
			ls.cwd = stepCwd;
			ls.env = env;
			ls.logPath = c.logPath;
			ls.gui = false;
			ls.jobName = "Local\\Rundock-" ~ c.idSpace ~ "-" ~ c.id.to!string ~ "-s" ~ idx.to!string ~ "-" ~ nowMs().to!string;
			try
			{
				auto h = launcher.launch(ls);
				procs[c.key] = h;
				c.pid = h.pid;
				c.processCreateTime = h.createTime;
				c.jobName = h.jobName;
				st.pid = h.pid;
				JSONValue sd = JSONValue.emptyObject;
				sd["index"] = cast(long) idx;
				sd["label"] = st.label;
				sd["pid"] = h.pid;
				sd["argv"] = JSONValue(st.command);
				emitLocked("step.started", c, sd);
				return;
			}
			catch (LaunchException e)
			{
				st.endedAt = nowMs();
				st.exitCode = -1;
				st.status = "failed";
				st.pid = 0;
				append(c.logPath, "== rundock step failed: " ~ e.msg ~ "\n");
				st.logEndOffset = exists(c.logPath) ? cast(long) getSize(c.logPath) : st.logOffset;
				JSONValue fd = JSONValue.emptyObject;
				fd["index"] = cast(long) idx;
				fd["label"] = st.label;
				fd["status"] = "failed";
				fd["exitCode"] = -1;
				fd["reason"] = e.msg;
				emitLocked("step.finished", c, fd);
				if (st.continueOnError || c.continueOnError)
				{
					idx++;
					continue;
				}
				foreach (j; idx + 1 .. c.steps.length)
					c.steps[j].status = "skipped";
				finishBatteryLocked(c, nowMs());
				return;
			}
		}
		finishBatteryLocked(c, nowMs());
	}

	private void finishBatteryLocked(Card c, long now)
	{
		long passed;
		int finalCode = 0;
		foreach (st; c.steps)
		{
			if (st.status == "succeeded")
				passed++;
			else if (st.status == "failed" && finalCode == 0)
				finalCode = st.exitCode != 0 ? st.exitCode : 1;
		}
		c.currentStep = -1;
		c.pid = 0;
		c.endedAt = now;
		c.exitCode = finalCode;
		append(c.logPath, "\n== rundock " ~ iso(now) ~ " battery finished (" ~ passed.to!string ~ "/"
			~ c.steps.length.to!string ~ " passed, exit " ~ finalCode.to!string ~ ")\n");
		JSONValue d = JSONValue.emptyObject;
		d["exitCode"] = finalCode;
		d["passed"] = passed;
		d["total"] = cast(long) c.steps.length;
		emitLocked("run.finished", c, d);
		setStatus(c, finalCode == 0 ? "succeeded" : "failed");
		if (c.archiveOnExit && c.transient)
		{
			if (retention.retainArchived)
				archiveLocked(c, now);
			else
				evictTransientCardLocked(c, "finished transient run (archive history disabled)");
		}
		else if (!retention.retainStopped)
			evictTransientCardLocked(c, "finished (stopped history disabled)");
	}

	private void archiveLocked(Card c, long now)
	{
		if (c.archived)
			return;
		auto before = c.section;
		c.archived = true;
		c.archivedAt = now;
		emitLocked("card.archived", c);
		sectionEvent(c, before);
	}

	private void stopLocked(Card c, string reason)
	{
		if (auto h = c.key in procs)
		{
			if (c.status == "frozen")
				h.resume();
			h.stop();
			procs.remove(c.key);
		}
		auto now = nowMs();
		if (c.steps.length > 0 && c.currentStep >= 0 && c.currentStep < cast(int) c.steps.length)
		{
			c.steps[c.currentStep].status = "stopped";
			c.steps[c.currentStep].endedAt = now;
			c.steps[c.currentStep].pid = 0;
			foreach (j; cast(size_t) c.currentStep + 1 .. c.steps.length)
				if (c.steps[j].status == "pending")
					c.steps[j].status = "skipped";
			c.currentStep = -1;
		}
		c.endedAt = now;
		c.pid = 0;
		setStatus(c, "stopped", reason);
	}

	/// `.devcentr.sdl` defines this detected server when a server card matches its
	/// port or the same framework. Re-read the file; the user may have just edited it.
	private bool manifestDefinesObserved(Card c)
	{
		auto m = loadManifestQuiet(c.worktree.path, c.cwd);
		if (!m.found || !m.cards.length)
			return false;
		auto label = inferServerLabel(c.command, c.exePath, c.cwd);
		auto portStr = c.port ? c.port.to!string : "";
		foreach (mc; m.cards)
		{
			if (mc.kind.length && mc.kind != Kind.server && mc.kind != Kind.folderServer)
				continue;
			if (portStr.length && mc.port.length && mc.port != "auto" && mc.port == portStr)
				return true;
			if (!mc.command.length)
				continue;
			auto declared = inferServerLabel(mc.command, "", c.cwd);
			if (frameworksCompatible(label, declared))
				return true;
		}
		return false;
	}

	/// A detected server with no profile is transient: keep it while it runs, and
	/// drop it once it stops, unless `.devcentr.sdl` now defines it.
	private void releaseUndefinedObservedLocked(Card c)
	{
		if (!c.observed || c.live)
			return;
		if (manifestDefinesObserved(c))
		{
			if (c.transient)
			{
				c.transient = false;
				dirty = true;
			}
			c.provenance["profile"] = "devcentr.sdl";
			backfillObservedManifestLocked(c);
			return;
		}
		forgetCardLocked(c, "detected server stopped with no profile in .devcentr.sdl");
	}

	// ------------------------------------------------------------ public operations

	private Card createLocked(const Spec s, const Actor a)
	{
		auto c = new Card;
		c.kind = s.kind;
		c.idSpace = idSpaceFor(s.kind);
		auto n = c.idSpace in nextIds;
		c.id = n ? *n : 1;
		nextIds[c.idSpace] = c.id + 1;
		applySpec(c, s);
		c.key = cardKey(s.project, s.variant, s.worktree.label, s.name);
		removeRecentEvictedLocked(c.key);
		c.createdAt = nowMs();
		c.initiator = Initiator(a.harness, a.chatId, a.terminal, a.via, c.createdAt);
		cards ~= c;
		emitLocked("card.added", c, toJson(c));
		touch(c, a, true);
		return c;
	}

	private void applySpec(Card c, const Spec s)
	{
		c.project = s.project;
		c.variant = s.variant;
		c.name = s.name;
		c.kind = s.kind;
		c.groupId = s.groupId;
		c.icon = s.icon;
		c.cwd = s.cwd;
		c.serveDir = s.serveDir;
		c.readinessHttp = s.readinessHttp;
		c.command = s.command.dup;
		c.env = null;
		foreach (k, v; s.env)
			c.env[k] = v;
		c.liveReload = s.liveReload;
		c.steps = null;
		foreach (st; s.steps)
		{
			BatteryStep copy;
			copy.label = st.label;
			copy.command = st.command.dup;
			copy.cwd = st.cwd;
			foreach (k, v; st.env)
				copy.env[k] = v;
			copy.continueOnError = st.continueOnError;
			c.steps ~= copy;
		}
		c.continueOnError = s.continueOnError;
		c.transient = s.transient;
		c.archiveOnExit = s.archiveOnExit;
		c.worktree = s.worktree;
		c.provenance = null;
		foreach (k, v; s.provenance)
			c.provenance[k] = v;
		if (s.portSpec.length && s.portSpec != "auto")
		{
			c.port = s.portSpec.to!ushort;
			c.portAuto = false;
		}
		else if (s.kind == Kind.server || s.kind == Kind.folderServer)
			c.portAuto = true;
	}

	/// Reuse-or-spawn (D6 / SS3.5). `mode` is "ensure" (reuse a live card and subscribe)
	/// or "start" (refuse a live duplicate, SM-12).
	JSONValue upsert(const Spec s, const Actor a, string mode = "ensure")
	{
		synchronized (mtx)
		{
			if (!s.project.length)
				throw new RpcError(ErrCode.invalidParams, "project is required (pass --project or add .devcentr.sdl)");
			if (!isKind(s.kind))
				throw new RpcError(ErrCode.invalidParams, "unknown kind '" ~ s.kind ~ "'");
			auto key = cardKey(s.project, s.variant, s.worktree.label, s.name);
			auto c = byKey(key);
			// A live server already running in this worktree (including one discovery
			// adopted from a second port) is the one to use. Do not spawn another.
			auto peer = liveWorktreePeerLocked(s);
			if (peer !is null && (c is null || !c.live))
				c = peer;
			// If no exact key or live peer matched, reuse an existing stopped/exited
			// managed server card for the same worktree & compatible framework instead
			// of creating a duplicate card.
			if (c is null && mode == "ensure")
				c = stoppedWorktreePeerLocked(s);
			string action;
			if (c !is null)
			{
				if (mode == "start" && c.live)
					throw new RpcError(ErrCode.conflict, "already running as " ~ c.shortId ~ " (" ~ c.key
						~ "); use `rundock ensure` to reuse it or `rundock stop " ~ c.shortId ~ "` first");
				touch(c, a, true);
				if (c.status == "frozen")
				{
					wakeLocked(c);
					action = "thawed";
				}
				else if (c.live)
					action = "reused";
				else
				{
					if (mode == "start" || (s.command.length && c.command != s.command) || s.steps.length > 0)
						applySpec(c, s);
					spawnLocked(c);
					action = c.runCount > 1 || c.kind != Kind.cliRun ? "restarted" : "spawned";
				}
			}
			else
			{
				c = createLocked(s, a);
				spawnLocked(c);
				action = "spawned";
			}
			saveLocked();
			JSONValue r = JSONValue.emptyObject;
			r["action"] = action;
			r["card"] = toJson(c);
			return r;
		}
	}

	private void wakeLocked(Card c)
	{
		if (c.status == "frozen")
		{
			if (auto h = c.key in procs)
				h.resume();
			setStatus(c, "running", "thawed");
			return;
		}
		if (!c.live)
			spawnLocked(c);
	}

	/// Stop. Removes the card when stopped history is disabled (transient mode).
	JSONValue stop(string ref_)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			if (c.live)
				stopLocked(c, "stopped by request");
			if (!retention.retainStopped)
				evictTransientCardLocked(c, "stopped (stopped history disabled)");
			else if (c.observed)
				releaseUndefinedObservedLocked(c);
			saveLocked();
			return toJson(c);
		}
	}

	/// Force-kill a hung or frozen card's process tree immediately.
	JSONValue killCard(string ref_)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			auto h = c.key in procs;
			if (h !is null)
			{
				h.kill();
				procs.remove(c.key);
			}
			else if (c.pid > 0 && launcher !is null)
			{
				auto attached = launcher.reattach(c.pid, c.processCreateTime, c.jobName);
				if (attached !is null)
					attached.kill();
			}
			auto now = nowMs();
			if (c.steps.length > 0 && c.currentStep >= 0 && c.currentStep < cast(int) c.steps.length)
			{
				c.steps[c.currentStep].status = "stopped";
				c.steps[c.currentStep].endedAt = now;
				c.steps[c.currentStep].pid = 0;
				foreach (j; cast(size_t) c.currentStep + 1 .. c.steps.length)
					if (c.steps[j].status == "pending")
						c.steps[j].status = "skipped";
				c.currentStep = -1;
			}
			c.endedAt = now;
			c.pid = 0;
			setStatus(c, "stopped", "force-killed by request");
			if (!retention.retainStopped)
				evictTransientCardLocked(c, "force-killed (stopped history disabled)");
			else if (c.observed)
				releaseUndefinedObservedLocked(c);
			saveLocked();
			return toJson(c);
		}
	}

	/// Wake a frozen or stopped card.
	JSONValue wake(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			touch(c, a, false);
			wakeLocked(c);
			saveLocked();
			return toJson(c);
		}
	}

	/// Suspend the card's process tree and trim its working set.
	JSONValue freeze(string ref_)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			auto h = c.key in procs;
			if (h is null || !c.live)
				throw new RpcError(ErrCode.domain, c.shortId ~ " is not running");
			if (c.status != "frozen")
			{
				if (!h.suspend())
					throw new RpcError(ErrCode.domain, "could not suspend " ~ c.shortId);
				setStatus(c, "frozen", "frozen by request");
			}
			saveLocked();
			return toJson(c);
		}
	}

	/// Re-run a one-shot card (or restart a stopped server) with its recorded command.
	JSONValue rerun(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			if (c.live)
				throw new RpcError(ErrCode.conflict, c.shortId ~ " is still running; stop it first");
			touch(c, a, false);
			spawnLocked(c);
			saveLocked();
			return toJson(c);
		}
	}

	/// Stop the card's whole process tree when it is live, then start it again with the
	/// recorded command, cwd, environment, and steps. The card keeps its identity, its
	/// subscriber list, and (for an auto port) its port, so the URL stays the same when
	/// the port frees up. Also takes over an externally observed process. Unlike
	/// `rerun`, this works on a running card.
	JSONValue restart(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			if (c.kind != Kind.folderServer && c.command.length == 0 && c.steps.length == 0)
				throw new RpcError(ErrCode.domain, c.shortId ~ " has no recorded command to restart");
			immutable previousPid = c.pid;
			immutable wasLive = c.live;
			immutable wantedPort = c.port;
			if (wasLive)
			{
				stopLocked(c, "restarting");
				// A killed tree can take a moment to let go of its log file and listening
				// port. Wait (briefly) so the new process can append to the log and keep the URL.
				foreach (i; 0 .. 100)
				{
					bool logFree = true;
					if (c.logPath.length && exists(c.logPath))
					{
						try
						{
							append(c.logPath, ""); // the same open the new process start does
						}
						catch (Exception)
							logFree = false;
					}
					bool portIsFree = !(wantedPort && c.portAuto) || portFree(wantedPort);
					if (logFree && portIsFree)
						break;
					Thread.sleep(50.msecs);
				}
			}
			c.observed = false;
			touch(c, a, false);
			spawnLocked(c);
			saveLocked();
			JSONValue r = JSONValue.emptyObject;
			r["action"] = "restarted";
			r["wasRunning"] = wasLive;
			r["previousPid"] = previousPid;
			r["card"] = toJson(c);
			return r;
		}
	}

	/// Archive a completed or stopped card so it moves out of Active/Stopped while keeping its log and steps.
	JSONValue archive(string ref_)
	{
		synchronized (mtx)
		{
			if (!retention.retainArchived)
				throw new RpcError(ErrCode.conflict,
					"archive history is disabled; enable it in Rundock Settings or the Archived section");
			auto c = resolveLocked(ref_);
			if (c.live)
				throw new RpcError(ErrCode.conflict, c.shortId ~ " is still running; stop it before archiving");
			archiveLocked(c, nowMs());
			saveLocked();
			return toJson(c);
		}
	}

	/// Restore an archived card back to Active/Stopped.
	JSONValue unarchive(string ref_)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			if (c.archived)
			{
				auto before = c.section;
				c.archived = false;
				c.archivedAt = 0;
				emitLocked("card.unarchived", c);
				sectionEvent(c, before);
				saveLocked();
			}
			return toJson(c);
		}
	}

	/// Stop and remove a card with its subscriber list. A user action.
	JSONValue destroy(string ref_, bool confirmed)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			if (!confirmed)
				throw new RpcError(ErrCode.invalidParams, "destroy removes " ~ c.shortId
					~ " and its subscriber list; confirm with --yes");
			if (c.live)
				stopLocked(c, "destroyed");
			Card[] keep;
			foreach (x; cards)
				if (x !is c)
					keep ~= x;
			cards = keep;
			removeRecentEvictedLocked(c.key);
			JSONValue d = JSONValue.emptyObject;
			d["id"] = c.shortId;
			emitLocked("card.destroyed", c, d);
			saveLocked();
			JSONValue r = JSONValue.emptyObject;
			r["destroyed"] = c.key;
			return r;
		}
	}

	/// Add (or reconnect) a subscriber.
	JSONValue subscribe(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			if (!a.any)
				throw new RpcError(ErrCode.invalidParams, "subscribe needs --as harness:chatId");
			auto c = resolveLocked(ref_);
			touch(c, a, true);
			saveLocked();
			return toJson(c);
		}
	}

	/// Mark a subscriber disconnected. The entry is kept until the card is destroyed (D6).
	JSONValue unsubscribe(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			if (!a.any)
				throw new RpcError(ErrCode.invalidParams, "unsubscribe needs --as harness:chatId");
			auto c = resolveLocked(ref_);
			auto i = c.findSubscriber(a.who);
			if (i < 0)
				throw new RpcError(ErrCode.notFound, a.who ~ " is not subscribed to " ~ c.shortId);
			disconnectLocked(c, i, "unsubscribed");
			saveLocked();
			return toJson(c);
		}
	}

	private void disconnectLocked(Card c, size_t i, string reason)
	{
		auto s = &c.subscribers[i];
		if (s.status == "disconnected")
			return;
		auto before = c.section;
		s.status = "disconnected";
		JSONValue d = JSONValue.emptyObject;
		d["who"] = s.who;
		d["status"] = "disconnected";
		d["reason"] = reason;
		emitLocked("subscriber.status", c, d);
		sectionEvent(c, before);
		auto who = s.who;
		if ((c.push.state == "push-waiting" && c.push.offeredTo == who)
				|| (c.push.state == "claimed" && c.push.holder == who))
		{
			c.push.tried ~= who;
			JSONValue pd = JSONValue.emptyObject;
			pd["by"] = who;
			pd["reason"] = reason;
			emitLocked("push.declined", c, pd);
			c.push.holder = "";
			c.push.state = "push-waiting";
			offerNextLocked(c);
		}
	}

	/// Mark every subscription of `a` connected. Returns the number touched.
	JSONValue heartbeat(const Actor a)
	{
		synchronized (mtx)
		{
			if (!a.any)
				throw new RpcError(ErrCode.invalidParams, "heartbeat needs --as harness:chatId");
			long n;
			foreach (c; cards)
				if (c.findSubscriber(a.who) >= 0)
				{
					touch(c, a, false);
					n++;
				}
			saveLocked();
			JSONValue r = JSONValue.emptyObject;
			r["who"] = a.who;
			r["subscriptions"] = n;
			return r;
		}
	}

	// ------------------------------------------------------------ push hand-off (D7)

	/// Start the push-waiting hand-off: offer the lock to the most recently active connected subscriber.
	JSONValue pushRequest(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			touch(c, a, false);
			if (c.push.state == "push-waiting" || c.push.state == "claimed")
			{
				JSONValue r = toJson(c.push);
				r["alreadyWaiting"] = true;
				return r;
			}
			Subscriber[] conn;
			foreach (s; c.subscribers)
				if (s.status == "connected")
					conn ~= s;
			conn.sort!((x, y) => x.lastActiveAt > y.lastActiveAt);
			c.push = PushInfo.init;
			c.push.requestedAt = nowMs();
			foreach (s; conn)
				c.push.queue ~= s.who;
			if (conn.length == 0)
			{
				c.push.state = "failed";
				c.push.reason = "no connected subscriber; reopen a chat or push manually";
				JSONValue d = JSONValue.emptyObject;
				d["reason"] = c.push.reason;
				d["final"] = true;
				emitLocked("push.failed", c, d);
			}
			else
			{
				c.push.state = "push-waiting";
				JSONValue d = JSONValue.emptyObject;
				d["queue"] = JSONValue(c.push.queue.dup);
				emitLocked("push.waiting", c, d);
				offerNextLocked(c);
			}
			saveLocked();
			return toJson(c.push);
		}
	}

	private void offerNextLocked(Card c)
	{
		while (c.push.queue.length)
		{
			auto next = c.push.queue[0];
			c.push.queue = c.push.queue[1 .. $].dup;
			auto i = c.findSubscriber(next);
			if (i < 0 || c.subscribers[i].status != "connected")
			{
				c.push.tried ~= next;
				continue;
			}
			c.push.offeredTo = next;
			c.push.offeredAt = nowMs();
			JSONValue d = JSONValue.emptyObject;
			d["to"] = next;
			d["expiresAt"] = iso(c.push.offeredAt + timing.offerMs);
			emitLocked("push.offered", c, d);
			return;
		}
		c.push.offeredTo = "";
		c.push.state = "failed";
		c.push.reason = "no subscriber claimed the push; it is back with you";
		JSONValue d = JSONValue.emptyObject;
		d["reason"] = c.push.reason;
		d["final"] = true;
		emitLocked("push.failed", c, d);
	}

	/// Claim the push lock that was offered to `a`.
	JSONValue pushClaim(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			if (!a.any)
				throw new RpcError(ErrCode.invalidParams, "push claim needs --as harness:chatId");
			auto c = resolveLocked(ref_);
			touch(c, a, false);
			if (c.push.state == "claimed" && c.push.holder == a.who)
				return toJson(c.push);
			if (c.push.state != "push-waiting")
				throw new RpcError(ErrCode.conflict, "no push is waiting on " ~ c.shortId ~ " (state " ~ c.push.state ~ ")");
			if (c.push.offeredTo != a.who)
				throw new RpcError(ErrCode.conflict, "the push lock on " ~ c.shortId ~ " is offered to "
					~ c.push.offeredTo ~ ", not " ~ a.who);
			c.push.state = "claimed";
			c.push.holder = a.who;
			JSONValue d = JSONValue.emptyObject;
			d["by"] = a.who;
			emitLocked("push.claimed", c, d);
			saveLocked();
			return toJson(c.push);
		}
	}

	/// Decline an offer or give back a claimed lock; the next subscriber is offered.
	JSONValue pushRelease(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			if (!a.any)
				throw new RpcError(ErrCode.invalidParams, "push release needs --as harness:chatId");
			auto c = resolveLocked(ref_);
			touch(c, a, false);
			if (!((c.push.state == "push-waiting" && c.push.offeredTo == a.who)
					|| (c.push.state == "claimed" && c.push.holder == a.who)))
				throw new RpcError(ErrCode.conflict, a.who ~ " holds no push offer or lock on " ~ c.shortId);
			c.push.tried ~= a.who;
			c.push.holder = "";
			c.push.state = "push-waiting";
			JSONValue d = JSONValue.emptyObject;
			d["by"] = a.who;
			emitLocked("push.declined", c, d);
			offerNextLocked(c);
			saveLocked();
			return toJson(c.push);
		}
	}

	/// Report the push outcome. A failure moves the offer to the next subscriber.
	JSONValue pushResult(string ref_, const Actor a, bool ok, string reason)
	{
		synchronized (mtx)
		{
			if (!a.any)
				throw new RpcError(ErrCode.invalidParams, "push result needs --as harness:chatId");
			auto c = resolveLocked(ref_);
			touch(c, a, false);
			if (c.push.state != "claimed" || c.push.holder != a.who)
				throw new RpcError(ErrCode.conflict, a.who ~ " does not hold the push lock on " ~ c.shortId);
			JSONValue d = JSONValue.emptyObject;
			d["by"] = a.who;
			if (reason.length)
				d["reason"] = reason;
			if (ok)
			{
				c.push.state = "pushed";
				c.push.reason = reason;
				emitLocked("push.succeeded", c, d);
			}
			else
			{
				c.push.tried ~= a.who;
				c.push.holder = "";
				c.push.state = "push-waiting";
				d["final"] = false;
				emitLocked("push.failed", c, d);
				offerNextLocked(c);
			}
			saveLocked();
			return toJson(c.push);
		}
	}

	// ------------------------------------------------------------ queries

	/// Snapshot of cards plus `seq` and `archivedCount`. Archived cards are omitted unless `includeArchived` is true.
	JSONValue state(bool includeArchived = false)
	{
		synchronized (mtx)
		{
			auto now = nowMs();
			JSONValue r = JSONValue.emptyObject;
			r["v"] = apiVersion;
			r["seq"] = seq;
			JSONValue[] cs;
			long archivedCount;
			foreach (c; cards)
			{
				if (c.archived)
				{
					archivedCount++;
					if (!includeArchived)
						continue;
				}
				cs ~= toJson(c, now);
			}
			r["cards"] = JSONValue(cs);
			r["archivedCount"] = archivedCount;
			r["pendingDiscoveryCount"] = cast(long) pendingDiscoveries.length;
			r["retention"] = toJson(retention, dir_);
			return r;
		}
	}

	/// Current card retention settings.
	JSONValue settings()
	{
		synchronized (mtx)
			return toJson(retention, dir_);
	}

	/// Update persisted engine settings and prune cards whose history was disabled.
	JSONValue updateSettings(bool hasRetainStopped, bool retainStoppedVal,
		bool hasRetainArchived, bool retainArchivedVal,
		bool hasAutoCheck = false, bool autoCheckVal = true)
	{
		if (!hasRetainStopped && !hasRetainArchived && !hasAutoCheck)
			throw new RpcError(ErrCode.invalidParams, "specify retainStopped, retainArchived, and/or autoCheckUpdates");
		synchronized (mtx)
		{
			if (hasRetainStopped)
				retention.retainStopped = retainStoppedVal;
			if (hasRetainArchived)
				retention.retainArchived = retainArchivedVal;
			if (hasAutoCheck)
				retention.autoCheckUpdates = autoCheckVal;
			saveRetentionSettings(dir_, retention);
			long prunedStopped;
			long prunedArchived;
			foreach (c; cards.dup)
			{
				if (!retention.retainStopped && !c.live && !c.archived)
				{
					forgetCardLocked(c, "stopped history disabled");
					prunedStopped++;
				}
				else if (!retention.retainArchived && c.archived)
				{
					forgetCardLocked(c, "archive history disabled");
					prunedArchived++;
				}
			}
			auto r = toJson(retention, dir_);
			r["prunedStopped"] = prunedStopped;
			r["prunedArchived"] = prunedArchived;
			emitLocked("settings.updated", null, r);
			saveLocked();
			return r;
		}
	}

	/// True when periodic background update checks are enabled.
	bool autoCheckUpdatesEnabled()
	{
		synchronized (mtx)
			return retention.autoCheckUpdates;
	}

	/// Current engine updater snapshot (never performs network I/O).
	JSONValue updateStatus()
	{
		return updater.statusJson(autoCheckUpdatesEnabled());
	}

	/// Check the release feed outside `mtx`, then broadcast SSE update events.
	JSONValue checkForUpdates(bool forceFull = true)
	{
		auto res = updater.checkNow(autoCheckUpdatesEnabled(), forceFull);
		synchronized (mtx)
		{
			if (res.newlyAvailable)
				emitLocked("update.available", null, res.status);
			emitLocked("update.updated", null, res.status);
		}
		return res.status;
	}

	/// Download, verify SHA-256, stage quit-first installer, and request graceful engine stop.
	JSONValue applyUpdate(int callerPid, string callerExe, void delegate() onReadyToStop)
	{
		JSONValue res;
		try
			res = updater.applyNow(callerPid, callerExe, autoCheckUpdatesEnabled(), onReadyToStop);
		catch (Exception e)
			throw new RpcError(ErrCode.domain, e.msg);
		synchronized (mtx)
			emitLocked("update.updated", null, res);
		return res;
	}

	/// One card's details (including recently evicted transient cards for fast --wait reads).
	JSONValue card(string ref_)
	{
		synchronized (mtx)
			return toJson(resolveForReadLocked(ref_));
	}

	/// Per-group badge counts for project grids and tray icons.
	JSONValue indicators()
	{
		static struct Counts
		{
			long running, frozen, stopped, unused, failing, stale, pushWaiting;
		}

		synchronized (mtx)
		{
			Counts[string] g;
			string[] order;
			foreach (c; cards)
			{
				if (c.archived)
					continue;
				auto id = c.groupId.length ? c.groupId : c.project;
				if (id !in g)
				{
					g[id] = Counts.init;
					order ~= id;
				}
				auto n = id in g;
				if (c.status == "running" || c.status == "starting")
					n.running++;
				if (c.status == "frozen")
					n.frozen++;
				if (c.status == "stopped" || c.status == "exited")
					n.stopped++;
				if (c.section == "unused")
					n.unused++;
				if (c.status == "failed" || (c.status == "exited" && c.exitCode != 0))
					n.failing++;
				if (c.stale)
					n.stale++;
				if (c.push.state == "push-waiting" || c.push.state == "claimed")
					n.pushWaiting++;
			}
			JSONValue[] arr;
			foreach (id; order)
			{
				auto n = g[id];
				JSONValue o = JSONValue.emptyObject;
				o["groupId"] = id;
				o["running"] = n.running;
				o["frozen"] = n.frozen;
				o["stopped"] = n.stopped;
				o["unused"] = n.unused;
				o["failing"] = n.failing;
				o["stale"] = n.stale;
				o["pushWaiting"] = n.pushWaiting;
				arr ~= o;
			}
			JSONValue r = JSONValue.emptyObject;
			r["seq"] = seq;
			r["groups"] = JSONValue(arr);
			return r;
		}
	}

	/// Cards (optionally only `project`, or only those `mine` subscribes to) plus push offers for `mine`.
	/// Counts as a heartbeat for `mine`.
	JSONValue poll(const Actor mine, string project)
	{
		synchronized (mtx)
		{
			auto now = nowMs();
			if (mine.any)
				foreach (c; cards)
					if (c.findSubscriber(mine.who) >= 0)
						touch(c, mine, false);
			JSONValue[] cs, offers;
			foreach (c; cards)
			{
				if (c.archived)
					continue;
				if (project.length && c.project != project)
					continue;
				if (mine.any && c.findSubscriber(mine.who) < 0)
					continue;
				cs ~= toJson(c, now);
				if (mine.any && c.push.state == "push-waiting" && c.push.offeredTo == mine.who)
				{
					JSONValue o = JSONValue.emptyObject;
					o["card"] = c.key;
					o["id"] = c.shortId;
					o["offeredAt"] = iso(c.push.offeredAt);
					o["expiresAt"] = iso(c.push.offeredAt + timing.offerMs);
					o["claim"] = "rundock push claim \"" ~ c.shortId ~ "\" --as " ~ mine.who;
					offers ~= o;
				}
			}
			if (dirty)
				saveLocked();
			JSONValue r = JSONValue.emptyObject;
			r["seq"] = seq;
			r["cards"] = JSONValue(cs);
			r["pushOffers"] = JSONValue(offers);
			return r;
		}
	}

	/// Events after `since`, waiting up to `waitMs` for the first.
	JSONValue eventsSince(long since, long waitMs)
	{
		synchronized (mtx)
		{
			auto deadline = MonoTime.currTime + waitMs.msecs;
			while (seq <= since && waitMs > 0)
			{
				auto left = deadline - MonoTime.currTime;
				if (left <= Duration.zero)
					break;
				cond.wait(left);
			}
			JSONValue[] out_;
			foreach (e; ring)
				if (getLong(e, "seq") > since)
					out_ ~= e;
			JSONValue r = JSONValue.emptyObject;
			r["seq"] = seq;
			r["truncated"] = since + 1 < ringFirst;
			r["events"] = JSONValue(out_);
			return r;
		}
	}

	/// Opt in or out of Tier 1 external stdout/log attachment (file tail or console buffer peek).
	JSONValue attachExternalLog(string ref_, bool attach)
	{
		string key;
		int pid;
		bool observed;
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			key = c.key;
			pid = c.pid;
			observed = c.observed;
			if (!attach)
			{
				c.externalLogAttached = false;
				consolePeekCache.remove(key);
				consolePeekAtMs.remove(key);
				saveLocked();
				emitLocked("card.updated", c);
				return toJson(c);
			}
			if (!observed)
				throw new RpcError(ErrCode.invalidParams, "This card is already managed by Rundock.");
			if (pid <= 0)
				throw new RpcError(ErrCode.invalidParams, "No active PID to inspect.");
		}
		auto info = probeExternalStdout(pid);
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			c.externalLogMode = info.mode;
			c.externalLogPath = info.filePath;
			c.externalLogDetail = info.detail;
			if (info.mode == "file" || info.mode == "console")
			{
				c.externalLogAttached = true;
				consolePeekCache.remove(c.key);
				consolePeekAtMs.remove(c.key);
				saveLocked();
				emitLocked("card.updated", c);
				return toJson(c);
			}
			c.externalLogAttached = false;
			saveLocked();
			emitLocked("card.updated", c);
		}
		throw new RpcError(ErrCode.invalidParams, info.detail.length ? info.detail : "External stdout cannot be attached non-invasively.");
	}

	/// Last `tail` lines of the card's log (or one step's log slice when `stepIndex >= 0`).
	JSONValue output(string ref_, long tail, long stepIndex = -1)
	{
		string path;
		string id;
		string key;
		bool observed;
		bool extAttached;
		string extMode;
		string extPath;
		int pid;
		bool needProbe;
		long sliceStart = -1;
		long sliceEnd = -1;
		synchronized (mtx)
		{
			auto c = resolveForReadLocked(ref_);
			path = c.logPath;
			id = c.shortId;
			key = c.key;
			observed = c.observed;
			extAttached = c.externalLogAttached;
			extMode = c.externalLogMode;
			extPath = c.externalLogPath;
			pid = c.pid;
			needProbe = observed && c.live && pid > 0 && !extMode.length && stepIndex < 0;
			if (stepIndex >= 0)
			{
				if (cast(size_t) stepIndex >= c.steps.length)
					throw new RpcError(ErrCode.invalidParams, "step index out of range");
				auto st = c.steps[cast(size_t) stepIndex];
				if (st.status == "pending" || st.status == "skipped")
				{
					sliceStart = 0;
					sliceEnd = 0;
				}
				else
				{
					sliceStart = st.logOffset;
					sliceEnd = st.logEndOffset > 0 ? st.logEndOffset : -1;
				}
			}
		}
		if (needProbe)
		{
			auto probed = probeExternalStdout(pid);
			synchronized (mtx)
			{
				auto c = resolveLocked(ref_);
				if (c.observed && c.pid == pid && !c.externalLogMode.length)
				{
					c.externalLogMode = probed.mode;
					c.externalLogPath = probed.filePath;
					c.externalLogDetail = probed.detail;
					extMode = probed.mode;
					extPath = probed.filePath;
					dirty = true;
					emitLocked("card.updated", c);
				}
			}
		}
		string effectivePath = path;
		string text;
		bool readFromConsole = false;
		if (observed && extAttached && stepIndex < 0)
		{
			if (extMode == "file" && extPath.length)
			{
				effectivePath = extPath;
			}
			else if (extMode == "console" && pid > 0)
			{
				readFromConsole = true;
				auto tNow = nowMs();
				bool stalePeek = true;
				synchronized (mtx)
				{
					if (auto prevAt = key in consolePeekAtMs)
						if (tNow - *prevAt < 1500)
							stalePeek = false;
					if (!stalePeek)
						if (auto cachedText = key in consolePeekCache)
							text = *cachedText;
				}
				if (stalePeek)
				{
					auto peeked = peekConsoleViaHelper(selfExe, pid, tail);
					import std.encoding : sanitize;

					text = sanitize(peeked);
					synchronized (mtx)
					{
						consolePeekCache[key] = text;
						consolePeekAtMs[key] = tNow;
					}
				}
			}
		}
		JSONValue r = JSONValue.emptyObject;
		r["id"] = id;
		r["logPath"] = effectivePath;
		if (stepIndex >= 0)
			r["step"] = stepIndex;
		if (!readFromConsole && effectivePath.length && exists(effectivePath) && !(sliceStart == 0 && sliceEnd == 0))
		{
			import std.stdio : File;

			auto f = File(effectivePath, "rb");
			auto size = cast(long) f.size;
			enum long cap = 4 * 1024 * 1024;
			long start = sliceStart >= 0 ? sliceStart : (size > cap ? size - cap : 0);
			long end = (sliceEnd >= 0 && sliceEnd <= size) ? sliceEnd : size;
			if (end > start)
			{
				if (end - start > cap)
					start = end - cap;
				f.seek(cast(ulong) start);
				auto buf = new ubyte[cast(size_t)(end - start)];
				auto got = f.rawRead(buf);
				text = cast(string) got.idup;
				import std.encoding : sanitize;

				text = sanitize(text);
			}
		}
		auto lines = text.splitLines;
		if (tail > 0 && lines.length > tail)
			lines = lines[$ - cast(size_t) tail .. $];
		import std.array : join;

		r["lines"] = JSONValue(lines);
		r["text"] = lines.join("\n");
		auto notice = missingLogNotice(ref_, text);
		if (notice.length)
			r["notice"] = notice;
		// Structured, muted colors for hosts (the desktop reveals them on hover).
		// Split on "\n" only so carriage-return overwrites collapse into one line.
		try
			r["colorized"] = colorizedOutput(text, tail);
		catch (Exception)
		{
		}
		return r;
	}

	/// Plain-language diagnosis when an external process has no Rundock log.
	/// A page that is up is not described as "not serving."
	private string missingLogNotice(string ref_, string text)
	{
		if (text.length)
			return "";
		bool probeNow;
		ushort probePort;
		string extDetail;
		bool extAttached;
		synchronized (mtx)
		{
			auto c = resolveForReadLocked(ref_);
			if (!c.observed)
				return "";
			extDetail = c.externalLogDetail;
			extAttached = c.externalLogAttached;
			if (!c.port)
			{
				auto base = portProbeMessage(PortProbeKind.nothingListening, 0, 0);
				return (!extAttached && extDetail.length) ? (base ~ " " ~ extDetail) : base;
			}
			if (c.provenance.get("http", "") == "yes")
			{
				auto base = c.lastReason.length ? c.lastReason : portProbeMessage(PortProbeKind.pageUp, c.port, 0);
				return (!extAttached && extDetail.length) ? (base ~ " " ~ extDetail) : base;
			}
			if (portProbeFresh(c) && c.lastReason.length)
				return (!extAttached && extDetail.length) ? (c.lastReason ~ " " ~ extDetail) : c.lastReason;
			if (!c.live)
				return "";
			probeNow = true;
			probePort = c.port;
		}
		if (!probeNow)
			return "";
		auto p = diagnosePort(probePort);
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			if (c.observed && c.port == probePort)
			{
				auto beforeUrl = c.url;
				auto beforeReason = c.lastReason;
				applyPortProbe(c, p);
				if (c.url != beforeUrl || c.lastReason != beforeReason)
				{
					dirty = true;
					emitLocked("card.updated", c);
				}
			}
		}
		return (!extAttached && extDetail.length) ? (p.message ~ " " ~ extDetail) : p.message;
	}

	/// Discover profile-driven environment links and schema-matched settings for a card.
	/// Uses singleflight deduplication + a 60s TTL cache so concurrent callers never
	/// spawn duplicate directory walks for the same card.
	JSONValue cardContext(string ref_)
	{
		auto snap = new Card;
		string id;
		string key;
		string cacheKey;
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			id = c.shortId;
			key = c.key;
			snap.kind = c.kind;
			snap.cwd = c.cwd;
			snap.serveDir = c.serveDir;
			snap.worktree = c.worktree;
			snap.command = c.command.dup;
			snap.steps = c.steps.dup;
			foreach (k, v; c.env)
				snap.env[k] = v;
			import std.array : join;
			cacheKey = key ~ "|" ~ c.cwd ~ "|" ~ c.command.join("\0");
		}

		enum long cacheTtlMs = 60_000;
		bool isOwner;
		synchronized (contextMtx)
		{
			auto now = nowMs();
			if (auto hit = cacheKey in contextCache)
			{
				if (now - hit.cachedAtMs < cacheTtlMs)
					return hit.value;
			}
			if (cacheKey in contextInflight)
			{
				auto deadline = MonoTime.currTime + 15.seconds;
				while (cacheKey in contextInflight)
				{
					auto left = deadline - MonoTime.currTime;
					if (left <= Duration.zero)
						break;
					contextCond.wait(left);
				}
				if (auto hit = cacheKey in contextCache)
					return hit.value;
				JSONValue fallback = JSONValue.emptyObject;
				fallback["id"] = id;
				fallback["key"] = key;
				fallback["launchDir"] = snap.cwd;
				fallback["targetDir"] = snap.cwd;
				fallback["worktreeDir"] = snap.worktree.path;
				fallback["envMode"] = "development";
				fallback["detectedStacks"] = JSONValue(cast(JSONValue[]) null);
				fallback["activeStacks"] = JSONValue(cast(JSONValue[]) null);
				fallback["activeCommands"] = JSONValue(cast(JSONValue[]) null);
				fallback["environment"] = JSONValue(cast(JSONValue[]) null);
				fallback["settings"] = JSONValue(cast(JSONValue[]) null);
				return fallback;
			}
			contextInflight[cacheKey] = true;
			isOwner = true;
		}

		JSONValue j;
		try
		{
			auto ctx = discoverCardContext(snap, dir_);
			j = ctx.toJson();
			j["id"] = id;
			j["key"] = key;
		}
		catch (Exception e)
		{
			synchronized (contextMtx)
			{
				contextInflight.remove(cacheKey);
				contextCond.notifyAll();
			}
			throw e;
		}
		if (isOwner)
		{
			synchronized (contextMtx)
			{
				contextCache[cacheKey] = CachedContext(j, nowMs());
				contextInflight.remove(cacheKey);
				contextCond.notifyAll();
			}
		}
		return j;
	}

	/// Number of cards with a live process.
	size_t liveCount()
	{
		synchronized (mtx)
		{
			size_t n;
			foreach (c; cards)
				if (c.live)
					n++;
			return n;
		}
	}

	/// Current event sequence number.
	long currentSeq()
	{
		synchronized (mtx)
			return seq;
	}

	// ------------------------------------------------------------ background work

	/// Poll processes, readiness, subscriber windows, and push offers. Call about twice a second.
	void tick()
	{
		struct Probe
		{
			string key;
			ushort port;
		}

		Probe[] probes;
		synchronized (mtx)
		{
			auto now = nowMs();
			Card[] endedObserved;
			foreach (c; cards.dup)
			{
				if (auto h = c.key in procs)
				{
					if (c.status != "frozen" && !h.alive())
					{
						auto code = h.exitCode;
						procs.remove(c.key);
						if (c.steps.length > 0 && c.currentStep >= 0 && c.currentStep < cast(int) c.steps.length)
						{
							import std.file : getSize;

							auto idx = cast(size_t) c.currentStep;
							auto st = &c.steps[idx];
							st.exitCode = code;
							st.endedAt = now;
							st.pid = 0;
							st.status = code == 0 ? "succeeded" : "failed";
							if (c.logPath.length)
							{
								try
								{
									append(c.logPath, "== step " ~ (idx + 1).to!string ~ "/" ~ c.steps.length.to!string ~ " "
										~ st.status ~ " (exit " ~ code.to!string ~ ")\n");
									st.logEndOffset = exists(c.logPath) ? cast(long) getSize(c.logPath) : st.logOffset;
								}
								catch (Exception)
								{
									st.logEndOffset = st.logOffset;
								}
							}
							else
								st.logEndOffset = st.logOffset;
							JSONValue sd = JSONValue.emptyObject;
							sd["index"] = cast(long) idx;
							sd["label"] = st.label;
							sd["status"] = st.status;
							sd["exitCode"] = code;
							emitLocked("step.finished", c, sd);

							bool canContinue = code == 0 || st.continueOnError || c.continueOnError;
							if (canContinue && idx + 1 < c.steps.length)
								launchStepLocked(c, idx + 1);
							else
							{
								if (!canContinue)
									foreach (j; idx + 1 .. c.steps.length)
										c.steps[j].status = "skipped";
								finishBatteryLocked(c, now);
							}
						}
						else
						{
							c.exitCode = code;
							c.endedAt = now;
							c.pid = 0;
							JSONValue d = JSONValue.emptyObject;
							d["exitCode"] = c.exitCode;
							if (c.logPath.length)
							{
								try
									append(c.logPath, "== rundock " ~ iso(now) ~ " exit code " ~ c.exitCode.to!string ~ "\n");
								catch (Exception)
								{
								}
							}
							if (c.kind == Kind.cliRun)
							{
								emitLocked("run.finished", c, d);
								setStatus(c, c.exitCode == 0 ? "succeeded" : "failed");
								if (c.archiveOnExit && c.transient)
								{
									if (retention.retainArchived)
										archiveLocked(c, now);
									else
										evictTransientCardLocked(c, "finished transient run (archive history disabled)");
								}
								else if (!retention.retainStopped)
									evictTransientCardLocked(c, "finished (stopped history disabled)");
								else if (c.observed)
									endedObserved ~= c;
							}
							else
							{
								emitLocked("instance.exited", c, d);
								setStatus(c, "exited", "process exited with code " ~ c.exitCode.to!string);
								if (!retention.retainStopped)
									evictTransientCardLocked(c, "exited (stopped history disabled)");
								else if (c.observed)
									endedObserved ~= c;
							}
						}
					}
					else if (c.status == "starting" && c.port)
					{
						if (now - c.startedAt > timing.readinessTimeoutMs)
							setStatus(c, "running", "readiness probe timed out; assuming ready");
						else
							probes ~= Probe(c.key, c.port);
					}
				}
				foreach (i, ref s; c.subscribers)
					if (s.status == "connected" && now - s.lastActiveAt > timing.disconnectMs)
						disconnectLocked(c, i, "no activity within the disconnect window");
				if (c.push.state == "push-waiting" && c.push.offeredTo.length
						&& now - c.push.offeredAt > timing.offerMs)
				{
					JSONValue d = JSONValue.emptyObject;
					d["to"] = c.push.offeredTo;
					emitLocked("push.timeout", c, d);
					c.push.tried ~= c.push.offeredTo;
					offerNextLocked(c);
				}
			}
			foreach (c; endedObserved)
				releaseUndefinedObservedLocked(c);
			if (dirty)
				saveLocked();
		}
		foreach (p; probes)
		{
			if (portOpen(p.port))
				synchronized (mtx)
				{
					auto c = byKey(p.key);
					if (c !is null && c.status == "starting")
					{
						setStatus(c, "running", "port " ~ p.port.to!string ~ " is accepting connections");
						saveLocked();
					}
				}
		}
	}

	/// Re-check unarchived one-shot cards against their worktree; mark stale when HEAD or the dirty hash moved.
	/// Deduplicates worktree paths so each unique checkout is probed at most once per refresh.
	void refreshStale()
	{
		struct Item
		{
			string key;
			string path;
		}

		Item[] items;
		bool[string] seenPaths;
		string[] uniquePaths;
		synchronized (mtx)
			foreach (c; cards)
				if (!c.archived && c.kind == Kind.cliRun && !c.live && c.worktree.path.length && c.runCount > 0)
				{
					items ~= Item(c.key, c.worktree.path);
					auto lp = normPath(c.worktree.path);
					version (Windows)
					{
						import std.string : toLower;
						lp = lp.toLower;
					}
					if (lp !in seenPaths)
					{
						seenPaths[lp] = true;
						uniquePaths ~= c.worktree.path;
					}
				}
		if (!uniquePaths.length)
			return;
		Worktree[string] probed;
		foreach (p; uniquePaths)
		{
			if (!exists(p))
				continue;
			auto w = probe(p);
			if (!w.path.length)
				continue;
			auto key = normPath(p);
			version (Windows)
			{
				import std.string : toLower;
				key = key.toLower;
			}
			probed[key] = w;
		}
		bool anyChanged;
		synchronized (mtx)
		{
			foreach (it; items)
			{
				auto lp = normPath(it.path);
				version (Windows)
				{
					import std.string : toLower;
					lp = lp.toLower;
				}
				auto wp = lp in probed;
				if (wp is null)
					continue;
				auto c = byKey(it.key);
				if (c is null || c.live || c.archived)
					continue;
				auto w = *wp;
				auto nowStale = w.head != c.runHead || w.dirtyHash != c.runDirtyHash;
				c.worktree = w;
				if (nowStale != c.stale)
				{
					c.stale = nowStale;
					JSONValue d = JSONValue.emptyObject;
					d["stale"] = nowStale;
					d["head"] = w.head;
					d["dirtyHash"] = w.dirtyHash;
					emitLocked("card.stale", c, d);
					anyChanged = true;
				}
			}
			if (anyChanged)
				saveLocked();
		}
	}

	/// Current discovery status: pending folder-prefix disambiguations and user rules.
	JSONValue discoveryState()
	{
		synchronized (mtx)
			return discoveryStateLocked();
	}

	/// Build the effective discovery config: persisted profiles + user rules + dynamic
	/// auto-whitelist for every live, non-archived managed session currently in the registry.
	private DiscoveryConfig effectiveDiscoveryConfigLocked()
	{
		auto cfg = loadDiscoveryConfig(dir_);
		string[] sessionPaths;
		foreach (c; cards)
		{
			if (c.observed || c.archived || !c.live)
				continue;
			if (c.cwd.length)
				sessionPaths ~= c.cwd;
			if (c.worktree.path.length)
				sessionPaths ~= c.worktree.path;
		}
		mergeSessionIncludePaths(cfg, sessionPaths);
		return cfg;
	}

	private JSONValue discoveryStateLocked()
	{
		auto cfg = effectiveDiscoveryConfigLocked();
		auto userRules = loadUserDiscoveryRules(dir_);
		JSONValue r = JSONValue.emptyObject;
		JSONValue[] pend;
		foreach (p; pendingDiscoveries)
			pend ~= p.toJson();
		r["pending"] = JSONValue(pend);
		JSONValue[] allRules;
		foreach (u; cfg.pathRules)
		{
			JSONValue o = JSONValue.emptyObject;
			o["action"] = u.action;
			o["path"] = u.path;
			o["expandedPath"] = u.expandedPath;
			o["source"] = u.source;
			allRules ~= o;
		}
		r["rules"] = JSONValue(allRules);
		JSONValue[] ur;
		foreach (u; userRules)
		{
			JSONValue o = JSONValue.emptyObject;
			o["action"] = u.action;
			o["path"] = u.path;
			o["expandedPath"] = u.expandedPath;
			o["source"] = u.source;
			ur ~= o;
		}
		r["userRules"] = JSONValue(ur);
		r["userRulesPath"] = userDiscoveryRulesPath(dir_);
		r["pollIntervalSec"] = cfg.pollIntervalSec;
		r["bootGraceSec"] = cfg.bootGraceSec;
		r["listenServers"] = cfg.listenServers;
		r["listenBinaries"] = cfg.listenBinaries;
		r["initialScanDone"] = initialDiscoveryDone;
		r["lastScannedAt"] = lastDiscoveryAt > 0 ? iso(lastDiscoveryAt) : "";
		return r;
	}

	/// Update persisted discovery listen settings (`listenServers` / `listenBinaries`).
	JSONValue setDiscoverySettings(bool hasServers, bool listenServers, bool hasBinaries, bool listenBinaries)
	{
		if (!hasServers && !hasBinaries)
			throw new RpcError(ErrCode.invalidParams, "specify listenServers and/or listenBinaries");
		synchronized (mtx)
		{
			updateUserDiscoveryListen(dir_, hasServers, listenServers, hasBinaries, listenBinaries);
			auto cfg = effectiveDiscoveryConfigLocked();
			if (!cfg.listenServers && pendingDiscoveries.length)
				pendingDiscoveries = null;
			if ((hasServers && listenServers) || (hasBinaries && listenBinaries))
				discoveryPollRequested = true;
			emitLocked("discovery.updated", null);
			return discoveryStateLocked();
		}
	}

	/// Returns true once when a settings change requested an immediate discovery poll.
	bool consumeDiscoveryPollRequested()
	{
		synchronized (mtx)
		{
			if (!discoveryPollRequested)
				return false;
			discoveryPollRequested = false;
			return true;
		}
	}

	/// Mark discovery scan complete when automatic discovery is disabled (e.g. RUNDOCK_DISCOVERY=0).
	void markDiscoveryDisabled()
	{
		synchronized (mtx)
			initialDiscoveryDone = true;
	}

	private static Manifest loadManifestQuiet(string worktreePath, string cwd)
	{
		Manifest m;
		auto primary = worktreePath.length ? worktreePath : cwd;
		try
		{
			if (primary.length)
				m = loadManifest(primary);
			if (!m.found && cwd.length && (!primary.length || !samePath(cwd, primary)))
				m = loadManifest(cwd);
		}
		catch (Exception)
		{
		}
		return m;
	}

	private static const(ManifestCard)* pickObservedManifestCard(const ref Manifest m, ushort port)
	{
		if (!m.found || !m.cards.length)
			return null;
		auto portStr = port ? port.to!string : "";
		if (portStr.length)
			foreach (ref mc; m.cards)
				if (mc.kind == Kind.server && mc.port == portStr)
					return &mc;
		foreach (ref mc; m.cards)
			if (mc.kind == Kind.server && mc.icon.length)
				return &mc;
		foreach (ref mc; m.cards)
			if (mc.kind == Kind.server)
				return &mc;
		foreach (ref mc; m.cards)
			if (mc.icon.length)
				return &mc;
		return &m.cards[0];
	}

	private void backfillObservedManifestLocked(Card c)
	{
		auto m = loadManifestQuiet(c.worktree.path, c.cwd);
		if (!m.found)
			return;
		auto mc = pickObservedManifestCard(m, c.port);
		auto mIcon = (mc !is null && mc.icon.length) ? mc.icon : m.icon;
		if (!c.icon.length && mIcon.length)
		{
			c.icon = mIcon;
			c.provenance["icon"] = "devcentr.sdl";
			dirty = true;
		}
		if (!c.groupId.length && m.groupId.length)
		{
			c.groupId = m.groupId;
			c.provenance["groupId"] = "devcentr.sdl";
			dirty = true;
		}
		if (!c.variant.length && m.variant.length)
		{
			c.variant = m.variant;
			c.provenance["variant"] = "devcentr.sdl";
			dirty = true;
		}
	}

	/// Same checkout: equal worktree paths, or the same folder when neither side
	/// has a git worktree. Different branch labels are different trees.
	private bool sameDevTree(string pathA, string labelA, string cwdA, string pathB, string labelB, string cwdB)
	{
		if (labelA.length && labelB.length && labelA != labelB)
			return false;
		if (pathA.length && pathB.length)
			return samePath(pathA, pathB);
		return cwdA.length && cwdB.length && samePath(cwdA, cwdB);
	}

	/// A live server already covering this worktree and framework, if any.
	private Card liveWorktreePeerLocked(string wtPath, string cwd, string wtLabel, string label, string variant_)
	{
		foreach (c; cards)
		{
			if (!c.live || (c.kind != Kind.server && c.kind != Kind.folderServer))
				continue;
			if (!sameDevTree(c.worktree.path, c.worktree.label, c.cwd, wtPath, wtLabel, cwd))
				continue;
			auto have = inferServerLabel(c.command, c.exePath, c.cwd);
			if (frameworksCompatible(label, have, variant_, c.variant))
				return c;
		}
		return null;
	}

	private Card liveWorktreePeerLocked(const Spec s)
	{
		return liveWorktreePeerLocked(s.worktree.path, s.cwd, s.worktree.label,
			inferServerLabel(s.command, "", s.cwd), s.variant);
	}

	/// A non-archived stopped/exited managed server already covering this worktree
	/// and framework, if any. Prevents spawning a duplicate card when an existing
	/// stopped card fits the bill (even if the caller omitted `--variant` or used a
	/// different `--name`).
	private Card stoppedWorktreePeerLocked(const Spec s)
	{
		if (s.kind != Kind.server && s.kind != Kind.folderServer)
			return null;
		auto label = inferServerLabel(s.command, "", s.cwd);
		Card best;
		foreach (c; cards)
		{
			if (c.live || c.archived || c.observed)
				continue;
			if (c.kind != s.kind)
				continue;
			if (!sameDevTree(c.worktree.path, c.worktree.label, c.cwd, s.worktree.path, s.worktree.label, s.cwd))
				continue;
			auto have = inferServerLabel(c.command, c.exePath, c.cwd);
			if (!frameworksCompatible(label, have, s.variant, c.variant))
				continue;
			if (best is null || c.id < best.id)
				best = c;
		}
		return best;
	}

	/// Keep one advertised URL per dev server. A second listener on a well-known
	/// or explicitly requested port replaces an ephemeral one; it does not
	/// become another card.
	private void preferPrimaryPortLocked(Card c, const ObservedProcess op)
	{
		if (!op.port || op.port == c.port)
			return;
		bool mentioned;
		auto portStr = op.port.to!string;
		foreach (arg; op.command)
			if (arg == portStr)
				mentioned = true;
		if (!mentioned && !(op.port < 10_000 && c.port >= 10_000))
			return;
		c.port = op.port;
		c.pid = op.pid;
		c.processCreateTime = op.processCreateTime;
		if (op.exePath.length)
			c.exePath = op.exePath;
		if (op.command.length)
			c.command = op.command.dup;
		applyPortProbe(c, diagnosePort(op.port));
		dirty = true;
	}

	private void pruneRecentEvictedLocked(long now)
	{
		EvictedEntry[] kept;
		foreach (e; recentEvicted)
			if (now - e.evictedAt <= recentEvictedTtlMs)
				kept ~= e;
		if (kept.length > recentEvictedMax)
			kept = kept[$ - recentEvictedMax .. $].dup;
		recentEvicted = kept;
	}

	private void removeRecentEvictedLocked(string key)
	{
		if (!recentEvicted.length)
			return;
		EvictedEntry[] kept;
		foreach (e; recentEvicted)
			if (e.card.key != key)
				kept ~= e;
		recentEvicted = kept;
	}

	private void evictTransientCardLocked(Card c, string reason)
	{
		if (c.key in procs)
			procs.remove(c.key);
		Card[] keep;
		foreach (x; cards)
			if (x !is c)
				keep ~= x;
		cards = keep;
		auto now = nowMs();
		EvictedEntry[] kept;
		foreach (e; recentEvicted)
			if (e.card.key != c.key && e.card.shortId != c.shortId)
				kept ~= e;
		kept ~= EvictedEntry(c, now);
		recentEvicted = kept;
		pruneRecentEvictedLocked(now);
		JSONValue d = JSONValue.emptyObject;
		d["reason"] = reason;
		d["id"] = c.shortId;
		d["evicted"] = true;
		emitLocked("card.destroyed", c, d);
		dirty = true;
	}

	private Card findRecentEvictedLocked(string ref_)
	{
		import std.ascii : isDigit;
		import std.string : indexOf;

		pruneRecentEvictedLocked(nowMs());
		auto r = ref_.strip;
		if (!r.length || !recentEvicted.length)
			return null;
		foreach_reverse (e; recentEvicted)
			if (e.card.key == r || e.card.shortId == r)
				return e.card;
		string space;
		string num = r;
		foreach (sep; [" ", "-", ":", "#"])
		{
			auto i = r.indexOf(sep);
			if (i > 0)
			{
				space = r[0 .. i];
				num = r[i + 1 .. $].strip;
				break;
			}
		}
		bool numeric = num.length > 0;
		foreach (ch; num)
			if (!isDigit(ch))
				numeric = false;
		if (numeric)
		{
			auto n = num.to!long;
			foreach_reverse (e; recentEvicted)
				if (e.card.id == n && (!space.length || e.card.idSpace == space))
					return e.card;
		}
		return null;
	}

	private Card resolveForReadLocked(string ref_)
	{
		try
			return resolveLocked(ref_);
		catch (RpcError e)
		{
			if (e.code == ErrCode.notFound)
			{
				if (auto ev = findRecentEvictedLocked(ref_))
					return ev;
			}
			throw e;
		}
	}

	private void forgetCardLocked(Card c, string reason)
	{
		if (c.key in procs)
			procs.remove(c.key);
		Card[] keep;
		foreach (x; cards)
			if (x !is c)
				keep ~= x;
		cards = keep;
		removeRecentEvictedLocked(c.key);
		JSONValue d = JSONValue.emptyObject;
		d["reason"] = reason;
		d["id"] = c.shortId;
		emitLocked("card.destroyed", c, d);
		dirty = true;
	}

	private void noteObservedDownLocked(Card c, string reason)
	{
		if (!c.live || c.status == "frozen")
			return;
		if (c.key in procs)
			procs.remove(c.key);
		c.pid = 0;
		c.endedAt = nowMs();
		setStatus(c, "exited", reason);
		dirty = true;
	}

	/// Drop excluded programs, mark listeners that have gone away, and fold
	/// extra observed cards that are the same server in the same worktree.
	private void reconcileObservedLocked(const DiscoveryConfig cfg, const ObservedProcess[] observed)
	{
		bool[ushort] seenPorts;
		bool[int] seenPids;
		foreach (op; observed)
		{
			if (op.port)
				seenPorts[op.port] = true;
			if (op.pid > 0)
				seenPids[op.pid] = true;
		}

		Card[] doomed;
		Card[] gone;
		foreach (c; cards)
		{
			if (!c.observed)
				continue;
			auto v = (c.kind == Kind.server || c.port > 0)
				? evaluateDiscoveryPath(cfg, c.exePath, c.cwd, c.port)
				: evaluateBinaryDiscoveryPath(cfg, c.exePath, c.cwd);
			if (v == PathVerdict.excluded)
				doomed ~= c;
		}
		foreach (c; doomed)
			forgetCardLocked(c, "excluded by discovery rules");

		foreach (c; cards)
		{
			if (!c.observed || !c.live || c.status == "frozen")
				continue;
			if (c.port > 0)
			{
				auto stillThere = (c.port in seenPorts) !is null || (c.pid > 0 && (c.pid in seenPids) !is null);
				if (cfg.listenServers && !stillThere && !portOpen(c.port))
				{
					noteObservedDownLocked(c, "process is no longer listening");
					gone ~= c;
				}
				else if (c.provenance.get("http", "") != "yes" && !portProbeFresh(c))
				{
					auto beforeUrl = c.url;
					auto beforeReason = c.lastReason;
					auto beforeHttp = c.provenance.get("http", "");
					applyPortProbe(c, diagnosePort(c.port));
					if (c.url != beforeUrl || c.lastReason != beforeReason || c.provenance.get("http", "") != beforeHttp)
						dirty = true;
				}
			}
			else if (cfg.listenBinaries && c.pid > 0 && (c.pid in seenPids) is null)
			{
				auto hp = c.key in procs;
				if (hp is null || !hp.alive())
				{
					noteObservedDownLocked(c, "process exited");
					gone ~= c;
				}
			}
		}
		foreach (c; gone)
		{
			if (!retention.retainStopped)
				evictTransientCardLocked(c, "observed process ended (stopped history disabled)");
			else
				releaseUndefinedObservedLocked(c);
		}

		bool[Card] drop;
		foreach (i, c; cards)
		{
			if (!c.observed || c.kind != Kind.server)
				continue;
			auto label = inferServerLabel(c.command, c.exePath, c.cwd);
			foreach (j, other; cards)
			{
				if (j <= i || !other.observed || other.kind != Kind.server)
					continue;
				if (!sameDevTree(c.worktree.path, c.worktree.label, c.cwd, other.worktree.path, other.worktree.label, other.cwd))
					continue;
				auto otherLabel = inferServerLabel(other.command, other.exePath, other.cwd);
				if (!frameworksCompatible(label, otherLabel, c.variant, other.variant))
					continue;
				auto loser = observedDuplicateLoser(c, other);
				drop[loser] = true;
			}
		}
		foreach (c; cards.dup)
			if (c in drop)
				forgetCardLocked(c, "duplicate listener for a server already in this worktree");
	}

	private static Card observedDuplicateLoser(Card a, Card b)
	{
		if (a.live != b.live)
			return a.live ? b : a;
		auto aPrimary = a.port > 0 && a.port < 10_000;
		auto bPrimary = b.port > 0 && b.port < 10_000;
		if (aPrimary != bPrimary)
			return aPrimary ? b : a;
		if (a.port != b.port)
			return a.port <= b.port ? b : a;
		return a.id <= b.id ? b : a;
	}

	private Card adoptObservedLocked(const ObservedProcess op, const DiscoveryConfig cfg)
	{
		import std.path : baseName, dirName, stripExtension;
		import std.string : toLower;

		auto wt = probe(op.cwd);
		auto m = loadManifestQuiet(wt.path, op.cwd);
		auto mc = pickObservedManifestCard(m, op.port);

		string proj;
		if (m.found && m.project.length)
			proj = m.project;
		else if (wt.repoCommonDir.length)
		{
			auto main = baseName(wt.repoCommonDir) == ".git" ? dirName(wt.repoCommonDir) : wt.repoCommonDir;
			proj = baseName(main);
		}
		else if (wt.path.length)
			proj = baseName(wt.path);
		else
			proj = baseName(op.cwd);
		if (!proj.length)
			proj = "local";

		string variant = m.found ? m.variant : "";
		string groupId = m.found ? m.groupId : "";
		string mIcon = (mc !is null && mc.icon.length) ? mc.icon : (m.found ? m.icon : "");
		string mReadiness = mc !is null ? mc.readinessHttp : "";

		auto label = inferServerLabel(op.command, op.exeName, op.cwd);
		if (!label.length)
		{
			auto exeStem = stripExtension(op.exeName).toLower;
			label = cfg.runtimeLabels.get(exeStem, exeStem.length ? exeStem : "web");
		}
		auto peer = liveWorktreePeerLocked(wt.path, op.cwd, wt.label, label, variant);
		if (peer !is null)
		{
			// A server Rundock itself started keeps its command. An extra
			// listener only adjusts a card discovery created.
			if (peer.observed)
				preferPrimaryPortLocked(peer, op);
			return peer;
		}
		auto cardName = sanitize(label);
		auto key = cardKey(proj, variant, wt.label, cardName);
		auto existing = byKey(key);
		if (existing !is null && existing.live && existing.pid != op.pid && existing.port != op.port)
		{
			cardName = sanitize(label ~ "-" ~ op.port.to!string);
			key = cardKey(proj, variant, wt.label, cardName);
			existing = byKey(key);
		}
		bool isNew = existing is null;
		Card c = existing;
		if (c is null)
		{
			c = new Card;
			c.kind = Kind.server;
			c.idSpace = idSpaceFor(Kind.server);
			auto n = c.idSpace in nextIds;
			c.id = n ? *n : 1;
			nextIds[c.idSpace] = c.id + 1;
			c.key = key;
			c.createdAt = nowMs();
			cards ~= c;
		}

		c.project = proj;
		c.variant = variant;
		c.name = cardName;
		c.kind = Kind.server;
		if (groupId.length)
			c.groupId = groupId;
		if (mIcon.length)
			c.icon = mIcon;
		if (mReadiness.length)
			c.readinessHttp = mReadiness;
		c.worktree = wt;
		c.cwd = op.cwd;
		c.command = op.command.dup;
		c.exePath = op.exePath;
		c.port = op.port;
		c.portAuto = false;
		c.provenance.remove("http");
		if (op.port)
			applyPortProbe(c, diagnosePort(op.port));
		else
		{
			c.url = "";
			c.lastReason = portProbeMessage(PortProbeKind.nothingListening, 0, 0);
		}
		c.pid = op.pid;
		c.processCreateTime = op.processCreateTime;
		c.jobName = "";
		c.observed = true;
		c.archived = false;
		c.archivedAt = 0;
		c.startedAt = op.processStartEpochMs > 0 ? op.processStartEpochMs : nowMs();
		c.endedAt = 0;
		c.exitCode = 0;
		c.status = "running";
		c.initiator = Initiator(
			"",
			"",
			"auto-detected (" ~ op.exeName ~ ")",
			"discovery",
			nowMs(),
			op.parentPid,
			op.starterExePath,
			op.starterName,
			op.starterHarness,
			op.starterChatId
		);
		c.provenance["project"] = (m.found && m.project.length) ? "devcentr.sdl" : "discovered";
		if (variant.length)
			c.provenance["variant"] = "devcentr.sdl";
		if (groupId.length)
			c.provenance["groupId"] = "devcentr.sdl";
		if (mIcon.length)
			c.provenance["icon"] = "devcentr.sdl";
		c.provenance["command"] = "discovered";
		auto defined = manifestDefinesObserved(c);
		c.transient = !defined;
		c.provenance["profile"] = defined ? "devcentr.sdl" : "none";

		if (launcher !is null)
		{
			auto h = launcher.reattach(op.pid, op.processCreateTime, "");
			if (h !is null)
				procs[c.key] = h;
		}

		if (isNew)
			emitLocked("card.added", c, toJson(c));
		JSONValue dd = JSONValue.emptyObject;
		dd["pid"] = op.pid;
		dd["port"] = op.port;
		dd["exe"] = op.exeName;
		dd["observed"] = true;
		emitLocked("card.discovered", c, dd);
		return c;
	}

	private Card adoptObservedBinaryLocked(const ObservedProcess op, const DiscoveryConfig cfg)
	{
		import std.path : baseName, dirName, stripExtension;

		auto exeDir = op.exePath.length ? dirName(op.exePath) : "";
		auto wt = probe(op.cwd.length ? op.cwd : exeDir);
		if (!wt.repoCommonDir.length && exeDir.length && (!op.cwd.length || !samePath(op.cwd, exeDir)))
		{
			auto exeWt = probe(exeDir);
			if (exeWt.repoCommonDir.length)
				wt = exeWt;
		}
		auto m = loadManifestQuiet(wt.path, op.cwd.length ? op.cwd : exeDir);

		string proj;
		if (m.found && m.project.length)
			proj = m.project;
		else if (wt.repoCommonDir.length)
		{
			auto main = baseName(wt.repoCommonDir) == ".git" ? dirName(wt.repoCommonDir) : wt.repoCommonDir;
			proj = baseName(main);
		}
		else if (wt.path.length)
			proj = baseName(wt.path);
		else if (op.cwd.length)
			proj = baseName(op.cwd);
		else if (exeDir.length)
			proj = baseName(exeDir);
		if (!proj.length)
			proj = "local";

		string variant = m.found ? m.variant : "";
		string groupId = m.found ? m.groupId : "";
		string mIcon = m.found ? m.icon : "";
		string kind = op.hasWindow ? Kind.gui : Kind.cliRun;

		auto label = stripExtension(op.exeName);
		if (!label.length)
			label = "app";
		auto cardName = sanitize(label);
		auto key = cardKey(proj, variant, wt.label, cardName);
		auto existing = byKey(key);
		if (existing !is null && existing.live && existing.pid != op.pid)
		{
			cardName = sanitize(label ~ "-" ~ op.pid.to!string);
			key = cardKey(proj, variant, wt.label, cardName);
			existing = byKey(key);
		}
		bool isNew = existing is null;
		Card c = existing;
		if (c is null)
		{
			c = new Card;
			c.kind = kind;
			c.idSpace = idSpaceFor(kind);
			auto n = c.idSpace in nextIds;
			c.id = n ? *n : 1;
			nextIds[c.idSpace] = c.id + 1;
			c.key = key;
			c.createdAt = nowMs();
			cards ~= c;
		}

		c.project = proj;
		c.variant = variant;
		c.name = cardName;
		c.kind = kind;
		c.idSpace = idSpaceFor(kind);
		if (groupId.length)
			c.groupId = groupId;
		if (mIcon.length)
			c.icon = mIcon;
		c.worktree = wt;
		c.cwd = op.cwd.length ? op.cwd : exeDir;
		c.command = op.command.length ? op.command.dup : cast(string[]) [op.exePath];
		c.exePath = op.exePath;
		c.port = 0;
		c.portAuto = false;
		c.url = "";
		c.lastReason = "";
		c.pid = op.pid;
		c.processCreateTime = op.processCreateTime;
		c.jobName = "";
		c.observed = true;
		c.archived = false;
		c.archivedAt = 0;
		c.startedAt = op.processStartEpochMs > 0 ? op.processStartEpochMs : nowMs();
		c.endedAt = 0;
		c.exitCode = 0;
		c.status = "running";
		c.initiator = Initiator(
			"",
			"",
			"auto-detected (" ~ op.exeName ~ ")",
			"discovery",
			nowMs(),
			op.parentPid,
			op.starterExePath,
			op.starterName,
			op.starterHarness,
			op.starterChatId
		);
		c.provenance["project"] = (m.found && m.project.length) ? "devcentr.sdl" : "discovered";
		if (variant.length)
			c.provenance["variant"] = "devcentr.sdl";
		if (groupId.length)
			c.provenance["groupId"] = "devcentr.sdl";
		if (mIcon.length)
			c.provenance["icon"] = "devcentr.sdl";
		c.provenance["command"] = "discovered";
		auto defined = manifestDefinesObserved(c);
		c.transient = !defined;
		c.provenance["profile"] = defined ? "devcentr.sdl" : "none";

		if (launcher !is null)
		{
			auto h = launcher.reattach(op.pid, op.processCreateTime, "");
			if (h !is null)
				procs[c.key] = h;
		}

		if (isNew)
			emitLocked("card.added", c, toJson(c));
		JSONValue dd = JSONValue.emptyObject;
		dd["pid"] = op.pid;
		dd["port"] = 0;
		dd["exe"] = op.exeName;
		dd["kind"] = c.kind;
		dd["observed"] = true;
		emitLocked("card.discovered", c, dd);
		return c;
	}

	/// How many folder-prefix prompts are waiting. The engine polls faster while this is non-zero
	/// so a process that exits closes its dialog without waiting out the idle scan interval.
	int pendingDiscoveryCount()
	{
		synchronized (mtx)
			return cast(int) pendingDiscoveries.length;
	}

	/// Poll OS listening sockets and (when enabled) included-path binaries against
	/// declarative discovery profiles.
	void pollDiscovery()
	{
		DiscoveryConfig cfg;
		synchronized (mtx)
			cfg = effectiveDiscoveryConfigLocked();

		if (!cfg.listenServers && !cfg.listenBinaries)
		{
			processDiscoveredProcesses([], osBootTimeMs());
			return;
		}

		ObservedProcess[] servers;
		ObservedProcess[] binaries;
		probeDiscoveredProcesses(cfg, servers, binaries);
		ObservedProcess[] combined;
		if (cfg.listenServers)
			combined ~= servers;
		if (cfg.listenBinaries)
			combined ~= binaries;

		processDiscoveredProcesses(combined, osBootTimeMs());
	}

	/// Process a snapshot of observed listening servers and binary runs against declarative discovery profiles.
	void processDiscoveredProcesses(const(ObservedProcess)[] rawObserved, long bootMs = 0)
	{
		const(ObservedProcess)[] rawServers;
		const(ObservedProcess)[] rawBinaries;
		foreach (op; rawObserved)
		{
			if (op.isBinary)
				rawBinaries ~= op;
			else
				rawServers ~= op;
		}
		auto servers = collapseChildListeners(rawServers);
		auto binaries = collapseChildBinaries(rawBinaries);
		auto now = nowMs();

		synchronized (mtx)
		{
			auto cfg = effectiveDiscoveryConfigLocked();
			auto activeServers = cfg.listenServers ? servers : [];
			auto activeBinaries = cfg.listenBinaries ? binaries : [];
			ObservedProcess[] combined = activeServers ~ activeBinaries;
			reconcileObservedLocked(cfg, combined);

			bool[int] activePids;
			bool[ushort] activePorts;
			foreach (c; cards)
			{
				if (!c.live)
					continue;
				if (c.pid > 0)
					activePids[c.pid] = true;
				if (c.port > 0)
					activePorts[c.port] = true;
			}
			// Only expand full process trees (which may invoke CreateToolhelp32Snapshot
			// on observed cards without a Job Object) when an unmatched non-excluded
			// candidate or open pending prompt actually needs descendant matching.
			bool needTreeExpansion = pendingDiscoveries.length > 0;
			if (!needTreeExpansion)
			{
				foreach (op; combined)
				{
					bool unmatched = (op.pid > 0 && op.pid !in activePids)
						&& (op.port == 0 || op.port !in activePorts);
					if (!unmatched)
						continue;
					if (op.isBinary || (op.cwd.length && evaluateDiscoveryPath(cfg, op.exePath, op.cwd, op.port) != PathVerdict.excluded))
					{
						needTreeExpansion = true;
						break;
					}
				}
			}
			if (needTreeExpansion)
			{
				foreach (c; cards)
				{
					if (!c.live)
						continue;
					if (auto h = c.key in procs)
						foreach (tp; h.treePids())
							if (tp > 0)
								activePids[tp] = true;
				}
			}

			bool pendingChanged;
			if (!cfg.listenServers)
			{
				if (pendingDiscoveries.length)
				{
					pendingDiscoveries = null;
					pendingChanged = true;
				}
			}
			else
			{
				// Prune pending discoveries only when their runtime actually disappears or was adopted.
				// Match by PID or stable `cwd|exeName` id so worker PID rotations under the same
				// folder/executable update in place without churning or reordering the dialog queue.
				import std.string : toLower;

				bool[int] liveObsPids;
				bool[string] liveObsIds;
				foreach (op; activeServers)
				{
					liveObsPids[op.pid] = true;
					if (op.cwd.length && op.pid !in activePids && op.port !in activePorts)
						liveObsIds[op.cwd.toLower ~ "|" ~ op.exeName.toLower] = true;
				}

				PendingDiscovery[] keptPending;
				foreach (pd; pendingDiscoveries)
				{
					// Same pid is not enough: Windows reuses PIDs. A different process that
					// inherited the number must not keep this prompt. The cwd|exe id still
					// keeps it across a worker restart in the same folder.
					bool sameProcess = false;
					if (pd.pid in liveObsPids && pd.pid !in activePids && pd.port !in activePorts)
					{
						sameProcess = pd.processCreateTime == 0;
						if (!sameProcess)
						{
							foreach (op; activeServers)
							{
								if (op.pid != pd.pid)
									continue;
								sameProcess = op.processCreateTime == 0
									|| op.processCreateTime == pd.processCreateTime;
								break;
							}
						}
					}
					auto stillPresent = sameProcess || (pd.id in liveObsIds);
					if (stillPresent)
						keptPending ~= pd;
					else
						pendingChanged = true;
				}
				pendingDiscoveries = keptPending;

				foreach (op; activeServers)
				{
					if (op.pid in activePids || op.port in activePorts)
						continue;
					if (!op.cwd.length)
						continue;
					auto verdict = evaluateDiscoveryPath(cfg, op.exePath, op.cwd, op.port);
					if (verdict == PathVerdict.excluded)
						continue;
					if (verdict == PathVerdict.included)
					{
						adoptObservedLocked(op, cfg);
						activePids[op.pid] = true;
						activePorts[op.port] = true;
						continue;
					}

					// Unknown folder outside known no-fly zones and outside included paths.
					if (bootMs > 0 && cfg.bootGraceSec > 0 && op.processStartEpochMs > 0
							&& op.processStartEpochMs <= bootMs + cast(long) cfg.bootGraceSec * 1000)
						continue;

					auto id = op.cwd.toLower ~ "|" ~ op.exeName.toLower;
					if (id in dismissedDiscoveryIds)
						continue;
					bool already;
					foreach (ref pd; pendingDiscoveries)
						if (pd.id == id)
						{
							pd.pid = op.pid;
							pd.processCreateTime = op.processCreateTime;
							pd.port = op.port;
							pd.url = "http://localhost:" ~ op.port.to!string ~ "/";
							pd.exePath = op.exePath;
							pd.cwd = op.cwd;
							pd.pathSegments = splitPathSegments(discoveryPromptPath(op.exePath, op.cwd));
							already = true;
							break;
						}
					if (already)
						continue;

					PendingDiscovery pd;
					pd.id = id;
					pd.pid = op.pid;
					pd.processCreateTime = op.processCreateTime;
					pd.port = op.port;
					pd.url = "http://localhost:" ~ op.port.to!string ~ "/";
					pd.exePath = op.exePath;
					pd.exeName = op.exeName;
					pd.cwd = op.cwd;
					pd.command = op.command.dup;
					pd.commandLine = op.commandLine;
					pd.pathSegments = splitPathSegments(discoveryPromptPath(op.exePath, op.cwd));
					pd.detectedAt = now;
					pendingDiscoveries ~= pd;
					pendingChanged = true;
					emitLocked("discovery.pending", null, pd.toJson());
				}
			}

			// Binary run discovery: strictly included paths only; never queues pending prompts.
			if (cfg.listenBinaries)
			{
				foreach (op; activeBinaries)
				{
					if (op.pid <= 0 || op.pid in activePids || !op.exePath.length)
						continue;
					if (evaluateBinaryDiscoveryPath(cfg, op.exePath, op.cwd) == PathVerdict.included)
					{
						adoptObservedBinaryLocked(op, cfg);
						activePids[op.pid] = true;
					}
				}
			}

			bool firstScan = !initialDiscoveryDone;
			initialDiscoveryDone = true;
			lastDiscoveryAt = now;
			if (pendingChanged || firstScan)
				emitLocked("discovery.updated", null);
			if (dirty)
				saveLocked();
		}
	}

	/// Apply the user's Include / Exclude / Dismiss decision from the folder-prefix dialog.
	JSONValue decideDiscovery(string id, string action, string pathPrefix)
	{
		synchronized (mtx)
		{
			if (action == "dismiss")
			{
				if (id.length)
					dismissedDiscoveryIds[id] = true;
				PendingDiscovery[] kept;
				foreach (pd; pendingDiscoveries)
					if (pd.id != id)
						kept ~= pd;
				pendingDiscoveries = kept;
				emitLocked("discovery.updated", null);
				return discoveryStateLocked();
			}

			if (action != "include" && action != "exclude")
				throw new RpcError(ErrCode.invalidParams, "action must be include, exclude, or dismiss");
			if (!pathPrefix.length)
				throw new RpcError(ErrCode.invalidParams, "pathPrefix is required for " ~ action);

			upsertUserDiscoveryRule(dir_, action, pathPrefix);
			auto cfg = effectiveDiscoveryConfigLocked();

			PendingDiscovery[] remaining;
			foreach (pd; pendingDiscoveries)
			{
				auto v = evaluateDiscoveryPath(cfg, pd.exePath, pd.cwd, pd.port);
				if (v == PathVerdict.included)
				{
					ObservedProcess op;
					op.pid = pd.pid;
					op.processCreateTime = pd.processCreateTime;
					op.processStartEpochMs = pd.detectedAt;
					op.port = pd.port;
					op.exePath = pd.exePath;
					op.exeName = pd.exeName;
					op.cwd = pd.cwd;
					op.command = pd.command.dup;
					op.commandLine = pd.commandLine;
					adoptObservedLocked(op, cfg);
				}
				else if (v == PathVerdict.unknown && pd.id != id)
				{
					remaining ~= pd;
				}
			}
			pendingDiscoveries = remaining;
			emitLocked("discovery.updated", null);
			saveLocked();
			return discoveryStateLocked();
		}
	}

	/// Remove a persisted user discovery path rule.
	JSONValue removeDiscoveryRule(string pathPrefix)
	{
		synchronized (mtx)
		{
			if (!pathPrefix.length)
				throw new RpcError(ErrCode.invalidParams, "path is required");
			removeUserDiscoveryRule(dir_, pathPrefix);
			emitLocked("discovery.updated", null);
			return discoveryStateLocked();
		}
	}

	/// Take over an externally observed card: stop the external process and re-launch it under Rundock management.
	JSONValue takeover(string ref_, const Actor a)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			if (!c.command.length)
				throw new RpcError(ErrCode.domain, c.shortId ~ " has no captured command to take over");
			if (c.live)
				stopLocked(c, "taken over by Rundock");
			c.observed = false;
			touch(c, a, false);
			spawnLocked(c);
			saveLocked();
			return toJson(c);
		}
	}

	/// Stop every live process (engine shutdown with --stop-cards). Cards are kept as `stopped`.
	void stopAll(string reason)
	{
		synchronized (mtx)
		{
			foreach (c; cards)
				if (c.live)
					stopLocked(c, reason);
			foreach (c; cards.dup)
				if (c.observed && !c.live)
					releaseUndefinedObservedLocked(c);
			saveLocked();
		}
	}

	/// Persist current registry state without stopping live detached processes (normal engine exit/restart).
	void saveSnapshot()
	{
		synchronized (mtx)
			saveLocked();
	}
}

// ---------------------------------------------------------------- ports

/// A free loopback TCP port chosen by the OS.
ushort freePort()
{
	import std.socket : TcpSocket, InternetAddress, SocketOptionLevel, SocketOption;

	auto s = new TcpSocket;
	scope (exit)
		s.close();
	s.bind(new InternetAddress("127.0.0.1", 0));
	return (cast(InternetAddress) s.localAddress).port;
}

/// True when nothing is listening on 127.0.0.1:port.
bool portFree(ushort port)
{
	import std.socket : TcpSocket, InternetAddress;

	try
	{
		auto s = new TcpSocket;
		scope (exit)
			s.close();
		s.bind(new InternetAddress("127.0.0.1", port));
		return true;
	}
	catch (Exception)
		return false;
}

/// What a short loopback GET / actually found. An HTTP error is not "no page,"
/// and a missing log is not evidence that the port is closed.
enum PortProbeKind
{
	nothingListening,
	pageUp,
	httpError,
	timedOut,
	probeFailed,
	notHttp,
}

struct PortProbe
{
	PortProbeKind kind;
	ushort port;
	int status;
	string message;
}

string portProbeMessage(PortProbeKind kind, ushort port, int status)
{
	auto p = port ? port.to!string : "";
	final switch (kind)
	{
	case PortProbeKind.pageUp:
		return "Port " ~ p ~ " is up and serving a page. Rundock did not start it, so there is no log here.";
	case PortProbeKind.httpError:
		return "Port " ~ p ~ " is open, but the request returned HTTP " ~ status.to!string
			~ ". Rundock did not start this process, so there is no log here.";
	case PortProbeKind.timedOut:
		return "Port " ~ p ~ " is open, but the request timed out. Rundock did not start this process, so there is no log here.";
	case PortProbeKind.probeFailed:
		return "Port " ~ p ~ " is open, but the HTTP probe failed. Rundock did not start this process, so there is no log here.";
	case PortProbeKind.nothingListening:
		return port ? "Nothing is listening on port " ~ p ~ "." : "Nothing is listening on this port.";
	case PortProbeKind.notHttp:
		return "Something is listening on port " ~ p ~ ", but it is not a web page.";
	}
}

private bool portProbeFresh(const Card c)
{
	return c.portProbeAtMs > 0 && nowMs() - c.portProbeAtMs < 3_000;
}

private void applyPortProbe(Card c, PortProbe p)
{
	c.portProbeAtMs = nowMs();
	c.lastReason = p.message;
	if (p.kind == PortProbeKind.pageUp || p.kind == PortProbeKind.httpError)
	{
		c.url = "http://localhost:" ~ c.port.to!string ~ "/";
		c.provenance["http"] = p.kind == PortProbeKind.pageUp ? "yes" : "error";
	}
	else
	{
		c.url = "";
		c.provenance["http"] = p.kind == PortProbeKind.notHttp ? "no" : "unknown";
	}
}

private bool isWouldBlock(int err)
{
	version (Windows)
		return err == 10035 || err == 10036;
	else version (OSX)
		return err == 35 || err == 36;
	else version (FreeBSD)
		return err == 35 || err == 36;
	else
		return err == 11 || err == 115;
}

private bool isRefused(int err)
{
	version (Windows)
		return err == 10061;
	else version (OSX)
		return err == 61;
	else version (FreeBSD)
		return err == 61;
	else
		return err == 111;
}

private int parseHttpStatus(const(ubyte)[] buf)
{
	import std.conv : to;

	if (buf.length < 12)
		return -1;
	auto s = cast(string) buf;
	if (s.length < 5 || s[0 .. 5] != "HTTP/")
		return -1;
	auto sp = s.indexOf(' ');
	if (sp < 0 || cast(size_t) sp + 4 > s.length)
		return -1;
	auto digits = s[sp + 1 .. sp + 4];
	foreach (ch; digits)
		if (ch < '0' || ch > '9')
			return -1;
	try
		return digits.to!int;
	catch (Exception)
		return -1;
}

private struct HttpAttempt
{
	enum Phase
	{
		refused,
		connectTimeout,
		connectFail,
		done,
	}

	Phase phase;
	PortProbe probe;
}

private HttpAttempt probeHttp(Address addr, Duration connectWait, Duration readWait)
{
	import std.socket;

	HttpAttempt a;
	auto s = new Socket(addr.addressFamily, SocketType.STREAM, ProtocolType.TCP);
	scope (exit)
		s.close();
	s.blocking = false;
	try
		s.connect(addr);
	catch (SocketOSException e)
	{
		if (!isWouldBlock(e.errorCode))
		{
			a.phase = isRefused(e.errorCode) ? HttpAttempt.Phase.refused : HttpAttempt.Phase.connectFail;
			return a;
		}
	}
	catch (Exception)
	{
		a.phase = HttpAttempt.Phase.connectFail;
		return a;
	}

	auto ws = new SocketSet;
	ws.add(s);
	auto es = new SocketSet;
	es.add(s);
	if (Socket.select(null, ws, es, connectWait) <= 0 || !ws.isSet(s))
	{
		a.phase = HttpAttempt.Phase.connectTimeout;
		return a;
	}
	int err;
	s.getOption(SocketOptionLevel.SOCKET, SocketOption.ERROR, err);
	if (err != 0)
	{
		a.phase = isRefused(err) ? HttpAttempt.Phase.refused : HttpAttempt.Phase.connectFail;
		return a;
	}

	immutable ubyte[] req = cast(immutable(ubyte)[])
		"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nAccept: */*\r\n\r\n";
	try
	{
		if (s.send(req) <= 0)
		{
			a.phase = HttpAttempt.Phase.done;
			a.probe.kind = PortProbeKind.probeFailed;
			return a;
		}
	}
	catch (Exception)
	{
		a.phase = HttpAttempt.Phase.done;
		a.probe.kind = PortProbeKind.probeFailed;
		return a;
	}

	ubyte[160] buf;
	size_t got;
	bool timedOut = false;
	auto deadline = MonoTime.currTime + readWait;
	try
	{
		while (got < buf.length)
		{
			auto left = deadline - MonoTime.currTime;
			if (left <= Duration.zero)
			{
				timedOut = true;
				break;
			}
			auto rs = new SocketSet;
			rs.add(s);
			auto sel = Socket.select(rs, null, null, left);
			if (sel == 0)
			{
				timedOut = true;
				break;
			}
			if (sel < 0 || !rs.isSet(s))
				break;
			auto chunk = s.receive(buf[got .. $]);
			if (chunk <= 0)
				break;
			got += chunk;
			if ((cast(string) buf[0 .. got]).indexOf('\n') >= 0 && got >= 12)
				break;
		}
	}
	catch (SocketOSException e)
	{
		if (!isWouldBlock(e.errorCode) && got == 0)
		{
			a.phase = HttpAttempt.Phase.done;
			a.probe.kind = PortProbeKind.notHttp;
			return a;
		}
	}
	catch (Exception)
	{
		if (got == 0)
		{
			a.phase = HttpAttempt.Phase.done;
			a.probe.kind = PortProbeKind.notHttp;
			return a;
		}
	}

	a.phase = HttpAttempt.Phase.done;
	if (got == 0)
	{
		a.probe.kind = (timedOut || MonoTime.currTime >= deadline) ? PortProbeKind.timedOut : PortProbeKind.notHttp;
		return a;
	}
	auto status = parseHttpStatus(buf[0 .. got]);
	if (status < 100)
	{
		a.probe.kind = PortProbeKind.notHttp;
		return a;
	}
	a.probe.status = status;
	a.probe.kind = (status >= 200 && status < 400) ? PortProbeKind.pageUp : PortProbeKind.httpError;
	return a;
}

/// GET / on loopback and classify the result. A 2xx/3xx page, an HTTP error,
/// a timeout, a closed port, and a non-HTTP listener are different answers.
PortProbe diagnosePort(ushort port, Duration connectWait = 300.msecs, Duration readWait = 800.msecs)
{
	import std.socket;

	PortProbe r;
	r.port = port;
	if (!port)
	{
		r.kind = PortProbeKind.nothingListening;
		r.message = portProbeMessage(r.kind, port, 0);
		return r;
	}

	Address[] addrs;
	try
		addrs ~= new InternetAddress("127.0.0.1", port);
	catch (Exception)
	{
	}
	try
		addrs ~= new Internet6Address("::1", port);
	catch (Exception)
	{
	}

	foreach (addr; addrs)
	{
		HttpAttempt attempt;
		try
			attempt = probeHttp(addr, connectWait, readWait);
		catch (Exception)
			continue;
		if (attempt.phase != HttpAttempt.Phase.done)
			continue;
		attempt.probe.port = port;
		attempt.probe.message = portProbeMessage(attempt.probe.kind, port, attempt.probe.status);
		return attempt.probe;
	}

	r.kind = PortProbeKind.nothingListening;
	r.message = portProbeMessage(r.kind, port, 0);
	return r;
}

/// True when something accepts TCP connections on localhost:port (IPv4 or IPv6).
bool portOpen(ushort port)
{
	import std.socket;

	foreach (addr; [cast(Address) new InternetAddress("127.0.0.1", port),
			cast(Address) new Internet6Address("::1", port)])
	{
		try
		{
			auto s = new Socket(addr.addressFamily, SocketType.STREAM, ProtocolType.TCP);
			scope (exit)
				s.close();
			s.blocking = false;
			try
				s.connect(addr);
			catch (SocketException)
				continue;
			auto ws = new SocketSet;
			ws.add(s);
			auto es = new SocketSet;
			es.add(s);
			auto n = Socket.select(null, ws, es, 200.msecs);
			if (n > 0 && ws.isSet(s) && !es.isSet(s))
			{
				int err;
				s.getOption(SocketOptionLevel.SOCKET, SocketOption.ERROR, err);
				if (err == 0)
					return true;
			}
		}
		catch (Exception)
		{
		}
	}
	return false;
}
