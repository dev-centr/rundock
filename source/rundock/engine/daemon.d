/// The headless engine process: owns the session, listens on the pipe/socket and
/// loopback HTTP, ticks process lifecycle, and exits when idle (SM-4).
module rundock.engine.daemon;

import core.atomic : atomicLoad, atomicStore;
import core.thread : Thread;
import core.time : msecs, MonoTime, seconds;
import std.conv : to;
import std.file : exists, mkdirRecurse, remove, write, append, thisExePath;
import std.json;
import std.path : buildPath;
import std.process : environment, thisProcessID;

import rundock.client.protocol;
import rundock.client.transport : addressInUse;
import rundock.engine.http : HttpApi;
import rundock.engine.ipc : startIpc, AddressInUse, openClients;
import rundock.engine.model : iso, nowMs;
import rundock.engine.proc : platformLauncher;
import rundock.engine.registry : Registry;
import rundock.engine.rpc : Dispatcher, EngineInfo;

private shared bool stopRequested;
private shared bool stopCardsRequested;

private void log(string dir, string msg)
{
	try
		append(buildPath(dir, "engine.log"), iso(nowMs()) ~ " " ~ msg ~ "\n");
	catch (Exception)
	{
	}
}

private long envLong(string name, long def)
{
	auto v = environment.get(name, "");
	if (!v.length)
		return def;
	try
		return v.to!long;
	catch (Exception)
		return def;
}

/// Run the engine in this process until `engine.stop` or the idle rule ends it.
/// Returns 0 on a clean stop, 3 when another engine already owns the address.
int runEngine()
{
	auto dir = stateDir();
	mkdirRecurse(dir);
	// Check the address before the Registry loads state. A second engine that loses the
	// race must not re-attach cards, write events, or save the registry the first one owns.
	if (addressInUse(ipcAddress()))
	{
		log(dir, "another Rundock engine already owns " ~ ipcAddress());
		return 3;
	}
	auto reg = new Registry(dir, platformLauncher(), thisExePath());
	reg.timing.disconnectMs = envLong("RUNDOCK_DISCONNECT_SEC", 15 * 60) * 1000;
	reg.timing.offerMs = envLong("RUNDOCK_OFFER_SEC", 5 * 60) * 1000;
	auto idleExitMs = envLong("RUNDOCK_ENGINE_IDLE_EXIT_SEC", 120) * 1000;

	EngineInfo info;
	info.pid = thisProcessID;
	info.pipe = ipcAddress();
	info.stateDir = dir;
	info.exePath = thisExePath();
	info.startedAt = nowMs();
	auto d = new Dispatcher(reg, info);
	d.onStop = (bool stopCards) {
		if (stopCards)
			atomicStore(stopCardsRequested, true);
		atomicStore(stopRequested, true);
	};

	try
		startIpc(info.pipe, d);
	catch (AddressInUse e)
	{
		log(dir, e.msg);
		return 3;
	}

	auto port = httpPort();
	if (port != 0)
	{
		try
		{
			new HttpApi(d, reg, port).start();
			info.httpPort = port;
		}
		catch (Exception e)
			log(dir, "HTTP API disabled: cannot bind 127.0.0.1:" ~ port.to!string ~ ": " ~ e.msg);
	}
	d.info = info;

	JSONValue lock = JSONValue.emptyObject;
	lock["pid"] = info.pid;
	lock["pipe"] = info.pipe;
	lock["httpPort"] = info.httpPort;
	lock["version"] = rundockVersion;
	lock["apiVersion"] = apiVersion;
	lock["startedAt"] = iso(info.startedAt);
	auto lockPath = buildPath(dir, "engine.json");
	write(lockPath, lock.toPrettyString() ~ "\n");
	log(dir, "engine started pid " ~ info.pid.to!string ~ " pipe " ~ info.pipe ~ " http " ~ info.httpPort.to!string);

	auto discoveryEnabled = environment.get("RUNDOCK_DISCOVERY", "1") != "0";
	if (!discoveryEnabled)
		reg.markDiscoveryDisabled();
	auto idleSince = MonoTime.currTime;
	long ticks;
	while (!atomicLoad(stopRequested))
	{
		Thread.sleep(500.msecs);
		try
		{
			reg.tick();
			++ticks;
			if (ticks % 10 == 0)
				reg.refreshStale();
			// Idle scans are every 3 s. While a detection dialog is open, scan every 1 s
			// so the prompt closes soon after that process stops listening.
			auto discoveryEvery = reg.pendingDiscoveryCount() > 0 ? 2 : 6;
			if (discoveryEnabled && (ticks == 1 || ticks % discoveryEvery == 0))
				reg.pollDiscovery();
		}
		catch (Exception e)
			log(dir, "tick: " ~ e.msg);
		if (idleExitMs > 0)
		{
			if (reg.liveCount() > 0 || atomicLoad(openClients) > 0)
				idleSince = MonoTime.currTime;
			else if (MonoTime.currTime - idleSince > idleExitMs.msecs)
			{
				log(dir, "idle: no live cards and no clients; exiting (cards are kept)");
				break;
			}
		}
	}
	Thread.sleep(200.msecs); // let the engine.stop reply flush
	if (atomicLoad(stopCardsRequested))
		reg.stopAll("engine stopped");
	else
		reg.saveSnapshot();
	try
		remove(lockPath);
	catch (Exception)
	{
	}
	log(dir, "engine stopped");
	return 0;
}
