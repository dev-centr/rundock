/// Loopback HTTP + SSE for the v1 API (`http://127.0.0.1:17360/v1/...`).
///
/// Security (SS3.3): `Host` must name the loopback address and port (DNS
/// rebinding); a present `Origin` must be allow-listed; mutating requests need
/// the `X-Rundock-Client` header and an `application/json` body.
module rundock.engine.http;

import core.atomic : atomicLoad, atomicOp;
import core.thread : Thread;
import core.time : msecs, seconds;
import std.array : join, split;
import std.conv : to;
import std.json;
import std.process : environment;
import std.socket;
import std.string : startsWith, toLower, strip;
import std.uri : decodeComponent;

import rundock.client.protocol : clientHeader;
import rundock.colorize : outputCss;
import rundock.engine.httpd;
import rundock.engine.ipc : openClients;
import rundock.engine.model : getLong;
import rundock.engine.registry : RpcError, ErrCode, Registry;
import rundock.engine.rpc : Dispatcher, errorObject;
import rundock.engine.threads : WorkerPool, spawnReapedDaemon;

/// Origins allowed to call the API from a browser context.
string[] allowedOrigins(ushort port)
{
	auto p = port.to!string;
	string[] o = [
		"http://127.0.0.1:" ~ p, "http://localhost:" ~ p, "tauri://localhost",
		"http://tauri.localhost", "https://tauri.localhost"
	];
	foreach (x; environment.get("RUNDOCK_ALLOWED_ORIGINS", "").split(","))
		if (x.strip.length)
			o ~= x.strip;
	return o;
}

/// Empty when the request may proceed; otherwise `[status, message]`.
string[2] guard(const Request r, ushort port)
{
	import std.algorithm.searching : canFind;

	auto p = port.to!string;
	auto host = r.header("host").toLower;
	if (!(host == "127.0.0.1:" ~ p || host == "localhost:" ~ p || host == "[::1]:" ~ p))
		return ["421", "Host must be 127.0.0.1:" ~ p ~ " or localhost:" ~ p];
	auto origin = r.header("origin");
	if (origin.length && !allowedOrigins(port).canFind(origin))
		return ["403", "Origin " ~ origin ~ " is not allowed"];
	if (r.method == "POST")
	{
		if (!r.header(clientHeader).length)
			return ["403", "mutating requests need the " ~ clientHeader ~ " header"];
		if (!r.header("content-type").toLower.startsWith("application/json"))
			return ["415", "mutating requests need Content-Type: application/json"];
	}
	return ["", ""];
}

private int statusFor(long code)
{
	switch (code)
	{
	case ErrCode.notFound:
	case ErrCode.methodNotFound:
		return 404;
	case ErrCode.invalidParams:
	case ErrCode.parse:
	case ErrCode.invalidRequest:
		return 400;
	case ErrCode.conflict:
		return 409;
	default:
		return 500;
	}
}

