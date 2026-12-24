/// Card, subscriber, worktree, and push records, with JSON round-tripping.
///
/// A *card* is the stable identity shown in a UI. The process behind it may be
/// starting, running, frozen, stopped, or exited; a cli-run card records its last run.
module rundock.engine.model;

import std.datetime.systime : SysTime, Clock;
import std.datetime.timezone : UTC;
import std.json;

import rundock.client.protocol : cardSchema, idSpaceFor, Kind;

/// Milliseconds since the Unix epoch, UTC.
long nowMs()
{
	return (Clock.currStdTime - epochHnsecs) / 10_000;
}

/// SysTime.stdTime of 1970-01-01T00:00:00Z.
enum long epochHnsecs = 621_355_968_000_000_000L;

/// ISO-8601 UTC string for `ms` (empty for 0).
string iso(long ms)
{
	if (ms <= 0)
		return "";
	auto st = SysTime(ms * 10_000 + epochHnsecs, UTC());
	auto s = st.toISOExtString();
	return s;
}

/// Parse an ISO string written by `iso`, or 0.
long parseIso(string s)
{
	if (!s.length)
		return 0;
	try
	{
		auto st = SysTime.fromISOExtString(s);
		return (st.stdTime - epochHnsecs) / 10_000;
	}
	catch (Exception)
		return 0;
}

/// Git checkout facts for a card.
struct Worktree
{
	string path;
	string label;
	string branch;
	string head;
	string dirtyHash;
	string repoCommonDir;
	bool linked;
}

/// One agent chat (or other client) that uses a card.
struct Subscriber
{
	string harness;
	string chatId;
	string purpose;
	string status = "connected"; /// connected | disconnected
	long since;
	long lastActiveAt;

	/// `harness:chatId`
	string who() const
	{
		return harness ~ ":" ~ chatId;
	}
}

/// Who started a card, and how.
struct Initiator
{
	string harness;
	string chatId;
	string terminal;
	string via; /// cli | http | rpc | discovery
	long at;
	int parentPid;
	string starterExePath;
	string starterName;
	string starterHarness;
	string starterChatId;
}

/// Push-waiting hand-off state (D7).
struct PushInfo
{
	string state = "idle"; /// idle | push-waiting | claimed | pushed | failed
	string offeredTo;
	long offeredAt;
	string holder;
	string[] queue; /// remaining candidates after offeredTo, most recent first
	string[] tried;
	long requestedAt;
	string reason;
}

/// One step inside a multi-step execution battery (`cli-run` card with `steps.length > 0`).
struct BatteryStep
{
	string label;
	string[] command;
	string cwd; /// optional override (relative to card.cwd or absolute)
	string[string] env;
	bool continueOnError;
	string status = "pending"; /// pending | running | succeeded | failed | skipped | stopped
	int exitCode;
	long startedAt;
	long endedAt;
	long logOffset;
	long logEndOffset;
	int pid;
}

/// A docked thing: server, folder server, GUI session, or one-shot CLI run (single or battery).
final class Card
{
	long id;
	string idSpace;
	string key;
	string project;
	string variant;
	string name;
	string kind;
	string groupId;
	Worktree worktree;
	string icon;
	string url;
	ushort port;
	bool portAuto;
	string readinessHttp;
	string[] command;
	string cwd;
	string[string] env;
	string serveDir;
	bool liveReload;
	BatteryStep[] steps;
	bool continueOnError;
	int currentStep = -1;
	bool transient;
	bool archiveOnExit;
	bool archived;
	long archivedAt;
	bool observed; /// true when adopted from an externally launched process
	string exePath; /// executable image path (for observed/adopted processes)
	string externalLogMode; /// probed stdout mode: file | console | pipe | null | none | unknown
	string externalLogPath; /// disk file path when externalLogMode == "file"
	string externalLogDetail; /// human-readable explanation of external stdout mode
	bool externalLogAttached; /// true when user opted in to tailing external file or console buffer
	ulong processCreateTime; /// Win32 FILETIME creation stamp for safe PID re-attachment
	string jobName; /// Win32 named Job Object for surviving engine restarts
	Initiator initiator;
	Subscriber[] subscribers;
	string status = "stopped"; /// starting | running | frozen | stopped | exited | succeeded | failed
	long createdAt;
	long startedAt;
	long endedAt;
	int exitCode;
	int pid;
	string logPath;
	long logOffset; /// byte offset in logPath where the current run starts
	string[string] provenance;
	PushInfo push;
	bool stale;
	string runHead;
	string runDirtyHash;
	long runCount;
	string lastReason;
	/// In-memory time of the last loopback page probe. Not written to the session file.
	long portProbeAtMs;

