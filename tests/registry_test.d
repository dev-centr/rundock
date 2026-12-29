/// Registry behaviour without real processes: a fake launcher stands in for
/// CreateProcessW / spawnProcess so the Phase 0 rules can be checked quickly.
module registry_test;

import core.thread : Thread;
import core.time : msecs;
import std.file : tempDir, mkdirRecurse, rmdirRecurse, exists;
import std.json;
import std.path : buildPath;
import std.conv : to;

import rundock.engine.model;
import rundock.engine.proc;
import rundock.engine.registry;

final class FakeProc : ProcHandle
{
	int id;
	int[] childPids;
	ulong created = 123456;
	string job;
	bool running = true;
	bool suspended;
	int code;

	this(int id, string job = "")
	{
		this.id = id;
		this.job = job;
	}

	int pid()
	{
		return id;
	}

	int[] treePids()
	{
		return id > 0 ? ([id] ~ childPids) : childPids.dup;
	}

	ulong createTime()
	{
		return created;
	}

	string jobName()
	{
		return job;
	}

	bool alive()
	{
		return running;
	}

	int exitCode()
	{
		return code;
	}

	void stop()
	{
		running = false;
		code = 1;
	}

	void kill()
	{
		running = false;
		code = 9;
	}

	bool suspend()
	{
		suspended = true;
		return true;
	}

	bool resume()
	{
		suspended = false;
		return true;
	}
}

final class FakeLauncher : Launcher
{
	FakeProc[] launched;
	int next = 1000;

	ProcHandle launch(LaunchSpec spec)
	{
		auto p = new FakeProc(next++, spec.jobName);
		launched ~= p;
		return p;
	}

	ProcHandle reattach(int pid, ulong expectedCreateTime = 0, string jobName = "")
	{
		foreach (p; launched)
			if (p.id == pid && p.running && (expectedCreateTime == 0 || p.created == expectedCreateTime))
				return p;
		return null;
	}
}

private string freshDir(string name)
{
	auto d = buildPath(tempDir, "rundock-test-" ~ name);
	if (exists(d))
		rmdirRecurse(d);
	mkdirRecurse(d);
	return d;
}

private Spec serverSpec(string branch)
{
	Spec s;
	s.project = "FTN";
	s.variant = "solid";
	s.name = "web";
	s.kind = "server";
	s.command = ["pnpm", "dev", "--port", "{port}"];
	s.worktree.label = branch;
	s.worktree.branch = branch;
	s.cwd = tempDir;
	return s;
}

private Actor agent(string chat)
{
	Actor a;
	a.harness = "harness";
	a.chatId = chat;
	return a;
}

unittest
{
	// Two agents on two branches get two cards; a second agent on main reuses card 1.
	auto dir = freshDir("ensure");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");

	auto a = reg.upsert(serverSpec("main"), agent("A"));
	auto b = reg.upsert(serverSpec("fix-nav"), agent("B"));
	assert(a["action"].str == "spawned" && b["action"].str == "spawned");
	assert(a["card"]["id"].str == "server 1" && b["card"]["id"].str == "server 2");
	assert(a["card"]["key"].str == "FTN/solid/main/web");
	assert(b["card"]["key"].str == "FTN/solid/fix-nav/web");
	assert(getLong(a["card"], "port") != getLong(b["card"], "port") && getLong(a["card"], "port") > 0);
	assert(fl.launched.length == 2);

	auto again = reg.upsert(serverSpec("main"), agent("B"));
	assert(again["action"].str == "reused");
	assert(again["card"]["subscribers"].array.length == 2);
	assert(fl.launched.length == 2, "reuse must not launch");
	assert(reg.state()["cards"].array.length == 2, "no duplicates");

	// start refuses a live duplicate (SM-12).
	bool refused;
	try
		reg.upsert(serverSpec("main"), agent("C"), "start");
	catch (RpcError e)
		refused = e.code == ErrCode.conflict;
	assert(refused);
}

unittest
{
	// Disconnecting every subscriber keeps a live card in Active without stopping it;
	// stopping it moves it to Stopped.
	auto dir = freshDir("unused");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");
	reg.updateSettings(true, true, true, true);
	reg.upsert(serverSpec("main"), agent("A"));
	reg.upsert(serverSpec("main"), agent("B"));
	reg.unsubscribe("server 1", agent("A"));
	assert(reg.card("server 1")["section"].str == "active");
	auto c = reg.unsubscribe("server-1", agent("B"));
	assert(c["section"].str == "active");
	assert(getLong(c, "connectedSubscribers") == 0);
	assert(c["subscribers"].array.length == 2, "subscriber list is kept");
	assert(fl.launched[0].running, "disconnecting subscribers must not kill");
	// A returning subscriber reconnects without changing section.
	reg.heartbeat(agent("A"));
	assert(getLong(reg.card("1"), "connectedSubscribers") == 1);
	assert(reg.card("1")["section"].str == "active");
	auto stopped = reg.stop("server 1");
	assert(stopped["section"].str == "stopped");
}

unittest
{
	// Push goes to the most recently active connected subscriber first, then falls back.
	auto dir = freshDir("push");
	scope (exit)
		rmdirRecurse(dir);
	auto reg = new Registry(dir, new FakeLauncher, "rundock");
	reg.upsert(serverSpec("main"), agent("A"));
	Thread.sleep(5.msecs);
	reg.upsert(serverSpec("main"), agent("B"));
	Thread.sleep(5.msecs);
	reg.upsert(serverSpec("main"), agent("C"));
	reg.unsubscribe("server 1", agent("C")); // disconnected: never offered
	Thread.sleep(5.msecs);
	reg.heartbeat(agent("A")); // A is now the most recent

	auto p = reg.pushRequest("server 1", Actor.init);
	assert(p["state"].str == "push-waiting");
	assert(p["offeredTo"].str == "harness:A");

	bool wrong;
	try
		reg.pushClaim("server 1", agent("B"));
	catch (RpcError e)
		wrong = true;
	assert(wrong, "only the offered subscriber may claim");

	auto d = reg.pushRelease("server 1", agent("A"));
	assert(d["offeredTo"].str == "harness:B");
	auto cl = reg.pushClaim("server 1", agent("B"));
	assert(cl["state"].str == "claimed" && cl["holder"].str == "harness:B");
	auto f = reg.pushResult("server 1", agent("B"), false, "conflicts");
	assert(f["state"].str == "failed", "queue exhausted -> back to the user");

	auto p2 = reg.pushRequest("server 1", Actor.init);
	assert(p2["offeredTo"].str == "harness:B" || p2["offeredTo"].str == "harness:A");
	auto who = p2["offeredTo"].str;
	auto actor = Actor.parse(who);
	reg.pushClaim("server 1", actor);
	assert(reg.pushResult("server 1", actor, true, "")["state"].str == "pushed");

	// Offer timeout moves to the next subscriber.
	reg.timing.offerMs = 1;
	auto p3 = reg.pushRequest("server 1", Actor.init);
	auto first = p3["offeredTo"].str;
	Thread.sleep(20.msecs);
	reg.tick();
	auto after = reg.card("server 1")["push"];
	assert(after["offeredTo"].str != first);
}

