/// Profile-driven run-context discovery for card details toolbars.
///
/// Reuses `FreeCLI/project-map` for stack recognition and
/// `dev-centr/uniconfig-core` for config-schema profile matching (including
/// user-registered catalogs in UniConfig's `catalog-index.sdl`), driven by
/// declarative SDLang profiles (`profiles/stacks.sdl`,
/// `profiles/config-schemas.sdl`, `profiles/run-context.sdl`) plus optional
/// user extensions in `<stateDir>/profiles/*.sdl`.
module rundock.engine.context;

import std.algorithm.searching : any, canFind, startsWith, endsWith;
import std.algorithm.sorting : sort;
import std.array : array, join, replace, split;
import std.file : dirEntries, exists, getAttributes, getSize, isDir, isFile, readText, SpanMode;
import std.json;
import std.path : absolutePath, baseName, buildNormalizedPath, buildPath, dirName, extension,
	globMatch, isAbsolute, relativePath, stripExtension;
import std.process : environment;
import std.string : indexOf, splitLines, strip, toLower;

import sdlang;
import project_map.recognizer : ProjectRecognizer;
import project_map.types : ManifestRule, RecognitionRule;
import uniconfig.core.catalog_index : defaultCatalogIndexPath;
import uniconfig.core.format : ConfigFormat, formatName;
import uniconfig.core.profile_resolver : ProfileResolver;
import uniconfig.core.profiles : ConfigProfile, loadProfileCatalog, matchProfile;

import rundock.client.protocol : Kind;
import rundock.engine.identity : normPath;
import rundock.engine.model : Card;

private enum string embeddedStacksSdl = import("profiles/stacks.sdl");
private enum string embeddedSchemasSdl = import("profiles/config-schemas.sdl");
private enum string embeddedRunContextSdl = import("profiles/run-context.sdl");

// ---------------------------------------------------------------------------
// Declarative run-context profile structures (parsed from SDLang)
// ---------------------------------------------------------------------------

struct CommandProfile
{
	string id;
	string[] commands;
	string scriptRunner; /// e.g. "package-json"
	string[] dirFlags;
	string[] workspaceFilterFlags;
	string[] manifestFileFlags;
	string[] configFlags;
	string[] envFileFlags;
	string[] modeFlags;
	bool positionalScriptDir;
	string[] positionalConfigExts;
	string[] activates;
}

struct VenvProbe
{
	string dirName;
	string marker;
}

struct EnvActionSpec
{
	string id;
	string label;
	string description;
}

struct EnvProfile
{
	string id;
	string title;
	string kind; /// dotenv | venv | container | runtime-pin | dev-shell | platform-env
	string[] stacks;
	string[] commands;
	string[] globs;
	VenvProbe[] venvDirs;
	string[] venvEnvVars;
	EnvActionSpec[] actions;
}

struct SettingsBinding
{
	string profileId;
	string[] stacks;
	string[] commands;
	int priority = 50;
}

struct RunContextCatalog
{
	CommandProfile[] commandProfiles;
	EnvProfile[] envProfiles;
	SettingsBinding[string] settingsBindings;
}

// ---------------------------------------------------------------------------
// Discovery output structures
// ---------------------------------------------------------------------------

struct ContextItem
{
	string id;
	string kind; /// dotenv | venv | container | runtime-pin | dev-shell | platform-env | action | run-env | settings
	string label;
	string title;
	string detail;
	string path;
	string relPath;
	string scope_; /// target | launch | worktree | env | action
	string profileId;
	string schemaId;
	string format;
	string source;
	string reason;
	string actionId;
	bool isDirectory;
	bool activeForRun;
	bool uniConfigCompatible;
	int priority = 50;

	JSONValue toJson() const
	{
		JSONValue o = JSONValue.emptyObject;
		o["id"] = id;
		o["kind"] = kind;
		o["label"] = label;
		o["title"] = title;
		if (detail.length)
			o["detail"] = detail;
		if (path.length)
			o["path"] = path;
		if (relPath.length)
			o["relPath"] = relPath;
		o["scope"] = scope_;
		if (profileId.length)
			o["profileId"] = profileId;
		if (schemaId.length)
			o["schemaId"] = schemaId;
		if (format.length)
			o["format"] = format;
		if (source.length)
			o["source"] = source;
		if (reason.length)
			o["reason"] = reason;
		if (actionId.length)
			o["actionId"] = actionId;
		o["isDirectory"] = isDirectory;
		o["activeForRun"] = activeForRun;
		o["uniConfigCompatible"] = uniConfigCompatible;
		return o;
	}
}

struct RunRouting
{
	string launchDir;
	string targetDir;
	string worktreeDir;
	string envMode;
	string[] activeCommands;
	string[] activatedStacks;
	string[] explicitConfigs;
	string[] explicitEnvFiles;
}

struct CardContext
{
	string launchDir;
	string targetDir;
	string worktreeDir;
	string envMode;
	string[] detectedStacks;
	string[] activeStacks;
	string[] activeCommands;
	ContextItem[] environment;
	ContextItem[] settings;

	JSONValue toJson() const
	{
		JSONValue o = JSONValue.emptyObject;
		o["launchDir"] = launchDir;
		o["targetDir"] = targetDir;
		o["worktreeDir"] = worktreeDir;
		o["envMode"] = envMode;
		o["detectedStacks"] = jsonStrArray(detectedStacks);
		o["activeStacks"] = jsonStrArray(activeStacks);
		o["activeCommands"] = jsonStrArray(activeCommands);
		JSONValue[] envArr;
		foreach (e; environment)
			envArr ~= e.toJson();
		o["environment"] = JSONValue(envArr);
		JSONValue[] setArr;
		foreach (s; settings)
			setArr ~= s.toJson();
		o["settings"] = JSONValue(setArr);
		return o;
	}
}

private JSONValue jsonStrArray(const string[] xs)
{
	JSONValue[] arr;
	foreach (x; xs)
		arr ~= JSONValue(x);
	return JSONValue(arr);
}

// ---------------------------------------------------------------------------
// SDLang profile parsers
// ---------------------------------------------------------------------------

private string[] tagStrings(Tag t)
{
	string[] out_;
	if (t is null)
		return out_;
	foreach (v; t.values)
		if (v.convertsTo!string)
			out_ ~= v.get!string;
	return out_;
}

private string tagAttrStr(Tag t, string name, string def = "")
{
	if (t is null)
		return def;
	foreach (a; t.all.attributes)
		if (a.name == name)
			return a.value.convertsTo!string ? a.value.get!string : a.value.toString();
	return def;
}

private int tagAttrInt(Tag t, string name, int def = 50)
{
	if (t is null)
		return def;
	foreach (a; t.all.attributes)
		if (a.name == name)
		{
			if (a.value.convertsTo!int)
				return a.value.get!int;
			if (a.value.convertsTo!long)
				return cast(int) a.value.get!long;
		}
	return def;
}

/// Parse `project-map` stack SDLang (either a single rule or a `rules { ... }` container).
RecognitionRule[] parseStackRulesSdl(string sdlText, string sourceLabel = "stacks.sdl")
{
	RecognitionRule[] rules;
	Tag root;
	try
		root = parseSource(sdlText, sourceLabel);
	catch (Exception)
		return rules;

	RecognitionRule parseOne(Tag t)
	{
		RecognitionRule r;
		if (auto n = t.getTag("name"))
		{
			auto vs = tagStrings(n);
			if (vs.length)
				r.name = vs[0];
		}
		if (auto d = t.getTag("description"))
		{
			auto vs = tagStrings(d);
			if (vs.length)
				r.description = vs[0];
		}
		if (auto p = t.getTag("parent"))
		{
			auto vs = tagStrings(p);
			if (vs.length)
				r.parent = vs[0];
		}
		r.allOfFiles = tagStrings(t.getTag("allOfFiles"));
		r.anyOfFiles = tagStrings(t.getTag("anyOfFiles"));
		r.excludedFiles = tagStrings(t.getTag("excludedFiles"));
		r.keywords = tagStrings(t.getTag("keywords"));
		if (auto ms = t.getTag("manifests"))
		{
			foreach (m; ms.all.tags)
			{
				ManifestRule mr;
				mr.pathPattern = tagAttrStr(m, "pathPattern");
				if (!mr.pathPattern.length)
				{
					auto vs = tagStrings(m);
					if (vs.length)
						mr.pathPattern = vs[0];
				}
				if (!mr.pathPattern.length)
					continue;
				mr.format = tagAttrStr(m, "format", "text");
				mr.required = tagStrings(m.getTag("required"));
				mr.anyOf = tagStrings(m.getTag("anyOf"));
				mr.dependencyFields = tagStrings(m.getTag("dependencyFields"));
				r.manifests ~= mr;
			}
		}
		return r;
	}

	if (auto rt = root.getTag("rules"))
	{
		foreach (child; rt.all.tags)
		{
			auto r = parseOne(child);
			if (r.name.length)
				rules ~= r;
		}
	}
	else
	{
		auto r = parseOne(root);
		if (r.name.length)
			rules ~= r;
	}
	return rules;
}

