/// The card registry: cards, subscribers, push hand-off, process lifecycle,
/// the durable session file (`registry.json`), and the append-only event log
/// (`events.jsonl`). Every client operation lands here under one lock.
module rundock.engine.registry;

import core.sync.condition : Condition;
import core.sync.mutex : Mutex;
import core.time : msecs, MonoTime, Duration;
import std.algorithm.sorting : sort;
import std.array : array;
import std.conv : to;
import std.file : exists, mkdirRecurse, readText, rename, write, append;
import std.json;
import std.path : buildPath;
import std.string : replace, splitLines, strip;

import rundock.client.protocol;
import rundock.colorize : colorizedOutput;
import rundock.engine.context : discoverCardContext;
import rundock.engine.identity : probe;
import rundock.engine.model;
import rundock.engine.proc;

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
	private string dir_;
	private Launcher launcher;
	private string selfExe;
	private Card[] cards;
	private long[string] nextIds;
	private long seq;
	private JSONValue[] ring;
	private long ringFirst = 1;
	private ProcHandle[string] procs;
	private bool dirty;
	Timing timing;

	/// Open (or create) the session in `dir`.
	this(string dir, Launcher launcher, string selfExe = "")
	{
		mtx = new Mutex;
		cond = new Condition(mtx);
		dir_ = dir;
		this.launcher = launcher;
		this.selfExe = selfExe;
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
			long recovered;
			if (exists(registryPath()))
			{
				auto j = parseJSON(readText(registryPath()));
				seq = getLong(j, "seq");
				if (auto n = "nextIds" in j.object)
					foreach (k, v; n.object)
						nextIds[k] = v.integer;
				if (auto cs = "cards" in j.object)
					foreach (e; cs.array)
					{
						auto c = cardFromJson(e);
						if (c.live)
						{
							c.status = "stopped";
							c.pid = 0;
							c.endedAt = nowMs();
							c.lastReason = "engine restarted; the process ended with the previous engine";
							recovered++;
						}
						if (c.push.state == "push-waiting" || c.push.state == "claimed")
							c.push.offeredAt = nowMs(); // fresh offer window after restart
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
		throw new RpcError(ErrCode.notFound, "no card '" ~ r ~ "'. Run `rundock status` to list cards.");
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
		JSONValue d = JSONValue.emptyObject;
		d["from"] = c.status;
		d["to"] = to;
		if (reason.length)
			d["reason"] = reason;
		c.status = to;
		if (reason.length)
			c.lastReason = reason;
		emitLocked("card.state", c, d);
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
			throw new RpcError(ErrCode.domain, e.msg);
		}
		procs[c.key] = h;
		c.pid = h.pid;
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

	private void stopLocked(Card c, string reason)
	{
		if (auto h = c.key in procs)
		{
			if (c.status == "frozen")
				h.resume();
			h.stop();
			procs.remove(c.key);
		}
		c.endedAt = nowMs();
		c.pid = 0;
		setStatus(c, "stopped", reason);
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
					if (mode == "start" || (s.command.length && c.command != s.command))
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

	/// Stop, keeping the card, subscribers, and log.
	JSONValue stop(string ref_)
	{
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			if (c.live)
				stopLocked(c, "stopped by request");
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

	/// Snapshot of every card plus `seq`.
	JSONValue state()
	{
		synchronized (mtx)
		{
			auto now = nowMs();
			JSONValue r = JSONValue.emptyObject;
			r["v"] = apiVersion;
			r["seq"] = seq;
			JSONValue[] cs;
			foreach (c; cards)
				cs ~= toJson(c, now);
			r["cards"] = JSONValue(cs);
			return r;
		}
	}

	/// One card's details.
	JSONValue card(string ref_)
	{
		synchronized (mtx)
			return toJson(resolveLocked(ref_));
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

	/// Last `tail` lines of the card's log.
	JSONValue output(string ref_, long tail)
	{
		string path;
		string id;
		synchronized (mtx)
		{
			auto c = resolveLocked(ref_);
			path = c.logPath;
			id = c.shortId;
		}
		JSONValue r = JSONValue.emptyObject;
		r["id"] = id;
		r["logPath"] = path;
		string text;
		if (path.length && exists(path))
		{
			import std.stdio : File;

			auto f = File(path, "rb");
			auto size = f.size;
			enum cap = 4 * 1024 * 1024;
			if (size > cap)
				f.seek(size - cap);
			auto buf = new ubyte[cast(size_t)(size > cap ? cap : size)];
			auto got = f.rawRead(buf);
			text = cast(string) got.idup;
			import std.encoding : sanitize;

			text = sanitize(text);
		}
		auto lines = text.splitLines;
		if (tail > 0 && lines.length > tail)
			lines = lines[$ - cast(size_t) tail .. $];
		import std.array : join;

		r["lines"] = JSONValue(lines);
		r["text"] = lines.join("\n");
		// Structured, muted colors for hosts (the desktop reveals them on hover).
		// Split on "\n" only so carriage-return overwrites collapse into one line.
		try
			r["colorized"] = colorizedOutput(text, tail);
		catch (Exception)
		{
		}
		return r;
	}

	/// Discover profile-driven environment links and schema-matched settings for a card.
	JSONValue cardContext(string ref_)
	{
		auto snap = new Card;
		string id;
		string key;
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
			foreach (k, v; c.env)
				snap.env[k] = v;
		}
		auto ctx = discoverCardContext(snap, dir_);
		auto j = ctx.toJson();
		j["id"] = id;
		j["key"] = key;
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
			foreach (c; cards)
			{
				if (auto h = c.key in procs)
				{
					if (c.status != "frozen" && !h.alive())
					{
						c.exitCode = h.exitCode;
						c.endedAt = now;
						c.pid = 0;
						procs.remove(c.key);
						JSONValue d = JSONValue.emptyObject;
						d["exitCode"] = c.exitCode;
						append(c.logPath, "== rundock " ~ iso(now) ~ " exit code " ~ c.exitCode.to!string ~ "\n");
						if (c.kind == Kind.cliRun)
						{
							emitLocked("run.finished", c, d);
							setStatus(c, c.exitCode == 0 ? "succeeded" : "failed");
						}
						else
						{
							emitLocked("instance.exited", c, d);
							setStatus(c, "exited", "process exited with code " ~ c.exitCode.to!string);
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

	/// Re-check one-shot cards against their worktree; mark stale when HEAD or the dirty hash moved.
	void refreshStale()
	{
		struct Item
		{
			string key;
			string path;
		}

		Item[] items;
		synchronized (mtx)
			foreach (c; cards)
				if (c.kind == Kind.cliRun && !c.live && c.worktree.path.length && c.runCount > 0)
					items ~= Item(c.key, c.worktree.path);
		foreach (it; items)
		{
			auto w = probe(it.path);
			if (!w.path.length)
				continue;
			synchronized (mtx)
			{
				auto c = byKey(it.key);
				if (c is null || c.live)
					continue;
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
					saveLocked();
				}
			}
		}
	}

	/// Stop every live process (engine shutdown). Cards are kept as `stopped`.
	void stopAll(string reason)
	{
		synchronized (mtx)
		{
			foreach (c; cards)
				if (c.live)
					stopLocked(c, reason);
			saveLocked();
		}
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
