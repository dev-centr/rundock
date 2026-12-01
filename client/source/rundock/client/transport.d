/// Byte-stream transport to the engine: a named pipe on Windows,
/// a Unix domain socket elsewhere. Framing is newline-delimited JSON.
module rundock.client.transport;

import std.exception : enforce;

/// Thrown when the engine cannot be reached at its local address.
class EngineUnavailable : Exception
{
	this(string msg, string file = __FILE__, size_t line = __LINE__) @safe pure nothrow
	{
		super(msg, file, line);
	}
}

/// A connected, bidirectional byte stream.
interface Connection
{
	/// Write every byte or throw.
	void writeAll(const(ubyte)[] data);
	/// Read up to buf.length bytes. Returns 0 at end of stream.
	size_t readSome(ubyte[] buf);
	/// Close the stream. Safe to call twice.
	void close();
}

/// Reads newline-terminated lines from a Connection.
struct LineReader
{
	private Connection conn;
	private ubyte[] pending;

	this(Connection c)
	{
		conn = c;
	}

	/// Next line without the trailing newline, or null at end of stream.
	string readLine()
	{
		import std.algorithm.searching : countUntil;

		while (true)
		{
			auto i = pending.countUntil(cast(ubyte) '\n');
			if (i >= 0)
			{
				auto line = cast(string) pending[0 .. i].idup;
				pending = pending[i + 1 .. $].dup;
				if (line.length && line[$ - 1] == '\r')
					line = line[0 .. $ - 1];
				return line;
			}
			ubyte[8192] buf;
			auto n = conn.readSome(buf[]);
			if (n == 0)
			{
				if (pending.length)
				{
					auto rest = cast(string) pending.idup;
					pending = null;
					return rest;
				}
				return null;
			}
			pending ~= buf[0 .. n];
		}
	}
}

version (Windows)
{
	import core.sys.windows.windows;
	import std.utf : toUTF16z;

	/// Client end of a Windows named pipe.
	final class PipeConnection : Connection
	{
		private HANDLE h = INVALID_HANDLE_VALUE;

		/// Open `name` (for example `\\.\pipe\rundock-v1-ryan`), waiting up to timeoutMs while busy.
		this(string name, uint timeoutMs = 2000)
		{
			import core.time : MonoTime, msecs;

			auto w = name.toUTF16z;
			auto deadline = MonoTime.currTime + timeoutMs.msecs;
			while (true)
			{
				h = CreateFileW(w, GENERIC_READ | GENERIC_WRITE, 0, null, OPEN_EXISTING, 0, null);
				if (h != INVALID_HANDLE_VALUE)
					break;
				auto err = GetLastError();
				if (err == ERROR_PIPE_BUSY && MonoTime.currTime < deadline)
				{
					WaitNamedPipeW(w, 500);
					continue;
				}
				throw new EngineUnavailable("Rundock engine is not listening on " ~ name);
			}
		}

		void writeAll(const(ubyte)[] data)
		{
			while (data.length)
			{
				DWORD wrote;
				auto chunk = data.length > 65_536 ? 65_536 : data.length;
				enforce(WriteFile(h, data.ptr, cast(DWORD) chunk, &wrote, null) && wrote > 0,
					new EngineUnavailable("lost connection to the Rundock engine (write)"));
				data = data[wrote .. $];
			}
		}

		size_t readSome(ubyte[] buf)
		{
			DWORD got;
			if (!ReadFile(h, buf.ptr, cast(DWORD) buf.length, &got, null))
				return 0;
			return got;
		}

		void close()
		{
			if (h != INVALID_HANDLE_VALUE)
			{
				CloseHandle(h);
				h = INVALID_HANDLE_VALUE;
			}
		}
	}

	/// Open a connection to the engine at `address`.
	Connection openConnection(string address, uint timeoutMs = 2000)
	{
		return new PipeConnection(address, timeoutMs);
	}

	/// Start `args` fully detached from this console and (when allowed) from this job,
	/// so closing the terminal or agent that launched it does not stop it.
	void spawnDetached(string[] args)
	{
		import std.array : join;
		import std.algorithm.iteration : map;
		import std.process : escapeWindowsArgument;

		enum DWORD CREATE_BREAKAWAY_FROM_JOB_ = 0x01000000;
		enum DWORD CREATE_NO_WINDOW_ = 0x08000000;
		auto cmd = args.map!(a => escapeWindowsArgument(a)).join(" ");
		wchar[] cmdW = (cmd ~ "\0").dup.toWStringMutable;
		STARTUPINFOW si;
		si.cb = STARTUPINFOW.sizeof;
		si.dwFlags = STARTF_USESHOWWINDOW;
		si.wShowWindow = SW_HIDE;
		PROCESS_INFORMATION pi;
		// Use CREATE_NO_WINDOW (not DETACHED_PROCESS) so the headless engine owns
		// an invisible console and child console tools never flash visible windows.
		DWORD baseFlags = CREATE_NO_WINDOW_ | CREATE_NEW_PROCESS_GROUP | CREATE_UNICODE_ENVIRONMENT;
		auto ok = CreateProcessW(null, cmdW.ptr, null, null, FALSE,
			baseFlags | CREATE_BREAKAWAY_FROM_JOB_, null, null, &si, &pi);
		if (!ok)
			ok = CreateProcessW(null, cmdW.ptr, null, null, FALSE, baseFlags, null, null, &si, &pi);
		enforce(ok, new EngineUnavailable("could not start the Rundock engine: " ~ args[0]));
		CloseHandle(pi.hThread);
		CloseHandle(pi.hProcess);
	}

	private wchar[] toWStringMutable(char[] s)
	{
		import std.utf : toUTF16;

		return toUTF16(s).dup;
	}
}
else version (Posix)
{
	import std.socket : Socket, AddressFamily, SocketType, UnixAddress, SocketShutdown;

	/// Client end of a Unix domain socket.
	final class SocketConnection : Connection
	{
		private Socket s;

		this(string path)
		{
			try
			{
				s = new Socket(AddressFamily.UNIX, SocketType.STREAM);
				s.connect(new UnixAddress(path));
			}
			catch (Exception e)
			{
				throw new EngineUnavailable("Rundock engine is not listening on " ~ path);
			}
		}

		void writeAll(const(ubyte)[] data)
		{
			while (data.length)
			{
				auto n = s.send(data);
				enforce(n > 0, new EngineUnavailable("lost connection to the Rundock engine (write)"));
				data = data[n .. $];
			}
		}

		size_t readSome(ubyte[] buf)
		{
			auto n = s.receive(buf);
			return n > 0 ? cast(size_t) n : 0;
		}

		void close()
		{
			if (s !is null)
			{
				s.shutdown(SocketShutdown.BOTH);
				s.close();
				s = null;
			}
		}
	}

	/// Open a connection to the engine at `address`.
	Connection openConnection(string address, uint timeoutMs = 2000)
	{
		return new SocketConnection(address);
	}

	/// Start `args` detached (new session, stdio to /dev/null).
	void spawnDetached(string[] args)
	{
		import std.process : spawnProcess, Config;
		import std.stdio : File;

		auto devnull = File("/dev/null", "r+");
		spawnProcess(args, devnull, devnull, devnull, null, Config.detached);
	}
}