	/// `server 3`, `app 1`, `run 2`.
	string shortId() const
	{
		import std.conv : to;

		return idSpace ~ " " ~ id.to!string;
	}

	/// True when the process behind the card is alive (or suspended).
	bool live() const
	{
		return status == "starting" || status == "running" || status == "frozen";
	}

	/// True when this card runs an ordered battery of steps.
	bool isBattery() const
	{
		return steps.length > 0;
	}

	/// Derived section: `archived` when archived, `active` when live
	/// (`starting`, `running`, `frozen`), else `stopped`.
	string section() const
	{
		if (archived)
			return "archived";
		return live ? "active" : "stopped";
	}

	/// Number of connected subscribers.
	size_t connectedCount() const
	{
		size_t n;
		foreach (s; subscribers)
			if (s.status == "connected")
				n++;
		return n;
	}

	/// Index of subscriber `who` or -1.
	ptrdiff_t findSubscriber(string who) const
	{
		foreach (i, s; subscribers)
			if (s.who == who)
				return cast(ptrdiff_t) i;
		return -1;
	}
}

/// Build the stable card key `<project>/<variant|_>/<worktree-label|_>/<name>`.
string cardKey(string project, string variant, string worktreeLabel, string name)
{
	return project ~ "/" ~ (variant.length ? variant : "_") ~ "/"
		~ (worktreeLabel.length ? worktreeLabel : "_") ~ "/" ~ name;
}

// ---------------------------------------------------------------- JSON

private JSONValue strArr(const string[] a)
{
	JSONValue[] o;
	foreach (s; a)
		o ~= JSONValue(s);
	return JSONValue(o);
}

private string[] toStrArr(const JSONValue* v)
{
	string[] o;
	if (v is null || v.type != JSONType.array)
		return o;
	foreach (e; v.array)
		o ~= e.str;
	return o;
}

private JSONValue strMap(const string[string] m)
{
	JSONValue o = JSONValue.emptyObject;
	foreach (k, v; m)
		o[k] = v;
	return o;
}

private string[string] toStrMap(const JSONValue* v)
{
	string[string] o;
	if (v is null || v.type != JSONType.object)
		return o;
	foreach (k, e; v.object)
		o[k] = e.str;
	return o;
}

/// String field or default.
string getStr(const JSONValue j, string k, string def = "")
{
	if (j.type != JSONType.object)
		return def;
	auto p = k in j.object;
	if (p is null)
		return def;
	if (p.type == JSONType.string)
		return p.str;
	if (p.type == JSONType.null_)
		return def;
	return p.toString();
}

/// Integer field or default.
long getLong(const JSONValue j, string k, long def = 0)
{
	if (j.type != JSONType.object)
		return def;
	auto p = k in j.object;
	if (p is null)
		return def;
	switch (p.type)
	{
	case JSONType.integer:
		return p.integer;
	case JSONType.uinteger:
		return cast(long) p.uinteger;
	case JSONType.float_:
		return cast(long) p.floating;
	case JSONType.string:
		import std.conv : to;

		try
			return p.str.to!long;
		catch (Exception)
			return def;
	default:
		return def;
	}
}