unittest
{
	// Subscribers time out to disconnected; cards survive an engine restart as stopped.
	auto dir = freshDir("restart");
	scope (exit)
		rmdirRecurse(dir);
	{
		auto reg = new Registry(dir, new FakeLauncher, "rundock");
		reg.updateSettings(true, true, true, true);
		reg.timing.disconnectMs = 1;
		reg.upsert(serverSpec("main"), agent("A"));
		Thread.sleep(20.msecs);
		reg.tick();
		assert(reg.card("server 1")["subscribers"][0]["status"].str == "disconnected");
		assert(reg.card("server 1")["section"].str == "active");
	}
	auto reg2 = new Registry(dir, new FakeLauncher, "rundock");
	auto c = reg2.card("server 1");
	assert(c["status"].str == "stopped");
	assert(c["section"].str == "stopped");
	assert(c["subscribers"].array.length == 1);
	assert(reg2.eventsSince(0, 0)["events"].array.length > 3, "event log survives");
	// ensure wakes the stopped card with a new process.
	auto w = reg2.upsert(serverSpec("main"), agent("A"));
	assert(w["action"].str == "restarted");
	assert(w["card"]["status"].str == "starting");
	// new ids continue after the restart
	auto n = reg2.upsert(serverSpec("other"), agent("A"));
	assert(n["card"]["id"].str == "server 2");
}

unittest
{
	// One-shot runs record success/failure from the exit code; destroy needs confirmation.
	auto dir = freshDir("runs");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");
	reg.updateSettings(true, true, true, true);
	Spec s;
	s.project = "rundock";
	s.name = "smoke";
	s.kind = "cli-run";
	s.command = ["dub", "test"];
	s.cwd = tempDir;
	auto r = reg.upsert(s, Actor.init, "start");
	assert(r["card"]["id"].str == "run 1" && r["card"]["status"].str == "running");
	fl.launched[$ - 1].running = false;
	fl.launched[$ - 1].code = 0;
	reg.tick();
	assert(reg.card("run 1")["status"].str == "succeeded");
	reg.rerun("run 1", Actor.init);
	fl.launched[$ - 1].running = false;
	fl.launched[$ - 1].code = 3;
	reg.tick();
	auto c = reg.card("run 1");
	assert(c["status"].str == "failed" && c["exitCode"].integer == 3 && c["runCount"].integer == 2);

	bool needConfirm;
	try
		reg.destroy("run 1", false);
	catch (RpcError e)
		needConfirm = true;
	assert(needConfirm);
	reg.destroy("run 1", true);
	assert(reg.state()["cards"].array.length == 0);
}

unittest
{
	// Multi-step batteries advance step-by-step, skip on failure unless continueOnError,
	// support per-step log slices, and honor transient + archiveOnExit / archive / unarchive.
	auto dir = freshDir("battery");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");
	reg.updateSettings(true, true, true, true);

	Spec s;
	s.project = "rundock";
	s.name = "verify";
	s.kind = "cli-run";
	s.cwd = tempDir;
	s.transient = true;
	s.archiveOnExit = true;
	s.steps = [
		BatteryStep("D tests", ["dub", "test"]),
		BatteryStep("UI build", ["pnpm", "build"], "desktop"),
		BatteryStep("Rust check", ["cargo", "check"]),
	];

	auto r = reg.upsert(s, Actor.init, "start");
	assert(r["card"]["isBattery"].boolean);
	assert(r["card"]["transient"].boolean);
	assert(r["card"]["currentStep"].integer == 0);
	assert(fl.launched.length == 1);

	// Step 0 passes -> step 1 starts automatically.
	fl.launched[0].running = false;
	fl.launched[0].code = 0;
	reg.tick();
	assert(fl.launched.length == 2);
	auto mid = reg.card("run 1");
	assert(mid["currentStep"].integer == 1);
	assert(mid["steps"][0]["status"].str == "succeeded");
	assert(mid["steps"][1]["status"].str == "running");

	// Step 1 fails -> step 2 is skipped, battery finishes failed, and auto-archives because transient + archiveOnExit.
	fl.launched[1].running = false;
	fl.launched[1].code = 2;
	reg.tick();
	auto done = reg.card("run 1");
	assert(done["status"].str == "failed");
	assert(done["exitCode"].integer == 2);
	assert(done["steps"][1]["status"].str == "failed");
	assert(done["steps"][2]["status"].str == "skipped");
	assert(done["archived"].boolean);
	assert(done["section"].str == "archived");

	// Default state hides archived runs and reports archivedCount; includeArchived=true returns them.
	auto stDefault = reg.state(false);
	assert(stDefault["cards"].array.length == 0);
	assert(stDefault["archivedCount"].integer == 1);
	auto stAll = reg.state(true);
	assert(stAll["cards"].array.length == 1);

	// Step output slicing returns each step's own slice cleanly.
	auto out0 = reg.output("run 1", 100, 0);
	assert(out0["step"].integer == 0);
	auto out2 = reg.output("run 1", 100, 2);
	assert(out2["lines"].array.length == 0, "skipped step has empty output");

	// Unarchive restores it, and manual archive puts it back.
	auto un = reg.unarchive("run 1");
	assert(!un["archived"].boolean && un["section"].str == "stopped");
	auto ar = reg.archive("run 1");
	assert(ar["archived"].boolean && ar["section"].str == "archived");

	// Re-running an archived card unarchives it while running.
	auto re = reg.rerun("run 1", Actor.init);
	assert(!re["archived"].boolean && re["status"].str == "running");
}

unittest
{
	// Detached processes survive an engine restart and re-attach with the same PID.
	auto dir = freshDir("reattach");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	int origPid;
	{
		auto reg = new Registry(dir, fl, "rundock");
		auto r = reg.upsert(serverSpec("main"), agent("A"));
		origPid = cast(int) r["card"]["pid"].integer;
		assert(origPid > 0);
		reg.saveSnapshot();
	}
	auto reg2 = new Registry(dir, fl, "rundock");
	auto c = reg2.card("server 1");
	assert(c["status"].str == "starting", "re-attached card stays live");
	assert(cast(int) c["pid"].integer == origPid, "re-attached card keeps its PID");
	reg2.stop("server 1");
	assert(!fl.launched[0].running, "stopping a re-attached card terminates the original handle");
}

