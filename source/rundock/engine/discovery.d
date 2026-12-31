/// Declarative, profile-driven discovery of externally launched local services.
///
/// Loads heuristic rules from embedded `profiles/process-discovery.sdl`,
/// optional `<stateDir>/profiles/*.sdl`, and persisted user decisions in
/// `<stateDir>/discovery-rules.sdl`.
///
/// On Windows, enumerates listening TCP sockets with `GetExtendedTcpTable`
/// (zero admin privileges) and interrogates same-user processes via
/// `QueryFullProcessImageNameW`, `GetProcessTimes`, and PEB `ReadProcessMemory`
/// (`CurrentDirectory` + `CommandLine`).
module rundock.engine.discovery;

import core.sync.mutex : Mutex;
import std.algorithm.searching : canFind, endsWith, startsWith;
import std.algorithm.sorting : sort;
import std.array : array, join, replace, split;
import std.conv : to;
import std.file : dirEntries, exists, isDir, isFile, mkdirRecurse, readText, SpanMode, write;
import std.json;
import std.path : baseName, buildNormalizedPath, buildPath, extension, stripExtension;
import std.process : environment, thisProcessID;
import std.string : indexOf, lastIndexOf, strip, toLower;

import sdlang;

import rundock.engine.identity : normPath;
import rundock.engine.model : iso, nowMs;

private enum string embeddedDiscoverySdl = import("profiles/process-discovery.sdl");

// ---------------------------------------------------------------------------
// Declarative rule model
// ---------------------------------------------------------------------------

struct DiscoveryRuleEntry
{
	string action; /// "include" | "exclude"
	string path; /// raw path as configured (may contain %ENVVAR%)
	string expandedPath; /// normalized expanded path for matching
	string source; /// "bundled" | "user" | filename
}

struct DiscoveryConfig
{
	int pollIntervalSec = 3;
	int bootGraceSec = 90;
	int minPort = 80;
	int maxPort = 65535;
	bool listenServers = true;
	bool listenBinaries = false;
	DiscoveryRuleEntry[] pathRules;
	string[] excludeExes;
	string[] excludeBinaryExes;
	ushort[] excludePorts;
	string[string] runtimeLabels;
}

/// Persisted user preferences stored in `<stateDir>/discovery-rules.sdl`.
struct UserDiscoveryPrefs
{
	bool hasListenServers;
	bool listenServers = true;
	bool hasListenBinaries;
	bool listenBinaries = false;
	DiscoveryRuleEntry[] pathRules;
}

/// One detected listening process outside known no-fly zones & include paths,
/// awaiting the user's Include / Exclude folder-prefix decision.
struct PendingDiscovery
{
	string id; /// stable key `<normCwd>|<exeName>`
	int pid;
	ulong processCreateTime;
	ushort port;
	string url;
	string exePath;
	string exeName;
	string cwd;
	string[] command;
	string commandLine;
	string[] pathSegments; /// conjoined folder-prefix breadcrumb segments
	long detectedAt;

	JSONValue toJson() const
	{
		JSONValue o = JSONValue.emptyObject;
		o["id"] = id;
		o["pid"] = pid;
		o["port"] = port;
		o["url"] = url;
		o["exePath"] = exePath;
		o["exeName"] = exeName;
		o["cwd"] = cwd;
		JSONValue[] cmdArr;
		foreach (c; command)
			cmdArr ~= JSONValue(c);
		o["command"] = JSONValue(cmdArr);
		o["commandLine"] = commandLine;
		JSONValue[] segArr;
		foreach (s; pathSegments)
			segArr ~= JSONValue(s);
		o["pathSegments"] = JSONValue(segArr);
		o["detectedAt"] = iso(detectedAt);
		return o;
	}
}

/// Raw interrogated listening process snapshot.
struct ObservedProcess
{
	int pid;
	int parentPid;
	ulong processCreateTime;
	long processStartEpochMs;
	ushort port;
	bool isBinary; /// true for non-listening binary runs (port == 0); false for TCP servers
	bool hasWindow; /// true when process has a visible top-level window (adopts as Kind.gui vs Kind.cliRun)
	string exePath;
	string exeName;
	string cwd;
	string commandLine;
	string[] command;
	string starterExePath;
	string starterName;
	string starterHarness;
	string starterChatId;
}

enum PathVerdict : ubyte
{
	unknown,
	included,
	excluded,
}

// ---------------------------------------------------------------------------
// Environment expansion, path normalization, and rule evaluation
// ---------------------------------------------------------------------------

/// Expand `%VAR%` environment placeholders on Windows (or any platform).
string expandEnvTokens(string raw)
{
	if (!raw.length || !raw.canFind('%'))
		return raw;
	string out_;
	size_t i = 0;
	while (i < raw.length)
	{
		if (raw[i] == '%')
		{
			auto end = raw.indexOf('%', i + 1);
			if (end > cast(ptrdiff_t) i + 1)
			{
				auto key = raw[i + 1 .. cast(size_t) end];
				auto val = environment.get(key, "");
				if (val.length)
				{
					out_ ~= val;
					i = cast(size_t) end + 1;
					continue;
				}
			}
		}
		out_ ~= raw[i++];
	}
	return out_;
}

private string canonicalForMatch(string p)
{
	if (!p.length)
		return "";
	auto s = p.strip.replace("\\", "/");
	while (s.length > 1 && s[$ - 1] == '/' && !(s.length == 3 && s[1] == ':'))
		s = s[0 .. $ - 1];
	version (Windows)
		return s.toLower;
	else
		return s;
}

/// True when `target` equals `prefix` or is a descendant directory/file of `prefix`.
bool pathMatchesPrefix(string target, string prefix)
{
	auto t = canonicalForMatch(target);
	auto p = canonicalForMatch(prefix);
	if (!t.length || !p.length)
		return false;
	if (t == p)
		return true;
	if (p.endsWith("/"))
		return t.startsWith(p);
	return t.startsWith(p ~ "/");
}

/// Parent directory, accepting both separators so Windows paths match in tests
/// on every OS. A drive root stays `C:/`. A bare file name has no parent.
private string parentDir(string path)
{
	auto norm = path.replace("\\", "/");
	while (norm.length > 1 && norm[$ - 1] == '/' && !(norm.length == 3 && norm[1] == ':'))
		norm = norm[0 .. $ - 1];
	auto slash = norm.lastIndexOf('/');
	if (slash < 0)
		return "";
	if (slash == 0)
		return "/";
	auto parent = norm[0 .. slash];
	if (parent.length == 2 && parent[1] == ':')
		return parent ~ "/";
	return parent;
}

/// Folder the detection dialog should split into clickable prefixes.
///
/// Services often leave the working directory at a drive root (`C:\`) while the
/// binary lives several folders down. Segmenting only that working directory
/// offers `C:` as the only choice. When the working directory is a drive root
/// or the filesystem root, offer the executable's directory so the user can
/// ignore `C:\Tools\Foo` without ignoring the whole drive. A real project
/// folder keeps its own segments, even when the binary lives inside it.
string discoveryPromptPath(string exePath, string cwd)
{
	auto exeDir = exePath.length ? parentDir(exePath) : "";
	if (!exeDir.length)
		return cwd;
	if (!cwd.length)
		return exeDir;
	if (splitPathSegments(cwd).length > 1)
		return cwd;
	if (pathMatchesPrefix(exeDir, cwd) && canonicalForMatch(exeDir) != canonicalForMatch(cwd))
		return exeDir;
	return cwd;
}

/// Split a filesystem path into ordered breadcrumb segments for prefix selection.
/// E.g. `Z:\code\github.com\dev-centr\rundock` -> `["Z:", "code", "github.com", "dev-centr", "rundock"]`.
string[] splitPathSegments(string rawPath)
{
	string[] segs;
	auto p = rawPath.strip.replace("\\", "/");
	if (!p.length)
		return segs;
	if (p.startsWith("/"))
	{
		segs ~= "/";
		p = p[1 .. $];
	}
	foreach (part; p.split("/"))
	{
		if (part.length)
			segs ~= part;
	}
	return segs;
}

/// Exe leaf for rule matching. Accepts both separators so Windows paths in
/// profiles and tests still match when the suite runs on another OS.
private string exeFileName(string exePath)
{
	auto norm = exePath.replace("\\", "/");
	auto slash = norm.lastIndexOf('/');
	auto leaf = slash >= 0 ? norm[slash + 1 .. $] : norm;
	return leaf.toLower;
}

/// Evaluate `exePath` and `cwd` against `cfg` using longest-prefix-wins semantics.
PathVerdict evaluateDiscoveryPath(const DiscoveryConfig cfg, string exePath, string cwd, ushort port)
{
	if (port < cfg.minPort || port > cfg.maxPort)
		return PathVerdict.excluded;
	if (cfg.excludePorts.canFind(port))
		return PathVerdict.excluded;

	auto exeBase = exeFileName(exePath);
	foreach (ex; cfg.excludeExes)
		if (ex.toLower == exeBase)
			return PathVerdict.excluded;

	// Longest matching prefix across cwd (preferred) and exePath (for no-fly system binaries).
	string bestAction;
	size_t bestLen = 0;

	void checkTarget(string target, bool allowInclude)
	{
		if (!target.length)
			return;
		foreach (r; cfg.pathRules)
		{
			if (!allowInclude && r.action == "include")
				continue;
			if (!r.expandedPath.length)
				continue;
			if (pathMatchesPrefix(target, r.expandedPath))
			{
				auto len = canonicalForMatch(r.expandedPath).length;
				if (len > bestLen || (len == bestLen && r.action == "include"))
				{
					bestLen = len;
					bestAction = r.action;
				}
			}
		}
	}

	// Primary check: the process's working directory (where the project/service lives).
	if (cwd.length)
	{
		checkTarget(cwd, true);
		if (bestAction == "include")
			return PathVerdict.included;
		if (bestAction == "exclude")
			return PathVerdict.excluded;
	}

	// No-fly zones also apply to the binary when the process did not choose a
	// project folder: the working directory is empty, is the install directory,
	// or is only a parent of it (a service whose working directory is `C:\`
	// while the exe is under Program Files). A project folder on another path
	// still wins, so `C:\Program Files\nodejs\node.exe` running in
	// `Z:\code\my-app` stays discoverable.
	auto exeDir = exePath.length ? parentDir(exePath) : "";
	auto cwdCanon = canonicalForMatch(cwd);
	auto exeDirCanon = canonicalForMatch(exeDir);
	if (!cwd.length || cwdCanon == exeDirCanon
			|| (exeDir.length && pathMatchesPrefix(exeDir, cwd)))
	{
		checkTarget(exePath, false);
		if (bestAction == "exclude")
			return PathVerdict.excluded;
	}

	return PathVerdict.unknown;
}

