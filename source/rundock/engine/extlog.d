/// Tier 1 external-process stdout/log inspection and non-invasive attachment.
///
/// Zero debugger, zero code injection, zero anti-cheat footprint:
/// - Disk file-redirected stdout/stderr handles (via PEB + `DuplicateHandle` + `GetFinalPathNameByHandleW`)
///   can be tailed directly from disk.
/// - Real Windows console buffers (`FILE_TYPE_CHAR` with `GetConsoleMode`) can be read live
///   via a short-lived helper (`rundock _peek-console --pid <pid> --tail <N>`) calling
///   `AttachConsole` + `ReadConsoleOutputCharacterW`.
/// - Anonymous pipes (`FILE_TYPE_PIPE`) cannot be teed non-invasively without restarting or
///   attaching a debugger; `probeExternalStdout` reports that clearly so the UI guides the user.
module rundock.engine.extlog;

import std.algorithm.comparison : max, min;
import std.conv : to;
import std.string : endsWith, startsWith, strip, stripRight, toLower;

/// Probed stdout/stderr backing information for an externally launched process.
struct ExternalStdoutInfo
{
	string mode; /// "file" | "console" | "pipe" | "null" | "none" | "unknown"
	string filePath;
	string detail;
}

/// Normalize a Win32 extended-length path returned by `GetFinalPathNameByHandleW`.
string normalizeFinalPath(string raw)
{
	auto p = raw.strip;
	if (p.startsWith(`\\?\UNC\`))
		return `\\` ~ p[8 .. $];
	if (p.startsWith(`\\?\`))
		return p[4 .. $];
	return p;
}

version (Windows)
{
	import core.sys.windows.windef;
	import core.sys.windows.winbase : CloseHandle, CreateFileW, DuplicateHandle,
		GetCurrentProcess, GetFileType,
		GetModuleHandleA, GetProcAddress, INVALID_HANDLE_VALUE, LoadLibraryA,
		OPEN_EXISTING, OpenProcess, ReadProcessMemory;
	import core.sys.windows.wincon : AttachConsole, COORD, CONSOLE_SCREEN_BUFFER_INFO,
		FreeConsole, GetConsoleMode, GetConsoleScreenBufferInfo, ReadConsoleOutputCharacterW;
	import core.sys.windows.winnt : DUPLICATE_SAME_ACCESS, FILE_SHARE_READ, FILE_SHARE_WRITE,
		GENERIC_READ, PROCESS_DUP_HANDLE, PROCESS_QUERY_INFORMATION, PROCESS_VM_READ;

	private enum DWORD FILE_TYPE_DISK_ = 1;
	private enum DWORD FILE_TYPE_CHAR_ = 2;
	private enum DWORD FILE_TYPE_PIPE_ = 3;

	private struct PROCESS_BASIC_INFORMATION_
	{
		void* Reserved1;
		void* PebBaseAddress;
		void*[2] Reserved2;
		ULONG_PTR UniqueProcessId;
		void* Reserved3;
	}

	private alias NtQueryInformationProcessFn = extern (Windows) LONG function(
		HANDLE, ULONG, void*, ULONG, ULONG*) nothrow;

	private extern (Windows) DWORD GetFinalPathNameByHandleW(
		HANDLE hFile, LPWSTR lpszFilePath, DWORD cchFilePath, DWORD dwFlags) nothrow;

	private NtQueryInformationProcessFn getNtQueryInfoProc()
	{
		auto mod = GetModuleHandleA("ntdll.dll");
		if (mod is null)
			mod = LoadLibraryA("ntdll.dll");
		if (mod is null)
			return null;
		return cast(NtQueryInformationProcessFn) GetProcAddress(mod, "NtQueryInformationProcess");
	}

	private bool isValidHandleVal(ulong h)
	{
		return h != 0 && h != ulong.max && h != 0xFFFF_FFFF_FFFF_FFFFUL;
	}

	/// Inspect an external process's PEB `StandardOutput` (falling back to `StandardError`)
	/// without attaching a debugger or injecting into the target process.
	ExternalStdoutInfo probeExternalStdout(int pid)
	{
		ExternalStdoutInfo info;
		info.mode = "unknown";
		if (pid <= 0)
		{
			info.mode = "none";
			info.detail = "No active PID to inspect.";
			return info;
		}

		auto hProc = OpenProcess(
			PROCESS_QUERY_INFORMATION | PROCESS_VM_READ | PROCESS_DUP_HANDLE,
			FALSE,
			cast(DWORD) pid);
		if (hProc is null)
		{
			// Try without DUP_HANDLE? Still can't inspect handle types safely without it.
			info.detail = "Could not open process handles for inspection (access denied or exited).";
			return info;
		}
		scope (exit)
			CloseHandle(hProc);

		auto fnNtQuery = getNtQueryInfoProc();
		if (fnNtQuery is null)
		{
			info.detail = "NtQueryInformationProcess unavailable on this system.";
			return info;
		}

		PROCESS_BASIC_INFORMATION_ pbi;
		ULONG retLen;
		if (fnNtQuery(hProc, 0, &pbi, cast(ULONG) pbi.sizeof, &retLen) != 0 || pbi.PebBaseAddress is null)
		{
			info.detail = "Could not read process PEB.";
			return info;
		}

		ulong procParams = 0;
		size_t rd = 0;
		auto pebAddr = cast(ulong) pbi.PebBaseAddress;
		// PEB.ProcessParameters is at +0x20 on x64 Windows.
		if (!ReadProcessMemory(hProc, cast(const(void)*)(pebAddr + 0x20), &procParams, 8, &rd)
				|| rd != 8 || procParams == 0)
		{
			info.mode = "none";
			info.detail = "Process has no readable parameter block.";
			return info;
		}

		ulong consoleHandle = 0;
		ulong stdOut = 0;
		ulong stdErr = 0;
		ReadProcessMemory(hProc, cast(const(void)*)(procParams + 0x10), &consoleHandle, 8, &rd);
		ReadProcessMemory(hProc, cast(const(void)*)(procParams + 0x28), &stdOut, 8, &rd);
		ReadProcessMemory(hProc, cast(const(void)*)(procParams + 0x30), &stdErr, 8, &rd);

		bool hasConsoleHandle = isValidHandleVal(consoleHandle);
		ulong[2] candidates = [stdOut, stdErr];
		bool sawNull = false;
		bool sawNone = true;

		foreach (rawH; candidates)
		{
			if (!isValidHandleVal(rawH))
				continue;
			sawNone = false;
			HANDLE hLocal = null;
			auto dupOk = DuplicateHandle(
				hProc,
				cast(HANDLE) rawH,
				GetCurrentProcess(),
				&hLocal,
				0,
				FALSE,
				DUPLICATE_SAME_ACCESS);
			if (!dupOk || hLocal is null || hLocal == INVALID_HANDLE_VALUE)
			{
				if (hasConsoleHandle)
				{
					info.mode = "console";
					info.detail = "Attached to a Windows console buffer. Click Attach Console Output to read it live without restarting.";
					return info;
				}
				continue;
			}
			scope (exit)
				CloseHandle(hLocal);

			auto ftype = GetFileType(hLocal);
			if (ftype == FILE_TYPE_DISK_)
			{
				wchar[1024] pathBuf;
				auto n = GetFinalPathNameByHandleW(hLocal, pathBuf.ptr, cast(DWORD) pathBuf.length, 0);
				if (n > 0 && n < pathBuf.length)
				{
					import std.utf : toUTF8;

					auto resolved = normalizeFinalPath(toUTF8(pathBuf[0 .. n]));
					if (resolved.length)
					{
						info.mode = "file";
						info.filePath = resolved;
						info.detail = "Process writes stdout to " ~ resolved;
						return info;
					}
				}
			}
			else if (ftype == FILE_TYPE_CHAR_)
			{
				DWORD cm = 0;
				if (GetConsoleMode(hLocal, &cm) != 0)
				{
					info.mode = "console";
					info.detail = "Attached to a Windows console buffer. Click Attach Console Output to read it live without restarting.";
					return info;
				}
				sawNull = true;
			}
			else if (ftype == FILE_TYPE_PIPE_)
			{
				info.mode = "pipe";
				info.detail = "Stdout is bound to an anonymous pipe owned by its parent process. Windows cannot tee an existing pipe without restarting or attaching a debugger; use Take Ownership or Ask Agent to Restart.";
				return info;
			}
		}

		if (sawNull)
		{
			info.mode = "null";
			info.detail = "Process stdout is redirected to NUL (discarded).";
			return info;
		}
		if (hasConsoleHandle)
		{
			info.mode = "console";
			info.detail = "Attached to a Windows console buffer. Click Attach Console Output to read it live without restarting.";
			return info;
		}
		if (sawNone)
		{
			info.mode = "none";
			info.detail = "Process has no standard output handle attached.";
			return info;
		}
		info.mode = "unknown";
		info.detail = "Could not determine stdout backing type for this process.";
		return info;
	}

	/// Attach briefly to `pid`'s Windows console buffer and print the trailing `tailLines`
	/// rows to stdout without restarting the target process or attaching a debugger.
	int runPeekConsole(int pid, int tailLines)
	{
		import std.stdio : stdout, writeln;
		import std.utf : toUTF8;

		if (pid <= 0)
			return 1;
		if (tailLines <= 0)
			tailLines = 200;
		if (tailLines > 2000)
			tailLines = 2000;

		FreeConsole();
		if (AttachConsole(cast(DWORD) pid) == 0)
			return 1;
		scope (exit)
			FreeConsole();

		auto hCon = CreateFileW(
			cast(const(wchar)*)("CONOUT$"w.ptr),
			GENERIC_READ,
			FILE_SHARE_READ | FILE_SHARE_WRITE,
			null,
			OPEN_EXISTING,
			0,
			null);
		if (hCon is null || hCon == INVALID_HANDLE_VALUE)
			return 1;
		scope (exit)
			CloseHandle(hCon);

		CONSOLE_SCREEN_BUFFER_INFO csbi;
		if (GetConsoleScreenBufferInfo(hCon, &csbi) == 0)
			return 1;

		int width = cast(int) csbi.dwSize.X;
		if (width <= 0)
			return 0;
		if (width > 1024)
			width = 1024;

		int endRow = cast(int) csbi.dwCursorPosition.Y;
		if (endRow < cast(int) csbi.srWindow.Bottom && csbi.srWindow.Bottom < csbi.dwSize.Y)
			endRow = cast(int) csbi.srWindow.Bottom;
		int startRow = max(0, endRow - tailLines + 1);

		auto rowBuf = new wchar[width];
		string[] lines;
		lines.reserve(cast(size_t)(endRow - startRow + 1));

		foreach (row; startRow .. endRow + 1)
		{
			COORD coord;
			coord.X = 0;
			coord.Y = cast(short) row;
			DWORD readCount = 0;
			if (ReadConsoleOutputCharacterW(hCon, rowBuf.ptr, cast(DWORD) width, coord, &readCount) == 0)
				break;
			if (readCount == 0)
			{
				lines ~= "";
				continue;
			}
			auto s = toUTF8(rowBuf[0 .. readCount]).stripRight;
			lines ~= s;
		}

		// Trim leading and trailing blank rows.
		size_t first = 0;
		while (first < lines.length && lines[first].length == 0)
			first++;
		size_t last = lines.length;
		while (last > first && lines[last - 1].length == 0)
			last--;

		foreach (line; lines[first .. last])
			writeln(line);
		stdout.flush();
		return 0;
	}
}
else
{
	ExternalStdoutInfo probeExternalStdout(int pid)
	{
		import std.file : exists, readLink;

		ExternalStdoutInfo info;
		info.mode = "unknown";
		if (pid <= 0)
		{
			info.mode = "none";
			info.detail = "No active PID to inspect.";
			return info;
		}
		auto fdPath = "/proc/" ~ pid.to!string ~ "/fd/1";
		if (!exists(fdPath))
		{
			info.mode = "none";
			info.detail = "Could not inspect /proc/" ~ pid.to!string ~ "/fd/1.";
			return info;
		}
		try
		{
			auto target = readLink(fdPath);
			if (target == "/dev/null")
			{
				info.mode = "null";
				info.detail = "Process stdout is redirected to /dev/null.";
			}
			else if (target.startsWith("pipe:["))
			{
				info.mode = "pipe";
				info.detail = "Stdout is bound to an anonymous pipe owned by its parent process. Use Take Ownership or Ask Agent to Restart.";
			}
			else if (target.startsWith("/dev/pts/") || target.startsWith("/dev/tty"))
			{
				info.mode = "console";
				info.detail = "Attached to a terminal (" ~ target ~ ").";
			}
			else if (target.startsWith("/"))
			{
				info.mode = "file";
				info.filePath = target;
				info.detail = "Process writes stdout to " ~ target;
			}
		}
		catch (Exception)
		{
			info.detail = "Permission denied inspecting /proc/" ~ pid.to!string ~ "/fd/1.";
		}
		return info;
	}

	int runPeekConsole(int pid, int tailLines)
	{
		return 1;
	}
}

/// Hidden internal CLI entry point: `rundock _peek-console --pid <pid> [--tail <N>]`.
int runPeekConsoleCli(string[] args)
{
	int pid = 0;
	int tailLines = 200;
	for (size_t i = 0; i < args.length; i++)
	{
		if (args[i] == "--pid" && i + 1 < args.length)
		{
			try
				pid = args[++i].to!int;
			catch (Exception)
				return 2;
		}
		else if (args[i].startsWith("--pid="))
		{
			try
				pid = args[i][6 .. $].to!int;
			catch (Exception)
				return 2;
		}
		else if (args[i] == "--tail" && i + 1 < args.length)
		{
			try
				tailLines = args[++i].to!int;
			catch (Exception)
				return 2;
		}
		else if (args[i].startsWith("--tail="))
		{
			try
				tailLines = args[i][7 .. $].to!int;
			catch (Exception)
				return 2;
		}
	}
	return runPeekConsole(pid, tailLines);
}

/// Invoke `rundock _peek-console` as a short-lived hidden child process so the
/// engine itself never calls `FreeConsole()`/`AttachConsole()`.
string peekConsoleViaHelper(string exePath, int pid, long tail)
{
	import std.file : exists;
	import std.process : Config, execute;

	if (!exePath.length || pid <= 0 || !exists(exePath))
		return "";
	try
	{
		auto res = execute(
			[exePath, "_peek-console", "--pid", pid.to!string, "--tail", (tail > 0 ? tail : 200).to!string],
			null,
			Config.suppressConsole);
		if (res.status == 0)
			return res.output;
	}
	catch (Exception)
	{
	}
	return "";
}

unittest
{
	assert(normalizeFinalPath(`\\?\Z:\code\app.log`) == `Z:\code\app.log`);
	assert(normalizeFinalPath(`\\?\UNC\srv\share\app.log`) == `\\srv\share\app.log`);
	assert(normalizeFinalPath(`/tmp/app.log`) == `/tmp/app.log`);

	version (Windows)
	{
		import std.file : exists, remove, tempDir;
		import std.path : buildPath;
		import std.process : Config, kill, pipeProcess, Redirect, spawnProcess, wait;
		import std.stdio : File;
		import std.utf : toUTF16z, toUTF8;
		import core.thread : Thread;
		import core.time : msecs;
		import core.sys.windows.winbase : GetLongPathNameW;
		import rundock.engine.identity : samePath;

		import std.exception : collectException;

		// GitHub Windows runners expose TEMP as an 8.3 path (RUNNER~1) while
		// GetFinalPathNameByHandleW returns the long name, so compare expanded paths.
		string expandLongPath(string p)
		{
			auto w = toUTF16z(p);
			wchar[1024] buf;
			auto n = GetLongPathNameW(w, buf.ptr, cast(uint) buf.length);
			if (n == 0 || n >= buf.length)
				return p;
			return toUTF8(buf[0 .. n]);
		}

		// 1. Real child process with stdout redirected to a disk file (no internal >nul override!).
		auto logFile = buildPath(tempDir(), "rundock-extlog-test-" ~ to!string(nowMsTest()) ~ ".log");
		auto fOut = File(logFile, "w");
		auto pidFile = spawnProcess(
			["ping.exe", "-n", "6", "127.0.0.1"],
			File("NUL", "r"),
			fOut,
			File("NUL", "w"),
			null,
			Config.suppressConsole);
		try
		{
			Thread.sleep(200.msecs);
			auto fileInfo = probeExternalStdout(pidFile.processID);
			assert(fileInfo.mode == "file", "Expected mode=file, got: " ~ fileInfo.mode ~ " (" ~ fileInfo.detail ~ ")");
			assert(samePath(expandLongPath(fileInfo.filePath), expandLongPath(logFile)),
				"Expected filePath " ~ logFile ~ ", got: " ~ fileInfo.filePath);
		}
		finally
		{
			collectException(kill(pidFile));
			collectException(wait(pidFile));
			collectException(fOut.close());
			if (exists(logFile))
				collectException(remove(logFile));
		}

		// 2. Real child process with stdout bound to an anonymous pipe.
		auto pipes = pipeProcess(
			["ping.exe", "-n", "6", "127.0.0.1"],
			Redirect.stdout | Redirect.stderr,
			null,
			Config.suppressConsole);
		try
		{
			Thread.sleep(200.msecs);
			auto pipeInfo = probeExternalStdout(pipes.pid.processID);
			assert(pipeInfo.mode == "pipe", "Expected mode=pipe, got: " ~ pipeInfo.mode ~ " (" ~ pipeInfo.detail ~ ")");
		}
		finally
		{
			collectException(kill(pipes.pid));
			collectException(wait(pipes.pid));
		}
	}
}

private long nowMsTest()
{
	import std.datetime.systime : Clock;

	return Clock.currTime.toUnixTime!long * 1000;
}