/// Boolean field or default.
bool getBool(const JSONValue j, string k, bool def = false)
{
	if (j.type != JSONType.object)
		return def;
	auto p = k in j.object;
	if (p is null)
		return def;
	if (p.type == JSONType.true_)
		return true;
	if (p.type == JSONType.false_)
		return false;
	if (p.type == JSONType.string)
		return p.str == "true" || p.str == "1" || p.str == "yes";
	return def;
}

JSONValue toJson(const Worktree w)
{
	JSONValue o = JSONValue.emptyObject;
	o["path"] = w.path;
	o["label"] = w.label;
	o["branch"] = w.branch;
	o["head"] = w.head;
	o["dirtyHash"] = w.dirtyHash;
	o["repoCommonDir"] = w.repoCommonDir;
	o["linked"] = w.linked;
	return o;
}

Worktree worktreeFromJson(const JSONValue j)
{
	Worktree w;
	w.path = getStr(j, "path");
	w.label = getStr(j, "label");
	w.branch = getStr(j, "branch");
	w.head = getStr(j, "head");
	w.dirtyHash = getStr(j, "dirtyHash");
	w.repoCommonDir = getStr(j, "repoCommonDir");
	w.linked = getBool(j, "linked");
	return w;
}

JSONValue toJson(const Subscriber s)
{
	JSONValue o = JSONValue.emptyObject;
	o["harness"] = s.harness;
	o["chatId"] = s.chatId;
	o["purpose"] = s.purpose;
	o["status"] = s.status;
	o["since"] = iso(s.since);
	o["lastActiveAt"] = iso(s.lastActiveAt);
	return o;
}

Subscriber subscriberFromJson(const JSONValue j)
{
	Subscriber s;
	s.harness = getStr(j, "harness");
	s.chatId = getStr(j, "chatId");
	s.purpose = getStr(j, "purpose");
	s.status = getStr(j, "status", "connected");
	s.since = parseIso(getStr(j, "since"));
	s.lastActiveAt = parseIso(getStr(j, "lastActiveAt"));
	return s;
}

JSONValue toJson(const Initiator i)
{
	JSONValue o = JSONValue.emptyObject;
	o["harness"] = i.harness;
	o["chatId"] = i.chatId;
	o["terminal"] = i.terminal;
	o["via"] = i.via;
	o["at"] = iso(i.at);
	if (i.parentPid > 0)
		o["parentPid"] = i.parentPid;
	if (i.starterExePath.length)
		o["starterExePath"] = i.starterExePath;
	if (i.starterName.length)
		o["starterName"] = i.starterName;
	if (i.starterHarness.length)
		o["starterHarness"] = i.starterHarness;
	if (i.starterChatId.length)
		o["starterChatId"] = i.starterChatId;
	return o;
}

Initiator initiatorFromJson(const JSONValue j)
{
	Initiator i;
	i.harness = getStr(j, "harness");
	i.chatId = getStr(j, "chatId");
	i.terminal = getStr(j, "terminal");
	i.via = getStr(j, "via");
	i.at = parseIso(getStr(j, "at"));
	i.parentPid = cast(int) getLong(j, "parentPid");
	i.starterExePath = getStr(j, "starterExePath");
	i.starterName = getStr(j, "starterName");
	i.starterHarness = getStr(j, "starterHarness");
	i.starterChatId = getStr(j, "starterChatId");
	return i;
}

JSONValue toJson(const PushInfo p)
{
	JSONValue o = JSONValue.emptyObject;
	o["state"] = p.state;
	o["offeredTo"] = p.offeredTo;
	o["offeredAt"] = iso(p.offeredAt);
	o["holder"] = p.holder;
	o["queue"] = strArr(p.queue);
	o["tried"] = strArr(p.tried);
	o["requestedAt"] = iso(p.requestedAt);
	o["reason"] = p.reason;
	return o;
}