private bool isExcludedBinarySubpath(string exePath)
{
	foreach (seg; splitPathSegments(exePath))
	{
		switch (seg.toLower)
		{
		case "node_modules", ".venv", "venv", ".dub", ".cargo", ".rustup",
				".git", ".pnpm", ".pnpm-store", ".npm", ".cache", ".gradle",
				".m2", ".nuget", "cmakefiles", "__pycache__":
			return true;
		default:
			break;
		}
	}
	return false;
}

private bool isExcludedServerExeName(const DiscoveryConfig cfg, string exePathOrName)
{
	auto exeBase = exeFileName(exePathOrName);
	if (!exeBase.length)
		return true;
	foreach (ex; cfg.excludeExes)
		if (ex.toLower == exeBase)
			return true;
	return false;
}

private bool isExcludedBinaryExeName(const DiscoveryConfig cfg, string exePathOrName)
{
	if (isExcludedServerExeName(cfg, exePathOrName))
		return true;
	auto exeBase = exeFileName(exePathOrName);
	foreach (ex; cfg.excludeBinaryExes)
		if (ex.toLower == exeBase)
			return true;
	return false;
}

private string binaryRulesFingerprint(const DiscoveryConfig cfg)
{
	auto ex = cfg.excludeExes.dup;
	ex.sort();
	auto ebx = cfg.excludeBinaryExes.dup;
	ebx.sort();
	string[] rules;
	rules.reserve(cfg.pathRules.length);
	foreach (r; cfg.pathRules)
		rules ~= r.action ~ ":" ~ canonicalForMatch(r.expandedPath);
	rules.sort();
	return "ex:" ~ ex.join(",") ~ "|ebx:" ~ ebx.join(",") ~ "|r:" ~ rules.join(";");
}

/// Evaluate a non-listening binary process against `cfg`.
/// Only explicitly included paths are adopted; unknown folders never prompt.
PathVerdict evaluateBinaryDiscoveryPath(const DiscoveryConfig cfg, string exePath, string cwd)
{
	if (!exePath.length)
		return PathVerdict.excluded;
	if (isExcludedBinaryExeName(cfg, exePath))
		return PathVerdict.excluded;
	if (isExcludedBinarySubpath(exePath))
		return PathVerdict.excluded;
	if (longestPathRuleAction(cfg.pathRules, exePath) == "exclude")
		return PathVerdict.excluded;
	if (cwd.length && longestPathRuleAction(cfg.pathRules, cwd) == "exclude")
		return PathVerdict.excluded;
	if (longestPathRuleAction(cfg.pathRules, exePath) == "include")
		return PathVerdict.included;
	return PathVerdict.unknown;
}

// ---------------------------------------------------------------------------
// SDLang config loading & saving
// ---------------------------------------------------------------------------

private void parseDiscoverySdl(string sdlText, ref DiscoveryConfig cfg, string source)
{
	Tag root;
	try
		root = parseSource(sdlText, source);
	catch (Exception)
		return;

	void addPathRule(string action, string rawPath)
	{
		auto trimmed = rawPath.strip;
		if (!trimmed.length)
			return;
		auto expanded = expandEnvTokens(trimmed);
		// Skip unresolved %ENVVAR% entries (e.g. Windows vars on POSIX).
		if (expanded.canFind('%'))
			return;
		auto normExp = canonicalForMatch(expanded);
		foreach (ref existing; cfg.pathRules)
		{
			if (canonicalForMatch(existing.expandedPath) == normExp)
			{
				existing.action = action;
				existing.path = trimmed;
				existing.source = source;
				return;
			}
		}
		cfg.pathRules ~= DiscoveryRuleEntry(action, trimmed, expanded, source);
	}

	foreach (t; root.all.tags)
	{
		switch (t.name)
		{
		case "discoverySettings":
			foreach (c; t.all.tags)
			{
				if (!c.values.length)
					continue;
				if (c.name == "listenServers" && c.values[0].convertsTo!bool)
				{
					cfg.listenServers = c.values[0].get!bool;
					continue;
				}
				if (c.name == "listenBinaries" && c.values[0].convertsTo!bool)
				{
					cfg.listenBinaries = c.values[0].get!bool;
					continue;
				}
				int v;
				if (c.values[0].convertsTo!int)
					v = c.values[0].get!int;
				else if (c.values[0].convertsTo!long)
					v = cast(int) c.values[0].get!long;
				else
					continue;
				if (c.name == "pollIntervalSec" && v > 0)
					cfg.pollIntervalSec = v;
				else if (c.name == "bootGraceSec" && v >= 0)
					cfg.bootGraceSec = v;
				else if (c.name == "minPort" && v >= 1)
					cfg.minPort = v;
				else if (c.name == "maxPort" && v >= 1 && v <= 65535)
					cfg.maxPort = v;
			}
			break;
		case "listenServers":
			if (t.values.length && t.values[0].convertsTo!bool)
				cfg.listenServers = t.values[0].get!bool;
			break;
		case "listenBinaries":
			if (t.values.length && t.values[0].convertsTo!bool)
				cfg.listenBinaries = t.values[0].get!bool;
			break;
		case "excludeBinaryExes":
			foreach (c; t.all.tags)
				if (c.name == "exe" && c.values.length && c.values[0].convertsTo!string)
				{
					auto v = c.values[0].get!string.strip;
					if (v.length && !cfg.excludeBinaryExes.canFind(v))
						cfg.excludeBinaryExes ~= v;
				}
			break;
		case "excludeBinaryExe":
			if (t.values.length && t.values[0].convertsTo!string)
			{
				auto v = t.values[0].get!string.strip;
				if (v.length && !cfg.excludeBinaryExes.canFind(v))
					cfg.excludeBinaryExes ~= v;
			}
			break;
		case "excludePaths":
			foreach (c; t.all.tags)
				if (c.name == "path" && c.values.length && c.values[0].convertsTo!string)
					addPathRule("exclude", c.values[0].get!string);
			break;
		case "includePaths":
			foreach (c; t.all.tags)
				if (c.name == "path" && c.values.length && c.values[0].convertsTo!string)
					addPathRule("include", c.values[0].get!string);
			break;
		case "includePath":
			if (t.values.length && t.values[0].convertsTo!string)
				addPathRule("include", t.values[0].get!string);
			break;
		case "excludePath":
			if (t.values.length && t.values[0].convertsTo!string)
				addPathRule("exclude", t.values[0].get!string);
			break;
		case "excludeExes":
			foreach (c; t.all.tags)
				if (c.name == "exe" && c.values.length && c.values[0].convertsTo!string)
				{
					auto v = c.values[0].get!string.strip;
					if (v.length && !cfg.excludeExes.canFind(v))
						cfg.excludeExes ~= v;
				}
			break;
		case "excludeExe":
			if (t.values.length && t.values[0].convertsTo!string)
			{
				auto v = t.values[0].get!string.strip;
				if (v.length && !cfg.excludeExes.canFind(v))
					cfg.excludeExes ~= v;
			}
			break;
		case "excludePorts":
			foreach (c; t.all.tags)
				if (c.name == "port" && c.values.length)
				{
					long p = c.values[0].convertsTo!long ? c.values[0].get!long : 0;
					if (p > 0 && p <= 65535 && !cfg.excludePorts.canFind(cast(ushort) p))
						cfg.excludePorts ~= cast(ushort) p;
				}
			break;
		case "runtimes":
			foreach (c; t.all.tags)
				if (c.name == "runtime" && c.values.length && c.values[0].convertsTo!string)
				{
					auto key = c.values[0].get!string.toLower;
					string lbl = key;
					foreach (a; c.all.attributes)
						if (a.name == "label" && a.value.convertsTo!string)
							lbl = a.value.get!string;
					cfg.runtimeLabels[key] = lbl;
				}
			break;
		default:
			break;
		}
	}
}

/// Path to the user's persisted Include/Exclude discovery rules (`<stateDir>/discovery-rules.sdl`).
string userDiscoveryRulesPath(string stateDir)
{
	return buildPath(stateDir, "discovery-rules.sdl");
}

/// Load full discovery config: embedded defaults + `<stateDir>/profiles/*.sdl` + `<stateDir>/discovery-rules.sdl`.
DiscoveryConfig loadDiscoveryConfig(string stateDir)
{
	DiscoveryConfig cfg;
	parseDiscoverySdl(embeddedDiscoverySdl, cfg, "bundled");

	if (stateDir.length)
	{
		auto profDir = buildPath(stateDir, "profiles");
		if (exists(profDir) && isDir(profDir))
		{
			try
			{
				foreach (e; dirEntries(profDir, SpanMode.shallow))
				{
					if (!e.isFile || extension(e.name).toLower != ".sdl")
						continue;
					parseDiscoverySdl(readText(e.name), cfg, baseName(e.name));
				}
			}
			catch (Exception)
			{
			}
		}
		auto userFile = userDiscoveryRulesPath(stateDir);
		if (exists(userFile) && isFile(userFile))
		{
			try
				parseDiscoverySdl(readText(userFile), cfg, "user");
			catch (Exception)
			{
			}
		}
	}
	return cfg;
}

/// Longest-prefix-wins action for `target` against `rules` ("include", "exclude", or "").
private string longestPathRuleAction(const(DiscoveryRuleEntry)[] rules, string target)
{
	if (!target.length)
		return "";
	string bestAction;
	size_t bestLen = 0;
	foreach (r; rules)
	{
		if (!r.expandedPath.length)
			continue;
		if (pathMatchesPrefix(target, r.expandedPath))
		{
			auto len = canonicalForMatch(r.expandedPath).length;
			if (len > bestLen || (len == bestLen && r.action == "include"))
			{
				bestLen = len;
				bestAction = r.action;
			}
		}
	}
	return bestAction;
}

/// Dynamically merge live Rundock session paths as implicit `include` rules.
/// Persisted user and bundled rules (including ancestor excludes) always take precedence;
/// a dynamic session path must never punch a hole through an excluded folder tree.
void mergeSessionIncludePaths(ref DiscoveryConfig cfg, const(string)[] sessionPaths)
{
	const persistedCount = cfg.pathRules.length;
	foreach (raw; sessionPaths)
	{
		auto trimmed = raw.strip;
		if (!trimmed.length)
			continue;
		auto normExp = canonicalForMatch(trimmed);
		if (!normExp.length)
			continue;
		if (longestPathRuleAction(cfg.pathRules[0 .. persistedCount], trimmed) == "exclude")
			continue;
		bool existsExact;
		foreach (existing; cfg.pathRules)
		{
			if (canonicalForMatch(existing.expandedPath) == normExp)
			{
				existsExact = true;
				break;
			}
		}
		if (!existsExact)
			cfg.pathRules ~= DiscoveryRuleEntry("include", trimmed, trimmed, "session");
	}
}

