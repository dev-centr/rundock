/// Shared constants and helpers for the Rundock v1 local API.
///
/// Both the engine and every client import this module, so the pipe name,
/// socket path, HTTP port, and state directory are computed in one place.
module rundock.client.protocol;

import std.path : buildPath;
import std.process : environment;
import std.string : strip;

/// API generation. Breaking changes ship as v2 side by side.
enum int apiVersion = 1;

/// Package and CLI version, read from the repo-root `VERSION` file at compile time.
enum string rundockVersion = import("VERSION").strip;

/// Schema id stamped on cards and events.
enum string cardSchema = "rundock/1";

/// Default loopback HTTP + SSE port (next to hive-watch 17356, wait-hub 17357, plan-stack 17358).
enum ushort defaultHttpPort = 17360;

/// Required header on mutating HTTP requests (DNS-rebinding / CSRF guard).
enum string clientHeader = "X-Rundock-Client";

/// Card kinds.
enum Kind : string
{
	server = "server",
	folderServer = "folder-server",
	gui = "gui",
	cliRun = "cli-run",
}

/// Returns true when `k` is one of the four card kinds.
bool isKind(string k) pure nothrow @safe
{
	return k == Kind.server || k == Kind.folderServer || k == Kind.gui || k == Kind.cliRun;
}

/// Id space for a kind: `server N`, `app N`, or `run N` (SM-5).
string idSpaceFor(string kind) pure nothrow @safe
{
	switch (kind)
	{
	case Kind.gui:
		return "app";
	case Kind.cliRun:
		return "run";
	default:
		return "server";
	}
}

/// Per-user state directory. `RUNDOCK_STATE_DIR` overrides it (tests, portable installs).
string stateDir()
{
	auto o = environment.get("RUNDOCK_STATE_DIR", "");
	if (o.length)
		return o;
	version (Windows)
	{
		auto base = environment.get("LOCALAPPDATA", "");
		if (!base.length)
			base = buildPath(environment.get("USERPROFILE", "."), "AppData", "Local");
		return buildPath(base, "DevCentr", "Rundock");
	}
	else
	{
		auto xdg = environment.get("XDG_STATE_HOME", "");
		if (xdg.length)
			return buildPath(xdg, "rundock");
		return buildPath(environment.get("HOME", "."), ".local", "state", "rundock");
	}
}

/// Local IPC address: a named pipe on Windows, a Unix domain socket elsewhere.
/// `RUNDOCK_PIPE` overrides it.
string ipcAddress()
{
	auto o = environment.get("RUNDOCK_PIPE", "");
	version (Windows)
	{
		if (o.length)
			return o.length > 2 && o[0 .. 2] == `\\` ? o : `\\.\pipe\` ~ o;
		auto user = sanitize(environment.get("USERNAME", "user"));
		return `\\.\pipe\rundock-v1-` ~ user;
	}
	else
	{
		if (o.length)
			return o;
		auto rt = environment.get("XDG_RUNTIME_DIR", "");
		if (rt.length)
			return buildPath(rt, "rundock-v1.sock");
		return buildPath(stateDir(), "rundock-v1.sock");
	}
}

/// Loopback HTTP port. `RUNDOCK_HTTP_PORT` overrides it; `0` disables HTTP.
ushort httpPort()
{
	import std.conv : to;

	auto o = environment.get("RUNDOCK_HTTP_PORT", "");
	if (o.length)
	{
		try
			return o.to!ushort;
		catch (Exception)
		{
		}
	}
	return defaultHttpPort;
}

/// Lower-case and replace anything outside `[a-z0-9._-]` with `-`.
string sanitize(string s) pure @safe
{
	import std.ascii : isAlphaNum, toLower;

	char[] o;
	foreach (char c; s)
	{
		if (isAlphaNum(c) || c == '.' || c == '_' || c == '-')
			o ~= toLower(c);
		else
			o ~= '-';
	}
	return o.length ? o.idup : "_";
}

unittest
{
	assert(sanitize("Fix/Nav Bar") == "fix-nav-bar");
	assert(idSpaceFor("cli-run") == "run");
	assert(idSpaceFor("folder-server") == "server");
	assert(isKind("gui") && !isKind("daemon"));
	assert(rundockVersion.length >= 5);
	assert(rundockVersion[0] >= '0' && rundockVersion[0] <= '9');
}
