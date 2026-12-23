/// Atomic OS-level single-instance lock for the Rundock engine process.
/// Acquired before `addressInUse()` and `new Registry(...)` so two engines
/// starting concurrently can never both load/mutate `registry.json`.
module rundock.engine.singleton;

import std.algorithm.iteration : map;
import std.array : array;
import std.ascii : isAlphaNum;
import std.conv : to;
import std.file : exists, mkdirRecurse, rmdirRecurse, tempDir;
import std.path : buildPath;

/// Map characters outside `[A-Za-z0-9_-]` to `'_'` for use in OS mutex names.
/// Returns `"default"` when `raw` is empty, capped at 128 characters.
string sanitizeMutexKey(string raw) @safe pure
{
	if (!raw.length)
		return "default";
	char[] buf;
	buf.reserve(raw.length > 128 ? 128 : raw.length);
	foreach (char c; raw)
	{
		if (buf.length >= 128)
			break;
		if (isAlphaNum(c) || c == '_' || c == '-')
			buf ~= c;
		else
			buf ~= '_';
	}
	return buf.length ? cast(string) buf.idup : "default";
}

version (Windows)
{
	import core.sys.windows.windef : HANDLE, DWORD, BOOL, FALSE;
	import core.sys.windows.winbase : CreateMutexW, ReleaseMutex, CloseHandle, GetLastError;
	import std.utf : toUTF16z;

	private enum DWORD ERROR_ALREADY_EXISTS_ = 183;

	/// RAII handle guarding the single-instance lock for one engine address.
	struct EngineSingleton
	{
		@disable this(this);
		bool acquired;
		private HANDLE mutex = null;

		/// Release the OS lock if currently held. Safe to call multiple times.
		void release() nothrow @nogc
		{
			if (mutex !is null)
			{
				ReleaseMutex(mutex);
				CloseHandle(mutex);
				mutex = null;
			}
			acquired = false;
		}

		~this() nothrow @nogc
		{
			release();
		}
	}

	/// Atomically acquire the single-instance lock for `(stateDir, ipcAddr)`.
	/// Fails closed (`acquired == false`) if another engine owns the mutex or access is denied.
	EngineSingleton acquireEngineSingleton(string stateDir, string ipcAddr)
	{
		EngineSingleton s;
		auto name = "Local\\RundockEngine-" ~ sanitizeMutexKey(ipcAddr);
		auto h = CreateMutexW(null, FALSE, name.toUTF16z);
		if (h is null)
		{
			// Fail closed (e.g. ERROR_ACCESS_DENIED when another elevated instance owns it).
			s.acquired = false;
			return s;
		}
		if (GetLastError() == ERROR_ALREADY_EXISTS_)
		{
			CloseHandle(h);
			s.acquired = false;
			return s;
		}
		s.mutex = h;
		s.acquired = true;
		return s;
	}
}
else version (Posix)
{
	import core.sys.posix.fcntl : open, O_CREAT, O_RDWR;
	import core.sys.posix.unistd : close;
	import std.conv : octal;
	import std.string : toStringz;

	static if (__traits(compiles, { import core.sys.posix.fcntl : O_CLOEXEC; }))
	{
		import core.sys.posix.fcntl : O_CLOEXEC;
		private enum int O_CLOEXEC_ = O_CLOEXEC;
	}
	else
	{
		private enum int O_CLOEXEC_ = 0;
	}

	extern (C) private int flock(int fd, int operation) nothrow @nogc;
	private enum int LOCK_EX_ = 2;
	private enum int LOCK_NB_ = 4;
	private enum int LOCK_UN_ = 8;

	/// RAII handle guarding the single-instance lock for one engine state directory.
	struct EngineSingleton
	{
		@disable this(this);
		bool acquired;
		private int fd = -1;

		/// Release the OS lock if currently held. Safe to call multiple times.
		void release() nothrow @nogc
		{
			if (fd >= 0)
			{
				flock(fd, LOCK_UN_);
				close(fd);
				fd = -1;
			}
			acquired = false;
		}

		~this() nothrow @nogc
		{
			release();
		}
	}

	/// Atomically acquire the single-instance lock for `(stateDir, ipcAddr)`.
	EngineSingleton acquireEngineSingleton(string stateDir, string ipcAddr)
	{
		EngineSingleton s;
		auto lockPath = buildPath(stateDir, "engine.lock");
		auto f = open(lockPath.toStringz, O_CREAT | O_RDWR | O_CLOEXEC_, octal!600);
		if (f < 0)
		{
			s.acquired = false;
			return s;
		}
		if (flock(f, LOCK_EX_ | LOCK_NB_) != 0)
		{
			close(f);
			s.acquired = false;
			return s;
		}
		s.fd = f;
		s.acquired = true;
		return s;
	}
}
else
{
	struct EngineSingleton
	{
		@disable this(this);
		bool acquired = true;
		void release() nothrow @nogc
		{
			acquired = false;
		}
	}

	EngineSingleton acquireEngineSingleton(string stateDir, string ipcAddr)
	{
		return EngineSingleton(true);
	}
}

unittest
{
	import std.process : thisProcessID;

	auto k = sanitizeMutexKey(`\\.\pipe\rundock-v1-rjamd`);
	assert(k.length > 0);
	foreach (char c; k)
		assert(isAlphaNum(c) || c == '_' || c == '-');
	assert(sanitizeMutexKey("") == "default");

	auto dir = buildPath(tempDir(), "rundock-singleton-ut-" ~ thisProcessID.to!string);
	mkdirRecurse(dir);
	import std.exception : collectException;
	scope (exit)
		collectException(rmdirRecurse(dir));

	auto key = "rundock-ut-" ~ thisProcessID.to!string;
	auto first = acquireEngineSingleton(dir, key);
	assert(first.acquired, "first acquire must succeed");

	auto second = acquireEngineSingleton(dir, key);
	assert(!second.acquired, "second acquire must fail while first holds lock");

	first.release();
	auto third = acquireEngineSingleton(dir, key);
	assert(third.acquired, "third acquire must succeed after release");
	third.release();
}