private string escapeSdlStr(string s)
{
	return s.replace(`\`, `\\`).replace(`"`, `\"`);
}

/// Load user-authored preferences and rules from `<stateDir>/discovery-rules.sdl`.
UserDiscoveryPrefs loadUserDiscoveryPrefs(string stateDir)
{
	UserDiscoveryPrefs prefs;
	auto p = userDiscoveryRulesPath(stateDir);
	if (!stateDir.length || !exists(p) || !isFile(p))
		return prefs;
	string sdlText;
	try
		sdlText = readText(p);
	catch (Exception)
		return prefs;
	Tag root;
	try
		root = parseSource(sdlText, "user");
	catch (Exception)
		return prefs;
	DiscoveryConfig tmp;
	parseDiscoverySdl(sdlText, tmp, "user");
	prefs.pathRules = tmp.pathRules;
	foreach (t; root.all.tags)
	{
		if (t.name == "listenServers" && t.values.length && t.values[0].convertsTo!bool)
		{
			prefs.hasListenServers = true;
			prefs.listenServers = t.values[0].get!bool;
		}
		else if (t.name == "listenBinaries" && t.values.length && t.values[0].convertsTo!bool)
		{
			prefs.hasListenBinaries = true;
			prefs.listenBinaries = t.values[0].get!bool;
		}
		else if (t.name == "discoverySettings")
		{
			foreach (c; t.all.tags)
			{
				if (c.name == "listenServers" && c.values.length && c.values[0].convertsTo!bool)
				{
					prefs.hasListenServers = true;
					prefs.listenServers = c.values[0].get!bool;
				}
				else if (c.name == "listenBinaries" && c.values.length && c.values[0].convertsTo!bool)
				{
					prefs.hasListenBinaries = true;
					prefs.listenBinaries = c.values[0].get!bool;
				}
			}
		}
	}
	return prefs;
}

/// Save user-authored listen preferences and Include/Exclude path rules to `<stateDir>/discovery-rules.sdl`.
void saveUserDiscoveryPrefs(string stateDir, const UserDiscoveryPrefs prefs)
{
	if (!stateDir.length)
		return;
	mkdirRecurse(stateDir);
	string buf = "// Rundock user process-discovery rules (Include / Exclude folder prefixes).\n";
	if (prefs.hasListenServers)
		buf ~= "listenServers " ~ (prefs.listenServers ? "true" : "false") ~ "\n";
	if (prefs.hasListenBinaries)
		buf ~= "listenBinaries " ~ (prefs.listenBinaries ? "true" : "false") ~ "\n";
	foreach (r; prefs.pathRules)
	{
		auto tag = r.action == "include" ? "includePath" : "excludePath";
		buf ~= tag ~ ` "` ~ escapeSdlStr(r.path) ~ "\"\n";
	}
	write(userDiscoveryRulesPath(stateDir), buf);
}

/// Update persisted listen-mode flags while preserving all user path rules.
UserDiscoveryPrefs updateUserDiscoveryListen(string stateDir, bool hasServers, bool listenServers,
	bool hasBinaries, bool listenBinaries)
{
	auto prefs = loadUserDiscoveryPrefs(stateDir);
	if (hasServers)
	{
		prefs.hasListenServers = true;
		prefs.listenServers = listenServers;
	}
	if (hasBinaries)
	{
		prefs.hasListenBinaries = true;
		prefs.listenBinaries = listenBinaries;
	}
	saveUserDiscoveryPrefs(stateDir, prefs);
	return prefs;
}

/// Load only the user-authored rules from `<stateDir>/discovery-rules.sdl`.
DiscoveryRuleEntry[] loadUserDiscoveryRules(string stateDir)
{
	return loadUserDiscoveryPrefs(stateDir).pathRules;
}

/// Save user-authored Include/Exclude path rules cleanly to `<stateDir>/discovery-rules.sdl`
/// while preserving persisted listen preferences.
void saveUserDiscoveryRules(string stateDir, const DiscoveryRuleEntry[] rules)
{
	auto prefs = loadUserDiscoveryPrefs(stateDir);
	prefs.pathRules = rules.dup;
	saveUserDiscoveryPrefs(stateDir, prefs);
}

/// Add or update a user Include/Exclude path prefix rule.
DiscoveryRuleEntry[] upsertUserDiscoveryRule(string stateDir, string action, string pathPrefix)
{
	auto prefs = loadUserDiscoveryPrefs(stateDir);
	auto norm = canonicalForMatch(pathPrefix);
	bool updated;
	foreach (ref r; prefs.pathRules)
	{
		if (canonicalForMatch(r.path) == norm)
		{
			r.action = action;
			r.path = pathPrefix;
			r.expandedPath = expandEnvTokens(pathPrefix);
			updated = true;
			break;
		}
	}
	if (!updated)
		prefs.pathRules ~= DiscoveryRuleEntry(action, pathPrefix, expandEnvTokens(pathPrefix), "user");
	saveUserDiscoveryPrefs(stateDir, prefs);
	return prefs.pathRules;
}

/// Remove a user Include/Exclude path prefix rule.
DiscoveryRuleEntry[] removeUserDiscoveryRule(string stateDir, string pathPrefix)
{
	auto prefs = loadUserDiscoveryPrefs(stateDir);
	auto norm = canonicalForMatch(pathPrefix);
	DiscoveryRuleEntry[] kept;
	foreach (r; prefs.pathRules)
		if (canonicalForMatch(r.path) != norm)
			kept ~= r;
	prefs.pathRules = kept;
	saveUserDiscoveryPrefs(stateDir, prefs);
	return kept;
}

// ---------------------------------------------------------------------------
// Command-line tokenizer (for PEB CommandLine -> argv[])
// ---------------------------------------------------------------------------

string[] splitCommandLine(string line)
{
	string[] out_;
	string cur;
	bool inQuote;
	bool has;
	foreach (i, ch; line)
	{
		if (ch == '"')
		{
			inQuote = !inQuote;
			has = true;
		}
		else if (!inQuote && (ch == ' ' || ch == '\t'))
		{
			if (has || cur.length)
				out_ ~= cur;
			cur = "";
			has = false;
		}
		else
		{
			cur ~= ch;
		}
	}
	if (has || cur.length)
		out_ ~= cur;
	return out_;
}

// ---------------------------------------------------------------------------
// Platform TCP listener & process interrogation
// ---------------------------------------------------------------------------

version (Windows)
{
	import core.sys.windows.windef;
	import core.sys.windows.winbase : CloseHandle, FILETIME, GetModuleHandleA, GetProcAddress,
		GetProcessTimes, LoadLibraryA, OpenProcess, ReadProcessMemory;
	import core.sys.windows.winnt : PROCESS_QUERY_INFORMATION, PROCESS_VM_READ;
	import core.sys.windows.tlhelp32 : CreateToolhelp32Snapshot, Process32FirstW, Process32NextW,
		PROCESSENTRY32W, TH32CS_SNAPPROCESS;
	import std.utf : toUTF8;

	private enum : DWORD
	{
		AF_INET_ = 2,
		AF_INET6_ = 23,
		TCP_TABLE_OWNER_PID_LISTENER_ = 3,
		ERROR_INSUFFICIENT_BUFFER_ = 122,
		PROCESS_QUERY_LIMITED_INFORMATION_ = 0x1000,
	}

	private struct MIB_TCPROW_OWNER_PID
	{
		DWORD dwState;
		DWORD dwLocalAddr;
		DWORD dwLocalPort;
		DWORD dwRemoteAddr;
		DWORD dwRemotePort;
		DWORD dwOwningPid;
	}

	private struct MIB_TCP6ROW_OWNER_PID
	{
		ubyte[16] ucLocalAddr;
		DWORD dwLocalScopeId;
		DWORD dwLocalPort;
		ubyte[16] ucRemoteAddr;
		DWORD dwRemoteScopeId;
		DWORD dwRemotePort;
		DWORD dwState;
		DWORD dwOwningPid;
	}

	private struct PROCESS_BASIC_INFORMATION
	{
		void* Reserved1;
		void* PebBaseAddress;
		void* Reserved2_0;
		void* Reserved2_1;
		size_t UniqueProcessId;
		void* Reserved3;
	}

	private struct UNICODE_STRING_64
	{
		ushort Length;
		ushort MaximumLength;
		uint Padding;
		ulong Buffer;
	}

	private alias GetExtendedTcpTableFn = extern (Windows) DWORD function(
		void* pTcpTable, DWORD* pdwSize, BOOL bOrder, ULONG ulAf, int TableClass, ULONG Reserved) nothrow @nogc;
	private alias QueryFullProcessImageNameWFn = extern (Windows) BOOL function(
		HANDLE hProcess, DWORD dwFlags, LPWSTR lpExeName, DWORD* lpdwSize) nothrow @nogc;
	private alias NtQueryInformationProcessFn = extern (Windows) int function(
		HANDLE ProcessHandle, int ProcessInformationClass, void* ProcessInformation,
		ULONG ProcessInformationLength, ULONG* ReturnLength) nothrow @nogc;
	private alias GetTickCount64Fn = extern (Windows) ulong function() nothrow @nogc;
	private alias EnumWindowsProcFn = extern (Windows) BOOL function(HWND hwnd, LPARAM lParam) nothrow;
	private alias EnumWindowsFn = extern (Windows) BOOL function(EnumWindowsProcFn lpEnumFunc, LPARAM lParam) nothrow;
	private alias IsWindowVisibleFn = extern (Windows) BOOL function(HWND hwnd) nothrow @nogc;
	private alias GetWindowTextWFn = extern (Windows) int function(HWND hwnd, LPWSTR lpString, int nMaxCount) nothrow @nogc;
	private alias GetWindowThreadProcessIdFn = extern (Windows) DWORD function(HWND hwnd, DWORD* lpdwProcessId) nothrow @nogc;

	private __gshared bool winApisLoaded;
	private __gshared GetExtendedTcpTableFn fnGetExtendedTcpTable;
	private __gshared QueryFullProcessImageNameWFn fnQueryFullProcessImageNameW;
	private __gshared NtQueryInformationProcessFn fnNtQueryInformationProcess;
	private __gshared GetTickCount64Fn fnGetTickCount64;
	private __gshared EnumWindowsFn fnEnumWindows;
	private __gshared IsWindowVisibleFn fnIsWindowVisible;
	private __gshared GetWindowTextWFn fnGetWindowTextW;
	private __gshared GetWindowThreadProcessIdFn fnGetWindowThreadProcessId;

	private void loadWinApis()
	{
		if (winApisLoaded)
			return;
		winApisLoaded = true;
		auto iph = LoadLibraryA("iphlpapi.dll");
		if (iph !is null)
			fnGetExtendedTcpTable = cast(GetExtendedTcpTableFn) GetProcAddress(iph, "GetExtendedTcpTable");
		auto k32 = GetModuleHandleA("kernel32.dll");
		if (k32 !is null)
		{
			fnQueryFullProcessImageNameW = cast(QueryFullProcessImageNameWFn) GetProcAddress(k32, "QueryFullProcessImageNameW");
			fnGetTickCount64 = cast(GetTickCount64Fn) GetProcAddress(k32, "GetTickCount64");
		}
		auto nt = GetModuleHandleA("ntdll.dll");
		if (nt !is null)
			fnNtQueryInformationProcess = cast(NtQueryInformationProcessFn) GetProcAddress(nt, "NtQueryInformationProcess");
		auto u32 = LoadLibraryA("user32.dll");
		if (u32 !is null)
		{
			fnEnumWindows = cast(EnumWindowsFn) GetProcAddress(u32, "EnumWindows");
			fnIsWindowVisible = cast(IsWindowVisibleFn) GetProcAddress(u32, "IsWindowVisible");
			fnGetWindowTextW = cast(GetWindowTextWFn) GetProcAddress(u32, "GetWindowTextW");
			fnGetWindowThreadProcessId = cast(GetWindowThreadProcessIdFn) GetProcAddress(u32, "GetWindowThreadProcessId");
		}
	}

	private struct ProcEntry
	{
		DWORD ppid;
		string exeName;
	}

	private ProcEntry[DWORD] snapshotProcessMap()
	{
		ProcEntry[DWORD] map;
		auto snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
		if (snap is null || snap == cast(HANDLE) -1)
			return map;
		scope (exit)
			CloseHandle(snap);
		PROCESSENTRY32W pe;
		pe.dwSize = PROCESSENTRY32W.sizeof;
		if (Process32FirstW(snap, &pe))
		{
			do
			{
				size_t len = 0;
				while (len < pe.szExeFile.length && pe.szExeFile[len] != 0)
					len++;
				string name;
				try
					name = toUTF8(pe.szExeFile[0 .. len]);
				catch (Exception)
					name = "";
				map[pe.th32ProcessID] = ProcEntry(pe.th32ParentProcessID, name);
			}
			while (Process32NextW(snap, &pe));
		}
		return map;
	}

	private __gshared string[DWORD]* tlsWindowTitleTarget;

	private extern (Windows) BOOL enumWindowTitleCallback(HWND hwnd, LPARAM lParam) nothrow
	{
		try
		{
			auto target = cast(string[DWORD]*) lParam;
			if (target is null || fnIsWindowVisible is null || fnGetWindowTextW is null || fnGetWindowThreadProcessId is null)
				return TRUE;
			if (!fnIsWindowVisible(hwnd))
				return TRUE;
			wchar[256] buf;
			auto len = fnGetWindowTextW(hwnd, buf.ptr, cast(int) buf.length);
			if (len <= 0)
				return TRUE;
			DWORD pid = 0;
			fnGetWindowThreadProcessId(hwnd, &pid);
			if (pid == 0 || pid in *target)
				return TRUE;
			auto title = toUTF8(buf[0 .. len]).strip;
			if (!title.length || title == "Program Manager")
				return TRUE;
			(*target)[pid] = title;
		}
		catch (Exception)
		{
		}
		return TRUE;
	}

	private string[DWORD] snapshotWindowTitles()
	{
		string[DWORD] titles;
		if (fnEnumWindows is null)
			return titles;
		fnEnumWindows(&enumWindowTitleCallback, cast(LPARAM) &titles);
		return titles;
	}

	private bool isThinWrapperExe(string exeName)
	{
		switch (exeName.toLower)
		{
		case "cmd.exe", "conhost.exe", "powershell.exe", "pwsh.exe", "sh.exe", "bash.exe",
				"node.exe", "pnpm.exe", "npm.exe", "npx.exe", "bun.exe",
				"python.exe", "python3.exe", "uv.exe", "wsl.exe", "openconsole.exe":
			return true;
		default:
			return false;
		}
	}

	private string queryExePathLimited(DWORD pid)
	{
		if (pid <= 4 || fnQueryFullProcessImageNameW is null)
			return "";
		auto h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION_, FALSE, pid);
		if (h is null)
			return "";
		scope (exit)
			CloseHandle(h);
		wchar[1024] buf;
		DWORD len = cast(DWORD) buf.length;
		if (!fnQueryFullProcessImageNameW(h, 0, buf.ptr, &len) || len == 0)
			return "";
		try
			return normPath(toUTF8(buf[0 .. len]));
		catch (Exception)
			return "";
	}

	private void resolveStarterInfo(DWORD startParentPid, const ProcEntry[DWORD] procMap,
		const string[DWORD] winTitles, ref ObservedProcess op)
	{
		if (startParentPid <= 4)
			return;
		DWORD cur = startParentPid;
		DWORD fallbackPid = 0;
		string fallbackExe;
		DWORD chosenPid = 0;
		string chosenName;
		bool[DWORD] visited;

		foreach (_; 0 .. 12)
		{
			if (cur <= 4 || cur in visited)
				break;
			visited[cur] = true;
			auto entry = cur in procMap;
			if (entry is null)
				break;
			if (fallbackPid == 0)
			{
				fallbackPid = cur;
				fallbackExe = entry.exeName;
			}
			auto titlePtr = cur in winTitles;
			auto thin = isThinWrapperExe(entry.exeName);
			if (titlePtr !is null && titlePtr.length && !thin)
			{
				chosenPid = cur;
				chosenName = *titlePtr;
				break;
			}
			if (!thin && chosenPid == 0)
			{
				chosenPid = cur;
				chosenName = stripExtension(entry.exeName);
			}
			cur = entry.ppid;
		}

		if (chosenPid == 0)
		{
			chosenPid = fallbackPid;
			chosenName = fallbackExe.length ? stripExtension(fallbackExe) : "";
		}
		if (chosenPid > 4)
		{
			op.starterExePath = queryExePathLimited(chosenPid);
			if (chosenName.length)
				op.starterName = chosenName;
			else if (op.starterExePath.length)
				op.starterName = stripExtension(baseName(op.starterExePath));
		}
	}

	private void extractHarnessFromEnvBlock(HANDLE hProc, ulong procParams,
		ref string starterHarness, ref string starterChatId)
	{
		static if (size_t.sizeof == 8)
		{
			ulong envPtr = 0;
			size_t rd = 0;
			// RTL_USER_PROCESS_PARAMETERS.Environment at +0x80 on x64 Windows.
			if (!ReadProcessMemory(hProc, cast(const(void)*)(procParams + 0x80), &envPtr, 8, &rd)
					|| rd != 8 || envPtr == 0)
				return;
			// EnvironmentSize at +0x3F0 on Win10/11 x64; cap read strictly to 64 KB.
			ulong envSize = 0;
			if (!ReadProcessMemory(hProc, cast(const(void)*)(procParams + 0x3F0), &envSize, 8, &rd)
					|| rd != 8 || envSize == 0)
				envSize = 32_768;
			if (envSize > 65_536)
				envSize = 65_536;
			auto wlen = cast(size_t)(envSize / 2);
			auto buf = new wchar[wlen];
			if (!ReadProcessMemory(hProc, cast(const(void)*) envPtr, buf.ptr, cast(size_t)(wlen * 2), &rd)
					|| rd < 4)
				return;
			auto actual = rd / 2;
			size_t start = 0;
			while (start < actual)
			{
				size_t end = start;
				while (end < actual && buf[end] != 0)
					end++;
				if (end == start)
					break;
				string entry;
				try
					entry = toUTF8(buf[start .. end]);
				catch (Exception)
				{
					start = end + 1;
					continue;
				}
				start = end + 1;
				auto eq = entry.indexOf('=');
				if (eq <= 0)
					continue;
				auto k = entry[0 .. cast(size_t) eq];
				auto v = entry[cast(size_t) eq + 1 .. $].strip;
				if (!v.length)
					continue;
				switch (k)
				{
				case "ANTIGRAVITY_CONVERSATION_ID":
				case "AGY_CONVERSATION_ID":
					if (!starterHarness.length) starterHarness = "antigravity";
					if (!starterChatId.length) starterChatId = v;
					break;
				case "CURSOR_CHAT_ID":
				case "CURSOR_TRACE_ID":
					if (!starterHarness.length) starterHarness = "cursor";
					if (!starterChatId.length) starterChatId = v;
					break;
				case "CLAUDE_SESSION_ID":
					if (!starterHarness.length) starterHarness = "claude";
					if (!starterChatId.length) starterChatId = v;
					break;
				case "HARNESS_CHAT_ID":
					if (!starterChatId.length) starterChatId = v;
					break;
				case "HARNESS_NAME":
					if (!starterHarness.length) starterHarness = v.toLower;
					break;
				case "RUNDOCK_AS":
					auto colon = v.indexOf(':');
					if (colon > 0 && colon + 1 < cast(ptrdiff_t) v.length)
					{
						if (!starterHarness.length) starterHarness = v[0 .. cast(size_t) colon];
						if (!starterChatId.length) starterChatId = v[cast(size_t) colon + 1 .. $];
					}
					break;
				default:
					break;
				}
			}
		}
	}

	private ushort ntohs16(DWORD rawPort) nothrow @nogc
	{
		auto p = cast(ushort)(rawPort & 0xFFFF);
		return cast(ushort)((p >> 8) | ((p & 0xFF) << 8));
	}

	private string readRemoteUnicodeString(HANDLE hProc, ulong structAddr)
	{
		UNICODE_STRING_64 us;
		size_t readBytes;
		if (!ReadProcessMemory(hProc, cast(const(void)*) structAddr, &us, us.sizeof, &readBytes)
				|| readBytes != us.sizeof || us.Length == 0 || us.Buffer == 0 || us.Length > 32_768)
			return "";
		auto wlen = us.Length / 2;
		auto buf = new wchar[wlen];
		if (!ReadProcessMemory(hProc, cast(const(void)*) us.Buffer, buf.ptr, us.Length, &readBytes)
				|| readBytes < 2)
			return "";
		auto actual = readBytes / 2;
		try
			return toUTF8(buf[0 .. actual]);
		catch (Exception)
			return "";
	}

	/// Approximate OS boot time in Unix epoch milliseconds (used for boot-grace filtering).
	long osBootTimeMs()
	{
		loadWinApis();
		if (fnGetTickCount64 is null)
			return 0;
		auto up = cast(long) fnGetTickCount64();
		auto now = nowMs();
		return now > up ? now - up : 0;
	}

	private struct CachedWinProc
	{
		ulong createTime;
		long startEpochMs;
		int parentPid;
		string exePath;
		string cwd;
		string cmdLine;
		string starterHarness;
		string starterChatId;
		string starterExePath;
		string starterName;
		bool pebProbed;
		bool pebDenied;
		bool binaryPathChecked;
		bool binaryIncluded;
		string binaryRulesFp;
	}

	private __gshared Mutex winProcCacheMtx;
	private __gshared CachedWinProc[DWORD] winProcCache;

	private Mutex getWinProcCacheMtx()
	{
		if (winProcCacheMtx is null)
		{
			synchronized
			{
				if (winProcCacheMtx is null)
					winProcCacheMtx = new Mutex();
			}
		}
		return winProcCacheMtx;
	}

	/// Clear cached Windows process metadata (used on rule changes and in tests).
	void clearDiscoveryProbeCache()
	{
		auto m = getWinProcCacheMtx();
		synchronized (m)
			winProcCache.clear();
	}

	private bool queryProcessCreateTime(HANDLE hProc, out ulong rawCreate, out long startEpochMs)
	{
		FILETIME c, e, k, u;
		if (!GetProcessTimes(hProc, &c, &e, &k, &u))
			return false;
		rawCreate = (cast(ulong) c.dwHighDateTime << 32) | cast(ulong) c.dwLowDateTime;
		enum long winEpochDiff = 116_444_736_000_000_000L; // 1601 -> 1970 in 100ns ticks
		if (cast(long) rawCreate > winEpochDiff)
			startEpochMs = (cast(long) rawCreate - winEpochDiff) / 10_000;
		return true;
	}

	private string queryExePathFromHandle(HANDLE hProc)
	{
		wchar[1024] exeBuf;
		DWORD exeLen = cast(DWORD) exeBuf.length;
		if (!fnQueryFullProcessImageNameW(hProc, 0, exeBuf.ptr, &exeLen) || exeLen == 0)
			return "";
		try
			return normPath(toUTF8(exeBuf[0 .. exeLen]));
		catch (Exception)
			return "";
	}

	private bool populatePebFields(DWORD pid, ref CachedWinProc cp, int fallbackPpid,
		const ProcEntry[DWORD] procMap, scope const(string[DWORD]) delegate() getWinTitles)
	{
		// Open with VM_READ only on cache miss for PEB CWD/CommandLine/env block.
		auto hProc = OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ, FALSE, pid);
		if (hProc is null)
		{
			cp.pebProbed = true;
			cp.pebDenied = true;
			return false;
		}
		scope (exit)
			CloseHandle(hProc);

		if (!cp.exePath.length)
			cp.exePath = queryExePathFromHandle(hProc);
		if (cp.createTime == 0)
			queryProcessCreateTime(hProc, cp.createTime, cp.startEpochMs);

		int parentPid = fallbackPpid;
		string cwd;
		string cmdLine;
		string starterHarness;
		string starterChatId;
		static if (size_t.sizeof == 8)
		{
			if (fnNtQueryInformationProcess !is null)
			{
				PROCESS_BASIC_INFORMATION pbi;
				ULONG retLen;
				if (fnNtQueryInformationProcess(hProc, 0, &pbi, cast(ULONG) pbi.sizeof, &retLen) == 0
						&& pbi.PebBaseAddress !is null)
				{
					auto inherited = cast(int) cast(size_t) pbi.Reserved3;
					if (inherited > 0)
						parentPid = inherited;
					ulong procParams = 0;
					size_t rd;
					auto pebAddr = cast(ulong) pbi.PebBaseAddress;
					// PEB.ProcessParameters is at offset 0x20 on x64 Windows.
					if (ReadProcessMemory(hProc, cast(const(void)*)(pebAddr + 0x20), &procParams, 8, &rd)
							&& rd == 8 && procParams != 0)
					{
						// RTL_USER_PROCESS_PARAMETERS: CurrentDirectory.DosPath at +0x38, CommandLine at +0x70.
						cwd = readRemoteUnicodeString(hProc, procParams + 0x38);
						if (cwd.length)
							cwd = normPath(cwd);
						cmdLine = readRemoteUnicodeString(hProc, procParams + 0x70);
						extractHarnessFromEnvBlock(hProc, procParams, starterHarness, starterChatId);
					}
				}
			}
		}

		cp.parentPid = parentPid;
		cp.cwd = cwd;
		cp.cmdLine = cmdLine;
		cp.starterHarness = starterHarness;
		cp.starterChatId = starterChatId;
		ObservedProcess tmp;
		resolveStarterInfo(parentPid > 0 ? cast(DWORD) parentPid : 0, procMap, getWinTitles(), tmp);
		cp.starterExePath = tmp.starterExePath;
		cp.starterName = tmp.starterName;
		cp.pebProbed = true;
		cp.pebDenied = false;
		return true;
	}

	private ObservedProcess cachedToObserved(DWORD pid, const ref CachedWinProc cp, ushort port, bool isBinary, bool hasWindow)
	{
		ObservedProcess op;
		op.pid = cast(int) pid;
		op.parentPid = cp.parentPid;
		op.processCreateTime = cp.createTime;
		op.processStartEpochMs = cp.startEpochMs;
		op.port = port;
		op.isBinary = isBinary;
		op.hasWindow = hasWindow;
		op.exePath = cp.exePath;
		op.exeName = baseName(cp.exePath);
		op.cwd = cp.cwd;
		op.commandLine = cp.cmdLine;
		string exe = cp.exePath;
		op.command = cp.cmdLine.length ? splitCommandLine(cp.cmdLine) : [exe];
		op.starterHarness = cp.starterHarness;
		op.starterChatId = cp.starterChatId;
		op.starterExePath = cp.starterExePath;
		op.starterName = cp.starterName;
		return op;
	}

	private void pruneWinProcCache(const ProcEntry[DWORD] procMap)
	{
		auto m = getWinProcCacheMtx();
		synchronized (m)
		{
			DWORD[] stale;
			foreach (pid, _; winProcCache)
				if (pid !in procMap)
					stale ~= pid;
			foreach (pid; stale)
				winProcCache.remove(pid);
		}
	}

	private bool lookupCachedWinProc(DWORD pid, ulong createTime, out CachedWinProc cp)
	{
		auto m = getWinProcCacheMtx();
		synchronized (m)
		{
			if (auto p = pid in winProcCache)
			{
				if (p.createTime == createTime)
				{
					cp = *p;
					return true;
				}
			}
		}
		return false;
	}

	private size_t winProcCacheLength()
	{
		auto m = getWinProcCacheMtx();
		synchronized (m)
			return winProcCache.length;
	}

	private void storeCachedWinProc(DWORD pid, CachedWinProc cp)
	{
		auto m = getWinProcCacheMtx();
		synchronized (m)
			winProcCache[pid] = cp;
	}

	private void probeDiscoveredProcessesImpl(const DiscoveryConfig cfg, const bool[int] extraSkipBinaryPids,
		bool scanServers, bool scanBinaries, out ObservedProcess[] servers, out ObservedProcess[] binaries)
	{
		loadWinApis();
		if (fnQueryFullProcessImageNameW is null)
			return;
		if (!scanServers && !scanBinaries)
			return;

		ushort[DWORD] portByPid;
		bool[int] serverPids;
		foreach (k, v; extraSkipBinaryPids)
			serverPids[k] = v;

		if (fnGetExtendedTcpTable !is null && (scanServers || scanBinaries))
		{
			void scanFamily(ULONG af, size_t rowSize)
			{
				DWORD sz = 0;
				auto rc = fnGetExtendedTcpTable(null, &sz, FALSE, af, TCP_TABLE_OWNER_PID_LISTENER_, 0);
				if (rc != ERROR_INSUFFICIENT_BUFFER_ || sz < 4)
					return;
				auto buf = new ubyte[sz + 4096];
				sz = cast(DWORD) buf.length;
				rc = fnGetExtendedTcpTable(buf.ptr, &sz, FALSE, af, TCP_TABLE_OWNER_PID_LISTENER_, 0);
				if (rc != 0)
					return;
				auto count = *cast(DWORD*) buf.ptr;
				auto basePtr = buf.ptr + 4;
				foreach (i; 0 .. count)
				{
					auto off = i * rowSize;
					if (4 + off + rowSize > buf.length)
						break;
					DWORD pid;
					ushort port;
					if (af == AF_INET_)
					{
						auto row = cast(const(MIB_TCPROW_OWNER_PID)*)(basePtr + off);
						pid = row.dwOwningPid;
						port = ntohs16(row.dwLocalPort);
					}
					else
					{
						auto row = cast(const(MIB_TCP6ROW_OWNER_PID)*)(basePtr + off);
						pid = row.dwOwningPid;
						port = ntohs16(row.dwLocalPort);
					}
					if (pid <= 4 || port == 0)
						continue;
					serverPids[cast(int) pid] = true;
					// Prefer the lowest listening port per PID (usually the primary HTTP port).
					if (auto existing = pid in portByPid)
					{
						if (port < *existing)
							*existing = port;
					}
					else
						portByPid[pid] = port;
				}
			}

			scanFamily(AF_INET_, MIB_TCPROW_OWNER_PID.sizeof);
			scanFamily(AF_INET6_, MIB_TCP6ROW_OWNER_PID.sizeof);
		}

		bool procMapLoaded;
		ProcEntry[DWORD] procMap;
		ref ProcEntry[DWORD] getProcMap()
		{
			if (!procMapLoaded)
			{
				procMap = snapshotProcessMap();
				procMapLoaded = true;
			}
			return procMap;
		}
		bool winTitlesLoaded;
		string[DWORD] winTitles;
		const(string[DWORD]) getWinTitles()
		{
			if (!winTitlesLoaded)
			{
				winTitles = snapshotWindowTitles();
				winTitlesLoaded = true;
			}
			return winTitles;
		}

		if (scanServers)
		{
			ObservedProcess[] rawServers;
			foreach (pid, port; portByPid)
			{
				if (port < cfg.minPort || port > cfg.maxPort || cfg.excludePorts.canFind(port))
					continue;

				auto hLim = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION_, FALSE, pid);
				if (hLim is null)
					continue;
				ulong rawCreate;
				long startEpochMs;
				bool haveTime = queryProcessCreateTime(hLim, rawCreate, startEpochMs);
				CachedWinProc cp;
				bool cacheHit = haveTime && lookupCachedWinProc(pid, rawCreate, cp);
				if (cacheHit)
				{
					CloseHandle(hLim);
					if (cp.exePath.length && isExcludedServerExeName(cfg, cp.exePath))
						continue;
					if (cp.pebProbed)
					{
						if (cp.pebDenied || !cp.exePath.length)
							continue;
						rawServers ~= cachedToObserved(pid, cp, port, false, false);
						continue;
					}
				}
				else
				{
					cp.createTime = rawCreate;
					cp.startEpochMs = startEpochMs;
					cp.exePath = queryExePathFromHandle(hLim);
					CloseHandle(hLim);
					if (!cp.exePath.length)
						continue;
					if (isExcludedServerExeName(cfg, cp.exePath))
					{
						if (cp.createTime != 0)
							storeCachedWinProc(pid, cp);
						continue;
					}
				}

				if (!cp.exePath.length || isExcludedServerExeName(cfg, cp.exePath))
					continue;

				int fallbackPpid = cp.parentPid;
				if (auto pe = pid in getProcMap())
					fallbackPpid = cast(int) pe.ppid;
				populatePebFields(pid, cp, fallbackPpid, getProcMap(), &getWinTitles);
				if (cp.createTime != 0)
					storeCachedWinProc(pid, cp);
				if (cp.pebDenied || !cp.exePath.length)
					continue;
				rawServers ~= cachedToObserved(pid, cp, port, false, false);
			}
			servers = collapseChildListeners(rawServers);
		}

		if (scanBinaries)
		{
			const rulesFp = binaryRulesFingerprint(cfg);
			auto selfPid = cast(int) thisProcessID;
			ObservedProcess[] rawBinaries;
			foreach (pid, entry; getProcMap())
			{
				if (pid <= 4 || cast(int) pid == selfPid)
					continue;
				if (cast(int) pid in serverPids)
					continue;
				if (isExcludedBinaryExeName(cfg, entry.exeName))
					continue;

				auto hLim = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION_, FALSE, pid);
				if (hLim is null)
					continue;
				ulong rawCreate;
				long startEpochMs;
				bool haveTime = queryProcessCreateTime(hLim, rawCreate, startEpochMs);
				CachedWinProc cp;
				bool cacheValid = haveTime && lookupCachedWinProc(pid, rawCreate, cp);

				if (cacheValid && cp.binaryPathChecked && cp.binaryRulesFp == rulesFp && !cp.binaryIncluded)
				{
					CloseHandle(hLim);
					continue;
				}
				if (cacheValid && cp.binaryPathChecked && cp.binaryRulesFp == rulesFp && cp.binaryIncluded && cp.pebProbed)
				{
					CloseHandle(hLim);
					if (cp.pebDenied || !cp.exePath.length)
						continue;
					bool hasWin = (pid in getWinTitles()) !is null;
					rawBinaries ~= cachedToObserved(pid, cp, 0, true, hasWin);
					continue;
				}

				if (!cacheValid)
				{
					cp.createTime = rawCreate;
					cp.startEpochMs = startEpochMs;
					cp.parentPid = cast(int) entry.ppid;
				}
				if (!cp.exePath.length)
					cp.exePath = queryExePathFromHandle(hLim);
				CloseHandle(hLim);

				if (!cp.exePath.length || evaluateBinaryDiscoveryPath(cfg, cp.exePath, "") != PathVerdict.included)
				{
					cp.binaryPathChecked = true;
					cp.binaryIncluded = false;
					cp.binaryRulesFp = rulesFp;
					if (cp.createTime != 0)
						storeCachedWinProc(pid, cp);
					continue;
				}

				if (!cp.pebProbed)
					populatePebFields(pid, cp, cast(int) entry.ppid, getProcMap(), &getWinTitles);

				const included = !cp.pebDenied && evaluateBinaryDiscoveryPath(cfg, cp.exePath, cp.cwd) == PathVerdict.included;
				cp.binaryPathChecked = true;
				cp.binaryIncluded = included;
				cp.binaryRulesFp = rulesFp;
				if (cp.createTime != 0)
					storeCachedWinProc(pid, cp);

				if (!included)
					continue;
				bool hasWin = (pid in getWinTitles()) !is null;
				rawBinaries ~= cachedToObserved(pid, cp, 0, true, hasWin);
			}
			binaries = collapseChildBinaries(rawBinaries);
		}

		if (procMapLoaded || winProcCacheLength() > 256)
			pruneWinProcCache(getProcMap());
	}

	/// Probe both listening TCP servers and (when enabled) included-path binaries
	/// using a single process snapshot and cached per-PID metadata.
	void probeDiscoveredProcesses(const DiscoveryConfig cfg,
		out ObservedProcess[] servers, out ObservedProcess[] binaries)
	{
		bool[int] emptySkip;
		probeDiscoveredProcessesImpl(cfg, emptySkip, cfg.listenServers, cfg.listenBinaries, servers, binaries);
	}

	/// Interrogate all same-user processes currently listening on a TCP port.
	ObservedProcess[] probeListeningProcesses()
	{
		DiscoveryConfig cfg;
		ObservedProcess[] servers, binaries;
		bool[int] emptySkip;
		probeDiscoveredProcessesImpl(cfg, emptySkip, true, false, servers, binaries);
		return servers;
	}

	/// Interrogate same-user non-listening binary processes that match included paths.
	/// Rejects excluded executable names and non-included paths before reading PEB memory.
	ObservedProcess[] probeBinaryProcesses(const DiscoveryConfig cfg, const bool[int] skipPids)
	{
		ObservedProcess[] servers, binaries;
		probeDiscoveredProcessesImpl(cfg, skipPids, false, true, servers, binaries);
		return binaries;
	}
}
else
{
	long osBootTimeMs() { return 0; }
	void clearDiscoveryProbeCache() {}
	void probeDiscoveredProcesses(const DiscoveryConfig cfg,
		out ObservedProcess[] servers, out ObservedProcess[] binaries)
	{
		servers = null;
		binaries = null;
	}
	ObservedProcess[] probeListeningProcesses() { return null; }
	ObservedProcess[] probeBinaryProcesses(const DiscoveryConfig cfg, const bool[int] skipPids) { return null; }
}

