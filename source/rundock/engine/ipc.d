/// Local IPC listener: a Windows named pipe (`PIPE_REJECT_REMOTE_CLIENTS`,
/// first-instance guard) or a POSIX Unix domain socket. Newline-delimited JSON-RPC 2.0.
module rundock.engine.ipc;

import core.atomic : atomicOp;
import core.thread : Thread;
import core.time : msecs;

import rundock.client.transport : Connection, LineReader;
import rundock.engine.rpc : Dispatcher;
import rundock.engine.threads : spawnReapedDaemon;

/// Open connections (pipe/socket + SSE) for the idle-exit rule (SM-4).
shared int openClients;

/// Thrown when another engine already owns the address.
class AddressInUse : Exception
{
	this(string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
	}
}

private void serveConnection(Connection c, Dispatcher d)
{
	atomicOp!"+="(openClients, 1);
	scope (exit)
	{
		atomicOp!"-="(openClients, 1);
		c.close();
	}
	auto r = LineReader(c);
	try
	{
		while (true)
		{
			auto line = r.readLine();
			if (line is null)
				break;
			if (!line.length)
				continue;
			auto resp = d.handleLine(line, "rpc") ~ "\n";
			c.writeAll(cast(const(ubyte)[]) resp);
		}
	}
	catch (Exception)
	{
	}
}

/// Serve `c` on its own daemon thread (separate frame so each closure captures its own connection).
private void spawnServe(Connection c, Dispatcher d)
{
	spawnReapedDaemon(() { serveConnection(c, d); });
}

private void startDaemon(void delegate() fn)
{
	auto t = new Thread(fn);
	t.isDaemon = true;
	t.start();
}

version (Windows)
{
	import core.sys.windows.windef;
	import core.sys.windows.winbase : CreateNamedPipeW, ConnectNamedPipe, DisconnectNamedPipe, FlushFileBuffers,
		CloseHandle, ReadFile, WriteFile, GetLastError, INVALID_HANDLE_VALUE;
	import std.utf : toUTF16z;

	private enum : DWORD
	{
		PIPE_ACCESS_DUPLEX_ = 0x00000003,
		FILE_FLAG_FIRST_PIPE_INSTANCE_ = 0x00080000,
		PIPE_TYPE_BYTE_ = 0,
		PIPE_READMODE_BYTE_ = 0,
		PIPE_WAIT_ = 0,
		PIPE_REJECT_REMOTE_CLIENTS_ = 0x00000008,
		PIPE_UNLIMITED_INSTANCES_ = 255,
		ERROR_PIPE_CONNECTED_ = 535,
		ERROR_ACCESS_DENIED_ = 5,
	}

	private final class ServerPipe : Connection
	{
		HANDLE h;

		this(HANDLE h)
		{
			this.h = h;
		}

		void writeAll(const(ubyte)[] data)
		{
			while (data.length)
			{
				DWORD wrote;
				if (!WriteFile(h, data.ptr, cast(DWORD) data.length, &wrote, null) || wrote == 0)
					throw new Exception("pipe write failed");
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

		void setReadTimeout(uint ms)
		{
		}

		void close()
		{
			if (h !is null && h != INVALID_HANDLE_VALUE)
			{
				FlushFileBuffers(h);
				DisconnectNamedPipe(h);
				CloseHandle(h);
				h = INVALID_HANDLE_VALUE;
			}
		}
	}

	private HANDLE makeInstance(const(wchar)* name, bool first)
	{
		DWORD open = PIPE_ACCESS_DUPLEX_ | (first ? FILE_FLAG_FIRST_PIPE_INSTANCE_ : 0);
		return CreateNamedPipeW(name, open, PIPE_TYPE_BYTE_ | PIPE_READMODE_BYTE_ | PIPE_WAIT_ | PIPE_REJECT_REMOTE_CLIENTS_,
			PIPE_UNLIMITED_INSTANCES_, 65_536, 65_536, 0, null);
	}

	/// Claim the pipe synchronously (throws AddressInUse), then accept clients on a daemon thread.
	void startIpc(string address, Dispatcher d)
	{
		auto name = address.toUTF16z;
		auto first = makeInstance(name, true);
		if (first == INVALID_HANDLE_VALUE)
			throw new AddressInUse("another Rundock engine already owns " ~ address);
		startDaemon(() {
			HANDLE h = first;
			while (true)
			{
				if (h == INVALID_HANDLE_VALUE)
				{
					Thread.sleep(dur!"msecs"(100));
					h = makeInstance(name, false);
					continue;
				}
				bool ok = ConnectNamedPipe(h, null) != 0 || GetLastError() == ERROR_PIPE_CONNECTED_;
				if (!ok)
				{
					CloseHandle(h);
					// A client that vanished mid-connect must not turn this loop into a spin.
					Thread.sleep(dur!"msecs"(10));
					h = makeInstance(name, false);
					continue;
				}
				spawnServe(new ServerPipe(h), d);
				h = makeInstance(name, false);
			}
		});
	}

	import core.time : dur;
}
else version (Posix)
{
	import std.file : exists, remove, mkdirRecurse;
	import std.path : dirName;
	import std.socket : Socket, AddressFamily, SocketType, UnixAddress, SocketShutdown;

	private final class ServerSocket : Connection
	{
		Socket s;

		this(Socket s)
		{
			this.s = s;
		}

		void writeAll(const(ubyte)[] data)
		{
			while (data.length)
			{
				auto n = s.send(data);
				if (n <= 0)
					throw new Exception("socket write failed");
				data = data[n .. $];
			}
		}

		size_t readSome(ubyte[] buf)
		{
			auto n = s.receive(buf);
			return n > 0 ? cast(size_t) n : 0;
		}

		void setReadTimeout(uint ms)
		{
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

	/// Claim the socket path synchronously (throws AddressInUse), then accept clients on a daemon thread.
	void startIpc(string address, Dispatcher d)
	{
		import core.sys.posix.sys.stat : chmod;
		import std.string : toStringz;

		mkdirRecurse(dirName(address));
		if (exists(address))
		{
			// A live engine answers; a stale file from a crash does not.
			try
			{
				auto probe = new Socket(AddressFamily.UNIX, SocketType.STREAM);
				probe.connect(new UnixAddress(address));
				probe.close();
				throw new AddressInUse("another Rundock engine already owns " ~ address);
			}
			catch (AddressInUse e)
				throw e;
			catch (Exception)
				remove(address);
		}
		auto listener = new Socket(AddressFamily.UNIX, SocketType.STREAM);
		listener.bind(new UnixAddress(address));
		chmod(address.toStringz, octal!"600");
		listener.listen(64);
		startDaemon(() {
			while (true)
			{
				Socket s;
				try
					s = listener.accept();
				catch (Exception)
				{
					Thread.sleep(50.msecs);
					continue;
				}
				spawnServe(new ServerSocket(s), d);
			}
		});
	}

	import std.conv : octal;
}
