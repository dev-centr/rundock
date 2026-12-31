/// Process launching with whole-tree control.
///
/// Windows: every card's process runs in its own named Job Object
/// (`Local\Rundock-...`), created suspended and assigned before it runs, so
/// `pnpm -> node -> esbuild` chains cannot escape and stop together, while
/// surviving engine restarts and re-attaching on startup.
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
	string jobName; /// optional named Job Object (Windows) for re-attachment across engine restarts
}

/// A launched (or re-attached / observed) process tree.
interface ProcHandle
{
	/// Root process id.
	int pid();
	/// All live PIDs belonging to this process tree (root + Job Object / descendants).
	int[] treePids();
	/// Kernel process creation timestamp (Win32 FILETIME 100ns ticks; 0 if unavailable).
	ulong createTime();
	/// Named Job Object handle name (Windows) for re-attachment after engine restarts.
	string jobName();
	/// Poll: true while the root process is running.
	bool alive();
	/// Exit code once `alive()` returned false.
	int exitCode();
	/// Stop the whole tree.
	void stop();
	/// Force-kill the whole tree immediately without waiting for a graceful exit.
	void kill();
	/// Suspend the whole tree and trim its working set. False when unsupported.
	bool suspend();
	/// Resume after `suspend`.
	bool resume();
}

/// Launches processes. The registry depends on this interface so tests can fake it.
interface Launcher
{
	ProcHandle launch(LaunchSpec spec);
	/// Re-attach to an already-running process (after engine restart or external discovery).
	/// Returns null when the process no longer exists or its creation time does not match.
	ProcHandle reattach(int pid, ulong expectedCreateTime = 0, string jobName = "");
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
	import core.sys.windows.winbase : CreateProcessW, CloseHandle, FILETIME, ResumeThread,
		WaitForSingleObject, GetExitCodeProcess, GetProcessTimes, OpenProcess, CreateFileW,
		AssignProcessToJobObject, CreateJobObjectW, TerminateJobObject, TerminateProcess,
		GetLastError, STARTUPINFOW, PROCESS_INFORMATION, GetModuleHandleA, GetProcAddress,
		INVALID_HANDLE_VALUE;
	import core.sys.windows.winnt : JOBOBJECT_EXTENDED_LIMIT_INFORMATION, GENERIC_READ, SECURITY_ATTRIBUTES,
		FILE_SHARE_READ, FILE_SHARE_WRITE, FILE_SHARE_DELETE, FILE_ATTRIBUTE_NORMAL, SYNCHRONIZE;
	import core.sys.windows.tlhelp32 : CreateToolhelp32Snapshot, Process32FirstW, Process32NextW,
		PROCESSENTRY32W, TH32CS_SNAPPROCESS;
	import std.utf : toUTF16z, toUTF16;

	private enum : DWORD
	{
		CREATE_SUSPENDED_ = 0x00000004,
		CREATE_NEW_PROCESS_GROUP_ = 0x00000200,
		CREATE_UNICODE_ENVIRONMENT_ = 0x00000400,
		CREATE_NO_WINDOW_ = 0x08000000,
		EXTENDED_STARTUPINFO_PRESENT_ = 0x00080000,
		STARTF_USESHOWWINDOW_ = 0x00000001,
		STARTF_USESTDHANDLES_ = 0x00000100,
		SW_HIDE_ = 0,
		FILE_APPEND_DATA_ = 0x0004,
		OPEN_ALWAYS_ = 4,
		OPEN_EXISTING_ = 3,
		JOB_INFO_BASIC_PID_LIST_ = 3,
		JOB_INFO_EXTENDED_LIMIT_ = 9,
		JOB_OBJECT_ALL_ACCESS_ = 0x1F001F,
		PROCESS_TERMINATE_ = 0x0001,
		PROCESS_SUSPEND_RESUME_ = 0x0800,
		PROCESS_QUERY_INFORMATION_ = 0x0400,
		PROCESS_QUERY_LIMITED_INFORMATION_ = 0x1000,
		PROCESS_SET_QUOTA_ = 0x0100,
		WAIT_OBJECT_0_ = 0,
	}