// ---------------------------------------------------------------------------
// What kind of server a command line actually is
// ---------------------------------------------------------------------------

private immutable string[] frameworkTokens = [
	"solid-start", "solidstart", "vinxi", "vite", "next", "nuxt", "nuxi",
	"astro", "svelte-kit", "remix", "wrangler", "webpack", "parcel", "nitro",
	"analog", "qwik", "http.server", "uvicorn", "gunicorn", "hypercorn",
	"hugo", "caddy", "nginx", "php"
];

private string toolStem(string token)
{
	auto b = baseName(token.replace("\\", "/")).toLower;
	foreach (ext; [".exe", ".cmd", ".bat", ".ps1", ".mjs", ".cjs", ".js", ".ts", ".py"])
		if (b.endsWith(ext) && b.length > ext.length)
			return b[0 .. $ - ext.length];
	return b;
}

/// Package-manager and runtime wrappers. A card named after these is not a
/// different app; the framework behind them is.
bool isGenericRunner(string stem)
{
	switch (stem)
	{
	case "node", "nodejs", "npm", "npx", "pnpm", "yarn", "corepack", "bun",
			"cmd", "powershell", "pwsh", "sh", "bash", "env",
			"python", "python3", "pythonw":
		return true;
	default:
		return false;
	}
}