/// Parse `run-context.sdl` (or user extension `.sdl`) into `RunContextCatalog`.
void parseRunContextSdl(string sdlText, ref RunContextCatalog cat, string sourceLabel = "run-context.sdl")
{
	Tag root;
	try
		root = parseSource(sdlText, sourceLabel);
	catch (Exception)
		return;

	foreach (t; root.all.tags)
	{
		auto vals = tagStrings(t);
		auto id = vals.length ? vals[0] : "";
		if (!id.length)
			continue;

		switch (t.name)
		{
		case "commandProfile":
			CommandProfile cp;
			cp.id = id;
			foreach (c; t.all.tags)
			{
				auto vs = tagStrings(c);
				switch (c.name)
				{
				case "commands":
					cp.commands ~= vs;
					break;
				case "scriptRunner":
					if (vs.length)
						cp.scriptRunner = vs[0];
					break;
				case "dirFlag":
					cp.dirFlags ~= vs;
					break;
				case "workspaceFilterFlag":
					cp.workspaceFilterFlags ~= vs;
					break;
				case "manifestFileFlag":
					cp.manifestFileFlags ~= vs;
					break;
				case "configFlag":
					cp.configFlags ~= vs;
					break;
				case "envFileFlag":
					cp.envFileFlags ~= vs;
					break;
				case "modeFlag":
					cp.modeFlags ~= vs;
					break;
				case "positionalScriptDir":
					if (c.values.length && c.values[0].convertsTo!bool)
						cp.positionalScriptDir = c.values[0].get!bool;
					break;
				case "positionalConfigExt":
					cp.positionalConfigExts ~= vs;
					break;
				case "activates":
					cp.activates ~= vs;
					break;
				default:
					break;
				}
			}
			cat.commandProfiles ~= cp;
			break;

		case "envProfile":
			EnvProfile ep;
			ep.id = id;
			foreach (c; t.all.tags)
			{
				auto vs = tagStrings(c);
				switch (c.name)
				{
				case "title":
					if (vs.length)
						ep.title = vs[0];
					break;
				case "kind":
					if (vs.length)
						ep.kind = vs[0];
					break;
				case "stacks":
					ep.stacks ~= vs;
					break;
				case "commands":
					ep.commands ~= vs;
					break;
				case "glob":
					ep.globs ~= vs;
					break;
				case "venvDir":
					if (vs.length)
						ep.venvDirs ~= VenvProbe(vs[0], tagAttrStr(c, "marker"));
					break;
				case "venvEnvVar":
					ep.venvEnvVars ~= vs;
					break;
				case "action":
					if (vs.length)
						ep.actions ~= EnvActionSpec(vs[0], tagAttrStr(c, "label", vs[0]), tagAttrStr(c, "description"));
					break;
				default:
					break;
				}
			}
			if (!ep.title.length)
				ep.title = ep.id;
			cat.envProfiles ~= ep;
			break;

		case "settingsBinding":
			SettingsBinding sb;
			sb.profileId = id;
			sb.priority = tagAttrInt(t, "priority", 50);
			foreach (c; t.all.tags)
			{
				auto vs = tagStrings(c);
				if (c.name == "stacks")
					sb.stacks ~= vs;
				else if (c.name == "commands")
					sb.commands ~= vs;
			}
			cat.settingsBindings[sb.profileId] = sb;
			break;

		default:
			break;
		}
	}
}

// ---------------------------------------------------------------------------
// Catalog loading (embedded + external project-map / uniconfig-core / user dirs)
// ---------------------------------------------------------------------------

private RecognitionRule[] loadStackRules(string stateDir)
{
	RecognitionRule[string] byName;
	string[] order;

	void addRules(RecognitionRule[] rs)
	{
		foreach (r; rs)
		{
			if (!r.name.length)
				continue;
			if (r.name !in byName)
				order ~= r.name;
			byName[r.name] = r;
		}
	}

	// 1. Embedded fallback profiles.
	addRules(parseStackRulesSdl(embeddedStacksSdl, "embedded:profiles/stacks.sdl"));

	// 2. External project-map stack profiles (env var, stateDir override, DUB cache / hive).
	string[] dirs;
	if (auto env = environment.get("PROJECT_MAP_PROFILES", ""))
	{
		auto s = buildPath(env, "stacks");
		dirs ~= exists(s) && isDir(s) ? s : env;
	}
	if (stateDir.length)
		dirs ~= buildPath(stateDir, "profiles", "stacks");

	foreach (d; dirs)
	{
		if (!d.length || !exists(d) || !isDir(d))
			continue;
		try
		{
			foreach (e; dirEntries(d, SpanMode.shallow))
			{
				if (!e.isFile || extension(e.name).toLower != ".sdl")
					continue;
				addRules(parseStackRulesSdl(readText(e.name), e.name));
			}
		}
		catch (Exception)
		{
		}
	}

	RecognitionRule[] merged;
	foreach (name; order)
		merged ~= byName[name];
	return merged;
}

private ConfigProfile[] loadConfigProfiles(string stateDir)
{
	ConfigProfile[] profiles;

	// 1. User-registered UniConfig catalogs (`catalog-index.sdl`) win on match.
	try
	{
		ProfileResolver resolver;
		resolver.refreshIndex(false, defaultCatalogIndexPath());
		profiles ~= resolver.allProfiles(defaultCatalogIndexPath());
	}
	catch (Exception)
	{
	}

	// 2. User-local Rundock schema catalog override if present.
	if (stateDir.length)
	{
		auto userSchemas = buildPath(stateDir, "profiles", "config-schemas.sdl");
		if (exists(userSchemas) && isFile(userSchemas))
		{
			try
			{
				auto ps = loadProfileCatalog(readText(userSchemas), dirName(userSchemas));
				foreach (ref p; ps)
					p.sourceId = "rundock-user";
				profiles ~= ps;
			}
			catch (Exception)
			{
			}
		}
	}

	// 3. Embedded schema catalog (in uniconfig-core format).
	try
	{
		auto embedded = loadProfileCatalog(embeddedSchemasSdl, ".");
		foreach (ref p; embedded)
			p.sourceId = "bundled";
		profiles ~= embedded;
	}
	catch (Exception)
	{
	}

	return profiles;
}

private RunContextCatalog loadRunContextCatalog(string stateDir)
{
	RunContextCatalog cat;
	parseRunContextSdl(embeddedRunContextSdl, cat, "embedded:profiles/run-context.sdl");

	string[] extraDirs;
	if (auto env = environment.get("RUNDOCK_PROFILES", ""))
		extraDirs ~= env;
	if (stateDir.length)
		extraDirs ~= buildPath(stateDir, "profiles");

	foreach (d; extraDirs)
	{
		if (!d.length || !exists(d) || !isDir(d))
			continue;
		try
		{
			foreach (e; dirEntries(d, SpanMode.shallow))
			{
				if (!e.isFile || extension(e.name).toLower != ".sdl")
					continue;
				auto bn = baseName(e.name).toLower;
				if (bn == "stacks.sdl" || bn == "config-schemas.sdl")
					continue;
				parseRunContextSdl(readText(e.name), cat, e.name);
			}
		}
		catch (Exception)
		{
		}
	}
	return cat;
}

// ---------------------------------------------------------------------------
// Command routing & target directory resolution
// ---------------------------------------------------------------------------

private string normalizeCmdToken(string tok)
{
	auto b = baseName(tok).toLower;
	if (b.endsWith(".exe") || b.endsWith(".cmd") || b.endsWith(".bat"))
		b = stripExtension(b);
	return b;
}

private string stripToolScriptExt(string name)
{
	auto b = name.toLower;
	foreach (ext; [".exe", ".cmd", ".bat", ".ps1", ".mjs", ".cjs", ".js", ".mts", ".cts", ".ts", ".py"])
		if (b.endsWith(ext) && b.length > ext.length)
			return b[0 .. $ - ext.length];
	return b;
}