/// Map an HTTP route to `[rpc method, card ref]`, or `["", ""]` when unknown.
string[2] route(string method, string path)
{
	string[] seg;
	foreach (s; path.split("/"))
		if (s.length)
		{
			try
				seg ~= decodeComponent(s);
			catch (Exception)
				seg ~= s;
		}
	if (seg.length < 2 || seg[0] != "v1")
		return ["", ""];
	auto rest = seg[1 .. $];
	if (method == "GET")
	{
		if (rest == ["state"])
			return ["state.get", ""];
		if (rest == ["indicators"])
			return ["indicators.get", ""];
		if (rest == ["engine"])
			return ["engine.info", ""];
		if (rest == ["discovery"])
			return ["discovery.state", ""];
		if (rest == ["settings"])
			return ["settings.get", ""];
		if (rest == ["updates"])
			return ["updates.status", ""];
		if (rest == ["events"])
			return ["events.sse", ""];
		if (rest == ["theme", "output.css"])
			return ["theme.css", ""];
		if (rest.length == 2 && rest[0] == "cards")
			return ["card.get", rest[1]];
		if (rest.length == 3 && rest[0] == "cards" && rest[2] == "output")
			return ["card.output", rest[1]];
		if (rest.length == 3 && rest[0] == "cards" && rest[2] == "context")
			return ["card.context", rest[1]];
		return ["", ""];
	}
	if (method == "POST")
	{
		if (rest == ["cards", "ensure"])
			return ["cards.ensure", ""];
		if (rest == ["cards", "start"])
			return ["cards.start", ""];
		if (rest == ["heartbeat"])
			return ["sub.heartbeat", ""];
		if (rest == ["poll"])
			return ["poll", ""];
		if (rest == ["discovery", "decide"])
			return ["discovery.decide", ""];
		if (rest == ["discovery", "rules", "remove"])
			return ["discovery.removeRule", ""];
		if (rest == ["discovery", "settings"])
			return ["discovery.settings", ""];
		if (rest == ["settings"])
			return ["settings.update", ""];
		if (rest == ["engine", "shutdown"] || rest == ["engine", "stop"])
			return ["engine.stop", ""];
		if (rest == ["updates", "check"])
			return ["updates.check", ""];
		if (rest == ["updates", "apply"])
			return ["updates.apply", ""];
		if (rest.length >= 3 && rest[0] == "cards")
		{
			auto action = rest[2 .. $].join("/");
			switch (action)
			{
			case "stop":
			case "kill":
			case "wake":
			case "freeze":
			case "rerun":
			case "restart":
			case "archive":
			case "unarchive":
			case "takeover":
			case "destroy":
				return ["cards." ~ action, rest[1]];
			case "attach-log":
				return ["cards.attachLog", rest[1]];
			case "detach-log":
				return ["cards.detachLog", rest[1]];
			case "subscribe":
			case "unsubscribe":
				return ["sub." ~ action, rest[1]];
			case "push":
				return ["push.request", rest[1]];
			case "push/claim":
				return ["push.claim", rest[1]];
			case "push/release":
				return ["push.release", rest[1]];
			case "push/result":
				return ["push.result", rest[1]];
			default:
				return ["", ""];
			}
		}
	}
	return ["", ""];
}

/// The HTTP server.
private shared int activeHttpRequests;
private enum int maxConcurrentHttpRequests = 64;

final class HttpApi
{
	private Dispatcher d;
	private Registry reg;
	private ushort port;
	private Socket listener;
	private WorkerPool pool;

	this(Dispatcher d, Registry reg, ushort port)
	{
		this.d = d;
		this.reg = reg;
		this.port = port;
	}

	/// Bind synchronously (throws when the port is taken), then serve on a daemon thread.
	void start()
	{
		listener = new TcpSocket;
		version (Windows)
		{
			import core.sys.windows.winbase : SetHandleInformation;
			import core.sys.windows.windef : HANDLE;

			// Prevent child processes from inheriting the engine's listening socket.
			SetHandleInformation(cast(HANDLE) listener.handle, 1 /*HANDLE_FLAG_INHERIT*/, 0);
			// Exclusive use so a second engine cannot silently share the port.
			enum SO_EXCLUSIVEADDRUSE = ~4;
			int one = 1;
			listener.setOption(SocketOptionLevel.SOCKET, cast(SocketOption) SO_EXCLUSIVEADDRUSE, one);
		}
		else
			listener.setOption(SocketOptionLevel.SOCKET, SocketOption.REUSEADDR, true);
		listener.bind(new InternetAddress("127.0.0.1", port));
		listener.listen(64);
		pool = new WorkerPool(8);
		auto t = new Thread(&acceptLoop);
		t.isDaemon = true;
		t.start();
	}

	private void acceptLoop()
	{
		while (true)
		{
			Socket s;
			try
				s = listener.accept();
			catch (Exception)
			{
				// Persistent accept failures (for example out of sockets) must not spin a core.
				Thread.sleep(50.msecs);
				continue;
			}
			spawnHandle(s);
		}
	}

	private void spawnHandle(Socket s)
	{
		pool.submit(() { handle(s); });
	}

