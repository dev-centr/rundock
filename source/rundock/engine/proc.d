/// Process launching with whole-tree control.
///
/// Windows: every card's process runs in its own Job Object with
/// JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE, created suspended and assigned before it
/// runs, so `pnpm -> node -> esbuild` chains cannot escape and stop together.
/// POSIX: every card's process leads its own session / process group.
module rundock.engine.proc;

/// What to launch.
struct LaunchSpec
{
	string[] argv;
	string cwd;
	string[string] env; /// added to (and overriding) the engine's environment
	string logPath; /// stdout + stderr are appended here
	bool gui; /// show a window (GUI sessions)
}

/// A launched process tree.
interface ProcHandle
{
	/// Root process id.
	int pid();
	/// Poll: true while the root process is running.
	bool alive();
	/// Exit code once `alive()` returned false.
	int exitCode();
	/// Stop the whole tree.
	void stop();
	/// Suspend the whole tree and trim its working set. False when unsupported.
	bool suspend();
	/// Resume after `suspend`.
	bool resume();
}

/// Launches processes. The registry depends on this interface so tests can fake it.
interface Launcher
{
	ProcHandle launch(LaunchSpec spec);
}

/// Thrown when a launch fails.
class LaunchException : Exception
{
	this(string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
	}
}

/// The platform launcher.
Launcher platformLauncher()
{
	version (Windows)
		return new WindowsLauncher;
	else version (Posix)
		return new PosixLauncher;
	else
		static assert(0, "unsupported platform");
}

/// Merge `extra` over the current environment.
string[string] mergedEnv(const string[string] extra)
{
	import std.process : environment;

	string[string] e = environment.toAA();
	foreach (k, v; extra)
		e[k] = v;
	return e;
}