private bool isJsPackageManager(string stem)
{
	switch (stem)
	{
	case "pnpm", "npm", "npx", "yarn", "bun":
		return true;
	default:
		return false;
	}
}

private bool isJsFramework(string stem)
{
	switch (stem)
	{
	case "vite", "vinxi", "next", "nuxt", "nuxi", "astro", "svelte-kit", "remix",
			"webpack", "parcel", "nitro", "solidstart", "solid-start", "qwik", "analog":
		return true;
	default:
		return false;
	}
}

/// True when two labels are the same server family. `pnpm dev` and a Vite
/// process in that checkout are the same run. A static `http.server` is not.
bool frameworksCompatible(string a, string b, string variantA = "", string variantB = "")
{
	if (variantA.length && variantB.length && variantA == variantB)
		return true;
	if (!a.length || !b.length)
		return false;
	if (a == b)
		return true;
	if ((isJsPackageManager(a) && isJsFramework(b)) || (isJsPackageManager(b) && isJsFramework(a)))
		return true;
	if (isJsPackageManager(a) && isJsPackageManager(b))
		return true;
	if (isGenericRunner(a) && isGenericRunner(b))
		return true;
	return false;
}

private string matchFrameworkTokens(const string[] command)
{
	for (size_t i = 0; i + 1 < command.length; i++)
	{
		if (command[i] == "-m" || command[i] == "--module")
		{
			auto mod = command[i + 1].toLower;
			if (mod.endsWith(".py") && mod.length > 3)
				mod = mod[0 .. $ - 3];
			foreach (fw; frameworkTokens)
				if (mod == fw)
					return fw;
			if (mod.length && !mod.startsWith("-") && !isGenericRunner(mod))
				return mod;
		}
	}

	string[] segs;
	foreach (arg; command)
	{
		foreach (seg; arg.replace("\\", "/").split("/"))
		{
			auto bare = toolStem(seg);
			if (!bare.length)
				continue;
			segs ~= bare;
			auto at = bare.indexOf('@');
			if (at > 0)
				segs ~= bare[0 .. cast(size_t) at];
		}
	}
	foreach (fw; frameworkTokens)
		foreach (s; segs)
			if (s == fw)
				return fw;
	return "";
}

