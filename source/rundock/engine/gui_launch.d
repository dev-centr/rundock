/// Fast, defensive, singleton-safe auto-launch of `rundock-desktop` when the
/// headless engine registers new cards or discoveries.
module rundock.engine.gui_launch;

import core.time : Duration, MonoTime, seconds;
import std.conv : to;
import std.file : exists;
import std.path : buildPath, dirName;
import std.process : environment;
import std.string : toLower;

/// Named kernel event owned by the primary `rundock-desktop` instance on Windows.
enum DESKTOP_WAKE_EVENT = "Local\\RundockDesktopWake";

private bool isTruthy(string v) @safe pure
{
	auto s = v.toLower();
	return s == "1" || s == "true" || s == "yes";
}

private bool isFalsy(string v) @safe pure
{
	auto s = v.toLower();
	return s == "0" || s == "false" || s == "no";
}

/// False when GUI auto-launch is disabled via `RUNDOCK_NO_GUI`,
/// `RUNDOCK_AUTO_LAUNCH_GUI`, or a non-empty `CI` variable.
bool guiAutoLaunchEnabled()
{
	auto noGui = environment.get("RUNDOCK_NO_GUI", "");
	if (isTruthy(noGui))
		return false;
	auto autoLaunch = environment.get("RUNDOCK_AUTO_LAUNCH_GUI", "");
	if (autoLaunch.length && isFalsy(autoLaunch))
		return false;
	auto ci = environment.get("CI", "");
	if (ci.length && !isFalsy(ci))
		return false;
	return true;
}

/// True for registry events that warrant surfacing the desktop GUI.
bool shouldLaunchGuiForEvent(string eventType) @safe pure nothrow
{
	switch (eventType)
	{
		case "card.added":
		case "card.discovered":
		case "discovery.pending":
			return true;
		default:
			return false;
	}
}

version (Windows)
{
	import core.sys.windows.windef : HANDLE, DWORD, BOOL, FALSE, TRUE, HRESULT;
	import core.sys.windows.winbase : CloseHandle, GetLastError, GetModuleHandleW,
		LoadLibraryW, GetProcAddress, CreateProcessW, WaitForSingleObject,
		STARTUPINFOW, PROCESS_INFORMATION, CREATE_NEW_PROCESS_GROUP,
		CREATE_UNICODE_ENVIRONMENT;
	import std.utf : toUTF16z;

	extern (Windows) private HANDLE OpenEventW(DWORD dwDesiredAccess, BOOL bInheritHandle,
		const(wchar)* lpName) nothrow @nogc;

	private enum DWORD SYNCHRONIZE_ = 0x00100000;
	private enum DWORD ERROR_ACCESS_DENIED_ = 5;
	private enum DWORD WAIT_TIMEOUT_ = 258;
	private enum DWORD CREATE_BREAKAWAY_FROM_JOB_ = 0x01000000;
	private enum int QUNS_BUSY_ = 2;
	private enum int QUNS_RUNNING_D3D_FULL_SCREEN_ = 3;
	private enum int QUNS_PRESENTATION_MODE_ = 4;

	/// O(1) kernel check for a named Win32 event object.
	/// Returns `true` if present OR if `ERROR_ACCESS_DENIED` (fail-closed singleton).
	bool isNamedEventPresent(string eventName)
	{
		auto h = OpenEventW(SYNCHRONIZE_, FALSE, eventName.toUTF16z);
		if (h !is null)
		{
			CloseHandle(h);
			return true;
		}
		return GetLastError() == ERROR_ACCESS_DENIED_;
	}

	/// True when `rundock-desktop` already owns its single-instance wake event.
	bool isDesktopGuiRunning()
	{
		return isNamedEventPresent(DESKTOP_WAKE_EVENT);
	}

	/// True when Windows reports a busy/fullscreen/presentation app in front.
	bool isFullscreenActive()
	{
		alias Fn = extern (Windows) HRESULT function(int*) nothrow @nogc;
		auto mod = GetModuleHandleW("shell32.dll"w.ptr);
		if (mod is null)
			mod = LoadLibraryW("shell32.dll"w.ptr);
		if (mod is null)
			return false;
		auto proc = cast(Fn) GetProcAddress(mod, "SHQueryUserNotificationState");
		if (proc is null)
			return false;
		int state = 0;
		if (proc(&state) != 0)
			return false;
		return state == QUNS_BUSY_
			|| state == QUNS_RUNNING_D3D_FULL_SCREEN_
			|| state == QUNS_PRESENTATION_MODE_;
	}
}
else
{
	import std.process : Pid, spawnProcess, tryWait, Config;
	import std.stdio : File;

	bool isDesktopGuiRunning()
	{
		return false;
	}

	bool isFullscreenActive()
	{
		return false;
	}
}