version (Windows)
{
	import core.sys.windows.windef;
	import core.sys.windows.winbase : CreateProcessW, CloseHandle, ResumeThread, WaitForSingleObject,
		GetExitCodeProcess, OpenProcess, CreateFileW, AssignProcessToJobObject, CreateJobObjectW,
		TerminateJobObject, GetLastError, STARTUPINFOW, PROCESS_INFORMATION,
		GetModuleHandleA, GetProcAddress, INVALID_HANDLE_VALUE;
	import core.sys.windows.winnt : JOBOBJECT_EXTENDED_LIMIT_INFORMATION, GENERIC_READ, SECURITY_ATTRIBUTES,
		FILE_SHARE_READ, FILE_SHARE_WRITE, FILE_SHARE_DELETE, FILE_ATTRIBUTE_NORMAL;
	import std.utf : toUTF16z, toUTF16;

	private enum : DWORD
	{
		CREATE_SUSPENDED_ = 0x00000004,
		CREATE_NEW_PROCESS_GROUP_ = 0x00000200,
		CREATE_UNICODE_ENVIRONMENT_ = 0x00000400,
		CREATE_NO_WINDOW_ = 0x08000000,
		STARTF_USESTDHANDLES_ = 0x00000100,
		FILE_APPEND_DATA_ = 0x0004,
		OPEN_ALWAYS_ = 4,
		OPEN_EXISTING_ = 3,
		JOB_KILL_ON_CLOSE_ = 0x00002000,
		JOB_INFO_BASIC_PID_LIST_ = 3,
		JOB_INFO_EXTENDED_LIMIT_ = 9,
		PROCESS_SUSPEND_RESUME_ = 0x0800,
		PROCESS_QUERY_INFORMATION_ = 0x0400,
		PROCESS_SET_QUOTA_ = 0x0100,
		WAIT_OBJECT_0_ = 0,
	}

	private extern (Windows) nothrow @nogc
	{
		BOOL SetInformationJobObject(HANDLE hJob, int infoClass, void* info, DWORD len);
		BOOL QueryInformationJobObject(HANDLE hJob, int infoClass, void* info, DWORD len, DWORD* retLen);
	}

	private alias NtProcFn = extern (Windows) int function(HANDLE) nothrow @nogc;
	private alias EmptyWsFn = extern (Windows) BOOL function(HANDLE) nothrow @nogc;

	private __gshared NtProcFn ntSuspend, ntResume;
	private __gshared EmptyWsFn emptyWs;

	private void loadNt()
	{
		if (ntSuspend !is null)
			return;
		auto nt = GetModuleHandleA("ntdll.dll");
		auto k32 = GetModuleHandleA("kernel32.dll");
		ntSuspend = cast(NtProcFn) GetProcAddress(nt, "NtSuspendProcess");
		ntResume = cast(NtProcFn) GetProcAddress(nt, "NtResumeProcess");
		emptyWs = cast(EmptyWsFn) GetProcAddress(k32, "K32EmptyWorkingSet");
	}

	/// Resolve argv[0] through PATH and PATHEXT; wrap .cmd/.bat in `cmd.exe /d /s /c`.
	string commandLineFor(const string[] argv)
	{
		import std.algorithm.iteration : map;
		import std.array : join;
		import std.process : escapeWindowsArgument;
		import std.uni : toLower;
		import std.path : extension;

		if (argv.length == 0)
			throw new LaunchException("empty command");
		auto exe = resolveExecutable(argv[0]);
		auto ext = extension(exe).toLower;
		auto args = (exe ~ argv[1 .. $].dup);
		auto line = args.map!(a => escapeWindowsArgument(a)).join(" ");
		if (ext == ".cmd" || ext == ".bat")
			return `cmd.exe /d /s /c "` ~ line ~ `"`;
		return line;
	}

	/// Find `name` on PATH using PATHEXT; returns `name` unchanged when not found.
	string resolveExecutable(string name)
	{
		import std.algorithm.searching : canFind;
		import std.array : split;
		import std.file : exists, isFile;
		import std.path : buildPath, extension;
		import std.process : environment;

		bool isF(string p)
		{
			try
				return exists(p) && isFile(p);
			catch (Exception)
				return false;
		}

		auto exts = environment.get("PATHEXT", ".COM;.EXE;.BAT;.CMD").split(";");
		bool hasDir = name.canFind('\\') || name.canFind('/');
		if (hasDir)
		{
			if (extension(name).length && isF(name))
				return name;
			foreach (e; exts)
				if (isF(name ~ e))
					return name ~ e;
			return name;
		}
		foreach (dir; environment.get("PATH", "").split(";"))
		{
			if (!dir.length)
				continue;
			auto base = buildPath(dir, name);
			if (extension(name).length && isF(base))
				return base;
			foreach (e; exts)
				if (isF(base ~ e))
					return base ~ e;
		}
		return name;
	}

	private wchar[] envBlock(const string[string] env)
	{
		import std.algorithm.sorting : sort;
		import std.uni : toUpper;

		auto keys = env.keys.dup;
		keys.sort!((a, b) => a.toUpper < b.toUpper);
		wchar[] blk;
		foreach (k; keys)
		{
			if (!k.length || k[0] == '=')
				continue;
			blk ~= toUTF16(k ~ "=" ~ env[k]);
			blk ~= '\0';
		}
		blk ~= '\0';
		return blk;
	}

	/// Windows launcher (CreateProcessW + Job Object).
	final class WindowsLauncher : Launcher
	{
		ProcHandle launch(LaunchSpec spec)
		{
			SECURITY_ATTRIBUTES sa;
			sa.nLength = SECURITY_ATTRIBUTES.sizeof;
			sa.bInheritHandle = TRUE;
			auto hLog = CreateFileW(spec.logPath.toUTF16z, FILE_APPEND_DATA_,
				FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, &sa, OPEN_ALWAYS_, FILE_ATTRIBUTE_NORMAL, null);
			if (hLog == INVALID_HANDLE_VALUE)
				throw new LaunchException("cannot open log file " ~ spec.logPath);
			scope (exit)
				CloseHandle(hLog);
			auto hNul = CreateFileW("NUL"w.ptr, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, &sa,
				OPEN_EXISTING_, 0, null);
			scope (exit)
				if (hNul != INVALID_HANDLE_VALUE)
					CloseHandle(hNul);

			STARTUPINFOW si;
			si.cb = STARTUPINFOW.sizeof;
			si.dwFlags = STARTF_USESTDHANDLES_;
			si.hStdInput = hNul;
			si.hStdOutput = hLog;
			si.hStdError = hLog;

			auto line = commandLineFor(spec.argv);
			wchar[] cmdW = toUTF16(line).dup ~ '\0';
			auto env = envBlock(mergedEnv(spec.env));
			DWORD flags = CREATE_SUSPENDED_ | CREATE_UNICODE_ENVIRONMENT_ | CREATE_NEW_PROCESS_GROUP_;
			if (!spec.gui)
				flags |= CREATE_NO_WINDOW_;
			PROCESS_INFORMATION pi;
			auto cwdW = spec.cwd.length ? spec.cwd.toUTF16z : null;
			if (!CreateProcessW(null, cmdW.ptr, null, null, TRUE, flags, env.ptr, cwdW, &si, &pi))
			{
				import std.conv : to;

				throw new LaunchException("cannot start `" ~ line ~ "` (Windows error "
					~ GetLastError().to!string ~ ")");
			}
			auto job = CreateJobObjectW(null, null);
			if (job !is null)
			{
				JOBOBJECT_EXTENDED_LIMIT_INFORMATION info;
				info.BasicLimitInformation.LimitFlags = JOB_KILL_ON_CLOSE_;
				SetInformationJobObject(job, JOB_INFO_EXTENDED_LIMIT_, &info, cast(DWORD) info.sizeof);
				if (!AssignProcessToJobObject(job, pi.hProcess))
				{
					CloseHandle(job);
					job = null;
				}
			}
			ResumeThread(pi.hThread);
			CloseHandle(pi.hThread);
			return new WinProc(pi.hProcess, job, pi.dwProcessId);
		}
	}

	/// A process tree inside a Job Object.
	final class WinProc : ProcHandle
	{
		private HANDLE hProc;
		private HANDLE hJob;
		private DWORD pid_;
		private int code_ = -1;
		private bool done;

		this(HANDLE p, HANDLE j, DWORD id)
		{
			hProc = p;
			hJob = j;
			pid_ = id;
		}

		int pid()
		{
			return cast(int) pid_;
		}

		bool alive()
		{
			if (done)
				return false;
			if (WaitForSingleObject(hProc, 0) == WAIT_OBJECT_0_)
			{
				DWORD c;
				GetExitCodeProcess(hProc, &c);
				code_ = cast(int) c;
				done = true;
				// Root exited: take any stragglers in the tree with it.
				if (hJob !is null)
					TerminateJobObject(hJob, 1);
				return false;
			}
			return true;
		}

		int exitCode()
		{
			return code_;
		}

		void stop()
		{
			if (hJob !is null)
				TerminateJobObject(hJob, 1);
			else
			{
				import core.sys.windows.winbase : TerminateProcess;

				TerminateProcess(hProc, 1);
			}
			WaitForSingleObject(hProc, 5000);
			alive();
		}

		private uint[] jobPids()
		{
			enum maxIds = 1024;
			auto buf = new size_t[2 + maxIds];
			if (hJob is null)
				return [pid_];
			if (!QueryInformationJobObject(hJob, JOB_INFO_BASIC_PID_LIST_, buf.ptr,
					cast(DWORD)(buf.length * size_t.sizeof), null))
				return [pid_];
			// struct { DWORD assigned; DWORD inList; ULONG_PTR ids[]; }
			auto counts = cast(uint*) buf.ptr;
			auto n = counts[1];
			uint[] ids;
			foreach (i; 0 .. n)
				ids ~= cast(uint) buf[1 + i];
			return ids;
		}

		private bool eachProc(bool suspendIt)
		{
			loadNt();
			auto fn = suspendIt ? ntSuspend : ntResume;
			if (fn is null)
				return false;
			bool any;
			foreach (id; jobPids())
			{
				auto h = OpenProcess(PROCESS_SUSPEND_RESUME_ | PROCESS_QUERY_INFORMATION_ | PROCESS_SET_QUOTA_, FALSE, id);
				if (h is null)
					continue;
				if (fn(h) >= 0)
					any = true;
				if (suspendIt && emptyWs !is null)
					emptyWs(h);
				CloseHandle(h);
			}
			return any;
		}

		bool suspend()
		{
			return eachProc(true);
		}

		bool resume()
		{
			return eachProc(false);
		}
	}
}
else version (Posix)
{
	import std.process : Pid, spawnProcess, tryWait, wait, Config;
	import std.stdio : File;

	import core.sys.posix.signal : kill, SIGTERM, SIGKILL, SIGSTOP, SIGCONT;
	import core.sys.posix.unistd : setsid;

	private enum SIGTERM_ = SIGTERM, SIGKILL_ = SIGKILL, SIGSTOP_ = SIGSTOP, SIGCONT_ = SIGCONT;

	private bool newSession() nothrow @nogc @safe
	{
		() @trusted { setsid(); }();
		return true;
	}

	/// POSIX launcher (own session per card).
	final class PosixLauncher : Launcher
	{
		ProcHandle launch(LaunchSpec spec)
		{
			if (spec.argv.length == 0)
				throw new LaunchException("empty command");
			auto log = File(spec.logPath, "a");
			auto nul = File("/dev/null", "r");
			Config cfg;
			cfg.preExecFunction = &newSession;
			try
			{
				auto p = spawnProcess(spec.argv, nul, log, log, mergedEnv(spec.env), cfg,
					spec.cwd.length ? spec.cwd : null);
				return new PosixProc(p);
			}
			catch (Exception e)
				throw new LaunchException("cannot start `" ~ spec.argv[0] ~ "`: " ~ e.msg);
		}
	}

	/// A process group led by the launched process.
	final class PosixProc : ProcHandle
	{
		private Pid p;
		private int code_ = -1;
		private bool done;

		this(Pid p)
		{
			this.p = p;
		}

		int pid()
		{
			return p.processID;
		}

		bool alive()
		{
			if (done)
				return false;
			auto r = tryWait(p);
			if (r.terminated)
			{
				code_ = r.status;
				done = true;
				kill(-pid(), SIGKILL_);
				return false;
			}
			return true;
		}

		int exitCode()
		{
			return code_;
		}

		void stop()
		{
			import core.thread : Thread;
			import core.time : msecs;

			if (done)
				return;
			kill(-pid(), SIGCONT_);
			kill(-pid(), SIGTERM_);
			foreach (i; 0 .. 30)
			{
				if (!alive())
					return;
				Thread.sleep(100.msecs);
			}
			kill(-pid(), SIGKILL_);
			code_ = wait(p);
			done = true;
		}

		bool suspend()
		{
			return kill(-pid(), SIGSTOP_) == 0;
		}

		bool resume()
		{
			return kill(-pid(), SIGCONT_) == 0;
		}
	}
}