	private string[string] cors(const Request r)
	{
		import std.algorithm.searching : canFind;

		string[string] h;
		auto o = r.header("origin");
		if (o.length && allowedOrigins(port).canFind(o))
		{
			h["Access-Control-Allow-Origin"] = o;
			h["Vary"] = "Origin";
		}
		return h;
	}

	private void handle(Socket s)
	{
		bool transferred;
		scope (exit)
			if (!transferred)
				closeQuietly(s);
		Request r;
		bool counted;
		scope (exit)
			if (counted)
				atomicOp!"-="(activeHttpRequests, 1);
		try
		{
			try
			{
				s.setOption(SocketOptionLevel.SOCKET, SocketOption.RCVTIMEO, 15.seconds);
				s.setOption(SocketOptionLevel.SOCKET, SocketOption.SNDTIMEO, 15.seconds);
			}
			catch (Exception)
			{
			}
			if (!readRequest(s, r))
				return;
			auto g = guard(r, port);
			if (g[0].length)
			{
				sendError(s, r, g[0].to!int, ErrCode.invalidRequest, g[1]);
				return;
			}
			if (r.method == "OPTIONS")
			{
				auto h = cors(r);
				h["Access-Control-Allow-Methods"] = "GET, POST, OPTIONS";
				h["Access-Control-Allow-Headers"] = "Content-Type, " ~ clientHeader;
				respond(s, 204, "text/plain", "", h);
				return;
			}
			auto rt = route(r.method, r.path);
			if (!rt[0].length)
			{
				sendError(s, r, 404, ErrCode.methodNotFound, "no route " ~ r.method ~ " " ~ r.path);
				return;
			}
			if (rt[0] == "events.sse")
			{
				try
					s.setOption(SocketOptionLevel.SOCKET, SocketOption.RCVTIMEO, 0.msecs);
				catch (Exception)
				{
				}
				transferred = true;
				auto sseSocket = s;
				auto sseReq = r;
				spawnReapedDaemon(() {
					scope (exit)
						closeQuietly(sseSocket);
					sse(sseSocket, sseReq);
				});
				return;
			}
			if (atomicLoad(activeHttpRequests) >= maxConcurrentHttpRequests)
			{
				sendError(s, r, 503, ErrCode.domain, "engine busy; too many concurrent HTTP requests");
				return;
			}
			atomicOp!"+="(activeHttpRequests, 1);
			counted = true;
			if (rt[0] == "theme.css")
			{
				auto h = cors(r);
				h["Cache-Control"] = "no-cache";
				respond(s, 200, "text/css; charset=utf-8", outputCss(), h);
				return;
			}
			JSONValue params = JSONValue.emptyObject;
			if (r.method == "POST" && r.body_.strip.length)
			{
				try
					params = parseJSON(r.body_);
				catch (Exception e)
				{
					sendError(s, r, 400, ErrCode.parse, "invalid JSON body: " ~ e.msg);
					return;
				}
				if (params.type != JSONType.object)
					params = JSONValue.emptyObject;
			}
			if (rt[1].length)
				params["card"] = rt[1];
			if (rt[0] == "card.output")
			{
				params["tail"] = r.param("tail", "200").to!long;
				auto sp = r.param("step");
				if (sp.length)
					params["step"] = sp.to!long;
			}
			if (rt[0] == "state.get")
			{
				if (r.param("refresh") == "true")
					params["refresh"] = true;
				if (r.param("includeArchived") == "true")
					params["includeArchived"] = true;
			}
			auto result = d.dispatch(rt[0], params, "http");
			respond(s, 200, "application/json", result.toString(), cors(r));
		}
		catch (RpcError e)
			sendError(s, r, statusFor(e.code), e.code, e.msg);
		catch (Exception e)
		{
			try
				sendError(s, r, 500, ErrCode.domain, e.msg);
			catch (Exception)
			{
			}
		}
	}

	private void sendError(Socket s, const Request r, int status, long code, string msg)
	{
		JSONValue j = JSONValue.emptyObject;
		j["error"] = errorObject(code, msg);
		respond(s, status, "application/json", j.toString(), cors(r));
	}

