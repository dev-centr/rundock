/// JSON-RPC 2.0 dispatcher shared by the pipe/socket transport and the HTTP routes.
module rundock.engine.rpc;

import std.json;

import rundock.client.protocol;
import rundock.engine.model : getStr, getLong, getBool, iso, nowMs;
import rundock.engine.registry;
import rundock.engine.resolve : resolveSpec;

/// Facts about the running engine, reported by `engine.info`.
struct EngineInfo
{
	int pid;
	string pipe;
	ushort httpPort;
	string stateDir;
	string exePath;
	long startedAt;
}

/// Maps method names to registry operations.
final class Dispatcher
{
	Registry reg;
	EngineInfo info;
	void delegate(bool stopCards) onStop;

	this(Registry reg, EngineInfo info)
	{
		this.reg = reg;
		this.info = info;
	}

	private static Actor actorOf(const JSONValue p, string via)
	{
		auto a = Actor.parse(getStr(p, "as"));
		a.purpose = getStr(p, "purpose");
		a.terminal = getStr(p, "terminal");
		a.via = via;
		return a;
	}

	/// Run one method. Throws RpcError for domain errors.
	JSONValue dispatch(string method, JSONValue params, string via)
	{
		if (params.type != JSONType.object)
			params = JSONValue.emptyObject;
		auto card = getStr(params, "card");
		switch (method)
		{
		case "engine.info":
			JSONValue r = JSONValue.emptyObject;
			r["name"] = "rundock";
			r["version"] = rundockVersion;
			r["apiVersion"] = apiVersion;
			r["pid"] = info.pid;
			r["pipe"] = info.pipe;
			r["httpPort"] = info.httpPort;
			r["stateDir"] = info.stateDir;
			r["exePath"] = info.exePath;
			r["startedAt"] = iso(info.startedAt);
			r["liveCards"] = reg.liveCount();
			r["seq"] = reg.currentSeq();
			return r;
		case "engine.stop":
			auto sc = getBool(params, "stopCards");
			if (onStop !is null)
				onStop(sc);
			JSONValue r = JSONValue.emptyObject;
			r["stopping"] = true;
			r["stopCards"] = sc;
			return r;
		case "state.get":
			if (getBool(params, "refresh"))
				reg.refreshStale();
			return reg.state(getBool(params, "includeArchived"));
		case "indicators.get":
			return reg.indicators();
		case "events.since":
			auto wait = getLong(params, "waitMs");
			if (wait > 60_000)
				wait = 60_000;
			return reg.eventsSince(getLong(params, "since"), wait);
		case "card.get":
			return reg.card(card);
		case "card.output":
			return reg.output(card, getLong(params, "tail", 200), getLong(params, "step", -1));
		case "card.context":
			return reg.cardContext(card);
		case "cards.ensure":
			return reg.upsert(resolveSpec(params), actorOf(params, via), "ensure");
		case "cards.start":
			return reg.upsert(resolveSpec(params), actorOf(params, via), "start");
		case "cards.stop":
			return reg.stop(card);
		case "cards.kill":
			return reg.killCard(card);
		case "cards.wake":
			return reg.wake(card, actorOf(params, via));
		case "cards.freeze":
			return reg.freeze(card);
		case "cards.rerun":
			return reg.rerun(card, actorOf(params, via));
		case "cards.restart":
			return reg.restart(card, actorOf(params, via));
		case "cards.archive":
			return reg.archive(card);
		case "cards.unarchive":
			return reg.unarchive(card);
		case "cards.takeover":
			return reg.takeover(card, actorOf(params, via));
		case "cards.attachLog":
			return reg.attachExternalLog(card, true);
		case "cards.detachLog":
			return reg.attachExternalLog(card, false);
		case "discovery.state":
			return reg.discoveryState();
		case "discovery.decide":
			return reg.decideDiscovery(getStr(params, "id"), getStr(params, "action"), getStr(params, "pathPrefix"));
		case "discovery.removeRule":
			return reg.removeDiscoveryRule(getStr(params, "path"));
		case "discovery.settings":
			auto hasServers = ("listenServers" in params.object) !is null;
			auto hasBinaries = ("listenBinaries" in params.object) !is null;
			return reg.setDiscoverySettings(
				hasServers,
				hasServers ? getBool(params, "listenServers") : false,
				hasBinaries,
				hasBinaries ? getBool(params, "listenBinaries") : false
			);
		case "settings.get":
			return reg.settings();
		case "settings.update":
			auto hasStopped = ("retainStopped" in params.object) !is null;
			auto hasArchived = ("retainArchived" in params.object) !is null;
			auto hasAutoCheck = ("autoCheckUpdates" in params.object) !is null;
			return reg.updateSettings(
				hasStopped,
				hasStopped ? getBool(params, "retainStopped") : false,
				hasArchived,
				hasArchived ? getBool(params, "retainArchived") : false,
				hasAutoCheck,
				hasAutoCheck ? getBool(params, "autoCheckUpdates") : true
			);
		case "updates.status":
			return reg.updateStatus();
		case "updates.check":
			return reg.checkForUpdates(true);
		case "updates.apply":
			auto callerPid = cast(int) getLong(params, "callerPid");
			auto callerExe = getStr(params, "callerExe");
			return reg.applyUpdate(callerPid, callerExe, () {
				if (onStop !is null)
					onStop(false);
			});
		case "cards.destroy":
			return reg.destroy(card, getBool(params, "confirm"));
		case "sub.subscribe":
			return reg.subscribe(card, actorOf(params, via));
		case "sub.unsubscribe":
			return reg.unsubscribe(card, actorOf(params, via));
		case "sub.heartbeat":
			return reg.heartbeat(actorOf(params, via));
		case "poll":
			if (getBool(params, "refresh"))
				reg.refreshStale();
			return reg.poll(actorOf(params, via), getStr(params, "project"));
		case "push.request":
			return reg.pushRequest(card, actorOf(params, via));
		case "push.claim":
			return reg.pushClaim(card, actorOf(params, via));
		case "push.release":
			return reg.pushRelease(card, actorOf(params, via));
		case "push.result":
			return reg.pushResult(card, actorOf(params, via), getBool(params, "ok"), getStr(params, "reason"));
		default:
			throw new RpcError(ErrCode.methodNotFound, "unknown method '" ~ method ~ "'");
		}
	}