	private enum size_t PROC_THREAD_ATTRIBUTE_HANDLE_LIST_ = 0x00020002;

	private struct STARTUPINFOEXW_
	{
		STARTUPINFOW StartupInfo;
		void* lpAttributeList;
	}

	private extern (Windows) nothrow @nogc
	{
		BOOL SetInformationJobObject(HANDLE hJob, int infoClass, void* info, DWORD len);
		BOOL QueryInformationJobObject(HANDLE hJob, int infoClass, void* info, DWORD len, DWORD* retLen);
		HANDLE OpenJobObjectW(DWORD dwDesiredAccess, BOOL bInheritHandle, LPCWSTR lpName);
		BOOL InitializeProcThreadAttributeList(void* lpAttributeList, DWORD dwAttributeCount,
			DWORD dwFlags, size_t* lpSize);
		BOOL UpdateProcThreadAttribute(void* lpAttributeList, DWORD dwFlags, size_t Attribute,
			void* lpValue, size_t cbSize, void* lpPreviousValue, size_t* lpReturnSize);
		void DeleteProcThreadAttributeList(void* lpAttributeList);
	}

	/// Process creation time as 64-bit Win32 FILETIME ticks, or 0 on failure.
	ulong winProcessCreateTime(HANDLE hProc) nothrow @nogc
	{
		if (hProc is null || hProc == INVALID_HANDLE_VALUE)
			return 0;
		FILETIME c, e, k, u;
		if (!GetProcessTimes(hProc, &c, &e, &k, &u))
			return 0;
		return (cast(ulong) c.dwHighDateTime << 32) | cast(ulong) c.dwLowDateTime;
	}

	/// Collect `rootPid` and all its current descendants via Toolhelp32 snapshot.
	private uint[] collectProcessTreePids(DWORD rootPid) nothrow
	{
		uint[] result = [rootPid];
		auto snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
		if (snap == INVALID_HANDLE_VALUE)
			return result;
		scope (exit)
			CloseHandle(snap);

		struct Edge { DWORD pid; DWORD ppid; }
		Edge[] edges;
		PROCESSENTRY32W pe;
		pe.dwSize = PROCESSENTRY32W.sizeof;
		if (Process32FirstW(snap, &pe))
		{
			do
			{
				edges ~= Edge(pe.th32ProcessID, pe.th32ParentProcessID);
			}
			while (Process32NextW(snap, &pe));
		}

		bool[uint] seen;
		seen[rootPid] = true;
		size_t cursor = 0;
		while (cursor < result.length)
		{
			auto parent = result[cursor++];
			foreach (ed; edges)
			{
				if (ed.ppid == parent && ed.pid !in seen)
				{
					seen[ed.pid] = true;
					result ~= ed.pid;
				}
			}
		}
		return result;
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

			STARTUPINFOEXW_ siEx;
			siEx.StartupInfo.cb = STARTUPINFOEXW_.sizeof;
			siEx.StartupInfo.dwFlags = STARTF_USESTDHANDLES_;
			siEx.StartupInfo.hStdInput = hNul;
			siEx.StartupInfo.hStdOutput = hLog;
			siEx.StartupInfo.hStdError = hLog;

			// Restrict handle inheritance strictly to [hLog, hNul] so detached child processes
			// never inherit the engine's listening HTTP socket or named pipe handles.
			HANDLE[2] inheritHandles;
			size_t inheritCount = 0;
			inheritHandles[inheritCount++] = hLog;
			if (hNul !is null && hNul != INVALID_HANDLE_VALUE && hNul != hLog)
				inheritHandles[inheritCount++] = hNul;

			ubyte[] attrBuf;
			bool hasAttrList;
			size_t attrSize = 0;
			InitializeProcThreadAttributeList(null, 1, 0, &attrSize);
			if (attrSize > 0)
			{
				attrBuf = new ubyte[attrSize];
				if (InitializeProcThreadAttributeList(attrBuf.ptr, 1, 0, &attrSize)
						&& UpdateProcThreadAttribute(attrBuf.ptr, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST_,
							inheritHandles.ptr, inheritCount * HANDLE.sizeof, null, null))
				{
					siEx.lpAttributeList = attrBuf.ptr;
					hasAttrList = true;
				}
			}
			scope (exit)
				if (hasAttrList)
					DeleteProcThreadAttributeList(attrBuf.ptr);

			auto line = commandLineFor(spec.argv);
			wchar[] cmdW = toUTF16(line).dup ~ '\0';
			auto env = envBlock(mergedEnv(spec.env));
			DWORD flags = CREATE_SUSPENDED_ | CREATE_UNICODE_ENVIRONMENT_ | CREATE_NEW_PROCESS_GROUP_;
			if (hasAttrList)
				flags |= EXTENDED_STARTUPINFO_PRESENT_;
			else
				siEx.StartupInfo.cb = STARTUPINFOW.sizeof;
			if (!spec.gui)
			{
				flags |= CREATE_NO_WINDOW_;
				siEx.StartupInfo.dwFlags |= STARTF_USESHOWWINDOW_;
				siEx.StartupInfo.wShowWindow = SW_HIDE_;
			}
			PROCESS_INFORMATION pi;
			auto cwdW = spec.cwd.length ? spec.cwd.toUTF16z : null;
			if (!CreateProcessW(null, cmdW.ptr, null, null, TRUE, flags, env.ptr, cwdW, &siEx.StartupInfo, &pi))
			{
				import std.conv : to;

				throw new LaunchException("cannot start `" ~ line ~ "` (Windows error "
					~ GetLastError().to!string ~ ")");
			}
			import std.conv : to;

			string jName = spec.jobName.length
				? spec.jobName
				: ("Local\\Rundock-Job-" ~ pi.dwProcessId.to!string);
			// Named Job Object WITHOUT KILL_ON_JOB_CLOSE so spawned processes survive
			// engine restarts/crashes and can be re-attached on startup via OpenJobObjectW.
			auto job = CreateJobObjectW(null, jName.toUTF16z);
			if (job !is null)
			{
				if (!AssignProcessToJobObject(job, pi.hProcess))
				{
					CloseHandle(job);
					job = null;
					jName = "";
				}
			}
			else
				jName = "";
			auto created = winProcessCreateTime(pi.hProcess);
			ResumeThread(pi.hThread);
			CloseHandle(pi.hThread);
			return new WinProc(pi.hProcess, job, pi.dwProcessId, created, jName);
		}