/// Locate the `rundock-desktop` executable relative to `engineExePath` or standard install dirs.
string resolveDesktopGuiExe(string engineExePath)
{
	auto envOverride = environment.get("RUNDOCK_GUI_EXE", "");
	if (envOverride.length)
		return exists(envOverride) ? envOverride : "";

	version (Windows)
	{
		string[] candidates;
		if (engineExePath.length)
		{
			auto engDir = dirName(engineExePath);
			auto parentDir = dirName(engDir);
			candidates ~= buildPath(parentDir, "rundock-desktop.exe");
			candidates ~= buildPath(engDir, "rundock-desktop.exe");
		}
		auto localAppData = environment.get("LOCALAPPDATA", "");
		if (localAppData.length)
			candidates ~= buildPath(localAppData, "Rundock", "rundock-desktop.exe");
		auto programFiles = environment.get("ProgramFiles", "");
		if (programFiles.length)
			candidates ~= buildPath(programFiles, "Rundock", "rundock-desktop.exe");
	}
	else
	{
		string[] candidates;
		if (engineExePath.length)
		{
			auto engDir = dirName(engineExePath);
			auto parentDir = dirName(engDir);
			candidates ~= buildPath(parentDir, "rundock-desktop");
			candidates ~= buildPath(engDir, "rundock-desktop");
		}
	}

	foreach (c; candidates)
		if (c.length && exists(c))
			return c;
	return "";
}

/// Engine-side singleton guard + cooldown wrapper around spawning `rundock-desktop`.
struct GuiAutoLauncher
{
	@disable this(this);
	string engineExePath;
	string stateDir;
	MonoTime lastAttempt;
	bool hasAttempted;
	Duration cooldown = 15.seconds;
	bool loggedMissing;

	version (Windows)
	{
		private HANDLE childProcess = null;
	}
	else
	{
		private Pid childPid = null;
	}

	this(string engineExePath, string stateDir, Duration cooldown = 15.seconds)
	{
		this.engineExePath = engineExePath;
		this.stateDir = stateDir;
		this.cooldown = cooldown;
	}

	~this()
	{
		version (Windows)
		{
			if (childProcess !is null)
			{
				CloseHandle(childProcess);
				childProcess = null;
			}
		}
	}

	private bool childStillAlive()
	{
		version (Windows)
		{
			if (childProcess is null)
				return false;
			if (WaitForSingleObject(childProcess, 0) == WAIT_TIMEOUT_)
				return true;
			CloseHandle(childProcess);
			childProcess = null;
			return false;
		}
		else
		{
			if (childPid is null)
				return false;
			auto res = tryWait(childPid);
			if (!res.terminated)
				return true;
			childPid = null;
			return false;
		}
	}

	/// Launch `rundock-desktop` if it is not already running, honoring opt-outs,
	/// fullscreen state, live child tracking, and the cooldown window.
	bool ensureLaunched(string reason, void delegate(string) logFn)
	{
		if (!guiAutoLaunchEnabled())
			return false;
		if (isDesktopGuiRunning())
			return false;
		if (childStillAlive())
			return false;
		auto now = MonoTime.currTime;
		if (hasAttempted && (now - lastAttempt) < cooldown)
			return false;

		auto exe = resolveDesktopGuiExe(engineExePath);
		if (!exe.length)
		{
			hasAttempted = true;
			lastAttempt = now;
			if (!loggedMissing)
			{
				loggedMissing = true;
				if (logFn !is null)
					logFn("gui auto-launch skipped: rundock-desktop not found");
			}
			return false;
		}

		hasAttempted = true;
		lastAttempt = now;
		auto arg = isFullscreenActive() ? "--background" : "--notice";

		version (Windows)
		{
			import std.utf : toUTF16;
			auto cmd = `"` ~ exe ~ `" ` ~ arg ~ "\0";
			wchar[] cmdW = cmd.toUTF16.dup;
			STARTUPINFOW si;
			si.cb = STARTUPINFOW.sizeof;
			PROCESS_INFORMATION pi;
			DWORD baseFlags = CREATE_NEW_PROCESS_GROUP | CREATE_UNICODE_ENVIRONMENT;
			auto ok = CreateProcessW(null, cmdW.ptr, null, null, FALSE,
				baseFlags | CREATE_BREAKAWAY_FROM_JOB_, null, null, &si, &pi);
			if (!ok)
				ok = CreateProcessW(null, cmdW.ptr, null, null, FALSE,
					baseFlags, null, null, &si, &pi);
			if (!ok)
			{
				if (logFn !is null)
					logFn("gui auto-launch failed: CreateProcessW error "
						~ GetLastError().to!string ~ " for " ~ exe);
				return false;
			}
			CloseHandle(pi.hThread);
			childProcess = pi.hProcess;
			if (logFn !is null)
				logFn("gui auto-launch: started " ~ exe ~ " " ~ arg
					~ " (" ~ reason ~ ", pid " ~ pi.dwProcessId.to!string ~ ")");
			return true;
		}
		else
		{
			try
			{
				auto devnull = File("/dev/null", "r+");
				childPid = spawnProcess([exe, arg], devnull, devnull, devnull, null, Config.detached);
				if (logFn !is null)
					logFn("gui auto-launch: started " ~ exe ~ " " ~ arg
						~ " (" ~ reason ~ ", pid " ~ childPid.processID.to!string ~ ")");
				return true;
			}
			catch (Exception e)
			{
				if (logFn !is null)
					logFn("gui auto-launch failed: " ~ e.msg);
				return false;
			}
		}
	}
}