	/// Handle one newline-delimited JSON-RPC request line and return the response line.
	string handleLine(string line, string via)
	{
		JSONValue id = JSONValue(null);
		JSONValue resp = JSONValue.emptyObject;
		resp["jsonrpc"] = "2.0";
		try
		{
			JSONValue req;
			try
				req = parseJSON(line);
			catch (Exception e)
				throw new RpcError(ErrCode.parse, "invalid JSON: " ~ e.msg);
			if (req.type != JSONType.object)
				throw new RpcError(ErrCode.invalidRequest, "request must be an object");
			if (auto i = "id" in req.object)
				id = *i;
			auto method = getStr(req, "method");
			if (!method.length)
				throw new RpcError(ErrCode.invalidRequest, "missing method");
			JSONValue params = JSONValue.emptyObject;
			if (auto p = "params" in req.object)
				params = *p;
			resp["result"] = dispatch(method, params, via);
		}
		catch (RpcError e)
		{
			resp["error"] = errorObject(e.code, e.msg);
		}
		catch (Exception e)
		{
			resp["error"] = errorObject(ErrCode.domain, e.msg);
		}
		resp["id"] = id;
		return resp.toString();
	}
}

/// `{code, message}`
JSONValue errorObject(long code, string msg)
{
	JSONValue e = JSONValue.emptyObject;
	e["code"] = code;
	e["message"] = msg;
	return e;
}