private bool isRuntimeVendorScriptPath(string p)
{
	if (!p.length)
		return false;
	auto norm = p.replace("\\", "/").toLower;
	foreach (seg; norm.split("/"))
	{
		switch (seg)
		{
		case "node_modules", ".pnpm", ".yarn", "corepack", "site-packages", "dist-packages", ".venv", "venv", "nvm":
			return true;
		default:
			break;
		}
	}
	return norm.canFind("/appdata/roaming/npm/") || norm.canFind("/program files/nodejs/");
}

private string unwrapRuntimeToolCommand(const RunContextCatalog cat, string resolvedScript)
{
	if (!resolvedScript.length)
		return "";
	auto stem = stripToolScriptExt(baseName(resolvedScript));
	if (stem.length && findCommandProfile(cat, stem) !is null)
		return stem;

	auto parts = resolvedScript.replace("\\", "/").split("/");
	ptrdiff_t nmIdx = -1;
	foreach (idx, seg; parts)
		if (seg.toLower == "node_modules")
			nmIdx = cast(ptrdiff_t) idx;
	if (nmIdx >= 0 && cast(size_t) nmIdx + 1 < parts.length)
	{
		auto pkg = parts[cast(size_t) nmIdx + 1].toLower;
		if (pkg.startsWith("@") && cast(size_t) nmIdx + 2 < parts.length)
		{
			auto sub = parts[cast(size_t) nmIdx + 2].toLower;
			auto scoped = pkg ~ "/" ~ sub;
			if (scoped == "@sveltejs/kit" && findCommandProfile(cat, "svelte-kit") !is null)
				return "svelte-kit";
			if (scoped == "@tauri-apps/cli" && findCommandProfile(cat, "tauri") !is null)
				return "tauri";
			if (scoped == "@astrojs/cli" && findCommandProfile(cat, "astro") !is null)
				return "astro";
			if (findCommandProfile(cat, sub) !is null)
				return sub;
		}
		else if (pkg.length && pkg != ".bin" && pkg != ".pnpm")
		{
			if (findCommandProfile(cat, pkg) !is null)
				return pkg;
		}
	}
	return "";
}

private void appendUnique(ref string[] arr, string val)
{
	if (!val.length)
		return;
	if (!arr.canFind(val))
		arr ~= val;
}

private bool canFindCaseInsensitive(const string[] arr, string needle)
{
	auto n = needle.toLower;
	foreach (x; arr)
		if (x.toLower == n)
			return true;
	return false;
}

private string resolveAgainst(string baseDir, string candidate)
{
	if (!candidate.length)
		return "";
	if (isAbsolute(candidate))
		return normPath(candidate);
	if (!baseDir.length)
		return normPath(candidate);
	return normPath(buildNormalizedPath(baseDir, candidate));
}

/// Split a simple shell script value (from package.json) into tokens.
private string[] splitSimpleArgs(string line)
{
	string[] out_;
	string cur;
	char quote = 0;
	foreach (ch; line)
	{
		if (quote != 0)
		{
			if (ch == quote)
				quote = 0;
			else
				cur ~= ch;
		}
		else if (ch == '"' || ch == '\'')
		{
			quote = ch;
		}
		else if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n')
		{
			if (cur.length)
			{
				out_ ~= cur;
				cur = "";
			}
		}
		else
		{
			cur ~= ch;
		}
	}
	if (cur.length)
		out_ ~= cur;
	return out_;
}

/// Resolve a pnpm/npm `--filter <spec>` to a workspace package directory when possible.
private string resolveWorkspaceFilterDir(string rootDir, string filterSpec)
{
	if (!rootDir.length || !filterSpec.length || !exists(rootDir) || !isDir(rootDir))
		return "";
	auto spec = filterSpec;
	// Strip pnpm selector suffixes like `...` or `^...`
	while (spec.startsWith("..."))
		spec = spec[3 .. $];
	while (spec.endsWith("..."))
		spec = spec[0 .. $ - 3];
	if (!spec.length)
		return "";

	// Direct path filter (`./desktop`, `apps/web`).
	auto direct = resolveAgainst(rootDir, spec);
	if (exists(direct) && isDir(direct))
		return direct;

	// Scan workspace directories (shallow + 2-level packages/*, apps/*) for matching package.json `name`.
	string[] candidates;
	void checkDir(string d, int depth)
	{
		if (depth > 2)
			return;
		auto pkg = buildPath(d, "package.json");
		if (exists(pkg) && isFile(pkg))
		{
			try
			{
				auto j = parseJSON(readText(pkg));
				if (j.type == JSONType.object)
					if (auto n = "name" in j.object)
						if (n.type == JSONType.string && n.str == spec)
							candidates ~= normPath(d);
			}
			catch (Exception)
			{
			}
		}
		if (depth == 2)
			return;
		try
		{
			foreach (e; dirEntries(d, SpanMode.shallow))
			{
				if (!e.isDir)
					continue;
				auto bn = baseName(e.name).toLower;
				if (bn == ".git" || bn == "node_modules" || bn == "dist" || bn == "build"
						|| bn == "target" || bn == ".dub" || bn == ".venv" || bn == "venv")
					continue;
				checkDir(e.name, depth + 1);
			}
		}
		catch (Exception)
		{
		}
	}

	checkDir(rootDir, 0);
	return candidates.length ? candidates[0] : "";
}