PushInfo pushFromJson(const JSONValue j)
{
	PushInfo p;
	p.state = getStr(j, "state", "idle");
	p.offeredTo = getStr(j, "offeredTo");
	p.offeredAt = parseIso(getStr(j, "offeredAt"));
	p.holder = getStr(j, "holder");
	p.queue = toStrArr("queue" in j.object);
	p.tried = toStrArr("tried" in j.object);
	p.requestedAt = parseIso(getStr(j, "requestedAt"));
	p.reason = getStr(j, "reason");
	return p;
}

JSONValue toJson(const BatteryStep s, size_t index, long now = 0)
{
	JSONValue o = JSONValue.emptyObject;
	o["index"] = cast(long) index;
	o["label"] = s.label;
	o["command"] = strArr(s.command);
	o["cwd"] = s.cwd;
	o["env"] = strMap(s.env);
	o["continueOnError"] = s.continueOnError;
	o["status"] = s.status;
	o["exitCode"] = s.exitCode;
	o["startedAt"] = iso(s.startedAt);
	o["endedAt"] = iso(s.endedAt);
	long ref_ = s.status == "running" ? (now ? now : nowMs()) : s.endedAt;
	o["elapsedSec"] = (s.startedAt > 0 && ref_ > s.startedAt) ? (ref_ - s.startedAt) / 1000 : 0;
	o["logOffset"] = s.logOffset;
	o["logEndOffset"] = s.logEndOffset;
	o["pid"] = s.pid;
	return o;
}

BatteryStep stepFromJson(const JSONValue j)
{
	BatteryStep s;
	if (j.type != JSONType.object)
		return s;
	s.label = getStr(j, "label");
	s.command = toStrArr("command" in j.object);
	s.cwd = getStr(j, "cwd");
	s.env = toStrMap("env" in j.object);
	s.continueOnError = getBool(j, "continueOnError");
	s.status = getStr(j, "status", "pending");
	s.exitCode = cast(int) getLong(j, "exitCode");
	s.startedAt = parseIso(getStr(j, "startedAt"));
	s.endedAt = parseIso(getStr(j, "endedAt"));
	s.logOffset = getLong(j, "logOffset");
	s.logEndOffset = getLong(j, "logEndOffset");
	s.pid = cast(int) getLong(j, "pid");
	return s;
}