private string packageManagerScript(const string[] command)
{
	if (!command.length)
		return "";
	auto first = toolStem(command[0]);
	if (!isJsPackageManager(first))
		return "";
	foreach (i, arg; command)
	{
		if (i == 0 || !arg.length || arg.startsWith("-"))
			continue;
		if (arg == "run" || arg == "exec" || arg == "dlx")
			continue;
		return arg;
	}
	return "";
}

private string lookupPackageScript(string cwd, string scriptName)
{
	import std.file : isFile;
	import std.json : parseJSON, JSONType;

	if (!cwd.length || !scriptName.length)
		return "";
	auto pkg = buildPath(cwd, "package.json");
	if (!exists(pkg) || !isFile(pkg))
		return "";
	try
	{
		auto j = parseJSON(readText(pkg));
		if (j.type != JSONType.object)
			return "";
		auto scripts = "scripts" in j.object;
		if (scripts is null || scripts.type != JSONType.object)
			return "";
		if (auto val = scriptName in scripts.object)
			if (val.type == JSONType.string)
				return val.str;
	}
	catch (Exception)
	{
	}
	return "";
}

/// Framework or tool a command is actually running (`vite`, `vinxi`,
/// `http.server`), not `node` plus a port. `cwd` lets `pnpm dev` resolve
/// through `package.json` when the inner tool is not on the command line.
string inferServerLabel(const string[] command, string exeName, string cwd = "")
{
	auto hit = matchFrameworkTokens(command);
	if (!hit.length && exeName.length)
		hit = matchFrameworkTokens([exeName]);
	if (hit.length && !isGenericRunner(hit))
		return hit;

	auto scriptName = packageManagerScript(command);
	if (scriptName.length && cwd.length)
	{
		auto body = lookupPackageScript(cwd, scriptName);
		if (body.length)
		{
			auto inner = matchFrameworkTokens(body.split());
			if (inner.length && !isGenericRunner(inner))
				return inner;
		}
	}

	auto stem = toolStem(exeName.length ? exeName : (command.length ? command[0] : ""));
	if (stem.length && !isGenericRunner(stem))
		return stem;
	if (hit.length)
		return hit;
	if (stem.length)
		return stem;
	return "web";
}