private string lookupPackageJsonScript(string dir, string scriptName)
{
	if (!dir.length || !scriptName.length)
		return "";
	auto pkg = buildPath(dir, "package.json");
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

private const(CommandProfile)* findCommandProfile(const RunContextCatalog cat, string cmdTok)
{
	auto norm = normalizeCmdToken(cmdTok);
	foreach (ref cp; cat.commandProfiles)
	{
		foreach (c; cp.commands)
			if (normalizeCmdToken(c) == norm)
				return &cp;
	}
	return null;
}

/// Inspect `card.command`, `card.cwd`, `card.worktree`, `card.serveDir`, and `card.env`
/// using the declarative `commandProfile` rules.
RunRouting inferRunRouting(const Card c, const RunContextCatalog cat)
{
	RunRouting r;
	r.launchDir = c.cwd.length ? normPath(c.cwd) : "";
	r.worktreeDir = c.worktree.path.length ? normPath(c.worktree.path) : "";
	r.targetDir = (c.kind == Kind.folderServer && c.serveDir.length)
		? normPath(c.serveDir) : r.launchDir;

	if (auto ne = "NODE_ENV" in c.env)
		r.envMode = (*ne).toLower;
	else if (auto me = "MODE" in c.env)
		r.envMode = (*me).toLower;

	void processTokens(const string[] argv, string baseDir, int depth)
	{
		if (!argv.length || depth > 4)
			return;

		// Skip common shell / runner prefixes (`cmd /c`, `pwsh -c`, `env`, `npx`, `uv run`, `pnpm exec`).
		size_t startIdx = 0;
		auto first = normalizeCmdToken(argv[0]);
		if ((first == "cmd" || first == "powershell" || first == "pwsh" || first == "sh" || first == "bash")
				&& argv.length >= 3 && (argv[1].toLower == "/c" || argv[1] == "-c" || argv[1].toLower == "-command"))
		{
			processTokens(splitSimpleArgs(argv[2]), baseDir, depth + 1);
			return;
		}

		auto cp = findCommandProfile(cat, argv[startIdx]);
		appendUnique(r.activeCommands, first);
		if (cp !is null)
		{
			foreach (st; cp.activates)
				appendUnique(r.activatedStacks, st);
		}

		// Handle multi-word subcommands like `cargo tauri`, `docker compose`, `uv run ...`, `pnpm exec ...`.
		string positionalSubcmd;
		bool sawDashDash;
		for (size_t i = startIdx + 1; i < argv.length; i++)
		{
			auto arg = argv[i];
			if (arg == "--")
			{
				sawDashDash = true;
				continue;
			}

			// Split `--flag=value` form.
			string flag = arg;
			string inlineVal;
			bool hasInline;
			if (!sawDashDash && arg.startsWith("-"))
			{
				auto eq = arg.indexOf('=');
				if (eq > 0)
				{
					flag = arg[0 .. cast(size_t) eq];
					inlineVal = arg[cast(size_t) eq + 1 .. $];
					hasInline = true;
				}
			}

			string takeVal()
			{
				if (hasInline)
					return inlineVal;
				if (i + 1 < argv.length)
					return argv[++i];
				return "";
			}

			if (!sawDashDash && cp !is null && arg.startsWith("-"))
			{
				if (cp.dirFlags.canFind(flag))
				{
					auto v = takeVal();
					auto resolved = resolveAgainst(baseDir, v);
					if (resolved.length && exists(resolved) && isDir(resolved))
						r.targetDir = resolved;
					continue;
				}
				if (cp.workspaceFilterFlags.canFind(flag))
				{
					auto v = takeVal();
					auto resolved = resolveWorkspaceFilterDir(baseDir.length ? baseDir : r.worktreeDir, v);
					if (resolved.length)
						r.targetDir = resolved;
					continue;
				}
				if (cp.manifestFileFlags.canFind(flag))
				{
					auto v = takeVal();
					auto resolved = resolveAgainst(baseDir, v);
					if (resolved.length && exists(resolved))
					{
						appendUnique(r.explicitConfigs, resolved);
						auto d = isDir(resolved) ? resolved : normPath(dirName(resolved));
						if (exists(d) && isDir(d))
							r.targetDir = d;
					}
					continue;
				}
				if (cp.configFlags.canFind(flag))
				{
					auto v = takeVal();
					auto resolved = resolveAgainst(r.targetDir.length ? r.targetDir : baseDir, v);
					if (resolved.length && exists(resolved) && isFile(resolved))
						appendUnique(r.explicitConfigs, resolved);
					continue;
				}
				if (cp.envFileFlags.canFind(flag))
				{
					auto v = takeVal();
					auto resolved = resolveAgainst(r.targetDir.length ? r.targetDir : baseDir, v);
					if (resolved.length && exists(resolved) && isFile(resolved))
						appendUnique(r.explicitEnvFiles, resolved);
					continue;
				}
				if (cp.modeFlags.canFind(flag))
				{
					auto v = takeVal();
					if (v.length)
						r.envMode = v.toLower;
					continue;
				}
				continue;
			}

			if (!sawDashDash)
			{
				auto tokNorm = normalizeCmdToken(arg);
				// Check if a subcommand itself matches a command profile (e.g. `cargo tauri dev`, `pnpm exec vite`).
				if ((first == "uv" || first == "poetry" || first == "pnpm" || first == "npm" || first == "npx"
						|| first == "yarn" || first == "bun") && (tokNorm == "run" || tokNorm == "exec" || tokNorm == "dlx"))
				{
					if (first == "uv" || first == "poetry" || tokNorm == "exec" || tokNorm == "dlx")
					{
						if (i + 1 < argv.length)
							processTokens(argv[i + 1 .. $], r.targetDir.length ? r.targetDir : baseDir, depth + 1);
						return;
					}
					continue; // `npm run <script>` -> next positional token is script name
				}

				if (auto subCp = findCommandProfile(cat, arg))
				{
					appendUnique(r.activeCommands, tokNorm);
					foreach (st; subCp.activates)
						appendUnique(r.activatedStacks, st);
				}

				if (!positionalSubcmd.length)
					positionalSubcmd = arg;

				if (cp !is null && cp.positionalConfigExts.length)
				{
					auto ext = extension(arg).toLower;
					if (cp.positionalConfigExts.canFind(ext))
					{
						auto resolved = resolveAgainst(r.targetDir.length ? r.targetDir : baseDir, arg);
						if (resolved.length && exists(resolved) && isFile(resolved))
							appendUnique(r.explicitConfigs, resolved);
					}
				}

				if (cp !is null && cp.positionalScriptDir && !arg.startsWith("-"))
				{
					auto resolved = resolveAgainst(baseDir, arg);
					auto vendor = isRuntimeVendorScriptPath(resolved);
					auto unwrapped = unwrapRuntimeToolCommand(cat, resolved);
					if (unwrapped.length)
					{
						processTokens([unwrapped] ~ argv[i + 1 .. $], r.targetDir.length ? r.targetDir : baseDir, depth + 1);
						return;
					}
					if (!vendor && resolved.length && exists(resolved) && isFile(resolved))
					{
						auto parent = normPath(dirName(resolved));
						if (parent.length && exists(parent) && isDir(parent))
							r.targetDir = parent;
					}
				}
			}
		}

		// Expand `package.json` script to discern inner tools (e.g. `pnpm dev` -> `vite`).
		if (cp !is null && cp.scriptRunner == "package-json" && positionalSubcmd.length)
		{
			auto scriptDir = r.targetDir.length ? r.targetDir : baseDir;
			auto scriptBody = lookupPackageJsonScript(scriptDir, positionalSubcmd);
			if (scriptBody.length)
			{
				// Handle chained commands (`tsc && vite build` or `vite --port 5173`).
				foreach (part; scriptBody.replace("&&", "\n").replace(";", "\n").splitLines)
				{
					auto toks = splitSimpleArgs(part.strip);
					if (toks.length)
						processTokens(toks, scriptDir, depth + 1);
				}
			}
			if (!r.envMode.length)
			{
				auto sub = positionalSubcmd.toLower;
				if (sub == "dev" || sub == "start" || sub == "serve" || sub == "preview")
					r.envMode = "development";
				else if (sub == "test" || sub == "test:unit" || sub == "e2e")
					r.envMode = "test";
				else if (sub == "build")
					r.envMode = "production";
			}
		}
	}

	processTokens(c.command, r.launchDir, 0);
	foreach (st; c.steps)
	{
		auto stepBase = st.cwd.length ? resolveAgainst(r.launchDir, st.cwd) : r.launchDir;
		processTokens(st.command, stepBase, 0);
	}
	if (!r.envMode.length)
		r.envMode = "development";
	return r;
}

// ---------------------------------------------------------------------------
// Search directories & path disambiguation helpers
// ---------------------------------------------------------------------------

private struct SearchDir
{
	string path;
	string scope_; /// target | launch | worktree
	int order;
}

private SearchDir[] buildSearchDirs(const RunRouting routing)
{
	SearchDir[] dirs;
	bool hasPath(string p)
	{
		auto pl = p.toLower;
		foreach (d; dirs)
			if (d.path.toLower == pl)
				return true;
		return false;
	}

	void add(string p, string scope_, int ord)
	{
		if (!p.length || !exists(p) || !isDir(p))
			return;
		auto n = normPath(p);
		if (!hasPath(n))
			dirs ~= SearchDir(n, scope_, ord);
	}

	if (routing.targetDir.length && routing.launchDir.length
			&& routing.targetDir.toLower != routing.launchDir.toLower)
	{
		add(routing.targetDir, "target", 0);
		add(routing.launchDir, "launch", 1);
	}
	else
	{
		add(routing.launchDir.length ? routing.launchDir : routing.targetDir, "launch", 0);
	}
	add(routing.worktreeDir, "worktree", 2);
	return dirs;
}

private string friendlyRelPath(string fullPath, string anchorDir)
{
	if (!anchorDir.length)
		return baseName(fullPath);
	try
	{
		auto rel = relativePath(fullPath, anchorDir).replace("\\", "/");
		if (rel.length && !rel.startsWith("../../.."))
			return rel;
	}
	catch (Exception)
	{
	}
	return baseName(fullPath);
}

private string readShortLineHint(string path)
{
	try
	{
		if (!exists(path) || !isFile(path) || getSize(path) > 4096)
			return "";
		foreach (line; readText(path).splitLines)
		{
			auto s = line.strip;
			if (s.length && !s.startsWith("#"))
				return s.length > 32 ? s[0 .. 32] : s;
		}
	}
	catch (Exception)
	{
	}
	return "";
}

private string readPyvenvHint(string venvDir)
{
	auto cfg = buildPath(venvDir, "pyvenv.cfg");
	if (!exists(cfg) || !isFile(cfg))
		return "";
	try
	{
		foreach (line; readText(cfg).splitLines)
		{
			auto s = line.strip;
			auto eq = s.indexOf('=');
			if (eq <= 0)
				continue;
			auto k = s[0 .. cast(size_t) eq].strip.toLower;
			auto v = s[cast(size_t) eq + 1 .. $].strip;
			if (k == "version" || k == "version_info")
				return "Python " ~ v;
		}
	}
	catch (Exception)
	{
	}
	return "";
}

private bool profileMatches(const string[] profStacks, const string[] profCmds,
		const string[] activeStacks, const string[] activeCmds)
{
	if (profStacks.canFind("*"))
		return true;
	foreach (s; profStacks)
		if (canFindCaseInsensitive(activeStacks, s))
			return true;
	foreach (cmd; profCmds)
		if (canFindCaseInsensitive(activeCmds, normalizeCmdToken(cmd)))
			return true;
	return false;
}

private bool isUniConfigCompatibleFormat(ConfigFormat fmt, string filePath)
{
	if (fmt != ConfigFormat.unknown)
		return true;
	auto ext = extension(filePath).toLower;
	switch (ext)
	{
	case ".json", ".json5", ".yml", ".yaml", ".toml", ".ini", ".cfg", ".sdl", ".tfvars", ".hcl":
		return true;
	default:
		auto bn = baseName(filePath).toLower;
		return bn == ".editorconfig" || bn == ".gitconfig";
	}
}

private bool isDotenvJunk(string name)
{
	auto l = name.toLower;
	return l.endsWith(".bak") || l.endsWith(".tmp") || l.endsWith("~") || l == ".env.schema";
}

private int dotenvPriority(string name, string envMode)
{
	auto l = name.toLower;
	if (l == ".env.local")
		return 10;
	if (envMode.length && l == ".env." ~ envMode ~ ".local")
		return 12;
	if (envMode.length && l == ".env." ~ envMode)
		return 15;
	if (l == ".env")
		return 20;
	if (l == ".dev.vars")
		return 18;
	if (l.startsWith(".dev.vars."))
		return 22;
	if (l == ".env.development.local" || l == ".env.development")
		return 25;
	if (l == ".env.example" || l == ".env.sample" || l == ".env.template")
		return 45;
	return 35;
}

private bool isDotenvActiveForMode(string name, string envMode)
{
	auto l = name.toLower;
	if (l == ".env" || l == ".env.local" || l == ".dev.vars")
		return true;
	if (envMode.length && (l == ".env." ~ envMode || l == ".env." ~ envMode ~ ".local"))
		return true;
	return false;
}

/// Match files inside `dir` against one glob (supports shallow names and nested paths like `src-tauri/tauri.conf.json`).
private string[] findFilesMatchingGlob(string dir, string glob)
{
	string[] hits;
	if (!dir.length || !exists(dir) || !isDir(dir))
		return hits;
	auto g = glob.replace("\\", "/");
	if (g.canFind("/"))
	{
		// Exact or shallow-wildcard relative subpath (e.g. `.devcontainer/devcontainer.json`, `supabase/config.toml`).
		auto subDir = dirName(g);
		auto pat = baseName(g);
		auto fullSub = buildNormalizedPath(dir, subDir);
		if (!exists(fullSub) || !isDir(fullSub))
			return hits;
		try
		{
			foreach (e; dirEntries(fullSub, SpanMode.shallow))
			{
				if (!e.isFile)
					continue;
				if (globMatch(baseName(e.name).toLower, pat.toLower))
					hits ~= normPath(e.name);
			}
		}
		catch (Exception)
		{
		}
		return hits;
	}

	try
	{
		foreach (e; dirEntries(dir, SpanMode.shallow))
		{
			if (!e.isFile)
				continue;
			if (globMatch(baseName(e.name).toLower, g.toLower))
				hits ~= normPath(e.name);
		}
	}
	catch (Exception)
	{
	}
	return hits;
}

/// Disambiguate labels when two items in a bar share the same basename from different scopes.
private void disambiguateLabels(ref ContextItem[] items, string anchorDir)
{
	size_t[string] counts;
	foreach (it; items)
		counts[it.label.toLower]++;
	foreach (ref it; items)
	{
		if (it.path.length && counts.get(it.label.toLower, 0) > 1)
		{
			auto rel = friendlyRelPath(it.path, anchorDir);
			if (rel.length)
				it.label = rel;
		}
	}
}

// ---------------------------------------------------------------------------
// Public entry point
// ---------------------------------------------------------------------------

private bool isReparsePointPath(string p)
{
	version (Windows)
	{
		try
		{
			enum uint FILE_ATTRIBUTE_REPARSE_POINT_ = 0x0400;
			return (getAttributes(p) & FILE_ATTRIBUTE_REPARSE_POINT_) != 0;
		}
		catch (Exception)
		{
			return false;
		}
	}
	else
	{
		import std.file : isSymlink;

		try
			return isSymlink(p);
		catch (Exception)
			return false;
	}
}

private bool isRootDirPath(string dir)
{
	auto s = dir.strip.replace("\\", "/");
	if (!s.length)
		return false;
	while (s.length > 1 && s[$ - 1] == '/' && !(s.length == 3 && s[1] == ':'))
		s = s[0 .. $ - 1];
	if (s == "/")
		return true;
	return s.length == 3 && s[1] == ':' && s[2] == '/';
}

private bool hasRootProjectManifest(string dir)
{
	static immutable string[] manifests = [
		"package.json", "pnpm-workspace.yaml", "Cargo.toml", "dub.sdl", "dub.json",
		"pyproject.toml", "go.mod", "pubspec.yaml", ".devcentr.sdl", ".devcentr.kdl",
		"antora-playbook.yml", "docker-compose.yml", "compose.yaml"
	];
	foreach (m; manifests)
	{
		auto p = buildPath(dir, m);
		if (exists(p))
			return true;
	}
	return false;
}

/// True when `dir` looks like a drive root, org folder, or multi-repo workspace container
/// rather than a single project/worktree checkout. Avoids unbounded recursive scans across
/// dozens of sibling repositories (e.g. `Z:\code\github.com\dev-centr`).
bool isMultiRepoContainerDir(string dir)
{
	if (!dir.length || !exists(dir) || !isDir(dir))
		return false;
	// A checkout with `.git` at its root is a single repository or worktree.
	if (exists(buildPath(dir, ".git")))
		return false;
	if (isRootDirPath(dir))
		return true;

	size_t gitChildren;
	size_t totalChildDirs;
	try
	{
		foreach (e; dirEntries(dir, SpanMode.shallow))
		{
			if (!e.isDir || isReparsePointPath(e.name))
				continue;
			auto bn = baseName(e.name).toLower;
			if (bn == ".git" || bn == "node_modules" || bn == ".dub" || bn == "target"
					|| bn == "build" || bn == "dist" || bn == ".venv" || bn == "venv")
				continue;
			totalChildDirs++;
			if (exists(buildPath(e.name, ".git")))
			{
				gitChildren++;
				if (gitChildren >= 2)
					return true;
			}
		}
	}
	catch (Exception)
	{
		return false;
	}
	if (totalChildDirs >= 30 && !hasRootProjectManifest(dir))
		return true;
	return false;
}

private bool isHeavyScanDirName(string name)
{
	switch (name.toLower)
	{
	case ".git", "node_modules", ".worktrees", ".forks", ".clones", ".dub", "target",
			"build", "dist", ".venv", "venv", ".tox", "__pycache__", ".next", ".nuxt",
			".wrangler", ".pnpm", ".cargo", "coverage", "vendor", ".idea", ".vs", "out":
		return true;
	default:
		return false;
	}
}

/// Bounded pre-flight check before invoking `ProjectRecognizer.recognize(dir, false)`,
/// which recursively walks all subdirectories without skipping reparse points or `.worktrees`.
bool isSafeForDeepStackScan(string dir, size_t maxEntries = 2500, int maxDepth = 2)
{
	if (!dir.length || !exists(dir) || !isDir(dir))
		return false;
	if (isMultiRepoContainerDir(dir))
		return false;

	size_t seen;
	bool exceeded;

	void walk(string cur, int depth)
	{
		if (exceeded)
			return;
		try
		{
			foreach (e; dirEntries(cur, SpanMode.shallow))
			{
				if (++seen > maxEntries)
				{
					exceeded = true;
					return;
				}
				if (isReparsePointPath(e.name))
				{
					// Reparse points/junctions inside a repo can create cycles or jump to huge trees.
					if (e.isDir)
					{
						exceeded = true;
						return;
					}
					continue;
				}
				if (e.isDir)
				{
					auto bn = baseName(e.name);
					if (isHeavyScanDirName(bn))
						continue;
					if (depth < maxDepth)
						walk(e.name, depth + 1);
				}
			}
		}
		catch (Exception)
		{
		}
	}

	walk(dir, 0);
	return !exceeded;
}

/// Fast root-only fallback when a single repo is too large or has junctions for deep scanning.
private string[] detectStacksShallow(const RecognitionRule[] rules, string dir)
{
	string[] out_;
	if (!rules.length || !dir.length || !exists(dir) || !isDir(dir))
		return out_;
	string[] shallowNames;
	try
	{
		foreach (e; dirEntries(dir, SpanMode.shallow))
			shallowNames ~= baseName(e.name).toLower;
	}
	catch (Exception)
	{
		return out_;
	}

	bool matchesAny(string pat)
	{
		auto pl = pat.replace("\\", "/").toLower;
		if (pl.canFind("/"))
			return exists(buildPath(dir, pat));
		foreach (n; shallowNames)
			if (globMatch(n, pl))
				return true;
		return false;
	}

	foreach (r; rules)
	{
		if (r.manifests.length || r.keywords.length)
			continue;
		if (r.allOfFiles.length)
		{
			bool allOk = true;
			foreach (f; r.allOfFiles)
				if (!matchesAny(f))
				{
					allOk = false;
					break;
				}
			if (!allOk)
				continue;
		}
		if (r.anyOfFiles.length)
		{
			bool anyOk;
			foreach (f; r.anyOfFiles)
				if (matchesAny(f))
				{
					anyOk = true;
					break;
				}
			if (!anyOk)
				continue;
		}
		if (!r.allOfFiles.length && !r.anyOfFiles.length)
			continue;
		appendUnique(out_, r.name);
	}
	return out_;
}

/// Discover stacks, environment links (Level 2), and schema-matched settings
/// files (Level 3) for `card`, using `project-map`, `uniconfig-core`, and
/// declarative SDLang run-context profiles.
CardContext discoverCardContext(const Card c, string stateDir = "")
{
	CardContext ctx;
	auto cat = loadRunContextCatalog(stateDir);
	auto routing = inferRunRouting(c, cat);
	ctx.launchDir = routing.launchDir;
	ctx.targetDir = routing.targetDir;
	ctx.worktreeDir = routing.worktreeDir;
	ctx.envMode = routing.envMode;
	ctx.activeCommands = routing.activeCommands;

	auto searchDirs = buildSearchDirs(routing);
	auto anchorDir = routing.targetDir.length ? routing.targetDir : routing.launchDir;

	// Never deeply scan an org folder, drive root, or multi-repo container (e.g. `dev-centr`).
	if (anchorDir.length && isMultiRepoContainerDir(anchorDir))
	{
		return ctx;
	}

	// 1. Detect project stacks via FreeCLI/project-map (guarded against huge/reparse trees).
	auto stackRules = loadStackRules(stateDir);
	string[string] parentOf;
	foreach (sr; stackRules)
		if (sr.parent.length)
			parentOf[sr.name.toLower] = sr.parent;

	if (stackRules.length && anchorDir.length && exists(anchorDir) && isDir(anchorDir))
	{
		if (isSafeForDeepStackScan(anchorDir))
		{
			try
			{
				auto rec = new ProjectRecognizer(stackRules);
				auto scan = rec.recognize(anchorDir, false);
				foreach (m; scan.techStacks)
					appendUnique(ctx.detectedStacks, m.name);
			}
			catch (Exception)
			{
			}
		}
		else
		{
			foreach (st; detectStacksShallow(stackRules, anchorDir))
				appendUnique(ctx.detectedStacks, st);
		}
	}
	// Also inspect launchDir / worktreeDir for repo-level stacks (e.g. pnpm workspace, Docker, Tauri)
	// when running from a subdirectory or routed target.
	foreach (sd; searchDirs)
	{
		if (sd.path.toLower == anchorDir.toLower || !stackRules.length)
			continue;
		if (isMultiRepoContainerDir(sd.path))
			continue;
		if (isSafeForDeepStackScan(sd.path))
		{
			try
			{
				auto rec = new ProjectRecognizer(stackRules);
				auto scan = rec.recognize(sd.path, false);
				foreach (m; scan.techStacks)
				{
					// Only bring in repo-level context stacks if the command activates them or they are workspace/container stacks.
					if (canFindCaseInsensitive(routing.activatedStacks, m.name)
							|| m.name == "pnpm workspace" || m.name == "Docker")
						appendUnique(ctx.detectedStacks, m.name);
				}
			}
			catch (Exception)
			{
			}
		}
		else
		{
			foreach (st; detectStacksShallow(stackRules, sd.path))
				if (canFindCaseInsensitive(routing.activatedStacks, st)
						|| st == "pnpm workspace" || st == "Docker")
					appendUnique(ctx.detectedStacks, st);
		}
	}

	// Determine active stacks for THIS run (narrowing via launch command when recognized).
	if (routing.activatedStacks.length)
	{
		foreach (s; routing.activatedStacks)
			appendUnique(ctx.activeStacks, s);
		// Keep detected stacks from targetDir that relate to the command's ecosystem (same family or child/parent),
		// plus Docker if present at targetDir.
		foreach (d; ctx.detectedStacks)
		{
			if (canFindCaseInsensitive(ctx.activeStacks, d))
				continue;
			auto p = parentOf.get(d.toLower, "");
			if ((p.length && canFindCaseInsensitive(ctx.activeStacks, p))
					|| d == "Docker" || d == "Tailwind CSS" || d == "Cloudflare Workers")
				appendUnique(ctx.activeStacks, d);
		}
	}
	else
	{
		ctx.activeStacks = ctx.detectedStacks.dup;
	}

	// 2. Level 2 toolbar: Environment items (profile-driven).
	bool[string] seenEnvPaths;
	bool[string] seenActionIds;

	// Explicit --env-file from command comes first.
	foreach (ef; routing.explicitEnvFiles)
	{
		auto key = ef.toLower;
		if (key in seenEnvPaths)
			continue;
		seenEnvPaths[key] = true;
		ContextItem it;
		it.id = "env-explicit:" ~ baseName(ef);
		it.kind = "dotenv";
		it.label = baseName(ef);
		it.title = "Environment file (from command)";
		it.path = ef;
		it.relPath = friendlyRelPath(ef, anchorDir);
		it.scope_ = "target";
		it.profileId = "dotenv";
		it.source = "command";
		it.reason = "Explicitly passed in the launch command";
		it.activeForRun = true;
		it.priority = 5;
		ctx.environment ~= it;
	}

	foreach (ep; cat.envProfiles)
	{
		if (!profileMatches(ep.stacks, ep.commands, ctx.activeStacks, ctx.activeCommands))
			continue;

		bool matchedAnyInProfile;

		// File globs.
		foreach (sd; searchDirs)
		{
			foreach (g; ep.globs)
			{
				foreach (hit; findFilesMatchingGlob(sd.path, g))
				{
					auto bn = baseName(hit);
					if (ep.kind == "dotenv" && isDotenvJunk(bn))
						continue;
					auto key = hit.toLower;
					if (key in seenEnvPaths)
						continue;
					seenEnvPaths[key] = true;
					matchedAnyInProfile = true;

					ContextItem it;
					it.id = "env:" ~ ep.id ~ ":" ~ hit;
					it.kind = ep.kind;
					it.label = bn;
					it.title = ep.title;
					it.path = hit;
					it.relPath = friendlyRelPath(hit, anchorDir);
					it.scope_ = sd.scope_;
					it.profileId = ep.id;
					it.source = "profile:" ~ ep.id;
					it.uniConfigCompatible = isUniConfigCompatibleFormat(ConfigFormat.unknown, hit);

					if (ep.kind == "dotenv")
					{
						it.activeForRun = isDotenvActiveForMode(bn, routing.envMode);
						it.priority = dotenvPriority(bn, routing.envMode) + sd.order * 5;
						it.reason = it.activeForRun
							? "Dotenv file in " ~ sd.scope_ ~ " dir (mode: " ~ routing.envMode ~ ")"
							: "Dotenv file in " ~ sd.scope_ ~ " dir";
					}
					else if (ep.kind == "runtime-pin")
					{
						if (bn == ".nvmrc" || bn == ".node-version" || bn == ".python-version")
							it.detail = readShortLineHint(hit);
						it.activeForRun = true;
						it.priority = 55 + sd.order * 5;
						it.reason = ep.title ~ " in " ~ sd.scope_ ~ " dir";
					}
					else if (ep.kind == "container")
					{
						it.activeForRun = true;
						it.priority = 65 + sd.order * 5;
						it.reason = ep.title ~ " in " ~ sd.scope_ ~ " dir";
					}
					else
					{
						it.activeForRun = sd.order == 0;
						it.priority = 60 + sd.order * 5;
						it.reason = ep.title ~ " in " ~ sd.scope_ ~ " dir";
					}
					ctx.environment ~= it;
				}
			}
		}

		// Virtual environment probes.
		if (ep.venvEnvVars.length)
		{
			foreach (ev; ep.venvEnvVars)
			{
				if (auto val = ev in c.env)
				{
					auto vp = normPath(*val);
					if (vp.length && exists(vp) && isDir(vp) && vp.toLower !in seenEnvPaths)
					{
						seenEnvPaths[vp.toLower] = true;
						matchedAnyInProfile = true;
						ContextItem it;
						it.id = "venv-env:" ~ ev;
						it.kind = "venv";
						it.label = baseName(vp);
						it.title = ep.title ~ " (" ~ ev ~ ")";
						it.detail = readPyvenvHint(vp);
						it.path = vp;
						it.relPath = friendlyRelPath(vp, anchorDir);
						it.scope_ = "env";
						it.profileId = ep.id;
						it.source = "env:" ~ ev;
						it.reason = "Active via " ~ ev ~ " environment variable";
						it.isDirectory = true;
						it.activeForRun = true;
						it.priority = 28;
						ctx.environment ~= it;
					}
				}
			}
		}

		// Also detect if `card.command[0]` points directly inside a venv (`.../.venv/Scripts/python.exe`).
		if (ep.kind == "venv" && c.command.length)
		{
			auto exePath = resolveAgainst(routing.launchDir, c.command[0]);
			if (exePath.length && exists(exePath))
			{
				auto binDir = dirName(exePath);
				auto maybeVenv = normPath(dirName(binDir));
				if (exists(buildPath(maybeVenv, "pyvenv.cfg")) && maybeVenv.toLower !in seenEnvPaths)
				{
					seenEnvPaths[maybeVenv.toLower] = true;
					matchedAnyInProfile = true;
					ContextItem it;
					it.id = "venv-cmd:" ~ maybeVenv;
					it.kind = "venv";
					it.label = baseName(maybeVenv);
					it.title = ep.title;
					it.detail = readPyvenvHint(maybeVenv);
					it.path = maybeVenv;
					it.relPath = friendlyRelPath(maybeVenv, anchorDir);
					it.scope_ = "target";
					it.profileId = ep.id;
					it.source = "command";
					it.reason = "Interpreter launched from this virtual environment";
					it.isDirectory = true;
					it.activeForRun = true;
					it.priority = 25;
					ctx.environment ~= it;
				}
			}
		}

		foreach (sd; searchDirs)
		{
			foreach (vp; ep.venvDirs)
			{
				auto candidate = normPath(buildPath(sd.path, vp.dirName));
				if (!exists(candidate) || !isDir(candidate))
					continue;
				if (vp.marker.length && !exists(buildPath(candidate, vp.marker)))
					continue;
				auto key = candidate.toLower;
				if (key in seenEnvPaths)
					continue;
				seenEnvPaths[key] = true;
				matchedAnyInProfile = true;

				ContextItem it;
				it.id = "venv:" ~ candidate;
				it.kind = "venv";
				it.label = vp.dirName;
				it.title = ep.title;
				it.detail = readPyvenvHint(candidate);
				it.path = candidate;
				it.relPath = friendlyRelPath(candidate, anchorDir);
				it.scope_ = sd.scope_;
				it.profileId = ep.id;
				it.source = "profile:" ~ ep.id;
				it.reason = "Virtual environment detected in " ~ sd.scope_ ~ " dir";
				it.isDirectory = true;
				it.activeForRun = true;
				it.priority = 30 + sd.order * 5;
				ctx.environment ~= it;
			}
		}

		// Profile actions (e.g., Docker browse) — only emitted when the profile actually matched
		// files on disk OR was explicitly triggered by the card's command.
		bool triggeredByCmd = false;
		foreach (cmd; ep.commands)
			if (canFindCaseInsensitive(ctx.activeCommands, normalizeCmdToken(cmd)))
				triggeredByCmd = true;

		if (matchedAnyInProfile || triggeredByCmd)
		{
			foreach (act; ep.actions)
			{
				if (act.id in seenActionIds)
					continue;
				seenActionIds[act.id] = true;
				ContextItem it;
				it.id = "action:" ~ act.id;
				it.kind = "action";
				it.label = act.label;
				it.title = ep.title;
				it.detail = act.description;
				it.scope_ = "action";
				it.profileId = ep.id;
				it.source = "profile:" ~ ep.id;
				it.reason = act.description;
				it.actionId = act.id;
				it.activeForRun = true;
				it.priority = 62;
				ctx.environment ~= it;
			}
		}
	}

	// Card-injected env vars button when explicit env overrides exist.
	if (c.env.length > 0)
	{
		import std.conv : to;

		ContextItem it;
		it.id = "run-env:overrides";
		it.kind = "run-env";
		it.label = "Run env (" ~ c.env.length.to!string ~ ")";
		it.title = "Card environment overrides";
		it.scope_ = "env";
		it.source = "card";
		it.reason = "Environment variables explicitly configured on this card";
		it.actionId = "run-env";
		it.activeForRun = true;
		it.priority = 80;
		ctx.environment ~= it;
	}

	sort!((a, b) {
		if (a.priority != b.priority)
			return a.priority < b.priority;
		return a.label.toLower < b.label.toLower;
	})(ctx.environment);
	disambiguateLabels(ctx.environment, anchorDir);

	// 3. Level 3 toolbar: Settings files matching known uniconfig-core schemas for this run.
	auto configProfiles = loadConfigProfiles(stateDir);
	bool[string] seenSettingPaths;

	// Explicit config files named on the command line always appear first.
	foreach (cf; routing.explicitConfigs)
	{
		auto key = cf.toLower;
		if (key in seenSettingPaths)
			continue;
		seenSettingPaths[key] = true;
		auto matched = matchProfile(configProfiles, cf);
		ContextItem it;
		it.id = "settings-explicit:" ~ cf;
		it.kind = "settings";
		it.label = baseName(cf);
		it.title = matched !is null ? matched.title : baseName(cf);
		it.path = cf;
		it.relPath = friendlyRelPath(cf, anchorDir);
		it.scope_ = "target";
		it.profileId = matched !is null ? matched.id : "";
		it.schemaId = matched !is null ? matched.schemaPath : "";
		it.format = matched !is null ? formatName(matched.format) : "";
		it.source = "command";
		it.reason = "Config file passed directly in the launch command";
		it.activeForRun = true;
		it.uniConfigCompatible = isUniConfigCompatibleFormat(
			matched !is null ? matched.format : ConfigFormat.unknown, cf);
		it.priority = 1;
		ctx.settings ~= it;
	}

	foreach (sd; searchDirs)
	{
		foreach (ref cp; configProfiles)
		{
			bool isUserCatalog = cp.sourceId.length > 0 && cp.sourceId != "bundled";
			auto binding = cp.id in cat.settingsBindings;

			if (!isUserCatalog)
			{
				if (binding is null)
					continue;
				if (!profileMatches(binding.stacks, binding.commands, ctx.activeStacks, ctx.activeCommands))
					continue;
			}
			else if (sd.scope_ == "worktree")
			{
				// User-registered schemas match in launch/target dirs unless bound universally.
				if (binding is null || !binding.stacks.canFind("*"))
					continue;
			}

			// Avoid pulling unrelated worktree-level stack configs when targetDir is a distinct subproject
			// (except repo-wide manifests like `.devcentr.sdl`, `pnpm-workspace.yaml`, `.editorconfig`).
			if (sd.scope_ == "worktree" && sd.order > 0 && binding !is null)
			{
				bool repoWide = binding.stacks.canFind("*") || cp.id == "pnpm-workspace" || cp.id == "devcentr-manifest";
				if (!repoWide)
					continue;
			}

			foreach (g; cp.globs)
			{
				foreach (hit; findFilesMatchingGlob(sd.path, g))
				{
					auto key = hit.toLower;
					if (key in seenSettingPaths)
						continue;
					// Skip files already shown as Docker container files on Level 2? Keep compose on L3 only if schema-matched and not duplicated, or let L3 show schema-matched settings cleanly.
					seenSettingPaths[key] = true;

					ContextItem it;
					it.id = "settings:" ~ cp.id ~ ":" ~ hit;
					it.kind = "settings";
					it.label = baseName(hit);
					it.title = cp.title.length ? cp.title : baseName(hit);
					it.detail = cp.description;
					it.path = hit;
					it.relPath = friendlyRelPath(hit, anchorDir);
					it.scope_ = sd.scope_;
					it.profileId = cp.id;
					it.schemaId = cp.schemaPath;
					it.format = formatName(cp.format);
					it.source = isUserCatalog ? ("uniconfig:" ~ cp.sourceId) : "uniconfig-bundled";
					it.reason = cp.title ~ " (" ~ sd.scope_ ~ " dir)";
					it.activeForRun = sd.order == 0;
					it.uniConfigCompatible = isUniConfigCompatibleFormat(cp.format, hit);
					it.priority = (binding !is null ? binding.priority : 40) + sd.order * 15;
					ctx.settings ~= it;
				}
			}
		}
	}

	sort!((a, b) {
		if (a.priority != b.priority)
			return a.priority < b.priority;
		return a.label.toLower < b.label.toLower;
	})(ctx.settings);
	disambiguateLabels(ctx.settings, anchorDir);

	return ctx;
}

// ---------------------------------------------------------------------------
// Unit tests
// ---------------------------------------------------------------------------

unittest // embedded SDLang catalogs parse cleanly
{
	auto stacks = parseStackRulesSdl(embeddedStacksSdl, "stacks.sdl");
	assert(stacks.length >= 15);
	auto schemas = loadProfileCatalog(embeddedSchemasSdl, ".");
	assert(schemas.length >= 20);
	RunContextCatalog cat;
	parseRunContextSdl(embeddedRunContextSdl, cat, "run-context.sdl");
	assert(cat.commandProfiles.length >= 10);
	assert(cat.envProfiles.length >= 8);
	assert("vite-config" in cat.settingsBindings);
}

unittest // Node + Vite routed run discovers .env, .nvmrc, and Vite/TS/Tailwind settings without unrelated Python/D files
{
	import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
	import std.process : thisProcessID;
	import std.conv : to;

	auto root = buildPath(tempDir(), "rundock-ctx-node-" ~ thisProcessID.to!string);
	if (exists(root))
		rmdirRecurse(root);
	scope (exit)
		if (exists(root))
			rmdirRecurse(root);

	auto web = buildPath(root, "apps", "web");
	mkdirRecurse(web);
	write(buildPath(root, "pnpm-workspace.yaml"), "packages:\n  - apps/*\n");
	write(buildPath(root, ".env"), "ROOT=1\n");
	write(buildPath(root, "dub.sdl"), "name \"other\"\n");
	write(buildPath(web, "package.json"), `{"name":"@acme/web","scripts":{"dev":"vite --port 5173"},"devDependencies":{"vite":"^6.0.0"}}`);
	write(buildPath(web, "vite.config.ts"), "export default {};\n");
	write(buildPath(web, "tsconfig.json"), "{}\n");
	write(buildPath(web, ".env.local"), "API=http://localhost\n");
	write(buildPath(web, ".nvmrc"), "22.14.0\n");

	auto c = new Card;
	c.kind = Kind.server;
	c.cwd = root;
	c.worktree.path = root;
	c.command = ["pnpm", "--filter", "@acme/web", "dev"];

	auto ctx = discoverCardContext(c);
	assert(ctx.targetDir.toLower == normPath(web).toLower);
	assert(ctx.activeCommands.canFind("pnpm"));
	assert(ctx.activeCommands.canFind("vite"));
	assert(ctx.activeStacks.canFind("Vite"));
	assert(ctx.environment.any!(e => e.kind == "dotenv" && e.label == ".env.local"));
	assert(ctx.environment.any!(e => e.kind == "runtime-pin" && e.label == ".nvmrc" && e.detail == "22.14.0"));
	assert(ctx.settings.any!(s => s.profileId == "vite-config"));
	assert(ctx.settings.any!(s => s.profileId == "tsconfig"));
	assert(!ctx.settings.any!(s => s.profileId == "dub-sdl"));
}

unittest // Python + venv + Docker discovery
{
	import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
	import std.process : thisProcessID;
	import std.conv : to;

	auto root = buildPath(tempDir(), "rundock-ctx-py-" ~ thisProcessID.to!string);
	if (exists(root))
		rmdirRecurse(root);
	scope (exit)
		if (exists(root))
			rmdirRecurse(root);

	mkdirRecurse(buildPath(root, ".venv"));
	write(buildPath(root, ".venv", "pyvenv.cfg"), "version = 3.12.4\n");
	write(buildPath(root, "pyproject.toml"), "[project]\nname = \"api\"\n");
	write(buildPath(root, "compose.yaml"), "services:\n  db:\n    image: postgres\n");
	write(buildPath(root, ".env"), "DEBUG=1\n");

	auto c = new Card;
	c.kind = Kind.server;
	c.cwd = root;
	c.worktree.path = root;
	c.command = ["uv", "run", "uvicorn", "app:app"];

	auto ctx = discoverCardContext(c);
	assert(ctx.activeStacks.canFind("Python"));
	assert(ctx.activeStacks.canFind("Docker"));
	assert(ctx.environment.any!(e => e.kind == "venv" && e.label == ".venv" && e.detail == "Python 3.12.4"));
	assert(ctx.environment.any!(e => e.kind == "action" && e.actionId == "docker-browse"));
	assert(ctx.settings.any!(s => s.profileId == "pyproject-toml"));
	assert(ctx.settings.any!(s => s.profileId == "docker-compose"));
}

unittest // Node running node_modules/.bin/../vite/bin/vite.js unwraps Vite without hijacking targetDir into node_modules
{
	import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
	import std.process : thisProcessID;
	import std.conv : to;

	auto root = buildPath(tempDir(), "rundock-ctx-node-vite-bin-" ~ thisProcessID.to!string);
	if (exists(root))
		rmdirRecurse(root);
	scope (exit)
		if (exists(root))
			rmdirRecurse(root);

	auto viteBinDir = buildPath(root, "node_modules", "vite", "bin");
	mkdirRecurse(viteBinDir);
	mkdirRecurse(buildPath(root, "node_modules", ".bin"));
	write(buildPath(viteBinDir, "vite.js"), "// vite bin\n");
	write(buildPath(root, "package.json"), `{"name":"jobtangent","devDependencies":{"vite":"^6.0.0"}}`);
	write(buildPath(root, "vite.config.ts"), "export default {};\n");
	write(buildPath(root, "tsconfig.json"), "{}\n");
	write(buildPath(root, ".env"), "PORT=3000\n");

	auto c = new Card;
	c.kind = Kind.server;
	c.cwd = root;
	c.worktree.path = root;
	c.command = ["node", buildPath(root, "node_modules", ".bin", "..", "vite", "bin", "vite.js"), "dev", "--port", "3000"];

	auto ctx = discoverCardContext(c);
	assert(ctx.targetDir.toLower == normPath(root).toLower, "targetDir must stay at project root, got " ~ ctx.targetDir);
	assert(ctx.activeCommands.canFind("node"));
	assert(ctx.activeCommands.canFind("vite"), "should unwrap vite from node_modules/vite/bin/vite.js");
	assert(ctx.activeStacks.canFind("Vite"));
	assert(ctx.settings.any!(s => s.profileId == "vite-config" && s.activeForRun));
}

unittest // multi-repo org container skips deep scanning completely
{
	import std.file : mkdirRecurse, rmdirRecurse, tempDir, write;
	import std.process : thisProcessID;
	import std.conv : to;

	auto orgRoot = buildPath(tempDir(), "rundock-ctx-org-" ~ thisProcessID.to!string);
	if (exists(orgRoot))
		rmdirRecurse(orgRoot);
	scope (exit)
		if (exists(orgRoot))
			rmdirRecurse(orgRoot);

	auto repoA = buildPath(orgRoot, "repo-a");
	auto repoB = buildPath(orgRoot, "repo-b");
	mkdirRecurse(buildPath(repoA, ".git"));
	mkdirRecurse(buildPath(repoB, ".git"));
	write(buildPath(repoA, "package.json"), `{"devDependencies":{"vite":"^6.0.0"}}`);
	write(buildPath(repoB, "dub.sdl"), "name \"b\"\n");

	assert(isMultiRepoContainerDir(orgRoot));
	assert(!isMultiRepoContainerDir(repoA));
	assert(!isSafeForDeepStackScan(orgRoot));

	auto c = new Card;
	c.kind = Kind.server;
	c.cwd = orgRoot;
	c.command = ["browse.exe", "serve"];

	auto ctx = discoverCardContext(c);
	assert(ctx.detectedStacks.length == 0);
	assert(ctx.settings.length == 0);
	assert(ctx.environment.length == 0);
}