/// Full card JSON (the v1 wire shape). `now` feeds derived `elapsedSec`.
JSONValue toJson(const Card c, long now = 0)
{
	JSONValue o = JSONValue.emptyObject;
	o["schema"] = cardSchema;
	o["id"] = c.shortId;
	o["num"] = c.id;
	o["idSpace"] = c.idSpace;
	o["key"] = c.key;
	o["project"] = c.project;
	o["variant"] = c.variant;
	o["name"] = c.name;
	o["kind"] = c.kind;
	o["groupId"] = c.groupId.length ? c.groupId : c.project;
	o["worktree"] = toJson(c.worktree);
	o["icon"] = c.icon;
	o["url"] = c.url;
	o["port"] = c.port;
	o["portAuto"] = c.portAuto;
	o["readinessHttp"] = c.readinessHttp;
	o["command"] = strArr(c.command);
	o["cwd"] = c.cwd;
	o["env"] = strMap(c.env);
	o["serveDir"] = c.serveDir;
	o["liveReload"] = c.liveReload;
	JSONValue[] stepArr;
	long stPassed, stFailed, stSkipped, stRunning, stPending, stStopped;
	foreach (idx, st; c.steps)
	{
		stepArr ~= toJson(st, idx, now);
		switch (st.status)
		{
		case "succeeded": stPassed++; break;
		case "failed": stFailed++; break;
		case "skipped": stSkipped++; break;
		case "running": stRunning++; break;
		case "stopped": stStopped++; break;
		default: stPending++; break;
		}
	}
	o["steps"] = JSONValue(stepArr);
	o["isBattery"] = c.steps.length > 0;
	o["continueOnError"] = c.continueOnError;
	o["currentStep"] = c.currentStep;
	JSONValue sum = JSONValue.emptyObject;
	sum["total"] = cast(long) c.steps.length;
	sum["completed"] = stPassed + stFailed + stSkipped + stStopped;
	sum["passed"] = stPassed;
	sum["failed"] = stFailed;
	sum["skipped"] = stSkipped;
	sum["running"] = stRunning;
	sum["pending"] = stPending;
	sum["stopped"] = stStopped;
	o["stepSummary"] = sum;
	o["transient"] = c.transient;
	o["archiveOnExit"] = c.archiveOnExit;
	o["archived"] = c.archived;
	o["archivedAt"] = iso(c.archivedAt);
	o["observed"] = c.observed;
	if (c.exePath.length)
		o["exePath"] = c.exePath;
	if (c.externalLogMode.length)
		o["externalLogMode"] = c.externalLogMode;
	if (c.externalLogPath.length)
		o["externalLogPath"] = c.externalLogPath;
	if (c.externalLogDetail.length)
		o["externalLogDetail"] = c.externalLogDetail;
	if (c.externalLogAttached)
		o["externalLogAttached"] = true;
	if (c.processCreateTime)
		o["processCreateTime"] = cast(long) c.processCreateTime;
	if (c.jobName.length)
		o["jobName"] = c.jobName;
	o["initiator"] = toJson(c.initiator);
	JSONValue[] subs;
	foreach (s; c.subscribers)
		subs ~= toJson(s);
	o["subscribers"] = JSONValue(subs);
	o["connectedSubscribers"] = c.connectedCount;
	o["section"] = c.section;
	o["status"] = c.status;
	o["createdAt"] = iso(c.createdAt);
	o["startedAt"] = iso(c.startedAt);
	o["endedAt"] = iso(c.endedAt);
	long ref_ = c.live ? (now ? now : nowMs()) : c.endedAt;
	o["elapsedSec"] = (c.startedAt > 0 && ref_ > c.startedAt) ? (ref_ - c.startedAt) / 1000 : 0;
	o["exitCode"] = c.exitCode;
	o["pid"] = c.pid;
	o["logPath"] = c.logPath;
	o["logOffset"] = c.logOffset;
	o["provenance"] = strMap(c.provenance);
	o["push"] = toJson(c.push);
	o["pushState"] = c.push.state;
	o["stale"] = c.stale;
	o["runHead"] = c.runHead;
	o["runDirtyHash"] = c.runDirtyHash;
	o["runCount"] = c.runCount;
	o["lastReason"] = c.lastReason;
	return o;
}