unittest
{
	// Profile-driven discovery queues unknown folders, persists user Include/Exclude rules,
	// adopts included processes as observed cards, and supports 1-click takeover.
	import rundock.engine.discovery : ObservedProcess;

	auto dir = freshDir("discovery");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");

	// Seed a FakeProc handle so reattach succeeds for the externally observed PID.
	auto extProc = new FakeProc(42424);
	extProc.created = 987_654_321UL;
	fl.launched ~= extProc;

	ObservedProcess op;
	op.pid = 42424;
	op.processCreateTime = 987_654_321UL;
	op.processStartEpochMs = 500_000;
	op.port = 4321;
	op.exePath = "C:/Program Files/nodejs/node.exe";
	op.exeName = "node.exe";
	op.cwd = "Z:/custom-sandbox/apps/demo-api";
	op.command = ["node", "server.js"];
	op.commandLine = "node server.js";

	// Boot-grace window suppresses unknown locations started during boot grace.
	reg.processDiscoveredProcesses([op], 480_000);
	assert(reg.discoveryState()["pending"].array.length == 0, "boot grace should suppress unknown");

	// Outside boot grace, unknown location enters pending queue with split path segments.
	reg.processDiscoveredProcesses([op], 100_000);
	auto ds = reg.discoveryState();
	assert(ds["pending"].array.length == 1);
	auto pidId = ds["pending"][0]["id"].str;
	assert(ds["pending"][0]["pathSegments"].array.length == 4);

	// A Program Files binary whose working directory is the drive root is a no-fly
	// zone, not a prompt. %ProgramFiles% is expanded only on Windows.
	version (Windows)
	{
		ObservedProcess systemOp;
		systemOp.pid = 42425;
		systemOp.processCreateTime = 987_654_322UL;
		systemOp.processStartEpochMs = 500_000;
		systemOp.port = 42050;
		systemOp.exePath = `C:\Program Files\Vendor\app.exe`;
		systemOp.exeName = "app.exe";
		systemOp.cwd = `C:\`;
		systemOp.command = ["app.exe"];
		reg.processDiscoveredProcesses([op, systemOp], 100_000);
		assert(reg.discoveryState()["pending"].array.length == 1, "Program Files + drive-root cwd stays out of the prompt");
	}

	// A vendor tree that is not a no-fly zone still prompts, and the buttons
	// follow the program directory rather than only `C:`.
	ObservedProcess vendorOp;
	vendorOp.pid = 42426;
	vendorOp.processCreateTime = 987_654_323UL;
	vendorOp.processStartEpochMs = 500_000;
	vendorOp.port = 42051;
	vendorOp.exePath = `C:\Tools\Foo\1.2\server.exe`;
	vendorOp.exeName = "server.exe";
	vendorOp.cwd = `C:\`;
	vendorOp.command = ["server.exe"];
	reg.processDiscoveredProcesses([op, vendorOp], 100_000);
	auto pending = reg.discoveryState()["pending"].array;
	assert(pending.length == 2);
	bool sawVendor;
	foreach (row; pending)
	{
		if (row["exeName"].str != "server.exe")
			continue;
		sawVendor = true;
		assert(row["pathSegments"].array.length == 4);
		assert(row["pathSegments"][1].str == "Tools");
	}
	assert(sawVendor);
	reg.processDiscoveredProcesses([op], 100_000);
	assert(reg.discoveryState()["pending"].array.length == 1);

	// User chooses Include on prefix Z:/custom-sandbox/apps -> adopts observed card & persists rule.
	auto afterInc = reg.decideDiscovery(pidId, "include", "Z:/custom-sandbox/apps");
	assert(afterInc["pending"].array.length == 0);
	assert(afterInc["userRules"].array.length == 1);
	assert(afterInc["userRules"][0]["action"].str == "include");

	auto st = reg.state();
	assert(st["cards"].array.length == 1);
	auto card = st["cards"][0];
	assert(card["observed"].boolean);
	assert(cast(int) card["pid"].integer == 42424);
	assert(cast(int) card["port"].uinteger == 4321);

	// Takeover stops the external handle and launches a managed non-observed process.
	auto taken = reg.takeover(card["id"].str, Actor.init);
	assert(!taken["observed"].boolean);
	assert(!extProc.running, "external process stopped during takeover");
	assert(cast(int) taken["pid"].integer != 42424);

	// Exclude rule persists and removes cleanly.
	auto afterEx = reg.decideDiscovery("", "exclude", "Z:/custom-sandbox/ignore-me");
	assert(afterEx["userRules"].array.length == 2);
	auto afterRm = reg.removeDiscoveryRule("Z:/custom-sandbox/ignore-me");
	assert(afterRm["userRules"].array.length == 1);
}

unittest
{
	// 1) Descendant PIDs inside a live managed card's process tree (e.g. pnpm -> node on a secondary
	//    port like Vite HMR) must never trigger a discovery prompt or create a duplicate card.
	// 2) Registered non-observed sessions dynamically auto-whitelist their cwd only while live
	//    (starting/running/frozen) and non-archived, and expire as soon as they stop, archive, or are destroyed.
	import rundock.engine.discovery : ObservedProcess;

	auto dir = freshDir("discovery-session-whitelist");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");
	reg.updateSettings(true, true, false, false);

	auto s = serverSpec("main");
	s.cwd = "Z:/unlisted-workspace/jobtangent";
	s.portSpec = "3000";
	auto started = reg.upsert(s, agent("A"));
	auto rootCardId = started["card"]["id"].str;
	// Simulate child node.exe (PID 22222) spawned inside pnpm's Job Object listening on secondary port 56214.
	fl.launched[0].childPids ~= 22222;

	ObservedProcess childOp;
	childOp.pid = 22222;
	childOp.processCreateTime = 111_222_333UL;
	childOp.processStartEpochMs = 500_000;
	childOp.port = 56214;
	childOp.exePath = "C:/Program Files/nodejs/node.exe";
	childOp.exeName = "node.exe";
	childOp.cwd = "Z:/unlisted-workspace/jobtangent";
	childOp.command = ["node", "vite.js", "dev", "--port", "3000"];
	childOp.commandLine = "node vite.js dev --port 3000";

	reg.processDiscoveredProcesses([childOp], 100_000);
	assert(reg.discoveryState()["pending"].array.length == 0, "descendant PID must not prompt");
	assert(reg.state()["cards"].array.length == 1, "descendant PID must not create duplicate card");

	// Dynamic session rule shows up in effective discovery rules without polluting userRules.
	bool foundSessionRule;
	foreach (r; reg.discoveryState()["rules"].array)
		if (r["source"].str == "session" && r["action"].str == "include")
			foundSessionRule = true;
	assert(foundSessionRule, "live managed session path should appear in dynamic session rules");
	assert(reg.discoveryState()["userRules"].array.length == 0, "session rule must not pollute userRules");

	// While the managed session is live, an unrelated external listener in the same unlisted cwd
	// (distinct server family so it is not collapsed into the live pnpm card) is auto-whitelisted
	// and adopted without prompting.
	auto extProc = new FakeProc(33333);
	extProc.created = 444_555_666UL;
	fl.launched ~= extProc;

	ObservedProcess extOp;
	extOp.pid = 33333;
	extOp.processCreateTime = 444_555_666UL;
	extOp.processStartEpochMs = 600_000;
	extOp.port = 4173;
	extOp.exePath = "C:/Program Files/Python/python.exe";
	extOp.exeName = "python.exe";
	extOp.cwd = "Z:/unlisted-workspace/jobtangent";
	extOp.command = ["python", "-m", "http.server", "4173"];
	extOp.commandLine = "python -m http.server 4173";

	reg.processDiscoveredProcesses([extOp], 100_000);
	assert(reg.discoveryState()["pending"].array.length == 0, "live session cwd is auto-whitelisted");
	assert(reg.state()["cards"].array.length == 2, "auto-whitelisted external process adopted immediately");

	// Clean up observed card and stop the managed session (stays in registry as stopped)
	// -> dynamic auto-whitelist expires immediately.
	auto obsId = reg.state()["cards"][1]["id"].str;
	reg.destroy(obsId, true);
	reg.stop(rootCardId);

	bool foundSessionRuleAfterStop;
	foreach (r; reg.discoveryState()["rules"].array)
		if (r["source"].str == "session")
			foundSessionRuleAfterStop = true;
	assert(!foundSessionRuleAfterStop, "stopped session cwd must not remain in dynamic session rules");

	ObservedProcess afterStop = extOp;
	afterStop.pid = 33334;
	afterStop.port = 4174;
	reg.processDiscoveredProcesses([afterStop], 100_000);
	assert(reg.discoveryState()["pending"].array.length == 1, "stopped session cwd is no longer auto-whitelisted");
	assert(reg.state()["cards"].array.length == 1, "external process after stop must not be adopted");
}

unittest
{
	// Dynamic session auto-whitelist must never override a user or bundled exclude rule
	// on an ancestor folder, whether the managed card is live or stopped.
	import rundock.engine.discovery : ObservedProcess;

	auto dir = freshDir("discovery-session-respects-excludes");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");
	reg.updateSettings(true, true, false, false);

	reg.decideDiscovery("", "exclude", `C:\Users\rjamd\AppData`);

	auto s = serverSpec("gent-mail");
	s.cwd = `C:\Users\rjamd\AppData\Local\Programs\DevCentr\GentMail`;
	s.portSpec = "47821";
	auto started = reg.upsert(s, agent("A"));
	auto rootCardId = started["card"]["id"].str;

	foreach (r; reg.discoveryState()["rules"].array)
		assert(r["source"].str != "session", "excluded ancestor must suppress session auto-whitelist");

	ObservedProcess extOp;
	extOp.pid = 54321;
	extOp.processCreateTime = 777_888_999UL;
	extOp.processStartEpochMs = 600_000;
	extOp.port = 47822;
	extOp.exePath = `C:\Users\rjamd\AppData\Local\Programs\DevCentr\GentMail\gent-mail.exe`;
	extOp.exeName = "gent-mail.exe";
	extOp.cwd = `C:\Users\rjamd\AppData\Local\Programs\DevCentr\GentMail`;
	extOp.command = [extOp.exePath];
	extOp.commandLine = extOp.exePath;

	reg.processDiscoveredProcesses([extOp], 100_000);
	assert(reg.discoveryState()["pending"].array.length == 0, "excluded process must not prompt while managed card is live");
	assert(reg.state()["cards"].array.length == 1, "excluded process must not be adopted while managed card is live");

	reg.stop(rootCardId);
	reg.processDiscoveredProcesses([extOp], 100_000);
	assert(reg.discoveryState()["pending"].array.length == 0, "excluded process must not prompt after managed card stops");
	assert(reg.state()["cards"].array.length == 1, "excluded process must not be adopted after managed card stops");
}

unittest
{
	// initialScanDone starts false and flips to true once the first discovery poll completes (even if empty).
	import rundock.engine.discovery : ObservedProcess;

	auto dir = freshDir("discovery-boot-scan");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");
	assert(!reg.discoveryState()["initialScanDone"].boolean, "initialScanDone should be false before boot scan");
	reg.processDiscoveredProcesses(cast(const(ObservedProcess)[]) null, 100_000);
	auto ds = reg.discoveryState();
	assert(ds["initialScanDone"].boolean, "initialScanDone should flip true after boot scan");
	assert(ds["lastScannedAt"].str.length > 0, "lastScannedAt should be recorded");
}

unittest
{
	// Pending discovery stays pinned in place across repeated polls and PID rotations
	// under the same cwd|exeName, and is only pruned when the runtime actually disappears.
	import rundock.engine.discovery : ObservedProcess;

	auto dir = freshDir("discovery-stability");
	scope (exit)
		rmdirRecurse(dir);
	auto reg = new Registry(dir, new FakeLauncher, "rundock");

	ObservedProcess a;
	a.pid = 50001;
	a.processStartEpochMs = 500_000;
	a.port = 5173;
	a.exePath = "C:/Program Files/nodejs/node.exe";
	a.exeName = "node.exe";
	a.cwd = "Z:/sandbox/proj-a";
	a.command = ["node", "dev.js"];

	ObservedProcess b;
	b.pid = 50002;
	b.processStartEpochMs = 500_100;
	b.port = 5174;
	b.exePath = "C:/Program Files/nodejs/node.exe";
	b.exeName = "node.exe";
	b.cwd = "Z:/sandbox/proj-b";
	b.command = ["node", "api.js"];

	reg.processDiscoveredProcesses([a, b], 100_000);
	auto seqAfterFirst = reg.currentSeq();
	assert(reg.discoveryState()["pending"].array.length == 2);
	auto firstId = reg.discoveryState()["pending"][0]["id"].str;

	// Re-polling with identical processes must not emit discovery.updated or reorder.
	reg.processDiscoveredProcesses([a, b], 100_000);
	assert(reg.currentSeq() == seqAfterFirst, "no spurious discovery.updated on unchanged poll");
	assert(reg.discoveryState()["pending"][0]["id"].str == firstId);

	// Worker PID rotation for `a` updates PID/port in place without reordering or pruning.
	a.pid = 50099;
	a.port = 5180;
	reg.processDiscoveredProcesses([a, b], 100_000);
	assert(reg.currentSeq() == seqAfterFirst, "in-place PID rotation must not churn pending queue");
	auto dsRot = reg.discoveryState();
	assert(dsRot["pending"].array.length == 2);
	assert(dsRot["pending"][0]["id"].str == firstId);
	assert(cast(int) dsRot["pending"][0]["pid"].integer == 50099);

	// Only when runtime `a` actually disappears is it pruned from pending.
	reg.processDiscoveredProcesses([b], 100_000);
	auto dsGone = reg.discoveryState();
	assert(dsGone["pending"].array.length == 1);
	assert(dsGone["pending"][0]["id"].str != firstId);
	assert(reg.currentSeq() > seqAfterFirst);
}

unittest
{
	// The prompt is for one process. A different program that reused its PID must not
	// keep the old dialog. A new process in the same folder still does (worker restart).
	import rundock.engine.discovery : ObservedProcess;

	auto dir = freshDir("discovery-pid-reuse");
	scope (exit)
		rmdirRecurse(dir);
	auto reg = new Registry(dir, new FakeLauncher, "rundock");

	ObservedProcess a;
	a.pid = 61001;
	a.processCreateTime = 100;
	a.processStartEpochMs = 500_000;
	a.port = 5173;
	a.exePath = "C:/Tools/acme/acme.exe";
	a.exeName = "acme.exe";
	a.cwd = "Z:/sandbox/acme";
	a.command = ["acme"];

	reg.processDiscoveredProcesses([a], 100_000);
	assert(reg.discoveryState()["pending"].array.length == 1);
	auto oldId = reg.discoveryState()["pending"][0]["id"].str;

	ObservedProcess restarted = a;
	restarted.pid = 61002;
	restarted.processCreateTime = 200;
	restarted.port = 5174;
	reg.processDiscoveredProcesses([restarted], 100_000);
	auto kept = reg.discoveryState()["pending"].array;
	assert(kept.length == 1, "same folder and executable keeps the prompt across a restart");
	assert(kept[0]["id"].str == oldId);
	assert(cast(int) kept[0]["pid"].integer == 61002);

	ObservedProcess other;
	other.pid = 61002;
	other.processCreateTime = 300;
	other.processStartEpochMs = 800_000;
	other.port = 6000;
	other.exePath = "C:/Tools/other/other.exe";
	other.exeName = "other.exe";
	other.cwd = "Z:/sandbox/other";
	other.command = ["other"];
	reg.processDiscoveredProcesses([other], 100_000);
	auto swapped = reg.discoveryState()["pending"].array;
	assert(swapped.length == 1, "a reused PID must drop the prompt for the process that exited");
	assert(swapped[0]["id"].str != oldId);
	assert(swapped[0]["exeName"].str == "other.exe");
}

unittest
{
	// Observed external services read `.devcentr.sdl` from their process root (project, variant,
	// groupId, and icon) on adoption, and backfill missing icons on engine restart.
	import std.file : write;
	import rundock.engine.discovery : ObservedProcess;

	auto stateDir = freshDir("discovery-manifest");
	auto projDir = freshDir("discovery-manifest-proj");
	scope (exit)
	{
		if (exists(stateDir))
			rmdirRecurse(stateDir);
		if (exists(projDir))
			rmdirRecurse(projDir);
	}

	write(buildPath(projDir, ".devcentr.sdl"), `
rundock {
  project "JobTangent"
  variant "solidstart"
  group-id "jobtangent"
  card "web" kind="server" port="3000" icon="public/favicon.svg" {
    command "pnpm" "dev" "--port" "{port}"
  }
}
`);

	auto fl = new FakeLauncher;
	auto reg = new Registry(stateDir, fl, "rundock");
	reg.decideDiscovery("", "include", projDir);

	auto extProc = new FakeProc(61234);
	extProc.created = 555_666_777UL;
	fl.launched ~= extProc;

	ObservedProcess op;
	op.pid = 61234;
	op.processCreateTime = 555_666_777UL;
	op.processStartEpochMs = 500_000;
	op.port = 3000;
	op.exePath = "C:/Program Files/nodejs/node.exe";
	op.exeName = "node.exe";
	op.cwd = projDir;
	op.command = ["node", buildPath(projDir, "node_modules", ".bin") ~ `\\..\vite\bin\vite.js`, "dev", "--port", "3000"];

	reg.processDiscoveredProcesses([op], 100_000);
	auto st = reg.state();
	assert(st["cards"].array.length == 1);
	auto c = st["cards"][0];
	assert(c["observed"].boolean);
	assert(c["project"].str == "JobTangent");
	assert(c["variant"].str == "solidstart");
	assert(c["groupId"].str == "jobtangent");
	assert(c["icon"].str == "public/favicon.svg");
	assert(c["provenance"]["icon"].str == "devcentr.sdl");
	assert(c["name"].str == "vite", "discovered servers are named for the tool, not node-<port>");

	// A second Vite listener in the same folder is the same dev server.
	ObservedProcess extra = op;
	extra.pid = 61235;
	extra.port = 52742;
	extra.processCreateTime = 555_666_778UL;
	reg.processDiscoveredProcesses([op, extra], 100_000);
	assert(reg.state()["cards"].array.length == 1, "same worktree and framework must not create a second card");
	assert(reg.state()["cards"][0]["port"].uinteger == 3000);
}

unittest
{
	// ensure reuses a live server already running in the same worktree, even when
	// the requested card name differs. A different framework still gets its own card.
	auto dir = freshDir("ensure-worktree");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");

	auto web = serverSpec("main");
	web.worktree.path = `Z:\trees\jobtangent`;
	web.cwd = web.worktree.path;
	auto first = reg.upsert(web, agent("A"));
	assert(first["action"].str == "spawned");

	auto again = serverSpec("main");
	again.name = "api";
	again.command = ["vite", "dev"];
	again.worktree.path = web.worktree.path;
	again.cwd = web.cwd;
	auto reused = reg.upsert(again, agent("B"));
	assert(reused["action"].str == "reused");
	assert(reused["card"]["id"].str == first["card"]["id"].str);
	assert(fl.launched.length == 1, "same worktree must not spawn a second server");

	auto files = serverSpec("main");
	files.variant = "docs";
	files.name = "files";
	files.command = ["python", "-m", "http.server", "8765"];
	files.worktree.path = web.worktree.path;
	files.cwd = web.cwd;
	auto other = reg.upsert(files, agent("C"));
	assert(other["action"].str == "spawned");
	assert(fl.launched.length == 2, "a different framework in the same worktree is its own card");
}

unittest
{
	// A detected server with no .devcentr.sdl card is removed once it stops.
	// Writing a matching card before that check keeps it.
	import std.file : write;
	import rundock.engine.discovery : ObservedProcess;

	auto stateDir = freshDir("discovery-transient");
	auto bare = freshDir("discovery-transient-bare");
	auto defined = freshDir("discovery-transient-defined");
	scope (exit)
	{
		if (exists(stateDir))
			rmdirRecurse(stateDir);
		if (exists(bare))
			rmdirRecurse(bare);
		if (exists(defined))
			rmdirRecurse(defined);
	}

	auto fl = new FakeLauncher;
	auto reg = new Registry(stateDir, fl, "rundock");
	reg.updateSettings(true, true, false, false);
	reg.decideDiscovery("", "include", bare);
	reg.decideDiscovery("", "include", defined);

	ObservedProcess stray;
	stray.pid = 71001;
	stray.processCreateTime = 10;
	stray.processStartEpochMs = 500_000;
	stray.port = 47651;
	stray.exePath = "C:/python/python.exe";
	stray.exeName = "python.exe";
	stray.cwd = bare;
	stray.command = ["python", "-m", "http.server", "47651"];
	reg.processDiscoveredProcesses([stray], 100_000);
	assert(reg.state()["cards"].array.length == 1);
	assert(reg.state()["cards"][0]["transient"].boolean);
	reg.processDiscoveredProcesses([], 100_000);
	assert(reg.state()["cards"].array.length == 0, "undefined detected server is not kept after it stops");

	// The profile can show up while the process is still running. Re-read before dropping.
	stray.pid = 71003;
	stray.processCreateTime = 12;
	reg.processDiscoveredProcesses([stray], 100_000);
	assert(reg.state()["cards"].array.length == 1);
	write(buildPath(bare, ".devcentr.sdl"), `
rundock {
  project "Bare"
  card "files" kind="server" port="47651" {
    command "python" "-m" "http.server" "47651"
  }
}
`);
	reg.processDiscoveredProcesses([], 100_000);
	assert(reg.state()["cards"].array.length == 1, "a profile saved before stop keeps the card");
	assert(!reg.state()["cards"][0]["transient"].boolean);
	reg.destroy(reg.state()["cards"][0]["id"].str, true);

	write(buildPath(defined, ".devcentr.sdl"), `
rundock {
  project "Defined"
  card "files" kind="server" port="47652" {
    command "python" "-m" "http.server" "47652"
  }
}
`);
	ObservedProcess kept;
	kept.pid = 71002;
	kept.processCreateTime = 11;
	kept.processStartEpochMs = 500_000;
	kept.port = 47652;
	kept.exePath = stray.exePath;
	kept.exeName = stray.exeName;
	kept.cwd = defined;
	kept.command = stray.command.dup;
	reg.processDiscoveredProcesses([kept], 100_000);
	assert(reg.state()["cards"].array.length == 1);
	assert(!reg.state()["cards"][0]["transient"].boolean, "a profiled server is not transient");
	reg.processDiscoveredProcesses([], 100_000);
	assert(reg.state()["cards"].array.length == 1, "a profiled server stays after it stops");
	assert(reg.state()["cards"][0]["status"].str == "exited");
}

unittest
{
	// restart: stops the whole tree of a live card and starts the same command again; the
	// card keeps its id, subscribers, and port. A stopped card just starts. Names resolve.
	auto dir = freshDir("restart");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");
	reg.updateSettings(true, true, false, false);
	auto first = reg.upsert(serverSpec("main"), agent("A"));
	reg.upsert(serverSpec("main"), agent("B"));
	auto oldPid = cast(int) getLong(first["card"], "pid");
	auto port = getLong(first["card"], "port");

	auto r = reg.restart("server 1", agent("A"));
	auto c = r["card"];
	assert(r["action"].str == "restarted" && r["wasRunning"].boolean);
	assert(getLong(r, "previousPid") == oldPid);
	assert(!fl.launched[0].running, "the old process tree is stopped");
	assert(fl.launched.length == 2 && cast(int) getLong(c, "pid") == fl.launched[1].id && getLong(c, "pid") != oldPid);
	assert(c["id"].str == "server 1" && c["key"].str == "FTN/solid/main/web", "same card identity");
	assert(c["subscribers"].array.length == 2, "subscribers are kept");
	assert(getLong(c, "port") == port && c["url"].str == first["card"]["url"].str, "the URL stays the same");
	assert(c["status"].str == "starting" || c["status"].str == "running");
	assert(reg.state()["cards"].array.length == 1, "no duplicate card");

	// By name (unique) and by bare number.
	assert(reg.restart("web", Actor.init)["card"]["id"].str == "server 1");
	assert(reg.restart("1", Actor.init)["card"]["id"].str == "server 1");
	assert(fl.launched.length == 4);

	// A stopped card starts again and reports that it was not running.
	reg.stop("server 1");
	auto again = reg.restart("server 1", Actor.init);
	assert(!again["wasRunning"].boolean && getLong(again["card"], "pid") > 0);

	// An unknown card is a not-found error; an ambiguous name asks for an id.
	bool notFound;
	try
		reg.restart("nope", Actor.init);
	catch (RpcError e)
		notFound = e.code == ErrCode.notFound;
	assert(notFound);
	reg.upsert(serverSpec("fix-nav"), agent("C"));
	bool ambiguous;
	try
		reg.restart("web", Actor.init);
	catch (RpcError e)
		ambiguous = e.code == ErrCode.invalidParams && e.msg.length > 0;
	assert(ambiguous);
}

unittest
{
	// discovery listen settings: default servers=true/binaries=false, persist across restarts,
	// drop pending server prompts when servers are disabled, adopt included binaries (gui vs cli-run),
	// never queue pending prompts for unknown binaries, and drop unprofiled observed binaries on exit.
	import rundock.engine.discovery : ObservedProcess;

	auto stateDir = freshDir("discovery-listen-settings");
	auto incDir = freshDir("discovery-listen-inc");
	scope (exit)
	{
		if (exists(stateDir))
			rmdirRecurse(stateDir);
		if (exists(incDir))
			rmdirRecurse(incDir);
	}

	auto fl = new FakeLauncher;
	auto reg = new Registry(stateDir, fl, "rundock");
	auto initDisc = reg.discoveryState();
	assert(initDisc["listenServers"].boolean == true);
	assert(initDisc["listenBinaries"].boolean == false);

	// Queue an unknown server prompt, then disable server listening -> prompt clears & new servers ignored.
	ObservedProcess unknownSrv;
	unknownSrv.pid = 81001;
	unknownSrv.processCreateTime = 1;
	unknownSrv.processStartEpochMs = 500_000;
	unknownSrv.port = 5199;
	unknownSrv.exePath = "C:/Tools/mystery/srv.exe";
	unknownSrv.exeName = "srv.exe";
	unknownSrv.cwd = "Z:/unknown-listen-srv";
	unknownSrv.command = ["srv.exe"];
	reg.processDiscoveredProcesses([unknownSrv], 100_000);
	assert(reg.discoveryState()["pending"].array.length == 1);

	auto updated = reg.setDiscoverySettings(true, false, true, true);
	assert(updated["listenServers"].boolean == false);
	assert(updated["listenBinaries"].boolean == true);
	assert(updated["pending"].array.length == 0);
	assert(reg.consumeDiscoveryPollRequested() == true);
	assert(reg.consumeDiscoveryPollRequested() == false);

	// Re-open registry from disk and confirm persisted flags survive restart.
	auto reg2 = new Registry(stateDir, fl, "rundock");
	auto disc2 = reg2.discoveryState();
	assert(disc2["listenServers"].boolean == false);
	assert(disc2["listenBinaries"].boolean == true);

	reg2.decideDiscovery("", "include", incDir);

	// Server ignored while listenServers=false.
	reg2.processDiscoveredProcesses([unknownSrv], 100_000);
	assert(reg2.discoveryState()["pending"].array.length == 0);
	assert(reg2.state()["cards"].array.length == 0);

	// Binary runs: unknown binary ignored (no pending prompt), excluded compiler ignored,
	// included windowed binary -> Kind.gui, included headless binary -> Kind.cliRun.
	ObservedProcess unknownBin;
	unknownBin.pid = 82001;
	unknownBin.isBinary = true;
	unknownBin.hasWindow = true;
	unknownBin.exePath = "Z:/unknown-listen-bin/app.exe";
	unknownBin.exeName = "app.exe";
	unknownBin.cwd = "Z:/unknown-listen-bin";
	unknownBin.command = [unknownBin.exePath];

	ObservedProcess excludedBin;
	excludedBin.pid = 82002;
	excludedBin.isBinary = true;
	excludedBin.exePath = buildPath(incDir, "cargo.exe");
	excludedBin.exeName = "cargo.exe";
	excludedBin.cwd = incDir;
	excludedBin.command = [excludedBin.exePath];

	ObservedProcess guiBin;
	guiBin.pid = 82003;
	guiBin.isBinary = true;
	guiBin.hasWindow = true;
	guiBin.exePath = buildPath(incDir, "my-gui.exe");
	guiBin.exeName = "my-gui.exe";
	guiBin.cwd = incDir;
	guiBin.command = [guiBin.exePath];

	ObservedProcess cliBin;
	cliBin.pid = 82004;
	cliBin.isBinary = true;
	cliBin.hasWindow = false;
	cliBin.exePath = buildPath(incDir, "my-worker.exe");
	cliBin.exeName = "my-worker.exe";
	cliBin.cwd = incDir;
	cliBin.command = [cliBin.exePath];

	reg2.processDiscoveredProcesses([unknownBin, excludedBin, guiBin, cliBin], 100_000);
	assert(reg2.discoveryState()["pending"].array.length == 0);
	auto cards = reg2.state()["cards"].array;
	assert(cards.length == 2, "only included non-excluded binaries should be adopted");
	bool sawGui, sawCli;
	foreach (c; cards)
	{
		assert(c["observed"].boolean);
		assert(getLong(c, "port") == 0);
		if (c["name"].str == "my-gui")
		{
			sawGui = true;
			assert(c["kind"].str == "gui");
		}
		else if (c["name"].str == "my-worker")
		{
			sawCli = true;
			assert(c["kind"].str == "cli-run");
		}
	}
	assert(sawGui && sawCli);

	// Disappearing unprofiled observed binaries are dropped on next scan.
	reg2.processDiscoveredProcesses([], 100_000);
	assert(reg2.state()["cards"].array.length == 0);
}

unittest
{
	// Default transient retention: stopped, exited, finished, and archive-on-exit cards
	// clear automatically (while recentEvicted preserves short-lived card.get / card.output reads).
	// archive() is refused while archive history is disabled; restart on a live server stays atomic.
	auto dir = freshDir("retention-transient-default");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	auto reg = new Registry(dir, fl, "rundock");

	auto s0 = reg.settings();
	assert(!s0["retainStopped"].boolean);
	assert(!s0["retainArchived"].boolean);
	assert(s0["mode"].str == "transient");
	assert(reg.state()["retention"]["mode"].str == "transient");

	// Stop removes card from state(), keeps recentEvicted readable for --wait/output.
	auto srv = reg.upsert(serverSpec("main"), agent("A"));
	auto srvId = srv["card"]["id"].str;
	reg.stop(srvId);
	assert(reg.state(true)["cards"].array.length == 0, "stopped server evicted in transient mode");
	assert(reg.card(srvId)["status"].str == "stopped", "recentEvicted still answers card.get");
	assert(reg.output(srvId, 50)["id"].str == srvId, "recentEvicted still answers card.output");

	// Restart on a live server works atomically in transient mode without losing the card.
	auto srv2 = reg.upsert(serverSpec("main"), agent("A"));
	auto srv2Id = srv2["card"]["id"].str;
	auto restarted = reg.restart(srv2Id, agent("A"));
	assert(restarted["action"].str == "restarted");
	assert(restarted["card"]["id"].str == srv2Id);
	assert(reg.state()["cards"].array.length == 1);

	// archive() refuses while retainArchived is false.
	bool archiveRefused;
	try
		reg.archive(srv2Id);
	catch (RpcError e)
		archiveRefused = e.code == ErrCode.conflict;
	assert(archiveRefused, "archive must be refused when archive history is off");

	// Natural server exit removes the card in transient mode.
	fl.launched[$ - 1].running = false;
	fl.launched[$ - 1].code = 0;
	reg.tick();
	assert(reg.state(true)["cards"].array.length == 0, "exited server evicted in transient mode");

	// Transient cli-run with archiveOnExit clears instead of archiving when retainArchived is false.
	Spec rs;
	rs.project = "rundock";
	rs.name = "quick";
	rs.kind = "cli-run";
	rs.cwd = tempDir;
	rs.command = ["dub", "test"];
	rs.transient = true;
	rs.archiveOnExit = true;
	auto runRes = reg.upsert(rs, Actor.init, "start");
	auto runId = runRes["card"]["id"].str;
	fl.launched[$ - 1].running = false;
	fl.launched[$ - 1].code = 0;
	reg.tick();
	auto stAfter = reg.state(true);
	assert(stAfter["cards"].array.length == 0 && getLong(stAfter, "archivedCount") == 0,
		"transient archiveOnExit run evicted when archive history is off");
	assert(reg.card(runId)["status"].str == "succeeded", "recentEvicted preserves finished cli-run status");

	// Multi-step battery also evicts cleanly when finished in transient mode.
	Spec bs;
	bs.project = "rundock";
	bs.name = "bat";
	bs.kind = "cli-run";
	bs.cwd = tempDir;
	bs.transient = true;
	bs.archiveOnExit = true;
	bs.steps = [BatteryStep("only", ["echo", "ok"])];
	auto batRes = reg.upsert(bs, Actor.init, "start");
	auto batId = batRes["card"]["id"].str;
	fl.launched[$ - 1].running = false;
	fl.launched[$ - 1].code = 0;
	reg.tick();
	assert(reg.state(true)["cards"].array.length == 0, "battery evicted in transient mode");
	assert(reg.card(batId)["status"].str == "succeeded", "recentEvicted preserves battery status");

	// Explicit destroy removes card immediately and is NOT resolvable via recentEvicted.
	auto srv3 = reg.upsert(serverSpec("del"), agent("A"));
	auto srv3Id = srv3["card"]["id"].str;
	reg.destroy(srv3Id, true);
	bool goneAfterDestroy;
	try
		reg.card(srv3Id);
	catch (RpcError e)
		goneAfterDestroy = e.code == ErrCode.notFound;
	assert(goneAfterDestroy, "explicit destroy must not be readable from recentEvicted");
}

unittest
{
	// Retention settings persist to settings.sdl, prune existing cards when turned off,
	// and drop stopped/archived cards on restart when disabled.
	auto dir = freshDir("retention-persist-prune");
	scope (exit)
		rmdirRecurse(dir);
	auto fl = new FakeLauncher;
	{
		auto reg = new Registry(dir, fl, "rundock");
		auto up = reg.updateSettings(true, true, true, true);
		assert(up["retainStopped"].boolean && up["retainArchived"].boolean && up["mode"].str == "full");

		auto live = reg.upsert(serverSpec("live"), agent("A"));
		auto stopped = reg.upsert(serverSpec("stopped"), agent("A"));
		auto arch = reg.upsert(serverSpec("arch"), agent("A"));
		reg.stop(stopped["card"]["id"].str);
		reg.stop(arch["card"]["id"].str);
		reg.archive(arch["card"]["id"].str);
		assert(reg.state(true)["cards"].array.length == 3);

		// Disabling retainStopped prunes stopped only, keeping live + archived.
		auto p1 = reg.updateSettings(true, false, false, false);
		assert(getLong(p1, "prunedStopped") == 1 && getLong(p1, "prunedArchived") == 0);
		assert(p1["mode"].str == "archived");
		assert(reg.state(true)["cards"].array.length == 2);

		// Disabling retainArchived prunes archived only, keeping live.
		auto p2 = reg.updateSettings(false, false, true, false);
		assert(getLong(p2, "prunedStopped") == 0 && getLong(p2, "prunedArchived") == 1);
		assert(p2["mode"].str == "transient");
		assert(reg.state(true)["cards"].array.length == 1);
		assert(reg.state(true)["cards"][0]["id"].str == live["card"]["id"].str);

		// Re-enable for restart persistence check, add stopped & archived cards, then disable on disk.
		reg.updateSettings(true, true, true, true);
		auto st2 = reg.upsert(serverSpec("st2"), agent("A"));
		auto ar2 = reg.upsert(serverSpec("ar2"), agent("A"));
		reg.stop(st2["card"]["id"].str);
		reg.stop(ar2["card"]["id"].str);
		reg.archive(ar2["card"]["id"].str);
		reg.saveSnapshot();
	}

	// Reloading with persisted full settings keeps live (re-attached), stopped, and archived.
	auto regFull = new Registry(dir, fl, "rundock");
	assert(regFull.settings()["mode"].str == "full");
	assert(regFull.state(true)["cards"].array.length == 3);

	// Writing transient settings before restart drops stopped + archived while keeping live.
	import rundock.engine.settings : RetentionSettings, saveRetentionSettings;
	saveRetentionSettings(dir, RetentionSettings(false, false));
	auto regTransient = new Registry(dir, fl, "rundock");
	assert(regTransient.settings()["mode"].str == "transient");
	assert(regTransient.state(true)["cards"].array.length == 1);
	assert(regTransient.state(true)["cards"][0]["status"].str == "starting");
}

unittest
{
	// Even a profiled observed server (defined in .devcentr.sdl) is dropped on exit when retainStopped=false.
	import std.file : write;
	import rundock.engine.discovery : ObservedProcess;

	auto stateDir = freshDir("retention-observed-transient");
	auto defined = freshDir("retention-observed-defined");
	scope (exit)
	{
		if (exists(stateDir))
			rmdirRecurse(stateDir);
		if (exists(defined))
			rmdirRecurse(defined);
	}
	write(buildPath(defined, ".devcentr.sdl"), `
rundock {
  project "Defined"
  card "files" kind="server" port="47699" {
    command "python" "-m" "http.server" "47699"
  }
}
`);
	auto fl = new FakeLauncher;
	auto reg = new Registry(stateDir, fl, "rundock");
	assert(!reg.settings()["retainStopped"].boolean);
	reg.decideDiscovery("", "include", defined);

	ObservedProcess op;
	op.pid = 79999;
	op.processCreateTime = 99;
	op.processStartEpochMs = 500_000;
	op.port = 47699;
	op.exePath = "C:/python/python.exe";
	op.exeName = "python.exe";
	op.cwd = defined;
	op.command = ["python", "-m", "http.server", "47699"];
	reg.processDiscoveredProcesses([op], 100_000);
	assert(reg.state()["cards"].array.length == 1);
	assert(!reg.state()["cards"][0]["transient"].boolean);

	reg.processDiscoveredProcesses([], 100_000);
	assert(reg.state(true)["cards"].array.length == 0,
		"transient retention drops even profiled observed servers on exit");
}