	private void sse(Socket s, const Request r)
	{
		atomicOp!"+="(openClients, 1);
		scope (exit)
			atomicOp!"-="(openClients, 1);
		long since;
		auto lastId = r.header("last-event-id");
		try
			since = lastId.length ? lastId.to!long : r.param("since", "0").to!long;
		catch (Exception)
			since = 0;
		string h = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\nConnection: close\r\n";
		foreach (k, v; cors(r))
			h ~= k ~ ": " ~ v ~ "\r\n";
		sendAll(s, h ~ "\r\n");
		try
		{
			while (true)
			{
				auto batch = reg.eventsSince(since, 15_000);
				auto evs = batch["events"].array;
				if (!evs.length)
				{
					sendAll(s, ": ping\n\n");
					continue;
				}
				string buf;
				foreach (e; evs)
				{
					auto sq = getLong(e, "seq");
					buf ~= "id: " ~ sq.to!string ~ "\nevent: " ~ e["type"].str ~ "\ndata: " ~ e.toString() ~ "\n\n";
					since = sq;
				}
				sendAll(s, buf);
			}
		}
		catch (Exception)
		{
		}
	}
}

unittest
{
	Request r;
	r.method = "POST";
	r.headers["host"] = "127.0.0.1:17360";
	assert(guard(r, 17360)[0] == "403"); // no X-Rundock-Client
	r.headers["x-rundock-client"] = "test";
	assert(guard(r, 17360)[0] == "415");
	r.headers["content-type"] = "application/json";
	assert(guard(r, 17360)[0] == "");
	r.headers["origin"] = "https://evil.example";
	assert(guard(r, 17360)[0] == "403");
	r.headers["origin"] = "tauri://localhost";
	assert(guard(r, 17360)[0] == "");
	r.headers["host"] = "rebind.example:17360";
	assert(guard(r, 17360)[0] == "421");

	assert(route("GET", "/v1/state") == ["state.get", ""]);
	assert(route("GET", "/v1/cards/FTN%2Fsolid%2Fmain%2Fweb") == ["card.get", "FTN/solid/main/web"]);
	assert(route("POST", "/v1/cards/server-1/push/claim") == ["push.claim", "server-1"]);
	assert(route("POST", "/v1/cards/server-1/explode") == ["", ""]);
	assert(route("GET", "/v1/events") == ["events.sse", ""]);
	assert(route("GET", "/v1/theme/output.css") == ["theme.css", ""]);
	assert(route("GET", "/v1/cards/run%201/output") == ["card.output", "run 1"]);
	assert(route("GET", "/v1/cards/run%201/context") == ["card.context", "run 1"]);
	assert(route("POST", "/v1/cards/run-1/archive") == ["cards.archive", "run-1"]);
	assert(route("POST", "/v1/cards/run-1/unarchive") == ["cards.unarchive", "run-1"]);
	assert(route("POST", "/v1/cards/server-1/takeover") == ["cards.takeover", "server-1"]);
	assert(route("POST", "/v1/cards/server-1/kill") == ["cards.kill", "server-1"]);
	assert(route("POST", "/v1/cards/server-1/attach-log") == ["cards.attachLog", "server-1"]);
	assert(route("POST", "/v1/cards/server-1/detach-log") == ["cards.detachLog", "server-1"]);
	assert(route("GET", "/v1/discovery") == ["discovery.state", ""]);
	assert(route("POST", "/v1/discovery/decide") == ["discovery.decide", ""]);
	assert(route("POST", "/v1/discovery/rules/remove") == ["discovery.removeRule", ""]);
	assert(route("POST", "/v1/discovery/settings") == ["discovery.settings", ""]);
	assert(route("GET", "/v1/settings") == ["settings.get", ""]);
	assert(route("POST", "/v1/settings") == ["settings.update", ""]);
	assert(route("POST", "/v1/engine/shutdown") == ["engine.stop", ""]);
	assert(route("POST", "/v1/engine/stop") == ["engine.stop", ""]);
	assert(route("GET", "/v1/updates") == ["updates.status", ""]);
	assert(route("POST", "/v1/updates/check") == ["updates.check", ""]);
	assert(route("POST", "/v1/updates/apply") == ["updates.apply", ""]);
}
