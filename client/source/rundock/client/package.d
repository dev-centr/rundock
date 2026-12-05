/// rundock:client -- talk to the Rundock engine from D without shelling out to the CLI.
///
/// ---
/// import rundock.client;
/// auto rd = RundockClient.connectOrStart("rundock");
/// auto card = rd.call("cards.ensure", parseJSON(`{"project":"FTN","variant":"solid","branch":"main","as":"harness:chat-1"}`));
/// ---
///
/// Transport: newline-delimited JSON-RPC 2.0 over a named pipe (Windows) or a
/// Unix domain socket (elsewhere). Method names and params are listed in
/// `docs/api-v1.adoc`.
module rundock.client;

public import rundock.client.protocol;
public import rundock.client.transport : EngineUnavailable;

import std.json;
import rundock.client.transport;

/// An error returned by the engine (JSON-RPC error object).
class RundockError : Exception
{
	/// JSON-RPC error code. -32601 unknown method, -32602 bad params, -32000 domain error, -32004 not found.
	long code;

	this(long code, string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
		this.code = code;
	}
}

/// Synchronous client. One instance per thread.
final class RundockClient
{
	private string address_;
	private Connection conn;
	private LineReader reader;
	private long nextId = 1;

	/// Prepare a client for `address` (default: this user's engine).
	this(string address = null)
	{
		address_ = address.length ? address : ipcAddress();
	}

	/// The pipe or socket address in use.
	string address() const
	{
		return address_;
	}

	/// Connect, throwing EngineUnavailable when no engine is listening.
	void connect(uint timeoutMs = 2000)
	{
		if (conn !is null)
			return;
		conn = openConnection(address_, timeoutMs);
		reader = LineReader(conn);
	}

	/// Connect, returning false instead of throwing.
	bool tryConnect(uint timeoutMs = 500)
	{
		try
		{
			connect(timeoutMs);
			return true;
		}
		catch (EngineUnavailable)
		{
			return false;
		}
	}

	/// Close the connection. The engine and everything it runs keep going.
	void close()
	{
		if (conn !is null)
		{
			conn.close();
			conn = null;
		}
	}

	/// Call `method` with `params` and return `result`, or throw RundockError.
	JSONValue call(string method, JSONValue params = JSONValue.emptyObject)
	{
		connect();
		JSONValue req = JSONValue.emptyObject;
		req["jsonrpc"] = "2.0";
		req["id"] = nextId++;
		req["method"] = method;
		req["params"] = params;
		auto line = req.toString() ~ "\n";
		conn.writeAll(cast(const(ubyte)[]) line);
		// Never wait forever on an engine that accepted the connection but does not answer.
		long extraMs;
		if (auto w = "waitMs" in params.object)
			if (w.type == JSONType.integer)
				extraMs = w.integer;
		immutable base = rpcTimeoutMs();
		conn.setReadTimeout(base > 0 ? cast(uint)(base + (extraMs > 0 ? extraMs : 0)) : 0);
		string resp;
		try
			resp = reader.readLine();
		catch (EngineUnavailable e)
		{
			close();
			throw e;
		}
		if (resp is null)
		{
			close();
			throw new EngineUnavailable("the Rundock engine closed the connection");
		}
		auto j = parseJSON(resp);
		if (auto e = "error" in j)
		{
			long code = -32000;
			if (auto c = "code" in *e)
				code = c.integer;
			string msg = "error";
			if (auto m = "message" in *e)
				msg = m.str;
			throw new RundockError(code, msg);
		}
		if (auto r = "result" in j)
			return *r;
		return JSONValue(null);
	}

	/// Snapshot of every card plus the current event sequence number.
	JSONValue state()
	{
		return call("state.get");
	}

	/// Reuse-or-spawn a card for an agent. See `cards.ensure` in docs/api-v1.adoc.
	JSONValue ensure(JSONValue request)
	{
		return call("cards.ensure", request);
	}

	/// Events with seq greater than `since`, waiting up to waitMs for the first one.
	JSONValue eventsSince(long since, long waitMs = 0)
	{
		JSONValue p = JSONValue.emptyObject;
		p["since"] = since;
		p["waitMs"] = waitMs;
		return call("events.since", p);
	}

	/// " (pid N)" from the engine lock file, or "" when it cannot be read.
	private static string enginePidHint()
	{
		import std.conv : to;
		import std.file : exists, readText;
		import std.path : buildPath;

		try
		{
			auto lock = buildPath(stateDir(), "engine.json");
			if (exists(lock))
			{
				auto j = parseJSON(readText(lock));
				if (auto p = "pid" in j)
					return " (pid " ~ p.integer.to!string ~ ")";
			}
		}
		catch (Exception)
		{
		}
		return "";
	}

	/// Milliseconds to wait for the engine to answer one call (default 30s; `RUNDOCK_RPC_TIMEOUT_SEC`, 0 waits forever).
	static long rpcTimeoutMs()
	{
		import std.conv : to;
		import std.process : environment;

		auto v = environment.get("RUNDOCK_RPC_TIMEOUT_SEC", "");
		if (v.length)
		{
			try
				return v.to!long * 1000;
			catch (Exception)
			{
			}
		}
		return 30_000;
	}

	/// Connect to the engine at `address`, starting `enginePath engine run` detached when nothing is listening.
	static RundockClient connectOrStart(string enginePath, string address = null, uint timeoutMs = 10_000)
	{
		import core.thread : Thread;
		import core.time : msecs, MonoTime;

		auto c = new RundockClient(address);
		if (c.tryConnect())
			return c;
		if (addressInUse(c.address))
		{
			// An engine owns the address but is not answering (busy or stuck). Starting a
			// second engine cannot help, so wait a little, then report it instead of hanging.
			if (c.tryConnect(5000))
				return c;
			throw new EngineUnavailable("a Rundock engine owns " ~ c.address ~ enginePidHint()
				~ " but is not answering (it may be stuck). End that process; running cards keep running and re-attach when a fresh engine starts");
		}
		spawnDetached([enginePath, "engine", "run"]);
		auto deadline = MonoTime.currTime + timeoutMs.msecs;
		while (MonoTime.currTime < deadline)
		{
			Thread.sleep(100.msecs);
			if (c.tryConnect())
				return c;
		}
		throw new EngineUnavailable("started the Rundock engine but it did not answer on " ~ c.address);
	}
}