unittest
{
	import std.file : remove, tempDir, write;
	import std.process : thisProcessID;

	assert(shouldLaunchGuiForEvent("card.added"));
	assert(shouldLaunchGuiForEvent("card.discovered"));
	assert(shouldLaunchGuiForEvent("discovery.pending"));
	assert(!shouldLaunchGuiForEvent("card.state"));
	assert(!shouldLaunchGuiForEvent("engine.started"));
	assert(!shouldLaunchGuiForEvent("run.finished"));
	assert(!shouldLaunchGuiForEvent("card.archived"));

	void saveAndClear(string name, out string prev, out bool had)
	{
		had = environment.get(name, null) !is null;
		prev = environment.get(name, "");
		environment.remove(name);
	}
	void restore(string name, string prev, bool had)
	{
		if (had)
			environment[name] = prev;
		else
			environment.remove(name);
	}

	string pNoGui, pAuto, pCi, pExe;
	bool hNoGui, hAuto, hCi, hExe;
	saveAndClear("RUNDOCK_NO_GUI", pNoGui, hNoGui);
	saveAndClear("RUNDOCK_AUTO_LAUNCH_GUI", pAuto, hAuto);
	saveAndClear("CI", pCi, hCi);
	saveAndClear("RUNDOCK_GUI_EXE", pExe, hExe);
	scope (exit)
	{
		restore("RUNDOCK_NO_GUI", pNoGui, hNoGui);
		restore("RUNDOCK_AUTO_LAUNCH_GUI", pAuto, hAuto);
		restore("CI", pCi, hCi);
		restore("RUNDOCK_GUI_EXE", pExe, hExe);
	}

	assert(guiAutoLaunchEnabled());
	environment["RUNDOCK_NO_GUI"] = "1";
	assert(!guiAutoLaunchEnabled());
	environment.remove("RUNDOCK_NO_GUI");

	environment["RUNDOCK_AUTO_LAUNCH_GUI"] = "0";
	assert(!guiAutoLaunchEnabled());
	environment.remove("RUNDOCK_AUTO_LAUNCH_GUI");

	environment["CI"] = "true";
	assert(!guiAutoLaunchEnabled());
	environment.remove("CI");
	assert(guiAutoLaunchEnabled());

	auto fakeExe = buildPath(tempDir(), "rundock-gui-ut-" ~ thisProcessID.to!string ~ ".exe");
	write(fakeExe, "stub");
	import std.exception : collectException;
	scope (exit)
		collectException(remove(fakeExe));
	environment["RUNDOCK_GUI_EXE"] = fakeExe;
	assert(resolveDesktopGuiExe("") == fakeExe);
	environment["RUNDOCK_GUI_EXE"] = fakeExe ~ ".missing";
	assert(resolveDesktopGuiExe("") == "");

	version (Windows)
	{
		import core.sys.windows.winbase : CreateEventW;

		auto evName = "Local\\RundockGuiLaunchTest-" ~ thisProcessID.to!string;
		assert(!isNamedEventPresent(evName));
		auto h = CreateEventW(null, FALSE, FALSE, evName.toUTF16z);
		assert(h !is null);
		assert(isNamedEventPresent(evName));
		CloseHandle(h);
		assert(!isNamedEventPresent(evName));
	}
}
