/// Reader for the optional `rundock { }` block in a project's `.devcentr.kdl` (or legacy `.devcentr.sdl`).
///
/// ---
/// rundock {
///   project "FTN"
///   variant "solid"
///   card "web" kind="server" port="auto" icon="public/favicon.svg" {
///     command "pnpm" "dev" "--port" "{port}"
///     readiness http="/"
///   }
///   card "docs" kind="folder-server" serve-dir="build/site" live-reload=true
///   card "cli-smoke" kind="cli-run" {
///     command "dub" "run" "--" "--version"
///   }
/// }
/// ---
module rundock.engine.manifest;

import std.file : exists, readText;
import std.path : buildPath;

/// One `step` inside a battery `card` entry.
struct ManifestStep
{
	string label;
	string[] command;
	string cwd;
	string[string] env;
	bool continueOnError;
}

/// One `card` entry.
struct ManifestCard
{
	string name;
	string kind;
	string icon;
	string port;
	string serveDir;
	string readinessHttp;
	string[] command;
	ManifestStep[] steps;
	bool continueOnError;
	bool transient;
	bool archiveOnExit;
	bool liveReload;
	string[string] env;
}

/// The `rundock { }` block, or `found == false`.
struct Manifest
{
	bool found;
	string path;
	string project;
	string variant;
	string groupId;
	string icon;
	ManifestCard[] cards;

	/// Card named `name`, or the first card when `name` is empty. Null when absent.
	const(ManifestCard)* card(string name) const
	{
		foreach (ref c; cards)
			if (!name.length || c.name == name)
				return &c;
		return null;
	}
}

/// Thrown for a malformed `.devcentr.sdl`.
class ManifestException : Exception
{
	this(string msg, string file = __FILE__, size_t line = __LINE__)
	{
		super(msg, file, line);
	}
}

/// Load `<dir>/.devcentr.kdl` (preferred) or `<dir>/.devcentr.sdl` if present.
Manifest loadManifest(string dir)
{
	Manifest m;
	if (!dir.length)
		return m;
	foreach (name; [".devcentr.kdl", ".devcentr.sdl"])
	{
		auto p = buildPath(dir, name);
		if (!exists(p))
			continue;
		m = parseManifest(readText(p), p);
		m.path = p;
		return m;
	}
	return m;
}

/// Parse SDL text and extract the `rundock` block.
Manifest parseManifest(string text, string filename = ".devcentr.sdl")
{
	import sdlang : parseSource, Tag, Value;

	Manifest m;
	Tag root;
	try
		root = parseSource(text, filename);
	catch (Exception e)
		throw new ManifestException(filename ~ ": " ~ e.msg);

	foreach (t; root.all.tags)
	{
		if (t.name != "rundock")
			continue;
		m.found = true;
		foreach (c; t.all.tags)
		{
			switch (c.name)
			{
			case "project":
				m.project = firstValue(c);
				break;
			case "variant":
				m.variant = firstValue(c);
				break;
			case "group-id":
			case "groupId":
				m.groupId = firstValue(c);
				break;
			case "icon":
				m.icon = firstValue(c);
				break;
			case "card":
				m.cards ~= parseCard(c);
				break;
			default:
				break; // additive: ignore unknown keys
			}
		}
	}
	return m;
}

private ManifestCard parseCard(T)(T c)
{
	ManifestCard mc;
	mc.name = firstValue(c);
	mc.kind = attr(c, "kind", "server");
	mc.icon = attr(c, "icon");
	mc.port = attr(c, "port");
	mc.serveDir = attr(c, "serve-dir");
	auto lr = attr(c, "live-reload");
	mc.liveReload = lr == "true";
	mc.continueOnError = attr(c, "continue-on-error") == "true";
	mc.transient = attr(c, "transient") == "true";
	mc.archiveOnExit = attr(c, "archive-on-exit") == "true";
	if (mc.archiveOnExit)
		mc.transient = true;
	foreach (s; c.all.tags)
	{
		switch (s.name)
		{
		case "command":
			foreach (v; s.values)
				mc.command ~= valueString(v);
			break;
		case "step":
			ManifestStep ms;
			ms.label = firstValue(s);
			ms.cwd = attr(s, "cwd");
			ms.continueOnError = attr(s, "continue-on-error") == "true";
			foreach (st; s.all.tags)
			{
				if (st.name == "command")
					foreach (v; st.values)
						ms.command ~= valueString(v);
				else if (st.name == "env")
					foreach (a; st.all.attributes)
						ms.env[a.name] = valueString(a.value);
			}
			if (ms.command.length)
				mc.steps ~= ms;
			break;
		case "readiness":
			mc.readinessHttp = attr(s, "http");
			break;
		case "env":
			foreach (a; s.all.attributes)
				mc.env[a.name] = valueString(a.value);
			break;
		default:
			break;
		}
	}
	return mc;
}

private string valueString(V)(V v)
{
	if (v.convertsTo!string)
		return v.get!string;
	return v.toString();
}

private string firstValue(T)(T t)
{
	return t.values.length ? valueString(t.values[0]) : "";
}

private string attr(T)(T t, string name, string def = "")
{
	foreach (a; t.all.attributes)
		if (a.name == name)
			return valueString(a.value);
	return def;
}

unittest
{
	auto m = parseManifest(`
// comment
rundock {
  project "FTN"
  variant "solid"
  card "web" kind="server" port="auto" icon="public/favicon.svg" {
    command "pnpm" "dev" "--port" "{port}"
    readiness http="/"
  }
  card "docs" kind="folder-server" serve-dir="build/site" live-reload=true
}
other "ignored"
`);
	assert(m.found && m.project == "FTN" && m.variant == "solid");
	assert(m.cards.length == 2);
	auto web = m.card("web");
	assert(web !is null && web.command == ["pnpm", "dev", "--port", "{port}"] && web.port == "auto");
	assert(web.readinessHttp == "/");
	auto docs = m.card("docs");
	assert(docs.kind == "folder-server" && docs.liveReload && docs.serveDir == "build/site");
	assert(m.card("") is web);
	assert(!parseManifest("// only comments\n").found);
}