/// Collapse child listeners (such as `workerd` spawned by `wrangler`) into their
/// parent listener so one dev server never spawns duplicate observed cards.
/// When a child owns a primary port (lower than 10000 while parent is ephemeral, or
/// explicitly mentioned in the parent's command line like `--port 8787`), adopt that
/// port onto the parent entry.
ObservedProcess[] collapseChildListeners(const(ObservedProcess)[] list)
{
	ObservedProcess[] merged;
	merged.length = list.length;
	foreach (i, ref item; list)
	{
		ObservedProcess copy;
		copy.pid = item.pid;
		copy.parentPid = item.parentPid;
		copy.processCreateTime = item.processCreateTime;
		copy.processStartEpochMs = item.processStartEpochMs;
		copy.port = item.port;
		copy.isBinary = item.isBinary;
		copy.hasWindow = item.hasWindow;
		copy.exePath = item.exePath;
		copy.exeName = item.exeName;
		copy.cwd = item.cwd;
		copy.commandLine = item.commandLine;
		copy.command = item.command.dup;
		copy.starterExePath = item.starterExePath;
		copy.starterName = item.starterName;
		copy.starterHarness = item.starterHarness;
		copy.starterChatId = item.starterChatId;
		merged[i] = copy;
	}

	if (merged.length <= 1)
		return merged;
	size_t[int] idxByPid;
	foreach (i, ref op; merged)
		if (op.pid > 0)
			idxByPid[op.pid] = i;

	bool[] dropped = new bool[merged.length];

	bool portMentionedInCmd(const string[] cmd, ushort port)
	{
		if (!port)
			return false;
		auto ps = port.to!string;
		foreach (arg; cmd)
		{
			if (arg == ps || arg.endsWith("=" ~ ps) || arg.endsWith(":" ~ ps))
				return true;
		}
		return false;
	}

	// Pass 1: collapse by explicit parentPid chain (max 6 hops).
	foreach (i, ref child; merged)
	{
		if (child.parentPid <= 0)
			continue;
		int cur = child.parentPid;
		foreach (_; 0 .. 6)
		{
			if (cur <= 0)
				break;
			auto pIdxPtr = cur in idxByPid;
			if (pIdxPtr is null)
				break;
			auto pIdx = *pIdxPtr;
			if (pIdx == i)
				break;
			// Only collapse within the same cwd (or if child has empty cwd).
			auto childCwd = canonicalForMatch(child.cwd);
			auto parentCwd = canonicalForMatch(merged[pIdx].cwd);
			if (childCwd.length && parentCwd.length && childCwd != parentCwd)
				break;

			auto parentPort = merged[pIdx].port;
			auto childPort = child.port;
			if (childPort > 0 && (parentPort == 0
					|| (childPort < 10_000 && parentPort >= 10_000)
					|| portMentionedInCmd(merged[pIdx].command, childPort)))
			{
				merged[pIdx].port = childPort;
			}
			dropped[i] = true;
			break;
		}
	}

	// Pass 2: handle wrangler -> workerd pairs in the same cwd even when parentPid is missing.
	foreach (i, ref child; merged)
	{
		if (dropped[i])
			continue;
		auto cLabel = inferServerLabel(child.command, child.exeName, child.cwd);
		if (cLabel != "workerd")
			continue;
		auto childCwd = canonicalForMatch(child.cwd);
		if (!childCwd.length)
			continue;
		foreach (j, ref parent; merged)
		{
			if (j == i || dropped[j])
				continue;
			if (canonicalForMatch(parent.cwd) != childCwd)
				continue;
			auto pLabel = inferServerLabel(parent.command, parent.exeName, parent.cwd);
			if (pLabel != "wrangler")
				continue;
			if (child.port > 0 && (parent.port == 0
					|| (child.port < 10_000 && parent.port >= 10_000)
					|| portMentionedInCmd(parent.command, child.port)))
			{
				parent.port = child.port;
			}
			dropped[i] = true;
			break;
		}
	}

	ObservedProcess[] result;
	foreach (i, op; merged)
		if (!dropped[i])
			result ~= op;
	return result;
}

private ObservedProcess copyObserved(const ref ObservedProcess item)
{
	ObservedProcess copy;
	copy.pid = item.pid;
	copy.parentPid = item.parentPid;
	copy.processCreateTime = item.processCreateTime;
	copy.processStartEpochMs = item.processStartEpochMs;
	copy.port = item.port;
	copy.isBinary = item.isBinary;
	copy.hasWindow = item.hasWindow;
	copy.exePath = item.exePath;
	copy.exeName = item.exeName;
	copy.cwd = item.cwd;
	copy.commandLine = item.commandLine;
	copy.command = item.command.dup;
	copy.starterExePath = item.starterExePath;
	copy.starterName = item.starterName;
	copy.starterHarness = item.starterHarness;
	copy.starterChatId = item.starterChatId;
	return copy;
}