/// Inverse of `toJson(Card)` (derived fields are ignored).
Card cardFromJson(const JSONValue j)
{
	auto c = new Card;
	c.id = getLong(j, "num");
	c.idSpace = getStr(j, "idSpace", idSpaceFor(getStr(j, "kind", Kind.server)));
	c.key = getStr(j, "key");
	c.project = getStr(j, "project");
	c.variant = getStr(j, "variant");
	c.name = getStr(j, "name");
	c.kind = getStr(j, "kind", Kind.server);
	c.groupId = getStr(j, "groupId");
	if (auto w = "worktree" in j.object)
		c.worktree = worktreeFromJson(*w);
	c.icon = getStr(j, "icon");
	c.url = getStr(j, "url");
	c.port = cast(ushort) getLong(j, "port");
	c.portAuto = getBool(j, "portAuto");
	c.readinessHttp = getStr(j, "readinessHttp");
	c.command = toStrArr("command" in j.object);
	c.cwd = getStr(j, "cwd");
	c.env = toStrMap("env" in j.object);
	c.serveDir = getStr(j, "serveDir");
	c.liveReload = getBool(j, "liveReload");
	if (auto st = "steps" in j.object)
		if (st.type == JSONType.array)
			foreach (e; st.array)
				c.steps ~= stepFromJson(e);
	c.continueOnError = getBool(j, "continueOnError");
	c.currentStep = cast(int) getLong(j, "currentStep", -1);
	c.transient = getBool(j, "transient");
	c.archiveOnExit = getBool(j, "archiveOnExit");
	c.archived = getBool(j, "archived");
	c.archivedAt = parseIso(getStr(j, "archivedAt"));
	c.observed = getBool(j, "observed");
	c.exePath = getStr(j, "exePath");
	c.externalLogMode = getStr(j, "externalLogMode");
	c.externalLogPath = getStr(j, "externalLogPath");
	c.externalLogDetail = getStr(j, "externalLogDetail");
	c.externalLogAttached = getBool(j, "externalLogAttached");
	c.processCreateTime = cast(ulong) getLong(j, "processCreateTime");
	c.jobName = getStr(j, "jobName");
	if (auto i = "initiator" in j.object)
		c.initiator = initiatorFromJson(*i);
	if (auto s = "subscribers" in j.object)
		foreach (e; s.array)
			c.subscribers ~= subscriberFromJson(e);
	c.status = getStr(j, "status", "stopped");
	c.createdAt = parseIso(getStr(j, "createdAt"));
	c.startedAt = parseIso(getStr(j, "startedAt"));
	c.endedAt = parseIso(getStr(j, "endedAt"));
	c.exitCode = cast(int) getLong(j, "exitCode");
	c.pid = cast(int) getLong(j, "pid");
	c.logPath = getStr(j, "logPath");
	c.logOffset = getLong(j, "logOffset");
	c.provenance = toStrMap("provenance" in j.object);
	if (auto p = "push" in j.object)
		c.push = pushFromJson(*p);
	c.stale = getBool(j, "stale");
	c.runHead = getStr(j, "runHead");
	c.runDirtyHash = getStr(j, "runDirtyHash");
	c.runCount = getLong(j, "runCount");
	c.lastReason = getStr(j, "lastReason");
	return c;
}

unittest
{
	auto c = new Card;
	c.id = 2;
	c.idSpace = "server";
	c.project = "FTN";
	c.variant = "solid";
	c.name = "web";
	c.kind = "server";
	c.key = cardKey("FTN", "solid", "fix-nav", "web");
	c.subscribers ~= Subscriber("harness", "a", "", "disconnected", 1, 2);
	c.startedAt = nowMs();
	auto j = toJson(c);
	assert(j["id"].str == "server 2");
	assert(j["key"].str == "FTN/solid/fix-nav/web");
	assert(j["section"].str == "stopped");
	auto back = cardFromJson(j);
	assert(back.key == c.key && back.subscribers.length == 1 && back.section == "stopped");
	c.status = "running";
	assert(c.section == "active");
	assert(cardKey("p", "", "", "n") == "p/_/_/n");
	auto t = nowMs();
	assert(parseIso(iso(t)) == t);
	Initiator init1;
	init1.via = "discovery";
	init1.parentPid = 4242;
	init1.starterExePath = `C:\Tools\Code\Code.exe`;
	init1.starterName = "Visual Studio Code";
	init1.starterHarness = "cursor";
	init1.starterChatId = "chat-99";
	auto initJson = toJson(init1);
	assert(initJson["parentPid"].integer == 4242);
	assert(initJson["starterName"].str == "Visual Studio Code");
	auto initBack = initiatorFromJson(initJson);
	assert(initBack.parentPid == 4242);
	assert(initBack.starterExePath == init1.starterExePath);
	assert(initBack.starterName == init1.starterName);
	assert(initBack.starterHarness == "cursor");
	assert(initBack.starterChatId == "chat-99");
	c.externalLogMode = "file";
	c.externalLogPath = `Z:\logs\dev.log`;
	c.externalLogDetail = "Process writes stdout to Z:\\logs\\dev.log";
	c.externalLogAttached = true;
	auto extJson = toJson(c);
	assert(extJson["externalLogMode"].str == "file");
	assert(extJson["externalLogAttached"].boolean == true);
	auto extBack = cardFromJson(extJson);
	assert(extBack.externalLogMode == "file");
	assert(extBack.externalLogPath == `Z:\logs\dev.log`);
	assert(extBack.externalLogAttached == true);
}