		ProcHandle reattach(int pid, ulong expectedCreateTime = 0, string jobName = "")
		{
			if (pid <= 0)
				return null;
			auto hProc = OpenProcess(
				SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION_ | PROCESS_TERMINATE_ | PROCESS_SUSPEND_RESUME_,
				FALSE, cast(DWORD) pid);
			if (hProc is null)
			{
				// Fallback to query-only if terminate/suspend rights are restricted.
				hProc = OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION_, FALSE, cast(DWORD) pid);
				if (hProc is null)
					return null;
			}
			if (WaitForSingleObject(hProc, 0) == WAIT_OBJECT_0_)
			{
				CloseHandle(hProc);
				return null;
			}
			auto actualCreate = winProcessCreateTime(hProc);
			if (expectedCreateTime != 0 && actualCreate != 0 && actualCreate != expectedCreateTime)
			{
				CloseHandle(hProc);
				return null;
			}
			HANDLE hJob = null;
			string keptJob = "";
			if (jobName.length)
			{
				hJob = OpenJobObjectW(JOB_OBJECT_ALL_ACCESS_, FALSE, jobName.toUTF16z);
				if (hJob !is null)
					keptJob = jobName;
			}
			return new WinProc(hProc, hJob, cast(DWORD) pid, actualCreate, keptJob);
		}
	}

	/// A process tree inside a named Job Object (or a re-attached/observed tree).
	final class WinProc : ProcHandle
	{
		private HANDLE hProc;
		private HANDLE hJob;
		private DWORD pid_;
		private ulong createTime_;
		private string jobName_;
		private int code_ = -1;
		private bool done;

		this(HANDLE p, HANDLE j, DWORD id, ulong created = 0, string jName = "")
		{
			hProc = p;
			hJob = j;
			pid_ = id;
			createTime_ = created;
			jobName_ = jName;
		}

		~this() nothrow @nogc
		{
			closeHandles();
		}

		private void closeHandles() nothrow @nogc
		{
			if (hProc !is null && hProc != INVALID_HANDLE_VALUE)
			{
				CloseHandle(hProc);
				hProc = null;
			}
			if (hJob !is null && hJob != INVALID_HANDLE_VALUE)
			{
				CloseHandle(hJob);
				hJob = null;
			}
		}

		int pid()
		{
			return cast(int) pid_;
		}

		int[] treePids()
		{
			bool[uint] seen;
			int[] out_;
			void add(uint id)
			{
				if (id == 0 || id in seen)
					return;
				seen[id] = true;
				out_ ~= cast(int) id;
			}
			add(pid_);
			if (hJob !is null)
			{
				foreach (id; jobPids())
					add(id);
			}
			else
			{
				foreach (id; collectProcessTreePids(pid_))
					add(id);
			}
			return out_;
		}

		ulong createTime()
		{
			return createTime_;
		}

		string jobName()
		{
			return jobName_;
		}

		bool alive()
		{
			if (done)
				return false;
			if (hProc is null || hProc == INVALID_HANDLE_VALUE)
			{
				done = true;
				closeHandles();
				return false;
			}
			if (WaitForSingleObject(hProc, 0) == WAIT_OBJECT_0_)
			{
				DWORD c;
				GetExitCodeProcess(hProc, &c);
				code_ = cast(int) c;
				done = true;
				// Root exited: take any stragglers in the tree with it.
				if (hJob !is null)
					TerminateJobObject(hJob, 1);
				closeHandles();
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
			if (done)
				return;
			if (hJob !is null)
				TerminateJobObject(hJob, 1);
			else
			{
				// Kill descendants + root when stopping an observed/un-jobbed process tree.
				foreach (id; collectProcessTreePids(pid_))
				{
					if (id == pid_)
						continue;
					auto ch = OpenProcess(PROCESS_TERMINATE_, FALSE, id);
					if (ch !is null)
					{
						TerminateProcess(ch, 1);
						CloseHandle(ch);
					}
				}
				if (hProc !is null && hProc != INVALID_HANDLE_VALUE)
					TerminateProcess(hProc, 1);
			}
			if (hProc !is null && hProc != INVALID_HANDLE_VALUE)
				WaitForSingleObject(hProc, 5000);
			alive();
		}

		void kill()
		{
			if (done)
				return;
			if (hJob !is null)
				TerminateJobObject(hJob, 1);
			foreach (id; collectProcessTreePids(pid_))
			{
				if (id == pid_)
					continue;
				auto ch = OpenProcess(PROCESS_TERMINATE_, FALSE, id);
				if (ch !is null)
				{
					TerminateProcess(ch, 1);
					CloseHandle(ch);
				}
			}
			if (hProc !is null && hProc != INVALID_HANDLE_VALUE)
				TerminateProcess(hProc, 1);
			auto root = OpenProcess(PROCESS_TERMINATE_, FALSE, pid_);
			if (root !is null)
			{
				TerminateProcess(root, 1);
				CloseHandle(root);
			}
			if (hProc !is null && hProc != INVALID_HANDLE_VALUE)
				WaitForSingleObject(hProc, 1000);
			alive();
		}

		private uint[] jobPids()
		{
			enum maxIds = 1024;
			auto buf = new size_t[2 + maxIds];
			if (hJob is null)
				return collectProcessTreePids(pid_);
			if (!QueryInformationJobObject(hJob, JOB_INFO_BASIC_PID_LIST_, buf.ptr,
					cast(DWORD)(buf.length * size_t.sizeof), null))
				return collectProcessTreePids(pid_);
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

		ProcHandle reattach(int pid, ulong expectedCreateTime = 0, string jobName = "")
		{
			if (pid <= 0 || kill(pid, 0) != 0)
				return null;
			return new PosixDetachedProc(pid);
		}
	}

	/// A re-attached POSIX process group (not a direct child of this engine process).
	final class PosixDetachedProc : ProcHandle
	{
		private int pid_;
		private bool done;

		this(int pid) { pid_ = pid; }
		int pid() { return pid_; }
		int[] treePids() { return pid_ > 0 ? [pid_] : null; }
		ulong createTime() { return 0; }
		string jobName() { return ""; }
		bool alive()
		{
			if (done) return false;
			if (.kill(pid_, 0) != 0) { done = true; return false; }
			return true;
		}
		int exitCode() { return 0; }
		void stop()
		{
			import core.thread : Thread;
			import core.time : msecs;
			if (done) return;
			.kill(-pid_, SIGCONT_);
			.kill(-pid_, SIGTERM_);
			.kill(pid_, SIGTERM_);
			foreach (i; 0 .. 20)
			{
				if (!alive()) return;
				Thread.sleep(100.msecs);
			}
			.kill(-pid_, SIGKILL_);
			.kill(pid_, SIGKILL_);
			done = true;
		}
		void kill()
		{
			if (done) return;
			.kill(-pid_, SIGKILL_);
			.kill(pid_, SIGKILL_);
			done = true;
		}
		bool suspend() { return .kill(-pid_, SIGSTOP_) == 0 || .kill(pid_, SIGSTOP_) == 0; }
		bool resume() { return .kill(-pid_, SIGCONT_) == 0 || .kill(pid_, SIGCONT_) == 0; }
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

		int[] treePids()
		{
			auto id = pid();
			return id > 0 ? [id] : null;
		}

		ulong createTime()
		{
			return 0;
		}

		string jobName()
		{
			return "";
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
				.kill(-pid(), SIGKILL_);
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
			.kill(-pid(), SIGCONT_);
			.kill(-pid(), SIGTERM_);
			foreach (i; 0 .. 30)
			{
				if (!alive())
					return;
				Thread.sleep(100.msecs);
			}
			.kill(-pid(), SIGKILL_);
			code_ = wait(p);
			done = true;
		}

		void kill()
		{
			if (done)
				return;
			.kill(-pid(), SIGKILL_);
			.kill(pid(), SIGKILL_);
			code_ = wait(p);
			done = true;
		}

		bool suspend()
		{
			return .kill(-pid(), SIGSTOP_) == 0;
		}

		bool resume()
		{
			return .kill(-pid(), SIGCONT_) == 0;
		}
	}
}

version (Windows) version (unittest)
{
	private extern (Windows) nothrow @nogc BOOL GetProcessHandleCount(HANDLE hProcess, DWORD* pdwHandleCount);
}

version (Windows) unittest // WinProc closes hProc and hJob handles once the child exits
{
	import core.time : msecs;
	import core.thread : Thread;
	import std.conv : to;
	import std.file : exists, remove, tempDir;
	import std.path : buildPath;
	import std.process : thisProcessID;

	auto logFile = buildPath(tempDir(), "rundock-winproc-handle-" ~ thisProcessID.to!string ~ ".log");
	scope (exit)
		if (exists(logFile))
			remove(logFile);

	import core.sys.windows.winbase : GetCurrentProcess;

	auto launcher = new WindowsLauncher;
	LaunchSpec spec;
	spec.argv = ["cmd.exe", "/d", "/s", "/c", "exit 0"];
	spec.logPath = logFile;

	// Warm up Win32 DLL/TLS initialization before measuring.
	auto warm = launcher.launch(spec);
	foreach (_; 0 .. 100)
	{
		if (!warm.alive())
			break;
		Thread.sleep(10.msecs);
	}

	DWORD before = 0;
	assert(GetProcessHandleCount(GetCurrentProcess(), &before) != 0);

	foreach (_; 0 .. 5)
	{
		auto wp = cast(WinProc) launcher.launch(spec);
		assert(wp !is null);
		foreach (__; 0 .. 100)
		{
			if (!wp.alive())
				break;
			Thread.sleep(10.msecs);
		}
		assert(!wp.alive());
		assert(wp.hProc is null);
		assert(wp.hJob is null);
	}

	DWORD after = 0;
	assert(GetProcessHandleCount(GetCurrentProcess(), &after) != 0);
	assert(after <= before + 4, "WinProc leaked OS handles across completed child processes");
}