/// Collapse child binary processes whose `parentPid` chain (up to 6 hops) points
/// to another binary in `list`, so multi-process apps appear as one card.
ObservedProcess[] collapseChildBinaries(const(ObservedProcess)[] list)
{
	if (list.length <= 1)
	{
		ObservedProcess[] copy;
		copy.length = list.length;
		foreach (i, ref item; list)
			copy[i] = copyObserved(item);
		return copy;
	}

	size_t[int] idxByPid;
	foreach (i, ref op; list)
		if (op.pid > 0)
			idxByPid[op.pid] = i;

	bool[] dropped = new bool[list.length];
	foreach (i, ref child; list)
	{
		if (child.parentPid <= 0)
			continue;
		int cur = child.parentPid;
		foreach (_; 0 .. 6)
		{
			if (cur <= 0)
				break;
			auto pIdxPtr = cur in idxByPid;
			if (pIdxPtr is null)
				break;
			auto pIdx = *pIdxPtr;
			if (pIdx == i)
				break;
			dropped[i] = true;
			break;
		}
	}

	ObservedProcess[] result;
	foreach (i, ref item; list)
	{
		if (dropped[i])
			continue;
		result ~= copyObserved(item);
	}
	return result;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

unittest // declarative discovery config, longest-prefix-wins, path segments, user rule persistence
{
	import std.file : rmdirRecurse, tempDir;
	import std.process : thisProcessID;

	auto dir = buildPath(tempDir(), "rundock-disc-" ~ thisProcessID.to!string);
	if (exists(dir))
		rmdirRecurse(dir);
	scope (exit)
		if (exists(dir))
			rmdirRecurse(dir);

	auto cfg = loadDiscoveryConfig(dir);
	assert(cfg.excludeExes.canFind("rundock.exe"));
	assert(cfg.excludeExes.canFind("Antigravity IDE.exe"));
	assert(cfg.excludeExes.canFind("agy.exe"));
	assert(cfg.excludeExes.canFind("chrome-headless-shell.exe"));
	assert(cfg.excludeExes.canFind("language_server.exe"));
	assert(cfg.excludePorts.canFind(17360));
	assert(evaluateDiscoveryPath(cfg, `C:\Program Files\nodejs\node.exe`, `Z:\code\my-app`, 5173) == PathVerdict.unknown);
	assert(evaluateDiscoveryPath(cfg, `C:\Users\me\AppData\Local\Programs\Antigravity IDE\Antigravity IDE.exe`, `Z:\code\my-app`, 59966) == PathVerdict.excluded);
	assert(evaluateDiscoveryPath(cfg, `C:\Users\me\.local\bin\agy.exe`, `Z:\code\my-app`, 52041) == PathVerdict.excluded);
	assert(evaluateDiscoveryPath(cfg, `D:\Custom\OneDrive.Sync.Service.exe`, `D:\Custom`, 42050) == PathVerdict.excluded);
	// %ProgramFiles% expands on Windows. A binary there whose working directory
	// is only the drive root is a no-fly zone; node.exe in a project folder is not.
	version (Windows)
	{
		assert(evaluateDiscoveryPath(cfg, `C:\Program Files\Microsoft OneDrive\26.213.1101.0009\OneDrive.Sync.Service.exe`, `C:\`, 42050) == PathVerdict.excluded);
		assert(evaluateDiscoveryPath(cfg, `C:\Program Files\Vendor\app.exe`, `C:\`, 42050) == PathVerdict.excluded);
		assert(evaluateDiscoveryPath(cfg, `C:\Program Files (x86)\Vendor\app.exe`, `C:\`, 42050) == PathVerdict.excluded);
	}
	assert(evaluateDiscoveryPath(cfg, `C:\Windows\System32\svchost.exe`, `C:\Windows\System32`, 5173) == PathVerdict.excluded);
	assert(evaluateDiscoveryPath(cfg, `C:\Riot Games\Riot Client\RiotClientServices.exe`, `C:\Riot Games\Riot Client`, 51234) == PathVerdict.excluded);
	assert(evaluateDiscoveryPath(cfg, `C:\Riot Games\VALORANT\live\Engine\Binaries\Win64\Helper.exe`, `C:\Riot Games\VALORANT\live`, 51235) == PathVerdict.excluded);
	assert(evaluateDiscoveryPath(cfg, `C:\Users\me\AppData\Local\Rundock\engine\rundock.exe`, `Z:\code\my-app`, 17360) == PathVerdict.excluded);

	// User includes `Z:\code` and excludes `Z:\code\scratch` -> longest prefix wins!
	upsertUserDiscoveryRule(dir, "include", `Z:\code`);
	upsertUserDiscoveryRule(dir, "exclude", `Z:\code\scratch`);
	auto cfg2 = loadDiscoveryConfig(dir);
	assert(evaluateDiscoveryPath(cfg2, `C:\Program Files\nodejs\node.exe`, `Z:\code\my-app`, 5173) == PathVerdict.included);
	assert(evaluateDiscoveryPath(cfg2, `C:\Program Files\nodejs\node.exe`, `Z:\code\scratch\tmp`, 5173) == PathVerdict.excluded);

	auto segs = splitPathSegments(`Z:\code\github.com\dev-centr\rundock`);
	assert(segs == ["Z:", "code", "github.com", "dev-centr", "rundock"]);
	assert(splitPathSegments(discoveryPromptPath(`C:\Tools\Foo\1.2\server.exe`, `C:\`))
		== ["C:", "Tools", "Foo", "1.2"]);
	assert(splitPathSegments(discoveryPromptPath(`C:\Program Files\nodejs\node.exe`, `Z:\code\my-app`))
		== ["Z:", "code", "my-app"]);
	assert(splitPathSegments(discoveryPromptPath(`Z:\code\my-app\server.exe`, `Z:\code\my-app`))
		== ["Z:", "code", "my-app"]);

	removeUserDiscoveryRule(dir, `Z:\code\scratch`);
	auto cfg3 = loadDiscoveryConfig(dir);
	assert(evaluateDiscoveryPath(cfg3, `C:\Program Files\nodejs\node.exe`, `Z:\code\scratch\tmp`, 5173) == PathVerdict.included);
}

unittest // command lines name the framework, not the runtime or the port
{
	assert(inferServerLabel(["node", `Z:\app\node_modules\.bin\..\vite\bin\vite.js`, "dev"], "node.exe") == "vite");
	assert(inferServerLabel(["node", `Z:\app\node_modules\.pnpm\vinxi@0.5.11\node_modules\vinxi\bin\cli.mjs`, "dev"], "node.exe") == "vinxi");
	assert(inferServerLabel(["python.exe", "-m", "http.server", "8765"], "python.exe") == "http.server");
	assert(inferServerLabel(["pnpm", "dev"], "pnpm.cmd") == "pnpm");
	assert(frameworksCompatible("pnpm", "vite"));
	assert(frameworksCompatible("vite", "vite"));
	assert(!frameworksCompatible("http.server", "vite"));
	assert(frameworksCompatible("pnpm", "http.server", "solidstart", "solidstart"));
	assert(!frameworksCompatible("pnpm", "http.server", "solidstart", ""));
}

unittest // child listener collapsing merges workerd into parent wrangler and adopts primary port
{
	ObservedProcess wrangler;
	wrangler.pid = 105624;
	wrangler.parentPid = 90000;
	wrangler.port = 51316;
	wrangler.exeName = "node.exe";
	wrangler.cwd = `Z:\code\github.com\dev-centr\.worktrees\packagehub-agent`;
	wrangler.command = ["node.exe", `node_modules\wrangler\wrangler-dist\cli.js`, "dev", "--port", "8787", "--ip", "127.0.0.1"];

	ObservedProcess workerd;
	workerd.pid = 522492;
	workerd.parentPid = 105624;
	workerd.port = 8787;
	workerd.exeName = "workerd.exe";
	workerd.cwd = wrangler.cwd;
	workerd.command = ["workerd.exe", "--socket-addr=entry=127.0.0.1:8787", "--external-addr=loopback=127.0.0.1:51316"];

	ObservedProcess mockNode;
	mockNode.pid = 264820;
	mockNode.parentPid = 90000;
	mockNode.port = 8788;
	mockNode.exeName = "node.exe";
	mockNode.cwd = wrangler.cwd;
	mockNode.command = ["node.exe", "scripts/mock-github.mjs"];

	auto collapsed = collapseChildListeners([wrangler, workerd, mockNode]);
	assert(collapsed.length == 2, "workerd must collapse into wrangler while sibling mock stays separate");
	assert(collapsed[0].pid == 105624);
	assert(collapsed[0].port == 8787, "merged wrangler card should adopt primary port 8787");
	assert(collapsed[1].pid == 264820);

	// Also works when parentPid is missing for wrangler/workerd pair in the same cwd.
	workerd.parentPid = 0;
	auto collapsed2 = collapseChildListeners([wrangler, workerd]);
	assert(collapsed2.length == 1);
	assert(collapsed2[0].port == 8787);
}

unittest // mergeSessionIncludePaths respects ancestor excludes and deduplicates unlisted paths
{
	import std.file : rmdirRecurse, tempDir;
	import std.process : thisProcessID;

	auto dir = buildPath(tempDir(), "rundock-disc-session-" ~ thisProcessID.to!string);
	if (exists(dir))
		rmdirRecurse(dir);
	scope (exit)
		if (exists(dir))
			rmdirRecurse(dir);

	upsertUserDiscoveryRule(dir, "exclude", `C:\Users\me\AppData`);
	upsertUserDiscoveryRule(dir, "exclude", `Z:\excluded`);
	upsertUserDiscoveryRule(dir, "include", `Z:\excluded\allowed`);

	auto cfg = loadDiscoveryConfig(dir);
	string[] sessionPaths = [
		`C:\Users\me\AppData\Local\Programs\DevCentr\GentMail`,
		`/Applications/Vendor/App`,
		`Z:\excluded\allowed\app`,
		`Z:\unlisted-workspace\demo`,
		`Z:\unlisted-workspace\demo`,
	];
	version (Windows)
		sessionPaths ~= expandEnvTokens(`%LOCALAPPDATA%\Programs\DevCentr\GentMail`);

	mergeSessionIncludePaths(cfg, sessionPaths);

	// User exclude on AppData prevents session auto-whitelist on descendant.
	assert(evaluateDiscoveryPath(cfg, `C:\Users\me\AppData\Local\Programs\DevCentr\GentMail\gent-mail.exe`,
		`C:\Users\me\AppData\Local\Programs\DevCentr\GentMail`, 47821) == PathVerdict.excluded);
	// Bundled exclude on /Applications (and %LOCALAPPDATA%\Programs on Windows) blocks session auto-whitelist.
	assert(evaluateDiscoveryPath(cfg, `/Applications/Vendor/App/bin/app`, `/Applications/Vendor/App`, 8080)
		== PathVerdict.excluded);
	version (Windows)
	{
		auto localProgApp = expandEnvTokens(`%LOCALAPPDATA%\Programs\DevCentr\GentMail`);
		assert(evaluateDiscoveryPath(cfg, buildPath(localProgApp, "gent-mail.exe"), localProgApp, 47821)
			== PathVerdict.excluded);
	}
	// Explicit deeper user include inside an excluded ancestor stays included.
	assert(evaluateDiscoveryPath(cfg, `C:\Program Files\nodejs\node.exe`, `Z:\excluded\allowed\app`, 3000)
		== PathVerdict.included);
	// Unlisted folder is added once as a dynamic session include.
	size_t unlistedCount;
	foreach (r; cfg.pathRules)
		if (r.source == "session" && r.action == "include" && canonicalForMatch(r.expandedPath) == canonicalForMatch(`Z:\unlisted-workspace\demo`))
			unlistedCount++;
	assert(unlistedCount == 1);
	assert(evaluateDiscoveryPath(cfg, `C:\Program Files\nodejs\node.exe`, `Z:\unlisted-workspace\demo`, 3000)
		== PathVerdict.included);
	// Excluded session paths must not emit session rules.
	foreach (r; cfg.pathRules)
	{
		if (r.source != "session")
			continue;
		assert(!pathMatchesPrefix(r.expandedPath, `C:\Users\me\AppData`));
		assert(!pathMatchesPrefix(r.expandedPath, `/Applications/Vendor/App`));
	}
}

unittest // listenServers / listenBinaries persistence, binary evaluation, and child collapsing
{
	import std.file : rmdirRecurse, tempDir;
	import std.process : thisProcessID;

	auto dir = buildPath(tempDir(), "rundock-disc-listen-" ~ thisProcessID.to!string);
	if (exists(dir))
		rmdirRecurse(dir);
	scope (exit)
		if (exists(dir))
			rmdirRecurse(dir);

	auto cfg0 = loadDiscoveryConfig(dir);
	assert(cfg0.listenServers == true);
	assert(cfg0.listenBinaries == false);

	upsertUserDiscoveryRule(dir, "include", `Z:\code`);
	upsertUserDiscoveryRule(dir, "exclude", `Z:\code\scratch`);
	updateUserDiscoveryListen(dir, true, false, true, true);

	auto cfg1 = loadDiscoveryConfig(dir);
	assert(cfg1.listenServers == false);
	assert(cfg1.listenBinaries == true);
	assert(evaluateBinaryDiscoveryPath(cfg1, `Z:\code\my-app\target\release\my-app.exe`, `Z:\code\my-app`) == PathVerdict.included);
	assert(evaluateBinaryDiscoveryPath(cfg1, `Z:\code\scratch\tool.exe`, `Z:\code\scratch`) == PathVerdict.excluded);
	assert(evaluateBinaryDiscoveryPath(cfg1, `Z:\code\my-app\bin\tool.exe`, `Z:\code\scratch`) == PathVerdict.excluded);
	assert(evaluateBinaryDiscoveryPath(cfg1, `Z:\code\my-app\node_modules\.bin\esbuild.exe`, `Z:\code\my-app`) == PathVerdict.excluded);
	assert(evaluateBinaryDiscoveryPath(cfg1, `Z:\code\my-app\.cargo\bin\helper.exe`, `Z:\code\my-app`) == PathVerdict.excluded);
	assert(evaluateBinaryDiscoveryPath(cfg1, `Z:\code\my-app\.dub\tool.exe`, `Z:\code\my-app`) == PathVerdict.excluded);
	assert(evaluateBinaryDiscoveryPath(cfg1, `Z:\code\my-app\cargo.exe`, `Z:\code\my-app`) == PathVerdict.excluded);
	version (Windows)
		assert(evaluateBinaryDiscoveryPath(cfg1, `C:\Program Files\Vendor\app.exe`, `Z:\code\my-app`) == PathVerdict.excluded);
	assert(evaluateBinaryDiscoveryPath(cfg1, `Z:\other\mystery.exe`, `Z:\other`) == PathVerdict.unknown);

	// Modifying path rules must preserve listenServers / listenBinaries.
	upsertUserDiscoveryRule(dir, "include", `Z:\apps`);
	removeUserDiscoveryRule(dir, `Z:\code\scratch`);
	auto cfg2 = loadDiscoveryConfig(dir);
	assert(cfg2.listenServers == false);
	assert(cfg2.listenBinaries == true);
	assert(evaluateBinaryDiscoveryPath(cfg2, `Z:\apps\viewer.exe`, `Z:\apps`) == PathVerdict.included);

	ObservedProcess parent;
	parent.pid = 100;
	parent.parentPid = 10;
	parent.isBinary = true;
	parent.exePath = `Z:\code\app\my-app.exe`;
	parent.exeName = "my-app.exe";
	parent.command = [parent.exePath];

	ObservedProcess child;
	child.pid = 101;
	child.parentPid = 100;
	child.isBinary = true;
	child.exePath = `Z:\code\app\helper.exe`;
	child.exeName = "helper.exe";
	child.command = [child.exePath];

	ObservedProcess sibling;
	sibling.pid = 200;
	sibling.parentPid = 10;
	sibling.isBinary = true;
	sibling.exePath = `Z:\code\other\other.exe`;
	sibling.exeName = "other.exe";
	sibling.command = [sibling.exePath];

	auto collapsed = collapseChildBinaries([parent, child, sibling]);
	assert(collapsed.length == 2);
	assert(collapsed[0].pid == 100);
	assert(collapsed[1].pid == 200);
}

unittest // binaryRulesFingerprint invalidates on rule/exe changes and clearDiscoveryProbeCache works
{
	DiscoveryConfig a;
	a.excludeExes = ["svchost.exe", "chrome.exe"];
	a.excludeBinaryExes = ["cargo.exe"];
	a.pathRules = [DiscoveryRuleEntry("include", `Z:\code`, `Z:\code`, "user")];

	DiscoveryConfig b;
	b.excludeExes = ["chrome.exe", "svchost.exe"]; // reordered, same set
	b.excludeBinaryExes = ["cargo.exe"];
	b.pathRules = [DiscoveryRuleEntry("include", `Z:\code`, `Z:\code`, "user")];
	assert(binaryRulesFingerprint(a) == binaryRulesFingerprint(b));

	b.pathRules ~= DiscoveryRuleEntry("exclude", `Z:\code\tmp`, `Z:\code\tmp`, "user");
	assert(binaryRulesFingerprint(a) != binaryRulesFingerprint(b));

	clearDiscoveryProbeCache();
	version (Windows)
	{
		CachedWinProc cp;
		cp.createTime = 12345;
		storeCachedWinProc(999999, cp);
		CachedWinProc hit;
		assert(lookupCachedWinProc(999999, 12345, hit));
		clearDiscoveryProbeCache();
		assert(!lookupCachedWinProc(999999, 12345, hit));
	}
}
